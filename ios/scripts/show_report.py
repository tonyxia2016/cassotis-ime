#!/usr/bin/env python3
"""One-screen summary of a keyboard report."""
import itertools
import json
import re
import sys
from pathlib import Path
j = json.load(open(sys.argv[1]))
if len(sys.argv) >= 4:
    label, options = sys.argv[2], dict(t.split("=", 1) for t in sys.argv[3].split() if "=" in t)
    mode = options.get("mode", "batch")
    r = j.get("run", {})
    def require(condition, message):
        if not condition:
            sys.exit(f"{label}: {message}")
    if "hostedit" in options:
        # The selected device's test host writes its own observation before the
        # keyboard can insert a run report. Both counters are required.
        require(j.get("host_edit") == options["hostedit"], "unexpected host observation")
        for name in ("before_tap", "after_tap"):
            body = j.get(name)
            if options["hostedit"].startswith("web-"):
                require(isinstance(body, str), f"missing web text in {name}")
            else:
                require(isinstance(body, list) and len(body) == 2 and all(isinstance(s, str) for s in body),
                        f"missing native field texts in {name}")
        for name in ("unexpected_writes", "unexpected_selection_changes"):
            require(type(j.get(name)) is int and j[name] == 0, f"invalid host result for {name}")
    elif mode in ("type", "batch"):
        require(r.get("label") == label, "unexpected or missing run label")
        require(bool(j.get("device")), "missing device product type")
        if len(sys.argv) >= 5:
            require(j["device"] == sys.argv[4], "report came from a different device")
        require(not r.get("error"), str(r.get("error")))
        if options.get("lm", "1") != "0":
            expected_model = int(options.get("expect_model", 1))
            def check_model(when, state_key, error_key):
                state = r.get(state_key)
                detail = r.get(error_key) or ("still loading" if state == 0 else "no error detail recorded")
                require(state == expected_model, f"model {when} was {state}, expected {expected_model} ({detail})")
            if mode == "type" and r.get("measurement_version", 0) >= 2:
                check_model("before first key", "model_state_at_first_key", "model_error_at_first_key")
            check_model("at final check" if mode == "type" else "before replay", "model_state", "model_error")
        if mode == "type":
            require("document" in r and r.get("cycles", 0) >= int(options.get("cycles", 1)), "unfinished typing run")
            require(r.get("mismatches") == 0, "host text mismatch")
            if "expect" in options:
                require(r["document"] == options["expect"], "unexpected final host text")
            if r.get("measurement_version", 0) >= 2:
                if "learning" in options:
                    require(r.get("learning_enabled") == (options["learning"] == "1"), "unexpected learning mode")
                if options.get("testdata") == "isolated":
                    require(r.get("isolated_test_data") is True, "test database not isolated")
                if options.get("taps") == "1" and re.fullmatch(r"[a-z_<~]+", options.get("keys", "")):
                    letters = sum("a" <= c <= "z" for c in options["keys"])
                    require(r.get("release_ms", {}).get("count") == r["cycles"] * letters, "missing letter releases")
                require(r["dispatched_tokens"] == r["cycles"] * r["keys"], "incomplete token count")
                require(r["ready_to_last_host_check_s"] >= float(options.get("soak", 0)), "short measured soak")
        else:
            require(r.get("keys", 0) > 0 and r.get("sentences", 0) > 0, "empty batch")
            require(r.get("error") == "", "missing replay status or failed batch")
            if int(options.get("seconds", 0)) == 0:
                corpus = Path(__file__).resolve().parents[1] / "bench" / "corpus.tsv"
                lengths = [len(line.split("\t")[1].encode()) + 1 for line in corpus.read_text().splitlines() if "\t" in line]
                require(bool(lengths), "empty benchmark corpus")
                requested = int(options.get("keys", 10000))
                rows = itertools.cycle(lengths) if options.get("loop") == "1" else lengths
                keys = sentences = 0
                for length in rows:
                    keys += length
                    sentences += 1
                    if keys >= requested:
                        break
                require((r["keys"], r["sentences"]) == (keys, sentences), "incomplete replay corpus")
            if r.get("replay_counter_version", 0) >= 2:
                require(r["interrupt_hit_pass"] <= r["timer_fired"] == r["poll_results_discarded"] <= r["polls"],
                        "inconsistent interrupt counters")
