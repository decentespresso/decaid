#!/usr/bin/env python3

import json
import os
import subprocess
import tempfile
import unittest
from pathlib import Path

import flutter_test_shards
import flutter_ci_provenance


def event(kind, time=1, **fields):
    return {"type": kind, "time": time, **fields}


def complete(result="success", skipped=False, hidden=False):
    return [
        event("start"),
        event("suite", suite={"id": 0, "path": "/x/test/a_test.dart"}),
        event("allSuites", count=1),
        event("testStart", test={"id": 1, "name": "a", "suiteID": 0}),
        event("testDone", testID=1, hidden=hidden, skipped=skipped, result=result),
        event("done", success=True),
    ]


class FlutterTestShardsTest(unittest.TestCase):
    source_sha = "a" * 40
    def test_balancing_is_deterministic_and_assigns_each_file_once(self):
        files = [f"test/{name}_test.dart" for name in "abcdnew"]
        timings = {path: {"loading_ms": 10, "active_ms": 90 - i * 10} for i, path in enumerate(files[:4])}
        first = flutter_test_shards.build_manifest(files, timings, 2)
        self.assertEqual(first, flutter_test_shards.build_manifest(files, timings, 2))
        assigned = [path for shard in first["shards"] for path in shard["files"]]
        self.assertEqual(sorted(assigned), sorted(files))
        self.assertEqual(first["unknown_weight_ms"], 85)

    def test_timing_validation_rejects_bad_numbers_and_invalid_provenance(self):
        valid = {"version": 1, "source_run": 42, "source_head_sha": "a" * 40,
                 "source_checkout_sha": "b" * 40,
                 "files": [{"path": "test/a_test.dart", "active_ms": 4}]}
        flutter_test_shards.load_timings_json(json.dumps(valid))
        for invalid in ({"version": 2}, {"version": True}, {"source_run": False},
                        {"source_checkout_sha": "invalid"},
                        {"files": [{"path": "test/a_test.dart", "active_ms": float("nan")}]},
                        {"files": [{"path": "test/a_test.dart", "active_ms": float("inf")}]},
                        {"files": [{"path": "test/a_test.dart", "active_ms": "NaN"}]}):
            with self.subTest(invalid=invalid), self.assertRaises(flutter_test_shards.ShardError):
                flutter_test_shards.load_timings_json(json.dumps({**valid, **invalid}))
        with self.assertRaises(flutter_test_shards.ShardError):
            flutter_test_shards.build_manifest(["test/a_test.dart"], {"test/a_test.dart": {"active_ms": -1}}, 1)

    def test_inventory_rejects_symlink_and_directory_candidates(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            (root / "test").mkdir()
            (root / "test/dir_test.dart").mkdir()
            with self.assertRaisesRegex(flutter_test_shards.ShardError, "non-regular"):
                flutter_test_shards.inventory(root)

    def test_verify_rejects_failed_events_and_accepts_all_skipped_suite(self):
        with self.assertRaisesRegex(flutter_test_shards.ShardError, "test reported failure"):
            flutter_test_shards.verify_events(complete("failure"), ["test/a_test.dart"], "/x")
        report = flutter_test_shards.verify_events(complete(skipped=True), ["test/a_test.dart"], "/x")
        self.assertEqual(report["visible_tests"][0][2], "skipped")
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            (root / "test").mkdir()
            files = [f"test/{name}_test.dart" for name in "abcdef"]
            for path in files:
                (root / path).write_text("", encoding="utf-8")
            subprocess.run(["git", "init", "-q", str(root)], check=True)
            subprocess.run(["git", "-C", str(root), "config", "user.email", "test@example.invalid"], check=True)
            subprocess.run(["git", "-C", str(root), "config", "user.name", "Test"], check=True)
            subprocess.run(["git", "-C", str(root), "add", "test"], check=True)
            subprocess.run(["git", "-C", str(root), "commit", "-qm", "tests"], check=True)
            checkout = subprocess.check_output(["git", "-C", str(root), "rev-parse", "HEAD"], text=True).strip()
            manifest_path = root / "manifest.json"
            manifest_path.write_text(json.dumps(flutter_test_shards.build_manifest(files, {}, 6, checkout)), encoding="utf-8")
            events_path = root / "events.jsonl"
            all_skipped = complete(skipped=True)
            all_skipped[1]["suite"]["path"] = str(root / "test/a_test.dart")
            events_path.write_text("".join(json.dumps(item) + "\n" for item in all_skipped), encoding="utf-8")
            verified = subprocess.run([
                "python3", "tool/ci/flutter_test_shards.py", "verify", "--root", str(root),
                "--manifest", str(manifest_path), "--events", str(events_path), "--shard", "0",
            ], capture_output=True, text=True)
            self.assertEqual(verified.returncode, 0, verified.stderr)
            self.assertIn("0 passed, 1 skipped", verified.stdout)
        with self.assertRaisesRegex(flutter_test_shards.ShardError, "error event"):
            flutter_test_shards.verify_events(complete()[:-1] + [event("error", testID=1, error="bad"), complete()[-1]], ["test/a_test.dart"], "/x")

    def test_verify_rejects_lifecycle_and_field_omissions(self):
        for bad in (
            [event("done", success=False)],
            [event("start"), event("suite", suite={"id": 0, "path": "/x/test/a_test.dart"}), event("allSuites", count=1), event("done", success=True)],
            complete() + [event("print")],
            [dict(complete()[0], time=None)],
            complete()[:3] + [dict(complete()[3], time=21002)] + complete()[4:],
        ):
            with self.assertRaises(flutter_test_shards.ShardError):
                flutter_test_shards.verify_events(bad, ["test/a_test.dart"], "/x")

    def test_verify_rejects_duplicate_test_completion_and_missing_visible_tests(self):
        stream = complete()[:-1]
        duplicate = stream + [event("testDone", testID=1, hidden=False, skipped=False, result="success"), complete()[-1]]
        with self.assertRaisesRegex(flutter_test_shards.ShardError, "unknown or completed"):
            flutter_test_shards.verify_events(duplicate, ["test/a_test.dart"], "/x")
        hidden = complete(hidden=True)
        with self.assertRaisesRegex(flutter_test_shards.ShardError, "no completed visible"):
            flutter_test_shards.verify_events(hidden, ["test/a_test.dart"], "/x")

    def test_manifest_validation_checks_exact_current_partition(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            (root / "test").mkdir()
            (root / "test/a_test.dart").write_text("", encoding="utf-8")
            manifest = flutter_test_shards.build_manifest(["test/a_test.dart"], {}, 1, self.source_sha)
            self.assertIs(flutter_test_shards.validate_manifest(manifest, root, self.source_sha), manifest)
            manifest["shards"][0]["files"].append("test/missing_test.dart")
            with self.assertRaises(flutter_test_shards.ShardError):
                flutter_test_shards.validate_manifest(manifest, root, self.source_sha)

    def test_aggregate_rejects_mismatched_dependency_fingerprints(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            (root / "test").mkdir()
            files = [f"test/{name}_test.dart" for name in "abcdef"]
            for path in files:
                (root / path).write_text("", encoding="utf-8")
            for plugin_id, version in (("dye2.reaplugin", "1.2.3"), ("shot-upload.reaplugin", "0.2.4"), ("dcamp.reaplugin", "0.1.2"), ("auto-flow-cal.reaplugin", "2.1.1")):
                plugin = root / "assets/plugins" / plugin_id
                plugin.mkdir(parents=True)
                (plugin / "manifest.json").write_text(json.dumps({"id": plugin_id, "version": version}), encoding="utf-8")
                (plugin / "plugin.js").write_text("createPlugin();", encoding="utf-8")
            manifest = flutter_ci_provenance.attach_manifest_provenance(
                flutter_test_shards.build_manifest(files, {}, 6, self.source_sha),
                root, self.source_sha, "workflow", "c" * 40, 42, 1, "b" * 40)
            self.assertIn(
                "auto-flow-cal.reaplugin",
                manifest["provenance"]["dependencies"],
            )
            statuses = {name: "success" for name in ("contribution-policy", "manifest", "static", "shard-matrix")}
            valid_static = flutter_ci_provenance.build_receipt(manifest, "static", True, root=root)
            valid_receipts = [valid_static]
            for index in range(6):
                receipt = flutter_ci_provenance.build_receipt(manifest, f"shard-{index}", True, root=root)
                receipt.update({"shard": index, "suite_count": 1, "visible_test_count": 1,
                                "successful_test_count": 1, "skipped_test_count": 0})
                valid_receipts.append(receipt)
            passed, message = flutter_test_shards.aggregate_status(
                statuses, range(6), valid_receipts, self.source_sha, manifest=manifest)
            self.assertTrue(passed, message)

            fingerprint_mismatch = [dict(receipt) for receipt in valid_receipts]
            fingerprint_mismatch[1]["dependency_fingerprint"] = "0" * 64
            passed, message = flutter_test_shards.aggregate_status(
                statuses, range(6), fingerprint_mismatch, self.source_sha, manifest=manifest)
            self.assertFalse(passed)
            self.assertIn("dependency_fingerprint", message)

            for field, value, diagnostic in (
                ("suite_count", 2, "suite count does not match manifest assignment"),
                ("visible_test_count", True, "has no visible test count"),
                ("visible_test_count", 0, "has no visible test count"),
                ("successful_test_count", True, "has no successful_test_count"),
                ("skipped_test_count", -1, "has no skipped_test_count"),
                ("visible_test_count", 3, "visible count does not equal passed plus skipped"),
            ):
                malformed = [dict(receipt) for receipt in valid_receipts]
                malformed[1][field] = value
                if field == "visible_test_count" and value == 3:
                    malformed[1]["successful_test_count"] = 1
                    malformed[1]["skipped_test_count"] = 1
                with self.subTest(field=field, value=value):
                    passed, message = flutter_test_shards.aggregate_status(
                        statuses, range(6), malformed, self.source_sha, manifest=manifest)
                    self.assertFalse(passed)
                    self.assertIn(diagnostic, message)

    def test_aggregate_requires_exact_success_receipts_and_matching_sha(self):
        statuses = {name: "success" for name in ("contribution-policy", "manifest", "static", "shard-matrix")}
        receipts = [{"version": 1, "shard": i, "success": True, "source_sha": self.source_sha, "suite_count": 1, "visible_test_count": 1, "successful_test_count": 1, "skipped_test_count": 0} for i in range(2)]
        self.assertTrue(flutter_test_shards.aggregate_status(statuses, range(2), receipts, self.source_sha)[0])
        self.assertFalse(flutter_test_shards.aggregate_status(statuses, range(2), receipts[:1], self.source_sha)[0])
        self.assertFalse(flutter_test_shards.aggregate_status({**statuses, "static": "cancelled"}, range(2), receipts, self.source_sha)[0])
        self.assertFalse(flutter_test_shards.aggregate_status(statuses, range(2), [{**receipts[0], "source_sha": "b" * 40}, receipts[1]], self.source_sha)[0])

    def test_exact_selected_receipt_path_requires_static_and_ignores_old_extra(self):
        jobs = {"Flutter static checks": {"run_id": 42, "run_attempt": 2}}
        with tempfile.TemporaryDirectory() as directory:
            with self.assertRaisesRegex(flutter_test_shards.ShardError, "selected receipt"):
                flutter_test_shards.select_receipt_artifacts(directory, 42, jobs, 0)

    def test_subprocess_run_preserves_exact_argv(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            (root / "test").mkdir()
            names = ("a weird;name", "b", "c", "d", "e", "f", "zquote'\"")
            files = [f"test/{name}_test.dart" for name in names]
            for path in files:
                (root / path).write_text("", encoding="utf-8")
            subprocess.run(["git", "init", "-q", str(root)], check=True)
            subprocess.run(["git", "-C", str(root), "config", "user.email", "test@example.invalid"], check=True)
            subprocess.run(["git", "-C", str(root), "config", "user.name", "Test"], check=True)
            subprocess.run(["git", "-C", str(root), "add", "test"], check=True)
            subprocess.run(["git", "-C", str(root), "commit", "-qm", "tests"], check=True)
            source_sha = subprocess.check_output(["git", "-C", str(root), "rev-parse", "HEAD"], text=True).strip()
            manifest_path = root / "manifest.json"
            args_path = root / "argv"
            command = [
                "python3", "tool/ci/flutter_test_shards.py", "run", "--root", str(root),
                "--manifest", str(manifest_path), "--events", str(root / "events"), "--shard", "0", "--",
                "python3", "-c", "import sys,json; open(sys.argv[1],'w').write(json.dumps(sys.argv[2:]))", str(args_path),
            ]
            seven = flutter_test_shards.build_manifest(files, {}, 7, source_sha)
            manifest_path.write_text(json.dumps(seven), encoding="utf-8")
            result = subprocess.run(command, capture_output=True, text=True)
            self.assertIn("manifest must contain exactly 6 shards", result.stderr)
            self.assertFalse(args_path.exists())
            manifest = flutter_test_shards.build_manifest(files, {}, 6, source_sha)
            manifest_path.write_text(json.dumps(manifest), encoding="utf-8")
            subprocess.run(command, check=True)
            self.assertEqual(json.loads(args_path.read_text()), [files[0], files[-1]])

    def test_workflow_aggregate_guard_and_pinned_download(self):
        workflow = Path(".github/workflows/pr-checks.yml").read_text(encoding="utf-8")
        aggregate = workflow.split("  flutter-aggregate:\n", 1)[1].split("  build-smoke:\n", 1)[0]
        self.assertIn("needs: [contribution-policy, flutter, flutter-manifest, flutter-shard]", aggregate)
        self.assertIn("if: always()", aggregate)
        self.assertIn("pattern: flutter-ci-manifest-${{ github.run_id }}-*", aggregate)
        self.assertIn("pattern: flutter-ci-receipt-${{ github.run_id }}-*", aggregate)
        self.assertIn("actions/download-artifact@v8", aggregate)
        self.assertIn("--jobs-url", aggregate)
        for name in ("contribution-policy", "static", "manifest", "shard-matrix"):
            self.assertIn(f'--status "{name}=', aggregate)

    def test_private_aggregate_reads_all_attempts_without_passing_auth_to_tests(self):
        workflow = Path(".github/workflows/pr-checks.yml").read_text(encoding="utf-8")
        aggregate = workflow.split("  flutter-aggregate:\n", 1)[1].split("  build-smoke:\n", 1)[0]
        self.assertIn("      actions: read", aggregate)
        self.assertIn("      contents: read", aggregate)
        self.assertIn("persist-credentials: false", aggregate)
        fetch, enforce = aggregate.split("      - name: Enforce complete Flutter aggregate", 1)
        self.assertIn("if: github.event.repository.private", fetch)
        self.assertIn("GH_TOKEN: ${{ github.token }}", fetch)
        self.assertNotIn("GH_TOKEN", enforce)
        self.assertIn("PRIVATE_REPOSITORY: ${{ github.event.repository.private }}", enforce)
        self.assertIn('if [[ "$PRIVATE_REPOSITORY" == true ]]; then', enforce)
        self.assertIn('jobs=(--jobs-file "$RUNNER_TEMP/flutter-jobs.json")', enforce)
        self.assertIn('"${jobs[@]}"', enforce)

    def test_private_job_snapshot_pagination(self):
        workflow = Path(".github/workflows/pr-checks.yml").read_text(encoding="utf-8")
        step = workflow.split("      - name: Read private workflow jobs\n", 1)[1].split("      - name:", 1)[0]
        script = step.split("        run: |\n", 1)[1]
        with tempfile.TemporaryDirectory() as directory:
            snapshot = Path(directory) / "flutter-jobs.json"
            env = {
                "PATH": os.environ["PATH"], "RUNNER_TEMP": directory,
                "GITHUB_REPOSITORY": "owner/private", "GITHUB_RUN_ID": "42",
            }

            def fetch(pages, exit_code=0):
                stub = """gh() {
                    [[ "$*" == "api --paginate repos/owner/private/actions/runs/42/jobs?filter=all&per_page=100" ]] || return 2
                    printf '%s' "$PAGES"
                    return "$EXIT_CODE"
                }
                """
                return subprocess.run(
                    ["bash", "-eo", "pipefail", "-c", stub + script],
                    env={**env, "PAGES": "\n".join(map(json.dumps, pages)), "EXIT_CODE": str(exit_code)},
                    capture_output=True, text=True,
                )

            pages = [{"total_count": 2, "jobs": [{"id": i}]} for i in (12, 13)]
            result = fetch(pages)
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertEqual(json.loads(snapshot.read_text()), {"total_count": 2, "jobs": [{"id": 12}, {"id": 13}]})
            self.assertNotEqual(fetch(pages, exit_code=1).returncode, 0)
            self.assertNotEqual(fetch(pages[:1]).returncode, 0)
            self.assertNotEqual(fetch([pages[0], {"total_count": 3, "jobs": [{"id": 13}]}]).returncode, 0)
            self.assertNotEqual(fetch([]).returncode, 0)

    def test_manifest_artifact_layout_is_fail_closed_and_attempt_exact(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            root.mkdir(exist_ok=True)
            flat = root / "flutter-manifest.json"
            flat.write_text("{}", encoding="utf-8")
            self.assertEqual(
                flutter_test_shards._select_manifest_artifact(root, 42, 1), flat)
            (root / "extra.txt").write_text("unexpected", encoding="utf-8")
            with self.assertRaisesRegex(flutter_test_shards.ShardError, "mixed with named entries"):
                flutter_test_shards._select_manifest_artifact(root, 42, 1)
            flat.unlink()
            (root / "extra.txt").unlink()
            flat.symlink_to(root / "missing-target.json")
            with self.assertRaisesRegex(flutter_test_shards.ShardError, "root manifest artifact is not a regular file"):
                flutter_test_shards._select_manifest_artifact(root, 42, 1)
            flat.unlink()
            (root / "flutter-ci-manifest-42-1").mkdir()
            (root / "flutter-ci-manifest-2-1").mkdir()
            with self.assertRaisesRegex(flutter_test_shards.ShardError, "unexpected entry"):
                flutter_test_shards._select_manifest_artifact(root, 42, 1)
            (root / "flutter-ci-manifest-2-1").rmdir()
            selected = root / "flutter-ci-manifest-42-2"
            selected.mkdir()
            (selected / "flutter-manifest.json").write_text("{}", encoding="utf-8")
            self.assertEqual(
                flutter_test_shards._select_manifest_artifact(root, 42, 2),
                selected / "flutter-manifest.json")
            selected_file = selected / "flutter-manifest.json"
            selected_file.unlink()
            selected_file.symlink_to(flat)
            with self.assertRaisesRegex(flutter_test_shards.ShardError, "not a regular file"):
                flutter_test_shards._select_manifest_artifact(root, 42, 2)
            selected_file.unlink()
            selected.rmdir()
            with self.assertRaisesRegex(flutter_test_shards.ShardError, "no fallback"):
                flutter_test_shards._select_manifest_artifact(root, 42, 2)

    def test_fresh_execution_after_unsuccessful_history_requires_current_artifacts(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            names = ["Flutter static checks", "Flutter test shard 0"]
            jobs = []
            for index, name in enumerate(names, 1):
                for attempt, conclusion in ((1, "cancelled"), (2, "skipped")):
                    jobs.append({"id": index * 10 + attempt, "run_id": 42, "name": name,
                                 "run_attempt": attempt, "head_sha": "b" * 40,
                                 "status": "completed", "conclusion": conclusion})
                jobs.append({"id": index * 10 + 3, "run_id": 42, "name": name,
                             "run_attempt": 3, "head_sha": "b" * 40,
                             "status": "completed", "conclusion": "success",
                             "created_at": "2026-01-01T00:00:00Z",
                             "started_at": "2026-01-01T00:00:01Z",
                             "completed_at": "2026-01-01T00:00:02Z", "runner_id": index,
                             "steps": [{"name": "run", "number": 1, "status": "completed",
                                        "conclusion": "success", "started_at": "2026-01-01T00:00:01Z",
                                        "completed_at": "2026-01-01T00:00:02Z"}]})
            jobs.append({"id": 99, "run_id": 42, "name": "Analyze / test", "run_attempt": 3,
                         "head_sha": "b" * 40, "status": "in_progress", "conclusion": None})
            latest = flutter_ci_provenance.validate_job_snapshot(
                jobs, {"Analyze / test", *names}, "b" * 40, "Analyze / test",
                expected_run_id=42, expected_run_attempt=3)
            for suffix, role in (("static", "static"), ("0", "shard-0")):
                artifact = root / f"flutter-ci-receipt-42-1-{suffix}"
                artifact.mkdir()
                (artifact / "receipt.json").write_text(json.dumps({"job": role}), encoding="utf-8")
            with self.assertRaisesRegex(flutter_test_shards.ShardError, "selected receipt"):
                flutter_test_shards.select_receipt_artifacts(root, 42, latest, 1)
            for suffix, role in (("static", "static"), ("0", "shard-0")):
                artifact = root / f"flutter-ci-receipt-42-3-{suffix}"
                artifact.mkdir()
                (artifact / "receipt.json").write_text(json.dumps({"job": role}), encoding="utf-8")
            _, selected = flutter_test_shards.select_receipt_artifacts(root, 42, latest, 1)
            self.assertEqual(selected, {"static": {"run_id": 42, "run_attempt": 3},
                                        "shard-0": {"run_id": 42, "run_attempt": 3}})

    def test_aggregate_cli_reuses_selected_successes_from_previous_attempt(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            (root / "test").mkdir()
            files = [f"test/{name}_test.dart" for name in "abcdef"]
            for path in files:
                (root / path).write_text("", encoding="utf-8")
            for plugin_id, version in (("dye2.reaplugin", "1.2.3"), ("shot-upload.reaplugin", "0.2.4"), ("dcamp.reaplugin", "0.1.2"), ("auto-flow-cal.reaplugin", "2.1.1")):
                plugin = root / "assets/plugins" / plugin_id
                plugin.mkdir(parents=True)
                (plugin / "manifest.json").write_text(json.dumps({"id": plugin_id, "version": version}), encoding="utf-8")
                (plugin / "plugin.js").write_text("createPlugin();", encoding="utf-8")
            subprocess.run(["git", "init", "-q", str(root)], check=True)
            subprocess.run(["git", "-C", str(root), "config", "user.email", "test@example.invalid"], check=True)
            subprocess.run(["git", "-C", str(root), "config", "user.name", "Test"], check=True)
            subprocess.run(["git", "-C", str(root), "add", "."], check=True)
            subprocess.run(["git", "-C", str(root), "commit", "-qm", "fixture"], check=True)
            checkout = subprocess.check_output(["git", "-C", str(root), "rev-parse", "HEAD"], text=True).strip()
            base = flutter_test_shards.build_manifest(files, {}, 6, checkout)
            manifest = flutter_ci_provenance.attach_manifest_provenance(
                base, root, checkout, "repo/.github/workflows/pr-checks.yml@refs/pull/1/merge",
                "c" * 40, 42, 1, "b" * 40)
            manifest_root = root / "manifests"
            manifest_root.mkdir()
            artifact_manifest = manifest_root / "flutter-ci-manifest-42-1"
            (manifest_root / "flutter-manifest.json").write_text(json.dumps(manifest), encoding="utf-8")
            receipts_root = root / "receipts"
            for suffix, job in [("static", "static"), *[(str(i), f"shard-{i}") for i in range(6)]]:
                artifact = receipts_root / f"flutter-ci-receipt-42-1-{suffix}"
                artifact.mkdir(parents=True)
                receipt = flutter_ci_provenance.build_receipt(manifest, job, True, root=root, run_id=42, run_attempt=1)
                if job.startswith("shard-"):
                    receipt.update({"shard": int(suffix), "suite_count": 1, "visible_test_count": 1, "successful_test_count": 1, "skipped_test_count": 0})
                (artifact / "receipt.json").write_text(json.dumps(receipt), encoding="utf-8")
            stale = receipts_root / "flutter-ci-receipt-42-2-static"
            stale.mkdir(parents=True)
            (stale / "receipt.json").write_text(json.dumps({"success": False}), encoding="utf-8")
            jobs = []
            producer_names = ["Flutter test manifest", "Flutter static checks", *(f"Flutter test shard {i}" for i in range(6))]
            for job_id, name in [(1, "Flutter test manifest"), (2, "Flutter static checks"), *((3 + i, f"Flutter test shard {i}") for i in range(6)), (20, "Analyze / test")]:
                job = {"id": job_id, "run_id": 42, "name": name, "run_attempt": 1,
                       "head_sha": "b" * 40, "status": "completed", "conclusion": "success"}
                if name in producer_names:
                    job.update({"created_at": "2026-01-01T00:00:00Z", "started_at": "2026-01-01T00:00:01Z",
                                "completed_at": "2026-01-01T00:00:02Z", "runner_id": 1,
                                "steps": [{"name": "run", "number": 1, "status": "completed", "conclusion": "success",
                                           "started_at": "2026-01-01T00:00:01Z", "completed_at": "2026-01-01T00:00:02Z"}]})
                    jobs.append(job)
                    jobs.append({**job, "id": 100 + job_id, "run_attempt": 2,
                                 "created_at": "2026-01-01T00:00:03Z"})
                else:
                    jobs.append(job)
            jobs.append({"id": 30, "run_id": 42, "name": "Analyze / test", "run_attempt": 2, "head_sha": "b" * 40, "status": "in_progress", "conclusion": None})
            jobs_path = root / "jobs.json"
            jobs_path.write_text(json.dumps({"total_count": len(jobs), "jobs": jobs}), encoding="utf-8")
            event_path = root / "event.json"
            event_path.write_text(json.dumps({"pull_request": {"head": {"sha": "b" * 40}}}), encoding="utf-8")
            env = {**os.environ, "GITHUB_RUN_ID": "42", "GITHUB_RUN_ATTEMPT": "2",
                   "GITHUB_WORKFLOW_REF": "repo/.github/workflows/pr-checks.yml@refs/pull/1/merge",
                   "GITHUB_WORKFLOW_SHA": "c" * 40}
            command = [
                "python3", "tool/ci/flutter_test_shards.py", "aggregate", "--receipts", str(receipts_root),
                "--shards", "6", "--status", "contribution-policy=success", "--status", "static=success",
                "--status", "manifest=success", "--status", "shard-matrix=success", "--manifest", str(manifest_root),
                "--root", str(root), "--jobs-file", str(jobs_path), "--event", str(event_path), "--workflow-sha", "c" * 40,
            ]
            result = subprocess.run(command, capture_output=True, text=True, env=env)
            self.assertEqual(result.returncode, 0, result.stderr + result.stdout)

            static_copy = next(job for job in jobs if job["name"] == "Flutter static checks" and job["run_attempt"] == 2)
            for conclusion in ("failure", "cancelled"):
                static_copy["conclusion"] = conclusion
                jobs_path.write_text(json.dumps({"total_count": len(jobs), "jobs": jobs}), encoding="utf-8")
                rejected_state = subprocess.run(command, capture_output=True, text=True, env=env)
                self.assertNotEqual(rejected_state.returncode, 0)
                self.assertIn("latest execution", rejected_state.stderr)
            static_copy["conclusion"] = "success"
            jobs_path.write_text(json.dumps({"total_count": len(jobs), "jobs": jobs}), encoding="utf-8")

            static_original = next(job for job in jobs if job["name"] == "Flutter static checks" and job["run_attempt"] == 1)
            jobs.remove(static_original)
            jobs_path.write_text(json.dumps({"total_count": len(jobs), "jobs": jobs}), encoding="utf-8")
            missing_copy_history = subprocess.run(command, capture_output=True, text=True, env=env)
            self.assertNotEqual(missing_copy_history.returncode, 0)
            self.assertIn("preceding copy", missing_copy_history.stderr)
            jobs.insert(2, static_original)
            jobs_path.write_text(json.dumps({"total_count": len(jobs), "jobs": jobs}), encoding="utf-8")

            mismatched = flutter_ci_provenance.attach_manifest_provenance(
                base, root, checkout, "repo/.github/workflows/pr-checks.yml@refs/pull/1/merge",
                "c" * 40, 42, 2, "b" * 40)
            (manifest_root / "flutter-manifest.json").write_text(json.dumps(mismatched), encoding="utf-8")
            mismatch = subprocess.run(command, capture_output=True, text=True, env=env)
            self.assertNotEqual(mismatch.returncode, 0)
            self.assertIn("manifest provenance attempt does not match selected manifest job", mismatch.stderr)
            (manifest_root / "flutter-manifest.json").write_text(json.dumps(manifest), encoding="utf-8")
            artifact_manifest.mkdir(parents=True)
            (artifact_manifest / "flutter-manifest.json").write_text(
                (manifest_root / "flutter-manifest.json").read_text(encoding="utf-8"), encoding="utf-8")
            (manifest_root / "flutter-manifest.json").unlink()
            for suffix, field, value, diagnostic in (
                ("static", "manifest_run_id", 42.0, "receipt manifest_run_id must be a positive integer"),
                ("0", "manifest_run_attempt", True, "receipt manifest_run_attempt must be a positive integer"),
            ):
                receipt_path = receipts_root / f"flutter-ci-receipt-42-1-{suffix}" / "receipt.json"
                valid_receipt = json.loads(receipt_path.read_text(encoding="utf-8"))
                malformed_receipt = dict(valid_receipt)
                malformed_receipt[field] = value
                receipt_path.write_text(json.dumps(malformed_receipt), encoding="utf-8")
                rejected_manifest_run_value = subprocess.run(command, capture_output=True, text=True, env=env)
                self.assertNotEqual(rejected_manifest_run_value.returncode, 0)
                self.assertIn(diagnostic, rejected_manifest_run_value.stderr)
                receipt_path.write_text(json.dumps(valid_receipt), encoding="utf-8")
            for suffix in ("static", *(str(i) for i in range(6))):
                receipt_path = receipts_root / f"flutter-ci-receipt-42-1-{suffix}" / "receipt.json"
                valid_receipt = json.loads(receipt_path.read_text(encoding="utf-8"))
                for invalid_version in ("missing", 999, True, "1"):
                    malformed_receipt = dict(valid_receipt)
                    if invalid_version == "missing":
                        del malformed_receipt["version"]
                    else:
                        malformed_receipt["version"] = invalid_version
                    receipt_path.write_text(json.dumps(malformed_receipt), encoding="utf-8")
                    rejected_version = subprocess.run(command, capture_output=True, text=True, env=env)
                    self.assertNotEqual(rejected_version.returncode, 0)
                    self.assertIn("receipt version must be integer 1", rejected_version.stderr)
                receipt_path.write_text(json.dumps(valid_receipt), encoding="utf-8")

            malformed_base = flutter_test_shards.build_manifest([files[0]], {}, 1, checkout)
            malformed = flutter_ci_provenance.attach_manifest_provenance(
                malformed_base, root, checkout, "repo/.github/workflows/pr-checks.yml@refs/pull/1/merge",
                "c" * 40, 42, 1, "b" * 40)
            (artifact_manifest / "flutter-manifest.json").write_text(json.dumps(malformed), encoding="utf-8")
            old_receipts = [{"version": 1, "shard": index, "success": True, "source_sha": checkout,
                             "suite_count": 1, "visible_test_count": 1, "successful_test_count": 1,
                             "skipped_test_count": 0} for index in range(6)]
            statuses = {name: "success" for name in ("contribution-policy", "manifest", "static", "shard-matrix")}
            self.assertTrue(flutter_test_shards.aggregate_status(statuses, range(6), old_receipts, checkout)[0])
            self.assertFalse(flutter_test_shards.aggregate_status(
                statuses, range(6), old_receipts, checkout, malformed)[0])
            rejected = subprocess.run(command, capture_output=True, text=True, env=env)
            self.assertNotEqual(rejected.returncode, 0)
            self.assertIn("test inventory", rejected.stderr)
            (artifact_manifest / "flutter-manifest.json").write_text(json.dumps(manifest), encoding="utf-8")
            shard_zero_copy = next(job for job in jobs if job["name"] == "Flutter test shard 0" and job["run_attempt"] == 2)
            jobs.remove(shard_zero_copy)
            shard_zero = next(job for job in jobs if job["name"] == "Flutter test shard 0" and job["run_attempt"] == 1)
            shard_zero["run_attempt"] = 2
            jobs_path.write_text(json.dumps({"total_count": len(jobs), "jobs": jobs}), encoding="utf-8")
            flat_manifest = json.loads((artifact_manifest / "flutter-manifest.json").read_text(encoding="utf-8"))
            (artifact_manifest / "flutter-manifest.json").unlink()
            artifact_manifest.rmdir()
            (manifest_root / "flutter-manifest.json").write_text(json.dumps(flat_manifest), encoding="utf-8")
            partial = subprocess.run(command, capture_output=True, text=True, env=env)
            self.assertNotEqual(partial.returncode, 0)
            self.assertIn("selected receipt", partial.stderr)

            rerun_manifest = flutter_ci_provenance.attach_manifest_provenance(
                base, root, checkout, "repo/.github/workflows/pr-checks.yml@refs/pull/1/merge",
                "c" * 40, 42, 2, "b" * 40)
            (manifest_root / "flutter-manifest.json").unlink()
            prior_artifact = manifest_root / "flutter-ci-manifest-42-1"
            prior_artifact.mkdir()
            rerun_artifact = manifest_root / "flutter-ci-manifest-42-2"
            rerun_artifact.mkdir()
            (rerun_artifact / "flutter-manifest.json").write_text(json.dumps(rerun_manifest), encoding="utf-8")
            for suffix in ("static", *(str(i) for i in range(6))):
                old_artifact = receipts_root / f"flutter-ci-receipt-42-1-{suffix}"
                new_artifact = receipts_root / f"flutter-ci-receipt-42-2-{suffix}"
                new_artifact.mkdir(parents=True, exist_ok=True)
                (new_artifact / "receipt.json").write_text(
                    (old_artifact / "receipt.json").read_text(encoding="utf-8"), encoding="utf-8")
            jobs = [job for job in jobs if not (job["name"] != "Analyze / test" and job["run_attempt"] == 2 and job["id"] >= 100)]
            for job in jobs:
                if job["name"] != "Analyze / test":
                    job["run_attempt"] = 2
            jobs_path.write_text(json.dumps({"total_count": len(jobs), "jobs": jobs}), encoding="utf-8")
            rerun = subprocess.run([
                "python3", "tool/ci/flutter_test_shards.py", "aggregate", "--receipts", str(receipts_root),
                "--shards", "6", "--status", "contribution-policy=success", "--status", "static=success",
                "--status", "manifest=success", "--status", "shard-matrix=success", "--manifest", str(manifest_root),
                "--root", str(root), "--jobs-file", str(jobs_path), "--event", str(event_path), "--workflow-sha", "c" * 40,
            ], capture_output=True, text=True, env=env)
            self.assertNotEqual(rerun.returncode, 0)
            self.assertIn("manifest_generation", rerun.stderr)


if __name__ == "__main__":
    unittest.main()
