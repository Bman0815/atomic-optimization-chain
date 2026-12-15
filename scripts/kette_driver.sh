#!/bin/bash
# kette_driver.sh — der eine Treiber, den systemd startet. Entscheidet, WIE gearbeitet wird.
#
#   STRANDS=1   alter Weg: ein Posten nach dem anderen (kette_batch.sh)
#   STRANDS>=2  Stufe 1/2: N Straenge parallel, Messen bleibt seriell (kette_strands.sh)
#
# Die Zahl kommt aus $CHAIN_RUN_DIR/strands.env (KEY=VAL, eine Zeile), damit ein Umschalten eine
# Datei ist und kein Unit-Edit. Ohne Datei: STRANDS=2 (A191, Stufe 1).
#
# Warum ein Verteiler und nicht zwei Units: zwei Units = zwei Treiber moeglich. Der Fehler
# "zwei Waechter starten zwei Treiber" kostet Posten (kette_hourly.sh, 23.11.).
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib_env.sh"
set -u
ENVF="${STRANDS_ENV:-$CHAIN_RUN_DIR/strands.env}"
LOG="$CHAIN_RUN_DIR/kette-offen-watch.log"
log() { echo "$(date '+%F %T') [driver] $*"; }

STRANDS=2
if [ -f "$ENVF" ]; then
  # shellcheck disable=SC1090
  . "$ENVF"
fi
STRANDS="${STRANDS:-2}"

case "$STRANDS" in
  ''|*[!0-9]*) log "STRANDS='$STRANDS' ist keine Zahl — nehme 2"; STRANDS=2 ;;
esac

[ "${1:-}" = "--plan" ] && {
  if [ "$STRANDS" -le 1 ]; then echo "plan: kette_batch.sh (1 Posten gleichzeitig)"; else echo "plan: kette_strands.sh --strands $STRANDS"; fi
  echo "env: $ENVF (STRANDS=$STRANDS)"
  exit 0
}

if [ "$STRANDS" -le 1 ]; then
  log "STRANDS=$STRANDS -> kette_batch.sh (ein Posten gleichzeitig)"
  # WICHTIG: STRANDS exportieren. kette_batch.sh nimmt sonst seinen eigenen Default 12
  # (NSTRANDS="${STRANDS:-12}") und startet genau die Parallelitaet, die hier abgeschaltet
  # werden sollte. Genau das hat am 08.12. die Gateway-/state.db-Ueberlast verursacht:
  # Driver meldete "STRANDS=1 -> kette_batch.sh", batch startete dann 12 Straenge.
  export STRANDS
  exec bash "$CHAIN_SCRIPTS_DIR/kette_batch.sh" --file "$CHAIN_RUN_DIR/kette_queue.txt" --strands "$STRANDS"
fi
log "STRANDS=$STRANDS -> kette_strands.sh (Stufe 1/2, Messen seriell)"
exec bash "$CHAIN_SCRIPTS_DIR/kette_strands.sh" --strands "$STRANDS" \
     --queue "$CHAIN_RUN_DIR/kette_queue.txt" --base "$CHAIN_RUN_DIR/kette"
