# Atomic Optimisation Chain

**A field-tested method and runnable local toolkit for letting LLM agents hill-climb the speed of a codebase or inference server — one atomic task per file, one contracted state file, hard measurement gates, parallel thinking, serial measuring, and self-testing cron supervision.**

This is not a benchmark suite and not an agent framework. It is the *operating system* around your measurements: the task format, queue, atomic leases, local hardware lock, report gates, agent-agnostic runner, and supervision scripts that keep autonomous optimization loops producing **verified, reproducible wins** instead of plausible-sounding reports.

Everything runs **100% locally on your target machine** (no SSH hops, no private cloud lock-in) and works with **any CLI coding agent** (`claude`, `codex`, `opencode`, `hermes`, or any custom CLI).

```
 idea ──> tasks/A###.md ──> run/kette_queue.txt ──> atomic strand lease ──> agent CLI ──> w1.md
                                                           │                                │
                                                    local boxlock.sh                        ▼
                                                    (one hardware owner             report_gate.py
                                                     at a time)                     (reject dead runs)
                                                                                            │
   next task <── docs-state/STATE.md (flock) <── gates + BELEG <── interleaved A/B ─────────┘
        ▲
        └── cron supervision: ticker / watcher / hourly / report guard / self-tests
```

---

## Core Principles (in 5 Sentences)

1. **Every task is one atomic file (`tasks/A###.md`):** one hypothesis, one `WHAT / WHERE / HOW / WHY / GATE`, one report, one explicit verdict (`ADOPTION: yes|no`).
2. **Plain-text queue + atomic leasing (`strand_lease.py`):** N parallel strands claim open tasks via `O_CREAT|O_EXCL` + `flock` without duplicating work.
3. **Parallel thinking, serial measuring (`boxlock.sh` + `strand_worktree.sh`):** strands analyze code and write patches concurrently in isolated git worktrees; compiling, correctness gates, and benchmarking execute strictly under one local `flock`.
4. **One contracted state (`STATE.md`) + append-only evidence (`LEDGER.md`, `BELEG`, `ledger.jsonl`):** `state_write.py` updates `STATE.md` atomically under a lock and archives every prior version in `STATE.history.md`.
5. **Self-testing supervision (`cron-*.md`):** lightweight cron scripts detect stalled drivers, validate reports, rescue scratch artifacts, and refuse to launch work if self-tests fail.

---

## Failure Modes Solved by Mechanism (Not Reminders)

| Failure Mode | Built-in Mechanism |
|---|---|
| Self-reported "wins" with no real work | `scripts/report_gate.py` requires a concrete `ADOPTION: yes|no` verdict, minimum size, and zero crash/abort signatures |
| Two parallel agents editing the same tree | `scripts/strand_worktree.sh` gives each strand its own `git worktree` and build directory |
| Concurrent benchmarks polluting each other | `scripts/boxlock.sh` serializes all builds and measurements via one local `flock` and logs wait/hold durations |
| Lost updates to `STATE.md` | `scripts/state_write.py` uses `flock` + atomic `os.replace` + append-only `STATE.history.md` |
| Stale or dead worker holding a task forever | `scripts/strand_lease.py` tracks PID + TTL and reclaims dead leases automatically |
| SYNTH benchmark in the wrong regime (gap too small, sleep ineffective) | `scripts/mi_preflight.py gap` numeric SYNTH-log parser: every row needs `gap_us >= GAP_MIN_US` and `wall_us >= gap_us` (selftest: 9 cases, 6 must be RED) |
| Silent ticker deadlock | `scripts/kette_selftest.py` and `scripts/strand_selftest.py` verify queue, lease, and lock invariants before launching |

---

## 60-Second Quickstart (Zero GPU / Zero API Key Demo)

Verify the entire chain locally right after cloning:

```bash
git clone <this-repo-url> atomic-optimization-chain
cd atomic-optimization-chain

# 1. Initialize local directories, config/chain.env, STATE.md, and LEDGER.md
bash scripts/init.sh

# 2. Run the end-to-end demo (mock worker + leasing + boxlock + report_gate + state_write + selftests)
bash scripts/demo.sh

# 3. Run the remaining self-tests (all must be green)
python3 scripts/kette_selftest.py        # 12 ticker-decision cases  -> ALL PASSED
python3 scripts/strand_selftest.py       # 23 lease/strand/lock cases -> passed
python3 scripts/mi_preflight.py gap --selftest   # 9 gap-discipline cases (6 must be RED)
```

### Pointing Your Own Agent & Codebase at the Chain

