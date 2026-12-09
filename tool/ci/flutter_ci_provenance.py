#!/usr/bin/env python3

"""Standard-library provenance and fail-closed CI receipt helpers."""

import argparse
import hashlib
import json
import os
import sys
import urllib.parse
import urllib.request
from pathlib import Path


PLUGIN_IDS = ("dye2.reaplugin", "shot-upload.reaplugin", "dcamp.reaplugin")
HEX_SHA256 = set("0123456789abcdef")


class ProvenanceError(ValueError):
    pass


def _sha(value, name):
    if not isinstance(value, str) or len(value) != 40 or any(c not in HEX_SHA256 for c in value):
        raise ProvenanceError(f"{name} must be a checkout SHA")
    return value


def _positive_int(value, name):
    if isinstance(value, bool) or not isinstance(value, int) or value < 1:
        raise ProvenanceError(f"{name} must be a positive integer")
    return value


def _json_bytes(value):
    return json.dumps(value, sort_keys=True, separators=(",", ":"), ensure_ascii=True).encode()


def _canonical_relative(path):
    relative = path.as_posix()
    if not relative or relative.startswith("/") or any(part in ("", ".", "..") for part in relative.split("/")):
        raise ProvenanceError(f"non-canonical plugin path: {relative}")
    return relative


def bundle_content_digest(directory):
    directory = Path(directory)
    if not directory.is_dir() or directory.is_symlink():
        raise ProvenanceError(f"plugin bundle is not a directory: {directory}")
    entries = []
    for path in directory.rglob("*"):
        relative = path.relative_to(directory)
        if path.is_symlink():
            raise ProvenanceError(f"plugin bundle contains symlink: {path}")
        if path.is_dir():
            continue
        if not path.is_file():
            raise ProvenanceError(f"plugin bundle contains non-regular file: {path}")
        digest = hashlib.sha256(path.read_bytes()).hexdigest()
        entries.append((_canonical_relative(relative), digest))
    if not entries:
        raise ProvenanceError(f"plugin bundle is empty: {directory}")
    payload = b"".join(path.encode() + b"\0" + digest.encode() + b"\n" for path, digest in sorted(entries))
    return hashlib.sha256(payload).hexdigest()


def measure_plugins(root):
    root = Path(root).resolve()
    plugins = {}
    for plugin_id in PLUGIN_IDS:
        directory = root / "assets" / "plugins" / plugin_id
        manifest_path = directory / "manifest.json"
        try:
            manifest = json.loads(manifest_path.read_text(encoding="utf-8"))
        except (OSError, json.JSONDecodeError) as error:
            raise ProvenanceError(f"cannot read {plugin_id} manifest: {error}") from error
        if not isinstance(manifest, dict) or manifest.get("id") != plugin_id:
            raise ProvenanceError(f"{plugin_id} manifest has the wrong id")
        version = manifest.get("version")
        if not isinstance(version, str) or not version:
            raise ProvenanceError(f"{plugin_id} manifest has no version")
        plugins[plugin_id] = {
            "version": version,
            "content_sha256": bundle_content_digest(directory),
        }
    fingerprint = hashlib.sha256(_json_bytes(plugins)).hexdigest()
    return {"plugins": plugins, "fingerprint": fingerprint}


def _provenance_without_generation(provenance):
    return {key: value for key, value in provenance.items() if key != "generation"}


def attach_manifest_provenance(manifest, root, checkout_sha, workflow_ref, workflow_sha,
                               run_id, run_attempt, head_sha):
    _sha(checkout_sha, "checkout SHA")
    _sha(head_sha, "head SHA")
    _sha(workflow_sha, "workflow SHA")
    _positive_int(run_id, "run id")
    _positive_int(run_attempt, "run attempt")
    if not isinstance(workflow_ref, str) or not workflow_ref:
        raise ProvenanceError("workflow ref must be non-empty")
    if not isinstance(manifest, dict):
        raise ProvenanceError("manifest must be an object")
    dependencies = measure_plugins(root)
    provenance = {
        "checkout_sha": checkout_sha,
        "head_sha": head_sha,
        "workflow_ref": workflow_ref,
        "workflow_sha": workflow_sha,
        "run_id": run_id,
        "run_attempt": run_attempt,
        "manifest_job": "flutter-manifest",
        "dependencies": dependencies["plugins"],
        "dependency_fingerprint": dependencies["fingerprint"],
    }
    provenance["generation"] = hashlib.sha256(_json_bytes({
        "manifest": manifest,
        "provenance": _provenance_without_generation(provenance),
    })).hexdigest()
    result = dict(manifest)
    result["provenance"] = provenance
    return result


