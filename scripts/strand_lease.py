#!/usr/bin/env python3
"""strand_lease.py — Posten-Lease fuer die vier Ketten-Straenge (A191).

Ein Strang nimmt sich den obersten freien Posten und MARKIERT ihn, bevor er arbeitet.
Damit kann kein zweiter Strang denselben Posten nehmen, ohne dass irgendwo ein
zentraler Dispatcher mitzaehlen muss.

Vertrag:
  * Lease = Datei  <base>/leases/<POSTEN>.lease  (JSON: posten, strand, pid, ts, host)
  * Anlegen ist atomar (O_CREAT|O_EXCL). Der Scan+Anlegen-Lauf haelt zusaetzlich
    ein flock auf <base>/leases/.claim.lock, damit zwei Straenge nicht gleichzeitig
    denselben freien Posten sehen und der Verlierer dann am O_EXCL haengt.
  * Abgelaufen ist eine Lease, wenn (a) der Prozess nicht mehr lebt (gleicher Host)
    oder (b) ts aelter als lease_max. Abgelaufene Leases werden beim naechsten
    Scan freigegeben ("reaped") — sonst blockiert ein Absturz die Queue.
  * "Erledigt" ist ein Posten, wenn  <base>/<POSTEN>/ledger.jsonl  eine Zeile mit
    "status": "ok" enthaelt (bestehende Konvention der Kette).
  * release() loescht die Lease und schreibt eine Zeile nach <base>/leases/done.jsonl.

Kein Netz, keine GPU, keine Engine — reine Dateilogik, deshalb im Selbsttest
mit kuenstlichen Zustaenden pruefbar.

CLI:
  strand_lease.py claim   --strand s1 [--file Q] [--base B] [--lease-max S] [--json]
  strand_lease.py release --posten A123 --strand s1 [--status ok|failed] [--base B]
  strand_lease.py list    [--base B]
  strand_lease.py reap    [--base B] [--lease-max S]
  strand_lease.py status  [--file Q] [--base B]      # Uebersicht fuer Waechter

Rueckgabe claim: Postenname auf stdout, Exit 0. Nichts frei -> Exit 4 (kein Fehler).
"""
from __future__ import annotations

import argparse
import fcntl
import json
import os
import socket
import sys
import time

HOME = os.path.expanduser("~")
DEFAULT_QUEUE = os.path.join(HOME, "run", "kette_queue.txt")
DEFAULT_BASE = os.path.join(HOME, "run", "kette")
LEASE_MAX = int(os.environ.get("LEASE_MAX", "3600"))


# ----------------------------------------------------------------- Datei-Helfer
def leases_dir(base: str) -> str:
    d = os.path.join(base, "leases")
    os.makedirs(d, exist_ok=True)
    return d


class ClaimLock:
    """flock um den Scan+Anlegen-Lauf (kurz gehalten, Sekundenbruchteile)."""

    def __init__(self, base: str):
        self.path = os.path.join(leases_dir(base), ".claim.lock")

    def __enter__(self):
        self.fd = os.open(self.path, os.O_CREAT | os.O_RDWR, 0o644)
        fcntl.flock(self.fd, fcntl.LOCK_EX)
        return self

    def __exit__(self, *exc):
        fcntl.flock(self.fd, fcntl.LOCK_UN)
        os.close(self.fd)
        return False


def queue_lines(path: str) -> list[str]:
    if not os.path.exists(path):
        return []
    out = []
    with open(path, encoding="utf-8", errors="replace") as fh:
        for line in fh:
            s = line.strip()
            if not s or s.startswith("#"):
                continue
            out.append(s)
    return out


def posten_done(base: str, posten: str) -> bool:
    led = os.path.join(base, posten, "ledger.jsonl")
    if not os.path.exists(led):
        return False
    try:
        with open(led, encoding="utf-8", errors="replace") as fh:
            for line in fh:
                if '"status"' in line and '"ok"' in line:
                    return True
    except OSError:
        return False
    return False


def lease_path(base: str, posten: str) -> str:
    return os.path.join(leases_dir(base), f"{posten}.lease")


def read_lease(base: str, posten: str) -> dict | None:
    p = lease_path(base, posten)
    try:
        with open(p, encoding="utf-8") as fh:
            d = json.load(fh)
        return d if isinstance(d, dict) else None
    except (OSError, ValueError):
        return None


def pid_alive(pid: int) -> bool:
    if pid <= 0:
        return False
    try:
        os.kill(pid, 0)
    except ProcessLookupError:
        return False
    except PermissionError:
        return True          # existiert, gehoert nur jemand anderem
    return True


