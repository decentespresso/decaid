import contextlib
import io
import subprocess
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

import check_test_time as guard


class WaitExpressionsTest(unittest.TestCase):
    def test_rejects_explicit_waits(self):
        for source in (
            'await Future.delayed(const Duration(milliseconds: 50));',
            'await Future<void>.delayed(delay);',
            'await async.Future<List<int>>.delayed(delay);',
            'sleep(const Duration(seconds: 1));',
            'io.sleep(delay);',
            'await Future /* explanation */ <void> . delayed(delay);',
        ):
            with self.subTest(source=source):
                self.assertEqual(len(guard.new_waits(source, {1})), 1)

    def test_checks_changed_multiline_argument(self):
        source = 'await Future<void>.delayed(\n  const Duration(seconds: 5),\n);'
        self.assertEqual(guard.new_waits(source, {2}), [(1, 'Future<void>.delayed')])

    def test_ignores_unchanged_waits(self):
        source = 'await Future.delayed(delay);\nexpect(result, isTrue);'
        self.assertEqual(guard.new_waits(source, {2}), [])

    def test_allows_zero_yields_and_virtual_equivalents(self):
        for source in (
            'await Future<void>.delayed(Duration.zero);',
            'await Future.delayed(const Duration.zero, callback);',
            'fakeAsync((time) { Timer(const Duration(seconds: 5), callback);\n'
            '  time.elapse(const Duration(seconds: 5)); });',
            'await tester.pump(const Duration(seconds: 5));',
            'await completed.future;',
        ):
            with self.subTest(source=source):
                self.assertEqual(guard.new_waits(source, {1, 2}), [])

    def test_ignores_comments_and_literals(self):
        source = '''// Future.delayed(delay);
/* sleep(delay); */
final a = "Future.delayed(delay)";
final b = r'sleep(delay)';
final c = """Future<void>.delayed(delay)""";
'''
        self.assertEqual(guard.new_waits(source, set(range(1, 8))), [])

    def test_nested_comments_and_escaped_literals_are_not_code(self):
        source = r'''/* outer /* nested */ sleep(delay); */
final text = 'escaped \' Future.delayed(delay)';
await Future<void>.delayed(delay);
'''
        self.assertEqual(guard.new_waits(source, {1, 2, 3}), [(3, 'Future<void>.delayed')])

    def test_comment_only_change_inside_legacy_call_is_not_a_wait_change(self):
        source = 'Future.delayed(\n  // explanation\n  delay,\n);'
        self.assertEqual(guard.new_waits(source, {2}), [])

    def test_requires_exception_at_call_not_file_level(self):
        for source in (
            '// real-time-test: real socket timeout crosses isolate boundary\n'
            'await Future.delayed(delay);',
            'await Future.delayed(delay); // real-time-test: real socket deadline',
        ):
            self.assertEqual(guard.new_waits(source, {2, 1}), [])
        for source in (
            '// real-time-test: \nawait Future.delayed(delay);',
            '// real-time-test: reason\n\nawait Future.delayed(delay);',
            'final text = "// real-time-test: not a comment"; Future.delayed(delay);',
        ):
            with self.subTest(source=source):
                self.assertEqual(len(guard.new_waits(source, {1, 2, 3})), 1)


