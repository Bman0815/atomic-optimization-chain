# 05 — Gates: what makes a number a fact

The gates are the product. Everything else in this repo exists to get gates placed where an agent
would otherwise be believed.

## 1. The gate map

```
  before a run        mi_preflight.py pre [--posten ID]   lock free/ours, STATE.md present,
                                                          STATE_ANCHOR_RX hit, target git tree clean,
                                                          SERVE_HEALTH_URL healthy (if configured)
  before a build      mi_preflight.py map <rundendir>      MAP.md has the mandatory fields
  in the round        boxlock.sh                           only the lock owner builds/measures
  after the round     mi_preflight.py post [ledger]        >= 4 arms, empty arm near reference,
                                                           mode A/B pairs, arm-equal sha, optional
                                                           KANON + slot gates, SYNTH gap_us
                      mi_preflight.py gap <log>...         numeric SYNTH parser: gap_us >= GAP_MIN_US,
                                                           wall_us >= gap_us
  after the report    report_gate.py --check <report>      ADOPTION line filled, no abort tail, >= 3 KB
                      kette_nachmessung_waechter.sh        winner named but no patch / never measured
  for the state       state_write.py --lock-test           8 concurrent writers, no loss
  for the machinery   strand_selftest.py (23 cases)        leases, strands, alarms
                      kette_selftest.py (12 cases)         ticker decisions on synthetic state
                      boxlock.sh --selftest                two racers: one wins, one gets rc 3
                      mi_preflight.py gap --selftest       9 cases: 6 must be RED, 3 GREEN
```

Each selftest is part of the *runtime* discipline: the ticker prompt's step 0 is "run
`kette_selftest.py`; if it does not print `ALL PASSED`, start nothing and report". A selftest that
never fails is not a test — every selftest here contains at least one case whose correct answer is
"red"/"reject"/"wrong".

## 2. mi_preflight.py — the class gates

All read files/config only (no SSH, no network except the optional health curl) and exit 0 green /
1 red; the failing gate is named on its own line (`OK` / `FAIL` / `INFO`).

**`pre [--posten ID]`** — before the first measurement round of a series.
- **Lock**: if `CHAIN_BOXLOCK_FILE` exists and names a holder that is not `--posten`, it is a
  `FAIL` ("do not measure"); if it names this task it is `INFO`.
- **STATE.md**: exists; if `STATE_ANCHOR_RX` is set in the config, the file must match it (put the
  anchor marker there, e.g. `^.*Anchor.*$`).
- **Target tree clean**: if `CHAIN_ENGINE_DIR` is a git repo, `git status --porcelain` must be
  empty.
- **Server health**: if `SERVE_HEALTH_URL` is configured, `curl -sf` it.
A red pre-flight means the round is not run; the message names what to fix.

**`state`** — `STATE.md` exists and is non-empty.

**`map <rundendir>`** — before building a kernel/change: `MAP.md` exists and contains every field
in `MAP_FIELDS` (default `what,where,how,why,live_kernel,synth_kernel`; override in the config). A
change without a map is not built.

**`post [ledger.jsonl]`** — after a round (ledger path defaults to `ledger.jsonl`):
- at least 4 arms;
- an **empty arm** exists (`role`/`arm` starting `leer`/`empty`), and its value is within
  `LEER_SCHWELLE_MS` (default 0.5 ms) of a reference arm (`role`/`arm` starting `ref`) — the ms
  value is taken from keys `POST_MS_KEYS` (default `ms_tok_fine,predicted_ms,fine`);
- **mode per arm** (A/B in `mode`/`modus`): at least 2 rows carry one, and at least 2 same-mode
  consecutive pairs exist (interleaving);
- **output sha** (`full_sha`/`sha`): at most 3 distinct values (one per salt);
- **canon gate**: if `KANON` is set, rows with a `gate96` field must exist and all contain it
  (otherwise `INFO` skipped);
- **slots**: if `SERVE_EXPECT_SLOTS` is numeric, all numeric `slots` values in the arms must equal
  it (otherwise `INFO` skipped);
- **SYNTH rows** (a `synth` truthy flag or a `gap_us` field): every `gap_us >= GAP_MIN_US`.

**`gap <log> [...] [--min N] [--allow-hot-ok]`** — numeric parser for SYNTH logs. For every
result row (a line with `us_med=`; the legacy `Pause N us: … med X` format is converted):
- no `gap_us=` → **FAIL** ("regime unknown, not reportable");
- `gap_us < GAP_MIN_US` (default 2000) → **FAIL** ("continuous-load regime") unless the line carries
  `ALLOW_HOT` and `--allow-hot-ok` is given (then `OK`, diagnostic only — do not report);
