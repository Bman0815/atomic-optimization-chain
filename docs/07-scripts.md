# 07 — Script catalogue (`scripts/`)

All scripts are the live copies (no tokens, no credentials). They read `config/chain.env` through
`lib_env.sh` / `lib_env.py`; run them from anywhere (`<repo>/scripts/…`). Requirements: Linux (or
WSL), `bash`, `python3` (standard library only), `flock` (`util-linux`), `git`, and an agent CLI
(`claude`, `codex`, `opencode`, `hermes`) or a custom command.

## 7.1 Bootstrap & shared config

### `init.sh`
Idempotent bootstrap: creates `tasks/`, `run/`, `run/leases`, `run/sota/{orders,results}`,
`docs-state/`, `journal/`; copies `config/chain.env.example` → `config/chain.env` if absent; writes
`docs-state/STATE.md`, `LEDGER.md`, `LESSONS-LEARNED.md` and a starter queue file when missing. Never
overwrites an existing config or state.

### `demo.sh`
End-to-end verification in an isolated temp sandbox, zero GPU / zero key: init → `pipeline.sh` with
the `mock` backend (`build_ctx` → worker → `report_gate` → ledger) → `push-chain-state.py` →
`boxlock.sh --selftest` → `mi_preflight.py gap --selftest` → `state_write.py --lock-test` →
`sota_call.sh --dry-run`. Prints one line per step and `ALL 7 END-TO-END CHECKS PASSED!`.

### `lib_env.sh` / `lib_env.py`
The shared configuration loaders. `lib_env.sh` sources `config/chain.env`, exports `CHAIN_ROOT`,
`CHAIN_SCRIPTS_DIR`, `CHAIN_TASKS_DIR`, `CHAIN_RUN_DIR`, `CHAIN_DOCS_DIR`, `CHAIN_PROMPTS_DIR`,
`CHAIN_JOURNAL_DIR`, `CHAIN_STRANDS_DIR`, `CHAIN_BOXLOCK_FILE`, `CHAIN_SCRATCH_DIR`,
`CHAIN_RESCUED_DIR`, `CHAIN_ENGINE_DIR`, `CHAIN_BUILD_DIR`, `CHAIN_HARDWARE_SPEC`,
`CHAIN_GOAL_LINE`, `AGENT_BACKEND/PROVIDER/MODEL/BASE_URL/TIMEOUT_SEC`, `CHAIN_STRANDS`,
`CHAIN_MIN_CTX_CHARS`, `CHAIN_MIN_REPORT_BYTES`, and defines `chain_notify` and the unified
`run_agent_cli <context-file> <log-file>` (backend adapters: claude, codex, opencode, hermes,
custom, mock). `lib_env.py` loads the same file and exposes the path constants and `get(key,
default)`.

## 7.2 Queue & driver

### `kette_driver.sh`
The one driver a supervisor starts. Reads `STRANDS` from `$CHAIN_RUN_DIR/strands.env` (default 2)
and `exec`s `kette_batch.sh --strands N` (N ≤ 1, serial) or `kette_strands.sh --strands N --queue
… --base …`. `--plan` prints which path would be taken. Return 3 if another instance runs.

### `kette_batch.sh`
Works a queue file that can be edited **while it runs** (re-read before every task):
```
kette_batch.sh                     # $CHAIN_RUN_DIR/kette_queue.txt, STRANDS from env (default 12)
kette_batch.sh --file PATH         # another queue file
kette_batch.sh --strands N         # N tasks at once (delegates to kette_strands.sh)
kette_batch.sh --serial            # force one task after another
kette_batch.sh --plan | --list     # show the path / what is open
kette_batch.sh --add A098 [--top]  # append (or prepend) a task ID
```
With N ≥ 2 it `exec`s `kette_strands.sh`; N = 1 is the serial loop (calls `pipeline.sh`, reads the
ledger `status`; a task with status `ok*` is dropped from the queue; failed tasks go to the end,
`MAX_FAIL` consecutive failures abort; optional `SERVE_HEALTH_URL`/`SERVE_RESTART_CMD`/
`SERVE_START_CMD` checked at the end).

