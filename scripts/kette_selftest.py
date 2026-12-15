#!/usr/bin/env python3
"""kette_selftest.py — replay the ticker's decisions on synthetic state before it runs live.

A ticker once treated its own production server as "hardware busy" and waited 20 ticks (5 h)
for a lock it would never free. A dry run would have caught it — so there is one now.

Three decisions, each on artificial state:
  1 BUSY?   process list -> free | busy        (a production server is normal state, not busy)
  2 LOCK?   lock age + busy state -> start | wait | stale
  3 QUEUE?  first open task in the queue file, nothing measured twice

Usage:
  kette_selftest.py            # all cases, table output
  kette_selftest.py -v         # with per-case explanations
Exit 1 if any case is decided wrongly. Prints ALL PASSED on success.
"""
import argparse
import os
import sys

import lib_env

BUSY_PATTERNS = tuple(p for p in os.environ.get(
    "CHAIN_BUSY_PATTERNS", "cmake,ninja,bench,pytest,rocprof,hipcc,nvcc").split(",") if p)
SERVE_PATTERNS = tuple(p for p in os.environ.get(
    "CHAIN_SERVE_PATTERNS", "serve").split(",") if p)


def is_busy(procs):
    """procs: list of command lines. True = a build/benchmark is running."""
    for p in procs:
        low = p.lower()
        if any(s in low for s in SERVE_PATTERNS):
            continue                      # production server: NOT busy
        if any(b in low for b in BUSY_PATTERNS):
            return True, p
    return False, ""


def lock_state(age_min, hw_busy):
    """What the ticker should do with the lock."""
    if age_min is None:
        return "start" if not hw_busy else "wait"
    if age_min < 60:
        return "wait"                 # a strand is working
    if age_min < 90 and hw_busy:
        return "wait"
    return "stale"                    # > 90 min: treat as abandoned


def next_task(queue_lines):
    for line in queue_lines:
        s = line.strip()
        if s and not s.startswith("#"):
            return s
    return None


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("-v", "--verbose", action="store_true")
    a = ap.parse_args()

    cases = [
        ("production server only (normal)", ["python server.py serve --port 8081", "/opt/engine/bin/server --serve"], False),
        ("serve + bench harness", ["python server.py serve", "python3 bench.py --profile p.json"], True),
        ("serve + cmake build", ["python server.py serve", "cmake --build build -j 8"], True),
        ("nothing running", [], False),
        ("rocprof only", ["rocprofv3 --kernel-trace -- python x.py"], True),
        ("serve + hipcc build", ["python server.py serve", "hipcc -c kernel.cu"], True),
    ]
    fails = 0
    print(f"{'case':44s} {'want':7s} {'got':7s} verdict")
    print("-" * 74)
    for name, procs, want in cases:
        got, why = is_busy(procs)
        ok = got == want
        fails += not ok
        print(f"{name:44s} {'busy' if want else 'free':7s} {'busy' if got else 'free':7s} {'OK' if ok else 'FAIL'}")
        if a.verbose and why:
            print(f"    matched: {why[:90]}")

    print()
    lock_cases = [
        ("no lock, hardware free", None, False, "start"),
        ("no lock, hardware busy", None, True, "wait"),
        ("lock 10 min, hardware busy", 10, True, "wait"),
        ("lock 75 min, hardware busy", 75, True, "wait"),
        ("lock 95 min, hardware free", 95, False, "stale"),
        ("lock 95 min, hardware busy", 95, True, "stale"),
    ]
    print(f"{'lock case':44s} {'want':7s} {'got':7s} verdict")
    print("-" * 74)
    for name, age, busy, want in lock_cases:
        got = lock_state(age, busy)
        ok = got == want
        fails += not ok
        print(f"{name:44s} {want:7s} {got:7s} {'OK' if ok else 'FAIL'}")

    print()
    qfile = lib_env.QUEUE_FILE
    if qfile.is_file():
        lines = qfile.read_text(encoding="utf-8", errors="replace").splitlines()
        open_tasks = [l.strip() for l in lines if l.strip() and not l.strip().startswith("#")]
        nxt = next_task(lines)
        print(f"queue: {len(open_tasks)} open task(s) in {qfile}")
        print(f"next: {nxt if nxt else '(queue empty — ticker would report, not start)'}")
    else:
        print(f"queue: no queue file at {qfile} — SKIP (fresh workspace)")

    print("\n" + ("ALL PASSED" if not fails else f"{fails} FAILED"))
    return 0 if not fails else 1


if __name__ == "__main__":
    sys.exit(main())
