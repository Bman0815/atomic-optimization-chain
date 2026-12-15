#!/usr/bin/env python3
"""strand_selftest.py — die Strang-Logik durchspielen, BEVOR sie scharf laeuft (A191).

Der Fehler, den das verhindert (23.11.): der Ticker hielt den Produktions-Serve fuer
"box busy" und wartete 5 h auf eine freie Box, die er selbst nie freigab. Ein Trockenlauf
haette das gefunden. Dieselbe Klasse Fehler gibt es bei Straenge: Lease-Kollision, toter
Strang, Sperre belegt, zwei Straenge wollen denselben Posten, Alarm, der nicht stoppt.

Getestet werden:
  A  Lease: claim, Kollision, Gleichzeitigkeit, toter Prozess, abgelaufene Lease,
     lebende Lease (kein Diebstahl), erledigter Posten, Reihenfolge, leere Queue, release
  B  Box-Sperre gegen die echte Box: gehalten -> 3, frei -> 0 und Datei geleert
  C  Fahrer mit Test-Worker: 2 Straenge x 6 Posten ohne Doppelarbeit,
     Wanduhr gegen 1 Strang, Alarm nach 3 Laeufen ohne Aktion, Stopp-Flag wirkt
  D  STATE.md-Schreiber: 8 Schreiber unter Lock = 8 angekommen

Aufruf:  strand_selftest.py [-v] [--no-box]
Rueckgabe 1, wenn ein Fall falsch entschieden wird.
"""
from __future__ import annotations

import argparse
import json
import os
import shutil
import subprocess
import sys
import tempfile
import time

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import strand_lease as L  # noqa: E402

PY = sys.executable
RESULTS: list[tuple[str, bool, str]] = []


def case(name: str, ok: bool, detail: str = "", verbose_only: bool = False) -> bool:
    RESULTS.append((name, ok, detail))
    print(f"{'OK  ' if ok else 'FAIL'}  {name}" + (f" — {detail}" if detail else ""))
    return ok


def make_base(tmp: str) -> str:
    base = os.path.join(tmp, "kette")
    os.makedirs(os.path.join(base, "leases"), exist_ok=True)
    return base


def write_queue(path: str, posten: list[str]) -> None:
    with open(path, "w") as fh:
        fh.write("# Testqueue\n" + "\n".join(posten) + "\n")


def mark_done(base: str, posten: str) -> None:
    d = os.path.join(base, posten)
    os.makedirs(d, exist_ok=True)
    with open(os.path.join(d, "ledger.jsonl"), "w") as fh:
        fh.write(json.dumps({"posten": posten, "status": "ok"}) + "\n")


