# Cron Job: Hourly Supervisor

- **Schedule:** `0 * * * *`
- **Command:** `bash {{CHAIN_SCRIPTS_DIR}}/kette_hourly.sh`
- **Purpose:** Emits a single hourly progress summary (completed tasks, open queue depth, recent failures, lock state) and triggers `NOTIFY_CMD` if configured.
