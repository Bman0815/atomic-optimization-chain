# 02 — Architecture: actors, files, data flow

## 1. One machine, one lock, N strands

Everything runs on the target machine. `config/chain.env` (copy of `config/chain.env.example`,
gitignored) is the single configuration surface: directories, the target project, the worker CLI
backend, optional server health/restart hooks, optional gates. `scripts/lib_env.sh` (sourced by
every shell script) and `scripts/lib_env.py` (imported by every Python script) load it and provide
the path defaults.

```
  $CHAIN_TASKS_DIR/A###.md  ──>  queue file  ──>  strand lease  ──>  worker (LLM CLI)  ──>  w1.md
        ▲                                                               │                     │
        │                                                          boxlock.sh           report_gate.py
        │                                                    (one hardware owner          (report ≠ work)
        │                                                       at a time)                    │
        │                                                             ▼                     ▼
   next task <── STATE.md (contracted, flock) <── ledger.jsonl <── run + gate <─────────────┘
        ▲
        └── supervision: ticker / watcher / hourly / tick / self-tests (cron)
```

The worker model is **not** per call: `scripts/model_switch.py` writes backend/provider/model into
`config/chain.env`; every launcher (`pipeline.sh`, `dispatch.sh`, `sota_call.sh`, `kette_batch.sh`)
reads it through `lib_env`.

## 2. Directory layout (relative to `$CHAIN_ROOT`, all overridable in `config/chain.env`)

```
tasks/                     A###.md task files (optional A###.retry.md)
run/
  kette_queue.txt          plain list, one task ID per line, # are comments
  kette_backlog.txt        IDs parked behind a queue cap
  kette/                   work root — one directory per task: <ID>/
    <ID>/w1.md             report of the worker (w2, w3 … if np > 1)
    <ID>/w1.log            raw worker output
    <ID>/ctx-w1.md         the assembled context
    <ID>/ledger.jsonl      one line per run: status, rc, report_gate_ok, elapsed_s, backend, model
    <ID>/w1.status …       gate/status markers (tool-dependent)
  leases/<ID>.lease        JSON {posten, strand, pid, ts, host}
  leases/done.jsonl        release lines
  leases/fails.jsonl       failed tries per task (for --max-try)
  strands.env              STRANDS=1|2|4  … read by kette_driver.sh
  boxlock.log, boxlock-waits.log   lock log + wait sums
  kette-watch.log, kette-hourly.log, kette-offen-watch.log …
  chain-state.json         state snapshot (push-chain-state.py)
  sota/                    orders / log.jsonl / HALT for the external-order interface
docs-state/                STATE.md, LEDGER.md, LESSONS-LEARNED.md, STATE.history.md
journal/                   month.md, erfahrung.jsonl, ideas
prompts/                   SYSTEMPROMPT-*.md (roles), WORKER_BLOCK.md, _HARTE-REGELN.md,
                           ketten_ticker.md, cron-*.md
config/chain.env           your local config (gitignored) — never commit it
scripts/                   the toolkit (see docs/07-scripts.md)
examples/kette-driver.service   systemd user unit template for the driver
templates/TASK-TEMPLATE.md, BELEG-FORMAT.md
```

## 3. Data flow

```
 idea ─▶ tasks/A###.md (one question, expected effect, WHAT/WHERE/HOW/WHY/GATE)
            │  ID appended to run/kette_queue.txt (neue_aufgabe.sh or by hand)
            ▼
   kette_driver.sh  (systemd unit examples/kette-driver.service, nohup, or cron)
            │  reads $CHAIN_RUN_DIR/strands.env -> STRANDS (default 2)
   ┌────────┴───────────────┐
   ▼ STRANDS=1               ▼ STRANDS>=2
 kette_batch.sh: serial   kette_strands.sh: N loops; each claims via strand_lease.py,
 loop, re-reads queue     runs pipeline.sh, releases; stall/no-action alarms
            └────────┬───────┘
                     ▼
               pipeline.sh --sys SYSTEMPROMPT-<role>.md [--out DIR] (A001 A002 … | --start/--end)
                     │  build_ctx.py (system prompt + task + placeholders; min context gate),
                     │  run_agent_cli per variant ({{IDX}}/{{IDX1}}/{{VARIANT}}), own log
                     ▼
               worker (stateless LLM CLI) → report w<i>.md + artefacts in run/kette/<ID>/
                     │  ledger.jsonl line: status ok|failed, report_gate_ok, elapsed_s, …
                     ▼
            report_gate.py (report ≠ work) · mi_preflight.py pre/post · state_write.py
                     │
                     ▼
            next task … (supervisors restart a dead driver; selftests gate the ticker)
```

`kette_driver.sh` reads `STRANDS` from `$CHAIN_RUN_DIR/strands.env` and `exec`s `kette_batch.sh`
(serial) or `kette_strands.sh` (parallel). `kette_batch.sh` re-reads the queue before every task
(so appending/removing a line takes effect without a restart) and, with N ≥ 2, delegates to
`kette_strands.sh`. Return codes: 0 queue drained, 1 ALARM (reason in the log), 3 another instance
holds the lock.

## 4. The strand loop, in detail

