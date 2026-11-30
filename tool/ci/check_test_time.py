#!/usr/bin/env python3
"""Reject added explicit waits in Dart tests; see doc/AI_TESTING_NOTES.md."""

import argparse
import difflib
import re
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
NON_CODE = re.compile(
    r"(?P<comment>//[^\n]*)|(?P<block>/\*)"
    r"|r?'''[\s\S]*?'''|r?\"\"\"[\s\S]*?\"\"\""
    r"|r'[^']*'|r\"[^\"]*\""
    r"|'(?:\\.|[^'\\])*'|\"(?:\\.|[^\"\\])*\"",
    re.DOTALL,
)
WAIT = re.compile(r"\b(?:Future\s*(?:<[\w\s.,?<>\[\]]+>)?\s*\.\s*delayed|sleep)\s*\(")
ZERO = re.compile(r"(?:const\s+)?Duration\s*\.\s*zero\s*(?:,|$)")
EXCEPTION = re.compile(r"//\s*real-time-test:\s*\S")


def new_waits(source, added_lines):
    comments = {}

    # shortcut: spelling-based, not Dart zone/alias analysis; use an AST if that becomes necessary.
    code = list(source)
    cursor = 0
    while match := NON_CODE.search(source, cursor):
        start, end = match.span()
        if match.group('comment'):
            comments[source.count('\n', 0, start) + 1] = match[0]
        if match.group('block'):
            depth = 1
            while depth:
                delimiter = re.search(r'/\*|\*/', source[end:])
                if delimiter is None:
                    end = len(source)
                    break
                depth += 1 if delimiter[0] == '/*' else -1
                end += delimiter.end()
        code[start:end] = re.sub(r'[^\n]', ' ', source[start:end])
        cursor = end
    code = ''.join(code)
    added_lines = {n for n, text in enumerate(code.splitlines(), 1) if n in added_lines and text.strip()}
    findings = []
    for match in WAIT.finditer(code):
        end = match.end()
        depth = 1
        while depth and end < len(code):
            depth += (code[end] == '(') - (code[end] == ')')
            end += 1
        line = code.count('\n', 0, match.start()) + 1
        last_line = code.count('\n', 0, end) + 1
        if not added_lines.intersection(range(line, last_line + 1)):
            continue
        if ZERO.match(code[match.end():end - 1].strip()):
            continue
        if any(EXCEPTION.search(comments.get(n, '')) for n in (line - 1, line)):
            continue
        name = re.sub(r'\s+', '', code[match.start():match.end() - 1])
        findings.append((line, name))
    return findings


def check(base, head=None, root=None):
    root = Path(root) if root is not None else ROOT

    def git(*args):
        return subprocess.check_output(
            ['git', '-C', str(root), *args], encoding='utf-8', stderr=subprocess.PIPE,
        )

    ancestor = git('merge-base', base, head or 'HEAD').strip()
    revisions = [ancestor] + ([head] if head else [])
    names = iter(git(
        'diff', '--no-ext-diff', '--no-textconv', '--name-status', '-z',
        '--find-renames', '--diff-filter=AMRT', *revisions, '--', 'test/',
    ).split('\0'))
    sources = {}
    for status in names:
        if not status:
            continue
        old_path = next(names)
        path = next(names) if status.startswith('R') else old_path
        if not path.startswith('test/') or not path.endswith('.dart'):
            continue
        before = '' if status == 'A' else git('show', f'{ancestor}:{old_path}')
        after = git('show', f'{head}:{path}') if head else (root / path).read_text(encoding='utf-8')
        sources[path] = (before, after)
    if head is None:
        for path in git('ls-files', '-z', '--others', '--exclude-standard', '--', 'test/').split('\0'):
            if path.endswith('.dart'):
                sources[path] = ('', (root / path).read_text(encoding='utf-8'))
    findings = []
    for path, (before, after) in sources.items():
        added_lines = set()
        for tag, _, _, start, end in difflib.SequenceMatcher(
            None, before.splitlines(), after.splitlines(), autojunk=False,
        ).get_opcodes():
            if tag in ('insert', 'replace'):
                added_lines.update(range(start + 1, end + 1))
        findings.extend((path, line, name) for line, name in new_waits(after, added_lines))
    return findings


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('base', help='PR target ref (compared from merge base)')
    parser.add_argument('head', nargs='?', help='exact PR head; omit to include local edits/untracked tests')
    args = parser.parse_args(argv)
    try:
        findings = check(args.base, args.head)
    except (OSError, UnicodeError, subprocess.CalledProcessError) as error:
        print(f'Test-time check input error: {error}', file=sys.stderr)
        return 2
    for path, line, name in findings:
        print(f'{path}:{line}: added/edited {name} wait; use virtual time or an approved // real-time-test: reason')
    if findings:
        return 1
    print('Test-time check passed: no new explicit waits in Dart tests.')
    return 0


if __name__ == '__main__':
    raise SystemExit(main())
