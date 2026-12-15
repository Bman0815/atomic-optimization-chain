#!/bin/bash
# kette_tick.sh — haelt die Kette am Laufen, ohne in laufende Arbeit einzugreifen.
#
# Faelle:
#   1  Queue leer                      -> nichts tun
#   2  Posten laufen (pipeline.sh)     -> nichts tun
#   3  Straenge leben                  -> nichts tun
#   4  Unit inaktiv, Queue voll        -> starten
#   5  Unit "aktiv", aber weder Straenge noch Pipelines (Zombie nach Alarm/.stop)
#                                      -> restart (es laeuft nichts, also kein Verlust)
#   6  .stop-Flag, dessen Alarm-Grund entfallen ist -> entfernen
#
# Grund (07.12.): ein .stop aus einem Fehlalarm liess den Treiber "aktiv" stehen, waehrend alle
# Straenge ihre Claim-Schleife verlassen hatten. Die Queue lief damit nicht mehr, ohne dass
# irgendetwas lauerte. Der Timer ist die einzige Instanz, die das bemerken kann.
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib_env.sh"
set -u
BASE="$CHAIN_RUN_DIR/kette"
Q="${QUEUE_FILE:-$CHAIN_RUN_DIR/kette_queue.txt}"
LOG="$BASE/strands.log"
MAXN="${NOACTION_MAX:-3}"

[ -s "$Q" ] || exit 0

# Case 0: Nutzer-Parken. $CHAIN_RUN_DIR/KETTE_PAUSIERT heisst "laufende Versuche zu Ende fahren,
# keinen neuen Posten anfassen". Ohne diesen Zweig hat der Tick das .stop-Flag der Straenge
# (na=0) wieder entfernt und neu gestartet — das Parken war damit wirkungslos.
# Aufheben: rm $CHAIN_RUN_DIR/KETTE_PAUSIERT  (danach raeumt der naechste Tick .stop weg und startet).
if [ -e "$CHAIN_RUN_DIR/KETTE_PAUSIERT" ]; then
  exit 0
fi

running=$(chain_procs 'pipeline[.]sh --sys' 2>/dev/null || true)
strands=$(chain_procs 'kette_strands[.]sh' 2>/dev/null || true)
running=${running:-0}; strands=${strands:-0}

[ "$running" -gt 0 ] && exit 0
[ "$strands" -gt 0 ] && exit 0

if [ -e "$BASE/.stop" ]; then
  na=$(awk '$3>=2 {c++} $3<=1 {c=0} END{print c+0}' "$BASE/strands.runs" 2>/dev/null || echo 0)
  if [ "${na:-0}" -lt "$MAXN" ]; then
    rm -f "$BASE/.stop"
    echo "$(date '+%F %T') [tick] .stop entfernt (Alarm-Grund entfallen, na=$na)" >> "$LOG"
  else
    echo "$(date '+%F %T') [tick] .stop bleibt (na=$na >= $MAXN)" >> "$LOG"
    exit 0
  fi
fi

if systemctl --user is-active --quiet kette-driver; then
  echo "$(date '+%F %T') [tick] Treiber aktiv, aber ohne Straenge/Pipelines -> restart" >> "$LOG"
  systemctl --user restart kette-driver
else
  echo "$(date '+%F %T') [tick] Treiber inaktiv -> start" >> "$LOG"
  systemctl --user start kette-driver
fi
