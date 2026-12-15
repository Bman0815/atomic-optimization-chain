#!/bin/bash
# neue_aufgabe.sh — legt eine neue Aufgabe an und haengt sie an die Kette (Nutzer 07.12.).
#
#   neue_aufgabe.sh "<Titel>" "<ein Satz Auftrag>" "<erwartete Wirkung, z.B. -1,2 ms/Token>"
#
# Ausgabe: die neue ID (z.B. A262). Race-sicher (flock), Nummer = hoechste vorhandene + 1.
# Grenzen: Queue-Deckel FOLGE_MAX_QUEUE (Default 30); ist die Queue voll, wird die Datei
# trotzdem angelegt, aber NICHT eingereiht (die ID wird mit "nicht_eingereiht" ausgegeben).
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib_env.sh"
set -u
TITEL="${1:-}"
AUFTRAG="${2:-}"
WIRKUNG="${3:-}"
[ -n "$TITEL" ] && [ -n "$AUFTRAG" ] || { echo "Aufruf: neue_aufgabe.sh \"<Titel>\" \"<Auftrag>\" \"<Wirkung>\"" >&2; exit 2; }

TASKS="${TASKS:-$CHAIN_TASKS_DIR}"
QUEUE="${QUEUE_FILE:-$CHAIN_RUN_DIR/kette_queue.txt}"
LOCK="$TASKS/.nummer.lock"
CAP="${FOLGE_MAX_QUEUE:-30}"

exec 9>"$LOCK"
flock 9

NEXT=$(ls "$TASKS" 2>/dev/null | grep -oE '^A[0-9]{3}\.md$' | grep -oE '[0-9]{3}' | sort -n | tail -1)
NEXT=$(printf 'A%03d' $(( 10#${NEXT:-0} + 1 )))
F="$TASKS/$NEXT.md"
while [ -e "$F" ]; do NEXT=$(printf 'A%03d' $(( 10#${NEXT#A} + 1 ))); F="$TASKS/$NEXT.md"; done

cat > "$F" <<EOF
# $NEXT — $TITEL

## Auftrag in einem Satz

$AUFTRAG

## Erwartete Wirkung

$WIRKUNG

## Herkunft

Selbst gestellt von einem Worker (Kette, 07.12.). Wenn dieser Posten selbst neue Fragen aufwirft:
\`scripts/neue_aufgabe.sh "<Titel>" "<Auftrag>" "<Wirkung>"\` und die ID in die FOLGE-Zeile schreiben.

## WHATS / WHERES / HOWS / WHYS (Pflicht, 4 Zeilen - der Auftrag an den Worker)

- WHAT:   <was genau gebaut oder gemessen wird, in einem Satz>
- WHERE:  <welche Datei:Zeile, welcher Pfad, welche Maschine>
- HOW:    <der Mechanismus, VOR der Umsetzung festgelegt>
- WHY:    <die Zahl, die zaehlt, und wodurch sie belegt wird>

## Recherche-Pflicht

Ein blockiertes Ergebnis ist kein Ergebnis. Erst Archiv ($CHAIN_DOCS_DIR, $CHAIN_JOURNAL_DIR,
$CHAIN_DOCS_DIR/), dann Web/GitHub; den besten Treffer bis file:line zerlegen, mit unserem Pfad
vergleichen, Besseres uebernehmen und zitieren (repo@commit, file:line). Pflichtzeile
\`SCOUT: <repo>@<commit> — <Mechanismus> — <ihre Zahl> — <Urteil>\` oder \`SCOUT: none\` mit Suchliste.

## Ausgabeformat (Pflicht)

\`\`\`
## VORGESCHICHTE
Versuche zu diesem Mechanismus: A<id> <Urteil> (Datei) · bereits geloest: <was> <Zahl> (A<id>)
gescheitert und warum: <Teil> <Grund> (A<id>) · mein Teil, getrennt: <was ich allein messe>
## NUMBERS
## VERDICT
## ADOPTION
ADOPTION: ja|nein · GRUND · PATCH
## BELEG
je Messung ein Block, kanonisch (Felder in $CHAIN_DOCS_DIR/BELEG-FORMAT.md):
B1 | mechanism= | what= | where= | how= | before= | after= | delta=
   | hardware= | model= | workload= | bit_exact= | verdict= | source= | date= | raw= | external=
## FOLGE
neue Fragen als A<Nummer> nennen (vorher mit neue_aufgabe.sh anlegen)
\`\`\`

## Regeln

\`\`\`
- Ein Parameter je Arm, Kontrolle mitmessen, jede Zahl traegt ihren Zustand.
- Layout immer nennen (Anchor-Layout aus STATE.md nennen).
- Pflichtzeilen: SCOUT:, ADOPTION:, OFFEN:
\`\`\`
EOF

N=$(wc -l < "$QUEUE" 2>/dev/null || echo 0)
BACKLOG="${BACKLOG_FILE:-$CHAIN_RUN_DIR/kette_backlog.txt}"
# Nutzer 12.12.: "starte keine neuen mehr" — solange die Flagge steht, geht jeder Fund in den
# Rueckstand, nicht in die Warteschlange. Der laufende Posten wird nicht angefasst.
if [ -e "$CHAIN_RUN_DIR/KETTE_PAUSIERT" ]; then
  grep -qx "$NEXT" "$BACKLOG" 2>/dev/null || echo "$NEXT" >> "$BACKLOG"
  echo "$NEXT rueckstand (Kette pausiert: $CHAIN_RUN_DIR/KETTE_PAUSIERT)"
  exit 0
fi
if [ "$N" -ge "$CAP" ]; then
  # Deckel erreicht: NICHT verlieren, sondern in den Rueckstand schreiben. kette_queue_sort.sh
  # zieht von dort nach, sobald Platz ist. (Fehler 08.12.: A310/A365 waren angelegt, aber nie
  # eingereiht und damit unsichtbar — genau so verschwindet Arbeit.)
  grep -qx "$NEXT" "$BACKLOG" 2>/dev/null || echo "$NEXT" >> "$BACKLOG"
  echo "$NEXT rueckstand (Queue $N Zeilen, Deckel $CAP -> $BACKLOG)"
else
  grep -qx "$NEXT" "$QUEUE" 2>/dev/null || echo "$NEXT" >> "$QUEUE"
  echo "$NEXT"
fi
