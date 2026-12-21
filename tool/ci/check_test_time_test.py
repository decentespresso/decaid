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

    def test_rejects_record_and_function_type_futures(self):
        for source in (
            "await Future<(int, String)>.delayed(\n  const Duration(seconds: 2),\n  () => (1, 'done'),\n);",
            'Future<int Function(String)>.delayed(delay, callback);',
            'Future<void Function({required int count})>.delayed(delay, callback);',
            'async.Future<List<(int, String)>>.delayed(delay, callback);',
            'Future<({int value, List<(String, bool)> items})>.delayed(delay, callback);',
            'Future<Future<int Function((int, String))>>.delayed(delay, callback);',
            'async.Future<\n  void Function(\n    (int, String), {required List<Future<int Function()>> values}\n  )\n> . delayed(delay, callback);',
        ):
            with self.subTest(source=source):
                self.assertEqual(len(guard.new_waits(source, set(range(1, 10)))), 1)

    def test_generic_spellings_in_non_calls_are_not_waits(self):
        for source in (
            'OtherFuture<(int, String)>.delayed(delay);',
            'async.FutureLike<int Function()>.delayed(delay);',
            'Future<(int, String)>.delayedOther(delay);',
            'Future<int Function()>.delayed;',
            'final text = "Future<(int, String)>.delayed(delay)";',
            "final text = r'Future<int Function()>.delayed(delay)';",
            '// Future<(int, String)>.delayed(delay);',
            '/* Future<int Function()>.delayed(delay); */',
        ):
            with self.subTest(source=source):
                self.assertEqual(guard.new_waits(source, {1}), [])

    def test_generic_closers_and_shift_operators_do_not_conflict(self):
        for source in (
            'Future<List<List<int>>>.delayed(delay, () => [[value >> 1]]);',
            'Future<List<int>>.delayed(delay, () => [value >>> 1]);',
        ):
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

    def baseline(self, source):
        self.write('test/legacy_test.dart', source)
        self.commit()
        self.base = self.git('rev-parse', 'HEAD').strip()

    def test_inline_comment_only_change_retains_legacy_wait(self):
        self.baseline('await Future.delayed(delay); // old explanation\n')
        self.write('test/legacy_test.dart', 'await Future.delayed(delay); // clearer explanation\n')
        self.assertEqual(self.run_guard()[0], 0)

    def test_multiline_comment_only_changes_retain_legacy_wait(self):
        self.baseline('await Future /* old */ <void>.delayed(\n  delay, // old\n  callback,\n);\n')
        self.write('test/legacy_test.dart', '// moved down\nawait Future /* clearer\n /* nested */ explanation */ <void>.delayed(\n  /* new note */ delay, // clearer\n  callback,\n);\n')
        self.assertEqual(self.run_guard()[0], 0)

    def test_expression_edits_are_not_hidden_by_comments(self):
        before = "await Future<String>.delayed(const Duration(seconds: 2), () => 'old'); // old note\n"
        self.baseline(before)
        for after in (
            before.replace('seconds: 2', 'seconds: 3'),
            before.replace("=> 'old'", "=> 'new'"),
            before.replace('<String>', '<Object>'),
            before.replace('<String>', ''),
            before.replace(", () => 'old'", ''),
            before.replace('Future<String>', 'async.Future<String>'),
        ):
            with self.subTest(after=after):
                self.write('test/legacy_test.dart', after.replace('// old note', '// clearer note'))
                self.assertEqual(self.run_guard()[0], 1)

    def test_duration_operator_boundaries_are_meaningful(self):
        for before, after in (
            ('a++ + b', 'a + ++b'),
            ('a-- - b', 'a - --b'),
            ('a++ + b', 'a+/* separator */++b'),
        ):
            with self.subTest(before=before, after=after):
                self.baseline(f'await Future<int>.delayed(Duration(seconds: {before})); // old\n')
                self.write('test/legacy_test.dart', f'await Future<int>.delayed(Duration(seconds: {after})); // clearer\n')
                self.assertEqual(self.run_guard()[0], 1)

    def test_callback_operator_boundaries_are_meaningful(self):
        for before, after in (('a++ + b', 'a + ++b'), ('a-- - b', 'a - --b')):
            with self.subTest(before=before, after=after):
                self.baseline(f'await Future<int>.delayed(delay, () => {before}); // old\n')
                self.write('test/legacy_test.dart', f'await Future<int>.delayed(delay, () => {after}); // clearer\n')
                self.assertEqual(self.run_guard()[0], 1)

    def test_operator_preserving_comment_and_spacing_edits_remain_legacy(self):
        self.baseline('await Future<int>.delayed(delay, () => a++ + b); // old\n')
        for expression in ('a+++b', 'a++/* same tokens */+b'):
            with self.subTest(expression=expression):
                self.write('test/legacy_test.dart', f'await Future<int>.delayed(delay, () => {expression}); // clearer\n')
                self.assertEqual(self.run_guard()[0], 0)

    def test_comments_between_generic_closers_remain_legacy(self):
        self.baseline('await Future<List<List<int>>>.delayed(delay); // old\n')
        self.write('test/legacy_test.dart', 'await Future<List<List<int>/* inner */>/* outer */>.delayed(delay); // clearer\n')
        self.assertEqual(self.run_guard()[0], 0)

    def test_new_wait_cannot_hide_behind_comment_changes(self):
        self.baseline('await Future.delayed(delay); // old\n')
        for added in ('sleep(delay);', 'await Future.delayed(delay);',
                      'Future<(int, String)>.delayed(delay, callback);'):
            with self.subTest(added=added):
                self.write('test/legacy_test.dart', f'await Future.delayed(delay); {added} // clearer\n')
                status, output = self.run_guard()
                self.assertEqual(status, 1)
                self.assertEqual(output.count('added/edited'), 1)

    def test_unrelated_code_on_wait_line_does_not_modify_legacy_wait(self):
        self.baseline('await Future.delayed(delay); final value = 1; // old\n')
        self.write('test/legacy_test.dart', 'await Future.delayed(delay); final value = 2; // clearer\n')
        self.assertEqual(self.run_guard()[0], 0)

    def test_original_line_numbers_survive_comment_insertion(self):
        self.baseline('await Future.delayed(delay); // old\n')
        self.write('test/legacy_test.dart', '// header\n/* multiline\n explanation */\nawait Future.delayed(delay); // clearer\n\nFuture<int Function()>.delayed(delay, callback);\n')
        status, output = self.run_guard()
        self.assertEqual(status, 1)
        self.assertIn('legacy_test.dart:6:', output)
        self.assertEqual(output.count('added/edited'), 1)

    def test_copied_legacy_file_is_new_code(self):
        self.write('test/copied_test.dart', (self.root / 'test/legacy_test.dart').read_text())
        status, output = self.run_guard()
        self.assertEqual(status, 1)
        self.assertIn('copied_test.dart:1:', output)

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
