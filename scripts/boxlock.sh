#!/usr/bin/env bash
# boxlock.sh — Serialize builds, bit-exact gates, and E2E benchmarks under one local flock.
#
# Strands may think and prepare patches in parallel, but building and benchmarking
# on the hardware MUST hold the single machine lock ($CHAIN_BOXLOCK_FILE).
#
# Usage:
#   boxlock.sh [--wait S] [--posten ID] -- '<command>'
#   boxlock.sh --wait 0 ...              # wait indefinitely in FIFO queue
#   boxlock.sh --status                  # show lock owner and flock status
#   boxlock.sh --selftest                # two concurrent holders: A gets 0, B gets 3
#
# Exit codes:
#   0  command executed and returned 0 (otherwise returns the command's exit code)
#   2  usage error
#   3  lock busy within --wait seconds (finite mode only)
set -u
# shellcheck source=lib_env.sh
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib_env.sh"

WAIT="${WAIT:-300}"
POSTEN="${MI_POSTEN:-${POSTEN:-free}}"
LOG="${BOXLOCK_LOG:-$CHAIN_RUN_DIR/boxlock.log}"
WAITLOG="${BOXLOCK_WAITLOG:-$CHAIN_RUN_DIR/boxlock-waits.log}"
BOXF="${BOXLOCK_FILE:-$CHAIN_BOXLOCK_FILE}"
mkdir -p "$(dirname "$LOG")" "$(dirname "$WAITLOG")" "$(dirname "$BOXF")"
touch "$BOXF"

log() { echo "$(date '+%F %T') [boxlock $POSTEN] $*" | tee -a "$LOG"; }

case "${1:-}" in
  --status)
    if [ -s "$BOXF" ]; then echo "held: $(cat "$BOXF")"; else echo "free"; fi
    flock -n "$BOXF" true 2>/dev/null && echo "flock: free" || echo "flock: held"
    exit 0 ;;
  --selftest)
    a=$(mktemp); b=$(mktemp); lf=$(mktemp)
    ( BOXLOCK_FILE="$lf" WAIT=1 "$0" --posten selftest-A -- 'sleep 2' >"$a" 2>&1; echo "rc=$?" >>"$a" ) &
    ( sleep 0.3; BOXLOCK_FILE="$lf" WAIT=1 "$0" --posten selftest-B -- 'true' >"$b" 2>&1; echo "rc=$?" >>"$b" ) &
    wait
    echo "A: $(tail -1 "$a")   B: $(tail -1 "$b")"
    if grep -q 'rc=0' "$a" && grep -q 'rc=3' "$b"; then
      echo "SELFTEST OK (lock enforced)"
      rm -f "$a" "$b" "$lf"
      exit 0
    fi
    echo "SELFTEST FAILED"; cat "$a" "$b"; rm -f "$a" "$b" "$lf"; exit 1 ;;

  --job)
    JID="${2:-}"
    [ -n "$JID" ] || { echo "Usage: boxlock.sh --job <JOB_ID>" >&2; exit 2; }
    JDIR="$CHAIN_RUN_DIR/boxlock-jobs"
    PIDF="$JDIR/$JID.pid"
    RCF="$JDIR/$JID.rc"
    LOGF="$JDIR/$JID.log"
    [ -f "$PIDF" ] || [ -f "$RCF" ] || { echo "Unknown boxlock job: $JID" >&2; exit 2; }
    while [ ! -f "$RCF" ]; do
      if [ -f "$PIDF" ]; then
        JPID=$(cat "$PIDF" 2>/dev/null || true)
        [ -n "$JPID" ] && ! kill -0 "$JPID" 2>/dev/null && break
      fi
      sleep 1
    done
    RC=$(cat "$RCF" 2>/dev/null || echo 1)
    [ -f "$LOGF" ] && tail -n 40 "$LOGF"
    echo "rc=$RC log=$LOGF"
    exit "$RC" ;;
esac

BG_MODE=0

while [ $# -gt 0 ]; do
  case "$1" in
    --bg)     BG_MODE=1; WAIT=0; shift ;;
    --wait)   WAIT="$2"; shift 2 ;;
    --posten) POSTEN="$2"; shift 2 ;;
    --)       shift; break ;;
    *) break ;;
  esac
done
CMD="${*:-}"
[ -n "$CMD" ] || { echo "boxlock.sh: missing command" >&2; exit 2; }

if [ "$BG_MODE" = "1" ]; then
  JDIR="$CHAIN_RUN_DIR/boxlock-jobs"
  mkdir -p "$JDIR"
  JID="${POSTEN}-$(date '+%Y%m%d-%H%M%S')-$$"
  LOGF="$JDIR/$JID.log"
  PIDF="$JDIR/$JID.pid"
  RCF="$JDIR/$JID.rc"
  (
    BOXLOCK_FILE="$BOXF" WAIT=0 "$0" --wait 0 --posten "$POSTEN" -- "$CMD" >"$LOGF" 2>&1
    echo $? > "$RCF"
  ) </dev/null >/dev/null 2>&1 &
  echo $! > "$PIDF"
  echo "job=$JID log=$LOGF"
  exit 0
fi
case "$WAIT" in ''|*[!0-9]*) echo "boxlock.sh: --wait must be an integer (0 = unlimited)" >&2; exit 2 ;; esac

tmp_body=$(mktemp /tmp/.boxlock.XXXXXX.sh)
cat > "$tmp_body" <<'EOF'
#!/usr/bin/env bash
set -u
export MI_BOXLOCK_HELD=1
trap ': > "$BOXLOCK_PATH"' EXIT
printf '%s %s (pid=%s)\n' "$BOXLOCK_POSTEN" "$(date -Is)" "$$" > "$BOXLOCK_PATH"
echo "BOXLOCK_LOCKED=$(date +%s)"
eval "$BOXLOCK_CMD"
EOF
chmod +x "$tmp_body"

t_wait0=$(date +%s)
export BOXLOCK_PATH="$BOXF" BOXLOCK_POSTEN="$POSTEN" BOXLOCK_CMD="$CMD"

if [ "$WAIT" = "0" ]; then
  log "queuing (unlimited wait) on $BOXF"
  OUT=$(flock -E 3 "$BOXF" bash "$tmp_body" 2>&1)
  rc=$?
else
  OUT=$(flock -E 3 -w "$WAIT" "$BOXF" bash "$tmp_body" 2>&1)
  rc=$?
fi
rm -f "$tmp_body"

[ -n "$OUT" ] && printf '%s\n' "$OUT"

t_locked=$(printf '%s\n' "$OUT" | sed -n 's/^BOXLOCK_LOCKED=\([0-9][0-9]*\).*/\1/p' | head -1)
t_end=$(date +%s)
if [ -n "$t_locked" ]; then
  waited=$((t_locked - t_wait0))
  held=$((t_end - t_locked))
  printf '%s posten=%s waited=%ss held=%ss rc=%s\n' "$(date -Is)" "$POSTEN" "$waited" "$held" "$rc" >> "$WAITLOG"
elif [ "$rc" -eq 3 ]; then
  log "busy (rc=3 after ${WAIT}s)"
fi

exit "$rc"
