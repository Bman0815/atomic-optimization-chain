#!/bin/bash
# kette_strands.sh — N Ketten-Straenge parallel, Messen bleibt seriell (A191).
#
# Jeder Strang ist eine eigene Schleife: Posten leasen -> pipeline.sh (oder einen
# Test-Worker) fahren -> Lease freigeben -> naechster Posten. Die Straenge denken und
# schreiben parallel; gebaut/gemessen wird nur unter der Box-Sperre (boxlock.sh,
# /tmp/box.lock), Adoption bleibt beim Mess-Posten seriell.
#
# Aufruf:
#   kette_strands.sh                        # 2 Straenge (Stufe 1), $CHAIN_RUN_DIR/kette_queue.txt
#   kette_strands.sh --strands 4            # Stufe 2, erst nach 3 Tagen ohne Kollision
#   kette_strands.sh --dry-run              # Plan zeigen, nichts starten
#   kette_strands.sh --worker 'bash $CHAIN_SCRIPTS_DIR/demo_worker.sh {POSTEN} {OUT}'   # Selbsttest
#
# Umgebung:
#   LEASE_MAX=3600     Lease ohne Lebenszeichen gilt nach S so als abgelaufen
#   STALL_MIN=120      Strang ohne Log-Wachstum seit S Minuten -> ALARM (nicht killen)
#   NOACTION_MAX=3     S Laeufe ohne Ergebnis bei offener Queue -> ALARM + Stopp
#   MAX_TRY=2          Wie oft ein Posten nach Fehlschlag wieder versucht wird
#   STRAND_BASE=$CHAIN_RUN_DIR/kette
#   QUEUE_FILE=$CHAIN_RUN_DIR/kette_queue.txt
#
# Rueckgabe: 0 = Queue leer/abgearbeitet, 1 = ALARM (Grund im Log), 3 = andere Instanz laeuft.
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib_env.sh"
set -u

HERE="$(cd "$(dirname "$0")" && pwd)"
LEASE_PY="$HERE/strand_lease.py"
PIPELINE="${PIPELINE:-$HERE/pipeline.sh}"
NSTRANDS="${NSTRANDS:-2}"
QUEUE_FILE="${QUEUE_FILE:-$CHAIN_RUN_DIR/kette_queue.txt}"
STRAND_BASE="${STRAND_BASE:-$CHAIN_RUN_DIR/kette}"
SYS="${SYS:-SYSTEMPROMPT-KERNEL.md}"
TASKS="${TASKS:-$CHAIN_TASKS_DIR}"
ENGINE="${ENGINE:-cloud}"
LEASE_MAX="${LEASE_MAX:-3600}"
STALL_MIN="${STALL_MIN:-120}"
NOACTION_MAX="${NOACTION_MAX:-3}"
MAX_TRY="${MAX_TRY:-3}"          # Nutzer 06.12.: ein Fehlschlag ist kein Ergebnis — dreimal
WATCH_SLEEP="${WATCH_SLEEP:-60}"
HARD_MAX="${HARD_MAX:-14400}"
WORKER="${WORKER:-}"
DRY=0
LOG="${LOG:-$STRAND_BASE/strands.log}"
LOCK="${LOCK:-/tmp/kette-strands.lock}"

while [ $# -gt 0 ]; do
  case "$1" in
    --strands) NSTRANDS="$2"; shift 2 ;;
    --queue)   QUEUE_FILE="$2"; shift 2 ;;
    --base)    STRAND_BASE="$2"; shift 2 ;;
    --worker)  WORKER="$2"; shift 2 ;;
    --dry-run) DRY=1; shift ;;
    -h|--help) sed -n '2,30p' "$0"; exit 0 ;;
    *) echo "unbekannt: $1" >&2; exit 2 ;;
  esac
done

mkdir -p "$STRAND_BASE"
: >> "$STRAND_BASE/strands.runs"
log() { echo "$(date '+%F %T') [strands] $*" | tee -a "$LOG"; }
alarm() { log "ALARM: $*"; printf '%s %s\n' "$(date '+%F %T')" "$*" >> "$STRAND_BASE/ALARM.txt"; }

