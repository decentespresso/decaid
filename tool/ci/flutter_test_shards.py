#!/usr/bin/env python3

"""Build and validate the fail-closed Flutter test shard contract."""

import argparse
import json
import math
import os
import re
import statistics
import subprocess
import sys
from pathlib import Path

import flutter_ci_provenance


SHARD_COUNT = 6
DEFAULT_UNKNOWN_WEIGHT_MS = 1_000
KNOWN_EVENT_TYPES = {
    "allSuites", "done", "error", "group", "print", "start", "suite",
    "testDone", "testStart",
}


class ShardError(ValueError):
    pass


def _number(value, name, positive=False):
    if isinstance(value, bool) or not isinstance(value, (int, float)) or not math.isfinite(value):
        raise ShardError(f"{name} must be a finite number")
    if value < 0 or (positive and value <= 0):
        requirement = "positive" if positive else "non-negative"
        raise ShardError(f"{name} must be a {requirement} number")
    return value


def _sha(value, name):
    if not isinstance(value, str) or not re.fullmatch(r"[0-9a-f]{40}", value):
        raise ShardError(f"{name} must be a checkout SHA")
    return value


def _id(value, name):
    if isinstance(value, bool) or not isinstance(value, (int, str)) or (isinstance(value, str) and not value):
        raise ShardError(f"{name} must be a non-empty ID")
    return value


def _required_env_int(name):
    value = os.environ.get(name)
    try:
        parsed = int(value)
    except (TypeError, ValueError) as error:
        raise ShardError(f"{name} must be a positive integer") from error
    if parsed < 1:
        raise ShardError(f"{name} must be a positive integer")
    return parsed


def _canonical(path, label):
    if not isinstance(path, str) or not path or "\\" in path:
        raise ShardError(f"{label} is not a canonical path")
    parts = path.split("/")
    if any(part in ("", ".", "..") for part in parts):
        raise ShardError(f"{label} is not a canonical path")
    if not path.startswith("test/") or not path.endswith("_test.dart"):
        raise ShardError(f"invalid test inventory path: {path}")
    if "?" in path:
        raise ShardError(f"test path contains Flutter selector '?': {path}")
    return path


def _normalise_inventory(files):
    normalised = [_canonical(str(path), "test inventory path") for path in files]
    if len(set(normalised)) != len(normalised):
        raise ShardError("test inventory contains duplicate paths")
    return sorted(normalised)


def load_timings_json(text):
    try:
        data = json.loads(text, parse_constant=lambda value: (_ for _ in ()).throw(ValueError(value)))
    except (json.JSONDecodeError, ValueError) as error:
        raise ShardError(f"malformed timing JSON: {error}") from error
    if not isinstance(data, dict) or type(data.get("version")) is not int or data["version"] != 1:
        raise ShardError("timing data must have version 1")
    _sha(data.get("source_head_sha"), "timing source head SHA")
    _sha(data.get("source_checkout_sha"), "timing source checkout SHA")
    if type(data.get("source_run")) is not int or data["source_run"] < 1:
        raise ShardError("timing data must name a source run")
    entries = data.get("files")
    if not isinstance(entries, list) or not entries:
        raise ShardError("timing data must contain a non-empty files list")
    timings = {}
    for entry in entries:
        if not isinstance(entry, dict):
            raise ShardError("timing entries must be objects")
        path = _canonical(entry.get("path"), "timing path")
        if path in timings:
            raise ShardError(f"duplicate timing path: {path}")
        loading = entry.get("loading_ms")
        active = entry.get("active_ms")
        if loading is not None:
            _number(loading, f"{path} loading_ms")
        if active is not None:
            _number(active, f"{path} active_ms")
        if loading is None and active is None:
            raise ShardError(f"{path} has no timing metrics")
        timings[path] = {"loading_ms": loading, "active_ms": active}
    return timings


def _weight(timing):
    loading = timing.get("loading_ms")
    active = timing.get("active_ms")
    values = [value for value in (loading, active) if value is not None]
    return sum(values) if values else None


