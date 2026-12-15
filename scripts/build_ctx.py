#!/usr/bin/env python3
"""build_ctx.py — Assemble a self-contained worker context from system prompt + task + optional source excerpts.

Rules:
  1. Embed the full system prompt verbatim (never just a link).
  2. Expand {{CHAIN_ENGINE_DIR}}, {{CHAIN_HARDWARE_SPEC}}, {{CHAIN_DOCS_DIR}}, {{CHAIN_RUN_DIR}} placeholders.
  3. Embed the full task file verbatim.
  4. Optionally attach referenced source snippets from CHAIN_ENGINE_DIR (unless --no-src).
  5. Append the goal line and enforce minimum context length (CHAIN_MIN_CTX_CHARS).

Usage:
  python3 scripts/build_ctx.py <task.md> [--sys SYSTEMPROMPT.md] [--goal "..."] [--out ctx.md] [--no-src]
"""
from __future__ import annotations

import argparse
import pathlib
import re
import sys

import lib_env


def expand_placeholders(text: str) -> str:
    repl = {
        "{{CHAIN_ROOT}}": str(lib_env.CHAIN_ROOT),
        "{{CHAIN_ENGINE_DIR}}": str(lib_env.ENGINE_DIR),
        "{{CHAIN_BUILD_DIR}}": str(lib_env.BUILD_DIR),
        "{{CHAIN_DOCS_DIR}}": str(lib_env.DOCS_DIR),
        "{{CHAIN_RUN_DIR}}": str(lib_env.RUN_DIR),
        "{{CHAIN_TASKS_DIR}}": str(lib_env.TASKS_DIR),
        "{{CHAIN_SCRIPTS_DIR}}": str(lib_env.SCRIPTS_DIR),
        "{{CHAIN_BOXLOCK_FILE}}": str(lib_env.BOXLOCK_FILE),
        "{{CHAIN_HARDWARE_SPEC}}": lib_env.HARDWARE_SPEC,
        "{{SERVE_HEALTH_URL}}": lib_env.get("SERVE_HEALTH_URL", ""),
        "{{SERVE_START_CMD}}": lib_env.get("SERVE_START_CMD", ""),
    }
    for k, v in repl.items():
        text = text.replace(k, v)
    return text


def collect_snippets(task_text: str, max_bytes: int = 24000) -> str:
    if not lib_env.ENGINE_DIR.is_dir():
        return ""
    rx = re.compile(r"([A-Za-z0-9_./-]+\.(?:c|cc|cpp|cu|cuh|h|hpp|hip|py|sh|rs|go)):(\d+)(?:-(\d+))?")
    chunks: list[str] = []
    used = 0
    seen: set[tuple[str, int, int]] = set()
    for m in rx.finditer(task_text):
        rel, s_str, e_str = m.group(1), m.group(2), m.group(3)
        start = max(1, int(s_str) - 5)
        end = int(e_str) + 5 if e_str else start + 60
        key = (rel, start, end)
        if key in seen:
            continue
        seen.add(key)
        cand = lib_env.ENGINE_DIR / rel.lstrip("/")
        if not cand.is_file():
            continue
        lines = cand.read_text(encoding="utf-8", errors="ignore").splitlines()
        excerpt = "\n".join(f"{i}: {lines[i-1]}" for i in range(start, min(end, len(lines)) + 1))
        block = f"\n### Source excerpt: `{rel}:{start}-{min(end, len(lines))}`\n```\n{excerpt}\n```\n"
        if used + len(block) > max_bytes:
            break
        chunks.append(block)
        used += len(block)
    return "\n".join(chunks)


def main() -> int:
    ap = argparse.ArgumentParser(description="Build full worker context file")
    ap.add_argument("task", help="Path to task markdown file")
    ap.add_argument("--sys", default="SYSTEMPROMPT.md", help="System prompt filename or path")
    ap.add_argument("--goal", default=lib_env.GOAL_LINE, help="Goal line appended at end")
    ap.add_argument("--out", default="", help="Output file path (prints to stdout if omitted)")
    ap.add_argument("--no-src", action="store_true", help="Skip automatic source excerpts")
    ap.add_argument("--min-chars", type=int, default=lib_env.MIN_CTX_CHARS)
    args = ap.parse_args()

    sys_p = pathlib.Path(args.sys)
    if not sys_p.is_file():
        sys_p = lib_env.PROMPTS_DIR / args.sys
    if not sys_p.is_file():
        print(f"build_ctx.py: system prompt not found: {sys_p}", file=sys.stderr)
        return 2

    task_p = pathlib.Path(args.task)
    if not task_p.is_file():
        task_p = lib_env.TASKS_DIR / args.task
    if not task_p.is_file():
        print(f"build_ctx.py: task file not found: {task_p}", file=sys.stderr)
        return 2

    sys_txt = expand_placeholders(sys_p.read_text(encoding="utf-8", errors="ignore"))
    task_txt = expand_placeholders(task_p.read_text(encoding="utf-8", errors="ignore"))
    src_txt = "" if args.no_src else collect_snippets(task_txt)

    parts = [sys_txt.strip(), "\n---\n# TASK\n", task_txt.strip()]
    if src_txt:
        parts.extend(["\n---\n# REFERENCED SOURCE\n", src_txt.strip()])
    parts.extend(["\n---\n# GOAL\n", args.goal.strip(), "\n"])
    ctx = "\n".join(parts)

    if len(ctx) < args.min_chars:
        print(f"build_ctx.py: context too short ({len(ctx)} < {args.min_chars} chars)", file=sys.stderr)
        return 3

    if args.out:
        out_p = pathlib.Path(args.out)
        out_p.parent.mkdir(parents=True, exist_ok=True)
        out_p.write_text(ctx, encoding="utf-8")
    else:
        sys.stdout.write(ctx)
    return 0


if __name__ == "__main__":
    sys.exit(main())
