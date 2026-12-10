#!/usr/bin/env python3
"""Compare ordered baseline/candidate pairs from the host's mode=tabrows."""
import argparse
import json
import math
import statistics
from pathlib import Path


def read(path):
    report = json.loads(path.read_text())
    result = report["tab_rows"]
    samples = result["call_ms"]
    if result["calls"] != 530 or len(result["cases"]) != 530 or len(samples) != 530:
        raise ValueError(f"{path}: incomplete requests")
    if any(not math.isfinite(value) or value <= 0 for value in samples):
        raise ValueError(f"{path}: invalid call duration")
    for text, bits in result["cases"]:
        if len(bits) > 3 or len(text) != len(bits) or any(not isinstance(b, int) or not 0 <= b < 2**32 for b in bits):
            raise ValueError(f"{path}: invalid continuation text or score bits")
    fields = ("graphs", "input_rows", "converted_rows", "convert_ns", "graph_ns", "cpu_s",
              "seconds", "process_energy_nj", "start_bytes", "end_bytes", "peak_bytes")
    if any(not math.isfinite(result[field]) or result[field] <= 0 for field in fields):
        raise ValueError(f"{path}: missing model or process measurements")
    return result


def metrics(result):
    samples = sorted(result["call_ms"])
    return {
        "graphs": result["graphs"],
        "input_rows": result["input_rows"],
        "converted_rows": result["converted_rows"],
        "convert_ms": result["convert_ns"] / 1e6,
        "graph_s": result["graph_ns"] / 1e9,
        "wall_s": result["seconds"],
        "cpu_s": result["cpu_s"],
        "energy_j": result["process_energy_nj"] / 1e9,
        "start_mib": result["start_bytes"] / (1024 * 1024),
        "end_mib": result["end_bytes"] / (1024 * 1024),
        "peak_mib": result["peak_bytes"] / (1024 * 1024),
        **{f"call_p{p}_ms": samples[math.ceil(len(samples) * p / 100) - 1] for p in (50, 95, 99)},
    }


def compare(base_path, candidate_path):
    base, candidate = read(base_path), read(candidate_path)
    for i, (a, b) in enumerate(zip(base["cases"], candidate["cases"])):
        if a != b:
            raise ValueError(f"{candidate_path}: returned text or score bits differ at request {i + 1}")
    for field in ("graphs", "input_rows"):
        if base[field] != candidate[field]:
            raise ValueError(f"{candidate_path}: {field} changed from {base[field]} to {candidate[field]}")
    if not (base["converted_rows"] > candidate["converted_rows"] == candidate["graphs"]):
        raise ValueError(f"{candidate_path}: expected one converted row per graph and fewer rows than baseline")
    return {"baseline": metrics(base), "candidate": metrics(candidate)}


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("reports", type=Path, nargs="+", metavar="REPORT")
    args = parser.parse_args()
    if len(args.reports) % 2:
        parser.error("pass a baseline and a candidate report for each pair")
    pairs = [compare(a, b) for a, b in zip(args.reports[::2], args.reports[1::2])]
    deltas = {k: statistics.median(pair["candidate"][k] - pair["baseline"][k] for pair in pairs)
              for k in pairs[0]["baseline"]}
    print(json.dumps({"pairs": pairs, "median_paired_delta": deltas}, indent=2))
