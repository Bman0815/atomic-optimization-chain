# 04 — Workers, models, and where the worker is defined

## 1. What a worker is

A worker is **one stateless LLM CLI session** that receives the system prompt and one task file and
returns a report + artefacts. Nothing in the worker holds state between tasks: the task file is the
contract, `STATE.md` is the memory, the queue and ledger are the world.

The CLI is one setting: `AGENT_BACKEND` in `config/chain.env`. `scripts/lib_env.sh` has the adapter
`run_agent_cli <context-file> <log-file>`:

| `AGENT_BACKEND` | Command (`$CTX` = context file, `$AGENT_MODEL`/`$AGENT_PROVIDER`) |
|---|---|
| `claude`   | `claude -p [--model "$AGENT_MODEL"] < "$CTX"` |
| `codex`    | `codex exec [--model "$AGENT_MODEL"] - < "$CTX"` |
| `opencode` | `opencode run --model "$AGENT_PROVIDER/$AGENT_MODEL" < "$CTX"` |
| `hermes`   | `hermes chat --query-file "$CTX" --oneshot [--provider …] [--base-url …] [-m …]` |
| `custom`   | `eval "$AGENT_CMD"` (use `$CTX` as the path to the prompt file) |
| `mock`     | built-in dry-run mock worker (used by `scripts/demo.sh` and the selftests) |

`AGENT_TIMEOUT_SEC` bounds a run (default 3600). So "define the worker" = one `model_switch.py`
call or one edit in `config/chain.env`; no launcher has its own provider string.

## 2. Two launchers

### `pipeline.sh` — the normal case (one task = one run, sequential, resumable)

```
pipeline.sh A001 [A002 ...]
pipeline.sh --sys SYSTEMPROMPT-KERNEL.md --out run/kette A001
pipeline.sh --dry-run A001
```
Options: `--sys FILE` (name in `prompts/` or absolute; default `SYSTEMPROMPT.md`), `--out DIR`
(default `$CHAIN_RUN_DIR/kette`; each task goes to `<out>/<ID>/`), `--goal TEXT`, `--tasks DIR`,
`--start ID`/`--end ID` (range), `--np N` (variants w1..wN, default 1), `--resume` (skip variants
whose ledger entry already says `ok*`), `--strict`, `--brake N` (abort after N consecutive failures,
default 3), `--backend X` / `--model X` (override for this run, e.g. `--backend mock`),
`--no-src`, `--dry-run`. `--parallel` and `--engine` are accepted for compatibility and ignored:
runs are sequential; the backend comes from the config.

Per task: `ctx-w<i>.md` (build_ctx output), `w<i>.log` (raw worker output), `w<i>.md` (report, a
copy of the log), and a `ledger.jsonl` line with `status` (`ok` only if the worker exited 0 and
`report_gate.py --check` passed), `report_gate_ok`, `elapsed_s`, `backend`, `model`, `idx`.

### `dispatch.sh` — ad-hoc, N variants in parallel

```
dispatch.sh --sys SYSTEMPROMPT-KERNEL.md --task A001.md --np 4
dispatch.sh --task A001.md --variants a,b,c --dry-run
dispatch.sh --task A001.md --np 2 --retries 1 --backend claude --model <id>
```
Options: `--sys`, `--task` (path or name in tasks/), `--np N` (variants `v1..vN`),
`--variants a,b,c` (named variants), `--goal`, `--out DIR` (default `$CHAIN_RUN_DIR/dispatch`),
`--retries N` (extra tries on non-zero exit), `--no-src`, `--dry-run`, `--backend`, `--model`.
Outputs go to `<out>/<timestamp>-<task-tag>/`: `ctx-<n>.md`, `run-<n>.log`, per-variant prints.
The variants run in background and are waited for.

Placeholders: `{{IDX}}` (variant index), `{{IDX1}}` (same 1-based), `{{VARIANT}}` (variant name),
plus every `{{CHAIN_*}}` / `{{SERVE_*}}` variable that `build_ctx.py` expands (see below).

### `build_ctx.py` — the context assembler

`build_ctx.py <task.md> [--sys NAME] [--goal TEXT] [--out FILE] [--no-src]`
embeds the system prompt verbatim (not a link), expands `{{CHAIN_ENGINE_DIR}}`,
`{{CHAIN_BUILD_DIR}}`, `{{CHAIN_DOCS_DIR}}`, `{{CHAIN_RUN_DIR}}`, `{{CHAIN_TASKS_DIR}}`,
`{{CHAIN_SCRIPTS_DIR}}`, `{{CHAIN_ROOT}}`, `{{CHAIN_BOXLOCK_FILE}}`, `{{CHAIN_HARDWARE_SPEC}}`
(and any `SERVE_*`/`AGENT_*` variable that is set), embeds the task file verbatim, optionally
attaches the source functions the task names (paths like `src/…cu`), appends the goal line, and
enforces `CHAIN_MIN_CTX_CHARS` (default 2000; raise to 8000+ for rich specs). Too short → no
dispatch.