def build_manifest(files, timings, shard_count=SHARD_COUNT, source_sha=None):
    files = _normalise_inventory(files)
    if not files:
        raise ShardError("test inventory is empty")
    if isinstance(shard_count, bool) or not isinstance(shard_count, int) or shard_count < 1:
        raise ShardError("shard count must be positive")
    if len(files) < shard_count:
        raise ShardError("test inventory cannot fill every shard")
    if not isinstance(timings, dict):
        raise ShardError("timings must be a mapping")
    for path, timing in timings.items():
        _canonical(path, "timing path")
        if not isinstance(timing, dict):
            raise ShardError(f"timing for {path} must be an object")
        for name in ("loading_ms", "active_ms"):
            if timing.get(name) is not None:
                _number(timing[name], f"{path} {name}")

    known_weights = [_weight(timings[path]) for path in files if path in timings]
    positive = [weight for weight in known_weights if weight is not None and weight > 0]
    unknown_weight = int(statistics.median(positive)) if positive else DEFAULT_UNKNOWN_WEIGHT_MS
    weighted = []
    for path in files:
        timing = timings.get(path, {})
        weight = _weight(timing)
        weighted.append((path, weight if weight is not None and weight > 0 else unknown_weight))

    shards = [{"index": index, "weight_ms": 0, "files": []} for index in range(shard_count)]
    for path, weight in sorted(weighted, key=lambda item: (-item[1], item[0])):
        shard = min(shards, key=lambda item: (item["weight_ms"], item["index"]))
        shard["files"].append(path)
        shard["weight_ms"] += weight
    if any(not shard["files"] for shard in shards):
        raise ShardError("manifest contains an empty shard")
    return {
        "version": 1, "shard_count": shard_count, "source_sha": source_sha,
        "unknown_weight_ms": unknown_weight, "files": files, "shards": shards,
    }


def inventory(root):
    root = Path(root).resolve()
    candidates = root.joinpath("test").rglob("*_test.dart")
    files = []
    for path in candidates:
        if path.is_symlink() or not path.is_file():
            raise ShardError(f"test inventory contains a non-regular candidate: {path}")
        files.append(path.relative_to(root).as_posix())
    return _normalise_inventory(files)


def _checkout_sha(root):
    try:
        return subprocess.check_output(["git", "-C", str(root), "rev-parse", "HEAD"], text=True).strip()
    except (OSError, subprocess.CalledProcessError) as error:
        raise ShardError(f"cannot determine checkout SHA: {error}") from error


def validate_manifest(manifest, root, expected_source_sha=None):
    if not isinstance(manifest, dict) or manifest.get("version") != 1:
        raise ShardError("malformed manifest version")
    count = manifest.get("shard_count")
    if isinstance(count, bool) or not isinstance(count, int) or count < 1:
        raise ShardError("malformed manifest shard count")
    source_sha = manifest.get("source_sha")
    _sha(source_sha, "manifest source checkout SHA")
    if expected_source_sha is not None and source_sha != expected_source_sha:
        raise ShardError("manifest source checkout SHA does not match this checkout")
    actual = inventory(root)
    files = _normalise_inventory(manifest.get("files", []))
    if files != actual:
        raise ShardError("manifest test inventory does not match this checkout")
    shards = manifest.get("shards")
    if not isinstance(shards, list) or len(shards) != count:
        raise ShardError("manifest has the wrong shard list")
    assigned = []
    for index, shard in enumerate(shards):
        if (not isinstance(shard, dict) or isinstance(shard.get("index"), bool)
                or shard.get("index") != index or not isinstance(shard.get("files"), list)
                or not shard["files"]):
            raise ShardError("manifest shard order or contents are invalid")
        shard_files = [_canonical(path, "manifest shard path") for path in shard["files"]]
        if len(shard_files) != len(set(shard_files)):
            raise ShardError("manifest shard contains duplicate paths")
        assigned.extend(shard_files)
    if sorted(assigned) != files or len(assigned) != len(set(assigned)):
        raise ShardError("manifest shard assignments are not an exact partition")
    return manifest


def normalise_suite_path(value, root):
    if not isinstance(value, str) or not value or "\\" in value:
        raise ShardError("suite path is not canonical")
    raw_parts = value.replace("\\", "/").split("/")
    if "//" in value or any(part in (".", "..") for part in raw_parts):
        raise ShardError("suite path is not canonical")
    root = Path(root).resolve()
    candidate = Path(value)
    if candidate.is_absolute():
        try:
            relative = candidate.resolve().relative_to(root)
        except ValueError as error:
            raise ShardError(f"suite path is outside checkout: {value}") from error
    else:
        relative = candidate
    path = _canonical(relative.as_posix(), "suite path")
    return path