### `kette_strands.sh`
N strands in parallel. Each strand loops: claim a task (`strand_lease.py claim`) → `pipeline.sh`
(or a test worker via `--worker '<cmd with {POSTEN} {OUT}>'`) → release → next. Thinking is
parallel; builds/measurements are serial under `boxlock.sh`.
```
kette_strands.sh                       # 2 strands, $CHAIN_RUN_DIR/kette_queue.txt
kette_strands.sh --strands 4 --dry-run
kette_strands.sh --worker 'bash my_test_worker.sh {POSTEN} {OUT}'   # selftest hook
```
Options: `--strands N`, `--queue FILE`, `--base DIR`, `--worker CMD`, `--dry-run`. Env: `LEASE_MAX`
(3600 s), `STALL_MIN` (120 min), `NOACTION_MAX` (3), `MAX_TRY` (3), `STRAND_BASE`
(`$CHAIN_RUN_DIR/kette`), `QUEUE_FILE`, `SYS` (default `SYSTEMPROMPT-KERNEL.md`), `HARD_MAX`
(14400 s per task), `FOLGE_MAX_QUEUE` (30). Enqueues follow-up IDs named in a report's `FOLGE` line
(`enqueue_folge`, capped). Return: 0 drained, 1 ALARM (reason appended to `ALARM.txt`), 3 another
instance.

### `kette_offen.sh`
The original serial loop (no leases): `bash kette_offen.sh [IDs…]` or reads the queue file; skips
tasks whose ledger already says `ok`; `MAX_FAIL` (3) consecutive failures abort; waits for a running
`pipeline.sh` (`WAIT_IDLE=1`). Kept for `STRANDS=1` / fallback.

### `kette_tick.sh`
Keeps the chain alive without touching running work: 1 queue empty → nothing; 2 `pipeline.sh`
running → nothing; 3 strands alive → nothing; 4 systemd unit inactive and queue non-empty → start;
5 unit "active" but neither strands nor pipelines (zombie after an alarm/`.stop`) → restart;
6 `.stop` flag whose alarm reason is gone → remove. (Respects the pause marker
`$CHAIN_RUN_DIR/KETTE_PAUSIERT`.)

### `kette_watch.sh` / `kette_hourly.sh`
Supervisor scripts (shared `flock -n` on `/tmp/kette-hourly.lock`, so never two drivers).
`kette_watch.sh`: restarts the driver when no `kette_offen|batch|strands|driver.sh` and no
`pipeline.sh` is running, the queue is non-empty and not paused; logs a stall alarm when the newest
`ledger.jsonl` in `$CHAIN_RUN_DIR/kette/*/` is older than `STALL_H=2` h. Starting the driver uses
`systemctl --user start kette-driver` when the unit exists (`examples/kette-driver.service`),
otherwise a `nohup kette_driver.sh >> … &` fallback. `kette_hourly.sh`: prints **always** a status
line (queue depth, driver state, last log age, failures, lock), restarts an aborted driver
(`STALL_MIN=120`, own lock), uses `NOTIFY_CMD` if set.

### `kette_queue_sort.sh` / `kette_queue_sweep.sh`
Queue hygiene. `sort [PRIO_IDS…]`: drops tasks whose ledger says `ok*` or whose report exists and is
> 3 KB, de-duplicates, puts optional priority IDs first. `sweep`: removes tasks with ledger status
`ok*` only (atomic under the claim lock; safe while a run is in progress).

### `neue_aufgabe.sh`
```
neue_aufgabe.sh "<title>" "<one-sentence assignment>" "<expected effect>"
```
Prints the new ID (= highest existing + 1, flock-protected), writes `$CHAIN_TASKS_DIR/A###.md` and
appends the ID to the queue. Queue cap `FOLGE_MAX_QUEUE` (default 30): when full the file is still
created but the ID is printed as `nicht_eingereiht` (move it to `kette_backlog.txt`).