## 3. The role → system-prompt map

| Task kind | System prompt (in `prompts/`) |
|---|---|
| general optimisation | `SYSTEMPROMPT.md` |
| kernel / low-level (ISA counting, regs, waves) | `SYSTEMPROMPT-KERNEL.md` |
| server / end-to-end benchmark | `SYSTEMPROMPT-SERVER.md` |
| tooling, harness, scripts | `SYSTEMPROMPT-PREP.md` |
| repo / literature scan | `SYSTEMPROMPT-SCAN.md` |

The prompts are generic templates with `{{CHAIN_*}}` placeholders (expanded at dispatch time). The
shared rule block is `WORKER_BLOCK.md` (execution contract + mandatory report schema) and
`_HARTE-REGELN.md` (hard rules). Write a new role by copying a prompt and changing the role
paragraph — do not fork the shared rules for one task.

## 4. Where the worker model is defined — one switch

```
python3 scripts/model_switch.py --status
python3 scripts/model_switch.py --backend claude --model claude-sonnet-4-5
python3 scripts/model_switch.py --backend codex --model o4-mini
python3 scripts/model_switch.py --backend opencode --provider my-provider --model my-model
python3 scripts/model_switch.py --backend hermes --provider ollama --model your-model
python3 scripts/model_switch.py --backend mock
# custom: set AGENT_BACKEND="custom" and AGENT_CMD='your-cli --prompt-file "$CTX"' in config/chain.env
```
It writes `AGENT_BACKEND`, `AGENT_PROVIDER`, `AGENT_MODEL`, `AGENT_BASE_URL` into
`config/chain.env` (created from the example if missing). Verify with `--status`.

## 5. The external-order interface (`sota_call.sh`)

A planner/auditor outside the machine (or a script) hands one order file to the chain through one
entry point:

```
sota_call.sh <order.md> [--dry-run] [--queue|--no-queue]
#  HALT file? -> format check -> order lock -> box lock if the order mentions bench/measure/build ->
#  run the configured agent CLI -> log jsonl + optional NOTIFY_CMD
#  exit 0 ok · 2 usage · 3 HALT active · 4 format rejected · 5 order lock busy · 6 box lock busy
#       7 worker failed · 8 queued to pending/
```
Format check: the order must contain **WHAT, WHERE, HOW, WHY** and a **GATE / threshold / stop
condition** (plain labels or markdown headings). `$CHAIN_RUN_DIR/sota/HALT` blocks every order;
`--queue` (default) parks a refused order in `sota/pending/` with a meta line instead of discarding
it. `SOTA_TIMEOUT` defaults to `AGENT_TIMEOUT_SEC`; `SOTA_DIR` defaults to `$CHAIN_RUN_DIR/sota`.

## 6. What the worker may and may not do

| May | May not |
|---|---|
| read anything on its side (state, task, logs) | edit `STATE.md`, the queue, or another task's files |
| build + measure under `boxlock.sh` | measure or build without the lock (preflight refuses) |
| write files in its work dir (`$CHAIN_RUN_DIR/kette/<ID>/…`, `/tmp/…`) | write into the target source tree outside its own change (only the files of the assignment; revert cleanly) |
| write its report and artefacts | restart the production server (that is a measurement task's job, serially) |
| propose follow-ups in `## FOLGE` | queue new tasks without the owner |

## 7. Worker checklist for a new campaign

1. `bash scripts/init.sh`; edit `config/chain.env` (`CHAIN_ENGINE_DIR`, `CHAIN_HARDWARE_SPEC`,
   `CHAIN_GOAL_LINE`, optional `SERVE_*` hooks).
2. Pick the backend: `python3 scripts/model_switch.py --backend … --model … --status`.
3. Write / adapt a role prompt in `prompts/` (placeholder-driven; keep the shared rules).
4. `bash scripts/demo.sh` → ALL checks pass (mock backend, no GPU, no key).
5. Run one calibration task: `bash scripts/pipeline.sh --dry-run A001`, then for real; inspect
   `run/kette/A001/w1.md` against the report skeleton (`## ADOPTION`, `## BELEG`) before enabling
   the queue.