def _event_test_path(event, suites, root):
    test = event.get("test")
    if not isinstance(test, dict):
        raise ShardError("testStart has malformed test record")
    suite_id = _id(test.get("suiteID"), "suite ID")
    if suite_id not in suites:
        raise ShardError("testStart references unknown suite")
    return test, suites[suite_id]


def _event_time(event):
    return _number(event.get("time"), "event timestamp")


def verify_events(events, assigned_files, root=None):
    root = Path(root or os.getcwd())
    assigned = _normalise_inventory(assigned_files)
    if not assigned:
        raise ShardError("assigned suite list is empty")
    suites, suite_paths, starts, completed = {}, [], {}, set()
    visible_tests, visible_by_suite = [], {}
    successful_count = skipped_count = 0
    start_count = done_count = all_suites_count = 0
    declared_suite_count = done_success = None
    terminal, previous_time = False, 0
    for event in events:
        if isinstance(event, list):
            if len(event) != 1 or not isinstance(event[0], dict) or not isinstance(event[0].get("event"), str):
                raise ShardError("malformed diagnostic envelope")
            continue
        if not isinstance(event, dict):
            raise ShardError("malformed event record")
        if "type" not in event:
            if isinstance(event.get("event"), str):
                continue
            raise ShardError("malformed event record")
        event_type = event["type"]
        if not isinstance(event_type, str):
            raise ShardError("malformed event record type")
        if event_type not in KNOWN_EVENT_TYPES:
            continue
        if terminal:
            raise ShardError("event after terminal done")
        time = _event_time(event)
        if time < previous_time:
            raise ShardError("machine event timestamps went backwards")
        previous_time = time
        if event_type == "start":
            start_count += 1
            if start_count > 1:
                raise ShardError("duplicate start event")
        elif event_type == "done":
            done_count += 1
            if done_count > 1 or start_count != 1 or starts:
                raise ShardError("incomplete stream: invalid done event")
            if not isinstance(event.get("success"), bool):
                raise ShardError("done event has no boolean success")
            if event["success"] is not True:
                raise ShardError("Flutter run reported failure")
            done_success, terminal = True, True
        elif start_count != 1:
            raise ShardError("event before start")
        elif event_type == "error":
            raise ShardError("Flutter emitted an error event")
        elif event_type == "allSuites":
            all_suites_count += 1
            count = event.get("count")
            if all_suites_count > 1 or isinstance(count, bool) or not isinstance(count, int) or count < 0:
                raise ShardError("malformed allSuites event")
            declared_suite_count = count
        elif event_type == "suite":
            suite = event.get("suite")
            if not isinstance(suite, dict):
                raise ShardError("malformed suite event")
            suite_id = _id(suite.get("id"), "suite ID")
            if suite_id in suites:
                raise ShardError("duplicate suites")
            path = normalise_suite_path(suite.get("path"), root)
            suites[suite_id] = path
            suite_paths.append(path)
            visible_by_suite[path] = 0
        elif event_type == "testStart":
            test, path = _event_test_path(event, suites, root)
            test_id = _id(test.get("id"), "test ID")
            if test_id in starts or test_id in completed:
                raise ShardError("duplicate or malformed testStart")
            if not isinstance(test.get("name"), str) or not test["name"]:
                raise ShardError("testStart has no test name")
            metadata = test.get("metadata")
            if metadata is not None and not isinstance(metadata, dict):
                raise ShardError("testStart metadata is malformed")
            skip_reason = metadata.get("skipReason") if metadata else None
            if skip_reason is not None and not isinstance(skip_reason, str):
                raise ShardError("testStart skip reason is malformed")
            starts[test_id] = (path, test["name"], skip_reason)
        elif event_type == "testDone":
            test_id = _id(event.get("testID"), "test ID")
            if test_id not in starts:
                raise ShardError("testDone references unknown or completed test")
            path, name, skip_reason = starts.pop(test_id)
            completed.add(test_id)
            if not isinstance(event.get("hidden"), bool) or not isinstance(event.get("skipped"), bool):
                raise ShardError("testDone has non-boolean hidden/skipped flag")
            if not isinstance(event.get("result"), str):
                raise ShardError("testDone has no result")
            if event["result"] != "success":
                raise ShardError("test reported failure")
            if event["hidden"]:
                continue
            if event["skipped"]:
                result = "skipped"
                skipped_count += 1
            else:
                result = "success"
                successful_count += 1
            visible_by_suite[path] += 1
            visible_tests.append((path, name, result, skip_reason if result == "skipped" else None))
    if start_count != 1 or done_count != 1 or all_suites_count != 1 or starts:
        raise ShardError("incomplete stream")
    if len(suite_paths) != len(set(suite_paths)):
        raise ShardError("duplicate suites")
    if declared_suite_count != len(suite_paths):
        raise ShardError("allSuites count does not match observed suites")
    if any(count == 0 for count in visible_by_suite.values()):
        raise ShardError("suite has no completed visible tests")
    expected, observed = set(assigned), set(suite_paths)
    if observed - expected:
        raise ShardError("unexpected suites: " + ", ".join(sorted(observed - expected)))
    if expected - observed:
        raise ShardError("missing assigned suites: " + ", ".join(sorted(expected - observed)))
    if len(suite_paths) != len(assigned):
        raise ShardError("duplicate or missing suite assignments")
    return {"suite_paths": suite_paths, "visible_tests": visible_tests, "suite_count": len(suite_paths), "visible_test_count": len(visible_tests), "successful_test_count": successful_count, "skipped_test_count": skipped_count, "run_success": done_success}


