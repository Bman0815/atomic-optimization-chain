#!/usr/bin/env bash
# run_arm_ab.sh — Single-call A/B measurement wrapper (token-efficient).
#
# Acquires the local machine lock (boxlock.sh), optionally restarts the target server
# with a single arm flag (KEY=VAL), waits for health, runs the benchmark script,
# restores the baseline server, writes the full log to disk, and prints <= 40 lines.
#
# Usage:
#   scripts/run_arm_ab.sh --posten T001 --tag base  --bench ./bench.sh --args "base"
#   scripts/run_arm_ab.sh --posten T001 --tag opt1  --arm "OPT_FLAG=1" --bench ./bench.sh --args "opt1"
#   scripts/run_arm_ab.sh --posten T001 --tag opt1  --arm "OPT_FLAG=1" --bench ./bench.sh --no-restore
#   scripts/run_arm_ab.sh --posten T001 --tag restore --restore
set -euo pipefail
# shellcheck source=lib_env.sh
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib_env.sh"

POSTEN="${MI_POSTEN:-unknown}"
TAG="run"
ARM=""
BENCH=""
BARGS=""
DO_RESTORE=1
RESTORE_ONLY=0
HEALTH_TIMEOUT="${SERVE_HEALTH_TIMEOUT:-120}"

while [ $# -gt 0 ]; do
  case "$1" in
    --posten)     POSTEN="$2"; shift 2 ;;
    --tag)        TAG="$2"; shift 2 ;;
    --arm)        ARM="$2"; shift 2 ;;
    --bench)      BENCH="$2"; shift 2 ;;
    --args)       BARGS="$2"; shift 2 ;;
    --no-restore) DO_RESTORE=0; shift ;;
    --restore)    RESTORE_ONLY=1; DO_RESTORE=1; shift ;;
    -h|--help)
      sed -n '2,12p' "$0"
      exit 0 ;;
    *) echo "Unknown arg: $1" >&2; exit 2 ;;
  esac
done

if [ "$RESTORE_ONLY" = "0" ] && [ -z "$BENCH" ]; then
  echo "Usage: run_arm_ab.sh --posten ID --tag TAG [--arm KEY=VAL] --bench CMD [--args ARGS] [--no-restore|--restore]" >&2
  exit 2
fi

RAW_DIR="$CHAIN_RUN_DIR/kette/$POSTEN/raw"
mkdir -p "$RAW_DIR"
STAMP=$(date '+%Y%m%d-%H%M%S')
LOGF="$RAW_DIR/arm_ab_${TAG}-${STAMP}.log"
INNER=$(mktemp)
trap 'rm -f "$INNER"' EXIT

cat > "$INNER" <<'EOF'
#!/usr/bin/env bash
set -uo pipefail
wait_health() {
  [ -z "${SERVE_HEALTH_URL:-}" ] && return 0
  local i
  for i in $(seq 1 "${HEALTH_TIMEOUT:-120}"); do
    if curl -fsS --max-time 2 "$SERVE_HEALTH_URL" >/dev/null 2>&1; then
      echo "HEALTH=200 (${i}s)"
      return 0
    fi
    sleep 1
  done
  echo "HEALTH=TIMEOUT" >&2
  return 1
}
stop_srv() {
  [ -n "${SERVE_STOP_CMD:-}" ] && eval "$SERVE_STOP_CMD" || true
}
start_srv() {
  local arm_env="${1:-}"
  [ -z "${SERVE_START_CMD:-}" ] && return 0
  if [ -n "$arm_env" ]; then
    env $arm_env bash -c "$SERVE_START_CMD"
  else
    bash -c "$SERVE_START_CMD"
  fi
}

if [ "${RESTORE_ONLY:-0}" = "1" ]; then
  stop_srv
  start_srv ""
  wait_health
  exit $?
fi

stop_srv
start_srv "${ARM:-}"
wait_health || exit 1

echo "=== BENCH START: ${TAG} (arm=${ARM:-baseline}) ==="
if [ -n "${ARM:-}" ] && [ -z "${SERVE_START_CMD:-}" ]; then
  env $ARM bash -c "$BENCH $BARGS"
else
  bash -c "$BENCH $BARGS"
fi
BRC=$?
echo "=== BENCH END: rc=$BRC ==="

if [ "${DO_RESTORE:-1}" = "1" ] && [ -n "${SERVE_START_CMD:-}" ]; then
  stop_srv
  start_srv ""
  wait_health || echo "RESTORE_WARN=health_failed"
fi
exit "$BRC"
EOF
chmod +x "$INNER"

RC=0
HEALTH_TIMEOUT="$HEALTH_TIMEOUT" RESTORE_ONLY="$RESTORE_ONLY" DO_RESTORE="$DO_RESTORE" \
ARM="$ARM" TAG="$TAG" BENCH="$BENCH" BARGS="$BARGS" \
  "$CHAIN_SCRIPTS_DIR/boxlock.sh" --wait 0 --posten "$POSTEN" -- "bash '$INNER'" >"$LOGF" 2>&1 || RC=$?

tail -n 38 "$LOGF"
echo "rc=$RC log=$LOGF"
exit "$RC"