# Nutzer 07.12.: "aus diesen ergeben sich wieder neue versuche" — ein gelungener Posten nennt in
# seiner FOLGE-Zeile oft schon den naechsten. Der wird automatisch eingereiht, aber:
#   - nur wenn $CHAIN_TASKS_DIR/<ID>.md existiert (kein Fantasieposten),
#   - nie doppelt (Queue und fertige Berichte werden geprueft),
#   - gedeckelt (FOLGE_MAX_QUEUE, Default 30 Zeilen), damit die Kette nicht davonlaeuft,
#   - hoechstens 5 je Posten, und nur aus FOLGE-Zeilen (nicht aus dem ganzen Bericht).
enqueue_folge() {
  local posten="$1" out="$2" rep n added=0 id
  rep=$(find "$out" -mindepth 1 -maxdepth 1 -name '*.md' ! -name 'ctx-*' -size +3k 2>/dev/null | head -1)
  [ -n "$rep" ] || { log "folge: $posten ohne Bericht, nichts eingereiht"; return 0; }
  n=$(wc -l < "$QUEUE_FILE" 2>/dev/null || echo 0)
  if [ "$n" -ge "${FOLGE_MAX_QUEUE:-30}" ]; then
    log "folge: Queue hat $n Zeilen (Deckel ${FOLGE_MAX_QUEUE:-30}), $posten reiht nichts ein"
    return 0
  fi
  for id in $(grep -iE '^[[:space:]]*FOLGE' "$rep" 2>/dev/null | grep -oE '\bA[0-9]{3}\b' | sort -u | head -5); do
    [ -f "$TASKS/$id.md" ] || { log "folge: $posten nennt $id — keine Auftragsdatei, ignoriert"; continue; }
    if grep -qx "$id" "$QUEUE_FILE" 2>/dev/null; then continue; fi
    if [ -s "$STRAND_BASE/$id/w1.md" ]; then continue; fi
    echo "$id" >> "$QUEUE_FILE"
    added=$((added+1)); log "folge: $posten -> $id eingereiht"
  done
  [ "$added" = 0 ] && log "folge: $posten nennt keinen offenen neuen Posten"
  return 0
}

[ -f "$QUEUE_FILE" ] || { log "Queue fehlt: $QUEUE_FILE"; exit 1; }

# Eine Instanz. Zwei Treiberstraenge auf derselben Queue sind genau der Fehler, den A191 verhindert.
exec 9>"$LOCK"
if ! flock -n 9; then log "andere Strang-Instanz laeuft ($LOCK) — nichts tun"; exit 3; fi

if [ "$DRY" = "1" ]; then
  log "PLAN: $NSTRANDS Straenge, Queue $QUEUE_FILE, Basis $STRAND_BASE"
  python3 "$LEASE_PY" status --file "$QUEUE_FILE" --base "$STRAND_BASE" | sed 's/^/  /'
  log "Worker: ${WORKER:-$PIPELINE (Pipeline, Engine $ENGINE)}"
  log "Sperren: Lease=$STRAND_BASE/leases (flock .claim.lock), Bau/Mess=$CHAIN_BOXLOCK_FILE (boxlock.sh), STATE=$CHAIN_DOCS_DIR/.STATE.lock"
  exit 0
fi