def compare_visible_tests(expected, observed):
    if sorted(tuple(item) for item in expected) != sorted(tuple(item) for item in observed):
        raise ShardError("visible test identities or results differ")
    return True


def aggregate_status(statuses, expected_shards, receipts, source_sha=None, manifest=None):
    required = ("contribution-policy", "manifest", "static", "shard-matrix")
    failures = [name for name in required if statuses.get(name) != "success"]
    if set(statuses) - set(required):
        failures.append("unexpected dependency status")
    expected = set(expected_shards)
    seen = {}
    assignments = {}
    if manifest is not None:
        try:
            flutter_ci_provenance.validate_manifest_provenance(manifest)
            if source_sha is not None and manifest.get("source_sha") != source_sha:
                failures.append("manifest source SHA does not match aggregate checkout")
            if manifest.get("shard_count") != SHARD_COUNT:
                failures.append(f"manifest must contain exactly {SHARD_COUNT} shards")
            shards = manifest.get("shards")
            if isinstance(shards, list) and len(shards) == manifest.get("shard_count"):
                assignments = {
                    shard.get("index"): len(shard.get("files", []))
                    for shard in shards if isinstance(shard, dict)
                }
            flutter_ci_provenance.validate_receipts(receipts, manifest)
        except flutter_ci_provenance.ProvenanceError as error:
            failures.append(str(error))
    for receipt in receipts:
        if manifest is not None and isinstance(receipt, dict) and receipt.get("source_sha") != source_sha:
            failures.append("receipt has the wrong source SHA")
        if isinstance(receipt, dict) and receipt.get("job") == "static":
            continue
        if not isinstance(receipt, dict) or isinstance(receipt.get("shard"), bool) or not isinstance(receipt.get("shard"), int):
            failures.append("malformed receipt")
            continue
        shard = receipt["shard"]
        if shard in seen:
            failures.append(f"duplicate receipt {shard}")
        seen[shard] = receipt
        if manifest is not None and receipt.get("job") != f"shard-{shard}":
            failures.append(f"receipt {shard} has the wrong role")
        if type(receipt.get("version")) is not int or receipt.get("version") != 1 or receipt.get("success") is not True:
            failures.append(f"malformed or failed receipt {shard}")
        try:
            _sha(receipt.get("source_sha"), f"receipt {shard} source SHA")
        except ShardError:
            failures.append(f"receipt {shard} has no source SHA")
        else:
            if source_sha is not None and receipt["source_sha"] != source_sha:
                failures.append(f"receipt {shard} has the wrong source SHA")
        suite_count = receipt.get("suite_count")
        visible_count = receipt.get("visible_test_count")
        passed_count = receipt.get("successful_test_count")
        skipped_count = receipt.get("skipped_test_count")
        if type(suite_count) is not int or suite_count < 1:
            failures.append(f"receipt {shard} has no suite count")
        if type(visible_count) is not int or visible_count < 1:
            failures.append(f"receipt {shard} has no visible test count")
        if type(passed_count) is not int or passed_count < 0:
            failures.append(f"receipt {shard} has no successful_test_count")
        if type(skipped_count) is not int or skipped_count < 0:
            failures.append(f"receipt {shard} has no skipped_test_count")
        if manifest is not None and shard in assignments and type(suite_count) is int:
            if suite_count != assignments[shard]:
                failures.append(f"receipt {shard} suite count does not match manifest assignment")
            if type(visible_count) is int and visible_count < suite_count:
                failures.append(f"receipt {shard} has fewer visible tests than suites")
            if type(passed_count) is int and passed_count >= 0 and type(skipped_count) is int and skipped_count >= 0 and type(visible_count) is int and visible_count != passed_count + skipped_count:
                failures.append(f"receipt {shard} visible count does not equal passed plus skipped")
    if set(seen) != expected or len(seen) != len(expected):
        failures.append("missing or unexpected shard receipts")
    if manifest is not None:
        static_receipts = [receipt for receipt in receipts if isinstance(receipt, dict) and receipt.get("job") == "static"]
        shard_receipts = [receipt for receipt in receipts if isinstance(receipt, dict) and receipt.get("job") == "shard-" + str(receipt.get("shard"))]
        if len(static_receipts) != 1 or static_receipts[0].get("success") is not True:
            failures.append("missing or invalid static receipt")
        if len(shard_receipts) != len(expected):
            failures.append("missing or invalid shard provenance receipts")
    if failures:
        return False, "; ".join(failures)
    return True, "all required checks and shard receipts passed"


