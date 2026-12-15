#!/bin/bash
# kette_watch.sh — haelt die Kette am Laufen, auch wenn niemand hinsieht.
#
# Warum: der Treiber `kette_offen.sh` beendet sich, wenn seine Warteschlange abgearbeitet ist
# (02.12.: um 04:59 schwieg er bis 14:23, und A094 starb um 11:16 mit rc1 ohne Nachfolger).
# Dieser Waechter startet ihn alle 20 Minuten neu, solange Posten offen sind — und nur dann.
#
# Regeln (Automatik-Pflicht):
#   - Startet NICHTS, wenn ein Treiber oder ein pipeline.sh-Lauf aktiv ist (Serve ist exklusiv).
#   - Startet NICHTS, wenn die Warteschlange leer ist.
#   - Meldet Stillstand: steht die aelteste offene Posten-Zeile laenger als STALL_H Stunden,
#     wird das geloggt (Alarmzeile), damit nicht wieder vier Stunden unbemerkt vergehen.
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib_env.sh"
set -u
QUEUE_FILE="${QUEUE_FILE:-$CHAIN_RUN_DIR/kette_queue.txt}"
LOG="$CHAIN_RUN_DIR/kette-watch.log"
DRIVER="$CHAIN_SCRIPTS_DIR/kette_driver.sh"   # Verteiler: kette_batch.sh (STRANDS=1) oder kette_strands.sh (A191)
STALL_H="${STALL_H:-2}"    # A201: 2 h statt 4 h (Nutzer: Stillstand >2 h melden)

mkdir -p "$(dirname "$LOG")"
# Gemeinsamer Lock mit kette_hourly.sh: zwei Waechter duerfen nie zwei Treiber starten.
exec 9>/tmp/kette-hourly.lock
flock -n 9 || { echo "$(date '+%F %T') [watch] andere Aufsicht laeuft — nichts tun" >> "$LOG"; exit 0; }
log() { echo "$(date '+%Y-%m-%d %H:%M:%S') [watch] $*" >> "$LOG"; }

# Case 0 (12.12.): Nutzer-Parken — keine neuen Versuche (gleicher Marker wie kette_tick.sh).
if [ -e "$CHAIN_RUN_DIR/KETTE_PAUSIERT" ]; then log "GEPARKT (Marker gesetzt) — starte nichts"; exit 0; fi

# 1. Warteschlange offen?
open=$(grep -vcE '^\s*(#|$)' "$QUEUE_FILE" 2>/dev/null || echo 0)
open=${open//[^0-9]/}; [ -z "$open" ] && open=0
if [ "$open" -eq 0 ]; then log "Warteschlange leer — nichts zu tun"; exit 0; fi

# 2. Laeuft schon etwas?
drv=$(chain_procs 'kette_(offen|batch|strands|driver)[.]sh' 2>/dev/null || true); drv=${drv:-0}
pipe=$(chain_procs 'pipeline[.]sh --sys' 2>/dev/null || true); pipe=${pipe:-0}
if [ "$drv" -gt 0 ]; then log "Treiber laeuft ($drv) — nichts starten"; exit 0; fi
if [ "$pipe" -gt 0 ]; then log "ein pipeline.sh laeuft ($pipe), aber kein Treiber — warte (kein Doppelstart)"; exit 0; fi

# 3. Stillstands-Meldung
oldest=$(ls -t "$CHAIN_RUN_DIR"/kette/*/ledger.jsonl 2>/dev/null | head -1)
if [ -n "$oldest" ]; then
  age_min=$(( ( $(date +%s) - $(stat -c %Y "$oldest") ) / 60 ))
  if [ "$age_min" -gt $((STALL_H*60)) ]; then
    log "ALARM Stillstand: letzter Ledger-Eintrag vor ${age_min} min, $open Posten offen"
  fi
fi

log "starte Treiber ($open Posten offen)"
started=0
if command -v systemctl >/dev/null 2>&1 && systemctl --user list-unit-files 2>/dev/null | grep -q '^kette-driver\.service'; then
  systemctl --user start kette-driver 2>/dev/null
  sleep 3
  if systemctl --user is-active --quiet kette-driver 2>/dev/null; then
    started=1; log "gestartet (kette-driver.service, see examples/kette-driver.service)"
  fi
fi
if [ "$started" = 0 ]; then
  nohup bash "$DRIVER" >> "$CHAIN_RUN_DIR/kette-offen-watch.log" 2>&1 &
  sleep 2
  if [ "$(chain_procs 'kette_(driver|strands|batch|offen)[.]sh')" -gt 0 ]; then
    log "gestartet (nohup kette_driver.sh; kein systemd-Unit installed)"
  else
    log "FEHLER: kette-driver startet nicht"
  fi
fi