def validate_manifest_provenance(manifest):
    if not isinstance(manifest, dict) or not isinstance(manifest.get("provenance"), dict):
        raise ProvenanceError("manifest has no provenance")
    provenance = manifest["provenance"]
    _sha(provenance.get("checkout_sha"), "manifest checkout SHA")
    _sha(provenance.get("head_sha"), "manifest head SHA")
    _positive_int(provenance.get("run_id"), "manifest run id")
    _positive_int(provenance.get("run_attempt"), "manifest run attempt")
    if not isinstance(provenance.get("workflow_ref"), str) or not provenance["workflow_ref"]:
        raise ProvenanceError("manifest workflow ref is missing")
    _sha(provenance.get("workflow_sha"), "manifest workflow SHA")
    expected = provenance.get("dependencies")
    fingerprint = provenance.get("dependency_fingerprint")
    if not isinstance(expected, dict) or not isinstance(fingerprint, str) or len(fingerprint) != 64:
        raise ProvenanceError("manifest dependency fingerprint is malformed")
    if hashlib.sha256(_json_bytes(expected)).hexdigest() != fingerprint:
        raise ProvenanceError("manifest dependency fingerprint is inconsistent")
    generation = provenance.get("generation")
    if not isinstance(generation, str) or len(generation) != 64:
        raise ProvenanceError("manifest generation is missing")
    expected_generation = hashlib.sha256(_json_bytes({
        "manifest": {key: value for key, value in manifest.items() if key != "provenance"},
        "provenance": _provenance_without_generation(provenance),
    })).hexdigest()
    if generation != expected_generation:
        raise ProvenanceError("manifest generation is inconsistent")
    return provenance


def verify_dependencies(manifest, root):
    provenance = validate_manifest_provenance(manifest)
    actual = measure_plugins(root)
    if actual["plugins"] != provenance["dependencies"] or actual["fingerprint"] != provenance["dependency_fingerprint"]:
        raise ProvenanceError("installed dependency fingerprint does not match manifest")
    return actual


def build_receipt(manifest, job, success, root=None, run_id=None, run_attempt=None, **fields):
    provenance = validate_manifest_provenance(manifest)
    actual = None
    if root is not None:
        actual = measure_plugins(root)
        if actual != {"plugins": provenance["dependencies"], "fingerprint": provenance["dependency_fingerprint"]}:
            raise ProvenanceError("success receipt dependency fingerprint does not match manifest")
    if not isinstance(job, str) or not job:
        raise ProvenanceError("receipt job must be non-empty")
    receipt = {
        "version": 1,
        "success": bool(success),
        "job": job,
        "source_sha": manifest.get("source_sha"),
        "manifest_generation": provenance["generation"],
        "dependency_fingerprint": provenance["dependency_fingerprint"],
        "checkout_sha": provenance["checkout_sha"],
        "head_sha": provenance["head_sha"],
        "workflow_ref": provenance["workflow_ref"],
        "workflow_sha": provenance["workflow_sha"],
        "run_id": provenance["run_id"] if run_id is None else run_id,
        "run_attempt": provenance["run_attempt"] if run_attempt is None else run_attempt,
        "manifest_run_id": provenance["run_id"],
        "manifest_run_attempt": provenance["run_attempt"],
    }
    if actual is not None:
        receipt["dependencies"] = actual["plugins"]
    receipt.update(fields)
    return receipt


def validate_manifest_context(manifest, checkout_sha, workflow_ref, workflow_sha, run_id, head_sha):
    provenance = validate_manifest_provenance(manifest)
    expected = {
        "checkout_sha": checkout_sha,
        "workflow_ref": workflow_ref,
        "workflow_sha": workflow_sha,
        "run_id": run_id,
        "head_sha": head_sha,
    }
    if manifest.get("source_sha") != checkout_sha:
        raise ProvenanceError("manifest source SHA does not match current checkout")
    for field, value in expected.items():
        if field in ("checkout_sha", "workflow_sha", "head_sha"):
            _sha(value, field)
        elif field == "run_id":
            _positive_int(value, field)
        elif not isinstance(value, str) or not value:
            raise ProvenanceError(f"{field} must be non-empty")
        if provenance[field] != value:
            raise ProvenanceError(f"manifest {field} does not match current run")
    return provenance