1. Edit **`config/chain.env`** (created by `init.sh`, gitignored) — set `CHAIN_ENGINE_DIR`, `CHAIN_HARDWARE_SPEC`, and your agent CLI:
   ```bash
   python3 scripts/model_switch.py --backend claude --model claude-sonnet-4-5
   # or: --backend codex --model o4-mini
   # or: --backend opencode --provider YOUR_PROVIDER --model YOUR_MODEL
   # or: set AGENT_BACKEND="custom" and AGENT_CMD='your-cli --prompt "$CTX"'
   ```
2. Record your baseline anchor metrics in **`docs-state/STATE.md`**.
3. Create your first atomic task:
   ```bash
   bash scripts/neue_aufgabe.sh "Optimize hot loop" "Measure and eliminate inner-loop copies" "-5% latency"
   ```
4. Dry-run context assembly:
   ```bash
   bash scripts/pipeline.sh --dry-run A001
   ```
5. Run the chain (serial or multi-strand):
   ```bash
   bash scripts/kette_driver.sh
   ```

---

## Repository Map

```text
config/
  chain.env.example         Single configuration file (paths, target repo, agent CLI, optional hooks)
examples/kette-driver.service   systemd user unit for kette_driver.sh (install instructions inside)
docs/
  01-principles.md          Why atomic tasks & hard measurement gates beat ad-hoc agent loops
  02-architecture.md        Actors, files, data flow, and formats (Task, Queue, Lease, Ledger, STATE)
  03-posten-lifecycle.md    Step-by-step lifecycle from idea to adoption
  04-workers-and-models.md  Worker runner, backend adapters, role-to-systemprompt mapping
  05-gates.md               Preflight, gap checks, report_gate, BELEG format, atomic STATE writes
  06-cron-oversight.md      Cron supervision jobs and self-test invariants
  07-scripts.md             Catalog of all scripts, arguments, env vars, and exit codes
  08-pitfalls.md            Real failure modes encountered in multi-week autonomous runs
  09-adapt.md               Full adaptation guide and setup checklist
prompts/
  SYSTEMPROMPT.md           General optimization worker prompt (placeholder-driven)
  SYSTEMPROMPT-KERNEL.md    Low-level GPU/CPU kernel worker prompt
  SYSTEMPROMPT-SERVER.md    Server & end-to-end benchmark worker prompt
  SYSTEMPROMPT-PREP.md      Profiling & diagnosis worker prompt
  SYSTEMPROMPT-SCAN.md      Prior-art & repository scout prompt
  WORKER_BLOCK.md           Shared execution contract & mandatory report schema
  _HARTE-REGELN.md          Non-negotiable measurement & safety rules
  ketten_ticker.md          Supervisor ticker prompt
  cron-*.md                 Cron schedules & commands
scripts/
  init.sh / demo.sh         One-command workspace bootstrap & zero-dependency E2E demo
  lib_env.sh / lib_env.py   Shared config loader & unified agent CLI adapter
  boxlock.sh                Local flock serializer for builds & benchmarks (+ --selftest)
  strand_lease.py           Atomic task leasing across parallel strands (+ strand_selftest.py)
  strand_worktree.sh        Per-strand git worktrees & build dirs
  build_ctx.py              Self-contained context assembler with placeholder expansion
  dispatch.sh / pipeline.sh Worker launchers with retries, report_gate, and ledger.jsonl
  report_gate.py            Content-based report validator
  state_write.py            Atomic flock-protected STATE.md updater + history archive
  mi_preflight.py           Pre/post/gap/binary gate checks (+ gap --selftest)
  model_switch.py           Single-command worker backend/model switcher
  kette_*.sh                Serial/parallel drivers, ticker, watcher, hourly supervisor, queue tools
  push-chain-state.py       Atomic local JSON telemetry snapshot (+ optional webhook hook)
  erfahrung.py / journal.py Append-only lessons & chronological work journal
  scratch_guard.py          Rescues valuable artifacts from temporary scratch dirs
  sota_call.sh              Gated single-order interface with HALT/format/lock/queue checks
templates/
  TASK-TEMPLATE.md          Blank atomic task template
  BELEG-FORMAT.md           Canonical measurement evidence record format (full field table)
examples/
  kette-driver.service      systemd user unit template for the chain driver (fallback: nohup)
```

## Requirements

Linux (or WSL), `bash`, `python3` (standard library only), `flock` (`util-linux`), `git`, and any CLI LLM agent of your choice.

## License

MIT — see [LICENSE](LICENSE).
