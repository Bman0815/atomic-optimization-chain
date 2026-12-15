# 08 — Pitfalls: what went wrong, what it cost, and the mechanism that blocks it

Every item here happened in this campaign. They are written as classes so they transfer. Where a
rule exists in `docs/01-principles.md`, the rule number is given.

## A. Automation

| Pitfall | What happened | Fix / rule in this repo |
|---|---|---|
| **The automation waits for a state it creates itself.** | The 20-min ticker treated the production serve as "box busy" and waited 20 ticks = 5 h for a free box its own server kept busy. | Ticker prompt step 0 runs `kette_selftest.py` (synthetic state) and refuses to start on anything but `ALL PASSED`; the prompt explicitly names the production serve as normal state. Rule 6. |
| **A supervisor leaves a zombie unit.** | A `.stop` from a false alarm left the driver "active" while every strand had left its loop; the queue stood still, nothing was watching. | `kette_tick.sh` case 5: unit active but no strand/pipeline process → restart (nothing runs, no loss); case 6 clears a `.stop` whose alarm reason is gone. |
| **The driver silently finishes.** | The driver exits when its queue is drained; one night it went quiet from 04:59 to 14:23 and the last task died without a successor. | `kette_watch.sh` and `kette_hourly.sh` restart it only when no driver/pipeline is active and the queue is non-empty; stall alarm when the oldest open queue line waited > 2 h (`STALL_H`). |
| **Two supervisors start two drivers.** | Two cron prompts judging "driver dead" at the same moment. | Shared `flock -n` on `/tmp/kette-hourly.lock` in `kette_watch.sh` and `kette_hourly.sh`. |
| **Lease PID was the helper's PID.** | Every lease looked dead on the next scan → double work. Then again: `$BASHPID` inside `$( … )` is the command-substitution's pid, not the strand's. | `strand_lease.py claim --pid` of the strand; selftest 4 racers → 1 winner. |
| **Infinite retry of a failed task.** | After `release` the task was free again, `claim` handed it back: 200 log lines in 25 s. | `--max-try` counted in `leases/fails.jsonl`; given-up task stay in the queue for the human. |
| **Background helper holds the pipe.** | A heartbeat `sleep` in the background inherited stdout, so `subprocess.run(capture_output=True)` waited 300 s for EOF. | Background helpers `>/dev/null 2>&1`. |
| **Status test too narrow.** | Done was `status = 'ok'`; analysis task have `ok_ohne_artefakt` → they were re-claimed every scan. | Done = status `ok*`. |
| **Size as the success test.** | 30 task counted "ok" for two weeks: a worker that died at start had already written the task file to `w1.md` (4 KB, passes every size test). | `report_gate.py`: filled `ADOPTION:` line, no abort tail, ≥3 KB; plus the wrapper's check that named artefacts exist. |
| **A watcher is a checklist, not a proof.** | A pattern search reported 27 hits, most of them false. | Verify the outcome at the object. Rule 12. |
| **No selftest at start.** | — | Every automatic script here has a selftest with at least one case that must be red; the ticker's prompt gates on it. Rule 6. |

## B. Measurement

| Pitfall | What happened | Fix |
|---|---|---|
| **Empty arm.** | A round "measured" with zero-size output. | `mi_preflight.py post`: empty arm = red. |
| **Mode mix.** | Free-generation and pinned-text numbers mixed in one table; they are not comparable. (The pinned series exists for text-stable digits; never pool the two.) | Mode column, mode pairing; preflight post checks the mode markers. Rule 2. |
| **The anchor drifts between sessions.** | Production drifted 5.9 % between sessions (T=0 is not deterministic; draft acceptance 41.1 % vs 35.6–48.5 %); the deterministic anchor path only 0.08 %. | Anchor path re-measured at the start of every series; production only at equal output hash; a pinned series for text-stable digits. Rule 1/7. |
| **Wall-clock tok/s vs engine numbers.** | The engine logs `predicted_ms/decode_n`; the two metrics agree 10/10 to 0.00 %. | Always use `predicted_ms / predicted_n` from the engine log; never wall time. |
| **A gain under the spread.** | A 0.05 ms gain was claimed below the run-to-run spread. | Median outside the anchor-path spread (0.08 %), both rounds same sign, bit-exact. No adoption threshold beyond that. |
| **SYNTH kernel is not the live kernel.** | "−5.85 % SYNTH" (64-VGPR kernel) became +1.67 ms/token in production (live 124 VGPR). | `mi_preflight.py vgpr` (via `VGPR_GATE_CMD`): the resource/register set of the synth run equals the live kernel; `map` requires `live_kernel`/`synth_kernel` names before the build. |
| **Gap below threshold.** | "−0.35 ms" of a SYNTH log had `gap_us < 2000` (measurement gap, not speed). | `mi_preflight.py gap`: `gap_us >= 2000`, `wall_us >= gap_us`; selftest 9 cases, 6 red. |
| **E2E gain > sum of phase gains.** | A bookkeeping error read as a success. | Rule 10: that is an accounting error, not a success. |
| **Real traffic looks different from the canonical bench.** | In live traffic 56–58 t/s requests are prompt-cache hits (prompt 0.2 ms) and 45–47 t/s requests carry 29 ms/token of prompt work — neither is the decode benchmark. | Canons are medians of 3×200 tokens after 4 discards in a controlled window; every request is logged with its context (`req-hist`) and stratified. |

