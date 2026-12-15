#!/bin/bash
# kette_nachmessung_waechter.sh
# Zweck: findet Posten, die einen Gewinner ausgerufen haben, aber KEINEN baubaren Patch
#        hinterlassen (oder nie am Pfeiler gemessen wurden) — die Luecke, durch die fuenf
#        Posten in der Nacht vom 03./04.12. still durchgefallen sind.
#
# Schreibt nur eine Liste. Aendert nichts, baut nichts, misst nichts.
# Aufruf:  kette_nachmessung_waechter.sh [--still]
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib_env.sh"
set -u
KETTE="$CHAIN_RUN_DIR/kette"
OUT="$CHAIN_RUN_DIR/nachmessung-offen.txt"
TMP="$OUT.tmp"
: > "$TMP"

# Posten, deren Report einen Gewinner nennt
for rep in "$KETTE"/A*/w1.md; do
    [ -s "$rep" ] || continue
    post=$(basename "$(dirname "$rep")")
    dir=$(dirname "$rep")

    # Nur die Kernel-Kampagne ab A145 (dort gilt die Artefakt-Regel;
    # frueher wurden Posten ueber Flags/Ledger abgeschlossen, das ist eine andere Klasse)
    num=${post#A}; num=$((10#${num:-0}))
    [ "$num" -lt 140 ] && continue
    # noch in der Queue = laeuft oder wartet -> kein Befund
    grep -qx "$post" "$CHAIN_RUN_DIR/kette_queue.txt" 2>/dev/null && continue

    # Nur echte Arbeit: der Posten muss Kandidaten oder Zahlen nennen
    k=$(grep -icE 'cand-|kandidat|P-[0-9a-f]{4}' "$rep" 2>/dev/null); k=${k:-0}
    [ "$k" -eq 0 ] && continue
    # schon eingebaut / adoptiert -> erledigt
    done_=$(grep -icE 'eingebaut|adoptiert|E2E-AR gemessen' "$rep" 2>/dev/null); done_=${done_:-0}
    [ "$done_" -gt 0 ] && continue
    # nicht nachbaubar -> bewusst abgelegt
    nb=$(grep -icE 'nicht nachbaubar|kein Gewinner belegbar' "$rep" 2>/dev/null); nb=${nb:-0}
    [ "$nb" -gt 0 ] && continue

    p=$(find "$dir" "$(dirname "$dir")" -maxdepth 3 -name '*.patch' 2>/dev/null | head -1)
    if [ -n "$p" ]; then
        # Patch liegt vor, aber wurde er auch eingebaut?
        e=$(grep -icE 'eingebaut|adoptiert|in Produktion|Produktion laeuft' "$rep" 2>/dev/null); e=${e:-0}
        r=$(grep -icE 'abgelehnt|verworfen|zurueckgebaut|kein Adopt|nicht adoptier' "$rep" 2>/dev/null); r=${r:-0}
        if [ "$e" -eq 0 ] && [ "$r" -eq 0 ]; then
            echo "$post  GEWINNER MIT PATCH, NICHT EINGEBAUT   $p" >> "$TMP"
        fi
        continue
    fi
    if [ -z "$p" ]; then
        # an der ABGESCHAFFTEN Schwelle gescheitert?
        g=$(grep -icE 'gate 0,3|gate 0,1|Gate \(Phase|E2E-AR >= 0,3|unter dem Gate' "$rep" 2>/dev/null); g=${g:-0}
        if [ "$g" -gt 0 ]; then
            echo "$post  ALTE SCHWELLE, KEIN PATCH   $dir" >> "$TMP"
        else
            echo "$post  KANDIDAT OHNE PATCH        $dir" >> "$TMP"
        fi
    fi
done

# Zusaetzlich: Kandidaten, die im Report "noch nicht gemessen" sagen
for rep in "$KETTE"/A*/w1.md; do
    [ -s "$rep" ] || continue
    post=$(basename "$(dirname "$rep")")
    if grep -qiE 'noch nicht gemessen|nicht am pfeiler|ohne messung nicht entscheidbar' "$rep"; then
        grep -qi "^$post  GEWINNER OHNE PATCH" "$TMP" 2>/dev/null && continue
        echo "$post  GEWINNER OHNE E2E     $(dirname "$rep")" >> "$TMP"
    fi
done

# je Posten nur eine Zeile (die erste, strengere Einordnung gewinnt)
awk '!seen[$1]++' "$TMP" > "$TMP.u" && mv "$TMP.u" "$TMP"
sort -k1,1 -o "$TMP" "$TMP"
mv "$TMP" "$OUT"
n=$(wc -l < "$OUT")
[ "${1:-}" = "--still" ] || { echo "Nachmessung offen: $n"; cat "$OUT"; }
exit 0
