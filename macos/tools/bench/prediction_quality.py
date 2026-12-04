"""Evaluate the frozen next-word contexts against a shipped Cassotis dictionary."""
import argparse
import csv
import hashlib
import json
import sqlite3
import statistics
import time
import unicodedata
from pathlib import Path

BASE = Path(__file__).with_name("prediction_contexts.tsv")
QUERY = """
SELECT suffix_text, suffix_path, suffix_pinyin FROM dict_base_long_completion
WHERE anchor_path=? AND evidence>=560 AND source_count>=5
ORDER BY evidence DESC, source_count DESC, length(suffix_text),
         suffix_text COLLATE BINARY, suffix_pinyin COLLATE BINARY LIMIT 8
"""


def candidates(db, anchor):
    choices = []
    for word, path, reading in db.execute(QUERY, (anchor,)):
        parts = path.split(chr(3))
        if not (2 <= len(word) <= 6 and all(parts) and "".join(parts) == word and reading.strip()):
            continue
        if not all(ch == "〇" or unicodedata.name(ch, "").startswith(
            ("CJK UNIFIED IDEOGRAPH-", "CJK COMPATIBILITY IDEOGRAPH-")) for ch in word):
            continue
        if word not in choices:
            choices.append(word)
    return choices[:5]


def load_ratings(path, expected):
    with path.open(encoding="utf-8") as source:
        rows = list(csv.DictReader(source, delimiter="\t"))
    values = {row["id"]: row["natural"] for row in rows}
    if len(rows) != len(expected) or values.keys() != expected or any(v not in ("0", "1") for v in values.values()):
        raise ValueError(f"{path}: score each displayed row once, using 0 or 1")
    return values


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("dictionary", type=Path)
    parser.add_argument("--ballot", type=Path, help="write a fresh, unscored review form")
    parser.add_argument("--boundaries", action="store_true", help="list suggestions shown at sentence endings")
    parser.add_argument("--ratings", type=Path, nargs=2, help="two independently completed forms")
    parser.add_argument("--adjudicated", type=Path, help="scores for the disagreements only")
    args = parser.parse_args()
    with BASE.open(encoding="utf-8") as source:
        contexts = list(csv.DictReader(source, delimiter="\t"))
    db = sqlite3.connect(args.dictionary.resolve().as_uri() + "?mode=ro", uri=True)
    review, boundaries = [], []
    hits3 = hits5 = positives = negatives = false_shows = 0
    for row in contexts:
        phrase = row["left"] + row["anchor"]
        displayed = candidates(db, row["anchor"])
        key = hashlib.sha256((phrase + "|" + row["next"] + row["right"]).encode()).hexdigest()[:16]
        if displayed:
            review.append((key, phrase, " / ".join(displayed), ""))
        if row["next"]:
            positives += 1
            hits3 += row["next"] in displayed[:3]
            hits5 += row["next"] in displayed
        else:
            negatives += 1
            false_shows += bool(displayed)
            if displayed:
                boundaries.append(dict(context=phrase + row["right"], suggestions=displayed))
    durations = []
    for i in range(1000):
        anchor = contexts[i % len(contexts)]["anchor"]
        start = time.perf_counter_ns()
        candidates(db, anchor)
        durations.append((time.perf_counter_ns() - start) / 1e6)
    result = dict(contexts=len(contexts), displayed=len(review), positives=positives,
                  hits_top3=hits3, hits_top5=hits5, boundary_cases=negatives,
                  boundary_displays=false_shows, lookup_p95_ms=round(statistics.quantiles(durations, n=100)[94], 3))
    if args.boundaries:
        result["boundary_examples"] = boundaries
    if args.ballot:
        with args.ballot.open("x", encoding="utf-8", newline="") as output:
            writer = csv.writer(output, delimiter="\t", lineterminator="\n")
            writer.writerow(("id", "left_context", "suggestions", "natural"))
            writer.writerows(review)
    if args.ratings:
        if args.ratings[0].samefile(args.ratings[1]):
            raise ValueError("two independent ballots are required")
        ids = {row[0] for row in review}
        first, second = (load_ratings(path, ids) for path in args.ratings)
        differences = {key for key in ids if first[key] != second[key]}
        result["rater_disagreements"] = len(differences)
        if args.adjudicated or not differences:
            if differences:
                first.update(load_ratings(args.adjudicated, differences))
            result["natural_displays"] = sum(value == "1" for value in first.values())
    print(json.dumps(result, ensure_ascii=False))


if __name__ == "__main__":
    main()
