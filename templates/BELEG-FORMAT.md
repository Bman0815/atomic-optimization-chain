# Canonical Measurement Record (`BELEG` Format)

**Problem it solves.** Every medium (task brief, report, ledger, knowledge file, lesson) had its own
shape. A number got re-typed when it moved from one to the next — and that is where the errors came
from (a k=2 value quoted as k=4, an artefact denominator, a foreign project's house rule quoted as
ours, a claim listed as adopted though the report said "no gain").

**Rule: a number moves by citation, never by retyping.** The `BELEG` block in the report is the one
canonical sentence. The ledger row, the knowledge entry, the lesson and the `STATE.md` row are
withdrawals from it.

## The record (one measurement = one block)

In the report as an own section `## BELEG`, one line per measurement:

```
B1 | mechanism=<kebab-case lever> | what=<the action, not a state> | where=<file:line | path | machine>
   | how=<the mechanism in one sentence> | before=<value> | after=<value> | delta=<value, signed + %>
   | hardware=<exact rig + cap> | model=<model + quant> | workload=<path, prompt, tokens, window, reps>
   | bit_exact=<yes|no> (<proof>) | verdict=<adopted|rejected|partial|pending>
   | source=<task ID | external source> | date=<YYYY-MM-DD> | raw=<path to the raw output>
   | external=<repo@commit | URL | none>
```

## Field rules (mandatory)

| Field | Rule |
|---|---|
| `mechanism` | kebab-case keyword; the same string appears later in the ledger and the knowledge base |
| `what` | one **action**, not a state ("gate/up kernel on 4 waves", not "kernel is good") |
| `where` | `file:line`, path or machine — at least one of them |
| `how` | the mechanism, not the tool ("the wave count of the gate/up kernel is fixed") |
| `before` / `after` / `delta` | the **same unit**, rounded as measured; delta with sign and percent |
| `hardware` | cards and memory, neutral and exact ("3x GPU 32 GB, 125 W cap") |
| `model` | model **and** quant (the quant changes the number) |
| `workload` | what makes it reproducible: path, prompt length, answer length, window, reps |
| `bit_exact` | yes/no **with the proof** (number of gates) — never "probably" |
| `verdict` | `adopted` \| `rejected` \| `partial` \| `pending` (same four words as the ledger) |
| `source` | task ID or external source; for own measurement the task |
| `date` | ISO date |
| `raw` | path to the raw data (file or directory) so the number stays checkable |
| `external` | `repo@commit` or `URL`, or `none` |

## General rules

1. Always include explicit units (`ms`, `us`, `tok/s`, `GB/s`, `GiB`) at every threshold.
2. Never mix workloads, windows, modes or power/clock states between `before` and `after`.
3. `raw` must point to a real saved output under `{{CHAIN_RUN_DIR}}/kette/<TASK_ID>/` (or an
   absolute path when the data lives elsewhere).
4. If `bit_exact=no`, record the exact quality/KL metric and whether it passed the gate.
5. Every numeric claim without a `BELEG` line is not a claim yet.

## The withdrawals

```
ledger row     ID | mechanism | source | (how + workload) | before -> after + bit_exact | verdict
knowledge file one paragraph, cites the B-line (source + raw path)
lesson         the rule that follows, with the number and its conditions
STATE.md row   the new anchor with binary/config/mode and the task that produced it
```
