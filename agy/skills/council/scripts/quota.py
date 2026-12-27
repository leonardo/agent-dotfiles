#!/usr/bin/env python3
"""quota.py — print one line per council peer: <peer> <ok|out|unknown> <detail>.

Reads limits only; never sends a model prompt. A limit that cannot be read is
"unknown", never "out", so a broken check cannot silence a seat.
"""
import glob
import json
import os
import time
from datetime import datetime


def claude():
    return "unknown", "claude cannot report its plan limit non-interactively"


def chatgpt():
    """Codex has no usage command, so read the limits its newest sessions logged."""
    home = os.environ.get("CODEX_HOME", os.path.expanduser("~/.codex"))
    files = sorted(glob.glob(f"{home}/sessions/**/*.jsonl", recursive=True),
                   key=os.path.getmtime, reverse=True)
    for path in files[:10]:
        limits = None
        with open(path, errors="ignore") as handle:
            for line in handle:
                if '"rate_limits"' not in line:
                    continue
                try:
                    found = (json.loads(line).get("payload") or {}).get("rate_limits")
                except (ValueError, AttributeError):
                    continue
                limits = found or limits
        if not limits:
            continue
        windows = [w for w in (limits.get("primary"), limits.get("secondary")) if w]
        if not windows:
            continue
        now = time.time()
        for window in windows:
            if window["used_percent"] >= 100 and (window.get("resets_at") or 0) > now:
                reset = datetime.fromtimestamp(window["resets_at"]).astimezone().isoformat(timespec="minutes")
                return "out", f"limit used up, resets {reset}; running anyway may spend credits"
        age = (now - os.path.getmtime(path)) / 3600
        used = max(w["used_percent"] for w in windows)
        return "ok", f"{100 - used:.0f}% left as of {age:.0f}h ago"
    return "unknown", "no recent Codex session recorded a limit"


def grok():
    return "unknown", "grok cannot report its plan limit outside its own app"


for peer, check in (("claude", claude), ("chatgpt", chatgpt), ("grok", grok)):
    try:
        status, detail = check()
    except Exception as error:  # an unreadable limit must not stop the council
        status, detail = "unknown", f"could not read the limit ({type(error).__name__})"
    print(peer, status, detail, flush=True)