if "run" not in j:
    print(json.dumps(j, ensure_ascii=False))
    sys.exit(1 if j.get("unexpected_writes") or j.get("unexpected_selection_changes") else 0)
r = j["run"]
if "functions" in r:
    print(r["label"], j["device"], "units", r["units"], "before", r["before_mb"], "end", r["end_mb"], "peak", r["peak_mb"], "available", r["available_mb"])
    for f in r["functions"]: print("  ", f)
    sys.exit()
if "idle_samples" in r:
    print(r["label"], j["device"], "marks", [(m["name"], m["mb"], m["available_mb"]) for m in j["marks"]])
    print(" idle", r["idle_samples"])
    sys.exit()
if "document" in r:  # mode=type
    print(f"{r['label']}  {j['device']} iOS {j['os']}  keys {r['keys']}  model {r.get('model_state')}  user_dict {r['user_dict_bytes']} bytes")
    print(f"  document {r['document']!r}")
    if "footprint_mb" in r:
        print(f"  view height {r['view_height']:.0f} pt  footprint {r['footprint_mb']:.1f} MB  peak {r['peak_mb']:.1f} MB")
    shown = r["candidates"]
    print(f"  preedit {r['preedit']!r}  {len(shown)} candidates of {r.get('pages', '?')} pages: {shown[:12]}{' …' if len(shown) > 12 else ''}")
    if r.get("completion"):
        print(f"  completion {r['completion']!r}{' (predicted)' if r.get('completion_predicted') else ''}")
    if "debug_context" in r:
        print(f"  context {r['debug_context']!r} reported={r['debug_context_reported']}")
    if "settings" in r:
        print(f"  mode {r.get('mode')}  settings {r['settings']}")
    if "phrases" in r or "phrase_note" in r:
        note = f"  {'error' if r.get('phrase_note_error') else 'note'} {r['phrase_note']!r}" if "phrase_note" in r else ""
        print(f"  custom phrases {r.get('phrases')}{note}")
    if "release_ms" in r:
        m = r["release_ms"]
        print(f"  key-down compute {r.get('speculates')}  release->drawn n {m['count']} p50 {m['p50']:.1f} p95 {m['p95']:.1f} max {m['max']:.1f} ms  polls applied {r.get('polls_applied')} dropped {r.get('polls_dropped')}")
    sys.exit(1 if r.get("mismatches") else 0)
print(f"{r['label']}  {j['device']} iOS {j['os']} full_access={j['full_access']}")
print("  marks  " + "  ".join(f"{m['name']}={m['mb']}MB(avail {m['available_mb']})" for m in j["marks"]))
print(f"  keys {r['keys']} in {r['seconds']:.0f}s  first {r['first_rate']:.3f}  digest {r['digest']}  err={r['error']!r}")
if r.get("model_state", -2) != -2:
    print(f"  model state {r['model_state']} after {r['model_seconds']:.1f}s  open {r['open_seconds']:.2f}s  deferred {r['deferred']}")
print(f"  engine p50 {r['p50_ms']:.1f} p95 {r['p95_ms']:.1f} p99 {r['p99_ms']:.1f} worst {r['worst_ms']:.0f}   with UI p50 {r['ui_p50_ms']:.1f} p95 {r['ui_p95_ms']:.1f} p99 {r['ui_p99_ms']:.1f} worst {r['ui_worst_ms']:.0f}")
print(f"  end {r['end_mb']:.1f}MB  peak {r['peak_mb']:.1f}MB  available end {r['available_end_mb']:.1f} min {r['available_min_mb']:.1f}")
