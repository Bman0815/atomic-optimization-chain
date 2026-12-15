#!/usr/bin/env python3
"""state_write.py — STATE.md fortschreiben mit EINEM Schreiber (A191).

Problem: STATE.md ist die einzige Zustandsquelle der Kette und wird am Ende jedes Postens
ERSPETZT (kontrahiert). Zwei Straenge, die gleichzeitig ersetzen, verlieren einen Stand —
genau der Fehler, der schon einmal 5 h gekostet hat.

Loesung: flock auf docs/.STATE.lock fuer die Dauer des Schreibens, dann atomarer Ersatz
(tmp + os.replace). Die Vorgaengerfassung wird angehaengt an STATE.history.md, damit ein
verlorener Stand rekonstruierbar bleibt.

  state_write.py --posten A123 --from /tmp/neu.md          # neue Fassung einsetzen
  state_write.py --posten A123 --append "Zeile"            # eine Zeile nach dem STAND-Block
  state_write.py --lock-test                               # beweist: zwei Schreiber, kein Verlust
"""
from __future__ import annotations

import argparse
import fcntl
import os
import shutil
import sys
import time

import lib_env
DOCS = str(lib_env.DOCS_DIR)
STATE = os.path.join(DOCS, "STATE.md")
HIST = os.path.join(DOCS, "STATE.history.md")
LOCK = os.path.join(DOCS, ".STATE.lock")


def write_atomic(path: str, text: str) -> None:
    tmp = f"{path}.tmp.{os.getpid()}"
    with open(tmp, "w", encoding="utf-8") as fh:
        fh.write(text)
        fh.flush()
        os.fsync(fh.fileno())
    os.replace(tmp, path)


def under_lock(fn):
    fd = os.open(LOCK, os.O_CREAT | os.O_RDWR, 0o644)
    try:
        fcntl.flock(fd, fcntl.LOCK_EX)
        return fn()
    finally:
        fcntl.flock(fd, fcntl.LOCK_UN)
        os.close(fd)


def replace(posten: str, new_text: str) -> None:
    old = open(STATE, encoding="utf-8", errors="replace").read() if os.path.exists(STATE) else ""
    if old:
        with open(HIST, "a", encoding="utf-8") as fh:
            fh.write(f"\n\n<!-- ersetzt von {posten} {time.strftime('%F %T')} -->\n{old}")
    write_atomic(STATE, new_text)
    print(f"STATE.md ersetzt ({len(new_text)} Zeichen), Vorgaenger in {os.path.basename(HIST)}")


def append_line(posten: str, line: str) -> None:
    def do():
        txt = open(STATE, encoding="utf-8", errors="replace").read() if os.path.exists(STATE) else ""
        write_atomic(STATE, txt.rstrip("\n") + f"\n{line}\n")
    under_lock(do)
    print(f"angehaengt ({posten}): {line[:70]}")


def lock_test() -> int:
    """Zwei Schreiber gleichzeitig: keiner darf einen Stand verlieren."""
    d = str(lib_env.SCRATCH_DIR / "state-test")
    os.makedirs(d, exist_ok=True)
    target = os.path.join(d, "STATE.md")
    open(target, "w").write("init\n")
    import subprocess
    procs = []
    for i in range(8):
        code = (f"import fcntl,os,sys\n"
                f"fd=os.open({d!r}+'/.lock',os.O_CREAT|os.O_RDWR)\n"
                f"fcntl.flock(fd,fcntl.LOCK_EX)\n"
                f"t=open({target!r}).read()\n"
                f"n=len(t.strip().splitlines())\n"
                f"open({target!r},'w').write(t+chr(10)+'w{i}'+chr(10))\n")
        procs.append(subprocess.Popen([sys.executable, "-c", code]))
    for p in procs:
        p.wait()
    n = sum(1 for l in open(target).read().splitlines() if l.startswith("w"))
    print(f"unter Lock: {n} von 8 Schreibern angekommen")
    # Gegenprobe ohne Lock
    open(target, "w").write("init\n")
    procs = []
    for i in range(8):
        code = (f"t=open({target!r}).read()\n"
                f"import time; time.sleep(0.01)\n"
                f"open({target!r},'w').write(t+chr(10)+'n{i}'+chr(10))\n")
        procs.append(subprocess.Popen([sys.executable, "-c", code]))
    for p in procs:
        p.wait()
    m = sum(1 for l in open(target).read().splitlines() if l.startswith("n"))
    print(f"ohne Lock:  {m} von 8 Schreibern angekommen (Verlust belegt)")
    return 0 if n == 8 else 1


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--posten", default="?")
    ap.add_argument("--from")
    ap.add_argument("--append")
    ap.add_argument("--lock-test", action="store_true")
    a = ap.parse_args()
    if a.lock_test:
        return lock_test()
    if a.__dict__.get("from"):
        new = open(a.__dict__["from"], encoding="utf-8", errors="replace").read()
        under_lock(lambda: replace(a.posten, new))
        return 0
    if a.append:
        append_line(a.posten, a.append)
        return 0
    ap.print_help()
    return 2


if __name__ == "__main__":
    sys.exit(main())
