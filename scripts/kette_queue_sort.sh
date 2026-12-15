#!/bin/bash
# kette_queue_sort.sh — raeumt erledigte Posten aus der Queue und sortiert nach Prioritaet.
# Erledigt = Bericht existiert und ist > 3 KB (Stubs zaehlen nicht).
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib_env.sh"
set -u
Q="$CHAIN_RUN_DIR/kette_queue.txt"
BASE="$CHAIN_RUN_DIR/kette"
PRIO="${1:-}"                      # optional: "A285 A283 A284" vorne einsortieren
mapfile -t CUR < "$Q"
declare -A SEEN
out=()
for p in "${CUR[@]}"; do
  [ -z "$p" ] && continue
  [ -n "${SEEN[$p]:-}" ] && continue
  f="$BASE/$p/w1.md"
  L="$BASE/$p/ledger.jsonl"
  # erledigt NUR, wenn der Ledger des Postens "ok" meldet (ein fruehes "ADOPTION: nein" im Bericht
  # heisst "noch nicht gemessen", nicht "fertig" — sonst verschwinden laufende Postens aus der Queue)
  if [ -s "$L" ] && grep -qE '"status": *"ok' "$L" 2>/dev/null; then continue; fi
  SEEN[$p]=1; out+=("$p")
done
# Rueckstand nachziehen: Posten, die am Deckel haengen blieben (neue_aufgabe.sh schreibt sie nach
# $CHAIN_RUN_DIR/kette_backlog.txt). Sie kommen ans Ende der Queue, damit nichts unsichtbar wird.
BACKLOG="$CHAIN_RUN_DIR/kette_backlog.txt"
if [ -s "$BACKLOG" ]; then
  keep=()
  while read -r b; do
    [ -z "$b" ] && continue
    L="$BASE/$b/ledger.jsonl"
    if [ -s "$L" ] && grep -qE '"status": *"ok' "$L" 2>/dev/null; then continue; fi   # inzwischen erledigt
    hit=0; for q in "${out[@]}"; do [ "$q" = "$b" ] && hit=1; done
    if [ $hit = 0 ]; then out+=("$b"); else keep+=("$b"); fi
  done < "$BACKLOG"
  printf '%s\n' "${keep[@]}" > "$BACKLOG" 2>/dev/null || : > "$BACKLOG"
fi

# Prioritaet vorne
if [ -n "$PRIO" ]; then
  pre=(); rest=()
  for p in $PRIO; do
    L="$BASE/$p/ledger.jsonl"
    if [ -s "$L" ] && grep -qE '"status": *"ok' "$L" 2>/dev/null; then continue; fi
    pre+=("$p")
  done
  for p in "${out[@]}"; do
    skip=0; for q in "${pre[@]}"; do [ "$p" = "$q" ] && skip=1; done
    [ $skip = 0 ] && rest+=("$p")
  done
  out=("${pre[@]}" "${rest[@]}")
fi
printf '%s\n' "${out[@]}" > "$Q"
echo "Queue: ${#out[@]} Posten"; printf '%s ' "${out[@]}"; echo
