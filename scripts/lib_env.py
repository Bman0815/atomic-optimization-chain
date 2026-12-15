#!/usr/bin/env python3
"""lib_env.py — Shared configuration loader for Atomic Optimisation Chain Python scripts.

Loads config/chain.env (if present) without requiring external packages, and exposes
all repository-relative defaults so every script works locally on the target machine.
"""
from __future__ import annotations

import os
import pathlib
import shlex

SCRIPTS_DIR = pathlib.Path(__file__).resolve().parent
CHAIN_ROOT = pathlib.Path(os.environ.get("CHAIN_ROOT", str(SCRIPTS_DIR.parent))).resolve()
CONFIG_FILE = pathlib.Path(os.environ.get("CHAIN_CONFIG_FILE", str(CHAIN_ROOT / "config" / "chain.env")))


def _load_env_file(path: pathlib.Path) -> dict[str, str]:
    vals: dict[str, str] = {}
    if not path.is_file():
        return vals
    for raw in path.read_text(encoding="utf-8", errors="ignore").splitlines():
        line = raw.strip()
        if not line or line.startswith("#") or "=" not in line:
            continue
        key, val = line.split("=", 1)
        key = key.strip()
        if key.startswith("export "):
            key = key[7:].strip()
        val = val.strip()
        if not val:
            vals[key] = ""
            continue
        try:
            parts = shlex.split(val, comments=True)
            val = parts[0] if parts else ""
        except ValueError:
            val = val.strip("'\"")
        vals[key] = val
    return vals


_FILE_ENV = _load_env_file(CONFIG_FILE)


def get(key: str, default: str = "") -> str:
    val = os.environ.get(key)
    if val is not None and val != "":
        return val
    val = _FILE_ENV.get(key)
    if val is not None and val != "":
        return os.path.expandvars(os.path.expanduser(val))
    return os.path.expandvars(os.path.expanduser(default))


TASKS_DIR = pathlib.Path(get("CHAIN_TASKS_DIR", str(CHAIN_ROOT / "tasks")))
RUN_DIR = pathlib.Path(get("CHAIN_RUN_DIR", str(CHAIN_ROOT / "run")))
KETTE_DIR = RUN_DIR / "kette"
QUEUE_FILE = RUN_DIR / "kette_queue.txt"
BACKLOG_FILE = RUN_DIR / "kette_backlog.txt"
DOCS_DIR = pathlib.Path(get("CHAIN_DOCS_DIR", str(CHAIN_ROOT / "docs-state")))
STATE_FILE = DOCS_DIR / "STATE.md"
LEDGER_FILE = DOCS_DIR / "LEDGER.md"
PROMPTS_DIR = pathlib.Path(get("CHAIN_PROMPTS_DIR", str(CHAIN_ROOT / "prompts")))
JOURNAL_DIR = pathlib.Path(get("CHAIN_JOURNAL_DIR", str(CHAIN_ROOT / "journal")))
ENGINE_DIR = pathlib.Path(get("CHAIN_ENGINE_DIR", str(CHAIN_ROOT / "workspace")))
BUILD_DIR = pathlib.Path(get("CHAIN_BUILD_DIR", str(ENGINE_DIR / "build")))
STRANDS_DIR = pathlib.Path(get("CHAIN_STRANDS_DIR", str(RUN_DIR / "strands")))
BOXLOCK_FILE = pathlib.Path(get("CHAIN_BOXLOCK_FILE", "/tmp/atomic-chain-box.lock"))
SCRATCH_DIR = pathlib.Path(get("CHAIN_SCRATCH_DIR", "/tmp/atomic-chain-scratch"))
RESCUED_DIR = pathlib.Path(get("CHAIN_RESCUED_DIR", str(RUN_DIR / "rescued")))
HARDWARE_SPEC = get("CHAIN_HARDWARE_SPEC", "LOCAL_MACHINE")
GOAL_LINE = get("CHAIN_GOAL_LINE", "Measurable, verified speedup at identical output quality.")
MIN_CTX_CHARS = int(get("CHAIN_MIN_CTX_CHARS", "2000"))
MIN_REPORT_BYTES = int(get("CHAIN_MIN_REPORT_BYTES", "3000"))
