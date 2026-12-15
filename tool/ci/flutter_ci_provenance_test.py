#!/usr/bin/env python3

import hashlib
import json
import tempfile
import unittest
from pathlib import Path
from unittest import mock


FIXTURE = Path(__file__).parent / "fixtures/flutter_jobs_reuse.json"

import flutter_ci_provenance as provenance


class FlutterCiProvenanceTest(unittest.TestCase):
    def make_plugins(self, root, dye_version="1.2.3", shot_version="0.2.4", dcamp_version="0.1.2",
                     auto_flow_version="2.1.1"):
        plugins = root / "assets/plugins"
        for plugin_id, version in (
            ("dye2.reaplugin", dye_version),
            ("shot-upload.reaplugin", shot_version),
            ("dcamp.reaplugin", dcamp_version),
            ("auto-flow-cal.reaplugin", auto_flow_version),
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
            measured = provenance.measure_plugins(root)
            self.assertEqual(measured["plugins"]["auto-flow-cal.reaplugin"]["version"], "2.1.1")
            (root / "assets/plugins/auto-flow-cal.reaplugin/plugin.js").write_text(
                "createPlugin('changed');\n", encoding="utf-8")
            self.assertNotEqual(
                measured["plugins"]["auto-flow-cal.reaplugin"]["content_sha256"],
                provenance.measure_plugins(root)["plugins"]["auto-flow-cal.reaplugin"]["content_sha256"])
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
            {"id": 4, "run_id": 42, "name": "Flutter static checks", "run_attempt": 2,
             "head_sha": "b" * 40, "status": "completed", "conclusion": "success",
             "created_at": "2026-01-01T00:00:00Z", "started_at": "2026-01-01T00:00:01Z",
             "completed_at": "2026-01-01T00:00:02Z", "runner_id": 1,
             "steps": [{"name": "run", "number": 1, "status": "completed", "conclusion": "success",
                        "started_at": "2026-01-01T00:00:01Z", "completed_at": "2026-01-01T00:00:02Z"}]},
            {"id": 2, "run_id": 42, "name": "Analyze / test", "run_attempt": 1,
             "head_sha": "b" * 40, "status": "completed", "conclusion": "failure"},
            {"id": 3, "run_id": 42, "name": "Analyze / test", "run_attempt": 2,
             "head_sha": "b" * 40, "status": "in_progress", "conclusion": None},
        ]
        latest = provenance.validate_job_snapshot(
            jobs, {"Flutter static checks", "Analyze / test"}, "b" * 40,
            "Analyze / test", expected_run_id=42)
        self.assertEqual(latest["Analyze / test"]["run_attempt"], 2)
        with self.assertRaisesRegex(provenance.ProvenanceError, "wrong run_id"):
            provenance.validate_job_snapshot(
                [{**jobs[0], "run_id": 43}], {"Flutter static checks"}, "b" * 40,
                "Flutter static checks", expected_run_id=42)
        with self.assertRaisesRegex(provenance.ProvenanceError, "newer than current"):
            provenance.validate_job_snapshot(
                [{**jobs[0], "run_attempt": 3}], {"Flutter static checks"}, "b" * 40,
                "Flutter static checks", expected_run_attempt=2)

    def test_captured_reuse_fixture_resolves_copy_rows_to_original_execution(self):
        fixture = json.loads(FIXTURE.read_text(encoding="utf-8"))
        expected_names = {"Flutter test manifest", "Flutter static checks", "Analyze / test",
                          *(f"Flutter test shard {index}" for index in range(6))}
        for job in fixture["jobs"]:
            if job["name"] == "Analyze / test" and job["run_attempt"] == 2:
                job["status"] = "in_progress"
                job["conclusion"] = None
        old_latest = {}
        for job in fixture["jobs"]:
            old_latest[job["name"]] = max(
                (candidate for candidate in fixture["jobs"] if candidate["name"] == job["name"]),
                key=lambda candidate: (candidate["run_attempt"], candidate["id"]),
            )
        self.assertEqual(old_latest["Flutter static checks"]["run_attempt"], 2)
        latest = provenance.validate_job_snapshot(
            fixture["jobs"], expected_names, "a" * 40, "Analyze / test",
            expected_run_id=48329470707, expected_run_attempt=2)
        maintenance = provenance.validate_job_snapshot(
            fixture["jobs"], expected_names, "a" * 40, "Analyze / test",
            expected_run_id=48329470707)
        self.assertEqual(maintenance["Flutter static checks"]["run_attempt"], 1)
        self.assertEqual(latest["Analyze / test"]["run_attempt"], 2)
        self.assertEqual(latest["Flutter test shard 0"]["run_attempt"], 2)
        for name in ("Flutter test manifest", "Flutter static checks",
                     *(f"Flutter test shard {index}" for index in range(1, 6))):
            self.assertEqual(latest[name]["run_attempt"], 1)

    def test_current_success_without_execution_metadata_fails_closed(self):
        jobs = [
            {"id": 1, "run_id": 42, "name": "Flutter static checks", "run_attempt": 2,
             "head_sha": "b" * 40, "status": "completed", "conclusion": "success"},
            {"id": 2, "run_id": 42, "name": "Analyze / test", "run_attempt": 2,
             "head_sha": "b" * 40, "status": "in_progress", "conclusion": None},
        ]
        with self.assertRaisesRegex(provenance.ProvenanceError, "missing execution metadata"):
            provenance.validate_job_snapshot(
                jobs, {"Flutter static checks", "Analyze / test"}, "b" * 40,
                "Analyze / test", expected_run_id=42, expected_run_attempt=2)
        with self.assertRaisesRegex(provenance.ProvenanceError, "missing execution metadata"):
            provenance.validate_job_snapshot(
                jobs, {"Flutter static checks", "Analyze / test"}, "b" * 40,
                "Analyze / test", expected_run_id=42)

    def test_missing_current_producer_view_fails_closed(self):
        jobs = [
            {"id": 1, "run_id": 42, "name": "Flutter static checks", "run_attempt": 1,
             "head_sha": "b" * 40, "status": "completed", "conclusion": "success"},
            {"id": 2, "run_id": 42, "name": "Analyze / test", "run_attempt": 2,
             "head_sha": "b" * 40, "status": "in_progress", "conclusion": None},
        ]
        with self.assertRaisesRegex(provenance.ProvenanceError, "current run attempt"):
            provenance.validate_job_snapshot(
                jobs, {"Flutter static checks", "Analyze / test"}, "b" * 40,
                "Analyze / test", expected_run_id=42, expected_run_attempt=2)

    def test_copy_history_must_be_contiguous_and_valid(self):
        fixture = json.loads(FIXTURE.read_text(encoding="utf-8"))
        expected_names = {"Flutter test manifest", "Flutter static checks", "Analyze / test",
                          *(f"Flutter test shard {index}" for index in range(6))}
        for job in fixture["jobs"]:
            if job["name"] == "Analyze / test" and job["run_attempt"] == 2:
                job["status"] = "in_progress"
                job["conclusion"] = None
        copied = [dict(job) for job in fixture["jobs"]]
        static_rows = [job for job in copied if job["name"] == "Flutter static checks"]
        static_rows[-1]["runner_id"] = 0
        with self.assertRaisesRegex(provenance.ProvenanceError, "runner"):
            provenance.validate_job_snapshot(
                copied, expected_names, "a" * 40, "Analyze / test",
                expected_run_id=48329470707, expected_run_attempt=2)

        copied = [dict(job) for job in fixture["jobs"]]
        copied = [job for job in copied if not (
            job["name"] == "Flutter static checks" and job["run_attempt"] == 1)]
        with self.assertRaisesRegex(provenance.ProvenanceError, "preceding"):
            provenance.validate_job_snapshot(
                copied, expected_names, "a" * 40, "Analyze / test",
                expected_run_id=48329470707, expected_run_attempt=2)

        overlap = json.loads(FIXTURE.read_text(encoding="utf-8"))
        for job in overlap["jobs"]:
            if job["name"] == "Analyze / test" and job["run_attempt"] == 2:
                job["status"] = "in_progress"
                job["conclusion"] = None
            if job["name"] == "Flutter test shard 0" and job["run_attempt"] == 1:
                job["conclusion"] = "success"
            if job["name"] == "Flutter test shard 0" and job["run_attempt"] == 2:
                job.update({"created_at": "2026-12-09T14:54:00Z", "started_at": "2026-12-09T14:55:52Z",
                            "completed_at": "2026-12-09T15:02:00Z"})
        with self.assertRaisesRegex(provenance.ProvenanceError, "overlaps"):
            provenance.validate_job_snapshot(
                overlap["jobs"], expected_names, "a" * 40, "Analyze / test",
                expected_run_id=48329470707, expected_run_attempt=2)

    def test_copy_execution_requires_monotonic_creation_and_nonzero_interval(self):
        fixture = json.loads(FIXTURE.read_text(encoding="utf-8"))
        expected_names = {"Flutter test manifest", "Flutter static checks", "Analyze / test",
                          *(f"Flutter test shard {index}" for index in range(6))}
        for job in fixture["jobs"]:
            if job["name"] == "Analyze / test" and job["run_attempt"] == 2:
                job["status"] = "in_progress"
                job["conclusion"] = None
        copied = json.loads(json.dumps(fixture["jobs"]))
        prior = next(job for job in copied if job["name"] == "Flutter static checks" and job["run_attempt"] == 1)
        current = next(job for job in copied if job["name"] == "Flutter static checks" and job["run_attempt"] == 2)
        prior.update({"created_at": "2026-12-09T15:00:05Z", "started_at": "2026-12-09T15:00:06Z",
                      "completed_at": "2026-12-09T15:00:07Z"})
        current.update({"created_at": "2026-12-09T15:00:04Z", "started_at": "2026-12-09T15:00:02Z",
                        "completed_at": "2026-12-09T15:00:03Z"})
        for step in prior["steps"]:
            step.update({"started_at": "2026-12-09T15:00:06Z", "completed_at": "2026-12-09T15:00:07Z"})
        for step in current["steps"]:
            step.update({"started_at": "2026-12-09T15:00:02Z", "completed_at": "2026-12-09T15:00:03Z"})
        with self.assertRaisesRegex(provenance.ProvenanceError, "creation timestamps"):
            provenance.validate_job_snapshot(
                copied, expected_names, "a" * 40, "Analyze / test",
                expected_run_id=48329470707, expected_run_attempt=2)

        copied = json.loads(json.dumps(fixture["jobs"]))
        current = next(job for job in copied if job["name"] == "Flutter static checks" and job["run_attempt"] == 2)
        current["completed_at"] = current["started_at"]
        with self.assertRaisesRegex(provenance.ProvenanceError, "nonzero execution interval"):
            provenance.validate_job_snapshot(
                copied, expected_names, "a" * 40, "Analyze / test",
                expected_run_id=48329470707, expected_run_attempt=2)

    def test_copy_step_identity_and_range_are_validated_in_both_rows(self):
        fixture = json.loads(FIXTURE.read_text(encoding="utf-8"))
        expected_names = {"Flutter test manifest", "Flutter static checks", "Analyze / test",
                          *(f"Flutter test shard {index}" for index in range(6))}
        for job in fixture["jobs"]:
            if job["name"] == "Analyze / test" and job["run_attempt"] == 2:
                job["status"] = "in_progress"
                job["conclusion"] = None
        malformed = json.loads(json.dumps(fixture["jobs"]))
        for job in malformed:
            if job["name"] == "Flutter static checks":
                for step in job["steps"]:
                    step["number"] = 1
        with self.assertRaisesRegex(provenance.ProvenanceError, "step number"):
            provenance.validate_job_snapshot(
                malformed, expected_names, "a" * 40, "Analyze / test",
                expected_run_id=48329470707, expected_run_attempt=2)

        malformed = json.loads(json.dumps(fixture["jobs"]))
        for job in malformed:
            if job["name"] == "Flutter static checks":
                job["steps"][0]["started_at"] = "2026-12-09T14:56:23Z"
        with self.assertRaisesRegex(provenance.ProvenanceError, "execution range"):
            provenance.validate_job_snapshot(
                malformed, expected_names, "a" * 40, "Analyze / test",
                expected_run_id=48329470707, expected_run_attempt=2)

    def test_genuine_execution_rejects_later_created_prior_copy(self):
        def producer(attempt, job_id, created, started, completed):
            return {"id": job_id, "run_id": 42, "name": "Flutter static checks",
                    "run_attempt": attempt, "head_sha": "b" * 40,
                    "status": "completed", "conclusion": "success",
                    "created_at": created, "started_at": started, "completed_at": completed,
                    "runner_id": 1,
                    "steps": [{"name": "run", "number": 1, "status": "completed",
                               "conclusion": "success", "started_at": started,
                               "completed_at": completed}]}

        jobs = [
            producer(1, 1, "2026-01-01T00:00:09Z", "2026-01-01T00:00:10Z", "2026-01-01T00:00:20Z"),
            producer(2, 2, "2026-01-01T00:00:50Z", "2026-01-01T00:00:10Z", "2026-01-01T00:00:20Z"),
            producer(3, 3, "2026-01-01T00:00:29Z", "2026-01-01T00:00:30Z", "2026-01-01T00:00:40Z"),
            producer(4, 4, "2026-01-01T00:00:59Z", "2026-01-01T00:00:30Z", "2026-01-01T00:00:40Z"),
            {"id": 5, "run_id": 42, "name": "Analyze / test", "run_attempt": 4,
             "head_sha": "b" * 40, "status": "in_progress", "conclusion": None},
        ]
        with self.assertRaisesRegex(provenance.ProvenanceError, "creation order"):
            provenance.validate_job_snapshot(
                jobs, {"Flutter static checks", "Analyze / test"}, "b" * 40,
                "Analyze / test", expected_run_id=42, expected_run_attempt=4)

        jobs[1]["created_at"] = "2026-01-01T00:00:25Z"
        latest = provenance.validate_job_snapshot(
            jobs, {"Flutter static checks", "Analyze / test"}, "b" * 40,
            "Analyze / test", expected_run_id=42, expected_run_attempt=4)
        self.assertEqual(latest["Flutter static checks"]["run_attempt"], 3)

    def test_fresh_execution_rejects_backward_prior_success(self):
        def producer(attempt, job_id, created, started, completed):
            return {"id": job_id, "run_id": 42, "name": "Flutter static checks",
                    "run_attempt": attempt, "head_sha": "b" * 40,
                    "status": "completed", "conclusion": "success",
                    "created_at": created, "started_at": started, "completed_at": completed,
                    "runner_id": 1,
                    "steps": [{"name": "run", "number": 1, "status": "completed",
                               "conclusion": "success", "started_at": started,
                               "completed_at": completed}]}
        jobs = [
            producer(1, 1, "2026-01-01T00:00:00Z", "2026-01-01T00:00:10Z", "2026-01-01T00:00:20Z"),
            producer(2, 2, "2026-01-01T00:00:01Z", "2026-01-01T00:00:02Z", "2026-01-01T00:00:03Z"),
            {"id": 3, "run_id": 42, "name": "Analyze / test", "run_attempt": 2,
             "head_sha": "b" * 40, "status": "in_progress", "conclusion": None},
        ]
        with self.assertRaisesRegex(provenance.ProvenanceError, "backward"):
            provenance.validate_job_snapshot(
                jobs, {"Flutter static checks", "Analyze / test"}, "b" * 40,
                "Analyze / test", expected_run_id=42, expected_run_attempt=2)

    def test_unsuccessful_history_does_not_ground_fresh_execution(self):
        jobs = [
            {"id": 1, "run_id": 42, "name": "Flutter static checks", "run_attempt": 1,
             "head_sha": "b" * 40, "status": "completed", "conclusion": "cancelled"},
            {"id": 2, "run_id": 42, "name": "Flutter static checks", "run_attempt": 2,
             "head_sha": "b" * 40, "status": "completed", "conclusion": "skipped"},
            {"id": 3, "run_id": 42, "name": "Flutter static checks", "run_attempt": 3,
             "head_sha": "b" * 40, "status": "completed", "conclusion": "success",
             "created_at": "2026-01-01T00:00:00Z", "started_at": "2026-01-01T00:00:01Z",
             "completed_at": "2026-01-01T00:00:02Z", "runner_id": 1,
             "steps": [{"name": "run", "number": 1, "status": "completed", "conclusion": "success",
                        "started_at": "2026-01-01T00:00:01Z", "completed_at": "2026-01-01T00:00:02Z"}]},
            {"id": 4, "run_id": 42, "name": "Analyze / test", "run_attempt": 3,
             "head_sha": "b" * 40, "status": "in_progress", "conclusion": None},
        ]
        latest = provenance.validate_job_snapshot(
            jobs, {"Flutter static checks", "Analyze / test"}, "b" * 40,
            "Analyze / test", expected_run_id=42, expected_run_attempt=3)
        self.assertEqual(latest["Flutter static checks"]["run_attempt"], 3)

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
