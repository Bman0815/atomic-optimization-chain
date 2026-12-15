#!/usr/bin/env python3
"""report_gate.py — Validate that a worker report reflects real work, not a dead run.

Criteria for a valid report:
  1. File size >= CHAIN_MIN_REPORT_BYTES (default 3000 B).
  2. Contains a concrete `ADOPTION: yes|no|ja|nein` line (template placeholders rejected).
  3. No abort/crash tail (API failed, connection refused, Gateway error, etc.).

Usage:
  python3 scripts/report_gate.py --check <report.md>
  python3 scripts/report_gate.py --scan                # audit all reports under CHAIN_RUN_DIR/kette
"""
from __future__ import annotations

import argparse
import pathlib
import re
import sys

import lib_env

ADOPTION_RX = re.compile(r"^\s*ADOPTION:\s*(ja|nein|yes|no)\b(.*)$", re.I | re.M)
PLACEHOLDER_RX = re.compile(r"<\s*ein satz\s*>|ja\|nein|yes\|no|TODO|TBD", re.I)
ABORT_TAIL_RX = re.compile(
    r"(API failed|Gateway\s+error|model connection|ConnectionRefusedError|Goodbye\.\s*$|Traceback \(most recent call last\))",
    re.I,
)


def check_report(path: pathlib.Path, min_bytes: int | None = None) -> tuple[bool, list[str]]:
    reasons: list[str] = []
    if min_bytes is None:
        min_bytes = lib_env.MIN_REPORT_BYTES
    if not path.is_file():
        return False, ["missing file"]
    size = path.stat().st_size
    if size < min_bytes:
        reasons.append(f"too small ({size} < {min_bytes} B)")
    text = path.read_text(encoding="utf-8", errors="ignore")
    matches = list(ADOPTION_RX.finditer(text))
    valid_adopt = [m for m in matches if not PLACEHOLDER_RX.search(m.group(0))]
    if not valid_adopt:
        reasons.append("missing concrete ADOPTION: yes|no (or ja|nein) verdict")
    tail = text[-1200:]
    if ABORT_TAIL_RX.search(tail):
        reasons.append("abort/crash signature in report tail")
    return (len(reasons) == 0), reasons


def main() -> int:
    ap = argparse.ArgumentParser(description="Validate worker reports")
    ap.add_argument("--check", help="Check a single report file")
    ap.add_argument("--scan", action="store_true", help="Scan all reports in run/kette/")
    ap.add_argument("--min-bytes", type=int, default=lib_env.MIN_REPORT_BYTES)
    args = ap.parse_args()

    if args.check:
        ok, reasons = check_report(pathlib.Path(args.check), args.min_bytes)
        if ok:
            print(f"OK: {args.check}")
            return 0
        print(f"REJECT: {args.check} -> {'; '.join(reasons)}", file=sys.stderr)
        return 1

    if args.scan:
        if not lib_env.KETTE_DIR.is_dir():
            print("no reports directory yet")
            return 0
        ok_n = bad_n = 0
        for d in sorted(lib_env.KETTE_DIR.iterdir()):
            if not d.is_dir():
                continue
            rep = d / "w1.md"
            ok, reasons = check_report(rep, args.min_bytes)
            if ok:
                ok_n += 1
            else:
                bad_n += 1
                print(f"BAD  {d.name}: {'; '.join(reasons)}")
        print(f"summary: ok={ok_n} bad={bad_n}")
        return 0 if bad_n == 0 else 1

    ap.print_help()
    return 2


if __name__ == "__main__":
    sys.exit(main())
