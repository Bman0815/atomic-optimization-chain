#!/usr/bin/env bash
# demo.sh — End-to-end local verification in an isolated temp sandbox (zero GPU / zero API keys).
# Exercises: init -> build_ctx -> mock worker -> report_gate -> push-chain-state ->
#            boxlock --selftest -> mi_preflight gap --selftest -> state_write --lock-test -> sota_call --dry-run.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
TMP="$(mktemp -d /tmp/atomic-chain-demo.XXXXXX)"
trap 'rm -rf "$TMP"' EXIT

export CHAIN_ROOT="$REPO_ROOT"
export CHAIN_CONFIG_FILE="$TMP/chain.env"
export CHAIN_TASKS_DIR="$TMP/tasks"
export CHAIN_RUN_DIR="$TMP/run"
export CHAIN_DOCS_DIR="$TMP/docs-state"
export CHAIN_JOURNAL_DIR="$TMP/journal"
export CHAIN_SCRATCH_DIR="$TMP/scratch"
export CHAIN_BOXLOCK_FILE="$TMP/box.lock"
export AGENT_BACKEND="mock"
export AGENT_MODEL="demo-mock"
export CHAIN_MIN_CTX_CHARS="500"

echo "=== 1/7 Workspace Init ==="
bash "$SCRIPT_DIR/init.sh"

cat > "$CHAIN_TASKS_DIR/A001.md" <<'EOF'
# A001 — Demo Atomic Task

- **WHAT:** Verify the full local pipeline from task file to gated report.
- **WHERE:** Local sandbox workspace.
- **HOW:** Run mock worker via pipeline.sh and validate output with report_gate.py.
- **WHY:** Baseline 10.00 ms -> target <= 9.50 ms (-5%).
- **GATE:** Bit-exact parity and valid ADOPTION + BELEG sections.
EOF
echo "A001" >> "$CHAIN_RUN_DIR/kette_queue.txt"

echo "=== 2/7 Pipeline Run (mock worker + build_ctx + report_gate + ledger.jsonl) ==="
bash "$SCRIPT_DIR/pipeline.sh" --no-src --backend mock A001

echo "=== 3/7 Local State Snapshot (push-chain-state.py) ==="
python3 "$SCRIPT_DIR/push-chain-state.py"

echo "=== 4/7 Boxlock Mutual-Exclusion Selftest ==="
bash "$SCRIPT_DIR/boxlock.sh" --selftest

echo "=== 5/7 Preflight Gap-Discipline Selftest (9 cases) ==="
python3 "$SCRIPT_DIR/mi_preflight.py" gap --selftest

echo "=== 6/7 Atomic STATE.md Concurrent Writer Test ==="
python3 "$SCRIPT_DIR/state_write.py" --lock-test

echo "=== 7/7 Gated Single-Order Dry-Run (sota_call.sh) ==="
bash "$SCRIPT_DIR/sota_call.sh" --dry-run "$CHAIN_TASKS_DIR/A001.md"

echo ""
echo "ALL 7 END-TO-END CHECKS PASSED!"
