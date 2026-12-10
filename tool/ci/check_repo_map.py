#!/usr/bin/env python3
"""Check that concrete repository-relative paths in a Markdown file exist."""

import argparse
import re
import sys
from pathlib import Path


ROOT = Path(__file__).resolve().parents[2]
REPO_MAP = ROOT / "doc" / "AI_REPO_MAP.md"
EXTERNAL_PREFIXES = ("www.", "mailto:")
PATH_CHARACTERS = re.compile(r"[A-Za-z0-9_./-]+")
SEGMENT = re.compile(r"[A-Za-z0-9_.-]+")
TICK_RUN = re.compile(r"`+")
FENCE = re.compile(r"^ {0,3}(`{3,}|~{3,})(.*)$")
LINK_DESTINATION = re.compile(r"\]\([^)\n]*\)")


class RepoMapCheckError(ValueError):
    """Raised when the repository map cannot be checked."""


def is_path_reference(span):
    """Return True only for spans that read as concrete repository-relative paths.

    Glob syntax, shell snippets, placeholders, URLs, absolute paths and traversal
    segments all fall outside that grammar, so they are never reported as missing.
    """
    if "/" not in span or not PATH_CHARACTERS.fullmatch(span):
        return False
    if span.startswith(EXTERNAL_PREFIXES) or span.startswith(("/", "~")):
        return False
    segments = (span[:-1] if span.endswith("/") else span).split("/")
    if segments[0] == ".":
        segments = segments[1:]
    if not segments:
        return False
    return all(
        SEGMENT.fullmatch(segment) and ".." not in segment and segment != "."
        for segment in segments
    )


def code_spans(line):
    """Yield inline code span contents, pairing backtick runs of equal length."""
    runs = [match.span() for match in TICK_RUN.finditer(line)]
    opener = 0
    while opener < len(runs):
        start, end = runs[opener]
        closer = next(
            (
                index
                for index in range(opener + 1, len(runs))
                if runs[index][1] - runs[index][0] == end - start
            ),
            None,
        )
        if closer is None:
            opener += 1
            continue
        yield line[end : runs[closer][0]]
        opener = closer + 1


def is_opening_fence(match):
    marker = match.group(1)
    return marker[0] != "`" or "`" not in match.group(2)


def closes_fence(match, marker, length):
    return (
        match.group(1)[0] == marker
        and len(match.group(1)) >= length
        and not match.group(2).strip()
    )


def prose_lines(text):
    marker = None
    length = 0
    for number, line in enumerate(text.splitlines(), start=1):
        match = FENCE.match(line)
        if marker is not None:
            if match is not None and closes_fence(match, marker, length):
                marker = None
            continue
        if match is None or not is_opening_fence(match):
            yield number, line
            continue
        marker, length = match.group(1)[0], len(match.group(1))


def path_references(text):
    for number, line in prose_lines(text):
        for span in code_spans(LINK_DESTINATION.sub("]", line)):
            if is_path_reference(span):
                yield number, span


def resolve(span):
    directory = span.endswith("/")
    relative = span[:-1] if directory else span
    if relative.startswith("./"):
        relative = relative[2:]
    target = ROOT / relative
    return target.is_dir() if directory else target.exists()


def missing_references(map_path):
    map_path = Path(map_path)
    if not map_path.is_file():
        raise RepoMapCheckError(f"repo map not found: {map_path}")
    try:
        text = map_path.read_text(encoding="utf-8")
    except OSError as error:
        raise RepoMapCheckError(f"could not read repo map {map_path}: {error}") from error
    return [(number, span) for number, span in path_references(text) if not resolve(span)]


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "map",
        nargs="?",
        type=Path,
        default=REPO_MAP,
        help="Markdown file to check (defaults to doc/AI_REPO_MAP.md)",
    )
    args = parser.parse_args(argv)
    try:
        missing = missing_references(args.map)
    except RepoMapCheckError as error:
        print(f"repo map check failed: {error}", file=sys.stderr)
        return 1
    if missing:
        for number, span in missing:
            print(f"{args.map}:{number}: missing repository path: {span}", file=sys.stderr)
        print(f"repo map check failed: {len(missing)} missing path(s)", file=sys.stderr)
        return 1
    print(f"repo map check passed: {args.map}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