# ---- ein Posten, ein Strang ------------------------------------------------------
# rueckgabe: 0 ok, 1 ok_ohne_ledger, 2 Fehlschlag ohne Bericht
run_posten() {   # $1=posten $2=strang
  local posten="$1" strand="$2" out="$STRAND_BASE/$posten" t0 dt st rep anlauf rc
  mkdir -p "$out"

  # BERICHTS-GUARD (07.12. Aufsicht): Posten mit Ledger-Status ok* oder mit fertigem
  # Bericht sind erledigt und duerfen NICHT erneut laufen. Vorher liefen sie endlos:
  # A213/A214 rund 10 h im 10-Minuten-Takt, A242 viermal (11:47, 13:09, 13:24, 13:36),
  # weil der Status "ok_ohne_artefakt" nie als ok galt — und jeder Lauf den fertigen
  # Bericht mit dem "unfertig"-Stub ueberschrieb.
  if erledigt_ohne_ledger "$posten"; then
    rep=$(find "$out" -maxdepth 1 -name '*.md' ! -name 'ctx-*' -size +3k 2>/dev/null | head -1)
    queue_drop "$posten"
    log "$strand $posten erledigt (status $(letzter_status "$posten")) — aus der Queue genommen, kein neuer Lauf"
    echo "$(date '+%F %T') $posten dequeued status=$(letzter_status "$posten") $rep" >> "$STRAND_BASE/BEFUNDE-ledger-luecke.txt"
    return 1
  fi

  t0=$(date +%s)
  log "$strand uebernimmt $posten"
  for anlauf in 1 2; do
    if [ -n "$WORKER" ]; then
      # Test-Worker: {POSTEN} und {OUT} ersetzen, wie ein echter Posten aufgerufen
      local cmd="${WORKER//\{POSTEN\}/$posten}"; cmd="${cmd//\{OUT\}/$out}"
      timeout "$HARD_MAX" bash -c "$cmd" >> "$out/driver.log" 2>&1
    else
      PIPELINE_LOCK="/tmp/pl-$posten-$strand.lock" MI_POSTEN="$posten" MI_STRAND="$strand" timeout "$HARD_MAX" "$PIPELINE" \
        --sys "$SYS" --out "$STRAND_BASE" "$posten" \
        >> "$out/driver.log" 2>&1
    fi
    rc=$?
    dt=$(( $(date +%s) - t0 ))
    st=$(tail -1 "$out/ledger.jsonl" 2>/dev/null | sed -n 's/.*"status": *"\([a-z_0-9]*\)".*/\1/p')
    case "$st" in ok*) break ;; esac      # ok_ohne_artefakt ist ein Ergebnis, kein Fehlschlag
    # A201: das Gateway laesst sporadisch 1-2 von 16 Sitzungen beim session.create fallen —
    # gemessen 05.12. in vier Laeufen (2/16, 2/16, 1/16, 1/16), unabhaengig von 2/3/10 s
    # Startversatz und ohne Muster im Index. Der Versatz ist also NICHT der Hebel; ein zweiter
    # Anlauf in derselben Straeng-Schleife ist es (Kosten: 20 s, kein Postenverlust).
    if [ "$anlauf" = "1" ] && tail -c 4000 "$out/driver.log" 2>/dev/null | tr -d '\n\r' | grep -qs 'did not answer session.create'; then
      log "$strand $posten: session.create verweigert (Anlauf 1) — neuer Anlauf in 20 s"
      sleep 20
      continue
    fi
    break
  done
  case "$st" in ok*)
    # ok_ohne_artefakt = erledigt: Bericht ist das Ergebnis (07.12.)
    log "$strand $posten ok ${dt}s"
    rm -f "$TASKS/$posten.retry.md" 2>/dev/null || true   # gelungen: Hinweis weg
    enqueue_folge "$posten" "$out" || true
    return 0
  esac
  # Bericht ohne Ledger zaehlt als Arbeit (Signal/Timeout), aber nur ein echter Worker-Text
  rep=""; [ "$dt" -ge 60 ] && rep=$(find "$out" -mindepth 1 -maxdepth 1 -name '*.md' ! -name 'ctx-*' -size +3k 2>/dev/null | head -1)
  if [ -n "$rep" ] && ! grep -qs 'Bericht (unfertig)' "$rep"; then
    log "$strand $posten ok_ohne_ledger ${dt}s ($st) — $(basename "$rep")"
    echo "$(date '+%F %T') $posten ok_ohne_ledger $st $rep" >> "$STRAND_BASE/BEFUNDE-ledger-luecke.txt"
    return 1
  fi
  log "$strand $posten NICHT ok ${dt}s status=$st rc=$rc"
  echo "{\"ts\": $(date +%s), \"posten\": \"$posten\", \"strand\": \"$strand\", \"status\": \"${st:-kein_ledger}\", \"rc\": $rc}" \
    >> "$STRAND_BASE/leases/fails.jsonl"
  # Nutzer 06.12.: der naechste Versuch bekommt den Grund mit auf den Weg — und den Auftrag,
  # es ANDERS zu versuchen, nicht noch einmal gleich.
  local n_try; n_try=$(( $(tries_of "$posten") ))
  {
    if [ "$n_try" -ge "$MAX_TRY" ]; then
      echo "## WIEDERHOLUNG — Fehlschlag $n_try von $MAX_TRY: das ist der LETZTE Anlauf"
    else
      echo "## WIEDERHOLUNG — Fehlschlag $n_try von $MAX_TRY; dies ist Anlauf $((n_try + 1))"
    fi
    echo
    echo "Der vorige Lauf dieses Postens ist gescheitert: status=${st:-kein_ledger} rc=$rc, Laufzeit ${dt}s."
    if [ -s "$out/w1.kill" ]; then echo "Waechter: $(cat "$out/w1.kill")"; fi
    if [ -s "$out/gate-w1.txt" ]; then echo "Gate: $(head -3 "$out/gate-w1.txt")"; fi
    if [ -s "$out/driver.log" ]; then echo "Letzte Zeilen: $(tail -3 "$out/driver.log" | tr '\n' ' ' | cut -c1-300)"; fi
    echo
    echo "**Regel (Nutzer, 06.12.): ein Fehlschlag ist kein Ergebnis. Versuch es noch einmal —"
    echo "aber nicht auf demselben Weg.** Waehle einen anderen Ansatz: anderen Messaufbau, anderen"
    echo "Kernel-Zuschnitt, kleinere Probe, anderes Werkzeug, oder zerlege die Aufgabe in einen Teil,"
    echo "der sich heute beantworten laesst. Erst wenn ZWEI verschiedene Wege gescheitert sind, darf"
    echo "der Bericht negativ sein — und dann mit Grundtyp: GEMESSEN / GESCHAETZT / an welcher"
    echo "Bedingung gescheitert, plus FOLGE-Zeile mit dem Preis des Umbaus."
    echo
    echo "Schreibe am Ende trotzdem einen vollstaendigen Bericht in derselben Form wie beim ersten Mal."
  } > "$TASKS/$posten.retry.md" 2>/dev/null || true
  return 2
}

