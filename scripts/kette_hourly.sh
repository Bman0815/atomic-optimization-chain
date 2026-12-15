#!/bin/bash
# kette_hourly.sh — stuendliche Aufsicht ueber die Kette: laeuft sie? wenn nicht, starten.
#
# Regeln (Automatik-Pflicht, 23.11.):
#   - EINE Instanz (flock) — zwei Waechter duerfen nie zwei Treiber starten.
#   - Startet NICHTS, wenn ein Treiber oder ein pipeline.sh-Lauf aktiv ist.
#   - Startet NICHTS, wenn die Warteschlange leer ist — aber sagt es.
#   - Erkennt Abbruch am Treiberlog: letzte Zeile aelter als STALL_MIN und kein Treiber -> neu starten.
#   - Gibt IMMER eine Statuszeile aus (der Cron schickt sie nach Notification).
#
# Test (beide Zweige):  QUEUE_FILE=/tmp/q DRV_PAT='KEIN.TREFFER' ./kette_hourly.sh
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib_env.sh"
set -u
QUEUE_FILE="${QUEUE_FILE:-$CHAIN_RUN_DIR/kette_queue.txt}"
DRVLOG="${DRVLOG:-$CHAIN_RUN_DIR/kette-offen-watch.log}"
DRIVER="${DRIVER:-$CHAIN_SCRIPTS_DIR/kette_batch.sh}"
STALL_MIN="${STALL_MIN:-120}"
DRV_PAT="${DRV_PAT:-kette_(offen|batch|strands|driver)[.]sh}"
PIPE_PAT="${PIPE_PAT:-scripts/pipeline[.]sh}"
LOCK=/tmp/kette-hourly.lock
LOG="$CHAIN_RUN_DIR/kette-hourly.log"

mkdir -p "$(dirname "$LOG")"
log() { echo "$(date '+%F %T') [hourly] $*" >> "$LOG"; }

# pgrep -f trifft die EIGENE Kommandozeile, wenn das Muster darin steht (A192/A115, dritter Fall).
# Deshalb: Treffer sammeln und alles verwerfen, dessen cmdline diesen Waechter selbst nennt.
self_pids() {
  local p
  for p in "$@"; do
    [ "$p" = "$$" ] && continue
    [ "$p" = "$PPID" ] && continue
    tr '\0' ' ' < "/proc/$p/cmdline" 2>/dev/null | grep -q "kette_hourly" && continue
    echo "$p"
  done
}
count_procs() {   # count_procs <pattern> -> Anzahl echter Treffer
  local pat="$1" hits
  hits=$(pgrep -f "$pat" 2>/dev/null)
  [ -z "$hits" ] && { echo 0; return; }
  # shellcheck disable=SC2046
  self_pids $hits | grep -c . || true
}

exec 9>"$LOCK"
if ! flock -n 9; then echo "kette: andere Aufsicht laeuft (Lock belegt) — nichts tun"; exit 0; fi

# Case 0 (12.12.): Nutzer-Parken. $CHAIN_RUN_DIR/KETTE_PAUSIERT heisst "keine neuen Versuche".
# Ohne diesen Zweig hat dieser Waechter den Treiber im Parken neu gestartet (A470/A471).
if [ -e "$CHAIN_RUN_DIR/KETTE_PAUSIERT" ]; then
  log "GEPARKT (Marker gesetzt) — starte nichts"
  echo "kette: GEPARKT (Marker $CHAIN_RUN_DIR/KETTE_PAUSIERT) — nichts gestartet, Queue unveraendert"
  exit 0
fi

