#!/usr/bin/env python3
"""Reject added explicit waits in Dart tests; see doc/AI_TESTING_NOTES.md."""

import argparse
import difflib
import re
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
# Keep closing angles separate so comments between generic closers do not change types.
OPERATORS = (
    '>>>=', '<<=', '>>=', '~/=', '??=', '...?', '?..', '...',
    '++', '--', '=>', '==', '!=', '>=', '<=', '&&', '||', '<<',
    '~/', '+=', '-=', '*=', '/=', '%=', '&=', '|=', '^=', '??', '?.', '..',
)
TOKEN = re.compile(
    r"(?P<comment>//[^\n]*)|(?P<block>/\*)"
    r"|r?'''[\s\S]*?'''|r?\"\"\"[\s\S]*?\"\"\""
    r"|r'[^']*'|r\"[^\"]*\""
    r"|'(?:\\.|[^'\\])*'|\"(?:\\.|[^\"\\])*\""
    r"|(?:[^\W\d]|\$)[\w$]*|\d+(?:\.\d+)?|"
    + '|'.join(re.escape(operator) for operator in sorted(OPERATORS, key=len, reverse=True))
    + r"|\S",
    re.DOTALL,
)
WAIT = re.compile(r"Future|sleep")
EXCEPTION = re.compile(r"//\s*real-time-test:\s*\S")


def dart_tokens(source):
    tokens, comments = [], {}
    cursor = 0
    while match := TOKEN.search(source, cursor):
        cursor = match.end()
        if match.group('comment'):
            comments[source.count('\n', 0, match.start()) + 1] = match[0]
        elif match.group('block'):
            depth = 1
            while depth:
                delimiter = re.search(r'/\*|\*/', source[cursor:])
                if delimiter is None:
                    cursor = len(source)
                    break
                depth += 1 if delimiter[0] == '/*' else -1
                cursor += delimiter.end()
        else:
            tokens.append(match)
    return tokens, comments


def balanced_end(values, start, generic=False):
    pairs = {'(': ')', '[': ']', '{': '}'}
    if generic:
        pairs['<'] = '>'
    stack = []
    for index in range(start, len(values)):
        value = values[index]
        if value in pairs:
            stack.append(pairs[value])
        elif value in pairs.values():
            if not stack or stack.pop() != value:
                return None
            if not stack:
                return index + 1
    return None


def wait_calls(values):
    # shortcut: spelling-based, not Dart zone/alias analysis; use an AST if that becomes necessary.
    for index, value in enumerate(values):
        if not WAIT.fullmatch(value):
            continue
        opening = index + 1
        if value == 'Future':
            if opening < len(values) and values[opening] == '<':
                opening = balanced_end(values, opening, generic=True)
                if opening is None:
                    continue
            if values[opening:opening + 3] != ['.', 'delayed', '(']:
                continue
            opening += 2
        elif values[opening:opening + 1] != ['(']:
            continue
        end = balanced_end(values, opening)
        if end is not None:
            start = index
            if index >= 2 and values[index - 1] == '.' and re.fullmatch(r'[\w$]+', values[index - 2]):
                start -= 2
            yield start, opening, end


def new_waits(source, added_lines, before=None):
    tokens, comments = dart_tokens(source)
    values = [token[0] for token in tokens]
    calls = list(wait_calls(values))
    unchanged = set()
    if before is not None:
        old_values = [token[0] for token in dart_tokens(before)[0]]
        old_calls = {(start, end) for start, _, end in wait_calls(old_values)}
        blocks = difflib.SequenceMatcher(None, old_values, values, autojunk=False).get_matching_blocks()
        for index, (start, _, end) in enumerate(calls):
            for block in blocks:
                offset = block.a - block.b
                if block.b <= start and end <= block.b + block.size and (start + offset, end + offset) in old_calls:
                    unchanged.add(index)
                    break
    findings = []
    for index, (start, opening, end) in enumerate(calls):
        line = source.count('\n', 0, tokens[start].start()) + 1
        if before is not None:
            if index in unchanged:
                continue
        elif not any(source.count('\n', 0, token.start()) + 1 in added_lines for token in tokens[start:end]):
            continue
        arguments = values[opening + 1:end - 1]
        if arguments[:1] == ['const']:
            arguments = arguments[1:]
        if arguments[:3] == ['Duration', '.', 'zero'] and (len(arguments) == 3 or arguments[3] == ','):
            continue
        if any(EXCEPTION.search(comments.get(n, '')) for n in (line - 1, line)):
            continue
        findings.append((line, ''.join(values[start:opening])))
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
        findings.extend((path, line, name) for line, name in new_waits(after, None, before))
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
