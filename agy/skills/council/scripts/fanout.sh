#!/usr/bin/env bash
# fanout.sh — run the 3 peer CLIs (claude, codex/ChatGPT, grok) in parallel
# when Antigravity (Gemini) is the council Orchestrator/Leader.
# Compatible with macOS default Bash 3.2.
#
# Usage: fanout.sh <research|code> <prompt_file> <run_dir> <round_prefix>
#        fanout.sh --quota     print each peer's remaining limit; exit 4 if any is out
#   Writes <run_dir>/<round_prefix>_{claude,chatgpt,grok}.md
#   Logs   <run_dir>/logs/<round_prefix>_<model>.log
#
# Optional env: CLAUDE_MODEL, CLAUDE_EFFORT (low|medium|high|xhigh|max),
#               CODEX_MODEL, CODEX_EFFORT (low|medium|high|ultra), GROK_MODEL
#               COUNCIL_TIER=best|routine  model set for this round; unset = each
#                                    CLI's own default. *_MODEL / *_EFFORT win.
#               COUNCIL_FOCUS=0      do not add each peer's focus area
#               COUNCIL_IGNORE_QUOTA=1  run a peer even if its limit reads used up
#               COUNCIL_FORCE=1      re-run even if an output file already exists
#               COUNCIL_STALL_TIMEOUT=1200  kill a peer only after this many seconds
#                                    with NO growth in its output or log file
#               COUNCIL_TIMEOUT=5400 absolute per-peer safety cap in seconds
#                                    (only for a CLI that is truly hung)
#               GROK_HEADLESS_RETRY_DEADLINE_SECS  defaults to 0 (off) here: grok's
#                                    own 300s "no output" deadline kills runs
#                                    that reason silently at high effort
#
# On a stall/cap kill, partial output is kept in logs/<prefix>_<model>.failed.md.
#
# Always exits 0 once peers have run: a flaky peer only produces a stderr
# warning so the other peers' output is never lost. Exits 2 on bad usage,
# 3 when invoked from inside a peer (recursion guard).

set -o pipefail

# Non-login shells (like Antigravity's run_command) often omit ~/.local/bin and Homebrew.
export PATH="$HOME/.local/bin:/opt/homebrew/bin:/usr/local/bin:$PATH"

# Recursion guard: peers inherit COUNCIL_PEER=1. A peer CLI that discovers a
# council skill must not start a nested council.
if [ -n "${COUNCIL_PEER:-}" ]; then
  echo "!! fanout.sh refused: running inside a council peer (COUNCIL_PEER=1). Peers must answer directly, not convene a council." >&2
  exit 3
fi

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

if [ "$#" -eq 1 ] && [ "$1" = "--quota" ]; then
  QUOTA="$(python3 -I "$SCRIPT_DIR/quota.py")"
  echo "$QUOTA"
  if echo "$QUOTA" | grep -q '^[a-z]* out '; then exit 4; fi
  exit 0
fi

usage() {
  echo "Usage: $(basename "$0") <research|code> <prompt_file> <run_dir> <round_prefix>  |  --quota" >&2
  exit 2
}

[ "$#" -eq 4 ] || usage
MODE="$1"
PROMPT_IN="$2"
RUN_IN="$3"
PREFIX="$4"

case "$MODE" in
  research|code) ;;
  *) echo "!! mode must be 'research' or 'code' (got '$MODE')" >&2; usage ;;
esac

case "${COUNCIL_TIER:-}" in
  "") ;;
  best)
    CLAUDE_MODEL="${CLAUDE_MODEL:-fable}"
    CLAUDE_EFFORT="${CLAUDE_EFFORT:-xhigh}"
    CODEX_MODEL="${CODEX_MODEL:-gpt-6.2-sol}"
    CODEX_EFFORT="${CODEX_EFFORT:-ultra}"
    GROK_MODEL="${GROK_MODEL:-grok-4.7}"
    ;;
  routine)
    CLAUDE_MODEL="${CLAUDE_MODEL:-opus}"
    CLAUDE_EFFORT="${CLAUDE_EFFORT:-high}"
    CODEX_MODEL="${CODEX_MODEL:-gpt-6.2-astra}"
    CODEX_EFFORT="${CODEX_EFFORT:-high}"
    GROK_MODEL="${GROK_MODEL:-grok-4.6}"
    ;;
  *) echo "!! COUNCIL_TIER must be 'best' or 'routine' (got '$COUNCIL_TIER')" >&2; exit 2 ;;
esac

if [ ! -s "$PROMPT_IN" ]; then
  echo "!! prompt file missing or empty: $PROMPT_IN" >&2
  exit 2
fi

CALLER_PWD="$PWD"
mkdir -p "$RUN_IN/logs" || exit 2

# Absolute paths: peers run after a cd.
PROMPT_FILE="$(cd "$(dirname "$PROMPT_IN")" && pwd)/$(basename "$PROMPT_IN")"
RUN_DIR="$(cd "$RUN_IN" && pwd)"

