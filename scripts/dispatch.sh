#!/usr/bin/env bash
# dispatch.sh — Launch one or more worker runs from a system prompt + task file.
#
# Builds a self-contained context via build_ctx.py, enforces minimum context size,
# expands {{IDX}}, {{IDX1}}, {{VARIANT}}, and invokes the configured agent CLI
# from config/chain.env (claude, codex, opencode, hermes, mock, or custom).
#
# Usage:
#   dispatch.sh --sys SYSTEMPROMPT.md --task tasks/A001.md [--np 1] [--variants a,b]
#   dispatch.sh --dry-run --sys SYSTEMPROMPT.md --task tasks/A001.md
set -uo pipefail
# shellcheck source=lib_env.sh
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib_env.sh"

SYS="SYSTEMPROMPT.md"
TASK=""
NP=1
VARIANTS=""
GOAL="$CHAIN_GOAL_LINE"
OUT_BASE="$CHAIN_RUN_DIR/dispatch"
DRY=0
NO_SRC=0
RETRIES=1

while [ $# -gt 0 ]; do
  case "$1" in
    --sys)      SYS="$2"; shift 2 ;;
    --task)     TASK="$2"; shift 2 ;;
    --np)       NP="$2"; shift 2 ;;
    --variants) VARIANTS="$2"; shift 2 ;;
    --goal)     GOAL="$2"; shift 2 ;;
    --out)      OUT_BASE="$2"; shift 2 ;;
    --retries)  RETRIES="$2"; shift 2 ;;
    --no-src)   NO_SRC=1; shift ;;
    --dry-run)  DRY=1; shift ;;
    --backend)  export AGENT_BACKEND="$2"; shift 2 ;;
    --model)    export AGENT_MODEL="$2"; shift 2 ;;
    *) echo "dispatch.sh: unknown argument: $1" >&2; exit 2 ;;
  esac
done

[ -n "$TASK" ] || { echo "Usage: dispatch.sh --task <file.md> [--sys NAME] [--np N]" >&2; exit 2; }
case "$SYS"  in /*) ;; *) SYS="$CHAIN_PROMPTS_DIR/$SYS" ;; esac
case "$TASK" in /*) ;; *) [ -f "$TASK" ] || TASK="$CHAIN_TASKS_DIR/$TASK" ;; esac
[ -f "$SYS"  ] || { echo "dispatch.sh: missing system prompt: $SYS" >&2; exit 2; }
[ -f "$TASK" ] || { echo "dispatch.sh: missing task file: $TASK" >&2; exit 2; }

if [ -n "$VARIANTS" ]; then
  IFS=',' read -r -a VAR_ARR <<< "$VARIANTS"
  NP="${#VAR_ARR[@]}"
else
  VAR_ARR=()
  for i in $(seq 1 "$NP"); do VAR_ARR+=("v$i"); done
fi

STAMP="$(date +%Y%m%d-%H%M%S)"
TAG="$(basename "$TASK" .md)"
RUN_OUT="$OUT_BASE/${STAMP}-${TAG}"
mkdir -p "$RUN_OUT"

run_one() {
  local idx0="$1"
  local idx1=$((idx0 + 1))
  local var="${VAR_ARR[$idx0]}"
  local ctx="$RUN_OUT/ctx-${idx1}.md"
  local log="$RUN_OUT/run-${idx1}.log"

  local bargs=("$TASK" --sys "$SYS" --goal "$GOAL" --out "$ctx")
  [ "$NO_SRC" = "1" ] && bargs+=(--no-src)
  if ! python3 "$CHAIN_SCRIPTS_DIR/build_ctx.py" "${bargs[@]}"; then
    echo "[dispatch #$idx1] build_ctx failed" >&2
    return 1
  fi

  sed -i -e "s/{{IDX}}/$idx0/g" -e "s/{{IDX1}}/$idx1/g" -e "s/{{VARIANT}}/$var/g" "$ctx"

  if [ "$DRY" = "1" ]; then
    echo "[dispatch #$idx1] DRY-RUN backend=$AGENT_BACKEND model=$AGENT_MODEL ctx=$ctx ($(wc -c < "$ctx") B)"
    return 0
  fi

  local try=1 rc=1
  while [ "$try" -le "$((RETRIES + 1))" ]; do
    run_agent_cli "$ctx" "$log.try$try"
    rc=$?
    cp -f "$log.try$try" "$log"
    [ "$rc" -eq 0 ] && break
    try=$((try + 1))
    sleep 2
  done
  echo "[dispatch #$idx1] var=$var rc=$rc log=$log"
  return "$rc"
}

pids=()
for i in $(seq 0 $((NP - 1))); do
  run_one "$i" &
  pids+=($!)
done

fail=0
for p in "${pids[@]}"; do
  wait "$p" || fail=$((fail + 1))
done

echo "[dispatch] out=$RUN_OUT total=$NP failed=$fail"
[ "$fail" -eq 0 ]
