# Cron Job: State Snapshot (Every 1-5 Minutes)

- **Schedule:** `* * * * *`
- **Command:** `python3 {{CHAIN_SCRIPTS_DIR}}/push-chain-state.py`
- **Purpose:** Atomically updates `{{CHAIN_RUN_DIR}}/chain-state.json` and runs optional `STATE_PUSH_HOOK` for dashboards or monitors.