if [ "$MODE" = "research" ]; then
  WORK_CWD="/tmp/council_sandbox"
  mkdir -p "$WORK_CWD"
  # Clean the sandbox so peers see an empty directory.
  find "$WORK_CWD" -mindepth 1 -maxdepth 1 -exec rm -rf {} + 2>/dev/null
else
  WORK_CWD="$CALLER_PWD"
fi

TIMEOUT="${COUNCIL_TIMEOUT:-5400}"
STALL="${COUNCIL_STALL_TIMEOUT:-1200}"
export COUNCIL_PEER=1

# Each peer answers the whole question; its focus is where it digs deeper.
focus_for() {
  case "$MODE:$1" in
    code:claude) echo "architecture, invariants, configuration and deploy files, stored data, and knock-on effects outside the files named in the question." ;;
    code:chatgpt) echo "edge cases, order and object state, concurrency, and failure or retry sequences. Give the concrete sequence of events that breaks it." ;;
    code:grok) echo "what the code already does today: existing behavior that the question overlooks or duplicates, callers, and docs or comments that no longer match." ;;
    research:claude) echo "primary sources, legal or structural mechanics, second-order effects, and hidden constraints that change the feasible structure." ;;
    research:chatgpt) echo "rules, calculations and edge cases: check the exact wording of the rule and redo the arithmetic." ;;
    research:grok) echo "recent and outside evidence: history, current listings, news, and facts that contradict the question's premise." ;;
  esac
}

# Prepend a peer preamble so no peer treats the prompt as a /council request.
write_peer_prompt() {
  cat <<'PREAMBLE'
[COUNCIL PEER INSTRUCTIONS - read first]
You are ONE independent peer analyst answering the question below directly, in your own words.
Do NOT invoke any skill, slash command, plugin, sub-agent, "council" workflow, or script (including anything named council or fanout.sh).
Do NOT start other AI CLIs (claude, agy, codex, grok). Do NOT create, modify or delete files. Use web search / read-only file access only.
Your final output is simply your written answer.
PREAMBLE
  if [ "${COUNCIL_FOCUS:-1}" != "0" ]; then
    echo "Answer the whole question. In addition, look especially hard at $(focus_for "$1") Do not invent a finding to fill this focus; say so if there is nothing."
  fi
  echo "[END PEER INSTRUCTIONS]"
  echo ""
  cat "$PROMPT_FILE"
}

# Kill a process and all its descendants (Bash 3.2 / macOS safe).
kill_tree() {
  local p="$1" c
  for c in $(pgrep -P "$p" 2>/dev/null); do
    kill_tree "$c"
  done
  kill -9 "$p" 2>/dev/null
}

echo "==> fanout: mode=$MODE prefix=$PREFIX cwd=$WORK_CWD stall=${STALL}s cap=${TIMEOUT}s"

# Combined size of a peer's output + log; growth = the peer is still working.
activity_bytes() {
  local o=0 l=0
  [ -f "$1" ] && o=$(wc -c < "$1" | tr -d ' ')
  [ -f "$2" ] && l=$(wc -c < "$2" | tr -d ' ')
  echo $(( o + l ))
}

