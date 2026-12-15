#!/bin/bash
# kette_batch.sh — arbeitet eine Batch-Datei ab, die man WAEHREND des Laufs editieren kann.
#
#   kette_batch.sh                       # nimmt $CHAIN_RUN_DIR/kette_queue.txt
#   kette_batch.sh --file /pfad/zur.txt  # eigene Datei
#   kette_batch.sh --strands N           # A201: N Posten GLEICHZEITIG (gestaffelt, mit Lease)
#   kette_batch.sh --serial              # erzwingt den alten Weg: ein Posten nach dem anderen
#   kette_batch.sh --plan                # nur zeigen, welcher Weg gefahren wuerde
#   kette_batch.sh --list                # nur zeigen, was offen ist
#   kette_batch.sh --add A098            # Posten hinten anhaengen
#   kette_batch.sh --add A098 --top      # Posten nach vorne (laeuft als naechstes)
#
# Zwei Wege, ein Skript (A201):
#   N=1        seriell — Schleife unten, ein Posten nach dem anderen, wartet auf Vorbahn.
#   N>=2       parallel — delegiert an kette_strands.sh: N Straenge, Posten-Lease je Strang,
#              gestaffelter Start (3 s Versatz), Box-Warteschlange (boxlock.sh --wait 0) und
#              ein eigener Arbeitsbaum je Strang. Messen bleibt seriell (eine Box-Sperre).
#   Default N = ${STRANDS:-12} (A201). Die laufende Kette setzt STRANDS in $CHAIN_RUN_DIR/strands.env;
#   kette_driver.sh liest sie und reicht sie hier durch.
#
# Unterschied zu kette_offen.sh: die Liste wird NICHT einmal beim Start gelesen, sondern vor jedem
# Posten neu. Damit gilt:
#   - eine Zeile anhaengen   -> laeuft als naechstes, ohne den Treiber neu zu starten
#   - eine Zeile nach vorne  -> laeuft sofort nach dem laufenden Posten
#   - eine Zeile loeschen    -> wird nicht mehr gefahren
#   - ein Posten mit "ok" im Ledger wird uebersprungen, auch wenn er in der Datei steht
# Erledigte Zeilen werden aus der Datei ENTFERNT (atomar: tmp + mv), damit ein Neustart nicht
# alles von vorn faehrt. Ein fehlgeschlagener Posten wandert ans Ende und wird gezaehlt;
# MAX_FAIL Fehlschlaege in Folge brechen ab.
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib_env.sh"
set -u

FILE="$CHAIN_RUN_DIR/kette_queue.txt"
NSTRANDS="${STRANDS:-12}"
PLAN=0
ADDLIST=()
BASE_OPT=""

while [ $# -gt 0 ]; do
  case "$1" in
    --file)    FILE="$2"; shift 2 ;;
    --base)    BASE_OPT="$2"; shift 2 ;;
    --strands) NSTRANDS="$2"; shift 2 ;;
    --serial)  NSTRANDS=1; shift ;;
    --plan)    PLAN=1; shift ;;
    --list)    grep -vE '^\s*(#|$)' "$FILE" | nl -ba; exit 0 ;;
    --add)     shift
               while [ $# -gt 0 ]; do
                 case "$1" in
                   --top) ADDLIST=("$1" "${ADDLIST[@]}"); shift ;;   # Marker nach vorne
                   -*)    break ;;
                   *)     ADDLIST+=("$1"); shift ;;
                 esac
               done ;;
    -h|--help) sed -n '2,30p' "$0"; exit 0 ;;
    *) echo "unbekannt: $1" >&2; exit 2 ;;
  esac
done

case "$NSTRANDS" in ''|*[!0-9]*) echo "--strands braucht eine Zahl (1 = seriell)" >&2; exit 2 ;; esac

