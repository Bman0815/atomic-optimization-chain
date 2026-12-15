#!/usr/bin/env bash
# lib_env.sh — Shared environment loader & agent runner for Atomic Optimisation Chain.
# Sourced by all shell scripts in scripts/. Runs 100% locally on the target machine.

_LIB_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
export CHAIN_ROOT="${CHAIN_ROOT:-$(cd "$_LIB_DIR/.." && pwd)}"
export CHAIN_SCRIPTS_DIR="${CHAIN_SCRIPTS_DIR:-$CHAIN_ROOT/scripts}"
export CHAIN_CONFIG_FILE="${CHAIN_CONFIG_FILE:-$CHAIN_ROOT/config/chain.env}"

if [ -f "$CHAIN_CONFIG_FILE" ]; then
  # shellcheck disable=SC1090
  set -a
  source "$CHAIN_CONFIG_FILE"
  set +a
fi

export CHAIN_TASKS_DIR="${CHAIN_TASKS_DIR:-$CHAIN_ROOT/tasks}"
export CHAIN_RUN_DIR="${CHAIN_RUN_DIR:-$CHAIN_ROOT/run}"
export CHAIN_DOCS_DIR="${CHAIN_DOCS_DIR:-$CHAIN_ROOT/docs-state}"
export CHAIN_PROMPTS_DIR="${CHAIN_PROMPTS_DIR:-$CHAIN_ROOT/prompts}"
export CHAIN_JOURNAL_DIR="${CHAIN_JOURNAL_DIR:-$CHAIN_ROOT/journal}"
export CHAIN_STRANDS_DIR="${CHAIN_STRANDS_DIR:-$CHAIN_RUN_DIR/strands}"
export CHAIN_BOXLOCK_FILE="${CHAIN_BOXLOCK_FILE:-/tmp/atomic-chain-box.lock}"
export CHAIN_SCRATCH_DIR="${CHAIN_SCRATCH_DIR:-/tmp/atomic-chain-scratch}"
export CHAIN_RESCUED_DIR="${CHAIN_RESCUED_DIR:-$CHAIN_RUN_DIR/rescued}"

export CHAIN_ENGINE_DIR="${CHAIN_ENGINE_DIR:-$CHAIN_ROOT/workspace}"
export CHAIN_BUILD_DIR="${CHAIN_BUILD_DIR:-$CHAIN_ENGINE_DIR/build}"
export CHAIN_ANCHOR_FILE="${CHAIN_ANCHOR_FILE:-}"
export CHAIN_HARDWARE_SPEC="${CHAIN_HARDWARE_SPEC:-LOCAL_MACHINE}"
export CHAIN_GOAL_LINE="${CHAIN_GOAL_LINE:-Measurable, verified speedup at identical output quality.}"

export AGENT_BACKEND="${AGENT_BACKEND:-custom}"
export AGENT_PROVIDER="${AGENT_PROVIDER:-YOUR_PROVIDER}"
export AGENT_MODEL="${AGENT_MODEL:-YOUR_MODEL_ID}"
export AGENT_BASE_URL="${AGENT_BASE_URL:-}"
export AGENT_TIMEOUT_SEC="${AGENT_TIMEOUT_SEC:-3600}"
export CHAIN_STRANDS="${CHAIN_STRANDS:-2}"
export CHAIN_MIN_CTX_CHARS="${CHAIN_MIN_CTX_CHARS:-2000}"
export CHAIN_MIN_REPORT_BYTES="${CHAIN_MIN_REPORT_BYTES:-3000}"

# Optional notification helper (no-op if NOTIFY_CMD is unset)
chain_notify() {
  local subject="${1:-atomic-chain}"
  local body="${2:-}"
  if [ -n "${NOTIFY_CMD:-}" ]; then
    printf '%s\n' "$body" | eval "$NOTIFY_CMD \"\$subject\"" >/dev/null 2>&1 || true
  fi
}

