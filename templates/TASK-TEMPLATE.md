# A### — <Short Imperative Title>

- **RECHERCHE / SCOUT:** State whether external research is needed (`NOT needed — implement directly` or `Check <source>`).
- **WHAT:** Exact hypothesis or change to test (one mechanism / one variable).
- **WHERE:** Exact local paths and `file:line` targets in `{{CHAIN_ENGINE_DIR}}`.
- **HOW:** Step-by-step execution plan: build, liveness marker, microbenchmark (pause/interleaved mode), correctness check, E2E A/B.
- **WHY:** Quantitative baseline -> target with units (e.g. `18.5 ms -> <= 17.5 ms`).
- **GATE:** Hard pass/fail criteria (bit-exact `max_abs_diff == 0` or explicit KL bound, min reps >= 3-5, median, restore baseline on failure).

## Mandatory Output Format

```
SCOUT: <repo@commit — mechanism — verdict | none — reason>
## VORGESCHICHTE
## NUMBERS
## VERDICT
## ADOPTION
ADOPTION: yes|no · <concise reason> · <commit/patch or none>
## BELEG
B1 | mechanism= | what= | where= | how= | before= | after= | delta= | hardware= | model= | workload= | bit_exact= | verdict= | source= | date= | raw= | external=
## FOLGE
<new task IDs created via scripts/neue_aufgabe.sh, or none>
```