if [ "${#ADDLIST[@]}" -gt 0 ]; then
  top=0
  [ "${ADDLIST[0]}" = "--top" ] && { top=1; ADDLIST=("${ADDLIST[@]:1}"); }
  for a in "${ADDLIST[@]}"; do
    if [ "$top" = "1" ]; then
      printf '%s\n' "$a" | cat - "$FILE" > "$FILE.tmp" && mv "$FILE.tmp" "$FILE"
    else
      printf '%s\n' "$a" >> "$FILE"
    fi
  done
  echo "hinzugefuegt. offen jetzt:"; grep -vcE '^\s*(#|$)' "$FILE"; exit 0
fi

HERE="$(cd "$(dirname "$0")" && pwd)"
PIPELINE="${PIPELINE:-$HERE/pipeline.sh}"
TASKS="${TASKS:-$CHAIN_TASKS_DIR}"
SYS="${SYS:-SYSTEMPROMPT-KERNEL.md}"
ENGINE="${ENGINE:-cloud}"
BASE="${BASE:-$CHAIN_RUN_DIR/kette}"
[ -n "$BASE_OPT" ] && BASE="$BASE_OPT"
HARD_MAX="${HARD_MAX:-14400}"
MAX_FAIL="${MAX_FAIL:-3}"
log() { echo "$(date '+%Y-%m-%d %H:%M:%S') [batch] $*"; }

[ -f "$FILE" ] || { log "Datei fehlt: $FILE"; exit 1; }
mkdir -p "$BASE"

# ---- Wegwahl (A201): N>=2 -> Straenge, sonst die serielle Schleife unten -----------------
if [ "$PLAN" = "1" ]; then
  if [ "$NSTRANDS" -ge 2 ]; then
    echo "plan: kette_strands.sh --strands $NSTRANDS (parallel, Messen seriell)"
  else
    echo "plan: serielle Schleife in kette_batch.sh (1 Posten gleichzeitig)"
  fi
  echo "file: $FILE · base: $BASE · worker: ${STRANDS_WORKER:-pipeline.sh ($ENGINE)}"
  exit 0
fi
if [ "$NSTRANDS" -ge 2 ]; then
  log "STRANDS=$NSTRANDS -> kette_strands.sh (parallel, Messen seriell)"
  exec bash "$HERE/kette_strands.sh" --strands "$NSTRANDS" --queue "$FILE" --base "$BASE"
fi

# naechster offener Posten = erste Zeile, die im Ledger nicht "ok" hat
next_post() {
  local p
  while read -r p; do
    case "$p" in ''|'#'*) continue ;; esac
    if grep -qsE '"status": *"ok(_aus_log)?"' "$BASE/$p/ledger.jsonl" 2>/dev/null; then
      remove_line "$p"; continue          # schon erledigt -> Zeile aufraeumen
    fi
    echo "$p"; return 0
  done < "$FILE"
  return 1
}

remove_line() {
  python3 - "$FILE" "$1" <<'PY'
import sys
path, want = sys.argv[1], sys.argv[2]
lines = open(path).read().splitlines(True)
out, hit = [], False
for l in lines:
    if not hit and l.strip() == want:
        hit = True
        continue
    out.append(l)
open(path + ".tmp", "w").writelines(out)
PY
  mv -f "$FILE.tmp" "$FILE" 2>/dev/null
}

move_to_end() {
  remove_line "$1"
  printf '%s\n' "$1" >> "$FILE"
}

