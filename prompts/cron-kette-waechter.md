# Cron Job: Chain Watcher (Every 20 Minutes)

- **Schedule:** `*/20 * * * *`
- **Command:** `bash {{CHAIN_SCRIPTS_DIR}}/kette_watch.sh`
- **Purpose:** Pure script watchdog (zero LLM tokens) that checks whether the configured driver process is alive when open tasks remain in `kette_queue.txt`.
