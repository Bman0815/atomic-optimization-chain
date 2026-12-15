#!/usr/bin/env python3
"""push-chain-state.py — Build a local JSON snapshot of queue, active leases, and completed tasks.

Writes $CHAIN_RUN_DIR/chain-state.json atomically and optionally runs STATE_PUSH_HOOK.
Zero SSH, zero external dependencies.
"""
from __future__ import annotations

import datetime
import json
import os
import pathlib
import subprocess
import sys

import lib_env

OUT = lib_env.RUN_DIR / "chain-state.json"


def read_queue(path: pathlib.Path) -> list[str]:
    if not path.is_file():
        return []
    out = []
    for raw in path.read_text(encoding="utf-8", errors="ignore").splitlines():
        s = raw.strip()
        if s and not s.startswith("#"):
            out.append(s.split()[0])
    return out


def active_leases(run_dir: pathlib.Path) -> list[dict]:
    ldir = run_dir / "leases"
    if not ldir.is_dir():
        return []
    res = []
    for p in sorted(ldir.glob("*.lease")):
        try:
            res.append(json.loads(p.read_text(encoding="utf-8")))
        except Exception:
            res.append({"file": p.name})
    return res


def completed_tasks(kette_dir: pathlib.Path) -> list[dict]:
    if not kette_dir.is_dir():
        return []
    res = []
    for d in sorted(kette_dir.iterdir()):
        if not d.is_dir():
            continue
        ledger = d / "ledger.jsonl"
        if ledger.is_file():
            lines = [l for l in ledger.read_text(encoding="utf-8", errors="ignore").splitlines() if l.strip()]
            if lines:
                try:
                    res.append(json.loads(lines[-1]))
                    continue
                except Exception:
                    pass
        if (d / "w1.md").is_file():
            res.append({"posten": d.name, "report": str(d / "w1.md")})
    return res


def main() -> int:
    lib_env.RUN_DIR.mkdir(parents=True, exist_ok=True)
    queue = read_queue(lib_env.QUEUE_FILE)
    leases = active_leases(lib_env.RUN_DIR)
    done = completed_tasks(lib_env.KETTE_DIR)
    paused = (lib_env.RUN_DIR / "KETTE_PAUSIERT").exists() or (lib_env.RUN_DIR / "CHAIN_PAUSED").exists()
    box_lock = ""
    if lib_env.BOXLOCK_FILE.is_file():
        box_lock = lib_env.BOXLOCK_FILE.read_text(encoding="utf-8", errors="ignore").strip()

    state = {
        "ts": datetime.datetime.now().isoformat(timespec="seconds"),
        "paused": paused,
        "queue_count": len(queue),
        "queue_head": queue[:10],
        "active_leases": leases,
        "done_count": len(done),
        "recent_done": done[-10:],
        "box_lock": box_lock or "free",
        "backend": lib_env.get("AGENT_BACKEND", "custom"),
        "model": lib_env.get("AGENT_MODEL", "YOUR_MODEL_ID"),
    }

    tmp = OUT.with_suffix(".json.tmp")
    tmp.write_text(json.dumps(state, indent=2) + "\n", encoding="utf-8")
    os.replace(tmp, OUT)

    hook = lib_env.get("STATE_PUSH_HOOK", "")
    if hook:
        subprocess.run(["bash", "-c", hook], check=False)

    print(f"chain-state: done={len(done)} open={len(queue)} active={len(leases)} paused={paused} -> {OUT}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