- `wall_us < gap_us` → **FAIL** ("sleep did not take effect");
- no result row at all → **FAIL**.
`gap --selftest` replays 9 synthetic cases: continuous load (red), pause (green), no gap field
(red), wall < gap (red), ALLOW_HOT without/with clearance (red/green), legacy 0 (red), legacy
pause (green), empty log (red).

**`vgpr [args...]`** — if `VGPR_GATE_CMD` is configured in the config, run it with the args and
return its exit code (a register/resource gate on the built binary); otherwise `SKIP` (exit 0).

## 3. What counts as an adopted win

- **No adoption threshold** (our house rule): every measured gain is adopted, even 0.02–0.1 %. The
  only hurdle: the median lies outside the run-to-run spread of the anchor path (ours was 0.08 %),
  both rounds have the same sign, and the output is **bit-exact**. If you use a threshold, state it
  in `STATE.md` and use it everywhere.
- **Anchor path first, then production.** The canonical anchor is the clean, deterministic path;
  only then is a change measured on the production path (free generation / pinned). A winner
  without the second confirmation is filed pending, not adopted.
- **A/B only at equal output hash.** Free generation at T=0 is not deterministic; a pinned series
  exists to give text-stable numbers, and its numbers are never mixed with the free series. The
  anchor is re-measured at the start of each series. Use the engine's own `predicted_ms /
  decode_n`-style metric from the log — never wall-clock tok/s.
- **Two stages of "done"**: a `partial` in the report is not adopted; `ADOPTION: yes` must name the
  patch; the patch must be applied and re-measured bit-exact before the state is updated.
- **A number that only exists in a synthetic harness** is a lead. It enters the state only with the
  live E2E number, or explicitly marked as micro (e.g. µs × calls per window, bit-exact, stacked in
  a micro ledger — a real micro win with 0 % at the E2E window is `worked`, not `partial`).

## 4. The BELEG block — one canonical measurement sentence

Template: `templates/BELEG-FORMAT.md` (full field table there). One line per measurement:

```
B1 | mechanism=<kebab> | what=<action> | where=<file:line|path|machine> | how=<mechanism>
   | before=<v> | after=<v> | delta=<v ±%> | hardware=<rig+cap> | model=<model + quant>
   | workload=<path, prompt, tokens, window, reps> | bit_exact=<yes|no proof>
   | verdict=<adopted|rejected|partial|pending> | source=<task|external> | date=<ISO>
   | raw=<path> | external=<repo@commit|URL|none>
```
Field rules: same unit in before/after/delta; `workload` is what makes it reproducible; `bit_exact`
yes/no **with the proof**; `raw` is a path; `external` is `repo@commit`/`URL`/`none`. Everything
downstream (ledger row, knowledge file, lesson) is a withdrawal from this block, not a retyping.

## 5. The two-control rule (also for the automation)

```
control A: a situation where verdict A MUST come out (it must be able to lose)
control B: a situation where verdict B MUST come out
a branch that can never decide differently is untested.
units explicit at every threshold: µs vs ms, GiB vs GB.
```
For the automation specifically: (a) does it wait for a state it creates itself? (b) does its
selftest run at start? (c) 3 runs without action with an open queue = alarm; stall > 2 h = report.
The ticker bug (it treated its own production serve as "hardware busy" and waited 20 ticks = 5 h)
is the case this rule was written for; `kette_selftest.py` and the stall alarm are the fix.

## 6. Report ≠ work (the gate that looks trivial and is not)

`report_gate.py --check <report.md>` accepts a report only when: (1) it has a **filled**
`ADOPTION: yes|no|ja|nein` line (a placeholder like `<reason>` / `ja|nein` does not count), (2) it
has **no abort tail** (API failed, connection refused, Gateway error, crash markers, "no output
from worker"), (3) it is at least `CHAIN_MIN_REPORT_BYTES` bytes (default 3000). Size alone is not
a gate — a worker that dies after writing its task to `w1.md` leaves a 4 KB file.
`--scan` walks `<CHAIN_RUN_DIR>/kette/*/w1.md` and exits 1 when a dead report is found.

## 7. State-write gate

`state_write.py` takes `flock` on a lock file in the docs dir for the duration of the write,
replaces `STATE.md` atomically (tmp + `os.replace`), and appends the old version to
`STATE.history.md` first. `--lock-test` starts 8 simultaneous writers and must show 8/8 wins (with
the lock 8/8; without it 3–5 of 8 are lost — proved). One writer at a time is not a convention
here; it is enforced by the lock.

## 8. Hardware-limit rule (closing a task)

A finding is final only when a hardware limit is reached. If a lever cannot be switched on or
behaves oddly, name the cause — code defect, workflow, or measurement error — and do not close the
task as "doesn't work". "No hit" must state its kind: measured, only estimated, or failed at an
abolished threshold.
