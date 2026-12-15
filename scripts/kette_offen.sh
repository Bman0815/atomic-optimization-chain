#!/bin/bash
# kette_offen.sh - arbeitet die offenen Posten der Optimierungs-Kette seriell ab.
#
#   nohup bash $CHAIN_SCRIPTS_DIR/kette_offen.sh > $CHAIN_RUN_DIR/kette-offen.log 2>&1 &
#
# Regeln (MEMORY, Automatik-Pflicht 23.11.):
#  - Jeder Posten bekommt seinen eigenen Lock und sein eigenes Ausgabeverzeichnis.
#  - --resume: ein Posten, der im Ledger schon "ok" hat, wird uebersprungen (Kosten).
#  - Hoechstens MAX_FAIL Fehlschlaege IN FOLGE -> Abbruch mit Meldung (kein stiller Leerlauf).
#  - Stillstand: ein Posten, der laenger als ABS_MAX laeuft, wird vom pipeline.sh selbst beendet;
#    zusaetzlich haengt hier ein harter Deckel (HARD_MAX) je Posten.
#  - Am Ende wird der Produktions-Serve geprueft und, wenn er nicht antwortet, gestartet.
#  - Testbar: PIPELINE=/bin/echo bash kette_offen.sh  (Self-Test ohne Tokens).
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib_env.sh"
set -u

PIPELINE="${PIPELINE:-$CHAIN_SCRIPTS_DIR/pipeline.sh}"
TASKS="${TASKS:-$CHAIN_TASKS_DIR}"
SYS="${SYS:-SYSTEMPROMPT-KERNEL.md}"
ENGINE="${ENGINE:-cloud}"
BASE="${BASE:-$CHAIN_RUN_DIR/kette}"
HARD_MAX="${HARD_MAX:-14400}"        # 4 h je Posten, harte Grenze
MAX_FAIL="${MAX_FAIL:-3}"            # so viele Fehlschlaege in Folge = Abbruch
LOG_PREFIX="${LOG_PREFIX:-[kette]}"

# Die Warteschlange steht in einer DATEI, nicht im Skript: Posten lassen sich hinzufuegen, ohne
# einen laufenden Treiber zu editieren (bash liest Skripte zeilenweise — Edits im Lauf zerlegen ihn).
QUEUE_FILE="${QUEUE_FILE:-$CHAIN_RUN_DIR/kette_queue.txt}"
QUEUE_DEFAULT=(A087 A086 A088 A089 A090 A091 A092 A093 A095)
if [ ! -f "$QUEUE_FILE" ]; then printf '%s\n' "${QUEUE_DEFAULT[@]}" > "$QUEUE_FILE"; fi
if [ "$#" -gt 0 ]; then QUEUE=("$@"); else mapfile -t QUEUE < <(grep -vE '^\s*(#|$)' "$QUEUE_FILE"); fi
[ "${#QUEUE[@]}" -eq 0 ] && { echo "$(date '+%Y-%m-%d %H:%M:%S') $LOG_PREFIX Warteschlange leer ($QUEUE_FILE) — nichts zu tun"; exit 0; }

mkdir -p "$BASE"
log() { echo "$(date '+%Y-%m-%d %H:%M:%S') $LOG_PREFIX $*"; }

# Erst warten, bis kein anderer Pipeline-Lauf mehr aktiv ist (Serve ist exklusiv).
WAIT_IDLE="${WAIT_IDLE:-1}"
if [ "$WAIT_IDLE" = "1" ]; then
  waited=0
  while :; do
    n=$(chain_procs 'pipeline[.]sh --sys' 2>/dev/null || true); n=${n:-0}
    [ -z "$n" ] && n=0
    if [ "$n" -eq 0 ]; then break; fi
    if [ "$waited" -ge 14400 ]; then
      log "ABBRUCH: seit 4 h laeuft ein anderer Pipeline-Lauf ($n Prozesse) — nicht gestartet."
      exit 1
    fi
    [ $((waited % 300)) -eq 0 ] && log "warte auf Ende des laufenden Postens ($n Pipeline-Prozesse, ${waited}s)"
    sleep 30; waited=$((waited+30))
  done
  [ "$waited" -gt 0 ] && log "Vorbahn frei nach ${waited}s"
fi

log "Start, ${#QUEUE[@]} Posten: ${QUEUE[*]}"
log "pipeline=$PIPELINE engines=$ENGINE hart=$HARD_MAX s  max_fail=$MAX_FAIL"

fails=0
done_ok=0
skipped=0
failed=()

for POST in "${QUEUE[@]}"; do
  OUT="$BASE/$POST"
  LOCK="/tmp/pl-k-$POST.lock"
  mkdir -p "$OUT"
  rm -rf "$LOCK"

  # schon erledigt?
  if grep -qs '"status": *"ok"' "$OUT/ledger.jsonl" 2>/dev/null; then
    log "$POST uebersprungen (Ledger ok)"
    skipped=$((skipped+1)); fails=0; continue
  fi

  log "$POST start -> $OUT"
  t0=$(date +%s)
  PIPELINE_LOCK="$LOCK" timeout "$HARD_MAX" "$PIPELINE" \
      --sys "$SYS" --out "$BASE" "$POST" \
      >> "$OUT/driver.log" 2>&1
  rc=$?
  dt=$(( $(date +%s) - t0 ))

  st=$(tail -1 "$OUT/ledger.jsonl" 2>/dev/null | sed -n 's/.*"status": *"\([a-z_0-9]*\)".*/\1/p')
  [ -z "$st" ] && st="kein_ledger"

  if [ "$st" = "ok" ]; then
    log "$POST ok  ${dt}s"
    done_ok=$((done_ok+1)); fails=0
  else
    log "$POST NICHT ok  ${dt}s  status=$st  rc=$rc"
    failed+=("$POST:$st")
    fails=$((fails+1))
  fi
  rm -rf "$LOCK"

  if [ "$fails" -ge "$MAX_FAIL" ]; then
    log "ABBRUCH: $fails Fehlschlaege in Folge (zuletzt $POST=$st). Bitte nachsehen."
    break
  fi
done

log "fertig: $done_ok ok, $skipped uebersprungen, ${#failed[@]} nicht ok"
[ "${#failed[@]}" -gt 0 ] && log "nicht ok: ${failed[*]}"

# Optional local server health check & restart (configured via config/chain.env)
if [ -n "${SERVE_HEALTH_URL:-}" ]; then
  if curl -sf -m 6 "$SERVE_HEALTH_URL" >/dev/null 2>&1; then
    log "Server healthy ($SERVE_HEALTH_URL)"
  elif [ -n "${SERVE_PROC_PATTERN:-}" ] && pgrep -f "$SERVE_PROC_PATTERN" >/dev/null 2>&1; then
    log "Server not yet healthy, but process already starting — skipping restart"
  elif [ -n "${SERVE_RESTART_CMD:-}" ]; then
    log "Server down — invoking SERVE_RESTART_CMD"
    eval "$SERVE_RESTART_CMD" >> "$CHAIN_RUN_DIR/serve-ensure.log" 2>&1 || true
  elif [ -n "${SERVE_START_CMD:-}" ]; then
    log "Server down — invoking SERVE_START_CMD"
    eval "$SERVE_START_CMD" >> "$CHAIN_RUN_DIR/serve-ensure.log" 2>&1 || true
  fi
fi
exit 0
