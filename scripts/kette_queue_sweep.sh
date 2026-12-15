#!/usr/bin/env bash
# kette_queue_sweep.sh — entfernt erledigte Posten (Ledger-Status ok*) aus $CHAIN_RUN_DIR/kette_queue.txt.
#
# Warum: kette_strands.sh raeumt die Queue nur EINMAL am Ende eines Laufs auf. Laeuft ein Lauf
# ueber Tage, sammeln sich abgeschlossene Zeilen an und belegen den Deckel (QUEUE_MAX=30), sodass
# Folgeposten nicht mehr eingereiht werden ("Queue hat 30 Zeilen (Deckel 30), Axxx reiht nichts ein").
# Deshalb: periodischer Sweep, ohne den Lauf anzufassen.
#
# Nur ok*-Ledger zaehlen — NICHT "Bericht >3 KB" (ein laufender Posten schreibt waehrend der Arbeit
# eine grosse .md; so wurde A304 fast aus der Queue geworfen).
# Atomar und unter dem Claim-Lock, damit kein Strang mitten im Claim eine halbe Datei liest.
# Idempotent: ohne erledigte Zeilen aendert sich nichts (kein Schreiben).
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib_env.sh"
set -u
QUEUE="${QUEUE_FILE:-$CHAIN_RUN_DIR/kette_queue.txt}"
BASE="${STRAND_BASE:-$CHAIN_RUN_DIR/kette}"
exec python3 - "$QUEUE" "$BASE" <<'PY'
import fcntl, os, re, sys
q, base = sys.argv[1], sys.argv[2]
lock = os.path.join(base, "leases", ".claim.lock")
os.makedirs(os.path.dirname(lock), exist_ok=True)
with open(lock, "a+") as lk:
    fcntl.flock(lk, fcntl.LOCK_EX)
    keep, done = [], []
    for line in open(q, encoding="utf-8", errors="replace"):
        s = line.strip()
        if not s:
            continue
        led = os.path.join(base, s, "ledger.jsonl")
        ok = os.path.exists(led) and any(
            re.search(r'"status": *"ok', l) for l in open(led, encoding="utf-8", errors="replace"))
        (done if ok else keep).append(s)
    if done:
        open(q + ".tmp", "w", encoding="utf-8").writelines(x + "\n" for x in keep)
        os.replace(q + ".tmp", q)
print(f"queue_sweep: {len(done)} erledigt entfernt, {len(keep)} offen"
      + (f" — {' '.join(done)}" if done else ""))
PY
