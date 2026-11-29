import argparse
import json
from pathlib import Path
import sys

from summarize_flutter_tests import parse_events


def check_events(events, expected_suite):
    events = [event for event in events if isinstance(event, dict)]
    try:
        started = {event['test']['id'] for event in events if event.get('type') == 'testStart'}
        finished = {event['testID'] for event in events if event.get('type') == 'testDone'}
    except (KeyError, TypeError) as error:
        raise ValueError('Malformed native serial test event') from error
    if started != finished or any(event.get('type') == 'error' for event in events):
        raise ValueError('Native serial evidence contains unfinished tests or errors')
    report = parse_events(json.dumps(event) for event in events)
    if report['skipped']:
        raise ValueError('Native serial tests were skipped')
    if (report['run_success'] is not True or report['failed']
            or not report['successful']
            or {item['path'] for item in report['files']} != {expected_suite}):
        raise ValueError('Native serial evidence is empty, incomplete, failed, or from another suite')
    return report


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('events', type=Path)
    parser.add_argument('suite')
    args = parser.parse_args()
    try:
        events = [json.loads(line) for line in args.events.read_text().splitlines() if line.lstrip().startswith('{')]
        report = check_events(events, args.suite)
    except (OSError, ValueError) as error:
        print(str(error), file=sys.stderr)
        return 1
    print(f"Native serial evidence: {report['successful']} passed, zero skipped ({args.suite})")
    return 0


if __name__ == '__main__':
    sys.exit(main())
