# Adapting the Chain to Your Machine & Agent

Everything runs **directly on your target machine** — no SSH tunnel, no second controller host, and no lock-in to a single LLM CLI.

## 1. Quick Configuration (`config/chain.env`)

Copy the example config once:

```bash
bash scripts/init.sh
$EDITOR config/chain.env
```

All 28+ Bash and Python scripts automatically load `config/chain.env` via `scripts/lib_env.sh` and `scripts/lib_env.py`. You never need to edit paths inside individual scripts.

### Key Settings

| Variable | Purpose | Example |
|---|---|---|
| `CHAIN_ENGINE_DIR` | Path to the local git repo you are optimizing | `/opt/my-engine` |
| `CHAIN_BUILD_DIR` | Build output directory | `/opt/my-engine/build` |
| `CHAIN_HARDWARE_SPEC` | Hardware & power-cap description injected into prompts | `2x RTX 4090 24GB, 300W cap` |
| `AGENT_BACKEND` | Worker CLI adapter (`claude`, `codex`, `opencode`, `hermes`, `custom`, `mock`) | `claude` |
| `AGENT_MODEL` | Model passed to the worker CLI | `claude-sonnet-4-5` |
| `AGENT_PROVIDER` | Provider name (for `opencode` / `hermes`) | `your-provider` |
| `AGENT_CMD` | Full command when `AGENT_BACKEND=custom` (`$CTX` = context file path) | `my-agent --prompt-file "$CTX"` |
| `SERVE_HEALTH_URL` | Optional HTTP health endpoint checked before/after runs | `http://127.0.0.1:8080/health` |
| `SERVE_RESTART_CMD` | Optional command to restore your production server after benchmarks | `bash /opt/restart-server.sh` |
| `VGPR_GATE_CMD` | Optional static binary/ISA/register gate script | `python3 /opt/check_binary.py` |
| `NOTIFY_CMD` | Optional notification command (receives subject in `$1`, body on stdin) | `curl -s ...` |

## 2. Switching Worker Agents in One Command

```bash
python3 scripts/model_switch.py --status
python3 scripts/model_switch.py --backend claude --model claude-sonnet-4-5
python3 scripts/model_switch.py --backend codex --model o4-mini
python3 scripts/model_switch.py --backend opencode --provider my-provider --model my-model
```

## 3. Adapting the System Prompts (`prompts/`)

All prompts in `prompts/` use automatic placeholders expanded by `scripts/build_ctx.py`:
- `{{CHAIN_ENGINE_DIR}}`, `{{CHAIN_BUILD_DIR}}`, `{{CHAIN_DOCS_DIR}}`, `{{CHAIN_SCRIPTS_DIR}}`
- `{{CHAIN_HARDWARE_SPEC}}`, `{{SERVE_HEALTH_URL}}`, `{{SERVE_START_CMD}}`

Customize `docs-state/STATE.md` with your baseline anchors (latency, throughput, memory cap, determinism check). Workers read `STATE.md` at the start of every task.

## 4. Setup Checklist

1. Run `bash scripts/init.sh` to create `config/chain.env`, `tasks/`, `run/`, `docs-state/STATE.md`, and `docs-state/LEDGER.md`.
2. Run `bash scripts/demo.sh` to verify the full end-to-end loop locally with the built-in `mock` backend (no GPU or API key required).
3. Configure `AGENT_BACKEND`, `AGENT_MODEL`, and `CHAIN_ENGINE_DIR` in `config/chain.env`.
4. Add your first real task using `scripts/neue_aufgabe.sh` or `templates/TASK-TEMPLATE.md` and append its ID to `run/kette_queue.txt`.
5. Run a single dry-run: `bash scripts/pipeline.sh --dry-run A001`.
6. Start the chain: `bash scripts/kette_driver.sh` (or install cron entries from `prompts/cron-*.md`).

## 5. What NOT to Change

- **Keep `boxlock.sh` around every build and measurement.** Parallel thinking + serial measurement is the core invariant.
- **Keep `report_gate.py`.** Never replace content verification (`ADOPTION:` + size + no crash tail) with a bare file-existence check.
- **Keep the `BELEG` format and `STATE.md` lock (`state_write.py`).** Without atomic updates and canonical records, parallel strands silently overwrite state and drift numbers.