# ------------------------------------------------------------------ A: Lease
def test_lease(tmp: str) -> None:
    q = os.path.join(tmp, "q.txt")
    base = make_base(tmp)
    write_queue(q, ["A1", "A2", "A3"])
    quiet = lambda *a, **k: None  # noqa: E731

    p = L.claim(q, "s1", base, log=quiet)
    case("A1 claim nimmt den obersten Posten", p == "A1", f"bekam {p}")

    p2 = L.claim(q, "s2", base, log=quiet)
    case("A2 zweiter Strang bekommt NICHT denselben Posten", p2 == "A2", f"s1={p} s2={p2}")

    # A3: Gleichzeitigkeit — vier Prozesse, ein freier Posten
    write_queue(q, ["B1"])
    procs = [subprocess.Popen([PY, os.path.join(HERE, "strand_lease.py"), "claim",
                               "--strand", f"s{i}", "--file", q, "--base", base],
                              stdout=subprocess.PIPE, text=True) for i in range(1, 5)]
    outs = [pr.communicate()[0].strip() for pr in procs]
    winners = [o for o in outs if o == "B1"]
    case("A3 4 gleichzeitige claims auf 1 Posten -> genau 1 Gewinner", len(winners) == 1,
         f"Gewinner={len(winners)} von 4")

    # A4: toter Prozess -> Lease wird freigegeben
    write_queue(q, ["C1", "C2"])
    lp = L.lease_path(base, "C1")
    dead = subprocess.Popen([PY, "-c", "pass"])
    dead.wait()
    json.dump({"posten": "C1", "strand": "s9", "pid": dead.pid, "ts": time.time(),
               "host": os.uname().nodename}, open(lp, "w"))
    p = L.claim(q, "s1", base, log=quiet)
    case("A4 Lease eines toten Prozesses wird freigegeben", p == "C1", f"bekam {p}")

    # A5: abgelaufene Lease (Alter)
    write_queue(q, ["D1"])
    json.dump({"posten": "D1", "strand": "s9", "pid": os.getpid(), "ts": time.time() - 9999,
               "host": os.uname().nodename}, open(L.lease_path(base, "D1"), "w"))
    p = L.claim(q, "s1", base, lease_max=3600, log=quiet)
    case("A5 abgelaufene Lease (Alter) wird freigegeben", p == "D1", f"bekam {p}")

    # A6: lebende, junge Lease wird NICHT gestohlen
    write_queue(q, ["E1", "E2"])
    json.dump({"posten": "E1", "strand": "s9", "pid": os.getpid(), "ts": time.time(),
               "host": os.uname().nodename}, open(L.lease_path(base, "E1"), "w"))
    p = L.claim(q, "s1", base, log=quiet)
    case("A6 lebende Lease wird nicht gestohlen", p == "E2", f"bekam {p} (E1 ist fremd)")

    # A7: erledigter Posten wird uebersprungen
    write_queue(q, ["F1", "F2"])
    mark_done(base, "F1")
    p = L.claim(q, "s1", base, log=quiet)
    case("A7 Posten mit ledger ok wird uebersprungen", p == "F2", f"bekam {p}")

    # A8: Reihenfolge — erster freier von oben
    write_queue(q, ["G1", "G2", "G3"])
    mark_done(base, "G1")
    json.dump({"posten": "G2", "strand": "s9", "pid": os.getpid(), "ts": time.time(),
               "host": os.uname().nodename}, open(L.lease_path(base, "G2"), "w"))
    p = L.claim(q, "s1", base, log=quiet)
    case("A8 Reihenfolge: G1 erledigt, G2 fremd -> G3", p == "G3", f"bekam {p}")

    # A9: leere Queue -> None (kein Warten, kein Deadlock)
    write_queue(q, [])
    t0 = time.time()
    p = L.claim(q, "s1", base, log=quiet)
    dt = time.time() - t0
    case("A9 leere Queue -> kein Posten, Rueckkehr < 2 s", p is None and dt < 2,
         f"p={p} nach {dt*1000:.0f} ms")

    # A10: release -> wieder frei
    write_queue(q, ["H1"])
    p = L.claim(q, "s1", base, log=quiet)
    L.release(p, "s1", base, "ok", log=quiet)
    p2 = L.claim(q, "s2", base, log=quiet)
    case("A10 release gibt den Posten fuer den naechsten frei", p == "H1" and p2 == "H1",
         f"{p} -> {p2}")


