# Cron Job: Chain Ticker (Every 20 Minutes)

- **Schedule:** `*/20 * * * *`
- **Command:** LLM supervisor using `prompts/ketten_ticker.md` (template variables expanded by
  `build_ctx.py`; or a plain `bash {{CHAIN_SCRIPTS_DIR}}/kette_tick.sh` for the script-only path).
- **Step 0 (mandatory):** `python3 {{CHAIN_SCRIPTS_DIR}}/kette_selftest.py` must print `ALL PASSED`;
  if it does not, start nothing and report `TICK: alarm selftest`.
- **Purpose:** detects stalled drivers, verifies selftest health, restarts the chain driver when open
  tasks exist and no pause flag is set, and applies the decision table in `prompts/ketten_ticker.md`
  (queue empty / driver alive / hung > 120 min / no driver with open queue / stale lease).
- **Never:** measure, build, edit reports or `STATE.md`, or treat an idle production server as busy.
