#!/usr/bin/env bash
# sota_call.sh — Gated single-order interface for invoking a worker on a structured task.
#
# Flow: check HALT -> validate WHAT/WHERE/HOW/WHY/GATE -> acquire order lock ->
#       optional boxlock -> run configured agent CLI -> log JSONL + optional notify.
#
# Usage:
#   sota_call.sh <order.md> [--dry-run] [--queue|--no-queue]
#
# Exit codes:
#   0 ok | 2 usage | 3 HALT active | 4 format rejected | 5 order lock busy
#   6 box busy | 7 worker failed | 8 queued to pending/
set -uo pipefail
# shellcheck source=lib_env.sh
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib_env.sh"

SOTA_DIR="${SOTA_DIR:-$CHAIN_RUN_DIR/sota}"
LOG="$SOTA_DIR/log.jsonl"
HALT_FILE="${SOTA_HALT_FILE:-$SOTA_DIR/HALT}"
TIMEOUT="${SOTA_TIMEOUT:-$AGENT_TIMEOUT_SEC}"
DRY=0
QUEUE=1
TASK=""

for a in "$@"; do
  case "$a" in
    --dry-run)  DRY=1 ;;
    --queue)    QUEUE=1 ;;
    --no-queue) QUEUE=0 ;;
    -*) echo "sota_call.sh: unknown option: $a" >&2; exit 2 ;;
    *) TASK="$a" ;;
  esac
done

say() { printf '[sota] %s\n' "$*" >&2; }

queue_it() {
  local why="$1" dest="$SOTA_DIR/pending"
  mkdir -p "$dest"
  local name; name="$(basename "$TASK" .md)"
  cp -f "$TASK" "$dest/$name.md"
  printf '%s\n' "queued $(date -Is) · reason: $why · sha $(sha256sum "$TASK" | cut -c1-12)" \
    > "$dest/$name.meta"
  say "queued to pending/ ($why)"
  chain_notify "Order queued: $name" "Reason: $why"
  exit 8
}

[ -n "$TASK" ] || { say "Usage: sota_call.sh <order.md> [--dry-run] [--queue|--no-queue]"; exit 2; }
mkdir -p "$SOTA_DIR/orders" "$SOTA_DIR/results"

if [ -f "$HALT_FILE" ]; then
  say "HALT active ($HALT_FILE) — refusing execution"
  chain_notify "Order blocked (HALT)" "File: $(basename "$TASK")"
  exit 3
fi

[ -s "$TASK" ] || { say "Order missing or empty: $TASK"; exit 2; }

# Format validation: every order needs WHAT/WHERE/HOW/WHY and a Gate/Stop condition
missing=""
grep -qiE '^#+ *WHAT|^\s*-\s*WHAT:|WHAT:'   "$TASK" || missing="$missing WHAT"
grep -qiE '^#+ *WHERE|^\s*-\s*WHERE:|WHERE:' "$TASK" || missing="$missing WHERE"
grep -qiE '^#+ *HOW|^\s*-\s*HOW:|HOW:'     "$TASK" || missing="$missing HOW"
grep -qiE '^#+ *WHY|^\s*-\s*WHY:|WHY:'     "$TASK" || missing="$missing WHY"
grep -qiE 'gate|threshold|stop.?condition|schwelle|abbruch' "$TASK" || missing="$missing GATE"
if [ -n "$missing" ]; then
  say "Format rejected, missing:$missing"
  chain_notify "Order rejected" "File: $(basename "$TASK"), missing:$missing"
  exit 4
fi

# Single writer lock
exec 9>"$SOTA_DIR/.lock"
if ! flock -w "${SOTA_LOCK_WAIT:-5}" 9; then
  [ "$QUEUE" = 1 ] && queue_it "order lock busy"
  say "order lock busy"
  exit 5
fi

# Optional hardware lock if order mentions benchmarking/measuring
needs_box=0
if grep -qiE 'bench|measure|messen|build|serve|gpu|boxlock' "$TASK"; then needs_box=1; fi
if [ "$needs_box" = 1 ]; then
  exec 8>"$CHAIN_BOXLOCK_FILE"
  if ! flock -w "${SOTA_BOX_WAIT:-30}" 8; then
    [ "$QUEUE" = 1 ] && queue_it "box lock busy"
    say "box lock busy ($CHAIN_BOXLOCK_FILE)"
    exit 6
  fi
fi

sha="$(sha256sum "$TASK" | cut -d' ' -f1)"
stamp="$(date -Is)"
say "Start: $(basename "$TASK") sha=${sha:0:12} (backend=$AGENT_BACKEND model=$AGENT_MODEL)"

[ "${SOTA_DRYRUN:-0}" = 1 ] && DRY=1
if [ "$DRY" = 1 ]; then
  say "DRY-RUN ok (backend=$AGENT_BACKEND model=$AGENT_MODEL)"
  python3 - "$LOG" "$stamp" "$TASK" "$sha" "dry-run" <<'PY' 2>/dev/null || true
import json, sys
log, stamp, task, sha, status = sys.argv[1:6]
with open(log, "a", encoding="utf-8") as f:
    f.write(json.dumps({"ts": stamp, "task": task, "sha": sha, "status": status}) + "\n")
PY
  exit 0
fi

out="$SOTA_DIR/results/$(basename "$TASK" .md).out"
AGENT_TIMEOUT_SEC="$TIMEOUT" run_agent_cli "$TASK" "$out"
rc=$?

if [ "$rc" -eq 0 ]; then
  verdict="done"
elif [ "$rc" -eq 124 ]; then
  verdict="TIMEOUT after ${TIMEOUT}s"
else
  verdict="failed (rc=$rc)"
fi

python3 - "$LOG" "$stamp" "$TASK" "$sha" "$verdict" "$rc" "$out" <<'PY' 2>/dev/null || true
import json, sys
log, stamp, task, sha, status, rc, out = sys.argv[1:8]
with open(log, "a", encoding="utf-8") as f:
    f.write(json.dumps({"ts": stamp, "task": task, "sha": sha, "status": status,
                        "rc": int(rc), "out": out}) + "\n")
PY

chain_notify "Order $verdict: $(basename "$TASK" .md)" "sha ${sha:0:12} · $stamp"
say "Done: $verdict"
[ "$rc" -eq 0 ] || exit 7
exit 0