## C. Numbers that stopped being true when retyped

| Pitfall | What happened | Fix |
|---|---|---|
| **Numbers retyped between media.** | In one day: k=2 numbers (38.98→19.74 µs) quoted as k=4 (−49 % not −36 %); a "548 GB/s" denominator that was an artefact; a foreign project's house rule quoted as ours; "disk path to 0" listed as adopted though the report says no gain. | `BELEG-FORMAT.md`: type the number once, in the BELEG block; every other file is a withdrawal. |
| **Status from headings or memory.** | A balance was written from what the headers suggested. | Enumerate the period's reports, pull each numbers line (`ADOPTION`, ms/%, sha), count against the list. Rule 22. |
| **"Not measured" as a result.** | — | The verdict names a number; "no hit" names its kind: measured / only estimated / failed at an abolished threshold. Rule 4. |
| **Wrong units at thresholds.** | — | µs vs ms, GiB vs GB at every threshold — the two-control rule has this as its own clause. Rule 5. |

## D. Process

| Pitfall | What happened | Fix |
|---|---|---|
| **A compound task.** | "kernel + E2E + bookkeeping" fails repeatedly: the worker handles the easy third. | One question per task (01-principles §1). |
| **A worker with no session and a vague reference.** | "Use the SOTA file" → it invents one. | The task defines everything it references (what/where/why) and the context is gated ≥ 8000 chars. |
| **A task that cites a number without its source** (or the worker repeats a stale one). | | Every number in the task cites its source; the worker checks it against the source; every number in the report has evidence. Rule 3. |
| **`tail -N` on lists/directories.** | Four finished patches were "overlooked". | Count first, then read. Rule 13. |
| **Comparing to a dirty artefact.** | A dirty snapshot looked like a broken patch (two candidates "didn't match"). | Check md5 / line count of the artefact before comparison. Rule 14. |
| **Planning on a foreign hardware claim.** | "Tensor split needs P2P" — false; the source showed it needs none. | Check the code, then plan. Rule 15. |
| **Closing a task as "doesn't work".** | A parallel mode looked like a brake; re-measuring showed it was faster than the alternative (27.47 vs 31.78 ms). | A finding is final only when a hardware limit is reached; name the cause. Rule 16. |
| **Repeating a failed attempt.** | | `erfahrung.py query "<situation>"` before the attempt. Rule 17. |
| **Editing a running runner.** | Symptom: `line N: <fragment>: command not found` mid-run. | Runner copies itself to `.stage_run.snapshot.sh` at start and executes the copy. Rule 21. |
| **Durable files in the scratch dir.** | 71 cloned repos (2 GB) vanished in the pruned cache. | `scratch_guard.py` rescues to `$CHAIN_RESCUED_DIR`; durable things live in the project repo. Rule 20. |
| **New task without the owner.** | | Ideas go to an ideas register (ID + status); queue changes only on the owner's say-so. Rule 19. |
| **PRs to foreign repos.** | One excursion; afterward the rule: no requests to foreign repos, findings stay at home, the fork is the place. | Rule 18. |
| **Two writers on the state.** | Concurrency lost a STATE version (hours). | `state_write.py` flock + atomic replace + `STATE.history.md`; `--lock-test` 8/8. |
| **Editing provider strings in launchers.** | Each launcher had its own provider/model literal; switching meant five edits. | One config file + `model_switch.py`; launchers read `lib_env`. |
| **Copying a whole repo directory recursively (`cp -r`).** | It overwrote `.git` and the reference was gone. | Copy files singly. |

## E. The two cheapest general rules

1. **When something is odd, stop and name the layer**: code defect? workflow? measurement error?
   Not "flaky". This one rule generated most of the fixes above.
2. **Write the number before writing the claim.** If you cannot say which command prints it, you
   do not have a claim yet.
