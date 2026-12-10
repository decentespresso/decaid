import contextlib
import io
import tempfile
import unittest
from pathlib import Path

from check_repo_map import main


ROOT = Path(__file__).resolve().parents[2]


def run_check(map_path=None):
    arguments = [] if map_path is None else [str(map_path)]
    stdout = io.StringIO()
    stderr = io.StringIO()
    with contextlib.redirect_stdout(stdout), contextlib.redirect_stderr(stderr):
        result = main(arguments)
    return result, stdout.getvalue(), stderr.getvalue()


class RepoMapCheckTest(unittest.TestCase):
    def write_map(self, directory, text):
        path = Path(directory) / "AI_REPO_MAP.md"
        path.write_text(text, encoding="utf-8")
        return path

    def test_repository_map_passes(self):
        result, stdout, stderr = run_check()
        self.assertEqual(result, 0, stderr)
        self.assertIn("passed", stdout)

    def test_existing_files_and_directories_are_accepted(self):
        text = "\n".join((
            "| Route | `doc/AI_REPO_MAP.md` |",
            "| Directory | `lib/src/services/database/daos/` |",
            "| Leading dot | `.agents/skills/decent-review/SKILL.md` |",
            "| Hyphenated | `doc/device-notes/bengle.md` |",
            "| Dot slash | `./lib/main.dart` |",
            "| Bundle file | `assets/plugins/decent-profile.reaplugin/manifest.json` |",
        ))
        with tempfile.TemporaryDirectory() as directory:
            result, stdout, stderr = run_check(self.write_map(directory, text))
        self.assertEqual(result, 0, stderr)

    def test_fixture_references_resolve_against_repository_root(self):
        with tempfile.TemporaryDirectory() as directory:
            self.assertFalse(Path(directory, "tool/ci/check_repo_map.py").exists())
            result, stdout, stderr = run_check(
                self.write_map(directory, "Checker: `tool/ci/check_repo_map.py`\n")
            )
        self.assertEqual(result, 0, stderr)

    def test_non_path_spans_are_ignored(self):
        text = "\n".join((
            "```sh",
            "flutter test test/path/to/test.dart",
            "```",
            "Command snippet `scripts/sb-dev.sh start` is not a path.",
            "External link [decaid](https://github.com/decentespresso/decaid) and `https://example.com/a/b`.",
            "Absolute `/usr/local/bin/tool` and `~/work/repo/lib/main.dart`.",
            "Basename hints `app_database.dart` and `plugin_host.dart`.",
            "Wildcards `lib/src/**/*.dart` and `examples/plugins/*/plugin.js`.",
            "Placeholders `lib/src/<feature>/file.dart` and `assets/plugins/{dye2,shot}.reaplugin/`.",
            "Symbols `Workflow.fromJson()` and files `Makefile`.",
        ))
        with tempfile.TemporaryDirectory() as directory:
            result, stdout, stderr = run_check(self.write_map(directory, text))
        self.assertEqual(result, 0, stderr)

    def test_glob_bracket_spans_are_not_paths(self):
        text = "\n".join((
            "Glob spans `doc/[ab]/file.md` and `lib/src/[a-z]/handler.dart`.",
            "Glob with star `examples/plugins/[a-z]*/plugin.js`.",
        ))
        with tempfile.TemporaryDirectory() as directory:
            result, stdout, stderr = run_check(self.write_map(directory, text))
        self.assertEqual(result, 0, stderr)

    def test_traversal_spans_are_not_repository_paths(self):
        text = "\n".join((
            "Outside the repository: `../outside/file.md`.",
            "Escaping relatively: `doc/../../escape.md`.",
        ))
        with tempfile.TemporaryDirectory() as directory:
            result, stdout, stderr = run_check(self.write_map(directory, text))
        self.assertEqual(result, 0, stderr)

    def test_command_snippet_spans_are_not_paths(self):
        text = "\n".join((
            "Chained `scripts/task.sh;exit` is a command.",
            "Redirected `scripts/fetch.sh>build/log.txt` is a command.",
            "Piped `scripts/run.sh|tee/out.txt` is a command.",
        ))
        with tempfile.TemporaryDirectory() as directory:
            result, stdout, stderr = run_check(self.write_map(directory, text))
        self.assertEqual(result, 0, stderr)

    def test_fence_closes_only_with_the_opening_marker(self):
        text = "\n".join((
            "~~~sh",
            "```",
            "fenced `lib/src/daos/` is not a path reference",
            "```",
            "~~~",
            "After the fence `doc/AI_REPO_MAP.md` is checked.",
        ))
        with tempfile.TemporaryDirectory() as directory:
            result, stdout, stderr = run_check(self.write_map(directory, text))
        self.assertEqual(result, 0, stderr)

    def test_fence_closes_only_with_at_least_the_opening_length(self):
        text = "\n".join((
            "````markdown",
            "```sh",
            "nested `lib/src/daos/` is not a path reference",
            "```",
            "`````",
            "After the fence `doc/AI_REPO_MAP.md` is checked.",
        ))
        with tempfile.TemporaryDirectory() as directory:
            result, stdout, stderr = run_check(self.write_map(directory, text))
        self.assertEqual(result, 0, stderr)

    def test_inline_tick_runs_are_balanced(self):
        text = "\n".join((
            "Quoted literal ``outer `lib/src/daos/` outer`` is one span.",
            "Paired ``lib/src/daos/` and `doc/REPO_MAP.md`` stays literal.",
        ))
        with tempfile.TemporaryDirectory() as directory:
            result, stdout, stderr = run_check(self.write_map(directory, text))
        self.assertEqual(result, 0, stderr)

    def test_balanced_multi_tick_span_is_still_checked(self):
        text = "Missing ``lib/src/daos/`` in a double-tick span.\n"
        with tempfile.TemporaryDirectory() as directory:
            result, _, stderr = run_check(self.write_map(directory, text))
        self.assertEqual(result, 1)
        self.assertIn("lib/src/daos/", stderr)

    def test_missing_concrete_paths_fail_and_are_named(self):
        missing = (
            "lib/src/database/app_database.dart",
            "lib/src/daos/",
            "lib/src/services/crashlytics_error_filter.dart",
        )
        for path in missing:
            with self.subTest(path=path), tempfile.TemporaryDirectory() as directory:
                result, _, stderr = run_check(
                    self.write_map(directory, f"Database work: `{path}`\n")
                )
                self.assertEqual(result, 1)
                self.assertIn(path, stderr)

    def test_trailing_slash_requires_a_directory(self):
        with tempfile.TemporaryDirectory() as directory:
            result, _, stderr = run_check(
                self.write_map(directory, "Docs: `doc/AI_REPO_MAP.md/`\n")
            )
        self.assertEqual(result, 1)
        self.assertIn("doc/AI_REPO_MAP.md/", stderr)

    def test_map_line_number_is_reported(self):
        with tempfile.TemporaryDirectory() as directory:
            result, _, stderr = run_check(
                self.write_map(directory, "intro\n\nmissing: `lib/src/daos/`\n")
            )
        self.assertEqual(result, 1)
        self.assertIn(":3:", stderr)

    def test_missing_map_fails_closed(self):
        with tempfile.TemporaryDirectory() as directory:
            absent = Path(directory) / "AI_REPO_MAP.md"
            result, _, stderr = run_check(absent)
        self.assertEqual(result, 1)
        self.assertIn("repo map not found", stderr)


if __name__ == "__main__":
    unittest.main()
