#!/usr/bin/env python3
"""journal.py — das Arbeitsjournal. Chronologisch, durchsuchbar, ins Gedaechtnis gespiegelt.

Warum es das braucht: Memory ist ein knappes Register (Fakten, Praeferenzen), Chroma ist ein
Haufen Text (39k Projekt-Chunks, Papers). Beides hat **keinen Zeitverlauf**. Die Frage
„was war am Dienstag der Stand, und warum haben wir X verworfen" beantwortet keins von beiden
— dafuer braucht es eine Chronik.

Format: eine Datei je Monat, Eintraege neueste unten, **append-only** (nie umschreiben).

  ## 14:32 — Titel
  - Kontext: worum ging es
  - Befund: was kam raus (Zahl, mit Quelle)
  - Entscheidung: was gilt jetzt, und warum
  - Offen: was wartet
  - Dateien: pfade/commits

Aufrufe:
  journal.py add "Titel" -m "freier Text"     # Eintrag schreiben (auch aus stdin mit -)
  journal.py add - <<'EOF' ... EOF
  journal.py recent [n]                       # letzte n Eintraege
  journal.py search "begriff"                 # Volltextsuche, neueste zuerst
  journal.py index                            # Journal in Chroma spiegeln (Collection journal)

Interpreter: any python3; only `index` needs chromadb installed (or VIRTUAL_ENV).
"""
import argparse
import datetime as dt
import json
import os
import re
import subprocess
import sys

import lib_env

JOURNAL = str(lib_env.JOURNAL_DIR)
RAG = str(lib_env.RUN_DIR / "rag" / "chroma")
COLL = "journal"


def path_for(d=None):
    d = d or dt.date.today()
    return os.path.join(JOURNAL, d.strftime("%Y-%m.md"))


def ensure():
    os.makedirs(JOURNAL, exist_ok=True)


def entries(text):
    """Zerlegt eine JournAL-Datei in (datum, uhrzeit, titel, body)."""
    out = []
    cur = None
    for line in text.splitlines():
        m = re.match(r"^## (?:(\d{2}\.\d{2})\.?\s+)?(\d{2}:\d{2})\s*[—–-]\s*(.*)$", line)
        if m:
            if cur:
                out.append(cur)
            cur = {"day": m.group(1) or "", "time": m.group(2),
                   "title": m.group(3).strip(), "body": []}
        elif cur is not None:
            cur["body"].append(line)
    if cur:
        out.append(cur)
    return out


def cmd_add(a):
    ensure()
    text = a.message if a.message is not None else ""
    if text in ("-", ""):
        text = sys.stdin.read()
    text = text.strip()
    if not text:
        sys.exit("kein Text")
    now = dt.datetime.now()
    if getattr(a, "date", None):
        day = dt.date.fromisoformat(a.date)
    else:
        day = now.date()
    p = path_for(day)
    new = not os.path.exists(p)
    with open(p, "a", encoding="utf-8") as f:
        if new:
            f.write(f"# Journal {now.strftime('%B %Y')}\n")
        f.write(f"\n## {day:%d.%m.} {now:%H:%M} — {a.title}\n")
        for line in text.splitlines():
            f.write(("  " + line if not line.startswith((" ", "-", "#")) else line) + "\n")
    print(f"angehaengt: {p} ({now:%H:%M} — {a.title})")
    return 0


def all_entries():
    ensure()
    out = []
    for fn in sorted(os.listdir(JOURNAL), reverse=True):
        if not fn.endswith(".md") or fn.lower() == "readme.md":
            continue        # README enthaelt das Format-Beispiel, das sonst als Eintrag zaehlt
        month = fn[:-3]
        with open(os.path.join(JOURNAL, fn), encoding="utf-8") as f:
            for e in entries(f.read()):
                out.append({"month": month, **e})
    return out


def cmd_recent(a):
    for e in all_entries()[:a.n]:
        print(f"\n{e['month']} {e.get('day','')} {e['time']} — {e['title']}")
        for line in [l for l in e["body"] if l.strip()][:8]:
            print("  " + line.strip())
    return 0


def cmd_search(a):
    pat = re.compile(a.query, re.I)
    hits = 0
    for e in all_entries():
        blob = e["title"] + "\n" + "\n".join(e["body"])
        if pat.search(blob):
            hits += 1
            print(f"\n>>> {e['month']} {e['time']} — {e['title']}")
            for line in e["body"]:
                if pat.search(line):
                    print("    " + line.strip()[:200])
    print(f"\n{hits} Eintraege mit „{a.query}“")
    return 0 if hits else 1


def cmd_index(a):
    import chromadb
    c = chromadb.PersistentClient(path=RAG)
    col = c.get_or_create_collection(COLL, metadata={"hnsw:space": "cosine"})
    docs, ids, metas = [], [], []
    for e in all_entries():
        body = "\n".join(l.strip() for l in e["body"] if l.strip())
        if len(body) < 40:
            continue
        eid = f"{e['month']}:{e['time']}:{e['title'][:40]}"
        docs.append(f"{e['month']} {e['time']} — {e['title']}\n{body}")
        ids.append(re.sub(r"[^A-Za-z0-9:_-]", "_", eid))
        metas.append({"month": e["month"], "time": e["time"], "title": e["title"][:120]})
    if not docs:
        print("nichts zu indizieren")
        return 0
    seen, keep = set(), []
    for i, (d, i2, m) in enumerate(zip(docs, ids, metas)):
        if i2 in seen:
            i2 = f"{i2}_{i}"
        seen.add(i2)
        keep.append((i2, d, m))
    col.upsert(ids=[k[0] for k in keep], documents=[k[1] for k in keep],
               metadatas=[k[2] for k in keep])
    print(f"indiziert: {len(keep)} Eintraege | Collection '{COLL}': {col.count()}")
    return 0


def main():
    ap = argparse.ArgumentParser()
    sub = ap.add_subparsers(dest="cmd", required=True)
    a1 = sub.add_parser("add")
    a1.add_argument("title")
    a1.add_argument("-m", "--message")
    a1.add_argument("--date", help="Tag des Eintrags (YYYY-MM-DD), Standard heute")
    a1.set_defaults(fn=cmd_add)
    a2 = sub.add_parser("recent")
    a2.add_argument("n", nargs="?", type=int, default=3)
    a2.set_defaults(fn=cmd_recent)
    a3 = sub.add_parser("search")
    a3.add_argument("query")
    a3.set_defaults(fn=cmd_search)
    a4 = sub.add_parser("index")
    a4.set_defaults(fn=cmd_index)
    a = ap.parse_args()
    return a.fn(a)


if __name__ == "__main__":
    sys.exit(main())