tries_of() {   # wie oft wurde dieser Posten schon als Fehlschlag gebucht?
  local n
  n=$(grep -c "\"posten\": \"$1\"" "$STRAND_BASE/leases/fails.jsonl" 2>/dev/null)
  echo "${n:-0}"
}

# ---- Bericht-Guard: Ledger-status ok* ODER fertiger Bericht = erledigt ------------
letzter_status() {   # $1=posten -> letzter Ledger-Status oder leer
  tail -1 "$STRAND_BASE/$1/ledger.jsonl" 2>/dev/null | sed -n 's/.*"status": *"\([a-z_0-9]*\)".*/\1/p'
}

erledigt_ohne_ledger() {   # $1=posten -> 0, wenn erledigt (status ok* oder fertiger Bericht)
  local p="$1" rep st
  st=$(letzter_status "$p")
  case "$st" in ok*) return 0 ;; esac
  # Fehler 08.12.: ein "BERGUNG AUS DEM LOG"-Stub ist > 3 KB und galt damit als fertiger Bericht.
  # So wurden 53 abgebrochene Postens (rc1 nach 26 s, Worker hat nie gearbeitet) als erledigt
  # aus der Queue genommen. Ein Fehlschlag ist kein Ergebnis.
  case "$st" in rc*|fail*|*baut_nicht*) return 1 ;; esac
  rep=$(find "$STRAND_BASE/$p/$p" -maxdepth 1 -name '*.md' ! -name 'ctx-*' -size +3k 2>/dev/null | head -1)
  [ -n "$rep" ] || return 1
  grep -qs 'Bericht (unfertig)' "$rep" && return 1
  grep -qs 'BERGUNG AUS DEM LOG' "$rep" && return 1
  return 0
}

