# 06 — Cron oversight: the jobs that notice when nothing is happening

A chain runs unattended for hours between human sessions. These jobs are the difference between
"it ran" and "it stood still silently". Each does **one** thing, writes one log line, and either
restarts nothing, restarts the driver, or reports. The exact job descriptions are in
`prompts/cron-*.md`; the LLM supervisor prompt is `prompts/ketten_ticker.md`.

## The jobs

| Job | Schedule | Command | Type | Report |
|---|---|---|---|---|
| `ketten-ticker` (`cron-ketten-ticker.md`) | every 20 m | prompt `prompts/ketten_ticker.md` (LLM); script-only fallback `kette_tick.sh` | LLM supervision **only** | chat/notification |
| `kette-waechter` (`cron-kette-waechter.md`) | every 20 m | `bash scripts/kette_watch.sh` | pure script | local log |
| `kette-stuendlich` (`cron-kette-stuendlich.md`) | hourly | `bash scripts/kette_hourly.sh` | script (always prints a status line) | notification |
| `pipeline-waechter` (`cron-pipeline-waechter.md`) | every 30 m | `report_gate.py --scan && scratch_guard.py` | pure scripts | local/notification |
| `chain-state-push` (`cron-chain-state-push.md`) | every 1 m | `push-chain-state.py` | script; snapshot → `chain-state.json` (+ optional hook) | local |
| serve watchdog (`cron-serve-ensure.md`, optional) | every 10 m | when `SERVE_HEALTH_URL` is configured: curl it **only if the box lock is free**, then `SERVE_RESTART_CMD` | script | notification |

Suggested optional serve-watchdog command (no separate script needed):

```bash
flock -n "$CHAIN_BOXLOCK_FILE" true && { curl -sf -m 5 "$SERVE_HEALTH_URL" >/dev/null \
  || eval "$SERVE_RESTART_CMD"; }
```

## What each job is allowed to do

**`ketten-ticker` (LLM, every 20 min)** — the supervisor, not the worker. Its prompt's **step 0
is a self-test**: `python3 scripts/kette_selftest.py` must print `ALL PASSED`; otherwise start
nothing and report `TICK: alarm selftest`. Then: read the pause flag, the queue, leases, box lock
status and log age, and apply the decision table:

| # | Condition (read, not guessed) | Action |
|---|---|---|
| A | Queue empty | none — report done |
| B | Driver running and log advanced < 120 min ago | none — healthy |
| C | Driver running, no log/report growth > 120 min | treat as hung: read the task's `w1.log` tail, stop the driver, leave the queue, restart with `nohup kette_driver.sh >> … &` |
| D | No driver, no `pipeline.sh` process, queue non-empty | start the driver (`nohup … kette_driver.sh … &`, or `systemctl --user start kette-driver` if the unit exists) |
| E | Queue empty, no driver | none — report finished |
| F | Lease older than its TTL with a dead holder | report; may run `strand_lease.py reap` |

It measures nothing, builds nothing, never edits reports or `STATE.md`, never counts an idle
production server as "hardware busy".

**`kette_watch.sh` (20 m, no LLM)** — restarts the driver only when there is no driver
(`kette_offen|batch|strands|driver.sh`), no `pipeline.sh` run active, the queue is non-empty, and
the pause marker `$CHAIN_RUN_DIR/KETTE_PAUSIERT` is absent. Logs a stall alarm when the newest
`ledger.jsonl` under `$CHAIN_RUN_DIR/kette/*/` is older than `STALL_H=2` h. Takes a shared `flock`
(`/tmp/kette-hourly.lock`) so two supervisors never start two drivers. Starting the driver:
`systemctl --user start kette-driver` when a unit `kette-driver.service` exists (install from
`examples/kette-driver.service`), otherwise `nohup bash kette_driver.sh >> … &` fallback.

**`kette_hourly.sh` (hourly)** — prints **always** a status line (the cron delivers it): queue
depth, driver state, last log line age, recent failures, lock state. Restarts an aborted driver
(no driver process and last log line older than `STALL_MIN=120`) with its own lock; never starts
one when the queue is empty; uses `NOTIFY_CMD` if configured.

**`report_gate.py --scan` + `scratch_guard.py` (pipeline guard)** — audits all
`run/kette/*/w1.md` against the report criteria (reports that claim ok without work), and rescues
valuable artefacts from the scratch dir to `$CHAIN_RESCUED_DIR` (it never deletes). Exit 1 when a
bad report is found — the cron wrapper should surface that line.

**`push-chain-state.py` (1 min)** — reads the queue, `kette/` and the leases and writes
`$CHAIN_RUN_DIR/chain-state.json` atomically; if `STATE_PUSH_HOOK` is set, runs it with the file as
argument (e.g. `scp` to a dashboard host, or a webhook).

**`kette_tick.sh`** (script-only ticker) — cases: queue empty → nothing; `pipeline.sh` running →
nothing; strands alive → nothing; unit inactive and queue non-empty → start; unit "active" but
neither strands nor pipelines (zombie after an alarm) → restart; a `.stop` flag whose alarm reason
is gone → remove.

## Why these jobs and not one "supervisor"

| Failure | Detector |
|---|---|
| driver died after queue drain / exited early | `kette_watch.sh`, `kette_hourly.sh` |
| driver alive but all strands left their loop (zombie after an alarm) | `kette_tick.sh` |
| ticker would wait on itself | `kette_selftest.py` as step 0 of the ticker prompt |
| a claim of "ok" with no real report | `report_gate.py --scan` |
| durable files in the scratch dir | `scratch_guard.py` |
| stall with open queue > 2 h | stall alarm in `kette_watch.sh` / decisions in `kette_hourly.sh` |
| blind dashboard | `push-chain-state.py` |

## Writing a cron job for this system (conventions)

1. **One decision per job.** If the prompt needs more than a decision table, split it: a script
   decides, an LLM only reports.
2. **A script job prints state and exits non-zero on alarm**; an LLM job's prompt starts with "the
   script output in the context is the current state" and ends with "no guesses; only what the
   output shows or what you checked in a command".
3. **Never let a cron job create the state it waits for** (the 5-hour bug). If it depends on a
   lock, it must be able to say "someone else holds it" and exit 0.
4. **Short reports**: max 6 lines for the guard; one line when everything is fine and only a
   counter went up.
5. **One lock shared by the supervisors** (`/tmp/kette-hourly.lock`, flock -n).
6. **Selftests first** in the prompt of any LLM supervisor; the test's exit code is the gate.
7. **Deliver where the owner reads.** Guards → chat; watchdogs → notification hook; debug → local.

## The 5-hour bug (why the selftest exists)

The ticker saw the production server process as "hardware busy" and waited 20 ticks for a free
lock. Its own server was what kept the lock busy; nothing else was going to stop it.
`kette_selftest.py` replays the ticker's decisions (BUSY? → LOCK? → QUEUE?) on synthetic state and
exits 1 if any case is decided wrongly; it prints `ALL PASSED` on success and the ticker prompt
makes running it step 0. In the same spirit: `strand_selftest.py` (23 cases),
`boxlock.sh --selftest`, `state_write.py --lock-test`, `mi_preflight.py gap --selftest` (9 cases,
6 red) — each has at least one case that must fail.