### `kette_selftest.py`
Replays the ticker's three decisions on synthetic state — BUSY? (process list → free | busy; a
production server is **not** busy), LOCK? (age + busy → start | wait | stale), QUEUE? (first open
task of the queue file). Reads the queue from `$CHAIN_RUN_DIR/kette_queue.txt` and **skips** the
queue line when the file is absent (fresh workspace). Exit 1 if any case is decided wrongly; prints
`ALL PASSED` on success (the ticker prompt's step 0 requires exactly that token). 12 cases.

### `kette_nachmessung_waechter.sh`
Lists tasks whose report names a winner but that left no buildable patch/artefact or were never
measured at the anchor; writes only a list to `$CHAIN_RUN_DIR/nachmessung-offen.txt`. `--still` =
quiet.

## 7.3 Strands & leases

### `strand_lease.py`
Task lease for the N strands. Contract: lease file `<base>/leases/<POSTEN>.lease` (JSON: posten,
strand, pid, ts, host), created `O_CREAT|O_EXCL` under `flock .claim.lock`; expired if the process
is dead on the same host or `ts` older than `--lease-max` → reaped on the next scan; "done" if
`<base>/<POSTEN>/ledger.jsonl` has a line `status: ok*`. Pure file logic (selftest-able).
```
strand_lease.py claim   --strand s1 [--file Q] [--base B] [--lease-max S] [--pid P] [--max-try N] [--json]
strand_lease.py heartbeat --posten A123 --strand s1 [--base B]
strand_lease.py release --posten A123 --strand s1 [--status ok|failed] [--base B]
strand_lease.py list | reap | status   [--file Q] [--base B]
```

### `strand_worktree.sh`
One git worktree + build dir per strand: `up [N]` (`git worktree add $CHAIN_STRANDS_DIR/sN/tree
HEAD`), `status` (HEAD, dirty, optional `CHAIN_ANCHOR_FILE` hash), `down` (remove worktrees; the
reference tree is untouched). Requires `CHAIN_ENGINE_DIR` to be a git repo.

### `strand_selftest.py`
23 cases with artificial state (lease 4 racers → exactly 1 winner; 2 strands × 6 tasks → each
exactly once, wall time better than serial; no-action alarm; lease expiry; box-lock mutual
exclusion; state writer 8/8). It found three real bugs in the original code: lease PID was the
helper's pid, infinite retry of a failed task (→ `--max-try`), background heartbeat inherited
stdout so `subprocess.run(capture_output=True)` waited for EOF.

## 7.4 Lock & state

### `boxlock.sh`
The one lock under which building, bit-gate and E2E happen: wraps any command in
`flock -E 3 -w <wait> <CHAIN_BOXLOCK_FILE> -c …` (default wait 300 s); while held, writes
`POSTEN timestamp` into the lock file (`mi_preflight.py pre` reads it). `--wait 0` = queue instead
of abort (waits in 300-s pieces, logs waits to `$CHAIN_RUN_DIR/boxlock-waits.log` with their sum).
`--status` shows the holder; `--selftest` races two runs (one wins, one gets rc 3). Return: rc of
the command, 3 lock not acquired, 2 usage.

### `push-chain-state.py`
Builds a local JSON snapshot of queue, active leases and completed tasks and writes
`$CHAIN_RUN_DIR/chain-state.json` atomically; runs `STATE_PUSH_HOOK <file>` if configured (scp to a
dashboard host, webhook, …). Zero SSH, zero external dependencies.

### `state_write.py`
`STATE.md` is written by one writer: `flock` on the docs lock for the duration, atomic replace
(tmp + `os.replace`), predecessor appended to `STATE.history.md`. `--posten A123 --from /tmp/new.md`
replace; `--posten A123 --append "line"` insert; `--lock-test` proves 8 simultaneous writers / no
loss (with vs without the lock: 8/8 vs 3–5/8).

### `report_gate.py`
Report ≠ work. A valid report = filled `ADOPTION: yes|no|ja|nein` line (placeholder rejected), no
abort tail (API failed / connection refused / crash markers), ≥ `CHAIN_MIN_REPORT_BYTES` (3000).
`--check <file>` (exit 1 = reject, reason on stderr), `--scan` (walks `$CHAIN_RUN_DIR/kette/*/w1.md`,
summary + exit 1 if any bad), `--min-bytes N`.

## 7.5 Knowledge

### `journal.py`
Chronology: one file per month in `$CHAIN_JOURNAL_DIR`, append-only, entries newest at the bottom
with a 5-line shape (context, finding with number, decision, open, files).
`journal.py add "Title" -m "text" [--date YYYY-MM-DD]` (or stdin), `recent [n]`, `search "term"`.

### `erfahrung.py`
Experience register: `situation → versuch → ergebnis → urteil (worked|partial|failed|dead-end) →
warum → beleg → refs`, one JSONL line in `$CHAIN_JOURNAL_DIR/erfahrung.jsonl`. **Query before a
repeated attempt.** `add --situation … --versuch … --ergebnis … --urteil … [--warum] [--beleg]`,
`query <text>`, `search <text>`, `list [n] [--urteil]`.

### `scratch_guard.py`
Rescues "value" (repos with `.git`, archives, models, substantive JSON) from `CHAIN_SCRATCH_DIR` to
`$CHAIN_RESCUED_DIR/<date>/` and reports; never deletes. `--dry` report only; `--min-gb`.

## 7.6 Workers & context

### `dispatch.sh`
Ad-hoc launch of one task with N variants in parallel:
```
dispatch.sh --sys SYSTEMPROMPT-KERNEL.md --task A001.md --np 4
dispatch.sh --task A001.md --variants a,b,c --dry-run
dispatch.sh --task A001.md --np 2 --retries 1 --backend claude --model <id>
```
Flags: `--sys`, `--task` (path or name in `tasks/`), `--np N` (variants v1..vN), `--variants
a,b,c`, `--goal`, `--out` (default `$CHAIN_RUN_DIR/dispatch`), `--retries N` (extra tries),
`--no-src`, `--dry-run`, `--backend`, `--model`. Output in `<out>/<timestamp>-<tag>/ctx-<n>.md`,
`run-<n>.log`. Replaces `{{IDX}}` (0-based index), `{{IDX1}}` (1-based), `{{VARIANT}}` in the
context.

### `pipeline.sh`
Deterministic task pipeline: build_ctx → agent CLI → report_gate → ledger. Positional IDs or
`--start/--end`:
```
pipeline.sh A001 [A002 …]
pipeline.sh --sys SYSTEMPROMPT-KERNEL.md --out run/kette A001
pipeline.sh --sys SYSTEMPROMPT.md --out run/kette --tasks tasks --start A001 --end A010 --np 1 --resume
```
Options: `--sys FILE`, `--out DIR` (default `$CHAIN_RUN_DIR/kette`), `--goal TEXT`, `--tasks DIR`,
`--start/--end`, `--np N` (default 1), `--resume` (skip variants whose ledger says `ok*`), `--strict`,
`--brake N` (default 3; 0 = off), `--backend X`, `--model X`, `--no-src`, `--dry-run`;
`--parallel`/`--engine` accepted for compatibility (sequential; backend from config). Writes
`<out>/<ID>/{ctx-w<i>.md,w<i>.log,w<i>.md,ledger.jsonl}`; ledger line has `status` = `ok` only when
rc 0 and `report_gate` passed. Runs `POST_RUN_HOOK <ID> <tdir>` if set. Skips parked tasks
(`GEPARKT|PARKED` in the first 600 chars).

### `build_ctx.py`
`build_ctx.py <task.md> [--sys NAME] [--goal TEXT] [--out FILE] [--no-src]` — embeds the system
prompt verbatim, expands `{{CHAIN_*}}` / `{{SERVE_*}}` placeholders, embeds the task verbatim,
optionally attaches the source snippets the task names, appends the goal line, enforces
`CHAIN_MIN_CTX_CHARS` (exit 1 if too short). Prints length + checksum on stderr.

### `model_switch.py`
`--status` | `--backend claude|codex|opencode|hermes|custom|mock` `--provider X` `--model X`
`--base-url URL`. Writes the `AGENT_*` keys into `config/chain.env` (creates it from the example if
missing) and prints the path.

### `sota_call.sh`
Gated single-order interface: `sota_call.sh <order.md> [--dry-run] [--queue|--no-queue]` — HALT
file ($CHAIN_RUN_DIR/sota/HALT) → format check (WHAT, WHERE, HOW, WHY, GATE/threshold/stop
condition) → order lock → box lock if the order mentions bench/measure/build → configured agent CLI
→ JSONL log + optional notify. Exit 0 ok, 2 usage, 3 HALT, 4 format rejected, 5 order lock busy,
6 box lock busy, 7 worker failed, 8 queued to `sota/pending/`. Env: `SOTA_DIR`, `SOTA_TIMEOUT`,
`SOTA_LOCK_WAIT`, `SOTA_BOX_WAIT`.

## 7.7 Gates

### `mi_preflight.py`
The class gates (see `docs/05-gates.md`): `pre [--posten ID]`, `state`, `map <rundendir>`,
`post [ledger.jsonl]`, `gap <log>... [--min N] [--allow-hot-ok]` / `gap --selftest`,
`vgpr [args…]` (runs `VGPR_GATE_CMD` if configured). Exit 0 all green, 1 a gate is red; the failing
gate is named.