class GitComparisonTest(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        self.git('init', '-q')
        self.git('config', 'user.email', 'test@example.invalid')
        self.git('config', 'user.name', 'Test fixture')
        self.git('config', 'commit.gpgsign', 'false')
        self.git('config', 'core.hooksPath', str(self.root / '.git/no-hooks'))
        self.write('test/legacy_test.dart', 'await Future.delayed(delay);\n')
        self.write('lib/production.dart', 'void main() {}\n')
        self.commit()
        self.base = self.git('rev-parse', 'HEAD').strip()

    def git(self, *args):
        return subprocess.check_output(
            ['git', '-C', str(self.root), *args], text=True,
            stderr=subprocess.PIPE,
        )

    def write(self, name, text):
        path = self.root / name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(text, encoding='utf-8')

    def commit(self):
        self.git('add', '.')
        self.git('commit', '-qm', 'fixture')

    def run_guard(self, *args):
        output = io.StringIO()
        with patch.object(guard, 'ROOT', self.root), contextlib.redirect_stdout(output), contextlib.redirect_stderr(output):
            status = guard.main([self.base, *args])
        return status, output.getvalue()

    def test_includes_staged_unstaged_and_untracked_tests(self):
        self.write('test/staged_test.dart', 'Future<void>.delayed(delay);\n')
        self.git('add', 'test/staged_test.dart')
        self.write('test/legacy_test.dart', 'await Future.delayed(longerDelay);\n')
        self.write('test/space in name.dart', 'sleep(delay);\n')
        status, output = self.run_guard()
        self.assertEqual(status, 1)
        for name in ('staged_test.dart', 'legacy_test.dart', 'space in name.dart'):
            self.assertIn(name, output)

    def test_clean_legacy_and_production_are_out_of_scope(self):
        self.write('lib/production.dart', 'Future.delayed(delay);\n')
        self.assertEqual(self.run_guard()[0], 0)

    def test_approved_exception_is_narrow(self):
        self.write('test/new_test.dart', '// real-time-test: real socket timeout crosses isolate\nFuture.delayed(delay);\n')
        self.assertEqual(self.run_guard()[0], 0)
        with (self.root / 'test/new_test.dart').open('a') as destination:
            destination.write('sleep(delay);\n')
        self.assertEqual(self.run_guard()[0], 1)

    def test_explicit_head_ignores_worktree_and_untracked_files(self):
        self.write('test/new_test.dart', 'Future.delayed(delay);\n')
        self.commit()
        head = self.git('rev-parse', 'HEAD').strip()
        self.write('test/new_test.dart', 'time.elapse(delay);\n')
        self.write('test/untracked_test.dart', 'sleep(delay);\n')
        status, output = self.run_guard(head)
        self.assertEqual(status, 1)
        self.assertIn('new_test.dart:1', output)
        self.assertNotIn('untracked_test.dart', output)

    def test_uses_merge_base_not_new_base_branch_changes(self):
        self.git('checkout', '-qb', 'feature')
        self.write('test/virtual_test.dart', 'time.elapse(delay);\n')
        self.commit()
        head = self.git('rev-parse', 'HEAD').strip()
        self.git('checkout', '-qb', 'base-advanced', self.base)
        self.write('test/base_only_test.dart', 'Future.delayed(delay);\n')
        self.commit()
        with patch.object(guard, 'ROOT', self.root):
            self.assertEqual(guard.check('base-advanced', head), [])

    def test_rename_retains_legacy_but_checks_added_wait(self):
        self.git('mv', 'test/legacy_test.dart', 'test/renamed_test.dart')
        self.assertEqual(self.run_guard()[0], 0)
        with (self.root / 'test/renamed_test.dart').open('a') as destination:
            destination.write('sleep(delay);\n')
        status, output = self.run_guard()
        self.assertEqual(status, 1)
        self.assertIn('renamed_test.dart:2', output)

    def test_bad_ref_is_input_failure_not_clean_result(self):
        with patch.object(guard, 'ROOT', self.root), contextlib.redirect_stderr(io.StringIO()):
            self.assertEqual(guard.main(['missing-ref']), 2)

    def test_real_wait_fails_and_virtual_control_passes(self):
        self.write('test/new_test.dart', 'await Future.delayed(const Duration(seconds: 5));\n')
        self.assertEqual(self.run_guard()[0], 1)
        self.write('test/new_test.dart', 'fakeAsync((time) {\n  time.elapse(const Duration(seconds: 5));\n});\n')
        self.assertEqual(self.run_guard()[0], 0)


class WorkflowWiringTest(unittest.TestCase):
    def test_guard_is_unconditional_exact_head_and_self_tested(self):
        import yaml

        root = Path(__file__).resolve().parents[2]
        workflow = yaml.load(
            (root / '.github/workflows/pr-checks.yml').read_text(), Loader=yaml.BaseLoader,
        )
        jobs = workflow['jobs']
        steps = jobs['flutter']['steps']
        guard_step = next(step for step in steps if step['name'] == 'Check new test waits')
        self.assertNotIn('if', guard_step)
        self.assertNotIn('continue-on-error', guard_step)
        self.assertEqual(guard_step['env'], {
            'BASE_SHA': '${{ github.event.pull_request.base.sha }}',
            'HEAD_SHA': '${{ github.event.pull_request.head.sha }}',
        })
        self.assertEqual(guard_step['run'], 'python3 tool/ci/check_test_time.py "$BASE_SHA" "$HEAD_SHA"')
        checkout = next(step for step in steps if step.get('uses', '').startswith('actions/checkout@'))
        self.assertEqual(checkout['with']['fetch-depth'], '0')
        setup = next(step for step in steps if step['name'] == 'Set up Flutter')
        self.assertLess(steps.index(checkout), steps.index(guard_step))
        self.assertLess(steps.index(guard_step), steps.index(setup))
        tools = next(step for step in jobs['tools']['steps'] if step['name'] == 'Test Python tools')
        self.assertIn('python3 tool/ci/check_test_time_test.py', tools['run'])


if __name__ == '__main__':
    unittest.main()
