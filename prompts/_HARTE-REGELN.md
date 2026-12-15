# HARD RULES (Non-Negotiable)

1. **One variable per arm:** Change one parameter or mechanism per A/B run. Keep a matched control arm in the same measurement window.
2. **Prove liveness before benchmarking:** Confirm your new code path actually executes (entry marker, binary hash, or process environment check) before trusting any timing delta.
3. **Serialize all builds and measurements under `boxlock.sh`:** Multiple strands may read and plan in parallel, but only one process may compile or benchmark on the hardware at a time:
   `{{CHAIN_SCRIPTS_DIR}}/boxlock.sh --wait 0 --posten "$MI_POSTEN" -- '<command>'`
4. **Bit-exact or bounded lossy gate:** Default requirement is bit-exact output (`max_abs_diff == 0` / identical output hash). Any lossy optimization MUST pass the explicit quality/KL gate defined in `STATE.md` and be labeled lossy.
5. **No report without evidence:** Every numeric claim needs a canonical `## BELEG` line with exact before -> after, delta, hardware, workload, and raw log path. Never copy unverified numbers.
6. **Two-controls rule:** Every gate must prove both a positive case (passes when valid) and a negative case (rejects when broken).
7. **Always restore baseline state:** If the target runs a production server (`{{SERVE_HEALTH_URL}}`), restore it to healthy status after every benchmark window and revert failed patches cleanly.
8. **Respect `STATE.md` and `LESSONS-LEARNED.md`:** Check prior runs before starting so dead ends are not repeated. Never delete task files; mark struck tasks explicitly.
