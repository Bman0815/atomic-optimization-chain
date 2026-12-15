#!/usr/bin/env python3
"""erfahrung.py — Erfahrungsregister: Situation -> Versuch -> Urteil.

Das Journal sagt, **was passiert ist** (Chronik). Das hier sagt, **was ich daraus gelernt habe**,
und zwar so, dass es beim naechsten Mal gefunden wird:

    Situation:  Wiederkehrende Lage, in Worten, wie sie mir begegnet
    Versuch:    was ich konkret getan habe
    Ergebnis:   was messbar herauskam (Zahl, Fehler, Ausgabe)
    Urteil:     worked | partial | failed | dead-end
    Warum:      der Mechanismus - warum hat es funktioniert oder nicht
    Beleg:      Datei, Commit, Messung, URL
    Refs:       Pfade zum Nachlesen

**Das Urteil ist Pflicht.** Ein Merkposten ohne Urteil ist eine Notiz, kein Lernen.
`dead-end` ist der wertvollste Eintrag: er verhindert, dass derselbe Irrweg zweimal gegangen wird.

Ablage: $CHAIN_JOURNAL_DIR/erfahrung.jsonl (eine Zeile je Eintrag, append-only)
Suche:  Volltext (immer) + Chroma-Collection `erfahrung` (semantisch, optional)

Aufrufe:
  erfahrung.py add --situation "..." --versuch "..." --ergebnis "..." \\
                   --urteil worked|partial|failed|dead-end --warum "..." [--beleg "..."]
  erfahrung.py search "prefill kernel"      # exact text, newest first
  erfahrung.py query "decode stalls below 20 tok/s"    # semantic (Chroma)
  erfahrung.py list [--urteil failed] [n]
  erfahrung.py index                        # JSONL -> Chroma spiegeln

Wann schreiben (Regel, siehe Skill fehler-register):
  - nach jedem abgeschlossenen Versuch, ob gelungen oder nicht
  - nach jedem gescheiterten Ansatz SOFORT, solange der Grund bekannt ist
  - vor einem neuen Versuch: erst `query`/`search`, nie blind wiederholen

Interpreter: python3 for add/search/list; query/index need an interpreter with chromadb
  (set ERFAHRUNG_PY=/path/to/python, else your active VIRTUAL_ENV is used).
"""
import argparse
import datetime as dt
import json
import os
import re
import sys

import lib_env
STORE = str(lib_env.JOURNAL_DIR / "erfahrung.jsonl")
RAG = str(lib_env.RUN_DIR / "rag" / "chroma")
COLL = "erfahrung"


def _reexec_with_venv_if_needed():
    """Chroma liegt nur im RAG-venv. Wer mit dem System-python3 aufruft, wird transparent
    umgehaengt — sonst scheitert `query`/`index` an ModuleNotFoundError (26.11. zweimal passiert)."""
    try:
        import chromadb  # noqa: F401
        return True
    except ModuleNotFoundError:
        pass
    venv = os.environ.get("ERFAHRUNG_PY", "")
    if not venv and os.environ.get("VIRTUAL_ENV"):
        venv = os.path.join(os.environ["VIRTUAL_ENV"], "bin", "python")
    if venv and os.path.exists(venv) and os.path.realpath(sys.executable) != os.path.realpath(venv):
        os.execv(venv, [venv, os.path.abspath(__file__)] + sys.argv[1:])
    return False
URTEILE = ("worked", "partial", "failed", "dead-end")


def load():
    if not os.path.exists(STORE):
        return []
    out = []
    with open(STORE, encoding="utf-8") as f:
        for line in f:
            line = line.strip()
            if line:
                try:
                    out.append(json.loads(line))
                except json.JSONDecodeError:
                    pass
    return out


def save(rec):
    os.makedirs(os.path.dirname(STORE), exist_ok=True)
    with open(STORE, "a", encoding="utf-8") as f:
        f.write(json.dumps(rec, ensure_ascii=False) + "\n")


def fmt(r, verbose=True):
    icon = {"worked": "OK  ", "partial": "TEIL", "failed": "FEHL", "dead-end": "SACK"}.get(
        r.get("urteil"), "?   ")
    head = f"{icon} {r.get('datum','')}  {r['situation'][:110]}"
    if not verbose:
        return head
    lines = [head, f"      Versuch:  {r.get('versuch','')}",
             f"      Ergebnis: {r.get('ergebnis','')}"]
    if r.get("warum"):
        lines.append(f"      Warum:    {r['warum']}")
    if r.get("beleg"):
        lines.append(f"      Beleg:    {r['beleg']}")
    return "\n".join(lines)