queue_drop() {   # $1=posten — entfernt genau diese Zeile, atomar, unter dem Claim-Lock
  python3 - "$QUEUE_FILE" "$1" "$STRAND_BASE/leases/.claim.lock" <<'PY'
import sys, os, fcntl
q, p, lock = sys.argv[1:4]
os.makedirs(os.path.dirname(lock), exist_ok=True)
with open(lock, "a+") as lk:
    fcntl.flock(lk, fcntl.LOCK_EX)
    keep = [l for l in open(q, encoding="utf-8", errors="replace") if l.strip() != p]
    open(q + ".tmp", "w", encoding="utf-8").writelines(keep)
    os.replace(q + ".tmp", q)
PY
}

# ---- Strang-Schleife -------------------------------------------------------------
# ---- Nachschub: die Queue aus Rueckstand und ungelaufenen Posten fuellen -----------
# Fehler 08.12.: die Strang-Schleife endete bei leerer Queue ("nichts mehr frei"), obwohl
# 12 Posten im Rueckstand und 14 in $CHAIN_TASKS_DIR ohne Bericht lagen. Die Kette stand 4 h still.
# Jetzt: bei leerer Queue erst nachfuellen, dann erneut versuchen.
refill_queue() {   # -> Anzahl neu eingereihter Posten
  local cap="${FOLGE_MAX_QUEUE:-30}" n added=0 p L
  n=$(wc -l < "$QUEUE_FILE" 2>/dev/null || echo 0)
  [ "$n" -ge "$cap" ] && { echo 0; return 0; }
  # 1) Rueckstand
  if [ -s "$CHAIN_RUN_DIR/kette_backlog.txt" ]; then
    while read -r p; do
      [ -z "$p" ] && continue
      [ "$n" -ge "$cap" ] && break
      grep -qx "$p" "$QUEUE_FILE" 2>/dev/null && continue
      printf '%s\n' "$p" >> "$QUEUE_FILE"; n=$((n+1)); added=$((added+1))
    done < "$CHAIN_RUN_DIR/kette_backlog.txt"
    : > "$CHAIN_RUN_DIR/kette_backlog.txt"
  fi
  # 2) Posten aus $CHAIN_TASKS_DIR ohne Bericht (nie gelaufen) — NEUESTE ZUERST und nur ab der Untergrenze.
  #    Fehler 08.12.: sort aufsteigend fuellte die Queue mit A048..A052 (Tage alt) statt mit der
  #    Arbeit von heute. Alte Posten sind ueberholt; sie gehoeren nicht nach vorne.
  FLOOR="${REFILL_FLOOR:-290}"
  for f in $(ls "$TASKS" 2>/dev/null | grep -E '^A[0-9]{3}\.md$' | sort -r); do
    p="${f%.md}"
    [ "$n" -ge "$cap" ] && break
    [ "$(printf '%d' "${p#A}")" -lt "$FLOOR" ] && continue
    # GEPARKT: bewusst zurueckgestellt (A495 u.a.) - nie automatisch nachziehen
    head -c 600 "$TASKS/$f" 2>/dev/null | grep -q 'GEPARKT' && continue
    grep -qx "$p" "$QUEUE_FILE" 2>/dev/null && continue
    [ -f "$STRAND_BASE/$p/w1.md" ] && continue
    L="$STRAND_BASE/$p/ledger.jsonl"
    if [ -s "$L" ] && grep -qE '"status": *"ok' "$L" 2>/dev/null; then continue; fi
    printf '%s\n' "$p" >> "$QUEUE_FILE"; n=$((n+1)); added=$((added+1))
  done
  echo "$added"
}

strand_loop() {   # $1=strang
  local strand="$1" posten rc hb
  # ACHTUNG: $BASHPID in einer Kommandosubstitution $(...) ist die PID DER SUBSTITUTION,
  # nicht die des Strangs — sie ist beim naechsten Scan schon tot (Selbsttest C1 fand das).
  local me="$BASHPID"
  while :; do
    if [ -e "$STRAND_BASE/.stop" ]; then log "$strand: Stopp-Flag gesetzt — Ende"; return 0; fi
    # SPEICHER-WAECHTER (08.12.): WSL hat 10 GB, der Host 16 GB OHNE Auslagerungsdatei.
    # Am 08.12. liefen 12 Straenge x 4 Worker = 48 Agent-Sitzungen a ~170 MB + Gateway-Spitze
    # 6 GB -> vmmem sprengte das Limit, Windows killte die VM (Event 2004), WSL kam nicht wieder
    # hoch, weil der Treiber beim Start sofort dieselben 48 Sitzungen nachzog.
    # Regel: nie starten, wenn weniger als MIN_FREE_MB frei sind oder schon MAXPIPE Pipelines laufen.
    if [ "${MIN_FREE_MB:-1200}" -gt 0 ]; then
      while :; do
        avail=$(awk '/MemAvailable/{print int($2/1024)}' /proc/meminfo)
        # pgrep -c liefert "0" UND exit 1 -> "0\n0" bei `|| echo 0`, und [ "0\n0" -lt 4 ] scheitert.
        # echte Pipeline-Zahl: je Posten laufen 3-4 Prozesse mit derselben Kennung,
        # also MI_POSTEN zaehlen statt Prozesse (sonst sieht EINE Pipeline wie vier aus).
        pipes=$(pgrep -af 'pipeline[.]sh --sys' 2>/dev/null | grep -F -- "$CHAIN_SCRIPTS_DIR/" | grep -oE 'MI_POSTEN=A[0-9]+' | sort -u | wc -l)
        pipes=${pipes:-0}
        if [ "${avail:-0}" -ge "${MIN_FREE_MB:-1200}" ] && [ "${pipes:-0}" -lt "${MAXPIPE:-4}" ]; then break; fi
        if [ -e "$STRAND_BASE/.stop" ]; then return 0; fi
        log "$strand: warte auf Platz (frei ${avail:-0} MB < ${MIN_FREE_MB:-1200} MB oder ${pipes:-0} Pipelines >= ${MAXPIPE:-4})"
        sleep 60
      done
    fi
    posten=$(python3 "$LEASE_PY" claim --strand "$strand" --pid "$me" --max-try "$MAX_TRY" --file "$QUEUE_FILE" --base "$STRAND_BASE" --lease-max "$LEASE_MAX" 2>>"$LOG")
    rc=$?
    if [ "$rc" = "4" ] || [ -z "$posten" ]; then
      local added
      added=$(refill_queue)
      if [ "${added:-0}" -gt 0 ]; then
        log "$strand: Queue war leer — $added Posten aus Rueckstand/$CHAIN_TASKS_DIR nachgezogen"
        continue
      fi
      log "$strand: nichts mehr frei — Ende"
      return 0
    fi
    if [ "$rc" != "0" ]; then log "$strand: claim Fehler rc=$rc"; return 1; fi
    # Heartbeat: solange der Posten laeuft, bleibt die Lease frisch. Stirbt der Strang,
    # hoert der Heartbeat auf und die Lease laeuft nach LEASE_MAX ab (kein Dauerblock).
    # stdio auf /dev/null: sonst haelt der Helfer die Pipe des Aufrufers offen (A191-Selbsttest C1).
    ( while :; do sleep 15
        python3 "$LEASE_PY" heartbeat --posten "$posten" --strand "$strand" --base "$STRAND_BASE" 2>/dev/null || exit 0
      done ) >/dev/null 2>&1 &
    hb=$!
    run_posten "$posten" "$strand"
    local r=$?
    kill "$hb" 2>/dev/null; wait "$hb" 2>/dev/null
    python3 "$LEASE_PY" release --posten "$posten" --strand "$strand" --base "$STRAND_BASE" \
      --status "$([ "$r" -le 1 ] && echo ok || echo failed)" 2>>"$LOG"
    printf '%s %s %s\n' "$(date +%s)" "$posten" "$r" >> "$STRAND_BASE/strands.runs"
  done
}

# ---- Waechter: Stillstand + 3 Laeufe ohne Aktion ----------------------------------
open_count() {
  local n
  n=$(python3 "$LEASE_PY" status --file "$QUEUE_FILE" --base "$STRAND_BASE" 2>/dev/null | head -1)
  n=${n#*frei=}; n=${n%% *}
  echo "${n:-0}"
}

watch_loop() {
  local quiet=0
  while [ -e "$STRAND_BASE/.strands.run" ]; do
    sleep "$WATCH_SLEEP"
    # 3 Laeufe ohne Aktion bei offener Queue
    local runs na
    runs=$(wc -l < "$STRAND_BASE/strands.runs" 2>/dev/null || echo 0)
    na=$(awk '$3>=2 {c++} $3<=1 {c=0} END{print c+0}' "$STRAND_BASE/strands.runs" 2>/dev/null || echo 0)
    [ "${na:-0}" -ge "$NOACTION_MAX" ] && alarm "$na Laeufe ohne Ergebnis in Folge, $(open_count) Posten offen — Stopp"
    [ "${na:-0}" -ge "$NOACTION_MAX" ] && { touch "$STRAND_BASE/.stop"; }
    # Stillstand: Log schreibt seit STALL_MIN Minuten nicht mehr, Straenge laufen aber
    if [ -f "$LOG" ]; then
      local age=$(( ( $(date +%s) - $(stat -c %Y "$LOG") ) / 60 ))
      if [ "$age" -ge "$STALL_MIN" ] && [ "$age" != "$quiet" ]; then
        alarm "Stillstand: Log ${age} min ohne neue Zeile"
        quiet=$age
      fi
    fi
  done
}

log "Start: $NSTRANDS Straenge, Queue $QUEUE_FILE, $(python3 "$LEASE_PY" status --file "$QUEUE_FILE" --base "$STRAND_BASE" | head -1)"
touch "$STRAND_BASE/.strands.run"; rm -f "$STRAND_BASE/.stop"
watch_loop >/dev/null 2>&1 &
WATCH=$!

PIDS=()
for i in $(seq 1 "$NSTRANDS"); do
  ( strand_loop "s$i" ) &
  PIDS+=($!)
  sleep 3          # gestaffelt, damit nicht alle im selben Moment scannen
done
for p in "${PIDS[@]}"; do wait "$p"; done
rm -f "$STRAND_BASE/.strands.run"; touch "$STRAND_BASE/.stop"; kill "$WATCH" 2>/dev/null; wait "$WATCH" 2>/dev/null

# ---- Queue einmal aufraeumen (EIN Schreiber, nicht vier) -------------------------
python3 - "$QUEUE_FILE" "$STRAND_BASE" <<'PY'
import sys, os, re
q, base = sys.argv[1], sys.argv[2]
keep, drop = [], 0
for line in open(q, encoding="utf-8", errors="replace"):
    s = line.strip()
    if not s or s.startswith("#"):
        keep.append(line); continue
    led = os.path.join(base, s, "ledger.jsonl")
    ok = False
    if os.path.exists(led):
        for l in open(led, encoding="utf-8", errors="replace"):
            if re.search(r'"status": *"ok', l): ok = True; break
    if ok: drop += 1; continue
    # 07.12.: fertiger Bericht ohne ok-Ledger zaehlt ebenfalls als erledigt (sonst Endlosschleife)
    rep_dir = os.path.join(base, s, s)
    rep = ""
    if os.path.isdir(rep_dir):
        for f in os.listdir(rep_dir):
            p = os.path.join(rep_dir, f)
            if f.endswith(".md") and not f.startswith("ctx-") and os.path.getsize(p) > 3072:
                rep = p; break
    if rep and "Bericht (unfertig)" not in open(rep, encoding="utf-8", errors="replace").read(4000):
        drop += 1; continue
    keep.append(line)
open(q + ".tmp", "w", encoding="utf-8").writelines(keep)
os.replace(q + ".tmp", q)
print(f"queue aufgeraeumt: {drop} erledigte Zeilen entfernt")
PY
log "fertig: $(python3 "$LEASE_PY" status --file "$QUEUE_FILE" --base "$STRAND_BASE" | head -1)"
if [ -e "$STRAND_BASE/.stop" ] && [ -s "$STRAND_BASE/ALARM.txt" ]; then exit 1; fi
exit 0