# ------------------------------------------------------------------ B: Box-Sperre
def test_boxlock(verbose: bool) -> None:
    bl = os.path.join(HERE, "boxlock.sh")
    t0 = time.time()
    r = subprocess.run(["bash", bl, "--posten", "ST-A", "--", "sleep 8"], capture_output=True, text=True)
    ok_a = r.returncode == 0
    # waehrend A haelt, B mit 1 s Wartezeit
    pa = subprocess.Popen(["bash", bl, "--posten", "ST-A", "--", "sleep 8"],
                          stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
    time.sleep(2)
    rb = subprocess.run(["bash", bl, "--wait", "1", "--posten", "ST-B", "--", "true"],
                        capture_output=True, text=True)
    pa.communicate()
    case("B1 Sperre frei -> Befehl laeuft (rc 0)", ok_a, f"rc={r.returncode} in {time.time()-t0:.1f}s")
    case("B2 Sperre belegt -> rc 3 statt Warten", rb.returncode == 3, f"rc={rb.returncode}")
    st = subprocess.run(["bash", bl, "--status"], capture_output=True, text=True).stdout.strip().replace("\n", " · ")
    case("B3 Sperre danach leer (kein 'fremder Lock' fuer mi_preflight)", st.startswith(("frei", "free")), st)

    # B4 (A201): --wait 0 reiht sich ein, statt abzubrechen (Nutzer: "koennen ja warten")
    pa = subprocess.Popen(["bash", bl, "--posten", "ST-A201-HALT", "--", "sleep 8"],
                          stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
    time.sleep(2)
    t0 = time.time()
    rq = subprocess.run(["bash", bl, "--wait", "0", "--posten", "ST-A201-WARTE", "--", "true"],
                        capture_output=True, text=True)
    dt = time.time() - t0
    pa.communicate()
    case("B4 --wait 0 wartet (kein Abbruch) und laeuft dann (rc 0)",
         rq.returncode == 0 and dt > 3, f"rc={rq.returncode} nach {dt:.1f}s")


# ------------------------------------------------------------------ C: Fahrer
FAKE_OK = r"""#!/bin/bash
# Test-Worker: tut so, als haette er einen Posten erledigt
p="$1"; o="$2"
mkdir -p "$o/$p"
sleep "${FAKE_SLEEP:-1}"
echo '{"posten": "'"$p"'", "status": "ok"}' > "$o/ledger.jsonl"
echo "Bericht fuer $p" > "$o/$p/w1.md"
"""

FAKE_BAD = r"""#!/bin/bash
# Test-Worker, der nie etwas abliefert (Alarm-Zweig)
p="$1"; o="$2"
mkdir -p "$o"
sleep "${FAKE_SLEEP_BAD:-0.6}"
exit 1
"""


def run_driver(tmp: str, n_strands: int, posten: list[str], worker: str,
               extra_env: dict | None = None) -> tuple[float, str, str]:
    d = tempfile.mkdtemp(dir=tmp)
    q = os.path.join(d, "q.txt")
    base = os.path.join(d, "kette")
    os.makedirs(base, exist_ok=True)
    write_queue(q, posten)
    env = dict(os.environ)
    env.update({"QUEUE_FILE": q, "STRAND_BASE": base, "LOG": os.path.join(d, "strands.log"),
                "LOCK": os.path.join(d, "driver.lock"), "WORKER": worker,
                "WATCH_SLEEP": "1", "MAX_TRY": "2"})
    env.update(extra_env or {})
    t0 = time.time()
    r = subprocess.run(["bash", os.path.join(HERE, "kette_strands.sh"),
                        "--strands", str(n_strands), "--queue", q, "--base", base,
                        "--worker", worker],
                       capture_output=True, text=True, env=env, timeout=300)
    dt = time.time() - t0
    return dt, base, r.stdout + r.stderr


def test_driver(tmp: str) -> None:
    fw = os.path.join(tmp, "fake_ok.sh")
    open(fw, "w").write(FAKE_OK)
    fb = os.path.join(tmp, "fake_bad.sh")
    open(fb, "w").write(FAKE_BAD)
    posten = [f"T{i}" for i in range(1, 7)]
    worker = f"bash {fw} {{POSTEN}} {{OUT}}"

    dt1, base1, out1 = run_driver(tmp, 1, posten, worker, {"FAKE_SLEEP": "3"})
    dt2, base2, out2 = run_driver(tmp, 2, posten, worker, {"FAKE_SLEEP": "3"})

    # jeder Posten genau einmal?
    def done_counts(base: str) -> dict:
        p = os.path.join(base, "leases", "done.jsonl")
        cnt: dict[str, int] = {}
        if os.path.exists(p):
            for line in open(p):
                try:
                    d = json.loads(line)
                except ValueError:
                    continue
                if d.get("status") == "ok":
                    cnt[d["posten"]] = cnt.get(d["posten"], 0) + 1
        return cnt

    c1, c2 = done_counts(base1), done_counts(base2)
    doppelt = [k for k, v in c2.items() if v > 1]
    alle = sorted(c2) == sorted(posten)
    case("C1 2 Straenge x 6 Posten: jeder genau einmal erledigt",
         alle and not doppelt, f"erledigt={len(c2)}/6 doppelt={doppelt or 'keine'}")
    case("C2 Wanduhr: 2 Straenge schneller als 1 Strang (6 Posten x 3 s)",
         dt2 < dt1 * 0.85, f"1 Strang {dt1:.1f}s · 2 Straenge {dt2:.1f}s (-{(1-dt2/dt1)*100:.0f} %)")

    # Alarm: 3 Laeufe ohne Aktion -> ALARM.txt + Stopp
    worker_bad = f"bash {fb} {{POSTEN}} {{OUT}}"
    dt3, base3, out3 = run_driver(tmp, 1, [f"F{i}" for i in range(1, 9)], worker_bad,
                                  {"NOACTION_MAX": "3", "MAX_TRY": "1"})
    alarm = os.path.join(base3, "ALARM.txt")
    has = os.path.exists(alarm) and "ohne Ergebnis" in open(alarm).read()
    case("C3 3 Laeufe ohne Ergebnis -> ALARM geschrieben", has,
         (open(alarm).read().strip()[:70] if os.path.exists(alarm) else "kein ALARM.txt"))
    # Beweis, dass der Alarm wirklich stoppt: 8 Posten in der Queue, aber nicht alle gefahren
    runs = os.path.join(base3, "strands.runs")
    n_runs = sum(1 for _ in open(runs)) if os.path.exists(runs) else 0
    case("C4 Stopp-Flag wirkt (nicht blind weitergearbeitet)", n_runs < 8,
         f"{n_runs} von 8 Posten gefahren, dann gestoppt")


# ------------------------------------------------------------------ E: kette_batch --strands (A201)
def test_batch(tmp: str) -> None:
    nb = os.path.join(HERE, "kette_batch.sh")
    q = os.path.join(tmp, "qb.txt")
    base = os.path.join(tmp, "kb")
    write_queue(q, ["K1", "K2", "K3", "K4"])
    env = {k: v for k, v in os.environ.items() if k not in ("STRANDS", "WORKER", "LOCK", "LOG")}

    r = subprocess.run(["bash", nb, "--file", q, "--plan"], capture_output=True, text=True, env=env)
    case("E1 kette_batch --plan: Default 12 Straenge (A201)", "--strands 12" in r.stdout,
         r.stdout.strip().splitlines()[0] if r.stdout.strip() else "keine Ausgabe")

    r = subprocess.run(["bash", nb, "--file", q, "--plan", "--serial"], capture_output=True, text=True, env=env)
    case("E2 --serial erzwingt den alten Weg", "serielle Schleife" in r.stdout,
         r.stdout.strip().splitlines()[0] if r.stdout.strip() else "keine Ausgabe")

    fw = os.path.join(tmp, "fake_ok.sh")
    open(fw, "w").write(FAKE_OK)
    worker = f"bash {fw} {{POSTEN}} {{OUT}}"
    env2 = dict(env)
    env2.update({"WORKER": worker, "LOCK": os.path.join(tmp, "k.lock"),
                 "LOG": os.path.join(tmp, "k.log")})
    # E3: Delegation — 2 Straenge ueber kette_batch, 4 Posten, jeder genau einmal
    r = subprocess.run(["bash", nb, "--file", q, "--base", base, "--strands", "2"],
                       capture_output=True, text=True, env=env2, timeout=300)
    import json as _json
    done = []
    p = os.path.join(base, "leases", "done.jsonl")
    if os.path.exists(p):
        done = [_json.loads(l)["posten"] for l in open(p) if '"ok"' in l]
    case("E3 kette_batch --strands 2 delegiert an die Straenge, jeder Posten einmal",
         r.returncode == 0 and sorted(done) == ["K1", "K2", "K3", "K4"],
         f"rc={r.returncode} erledigt={sorted(done)}")

    # E4: zwei Instanzen gleichzeitig -> die zweite bekommt rc 3, keine Doppelarbeit
    write_queue(q, ["L1", "L2", "L3", "L4"])
    p1 = subprocess.Popen(["bash", nb, "--file", q, "--base", base, "--strands", "2"],
                          stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, env=env2)
    time.sleep(1.0)
    r2 = subprocess.run(["bash", nb, "--file", q, "--base", base, "--strands", "2"],
                        capture_output=True, text=True, env=env2, timeout=300)
    p1.communicate(timeout=300)
    case("E4 zwei Straenge-Instanzen gleichzeitig: die zweite startet nicht (rc 3)",
         r2.returncode == 3, f"rc={r2.returncode}")


# ------------------------------------------------------------------ D: STATE-Lock
def test_state() -> None:
    r = subprocess.run([PY, os.path.join(HERE, "state_write.py"), "--lock-test"],
                       capture_output=True, text=True)
    ok = r.returncode == 0 and "8 von 8" in r.stdout
    case("D1 STATE.md: 8 gleichzeitige Schreiber, keiner verloren", ok,
         r.stdout.strip().replace("\n", " · ")[:110])


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("-v", "--verbose", action="store_true")
    ap.add_argument("--no-box", action="store_true", help="Box-Faelle ueberspringen")
    a = ap.parse_args()

    tmp = tempfile.mkdtemp(prefix="strand-selftest-")
    try:
        print("== A: Lease")
        test_lease(tmp)
        if not a.no_box:
            print("\n== B: Box-Sperre (echte Box, nur sleep/true — keine GPU)")
            test_boxlock(a.verbose)
        print("\n== C: Fahrer mit Test-Worker")
        test_driver(tmp)
        print("\n== E: kette_batch --strands (A201)")
        test_batch(tmp)
        print("\n== D: STATE.md-Schreiber")
        test_state()
    finally:
        shutil.rmtree(tmp, ignore_errors=True)

    fails = [r for r in RESULTS if not r[1]]
    print(f"\n{len(RESULTS)-len(fails)}/{len(RESULTS)} Faelle bestanden"
          + ("" if not fails else " — FEHLER: " + ", ".join(f[0] for f in fails)))
    return 0 if not fails else 1


if __name__ == "__main__":
    sys.exit(main())