def validate_receipts(receipts, manifest, selected=None):
    provenance = validate_manifest_provenance(manifest)
    if not isinstance(receipts, list):
        raise ProvenanceError("receipts must be a list")
    selected = selected or {}
    for receipt in receipts:
        if not isinstance(receipt, dict):
            raise ProvenanceError("receipt is not an object")
        if type(receipt.get("version")) is not int or receipt.get("version") != 1:
            raise ProvenanceError("receipt version must be integer 1")
        if receipt.get("success") is not True:
            raise ProvenanceError("receipt is not successful")
        for field in ("manifest_generation", "dependency_fingerprint", "checkout_sha", "head_sha", "workflow_ref", "workflow_sha"):
            expected = provenance["generation"] if field == "manifest_generation" else provenance[field]
            if receipt.get(field) != expected:
                raise ProvenanceError(f"receipt {field} does not match manifest provenance")
        manifest_run_id = _positive_int(receipt.get("manifest_run_id"), "receipt manifest_run_id")
        manifest_run_attempt = _positive_int(receipt.get("manifest_run_attempt"), "receipt manifest_run_attempt")
        if manifest_run_id != provenance["run_id"]:
            raise ProvenanceError("receipt manifest_run_id does not match manifest provenance")
        if manifest_run_attempt != provenance["run_attempt"]:
            raise ProvenanceError("receipt manifest_run_attempt does not match manifest provenance")
        receipt_run_id = _positive_int(receipt.get("run_id"), "receipt run id")
        receipt_attempt = _positive_int(receipt.get("run_attempt"), "receipt run attempt")
        if receipt_attempt < provenance["run_attempt"]:
            raise ProvenanceError("receipt run attempt predates manifest generation")
        role = receipt.get("job")
        if selected:
            expected_selection = selected.get(role)
            if expected_selection is None:
                raise ProvenanceError(f"receipt role is not selected: {role}")
            if receipt_run_id != expected_selection["run_id"] or receipt_attempt != expected_selection["run_attempt"]:
                raise ProvenanceError(f"receipt {role} does not match selected job execution")
        if receipt.get("dependencies") != provenance["dependencies"]:
            raise ProvenanceError("receipt dependency measurements do not match manifest")
    return True


def validate_job_snapshot(jobs, expected_names, expected_head_sha, current_job,
                          allow_unrelated=False, expected_workflow_sha=None,
                          expected_run_id=None, expected_run_attempt=None):
    if not isinstance(jobs, list) or not jobs:
        raise ProvenanceError("job snapshot is empty")
    _sha(expected_head_sha, "expected head SHA")
    expected_names = set(expected_names)
    seen_ids = set()
    seen_name_attempts = set()
    by_name = {}
    for job in jobs:
        if not isinstance(job, dict) or not isinstance(job.get("name"), str):
            raise ProvenanceError("malformed job snapshot entry")
        name = job["name"]
        if name not in expected_names:
            if allow_unrelated:
                continue
            raise ProvenanceError(f"out-of-context job: {name}")
        job_id = job.get("id")
        attempt = job.get("run_attempt")
        if isinstance(job_id, bool) or not isinstance(job_id, int) or job_id < 1:
            raise ProvenanceError(f"job {name} has no id")
        if job_id in seen_ids:
            raise ProvenanceError("duplicate job id")
        seen_ids.add(job_id)
        _positive_int(attempt, f"job {name} run attempt")
        if expected_run_attempt is not None and attempt > expected_run_attempt:
            raise ProvenanceError(f"job {name} is newer than current run attempt")
        name_attempt = (name, attempt)
        if name_attempt in seen_name_attempts:
            raise ProvenanceError(f"duplicate job execution: {name} attempt {attempt}")
        seen_name_attempts.add(name_attempt)
        if job.get("head_sha") != expected_head_sha:
            raise ProvenanceError(f"job {name} has the wrong head_sha")
        if expected_workflow_sha is not None and job.get("workflow_sha") not in (None, expected_workflow_sha):
            raise ProvenanceError(f"job {name} has the wrong workflow_sha")
        if expected_run_id is not None and job.get("run_id") != expected_run_id:
            raise ProvenanceError(f"job {name} has the wrong run_id")
        by_name.setdefault(name, []).append(job)
    missing = expected_names - set(by_name)
    if missing:
        raise ProvenanceError("missing expected jobs: " + ", ".join(sorted(missing)))
    latest = {}
    for name, entries in by_name.items():
        latest[name] = max(entries, key=lambda item: (item["run_attempt"], item["id"]))
        if name != current_job and (latest[name].get("status") != "completed" or latest[name].get("conclusion") != "success"):
            raise ProvenanceError(f"latest execution for {name} is not successful")
    current = latest[current_job]
    if expected_run_attempt is not None and current["run_attempt"] != expected_run_attempt:
        raise ProvenanceError("current aggregate is not the current run attempt")
    if current.get("status") != "in_progress" or current.get("conclusion") is not None:
        raise ProvenanceError("current aggregate is not a fresh execution")
    return latest


