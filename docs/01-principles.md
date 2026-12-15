# 01 — Principles: why atomic tasks, and the rules that survived

## 1. The atom is the unit of work

A **task** (we also call it a posten) is one markdown file, `$CHAIN_TASKS_DIR/A###.md`, with a fixed
shape (`templates/TASK-TEMPLATE.md`): a one-sentence assignment, the expected effect as a number,
the mandatory *WHAT / WHERE / HOW / WHY* lines (plus GATE), the source of every number it cites, a
mandatory report format (`## VORGESCHICHTE`, `## NUMBERS`, `## VERDICT`, `## ADOPTION`, `## BELEG`,
`## FOLGE`) and the rules of the game.

**One question per task.** A task that bundles "write the kernel, run the E2E benchmark, and book
the result" fails reproducibly: the worker spends its turns on the easiest third and reports a
success for the bundle. A task that asks exactly one question always answers it — including
"no". *A clean no is a result; a vague maybe costs a second task.*

**The task file is the contract with an executor that has no session.** Workers are stateless LLM
CLI runs (`claude -p`, `codex exec`, `opencode run`, `hermes chat --oneshot`, or your own command).
Everything they need — definitions, paths, numbers with provenance, the shape of the expected
report — must be in the file. A reference like "the SOTA file" without saying what/where it is
means the worker invents one.

## 2. The state is one file

`$CHAIN_DOCS_DIR/STATE.md` is the **only** state. Every task reads it at the start and *replaces*
it at the end (contraction: not append, replace). It carries the current anchor table (the
numbers the chain optimises, in the mode they were measured), the constraints and the open
questions. There is one lock (`state_write.py`, flock + atomic replace) because two strands that
replace it concurrently lose one version.

Around it, append-only registers that never get rewritten:

| File | Role | Written by |
|---|---|---|
| `STATE.md` | the one state — current anchors and constraints | end of every task (`state_write.py`) |
| `LEDGER.md` | every measurement ever endorsed, one line, with raw path | task end |
| `BELEG` block (in the report) | the **canonical** form of one measurement (`templates/BELEG-FORMAT.md`) | the task's report |
| `LESSONS-LEARNED.md` | lessons: hard fact with task ID, observation with caveat, rule, open point | passim |
| `journal/<month>.md` | chronology, append-only | `journal.py` |
| `erfahrung.jsonl` | situation → attempt → verdict (`worked/partial/failed/dead-end`) + why + evidence | `erfahrung.py` — **query before re-trying anything** |
| `LEDGER.md` / per-task `ledger.jsonl` | status of every run (`ok` / `failed`) | pipeline / workers |
| queue file | open task IDs, one per line, `#` comments | you / `neue_aufgabe.sh` |

**Numbers move by citation, never by retyping.** A number is typed once, in the `BELEG` block; the
ledger line, the knowledge file, the lesson and the `STATE.md` row are *withdrawals* from that
sentence. (Retyping numbers between media produced four wrong quotes in one day: a k=4 value
posted as k=2, an artefact denominator, a foreign project's house rule quoted as ours, a claim
adopted though the report said "no gain".)

## 3. The rules (the ones that cost us something when they were violated)

### Measurement discipline

1. **Bit-exact or it did not happen.** A speed claim is valid only with an unchanged output hash
   (or the task's explicit quality gate). Same prompt, same seed, two runs, compare.
2. **Every number carries its conditions** — binary/commit hash, mode (free generation vs pinned
   text; anchor path vs production path), window state. Compare only at identical conditions.
3. **A number in a task/instruction cites its source**, and the worker checks it against the
   source (file:line). Every number in the report has evidence.
4. **No measurement is a result.** "Not measured" is not an outcome; the verdict names a number.
   "No hit" must name the kind: measured, only estimated, or failed at an abolished threshold.
5. **Two-control rule (for every measurement and every automation):** one control where verdict A
   *must* fail, one where verdict B *must* fail; a branch that can never decide differently is
   untested. Units explicit at every threshold (µs vs ms, GiB vs GB).
6. **Automation also:** does the automation wait for a state it creates itself? Does its selftest
   run at start? 3 runs without action with an open queue = alarm; stall >2 h → report.
7. **A/B only at equal output hash; the anchor only with its mode.** Re-measure the anchor at the
   start of every series; never mix the numbers of two modes in one row.
8. **Two-stage acceptance:** first the clean anchor path (deterministic), then the production
   path. A winner on the anchor only, without production confirmation, is filed as pending — not
   adopted.
9. **Bake-off for a lever: four mechanically different variants** (not one hypothesis), then keep
   the Pareto-dominant one. One parameter per arm; measure a control in the same round.
10. **The E2E gain cannot exceed the sum of its phase gains.** If it does, that is an accounting
    error, not a success. A bridge measurement is not reported as a measurement; a derived number
    needs a derived-number note.

### Process discipline

11. **Plan first:** write the plan with the expected number and the falsifying measurement before
    touching a build. **Only the files of the assignment are changed** — return path is
    `git checkout -- f1 f2 …`; foreign changes `git stash push -- <files>` — never delete.
12. **A watcher or a text pattern is a checklist, not proof.** Verify the outcome at the object.
13. **Never check lists/directories with `tail -N`** — count first, then read.
14. **Before comparing to an artefact, check its md5/line count.** A dirty snapshot looks like a
    broken patch.
15. **A foreign claim about hardware assumptions (P2P, barriers, occupancy) is checked in the code
    before planning** — read it in the source, then design.
16. **A finding is only final when a hardware limit is reached.** If something is stuck, find the
    cause — code defect? workflow? measurement error? — and do not close the task.
17. **Never repeat blindly:** query `erfahrung.py` for the situation before the experiment.
    `dead-end` is the most valuable entry.
18. **No PRs / requests to foreign repos** (project owner's rule): findings stay at home; work
    happens in the own fork only.
19. **No new tasks without the owner's say-so** during a running chain; ideas go to an ideas
    register with an ID and a status — the queue is not a place to sneak ideas in.
20. **Durable things never go into the scratch/cache directory** (it is pruned) —
    `scratch_guard.py` rescues them.
21. **The runner is copied at start**: never edit a running shell script (you get
    `line N: <fragment>: command not found`).
22. **Bill/status never from headings or memory**: enumerate the period's reports, pull each
    report's numbers line (`ADOPTION`, ms/%, sha), count against the enumeration.

## 4. Roles (who does what)

The method assumes distinct actors — even if one human plays three of them:

| Role | What it may do |
|---|---|
| **Owner** | sets direction, priorities, adoptions; signs off "make it real"; reads reports |
| **Orchestrator / memory** | writes tasks, keeps the state and knowledge, runs the cron, *measures nothing on its own* |
| **Planner / auditor** | external model(s): challenge the plan, audit the package and reports, design experiments; no direct execution |
| **Worker** | LLM CLI session: one task per session, writes the report; never edits the state or the queue |
| **Instrument** | only measures under the box lock; its own logs are the raw data |

The separation is deliberate: the actor that proposes a number is never the one that records it
into the state, and the instrument never knows what answer is expected.
