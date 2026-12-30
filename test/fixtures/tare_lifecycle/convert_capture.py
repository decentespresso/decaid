"""Convert a read-only WebSocket capture (JSONL) into a tare replay fixture.

Usage: python3 convert_capture.py CAPTURE.jsonl LABEL OUTPUT.json

Times are milliseconds from preparingForShot. Only weights, machine state,
flow, pressure and profile frame are kept.
"""

import json
import re
import sys
from datetime import datetime

LEAD_MS = 12000
TAIL_MS = 10000


def parse_time(value):
    return datetime.fromisoformat(value[:26])


def main(source, label, output):
    scale, frames, logs = [], [], []
    with open(source) as lines:
        for line in lines:
            record = json.loads(line)
            if record.get("event", "message") != "message":
                continue
            channel, data = record["channel"], record["data"]
            if "timestamp" not in data:
                continue
            at = parse_time(data["timestamp"])
            if "scale" in channel:
                if data.get("weight") is not None:
                    scale.append((at, data["weight"]))
            elif "machine" in channel:
                state = data["state"]
                frames.append(
                    (
                        at,
                        state["state"],
                        state["substate"],
                        round(data["flow"], 2),
                        round(data["pressure"], 2),
                        data["profileFrame"],
                    )
                )
            elif data["name"] in ("ShotSequencer", "ShotState"):
                logs.append((at, data["message"]))

    origin = next(f[0] for f in frames if f[1] == "espresso")
    end = next(f[0] for f in frames if f[0] > origin and f[1] != "espresso")

    def ms(at):
        return round((at - origin).total_seconds() * 1000)

    end_ms = ms(end) + TAIL_MS

    kept = [
        [ms(frame[0]), *frame[1:]]
        for frame in frames
        if -LEAD_MS <= ms(frame[0]) <= end_ms
    ]

    stop = next(
        (
            (at, re.search(r"Target weight ([\d.]+)g", message))
            for at, message in logs
            if message.startswith("stop/targetWeight")
        ),
        None,
    )
    fixture = {
        "label": label,
        "targetYield": float(stop[1].group(1)) if stop else None,
        "zeroConfirmedAtFlow": any(
            "Flow started with a confirmed scale zero" in m for _, m in logs
        ),
        "targetWeightStopMs": ms(stop[0]) if stop else None,
        "scale": [
            [ms(at), weight]
            for at, weight in scale
            if -LEAD_MS <= ms(at) <= end_ms
        ],
        "frames": kept,
    }
    with open(output, "w") as target:
        json.dump(fixture, target, separators=(",", ":"))
        target.write("\n")


if __name__ == "__main__":
    main(*sys.argv[1:4])
