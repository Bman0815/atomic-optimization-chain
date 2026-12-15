# Cron Job: Server Health Watchdog (Optional)

- **Schedule:** `*/10 * * * *`
- **Command:** Checks `SERVE_HEALTH_URL` (only when `CHAIN_BOXLOCK_FILE` is free!) and invokes `SERVE_RESTART_CMD` if down.
- **Critical Rule:** NEVER restart the production server while `boxlock.sh` is held by an active benchmark task.
