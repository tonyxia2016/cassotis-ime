#!/usr/bin/env python3
"""Attribute native graph intervals to invalidations in one helper process."""
import argparse
import json
from pathlib import Path


def covered_ns(intervals):
    total = end = 0
    for start, stop in sorted(intervals):
        total += max(0, stop - max(start, end))
        end = max(end, stop)
    return total


def summarize(lines, keys):
    if keys <= 0:
        raise ValueError("the measured key count must be positive")
    invalid = {}
    graphs = []
    waits = []
    for line in lines:
        fields = line.split()
        if not fields or fields[0] not in ("lm_task_v1", "lm_interval_v1"):
            continue
        event = dict(field.split("=", 1) for field in fields[1:])
        task, kind = int(event["task"]), int(event["kind"])
        if fields[0] == "lm_task_v1":
            tick = int(event["t_ms"])
            # Pascal samples whole milliseconds. Exclude the uncertainty at
            # each boundary when measuring stale work or waiting intervals.
            if event["event"] == "invalidated":
                invalid.setdefault(task, (tick + 1) * 1_000_000)
            elif kind in (1, 2) and event["event"] in ("gate_acquired", "gate_timeout"):
                start = (tick - int(event["value"]) + 1) * 1_000_000
                if start < tick * 1_000_000:
                    waits.append((start, tick * 1_000_000, task, "host_gate"))
        else:
            start, stop = int(event["begin_ns"]), int(event["end_ns"])
            if start > stop:
                raise ValueError("inverted trace interval")
            if event["event"] == "graph":
                graphs.append((start, stop, task, kind))
            elif kind in (1, 2) and event["event"] == "model_lock":
                waits.append((start, stop, task, "model_lock"))

    totals = {"keys": keys, "graphs": len(graphs)}
    for label, kinds in (("foreground", (1, 2)), ("background", (3, 4))):
        stale = []
        started = 0
        for start, stop, task, kind in graphs:
            if kind not in kinds or task not in invalid:
                continue
            cutoff = invalid[task]
            if stop > cutoff:
                stale.append((max(start, cutoff), stop, task))
                started += start >= cutoff
        overlap = []
        for begin, end, waiting, why in waits:
            for start, stop, owner in stale:
                # The character host gate is shared with Tab and one-key
                # rerank. Repair in a foreground pass has a different gate.
                if waiting != owner and (why == "model_lock" or label == "background"):
                    if max(start, begin) < min(stop, end):
                        overlap.append((max(start, begin), min(stop, end)))
        totals[label] = {
            "graphs_started_after_invalidation": started,
            "graphs_running_after_invalidation": len(stale),
            "stale_graph_ms": round(sum(end - start for start, end, _ in stale) / 1e6, 4),
            "foreground_wait_overlap_ms": round(covered_ns(overlap) / 1e6, 4),
            "stale_starts_per_1000_keys": round(started * 1000 / keys, 3),
        }
    return totals


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("trace", type=Path)
    parser.add_argument("replay_report", type=Path)
    parser.add_argument("--offset", type=int, default=0, help="byte offset after warmup")
    args = parser.parse_args()
    with args.trace.open("rb") as stream:
        stream.seek(args.offset)
        result = summarize((row.decode() for row in stream), json.loads(args.replay_report.read_text())["keys"])
    print(json.dumps(result, indent=2))
