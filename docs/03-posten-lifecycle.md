# 03 — The task lifecycle: from idea to adopted state

Operational checklist; every command is from the live toolkit. Paths default to the repo tree
(`$CHAIN_ROOT/{tasks,run,docs-state,…}`) and can be changed in `config/chain.env`.

## Stage 0 — Before any task: anchors exist

The chain compares against a number, always. `$CHAIN_DOCS_DIR/STATE.md` holds the current anchors
(the decode/throughput numbers, in their modes: clean anchor path vs production path, with binary
hash, acceptance and the task that produced them). **Each task re-measures the anchor at the start
of its series** — an anchor from yesterday is a lead, not a fact. No anchors yet? The first task is
"measure the baseline and write STATE.md".

## Stage 1 — Write the task

Run `bash scripts/init.sh` once (creates `config/chain.env`, `tasks/`, `run/`, `docs-state/` with
STATE/LEDGER/LESSONS templates). Then fill `templates/TASK-TEMPLATE.md` into
`$CHAIN_TASKS_DIR/A###.md` — or let `scripts/neue_aufgabe.sh` create the file and append the ID:

```
neue_aufgabe.sh "<title>" "<one-sentence assignment>" "<expected effect, e.g. −1.2 ms/token>"
```

The file must contain: title; **WHAT / WHERE / HOW / WHY / GATE** (the contract); the background
facts with their sources (`A<id>`, file:line, path) — everything the stateless worker is told to
use must be defined here; the mandatory report format (`SCOUT:` line, `## VORGESCHICHTE`,
`## NUMBERS`, `## VERDICT`, `## ADOPTION`, `## BELEG`, `## FOLGE`); the rules.

**Queue it**: append the ID to `$CHAIN_RUN_DIR/kette_queue.txt` (one line) or
`kette_batch.sh --add A123 [--top]`. Comment lines start with `#`; the queue is re-read before each
task, no restart needed. Do **not** add tasks the owner hasn't approved; ideas go into an ideas
register with a status, not into the queue. A task intentionally not queued can be parked by a
`GEPARKT` / `PARKED` marker in its first 600 characters — `pipeline.sh` and the queue scripts skip
it.

## Stage 2 — Preflight (before the first measurement round)

- `python3 scripts/mi_preflight.py pre [--posten A123]` — lock held by someone else? `STATE.md`
  present (and, if `STATE_ANCHOR_RX` is set, contains the anchor field)? target git tree clean?
  `SERVE_HEALTH_URL` healthy if configured? Exit 1 = red: fix first, do not dispatch a measurement.
- If the task builds a kernel/change with a map: `python3 scripts/mi_preflight.py map <rundendir>`
  checks `MAP.md` for the mandatory fields (`MAP_FIELDS`, default what,where,how,why,live_kernel,
  synth_kernel).

## Stage 3 — The worker's round

`pipeline.sh` (normal case) or `dispatch.sh` (ad-hoc, N variants in parallel) — see
`docs/04-workers-and-models.md`. `pipeline.sh` builds the context with `build_ctx.py` (system prompt
+ task + placeholder expansion, minimum context length `CHAIN_MIN_CTX_CHARS`), starts the configured
agent CLI, writes the report `w<i>.md`, the raw log `w<i>.log`, and appends to
`<out>/<ID>/ledger.jsonl`:

```
{"ts":"…","posten":"A001","idx":1,"status":"ok","rc":0,"report_gate_ok":true,"elapsed_s":57,"backend":"…","model":"…","report":"w1.md"}
```

`status` is `ok` only when the worker exited 0 **and** the report passed `report_gate.py`.
`--resume` skips variants whose ledger already says `ok*`; `--brake N` stops after N consecutive
failures; `--strict` stops at the first failure.

The worker writes the report in the required shape:

```
SCOUT: <repo@commit — mechanism — verdict | none — reason>
## VORGESCHICHTE
Versuche zu diesem Mechanismus: A<id> <Urteil> (Datei) · bereits geloest: <was> <Zahl> (A<id>)
gescheitert und warum: <Teil> <Grund> (A<id>) · mein Teil, getrennt: <was ich allein messe>
## NUMBERS
## VERDICT
## ADOPTION
ADOPTION: yes|no · GRUND · PATCH
## BELEG
B1 | mechanism=… | what=… | where=… | how=… | before=… | after=… | delta=…
   | hardware=… | model=… | workload=… | bit_exact=… | verdict=… | source=… | date=… | raw=… | external=…
## FOLGE
new task IDs (neue_aufgabe.sh), or none
```

The worker never touches `STATE.md`, the queue, or another task's files.

