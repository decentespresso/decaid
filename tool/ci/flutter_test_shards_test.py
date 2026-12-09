#!/usr/bin/env python3

import json
import os
import subprocess
import tempfile
import unittest
from pathlib import Path

import flutter_test_shards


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

    def test_aggregate_requires_exact_success_receipts_and_matching_sha(self):
        statuses = {name: "success" for name in ("contribution-policy", "manifest", "static", "shard-matrix")}
        receipts = [{"version": 1, "shard": i, "success": True, "source_sha": self.source_sha, "suite_count": 1, "visible_test_count": 1, "successful_test_count": 1, "skipped_test_count": 0} for i in range(2)]
        self.assertTrue(flutter_test_shards.aggregate_status(statuses, range(2), receipts, self.source_sha)[0])
        self.assertFalse(flutter_test_shards.aggregate_status(statuses, range(2), receipts[:1], self.source_sha)[0])
        self.assertFalse(flutter_test_shards.aggregate_status({**statuses, "static": "cancelled"}, range(2), receipts, self.source_sha)[0])
        self.assertFalse(flutter_test_shards.aggregate_status(statuses, range(2), [{**receipts[0], "source_sha": "b" * 40}, receipts[1]], self.source_sha)[0])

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
        self.assertIn("pattern: flutter-test-receipt-*", aggregate)
        self.assertIn("actions/download-artifact@v8", aggregate)
        for name in ("contribution-policy", "static", "manifest", "shard-matrix"):
            self.assertIn(f'--status "{name}=', aggregate)


if __name__ == "__main__":
    unittest.main()