def _read_events(path):
    events = []
    with Path(path).open(encoding="utf-8", errors="replace") as stream:
        for line_number, line in enumerate(stream, 1):
            if not line.strip() or line.startswith("Shell:"):
                continue
            try:
                events.append(json.loads(line))
            except json.JSONDecodeError as error:
                raise ShardError(f"malformed event record on line {line_number}: {error}") from error
    return events


def _load_manifest(path, root):
    try:
        manifest = json.loads(path.read_text(encoding="utf-8"))
    except (OSError, json.JSONDecodeError) as error:
        raise ShardError(f"malformed manifest: {error}") from error
    validate_manifest(manifest, root, _checkout_sha(root))
    if manifest["shard_count"] != SHARD_COUNT:
        raise ShardError(f"manifest must contain exactly {SHARD_COUNT} shards")
    return manifest


def _select_manifest_artifact(manifest_root, run_id, manifest_attempt):
    manifest_root = Path(manifest_root)
    try:
        entries = sorted(manifest_root.iterdir(), key=lambda path: path.name)
    except OSError as error:
        raise ShardError(f"cannot inspect manifest artifact directory {manifest_root}: {error}") from error
    if not entries:
        raise ShardError(f"manifest artifact directory is empty: {manifest_root}")

    root_manifest = manifest_root / "flutter-manifest.json"
    if any(entry.name == root_manifest.name for entry in entries):
        if len(entries) != 1:
            raise ShardError("ambiguous manifest artifact layout: root file mixed with named entries")
        if root_manifest.is_symlink() or not root_manifest.is_file():
            raise ShardError(f"root manifest artifact is not a regular file: {root_manifest}")
        return root_manifest

    prefix = f"flutter-ci-manifest-{run_id}-"
    selected_name = f"{prefix}{manifest_attempt}"
    selected = None
    for entry in entries:
        if not re.fullmatch(re.escape(prefix) + r"[1-9][0-9]*", entry.name):
            raise ShardError(f"ambiguous manifest artifact layout: unexpected entry {entry.name}")
        if entry.is_symlink() or not entry.is_dir():
            raise ShardError(f"named manifest artifact is not a directory: {entry}")
        if entry.name == selected_name:
            selected = entry

    if selected is None:
        raise ShardError(
            f"selected manifest artifact is missing (no fallback): {manifest_root / selected_name}")
    contents = sorted(selected.iterdir(), key=lambda path: path.name)
    if len(contents) != 1 or contents[0].name != "flutter-manifest.json":
        raise ShardError(f"named manifest artifact has unexpected contents: {selected}")
    if contents[0].is_symlink() or not contents[0].is_file():
        raise ShardError(f"named manifest artifact is not a regular file: {contents[0]}")
    return contents[0]


