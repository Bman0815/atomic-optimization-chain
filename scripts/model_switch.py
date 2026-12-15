#!/usr/bin/env python3
"""model_switch.py — Single-point switcher for worker backend, provider, and model in config/chain.env.

Usage:
  python3 scripts/model_switch.py --status
  python3 scripts/model_switch.py --backend claude --model claude-sonnet-4-5
  python3 scripts/model_switch.py --backend opencode --provider my-provider --model my-model
  python3 scripts/model_switch.py --backend mock
"""
from __future__ import annotations

import argparse
import pathlib
import re
import sys

import lib_env

ENV_PATH = lib_env.CONFIG_FILE
EXAMPLE_PATH = lib_env.CHAIN_ROOT / "config" / "chain.env.example"


def ensure_env() -> pathlib.Path:
    if not ENV_PATH.exists():
        if EXAMPLE_PATH.exists():
            ENV_PATH.parent.mkdir(parents=True, exist_ok=True)
            ENV_PATH.write_text(EXAMPLE_PATH.read_text(encoding="utf-8"), encoding="utf-8")
        else:
            ENV_PATH.parent.mkdir(parents=True, exist_ok=True)
            ENV_PATH.write_text("", encoding="utf-8")
    return ENV_PATH


def set_kv(text: str, key: str, value: str) -> str:
    quoted = f'"{value}"'
    pat = re.compile(rf"^(?:export\s+)?{re.escape(key)}=.*$", re.M)
    if pat.search(text):
        return pat.sub(f"{key}={quoted}", text, count=1)
    return text.rstrip() + f"\n{key}={quoted}\n"


def main() -> int:
    ap = argparse.ArgumentParser(description="Inspect or switch worker backend/model in config/chain.env")
    ap.add_argument("--status", action="store_true", help="Print current configuration")
    ap.add_argument("--backend", choices=["claude", "codex", "opencode", "hermes", "custom", "mock"])
    ap.add_argument("--provider", help="Set AGENT_PROVIDER")
    ap.add_argument("--model", help="Set AGENT_MODEL")
    ap.add_argument("--base-url", help="Set AGENT_BASE_URL")
    args = ap.parse_args()

    if args.status or not any([args.backend, args.provider, args.model, args.base_url]):
        print(f"config:   {ENV_PATH} ({'exists' if ENV_PATH.exists() else 'using defaults'})")
        print(f"backend:  {lib_env.get('AGENT_BACKEND', 'custom')}")
        print(f"provider: {lib_env.get('AGENT_PROVIDER', 'YOUR_PROVIDER')}")
        print(f"model:    {lib_env.get('AGENT_MODEL', 'YOUR_MODEL_ID')}")
        print(f"base_url: {lib_env.get('AGENT_BASE_URL', '')}")
        return 0

    path = ensure_env()
    txt = path.read_text(encoding="utf-8")
    if args.backend:
        txt = set_kv(txt, "AGENT_BACKEND", args.backend)
    if args.provider is not None:
        txt = set_kv(txt, "AGENT_PROVIDER", args.provider)
    if args.model is not None:
        txt = set_kv(txt, "AGENT_MODEL", args.model)
    if args.base_url is not None:
        txt = set_kv(txt, "AGENT_BASE_URL", args.base_url)
    path.write_text(txt, encoding="utf-8")
    print(f"Updated {path}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
