import json
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

import yaml

from check_native_serial_tests import check_events


class NativeSerialEvidenceTests(unittest.TestCase):
    def events(self, *, skipped=False, success=True, result='success'):
        return [
            {'type': 'start', 'time': 0},
            {'type': 'suite', 'suite': {'id': 0, 'path': '/work/test/native_test.dart'}},
            {'type': 'testStart', 'time': 1, 'test': {'id': 1, 'name': 'native behavior', 'suiteID': 0}},
            {'type': 'testDone', 'time': 2, 'testID': 1, 'result': result, 'skipped': skipped, 'hidden': False},
            {'type': 'done', 'time': 3, 'success': success},
        ]

    def test_native_job_covers_feature_targets_and_builds_its_fixture(self):
        root = Path(__file__).resolve().parents[2]
        workflow = yaml.load((root / '.github/workflows/pr-checks.yml').read_text(), Loader=yaml.BaseLoader)
        self.assertNotIn('branches', workflow['on']['pull_request'])
        steps = workflow['jobs']['native-serial']['steps']
        names = [step.get('name') for step in steps]
        self.assertLess(names.index('Build matching native library'), names.index('Run native serial suites without skips'))
        native = next(step['run'] for step in steps if step.get('name') == 'Run native serial suites without skips')
        for required in ('set -euo pipefail', 'tool/serial_test/run_pty.py', '--machine', 'tool/ci/check_native_serial_tests.py'):
            self.assertIn(required, native)
        stub = next(step['run'] for step in steps if step.get('name') == 'Stub bundled skins')
        with tempfile.TemporaryDirectory() as directory:
            subprocess.run(['bash', '-euo', 'pipefail', '-c', stub], cwd=directory, check=True)
            self.assertEqual(json.loads((Path(directory) / 'assets/bundled_skins/manifest.json').read_text()), ['stub-skin'])

    def test_cli_allows_native_diagnostics_but_rejects_malformed_records(self):
        checker = Path(__file__).with_name('check_native_serial_tests.py')
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / 'events.json'
            records = '\n'.join(json.dumps(event) for event in self.events())
            path.write_text('native diagnostic\n[]\n' + records + '\n')
            result = subprocess.run([sys.executable, str(checker), str(path), 'test/native_test.dart'], capture_output=True)
            self.assertEqual(result.returncode, 0, result.stderr)
            path.write_text(records + '\n{broken event\n')
            result = subprocess.run([sys.executable, str(checker), str(path), 'test/native_test.dart'], capture_output=True)
            self.assertNotEqual(result.returncode, 0)

    def test_executed_native_case_passes(self):
        self.assertEqual(check_events(self.events(), 'test/native_test.dart')['successful'], 1)

    def test_green_but_skipped_native_case_fails(self):
        with self.assertRaisesRegex(ValueError, 'skipped'):
            check_events(self.events(skipped=True), 'test/native_test.dart')

    def test_passed_case_cannot_hide_a_skipped_case(self):
        events = self.events()
        events[-1:-1] = [
            {'type': 'testStart', 'time': 2, 'test': {'id': 2, 'name': 'skipped native case', 'suiteID': 0}},
            {'type': 'testDone', 'time': 2, 'testID': 2, 'result': 'success', 'skipped': True, 'hidden': False},
        ]
        with self.assertRaisesRegex(ValueError, 'skipped'):
            check_events(events, 'test/native_test.dart')

    def test_unfinished_case_cannot_hide_behind_another_pass(self):
        events = self.events()
        events.insert(-1, {'type': 'testStart', 'time': 2, 'test': {'id': 2, 'name': 'unfinished native case', 'suiteID': 0}})
        with self.assertRaises(ValueError):
            check_events(events, 'test/native_test.dart')

    def test_failed_empty_incomplete_and_wrong_suite_fail(self):
        for events, suite in [
            (self.events(success=False), 'test/native_test.dart'),
            (self.events(result='failure'), 'test/native_test.dart'),
            ([], 'test/native_test.dart'),
            (self.events()[:-1], 'test/native_test.dart'),
            (self.events(), 'test/other_test.dart'),
        ]:
            with self.subTest(events=events, suite=suite), self.assertRaises(ValueError):
                check_events(events, suite)


if __name__ == '__main__':
    unittest.main()