n_open=$(grep -vcE '^\s*(#|$)' "$FILE" 2>/dev/null || echo 0); n_open=${n_open//[^0-9]/}
[ -z "$n_open" ] && n_open=0
[ "$n_open" -eq 0 ] && { log "Batch leer ($FILE) — nichts zu tun"; exit 0; }

# Vorbahn: nie zwei Posten gleichzeitig (Serve ist exklusiv). WAIT_IDLE=0 nur fuer Selbsttests.
waited=0
while [ "${WAIT_IDLE:-1}" = "1" ]; do
  n=$(chain_procs 'pipeline[.]sh --sys' 2>/dev/null || true); n=${n:-0}
  [ "$n" -eq 0 ] && break
  [ "$waited" -ge 14400 ] && { log "ABBRUCH: 4 h auf Vorbahn gewartet"; exit 1; }
  [ $((waited % 300)) -eq 0 ] && log "warte auf laufenden Posten (${waited}s)"
  sleep 30; waited=$((waited+30))
done

log "Start, $n_open Posten offen in $FILE"
fails=0; ok=0; bad=()

while POST=$(next_post); do
  OUT="$BASE/$POST"; LOCK="/tmp/pl-b-$POST.lock"
  mkdir -p "$OUT"; rm -rf "$LOCK"
  mem=$(awk '/^Cached:|^SwapCached:|^MemAvailable:/ {printf "%s=%dMB ", $1, $2/1024}' /proc/meminfo)
  log "$POST start  [$mem]"
  t0=$(date +%s)
  PIPELINE_LOCK="$LOCK" timeout "$HARD_MAX" "$PIPELINE" \
      --sys "$SYS" --out "$BASE" "$POST" \
      >> "$OUT/driver.log" 2>&1
  rc=$?
  st=$(tail -1 "$OUT/ledger.jsonl" 2>/dev/null | sed -n 's/.*"status": *"\([a-z_0-9]*\)".*/\1/p')
  [ -z "$st" ] && st="kein_ledger"
  dt=$(( $(date +%s) - t0 ))
  # Bericht ohne Ledger zaehlt als erledigt: der Posten hat gearbeitet, nur der Abschluss
  # fehlte (Signal, Timeout, KeyboardInterrupt). Ein Neulauf wiederholt 30 min Arbeit.
  if [ "$st" != "ok" ]; then
    # ctx-*.md ist der PROMPT (20-25 KB), kein Bericht — darf nie als Arbeitsnachweis zaehlen.
    # Bericht muss ein echter Worker-Text sein, keine Stub-Zeile "(unfertig)".
    rep=""; [ "$dt" -ge 300 ] && rep=$(find "$OUT" -mindepth 1 -maxdepth 1 -name '*.md' ! -name 'ctx-*' -size +3k -newermt "@$((t0-60))" 2>/dev/null | head -1)
    # BERGUNG-Datei = nur Retry-Fehlertext des Providers, kein Arbeitsnachweis.
    [ -n "$rep" ] && grep -qs -e 'Bericht (unfertig)' -e 'BERGUNG AUS DEM LOG' -e 'API failed after .* retries' "$rep" && rep=""
    if [ -n "$rep" ]; then
      log "$POST ok_ohne_ledger ${dt}s ($st) — Bericht $(basename "$rep"), Zeile entfernt"
      remove_line "$POST"; ok=$((ok+1)); fails=0
      echo "$(date '+%F %T') $POST ok_ohne_ledger $st $rep" >> "$BASE/BEFUNDE-ledger-luecke.txt" 2>/dev/null || true
      rm -rf "$LOCK"; continue
    fi
  fi
  if [ "$st" = "ok" ] || [ "$st" = "ok_aus_log" ]; then
    log "$POST ok ${dt}s — Zeile entfernt"
    remove_line "$POST"; ok=$((ok+1)); fails=0
  else
    log "$POST NICHT ok ${dt}s status=$st rc=$rc — ans Ende"
    move_to_end "$POST"; bad+=("$POST:$st"); fails=$((fails+1))
  fi
  rm -rf "$LOCK"
  if [ "$fails" -ge "$MAX_FAIL" ]; then
    log "ABBRUCH: $fails Fehlschlaege in Folge (zuletzt $POST=$st)"
    break
  fi
done

log "fertig: $ok ok, ${#bad[@]} nicht ok"
[ "${#bad[@]}" -gt 0 ] && log "nicht ok: ${bad[*]}"
n_left=$(grep -vcE '^\s*(#|$)' "$FILE" 2>/dev/null || echo 0); log "noch offen: ${n_left//[^0-9]/}"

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