# Unified LLM agent CLI invocation: run_agent_cli <context_file> <log_file>
run_agent_cli() {
  local CTX="$1"
  local LOG="$2"
  local rc=0
  case "${AGENT_BACKEND}" in
    claude)
      local args=(-p)
      [ -n "${AGENT_MODEL:-}" ] && [ "$AGENT_MODEL" != "YOUR_MODEL_ID" ] && args+=(--model "$AGENT_MODEL")
      timeout "${AGENT_TIMEOUT_SEC}" claude "${args[@]}" < "$CTX" > "$LOG" 2>&1 || rc=$?
      ;;
    codex)
      local args=(exec)
      [ -n "${AGENT_MODEL:-}" ] && [ "$AGENT_MODEL" != "YOUR_MODEL_ID" ] && args+=(--model "$AGENT_MODEL")
      timeout "${AGENT_TIMEOUT_SEC}" codex "${args[@]}" - < "$CTX" > "$LOG" 2>&1 || rc=$?
      ;;
    opencode)
      local mspec="$AGENT_MODEL"
      [ -n "${AGENT_PROVIDER:-}" ] && [ "$AGENT_PROVIDER" != "YOUR_PROVIDER" ] && mspec="${AGENT_PROVIDER}/${AGENT_MODEL}"
      timeout "${AGENT_TIMEOUT_SEC}" opencode run --model "$mspec" < "$CTX" > "$LOG" 2>&1 || rc=$?
      ;;
    hermes)
      local args=(chat --query-file "$CTX" --oneshot)
      [ -n "${AGENT_PROVIDER:-}" ] && args+=(--provider "$AGENT_PROVIDER")
      [ -n "${AGENT_BASE_URL:-}" ] && args+=(--base-url "$AGENT_BASE_URL")
      [ -n "${AGENT_MODEL:-}" ] && args+=(-m "$AGENT_MODEL")
      timeout "${AGENT_TIMEOUT_SEC}" hermes "${args[@]}" > "$LOG" 2>&1 || rc=$?
      ;;
    mock)
      cat <<EOF > "$LOG"
SCOUT: none — mock worker dry-run
## VORGESCHICHTE
Mock run for end-to-end pipeline verification.
## NUMBERS
baseline: 10.00 ms -> candidate: 9.50 ms (-5.0%)
## VERDICT
Mock gate passed; bit-exact parity confirmed on synthetic fixture.
## ADOPTION
ADOPTION: nein · dry-run mock worker · none
## BELEG
B1 | mechanism=mock | what=demo_run | where=local | how=mock_worker | before=10.00ms | after=9.50ms | delta=-5.0% | hardware=${CHAIN_HARDWARE_SPEC} | model=mock | workload=demo | bit_exact=yes | verdict=ok | source=demo | date=$(date +%F) | raw=none | external=no
## FOLGE
none
$(printf '# padding line for report_gate minimum size check %.0s\n' $(seq 1 60))
EOF
      rc=0
      ;;
    custom|*)
      if [ -z "${AGENT_CMD:-}" ]; then
        echo "ERROR: AGENT_BACKEND=custom requires AGENT_CMD in config/chain.env" > "$LOG"
        return 2
      fi
      export CTX
      timeout "${AGENT_TIMEOUT_SEC}" bash -c "$AGENT_CMD" > "$LOG" 2>&1 || rc=$?
      ;;
  esac
  return "$rc"
}

# chain_procs <pgrep-regex> — number of running processes of THIS installation whose command line
# matches the pattern (path must contain $CHAIN_SCRIPTS_DIR/). Keeps a second chain on the same
# machine from being counted as "our worker is running" (needed for tests and multi-install hosts).
chain_procs() {
  local rx="$1" n
  n=$(pgrep -af "$rx" 2>/dev/null | grep -F -- "$CHAIN_SCRIPTS_DIR/" | wc -l)
  n=${n:-0}; echo $((n + 0))
}
