# Cron Job: Pipeline & Report Gate Guard

- **Schedule:** `*/30 * * * *`
- **Command:** `python3 {{CHAIN_SCRIPTS_DIR}}/report_gate.py --scan && python3 {{CHAIN_SCRIPTS_DIR}}/scratch_guard.py`
- **Purpose:** Audits recent reports against `report_gate.py` (preventing false-positive "ok" runs) and rescues valuable artifacts from temporary scratch directories.