def fetch_public_jobs(url, max_pages=10):
    jobs = []
    for page in range(1, max_pages + 1):
        query = urllib.parse.urlencode({"filter": "all", "per_page": 100, "page": page})
        request = urllib.request.Request(f"{url.split('?', 1)[0]}?{query}", headers={"Accept": "application/vnd.github+json"})
        try:
            with urllib.request.urlopen(request, timeout=15) as response:
                payload = json.load(response)
        except Exception as error:
            raise ProvenanceError(f"cannot read public job snapshot: {error}") from error
        page_jobs = payload.get("jobs") if isinstance(payload, dict) else None
        total_count = payload.get("total_count") if isinstance(payload, dict) else None
        if not isinstance(page_jobs, list) or isinstance(total_count, bool) or not isinstance(total_count, int) or total_count < 0:
            raise ProvenanceError("public job snapshot is malformed")
        jobs.extend(page_jobs)
        if len(jobs) > total_count:
            raise ProvenanceError("public job snapshot contains too many jobs")
        if len(page_jobs) < 100:
            if len(jobs) != total_count:
                raise ProvenanceError("public job snapshot pagination is incomplete")
            return jobs
    raise ProvenanceError("public job pagination exceeded bounded limit")


def _read_json(path):
    try:
        return json.loads(Path(path).read_text(encoding="utf-8"))
    except (OSError, json.JSONDecodeError) as error:
        raise ProvenanceError(f"malformed JSON {path}: {error}") from error


def main(argv=None):
    parser = argparse.ArgumentParser()
    sub = parser.add_subparsers(dest="command", required=True)
    attach = sub.add_parser("attach")
    attach.add_argument("--manifest", type=Path, required=True)
    attach.add_argument("--root", type=Path, required=True)
    attach.add_argument("--output", type=Path, required=True)
    attach.add_argument("--checkout-sha", required=True)
    attach.add_argument("--workflow-ref", required=True)
    attach.add_argument("--workflow-sha", required=True)
    attach.add_argument("--run-id", type=int, required=True)
    attach.add_argument("--run-attempt", type=int, required=True)
    attach.add_argument("--head-sha", required=True)
    verify = sub.add_parser("verify")
    verify.add_argument("--manifest", type=Path, required=True)
    verify.add_argument("--root", type=Path, required=True)
    verify.add_argument("--output", type=Path, required=True)
    receipt = sub.add_parser("receipt")
    receipt.add_argument("--manifest", type=Path, required=True)
    receipt.add_argument("--job", required=True)
    receipt.add_argument("--success", choices=("true", "false"), required=True)
    receipt.add_argument("--root", type=Path)
    receipt.add_argument("--run-id", type=int)
    receipt.add_argument("--run-attempt", type=int)
    receipt.add_argument("--output", type=Path, required=True)
    jobs = sub.add_parser("validate-jobs")
    jobs.add_argument("--snapshot", type=Path)
    jobs.add_argument("--url")
    jobs.add_argument("--expected-head-sha", required=True)
    jobs.add_argument("--current-job", default="Analyze / test")
    jobs.add_argument("--allow-unrelated", action="store_true")
    jobs.add_argument("--workflow-sha")
    jobs.add_argument("--run-id", type=int)
    args = parser.parse_args(argv)
    try:
        if args.command == "attach":
            result = attach_manifest_provenance(_read_json(args.manifest), args.root, args.checkout_sha, args.workflow_ref, args.workflow_sha, args.run_id, args.run_attempt, args.head_sha)
            args.output.parent.mkdir(parents=True, exist_ok=True)
            args.output.write_text(json.dumps(result, indent=2) + "\n", encoding="utf-8")
        elif args.command == "verify":
            actual = verify_dependencies(_read_json(args.manifest), args.root)
            args.output.parent.mkdir(parents=True, exist_ok=True)
            args.output.write_text(json.dumps(actual, sort_keys=True) + "\n", encoding="utf-8")
        elif args.command == "receipt":
            manifest = _read_json(args.manifest)
            result = build_receipt(manifest, args.job, args.success == "true", root=args.root, run_id=args.run_id, run_attempt=args.run_attempt)
            args.output.parent.mkdir(parents=True, exist_ok=True)
            args.output.write_text(json.dumps(result, sort_keys=True) + "\n", encoding="utf-8")
        else:
            snapshot = _read_json(args.snapshot) if args.snapshot else fetch_public_jobs(args.url)
            if isinstance(snapshot, dict):
                if snapshot.get("total_count") != len(snapshot.get("jobs", [])):
                    raise ProvenanceError("fixture job snapshot is incomplete")
                snapshot = snapshot.get("jobs")
            latest = validate_job_snapshot(snapshot, {"Flutter test manifest", "Flutter static checks", "Analyze / test", *(f"Flutter test shard {i}" for i in range(6))}, args.expected_head_sha, args.current_job, args.allow_unrelated, args.workflow_sha, args.run_id)
            print("validated latest jobs: " + ", ".join(sorted(latest)))
        return 0
    except (OSError, ProvenanceError, json.JSONDecodeError) as error:
        print(f"flutter provenance error: {error}", file=sys.stderr)
        return 2


if __name__ == "__main__":
    raise SystemExit(main())
