#!/usr/bin/env bash
# init.sh — Bootstrap local workspace directories, config/chain.env, STATE.md, and LEDGER.md.
# Idempotent: never overwrites existing config or state files.
set -euo pipefail
# shellcheck source=lib_env.sh
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib_env.sh"

mkdir -p "$CHAIN_TASKS_DIR" \
         "$CHAIN_RUN_DIR/kette" \
         "$CHAIN_RUN_DIR/leases" \
         "$CHAIN_RUN_DIR/sota/orders" \
         "$CHAIN_RUN_DIR/sota/results" \
         "$CHAIN_DOCS_DIR" \
         "$CHAIN_JOURNAL_DIR"

if [ ! -f "$CHAIN_CONFIG_FILE" ] && [ -f "$CHAIN_ROOT/config/chain.env.example" ]; then
  cp "$CHAIN_ROOT/config/chain.env.example" "$CHAIN_CONFIG_FILE"
  echo "[init] created $CHAIN_CONFIG_FILE (edit AGENT_BACKEND, AGENT_MODEL, CHAIN_ENGINE_DIR)"
else
  echo "[init] config exists: $CHAIN_CONFIG_FILE"
fi

if [ ! -f "$CHAIN_RUN_DIR/kette_queue.txt" ]; then
  cat > "$CHAIN_RUN_DIR/kette_queue.txt" <<'EOF'
# Atomic Optimisation Chain queue — one task ID per line (lines starting with # are ignored)
EOF
  echo "[init] created $CHAIN_RUN_DIR/kette_queue.txt"
fi

if [ ! -f "$CHAIN_DOCS_DIR/STATE.md" ]; then
  cat > "$CHAIN_DOCS_DIR/STATE.md" <<EOF
# STATE — Optimization Baseline & Active Anchors

- **Updated:** $(date -Is)
- **Hardware:** ${CHAIN_HARDWARE_SPEC}
- **Target repo:** ${CHAIN_ENGINE_DIR}
- **Current anchor:** <record your baseline latency / throughput / memory / determinism hash here>

## Active Constraints
- Bit-exact output (or explicit bounded quality/KL gate).
- Fixed power/clock/thermal state across A/B pairs.

## Adopted Wins
| Task | Change | Before -> After | Delta | Bit-Exact |
|---|---|---|---|---|
| (baseline) | initial state | — | — | yes |
EOF
  echo "[init] created $CHAIN_DOCS_DIR/STATE.md"
fi

if [ ! -f "$CHAIN_DOCS_DIR/LEDGER.md" ]; then
  cat > "$CHAIN_DOCS_DIR/LEDGER.md" <<'EOF'
# LEDGER — Append-Only Measurement Log

Record every completed task with its canonical `BELEG` block (see `templates/BELEG-FORMAT.md`).
EOF
  echo "[init] created $CHAIN_DOCS_DIR/LEDGER.md"
fi

if [ ! -f "$CHAIN_DOCS_DIR/LESSONS-LEARNED.md" ]; then
  cat > "$CHAIN_DOCS_DIR/LESSONS-LEARNED.md" <<'EOF'
# LESSONS LEARNED — Confirmed Wins & Refuted Dead Ends

Add concise entries here whenever a mechanism is definitively proven or refuted so future workers do not repeat dead ends.
EOF
  echo "[init] created $CHAIN_DOCS_DIR/LESSONS-LEARNED.md"
fi

echo "[init] workspace ready at $CHAIN_ROOT"
