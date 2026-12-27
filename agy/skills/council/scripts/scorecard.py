#!/usr/bin/env python3
"""scorecard.py — record how each council seat did, and total it.

  scorecard.py add <run_dir>/score.json    append one run (refuses bad input or a repeat)
  scorecard.py summary                     totals by seat

score.json:
{"run": "20261226_101500_code", "mode": "code", "rounds": 1, "changed_decision": true,
 "seats": {"gemini":  {"confirmed": 3, "wrong": 1, "unchecked": 0, "unique": 1},
           "claude":  {"confirmed": 4, "wrong": 0, "unchecked": 1, "unique": 2},
           "chatgpt": {"absent": "quota"}, ...}}
unique = confirmed findings that no other seat raised.
"""
import json
import os
import sys

SEATS = ("gemini", "claude", "chatgpt", "grok")
COUNTS = ("confirmed", "wrong", "unchecked", "unique")
STORE = os.environ.get("COUNCIL_SCORECARD", os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "scorecard.jsonl"))


def load():
    if not os.path.exists(STORE):
        return []
    with open(STORE) as handle:
        return [json.loads(line) for line in handle if line.strip()]


def check(row, rows):
    if not isinstance(row.get("run"), str) or not row["run"]:
        return "run must name the run folder"
    if any(old["run"] == row["run"] for old in rows):
        return f"{row['run']} is already recorded"
    if row.get("mode") not in ("research", "code"):
        return "mode must be research or code"
    if type(row.get("rounds")) is not int or row["rounds"] < 1:
        return "rounds must be a whole number of 1 or more"
    if type(row.get("changed_decision")) is not bool:
        return "changed_decision must be true or false"
    if set(row.get("seats", {})) != set(SEATS):
        return f"seats must be exactly {', '.join(SEATS)}"
    for seat, score in row["seats"].items():
        if isinstance(score.get("absent"), str) and len(score) == 1:
            continue
        if set(score) != set(COUNTS) or any(type(v) is not int or v < 0 for v in score.values()):
            return f"{seat} needs whole numbers for {', '.join(COUNTS)}, or only an absent reason"
        if score["unique"] > score["confirmed"]:
            return f"{seat} has more unique than confirmed findings"
    return None


def main():
    if len(sys.argv) == 3 and sys.argv[1] == "add":
        with open(sys.argv[2]) as handle:
            row = json.load(handle)
        problem = check(row, load())
        if problem:
            sys.exit(f"!! not recorded: {problem}")
        with open(STORE, "a") as handle:
            handle.write(json.dumps(row) + "\n")
        print(f"recorded {row['run']} ({len(load())} runs)")
    elif sys.argv[1:] == ["summary"]:
        rows = load()
        print(f"{len(rows)} runs; the council changed the decision in {sum(r['changed_decision'] for r in rows)}")
        print(f"{'seat':8} {'ran':>4} {'absent':>6} {'confirmed':>9} {'wrong':>5} {'unchecked':>9} {'unique':>6}")
        for seat in SEATS:
            scores = [r["seats"][seat] for r in rows]
            ran = [s for s in scores if "absent" not in s]
            c, w, u, q = (sum(s[k] for s in ran) for k in COUNTS)
            print(f"{seat:8} {len(ran):4} {len(scores) - len(ran):6} {c:9} {w:5} {u:9} {q:6}")
    else:
        sys.exit(__doc__)


main()