def lease_stale(lease: dict, lease_max: int = LEASE_MAX, now: float | None = None) -> tuple[bool, str]:
    """(stale, grund).

    Zwei Wege, wie eine Lease ablaeuft:
      * der Prozess, der sie haelt, lebt nicht mehr (nur auf demselben Host pruefbar)
      * das Alter uebersteigt lease_max — der Halter muss also alle lease_max/4 Sekunden
        einen Heartbeat schreiben (strand_lease.py heartbeat), sonst gilt er als tot.
    Der PID in der Lease ist der PID des STRANGS (nicht des Helfers, der sie anlegt) —
    sonst ist jede Lease sofort tot, weil der claim-Prozess sich beendet (Selbsttest A4).
    """
    now = time.time() if now is None else now
    try:
        ts = float(lease.get("ts", 0))
    except (TypeError, ValueError):
        return True, "ts unlesbar"
    age = now - ts
    if age > lease_max:
        return True, f"Alter {int(age)}s > {lease_max}s (kein Heartbeat)"
    if str(lease.get("host", "")) == socket.gethostname():
        try:
            pid = int(lease.get("pid", 0))
        except (TypeError, ValueError):
            return True, "pid unlesbar"
        if not pid_alive(pid):
            return True, f"Prozess {pid} tot"
    return False, ""


def heartbeat(base: str, posten: str, strand: str) -> bool:
    """Lebenszeichen setzen: ts=jetzt, Halter unveraendert. False = Lease gehoert uns nicht mehr."""
    with ClaimLock(base):
        lease = read_lease(base, posten)
        if lease is None:
            return False
        if str(lease.get("strand", "")) != strand:
            return False
        lease["ts"] = time.time()
        try:
            with open(lease_path(base, posten), "w", encoding="utf-8") as fh:
                json.dump(lease, fh)
        except OSError:
            return False
    return True


def reap(base: str, lease_max: int = LEASE_MAX, log=print) -> list[str]:
    """Abgelaufene Leases freigeben. Rueckgabe: freigegebene Posten."""
    freed = []
    d = leases_dir(base)
    for name in sorted(os.listdir(d)):
        if not name.endswith(".lease"):
            continue
        posten = name[: -len(".lease")]
        lease = read_lease(base, posten)
        if lease is None:
            # unlesbare/leere Datei: nur raeumen, wenn sie alt ist (kein Race mit O_EXCL-Schreiber)
            p = os.path.join(d, name)
            try:
                if time.time() - os.path.getmtime(p) > 60:
                    os.unlink(p)
                    freed.append(posten)
            except OSError:
                pass
            continue
        stale, why = lease_stale(lease, lease_max)
        if stale:
            try:
                os.unlink(lease_path(base, posten))
                freed.append(posten)
                log(f"lease freigegeben: {posten} (Strang {lease.get('strand','?')}, {why})")
            except OSError:
                pass
    return freed


def tries(base: str, posten: str) -> int:
    """Wie oft dieser Posten schon als Fehlschlag gebucht wurde (leases/fails.jsonl)."""
    p = os.path.join(leases_dir(base), "fails.jsonl")
    n = 0
    if not os.path.exists(p):
        return 0
    try:
        with open(p, encoding="utf-8", errors="replace") as fh:
            for line in fh:
                if f'"{posten}"' in line:
                    n += 1
    except OSError:
        return 0
    return n


def claim(queue: str, strand: str, base: str, lease_max: int = LEASE_MAX, log=print,
          pid: int | None = None, max_try: int | None = None) -> str | None:
    """Obersten freien Posten nehmen. None = nichts frei (kein Fehler).

    pid = PID des Strangs, der die Lease haelt (NICHT der dieses Helfers).
    max_try = Posten, die schon so oft gescheitert sind, werden uebersprungen.
    """
    holder = os.getppid() if pid is None else pid
    # Ohne --pid ist der Halter der AUFRUFER (getppid), nicht dieser Helfer: der Helfer beendet sich
    # sofort, seine PID waere beim naechsten Scan tot und die Lease wuerde freigegeben (Doppelarbeit).
    # A201: der Selbsttest A3 traf genau das unter Last (2 Gewinner, weil der erste Gewinner-Prozess
    # schon beendet war) — im Strangbetrieb wird --pid $BASHPID uebergeben, hier ist getppid richtig.
    with ClaimLock(base):
        reap(base, lease_max, log)
        for posten in queue_lines(queue):
            if posten_done(base, posten):
                continue
            if max_try is not None and tries(base, posten) >= max_try:
                continue                     # aufgegeben, bleibt fuer den Menschen in der Queue
            lease = read_lease(base, posten)
            if lease is not None:
                continue                     # gehoert einem anderen Strang
            rec = {"posten": posten, "strand": strand, "pid": holder,
                   "ts": time.time(), "host": socket.gethostname()}
            p = lease_path(base, posten)
            try:
                fd = os.open(p, os.O_CREAT | os.O_EXCL | os.O_WRONLY, 0o644)
            except FileExistsError:
                continue                     # Sekundenbruchteil-Race: naechster Posten
            with os.fdopen(fd, "w", encoding="utf-8") as fh:
                json.dump(rec, fh)
            return posten
    return None