def cmd_add(a):
    if a.urteil not in URTEILE:
        sys.exit(f"urteil muss eines von {URTEILE} sein")
    rec = {"datum": dt.datetime.now().strftime("%Y-%m-%d %H:%M"),
           "situation": a.situation.strip(), "versuch": a.versuch.strip(),
           "ergebnis": a.ergebnis.strip(), "urteil": a.urteil,
           "warum": (a.warum or "").strip(), "beleg": (a.beleg or "").strip(),
           "refs": [x.strip() for x in (a.refs or "").split(",") if x.strip()]}
    save(rec)
    print(f"erfasst [{rec['urteil']}]: {rec['situation'][:90]}")
    return 0


def cmd_search(a):
    pat = re.compile(a.query, re.I)
    hits = [r for r in load()
            if pat.search(" ".join(str(r.get(k, "")) for k in
                                   ("situation", "versuch", "ergebnis", "warum", "beleg")))]
    for r in reversed(hits):
        print(fmt(r) + "\n")
    print(f"{len(hits)} Treffer")
    return 0 if hits else 1


def cmd_list(a):
    recs = load()
    if a.urteil:
        recs = [r for r in recs if r.get("urteil") == a.urteil]
    for r in recs[-a.n:][::-1]:
        print(fmt(r, verbose=False))
    print(f"\n{len(recs)} Eintraege" + (f" (urteil={a.urteil})" if a.urteil else ""))
    return 0


def cmd_query(a):
    import chromadb
    c = chromadb.PersistentClient(path=RAG)
    try:
        col = c.get_collection(COLL)
    except Exception:                                   # noqa: BLE001
        sys.exit("Collection 'erfahrung' fehlt — erst `erfahrung.py index` laufen lassen")
    res = col.query(query_texts=[a.query], n_results=min(a.n, max(1, col.count())))
    for doc, meta, dist in zip(res["documents"][0], res["metadatas"][0], res["distances"][0]):
        print(f"--- {1-dist:.2f}  [{meta.get('urteil')}] {meta.get('datum','')}")
        print(doc[:600] + "\n")
    return 0


def cmd_index(a):
    import chromadb
    c = chromadb.PersistentClient(path=RAG)
    col = c.get_or_create_collection(COLL, metadata={"hnsw:space": "cosine"})
    recs = load()
    if not recs:
        print("nichts zu indizieren")
        return 0
    ids, docs, metas = [], [], []
    for i, r in enumerate(recs):
        doc = (f"Situation: {r.get('situation','')}\nVersuch: {r.get('versuch','')}\n"
               f"Ergebnis: {r.get('ergebnis', r.get('urteil',''))}\nUrteil: {r.get('urteil','')}\nWarum: {r.get('warum','')}")
        ids.append(f"e{i:05d}")
        docs.append(doc)
        metas.append({"urteil": r.get("urteil", ""), "datum": r.get("datum", "")})
    col.upsert(ids=ids, documents=docs, metadatas=metas)
    print(f"indiziert: {len(ids)} Eintraege | Collection '{COLL}': {col.count()}")
    return 0


def main():
    ap = argparse.ArgumentParser()
    sub = ap.add_subparsers(dest="cmd", required=True)
    s = sub.add_parser("add")
    for f in ("situation", "versuch", "ergebnis", "urteil", "warum", "beleg", "refs"):
        s.add_argument(f"--" + f, required=(f in ("situation", "versuch", "ergebnis", "urteil")))
    s.set_defaults(fn=cmd_add)
    s = sub.add_parser("search")
    s.add_argument("query")
    s.set_defaults(fn=cmd_search)
    s = sub.add_parser("query")
    s.add_argument("query")
    s.add_argument("-n", type=int, default=5)
    s.set_defaults(fn=cmd_query)
    s = sub.add_parser("list")
    s.add_argument("n", nargs="?", type=int, default=10)
    s.add_argument("--urteil")
    s.set_defaults(fn=cmd_list)
    s = sub.add_parser("index")
    s.set_defaults(fn=cmd_index)
    a = ap.parse_args()
    if a.cmd in ("query", "index"):
        if not _reexec_with_venv_if_needed():
            if a.cmd == "index":
                print("chromadb is not installed — pip install chromadb or set ERFAHRUNG_PY", file=sys.stderr)
                return 1
            print("chromadb is not installed — falling back to exact-text search", file=sys.stderr)
            return cmd_search(a)
    return a.fn(a)


if __name__ == "__main__":
    sys.exit(main())