open=$(grep -vcE '^\s*(#|$)' "$QUEUE_FILE" 2>/dev/null); open=${open//[^0-9]/}; open=${open:-0}
drv=$(count_procs "$DRV_PAT")
pipe=$(count_procs "$PIPE_PAT")

# Alter der letzten Treiberlog-Zeile in Minuten (0, wenn es das Log nicht gibt)
if [ -f "$DRVLOG" ]; then
  age=$(( ( $(date +%s) - $(stat -c %Y "$DRVLOG") ) / 60 ))
else
  age=-1
fi
last=$(tail -1 "$DRVLOG" 2>/dev/null | cut -c1-90)

# Laufender Posten aus dem Log (letzte "start"- bzw. "uebernimmt"-Zeile ohne folgendes ok/NICHT ok)
cur=$(grep -oE '\[(batch|strands)\][^A]*A[0-9]+' "$DRVLOG" 2>/dev/null | tail -1 | grep -oE 'A[0-9]+')

if [ "$open" -eq 0 ]; then
  log "Warteschlange leer"
  echo "kette: Warteschlange leer — nichts zu tun"
  exit 0
fi

if [ "$drv" -gt 0 ]; then
  # A201: stiller Drift — strands.env will N Straenge, es laeuft aber noch die serielle Schleife
  # (Unit-File geaendert, Dienst nicht neu geladen). Das wird GEMELDET, nicht neu gestartet:
  # ein Neustart bricht den laufenden Posten ab.
  drift=""
  want=$( . "$CHAIN_RUN_DIR/strands.env" 2>/dev/null; echo "${STRANDS:-1}" )
  case "$want" in ''|*[!0-9]*) want=1 ;; esac
  if [ "$want" -ge 2 ] && [ "$(count_procs 'kette_strands[.]sh')" -eq 0 ] \
     && [ "$(count_procs 'kette_(batch|offen)[.]sh')" -gt 0 ]; then
    drift=" · DRIFT: strands.env sagt STRANDS=$want, laeuft aber seriell — Umschalten mit 'systemctl --user restart kette-driver', wenn kein Posten laeuft"
  fi
  log "Treiber laeuft — nichts tun (offen $open, letzte Logzeile ${age} min alt)$drift"
  echo "kette: laeuft (${cur:-Posten unbekannt}), $open offen, Log ${age} min alt$drift"
  exit 0
fi

if [ "$pipe" -gt 0 ]; then
  log "pipeline.sh laeuft ohne Treiber ($pipe) — warte, kein Doppelstart"
  echo "kette: ein pipeline.sh laeuft ohne Treiber — warte (kein Doppelstart)"
  exit 0
fi

# Kein Treiber. Abbruch oder nie gestartet?
# Sauberer Abschluss ("[batch] fertig: ..." / "noch offen") ist KEIN Abbruch — dort darf
# nicht auf STALL_MIN gewartet werden, sonst steht die Kette nach jedem fertigen Lauf
# bis zu 2 h still, obwohl die Queue schon wieder Posten hat (06.12.).
if printf '%s' "$last" | grep -qE '\[batch\] (fertig|noch offen)'; then
  log "letzter Lauf war sauber fertig (age ${age} min), $open offen — starte Treiber"
  systemctl --user start kette-driver 2>/dev/null
  sleep 5
  if systemctl --user is-active --quiet kette-driver 2>/dev/null; then
    log "Treiber gestartet (nach sauberem Abschluss)"
    echo "kette: gestartet nach sauberem Abschluss, $open offen"
  else
    log "FEHLER: Treiber startet nicht (nach sauberem Abschluss)"
    echo "kette: FEHLER — Treiber liess sich nicht starten"
  fi
  exit 0
fi

if [ "$age" -ge 0 ] && [ "$age" -lt "$STALL_MIN" ]; then
  log "kein Treiber, aber Log erst ${age} min alt — warte einen Zyklus"
  echo "kette: kein Treiber, Log ${age} min alt — warte (kein Eingriff)"
  exit 0
fi

log "ABBRUCH erkannt (kein Treiber, Log ${age} min alt, $open offen) — starte Treiber. Letzte Zeile: $last"
systemctl --user start kette-driver 2>/dev/null
sleep 5
if systemctl --user is-active --quiet kette-driver 2>/dev/null; then
  log "Treiber gestartet"
  echo "kette: ABBRUCH erkannt (Log ${age} min alt) — Treiber neu gestartet, $open offen"
else
  log "FEHLER: Treiber startet nicht"
  echo "kette: FEHLER — Treiber liess sich nicht starten (Log siehe $CHAIN_RUN_DIR/kette-hourly.log)"
fi