## Stage 4 — Gates after the round

- **`report_gate.py --check <report.md>`** — "report is not work": needs a filled `ADOPTION:` line
  (placeholder rejected), no abort tail (API failed / connection refused / crash markers) and at
  least `CHAIN_MIN_REPORT_BYTES` (default 3000 B). `--scan` audits all `<CHAIN_RUN_DIR>/kette/*/w1.md`.
  (A size-only check once passed the task file written by a worker that died at start — 30 phantom
  tasks for two weeks.)
- **`mi_preflight.py post [ledger.jsonl]`** — after a round: at least 4 arms; an empty arm present and
  within `LEER_SCHWELLE_MS` of its reference; mode (A/B) per arm and at least two same-mode pairs;
  arm-equal output sha (max 3 salts); optional `KANON` gate; optional `SERVE_EXPECT_SLOTS`; SYNTH
  rows with `gap_us >= GAP_MIN_US`.
- **`mi_preflight.py gap <log>...`** — numeric parser for SYNTH logs: every result row with
  `us_med=` must carry `gap_us >= GAP_MIN_US` (default 2000) and `wall_us >= gap_us` (the pause
  regime really happened). `--selftest` = 9 synthetic cases (6 must be RED). Legacy `Pause N us`
  rows are converted.
- **`kette_nachmessung_waechter.sh`** — lists tasks whose report names a winner but that left no
  buildable patch/artefact or were never measured at the anchor; writes only a list to
  `$CHAIN_RUN_DIR/nachmessung-offen.txt`.
- **`strand_lease.py status`** / `list` — queue/done/leased/free; who holds which lease, how old.

## Stage 5 — Adoption

1. `ADOPTION: yes` with a **patch** and a `BELEG` block in the report — or it is "no" / "pending".
2. **Two-stage**: clean anchor path first, production path second; a winner without the second
   confirmation is filed pending.
3. Apply the patch, rebuild under the box lock (own build dir per strand if worktrees are in use),
   verify bit-exact output, re-measure the anchor series and the production series at equal output
   hash, restart the production serve if needed (**only in a measurement task, serially**), check
   health and slots.
4. **Book it** with `state_write.py`:
   `state_write.py --posten A123 --from /tmp/new.md` (atomic replace under `flock`, predecessor
   appended to `STATE.history.md`) or `--append "line"` (after the anchor block). Then one row in
   `LEDGER.md`, the lesson in `LESSONS-LEARNED.md` if it changed a rule, 5 lines in the journal
   (`journal.py add`), and `erfahrung.py add` if the round taught a reusable
   `situation → attempt → verdict`.

## The task-end obligation

```
- report w1.md in the required shape, ADOPTION line filled, BELEG block
- raw data path in the BELEG line; artefacts in run/kette/<ID>/
- ledger line; STATE.md updated (contracted) at the end of the task
- if adopted: LEDGER row, serve restart with health 200, new anchor in STATE.md
- if not: the number that says so, and what would change it
- follow-ups listed in FOLGE (new IDs not queued without the owner)
```

If a task cannot finish it writes `OFFEN:` with the blocker; `fails.jsonl` + `--max-try` stop the
same task from looping forever.

## Stage 6 — Queue hygiene

| Script | What it does |
|---|---|
| `kette_queue_sweep.sh` | removes tasks whose ledger status is `ok*` (runs between batches; atomic under the claim lock) |
| `kette_queue_sort.sh` | removes done tasks (ledger ok* or a >3 KB report), de-duplicates, puts given priority IDs first |
| `kette_batch.sh --list` / `--plan` | show what is open / which path would be taken |
| `strand_lease.py reap` | free leases whose holder died or whose heartbeat is older than `LEASE_MAX` |

## Failure signals you will actually see

- **rc 3** from `kette_driver.sh` / `kette_strands.sh` / `boxlock.sh` — another instance holds the
  lock (not an error; a supervisor is already active).
- **ALARM.txt** in `$CHAIN_RUN_DIR/kette/` + strand log tail — no-action or stall condition; the
  strands script refuses to start more until cleared. A `.stop` flag whose alarm reason is gone is
  cleared by `kette_tick.sh`.
- **A task repeated after "ok"**: check the ledger status (`ok_ohne_artefakt` counts as done —
  anything starting `ok`).
- **`kette_watch.sh` / `kette_hourly.sh`** restart the driver only if no driver/pipeline is active
  and the queue is non-empty; they log a stall alarm when the newest ledger is older than 2 h with
  tasks open. Details and the ticker prompt: `docs/06-cron-oversight.md`.