Each strand (background bash loop; `kette_strands.sh --worker '<cmd>'` replaces the worker for
self-tests) repeats:

1. `strand_lease.py claim --strand sN` — scan the queue top-down; skip IDs already leased or done;
   create `leases/<ID>.lease` with `O_EXCL` under `flock .claim.lock`; write the **strand's** pid
   (not the helper's), the timestamp, the host. A lease is expired if its pid is dead on the same
   host **or** older than `LEASE_MAX` (default 3600 s); expired leases are reaped on the next scan.
   `--max-try` (default 3): a task that failed that often stays in the queue for the human.
2. Heartbeat: the strand keeps `ts` fresh in its lease file while it works.
3. Work: `pipeline.sh` (or the test worker). Everything that builds/benchmarks goes through
   `boxlock.sh` — the strand's process blocks in 300-s slices (`--wait 0`) until the lock is free;
   waits are logged to `$CHAIN_RUN_DIR/boxlock-waits.log` with their sum.
4. `strand_lease.py release --posten <ID> --strand sN [--status ok|failed]` — delete the lease,
   append a line to `leases/done.jsonl`.
5. Alarm conditions: a strand without log growth for `STALL_MIN` (120 min) → ALARM (not killed);
   `NOACTION_MAX` (3) runs with an open queue and no result → ALARM + stop (`ALARM.txt`);
   return code 1. Task considered done when its ledger has a line with `status` starting `ok`.

## 5. The lock

- **`boxlock.sh [--wait S] [--posten ID] -- '<command>'`** — wraps any command that builds, runs
  the bit-gate or benchmarks: `flock -E 3 -w 300 <lockfile> -c …` (default lock file
  `/tmp/atomic-chain-box.lock`, `CHAIN_BOXLOCK_FILE`). While held, the task ID and timestamp are
  written into the lock file; `mi_preflight.py pre` reads that and refuses to measure if it names a
  foreign task. `--wait 0` = queue instead of fail (waits in 300-s pieces; logs the wait). rc 3 =
  not acquired; rc 2 usage.
- **`strand_worktree.sh up N`** — `git worktree add $CHAIN_STRANDS_DIR/sN/tree HEAD` per strand and
  a private `build` dir; the reference tree stays the anchor (`status` shows HEAD, dirty state and
  the optional `CHAIN_ANCHOR_FILE` hash).
- **`push-chain-state.py`** — reads `$CHAIN_RUN_DIR/kette`, the queue and the tasks; writes
  `$CHAIN_RUN_DIR/chain-state.json` atomically; optional `STATE_PUSH_HOOK` (e.g. scp to another
  host, or a webhook). One direction, no round-trip.

## 6. File formats at a glance

**Task file** — `templates/TASK-TEMPLATE.md`: `# A### — title`, WHAT / WHERE / HOW / WHY / GATE,
background facts with sources, mandatory output format, rules.

**Queue line** — `A123` (comment lines start with `#`).

**Lease** — `{"posten":"A123","strand":"s2","pid":4242,"ts":1765...,"host":"…"}`.

**Ledger** — `ledger.jsonl`, one line per run:
`{"ts":"…","posten":"A123","idx":1,"status":"ok","rc":0,"report_gate_ok":true,"elapsed_s":57,"backend":"…","model":"…","report":"w1.md"}`.
A task is **done** when its ledger has a line with `status` starting `ok`.

**Report** — `w<i>.md`: `SCOUT:` line, `## VORGESCHICHTE`, `## NUMBERS`, `## VERDICT`, `## ADOPTION`
(`ADOPTION: yes|no` or `ja|nein`, not a placeholder), `## BELEG` (one line per measurement,
`templates/BELEG-FORMAT.md`), `## FOLGE`.

**BELEG line** — the canonical measurement sentence: `mechanism / what / where / how / before /
after / delta / hardware / model / workload / bit_exact / verdict / source / date / raw /
external`. All other media are withdrawals from it.

**STATE.md** — `# STATE — …`; an anchor table (one row per path/mode: measurement with median,
throughput, quality/acceptance, energy, binary/config/task), then the constraints and the
"what a task owes at its end" block. A task that changes the anchor writes a full row; a task that
only reports says so.

## 7. Config surface (where things are switched)

| What | Where |
|---|---|
| directories, target project, hardware spec, goal line | `config/chain.env` |
| worker backend/provider/model | `scripts/model_switch.py --backend … --model …` (writes `config/chain.env`) |
| number of strands | `$CHAIN_RUN_DIR/strands.env` (`STRANDS=1|2|4`) or `CHAIN_STRANDS` in the config |
| queue file | `QUEUE_FILE` env (default `$CHAIN_RUN_DIR/kette_queue.txt`) |
| lease expiry / stall / retries / locks | `LEASE_MAX`, `STALL_MIN`, `NOACTION_MAX`, `MAX_TRY`, `CHAIN_BOXLOCK_FILE` |
| system prompt per role | `prompts/SYSTEMPROMPT-<ROLE>.md` |
| cron jobs | your scheduler (`docs/06-cron-oversight.md`); on this box they are Hermes cron entries |
| systemd unit | `examples/kette-driver.service` → `~/.config/systemd/user/` |