def release(posten: str, strand: str, base: str, status: str = "", log=print) -> bool:
    p = lease_path(base, posten)
    lease = read_lease(base, posten) or {}
    ok = False
    try:
        os.unlink(p)
        ok = True
    except FileNotFoundError:
        ok = True
    except OSError:
        ok = False
    try:
        with open(os.path.join(leases_dir(base), "done.jsonl"), "a", encoding="utf-8") as fh:
            fh.write(json.dumps({"ts": time.time(), "posten": posten, "strand": strand,
                                 "lease_strand": lease.get("strand", "?"),
                                 "status": status, "released": ok}) + "\n")
    except OSError:
        pass
    return ok


def status(queue: str, base: str) -> dict:
    lines = queue_lines(queue)
    rows = {"queue": len(lines), "done": 0, "leased": 0, "free": 0, "offen": []}
    for posten in lines:
        if posten_done(base, posten):
            rows["done"] += 1
            continue
        lease = read_lease(base, posten)
        if lease is not None and not lease_stale(lease)[0]:
            rows["leased"] += 1
            rows["offen"].append(f"{posten}:{lease.get('strand','?')}")
        else:
            rows["free"] += 1
            rows["offen"].append(f"{posten}:frei")
    return rows


def main() -> int:
    ap = argparse.ArgumentParser(description="Posten-Lease fuer Ketten-Straenge")
    ap.add_argument("cmd", choices=["claim", "release", "list", "reap", "status", "heartbeat"])
    ap.add_argument("--strand", default=os.environ.get("STRAND", "s?"))
    ap.add_argument("--pid", type=int, default=None, help="PID des Strangs (Halter der Lease)")
    ap.add_argument("--posten")
    ap.add_argument("--status", default="")
    ap.add_argument("--file", default=os.environ.get("QUEUE_FILE", DEFAULT_QUEUE))
    ap.add_argument("--base", default=os.environ.get("STRAND_BASE", DEFAULT_BASE))
    ap.add_argument("--lease-max", type=int, default=LEASE_MAX)
    ap.add_argument("--max-try", type=int, default=None)
    a = ap.parse_args()

    def log(msg):
        print(f"{time.strftime('%F %T')} [lease] {msg}", file=sys.stderr)

    if a.cmd == "claim":
        p = claim(a.file, a.strand, a.base, a.lease_max, log, pid=a.pid, max_try=a.max_try)
        if p is None:
            print("", end="")
            return 4
        print(p)
        return 0
    if a.cmd == "heartbeat":
        if not a.posten:
            print("--posten fehlt", file=sys.stderr)
            return 2
        return 0 if heartbeat(a.base, a.posten, a.strand) else 1
    if a.cmd == "release":
        if not a.posten:
            print("--posten fehlt", file=sys.stderr)
            return 2
        return 0 if release(a.posten, a.strand, a.base, a.status, log) else 1
    if a.cmd == "reap":
        freed = reap(a.base, a.lease_max, log)
        print("\n".join(freed))
        return 0
    if a.cmd == "list":
        d = leases_dir(a.base)
        for name in sorted(os.listdir(d)):
            if name.endswith(".lease"):
                l = read_lease(a.base, name[: -len(".lease")]) or {}
                stale, why = lease_stale(l, a.lease_max)
                print(f"{name[:-6]:10s} strand={l.get('strand','?'):3s} pid={l.get('pid','?'):>7} "
                      f"alter={int(time.time()-float(l.get('ts',0))):5d}s {'ABGELAUFEN' if stale else 'aktiv'} {why}")
        return 0
    if a.cmd == "status":
        st = status(a.file, a.base)
        print(f"queue={st['queue']} done={st['done']} leased={st['leased']} frei={st['free']}")
        if st["offen"]:
            print(" ".join(st["offen"]))
        return 0
    return 2


if __name__ == "__main__":
    sys.exit(main())
