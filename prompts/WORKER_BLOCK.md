# WORKER EXECUTION BLOCK

- **Workspace:** Target codebase at `{{CHAIN_ENGINE_DIR}}` (build dir `{{CHAIN_BUILD_DIR}}`). When running in parallel strands, work inside your assigned strand worktree (`{{CHAIN_RUN_DIR}}/strands/$MI_STRAND/tree`), never directly on a dirty shared tree.
- **Hardware:** `{{CHAIN_HARDWARE_SPEC}}`
- **State & Docs:** Read `{{CHAIN_DOCS_DIR}}/STATE.md` and `{{CHAIN_DOCS_DIR}}/LESSONS-LEARNED.md` first.
- **Locking:** Wrap every build, microbenchmark, and E2E run in:
  `{{CHAIN_SCRIPTS_DIR}}/boxlock.sh --wait 0 --posten "$MI_POSTEN" -- '<cmd>'`
- **Preflight & Postflight:** Run `python3 {{CHAIN_SCRIPTS_DIR}}/mi_preflight.py pre --posten "$MI_POSTEN"` before measuring and `post` afterward.
- **Mandatory Output Sections:** Your final report (`w1.md`) MUST contain:
  1. `SCOUT:` (prior art checked or `SCOUT: none — <reason>`)
  2. `## VORGESCHICHTE` (prior tasks on this mechanism)
  3. `## NUMBERS` (measured before -> after with units, repetitions, median, spread)
  4. `## VERDICT` (why it passed or failed)
  5. `## ADOPTION` with an exact line: `ADOPTION: yes|no · <reason> · <commit/patch or none>`
  6. `## BELEG` (one canonical line per measurement per `templates/BELEG-FORMAT.md`)
  7. `## FOLGE` (new task IDs created via `{{CHAIN_SCRIPTS_DIR}}/neue_aufgabe.sh`, or `none`)