def select_receipt_artifacts(receipts_root, run_id, latest_jobs, shard_count):
    receipts = []
    selected = {}
    for suffix, role in [("static", "static"), *[(str(i), f"shard-{i}") for i in range(shard_count)]]:
        job_name = "Flutter static checks" if role == "static" else f"Flutter test shard {suffix}"
        job = latest_jobs[job_name]
        path = Path(receipts_root) / f"flutter-ci-receipt-{run_id}-{job['run_attempt']}-{suffix}" / "receipt.json"
        try:
            receipt = json.loads(path.read_text(encoding="utf-8"))
        except (OSError, json.JSONDecodeError) as error:
            raise ShardError(f"missing or malformed selected receipt {path}: {error}") from error
        if not isinstance(receipt, dict) or receipt.get("job") != role:
            raise ShardError(f"selected receipt {path} has the wrong role")
        receipts.append(receipt)
        selected[role] = {"run_id": job["run_id"], "run_attempt": job["run_attempt"]}
    return receipts, selected


def main(argv=None):
    parser = argparse.ArgumentParser()
    subparsers = parser.add_subparsers(dest="command", required=True)
    manifest_parser = subparsers.add_parser("manifest")
    manifest_parser.add_argument("--root", type=Path, default=Path.cwd())
    manifest_parser.add_argument("--timings", type=Path, required=True)
    manifest_parser.add_argument("--output", type=Path, required=True)
    manifest_parser.add_argument("--shards", type=int, default=SHARD_COUNT)
    manifest_parser.add_argument("--source-sha", required=True)
    for name in ("verify", "receipt"):
        command = subparsers.add_parser(name)
        command.add_argument("--manifest", type=Path, required=True)
        command.add_argument("--events", type=Path, required=True)
        command.add_argument("--shard", type=int, required=True)
        command.add_argument("--root", type=Path, default=Path.cwd())
        if name == "receipt":
            command.add_argument("--output", type=Path, required=True)
    run_parser = subparsers.add_parser("run")
    run_parser.add_argument("--manifest", type=Path, required=True)
    run_parser.add_argument("--events", type=Path, required=True)
    run_parser.add_argument("--shard", type=int, required=True)
    run_parser.add_argument("--root", type=Path, default=Path.cwd())
    run_parser.add_argument("command", nargs=argparse.REMAINDER)
    aggregate_parser = subparsers.add_parser("aggregate")
    aggregate_parser.add_argument("--receipts", type=Path, required=True)
    aggregate_parser.add_argument("--status", action="append", default=[])
    aggregate_parser.add_argument("--shards", type=int, default=SHARD_COUNT)
    aggregate_parser.add_argument("--root", type=Path, default=Path.cwd())
    aggregate_parser.add_argument("--manifest", type=Path, required=True)
    jobs_source = aggregate_parser.add_mutually_exclusive_group(required=True)
    jobs_source.add_argument("--jobs-url")
    jobs_source.add_argument("--jobs-file", type=Path)
    aggregate_parser.add_argument("--event", type=Path)
    aggregate_parser.add_argument("--workflow-sha")
    args = parser.parse_args(argv)
    try:
        if args.command == "manifest":
            timings = load_timings_json(args.timings.read_text(encoding="utf-8"))
            result = build_manifest(inventory(args.root), timings, args.shards, args.source_sha)
            args.output.parent.mkdir(parents=True, exist_ok=True)
            args.output.write_text(json.dumps(result, indent=2) + "\n", encoding="utf-8")
            return 0
        if args.command == "aggregate":
            statuses = {}
            for item in args.status:
                if "=" not in item:
                    raise ShardError(f"malformed status: {item}")
                name, value = item.split("=", 1)
                statuses[name] = value
            if args.event is None:
                raise ShardError("aggregate requires the pull request event for head SHA")
            run_id = _required_env_int("GITHUB_RUN_ID")
            run_attempt = _required_env_int("GITHUB_RUN_ATTEMPT")
            workflow_ref = os.environ.get("GITHUB_WORKFLOW_REF")
            workflow_sha = os.environ.get("GITHUB_WORKFLOW_SHA")
            if not workflow_ref or not workflow_sha:
                raise ShardError("aggregate requires current workflow ref and SHA")
            if args.workflow_sha != workflow_sha:
                raise ShardError("workflow SHA argument does not match current workflow SHA")
            try:
                event = json.loads(args.event.read_text(encoding="utf-8"))
                head_sha = event.get("pull_request", {}).get("head", {}).get("sha")
                if args.jobs_file is not None:
                    fixture = json.loads(args.jobs_file.read_text(encoding="utf-8"))
                    if not isinstance(fixture, dict) or not isinstance(fixture.get("jobs"), list) or fixture.get("total_count") != len(fixture["jobs"]):
                        raise ShardError("fixture job snapshot is incomplete")
                    jobs = fixture["jobs"]
                else:
                    jobs = flutter_ci_provenance.fetch_public_jobs(args.jobs_url)
                expected_names = {"Flutter test manifest", "Flutter static checks", "Analyze / test", *(f"Flutter test shard {i}" for i in range(args.shards))}
                latest_jobs = flutter_ci_provenance.validate_job_snapshot(
                    jobs, expected_names, head_sha, "Analyze / test", allow_unrelated=True,
                    expected_workflow_sha=workflow_sha, expected_run_id=run_id,
                    expected_run_attempt=run_attempt,
                )
                manifest_attempt = latest_jobs["Flutter test manifest"]["run_attempt"]
                manifest_path = _select_manifest_artifact(args.manifest, run_id, manifest_attempt)
                manifest = json.loads(manifest_path.read_text(encoding="utf-8"))
                if args.shards != SHARD_COUNT:
                    raise ShardError(f"aggregate requires exactly {SHARD_COUNT} shards")
                checkout_sha = _checkout_sha(args.root)
                validate_manifest(manifest, args.root, checkout_sha)
                if manifest["shard_count"] != SHARD_COUNT:
                    raise ShardError(f"manifest must contain exactly {SHARD_COUNT} shards")
                manifest_provenance = flutter_ci_provenance.validate_manifest_context(
                    manifest, checkout_sha, workflow_ref, workflow_sha, run_id, head_sha)
                if manifest_provenance["run_attempt"] != manifest_attempt:
                    raise ShardError("manifest provenance attempt does not match selected manifest job")
                receipts, selected = select_receipt_artifacts(
                    args.receipts, run_id, latest_jobs, args.shards)
                flutter_ci_provenance.validate_receipts(receipts, manifest, selected)
            except (OSError, json.JSONDecodeError, KeyError, TypeError, ValueError,
                    flutter_ci_provenance.ProvenanceError) as error:
                raise ShardError(str(error)) from error
            passed, message = aggregate_status(statuses, range(args.shards), receipts, checkout_sha, manifest=manifest)
            print(message)
            return 0 if passed else 1
        manifest = _load_manifest(args.manifest, args.root)
        shards = manifest["shards"]
        if isinstance(args.shard, bool) or args.shard < 0 or args.shard >= len(shards):
            raise ShardError("invalid manifest shard")
        files = shards[args.shard]["files"]
        if args.command == "verify":
            report = verify_events(_read_events(args.events), files, args.root)
            print(f"Shard {args.shard}: {report['suite_count']} suites; "
                  f"{report['successful_test_count']} passed, {report['skipped_test_count']} skipped")
            return 0
        if args.command == "receipt":
            report = verify_events(_read_events(args.events), files, args.root)
            receipt = flutter_ci_provenance.build_receipt(
                manifest, f"shard-{args.shard}", True,
                root=args.root, run_id=int(os.environ.get("GITHUB_RUN_ID", manifest["provenance"]["run_id"])),
                run_attempt=int(os.environ.get("GITHUB_RUN_ATTEMPT", manifest["provenance"]["run_attempt"])),
                shard=args.shard, suite_count=report["suite_count"],
                visible_test_count=report["visible_test_count"],
                successful_test_count=report["successful_test_count"],
                skipped_test_count=report["skipped_test_count"],
            )
            args.output.parent.mkdir(parents=True, exist_ok=True)
            args.output.write_text(json.dumps(receipt, sort_keys=True) + "\n", encoding="utf-8")
            return 0
        command = list(args.command)
        if command[:1] == ["--"]:
            command = command[1:]
        if not command:
            raise ShardError("run requires a command")
        args.events.parent.mkdir(parents=True, exist_ok=True)
        with args.events.open("wb") as output:
            process = subprocess.Popen(command + files, stdout=subprocess.PIPE, stderr=None)
            assert process.stdout is not None
            for chunk in iter(lambda: process.stdout.read(65536), b""):
                sys.stdout.buffer.write(chunk)
                sys.stdout.buffer.flush()
                output.write(chunk)
                output.flush()
            return process.wait()
    except (OSError, ShardError, json.JSONDecodeError) as error:
        print(f"flutter shard error: {error}", file=sys.stderr)
        return 2


if __name__ == "__main__":
    raise SystemExit(main())
