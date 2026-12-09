#!/usr/bin/env python3

import hashlib
import json
import tempfile
import unittest
from pathlib import Path
from unittest import mock

import flutter_ci_provenance as provenance


class FlutterCiProvenanceTest(unittest.TestCase):
    def make_plugins(self, root, dye_version="1.2.3", shot_version="0.2.4", dcamp_version="0.1.2"):
        plugins = root / "assets/plugins"
        for plugin_id, version in (
            ("dye2.reaplugin", dye_version),
            ("shot-upload.reaplugin", shot_version),
            ("dcamp.reaplugin", dcamp_version),
        ):
            directory = plugins / plugin_id
            directory.mkdir(parents=True)
            (directory / "manifest.json").write_text(
                json.dumps({"id": plugin_id, "version": version}), encoding="utf-8"
            )
            (directory / "plugin.js").write_text("createPlugin();\n", encoding="utf-8")

    def manifest(self):
        return {
            "version": 1,
            "shard_count": 6,
            "source_sha": "a" * 40,
            "files": ["test/a_test.dart"],
            "shards": [{"index": 0, "files": ["test/a_test.dart"]}],
        }

    def test_measurement_is_stable_and_rejects_symlink(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            self.make_plugins(root)
            (root / "assets/plugins/dye2.reaplugin/nested").mkdir()
            (root / "assets/plugins/dye2.reaplugin/nested/data").write_text("data", encoding="utf-8")
            first = provenance.measure_plugins(root)
            (root / "assets/plugins/dye2.reaplugin/plugin.js").write_text("createPlugin('changed');\n", encoding="utf-8")
            self.assertNotEqual(first["plugins"]["dye2.reaplugin"]["content_sha256"],
                                provenance.measure_plugins(root)["plugins"]["dye2.reaplugin"]["content_sha256"])
            (root / "assets/plugins/dye2.reaplugin/link").symlink_to("plugin.js")
            with self.assertRaisesRegex(provenance.ProvenanceError, "symlink"):
                provenance.measure_plugins(root)

    def test_manifest_provenance_and_receipt_carry_exact_fingerprint(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            self.make_plugins(root)
            result = provenance.attach_manifest_provenance(
                self.manifest(), root, checkout_sha="a" * 40,
                workflow_ref="decentespresso/decaid/.github/workflows/pr-checks.yml@refs/pull/1/merge",
                workflow_sha="c" * 40, run_id=42, run_attempt=3, head_sha="b" * 40,
            )
            self.assertEqual(result["provenance"]["run_id"], 42)
            self.assertEqual(result["provenance"]["run_attempt"], 3)
            self.assertEqual(result["provenance"]["checkout_sha"], "a" * 40)
            self.assertEqual(result["provenance"]["head_sha"], "b" * 40)
            self.assertEqual(result["provenance"]["workflow_sha"], "c" * 40)
            self.assertTrue(result["provenance"]["generation"])
            receipt = provenance.build_receipt(result, "static", success=True, root=root, run_id=42, run_attempt=4)
            self.assertEqual(receipt["dependency_fingerprint"], result["provenance"]["dependency_fingerprint"])
            self.assertEqual(receipt["run_attempt"], 4)
            self.assertEqual(receipt["manifest_run_attempt"], 3)
            self.assertEqual(receipt["dependencies"], result["provenance"]["dependencies"])
            (root / "assets/plugins/dye2.reaplugin/plugin.js").write_text("changed", encoding="utf-8")
            with self.assertRaisesRegex(provenance.ProvenanceError, "success receipt dependency"):
                provenance.build_receipt(result, "static", success=True, root=root)
            self.assertEqual(receipt["manifest_generation"], result["provenance"]["generation"])
            newer = provenance.attach_manifest_provenance(
                self.manifest(), root, checkout_sha="a" * 40, workflow_ref="workflow",
                workflow_sha="c" * 40, run_id=42, run_attempt=4, head_sha="b" * 40)
            old_receipt = provenance.build_receipt(result, "shard-0", success=True)
            with self.assertRaisesRegex(provenance.ProvenanceError, "manifest_generation"):
                provenance.validate_receipts([old_receipt], newer, {"shard-0": {"run_id": 42, "run_attempt": 4}})
            parent_old = provenance.build_receipt(newer, "shard-0", success=True, run_id=42, run_attempt=3)
            with self.assertRaisesRegex(provenance.ProvenanceError, "predates"):
                provenance.validate_receipts([parent_old], newer, {"shard-0": {"run_id": 42, "run_attempt": 3}})

    def test_receipt_mismatch_and_newer_failed_job_fail_closed(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            self.make_plugins(root)
            manifest = provenance.attach_manifest_provenance(
                self.manifest(), root, checkout_sha="a" * 40,
                workflow_ref="workflow", workflow_sha="c" * 40, run_id=42, run_attempt=1, head_sha="b" * 40,
            )
            receipt = provenance.build_receipt(manifest, "shard-0", success=True)
            jobs = [
                {"id": 1, "name": "Flutter test shard 0", "run_attempt": 1,
                 "head_sha": "b" * 40, "status": "completed", "conclusion": "success"},
                {"id": 2, "name": "Flutter test shard 0", "run_attempt": 2,
                 "head_sha": "b" * 40, "status": "completed", "conclusion": "failure"},
                {"id": 3, "name": "Analyze / test", "run_attempt": 2,
                 "head_sha": "b" * 40, "status": "in_progress", "conclusion": None},
            ]
            with self.assertRaisesRegex(provenance.ProvenanceError, "latest execution"):
                provenance.validate_job_snapshot(jobs, {"Flutter test shard 0", "Analyze / test"}, "b" * 40, "Analyze / test")
            for conclusion in ("cancelled", "skipped"):
                newest = [dict(job) for job in jobs]
                newest[1]["conclusion"] = conclusion
                with self.subTest(conclusion=conclusion), self.assertRaisesRegex(provenance.ProvenanceError, "latest execution"):
                    provenance.validate_job_snapshot(newest, {"Flutter test shard 0", "Analyze / test"}, "b" * 40, "Analyze / test")
            receipt["dependency_fingerprint"] = "0" * 64
            with self.assertRaisesRegex(provenance.ProvenanceError, "fingerprint"):
                provenance.validate_receipts([receipt], manifest, {"shard-0": receipt})

    def test_job_snapshot_requires_live_run_and_current_attempt(self):
        jobs = [
            {"id": 1, "run_id": 42, "name": "Flutter static checks", "run_attempt": 1,
             "head_sha": "b" * 40, "status": "completed", "conclusion": "success"},
            {"id": 2, "run_id": 42, "name": "Analyze / test", "run_attempt": 1,
             "head_sha": "b" * 40, "status": "completed", "conclusion": "failure"},
            {"id": 3, "run_id": 42, "name": "Analyze / test", "run_attempt": 2,
             "head_sha": "b" * 40, "status": "in_progress", "conclusion": None},
        ]
        latest = provenance.validate_job_snapshot(
            jobs, {"Flutter static checks", "Analyze / test"}, "b" * 40,
            "Analyze / test", expected_run_id=42, expected_run_attempt=2)
        self.assertEqual(latest["Analyze / test"]["run_attempt"], 2)
        with self.assertRaisesRegex(provenance.ProvenanceError, "wrong run_id"):
            provenance.validate_job_snapshot(
                [{**jobs[0], "run_id": 43}], {"Flutter static checks"}, "b" * 40,
                "Flutter static checks", expected_run_id=42)
        with self.assertRaisesRegex(provenance.ProvenanceError, "newer than current"):
            provenance.validate_job_snapshot(
                [{**jobs[0], "run_attempt": 3}], {"Flutter static checks"}, "b" * 40,
                "Flutter static checks", expected_run_attempt=2)

    def test_job_snapshot_rejects_duplicate_and_out_of_context_jobs(self):
        jobs = [
            {"id": 1, "name": "Analyze / test", "run_attempt": 1,
             "head_sha": "b" * 40, "status": "in_progress", "conclusion": None},
            {"id": 1, "name": "Analyze / test", "run_attempt": 1,
             "head_sha": "b" * 40, "status": "in_progress", "conclusion": None},
        ]
        with self.assertRaisesRegex(provenance.ProvenanceError, "duplicate"):
            provenance.validate_job_snapshot(jobs, {"Analyze / test"}, "b" * 40, "Analyze / test")
        with self.assertRaisesRegex(provenance.ProvenanceError, "head_sha"):
            provenance.validate_job_snapshot(
                [{**jobs[0], "id": 2, "head_sha": "c" * 40}],
                {"Analyze / test"}, "b" * 40, "Analyze / test")


if __name__ == "__main__":
    unittest.main()