run_peer() {
  local model="$1"
  local out="$RUN_DIR/${PREFIX}_${model}.md"
  local log="$RUN_DIR/logs/${PREFIX}_${model}.log"
  local rc=0 t0 elapsed bytes

  if [ -s "$out" ] && [ -z "${COUNCIL_FORCE:-}" ]; then
    echo "[cached] $model ($(wc -c < "$out" | tr -d ' ')B)"
    return 0
  fi
  rm -f "$out"

  local PEER_PROMPT="$RUN_DIR/logs/_${PREFIX}_${model}_input.md"
  write_peer_prompt "$model" > "$PEER_PROMPT" || return 1

  t0=$(date +%s)
  cd "$WORK_CWD" || return 1

  local peer_pid
  case "$model" in
    claude)
      local claude_args=(-p --safe-mode --disable-slash-commands --no-session-persistence --permission-mode dontAsk)
      if [ -n "${CLAUDE_MODEL:-}" ]; then
        claude_args+=(--model "$CLAUDE_MODEL")
      fi
      if [ -n "${CLAUDE_EFFORT:-}" ]; then
        claude_args+=(--effort "$CLAUDE_EFFORT")
      fi
      if [ "$MODE" = "research" ]; then
        claude_args+=(--tools "WebSearch,WebFetch" --allowedTools "WebSearch" "WebFetch")
      else
        claude_args+=(--tools "Read,Grep,Glob,Bash" --allowedTools \
          "Read" "Grep" "Glob" \
          "Bash(git status)" "Bash(git status *)" \
          "Bash(git diff)" "Bash(git diff *)" \
          "Bash(git log)" "Bash(git log *)" \
          "Bash(git show)" "Bash(git show *)" \
          "Bash(git rev-parse *)")
      fi
      env -u CLAUDECODE -u CLAUDE_CODE_ENTRYPOINT \
        claude "${claude_args[@]}" < "$PEER_PROMPT" > "$out" 2> "$log" &
      peer_pid=$!
      ;;
    chatgpt)
      local codex_args=(exec --skip-git-repo-check -C "$WORK_CWD" -s read-only -c 'approval_policy="never"')
      if [ "$MODE" = "research" ]; then
        codex_args+=(-c 'web_search="live"')
      fi
      if [ -n "${CODEX_MODEL:-}" ]; then
        codex_args+=(-m "$CODEX_MODEL")
      fi
      if [ -n "${CODEX_EFFORT:-}" ]; then
        codex_args+=(-c "model_reasoning_effort=\"$CODEX_EFFORT\"")
      fi
      codex "${codex_args[@]}" -o "$out" - < "$PEER_PROMPT" > "$log" 2>&1 &
      peer_pid=$!
      ;;
    grok)
      local grok_args=(--no-subagents)
      if [ -n "${GROK_MODEL:-}" ]; then
        grok_args+=(-m "$GROK_MODEL")
      fi
      GROK_HEADLESS_RETRY_DEADLINE_SECS="${GROK_HEADLESS_RETRY_DEADLINE_SECS:-0}" \
        grok -p "${grok_args[@]}" < "$PEER_PROMPT" > "$out" 2> "$log" &
      peer_pid=$!
      ;;
  esac

  # Watchdog: kill the peer's process tree only if it STALLS (no growth in
  # output or log for STALL seconds) or hits the absolute safety cap TIMEOUT.
  local flag="$RUN_DIR/logs/.${PREFIX}_${model}.timedout"
  rm -f "$flag"
  (
    s=0; idle=0; last=$(activity_bytes "$out" "$log"); why=""
    while :; do
      sleep 5
      s=$(( s + 5 ))
      kill -0 "$peer_pid" 2>/dev/null || exit 0
      now=$(activity_bytes "$out" "$log")
      if [ "$now" != "$last" ]; then
        last="$now"; idle=0
      else
        idle=$(( idle + 5 ))
      fi
      if [ "$idle" -ge "$STALL" ]; then why="stalled: no new output for ${STALL}s"; break; fi
      if [ "$s" -ge "$TIMEOUT" ]; then why="hit the ${TIMEOUT}s safety cap"; break; fi
    done
    echo "$why (ran ${s}s)" > "$flag"
    kill_tree "$peer_pid"
  ) &
  local dog_pid=$!

  wait "$peer_pid"
  rc=$?
  kill "$dog_pid" 2>/dev/null
  wait "$dog_pid" 2>/dev/null
  if [ -f "$flag" ]; then
    echo "   [killed] $model $(cat "$flag"); partial output kept in logs/${PREFIX}_${model}.failed.md" >> "$log"
    rm -f "$flag"
    rc=124
  fi

  elapsed=$(( $(date +%s) - t0 ))
  bytes=0
  if [ -f "$out" ]; then
    bytes=$(wc -c < "$out" | tr -d ' ')
  fi

  if [ "$rc" -ne 0 ] || [ "$bytes" -eq 0 ]; then
    {
      echo ""
      echo "!! [FAILED] $model exit=$rc out=$(basename "$out") (${bytes}B in ${elapsed}s)"
      echo "   --- last lines of $log ---"
      tail -n 15 "$log" 2>/dev/null | sed 's/^/   /'
      echo ""
    } >&2
    # Move partial output aside so a re-run retries this peer instead of caching junk.
    if [ -f "$out" ]; then
      mv -f "$out" "$RUN_DIR/logs/${PREFIX}_${model}.failed.md"
    fi
    return 1
  fi

  echo "[done] $model (${bytes}B in ${elapsed}s)"
  return 0
}

PEERS="claude chatgpt grok"
PIDS=""
SKIPPED=""
QUOTA=""
if [ -z "${COUNCIL_IGNORE_QUOTA:-}" ]; then
  QUOTA="$(python3 -I "$SCRIPT_DIR/quota.py" 2>/dev/null)"
fi
for m in $PEERS; do
  why="$(echo "$QUOTA" | sed -n "s/^$m out //p")"
  if [ -n "$why" ] && { [ ! -s "$RUN_DIR/${PREFIX}_${m}.md" ] || [ -n "${COUNCIL_FORCE:-}" ]; }; then
    echo "!! [SKIPPED] $m: $why" >&2
    SKIPPED="$SKIPPED $m"
    continue
  fi
  run_peer "$m" &
  PIDS="$PIDS $!:$m"
done

FAILED=""
OK=""
for entry in $PIDS; do
  pid="${entry%%:*}"
  m="${entry#*:}"
  if wait "$pid"; then
    OK="$OK $m"
  else
    FAILED="$FAILED $m"
  fi
done

echo "==> fanout complete. ok:${OK:- none} | failed:${FAILED:- none} | skipped (quota):${SKIPPED:- none}"
if [ -n "$FAILED" ]; then
  echo "!! WARNING: peer(s)${FAILED} failed for round '$PREFIX'. Continue with the survivors, or re-run this same command to retry only the missing peers (finished outputs are cached)." >&2
fi
exit 0
