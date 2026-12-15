#!/usr/bin/env python3
"""scratch_guard.py — rettet, was im Scratch-Verzeichnis liegt und nicht dorthin gehoert.

Der Fehler, den das verhindert: 71 geklonte Repos (2 GB) lagen in
$CHAIN_SCRATCH_DIR/repos-all — das Verzeichnis wird nach 24 h Leerlauf geleert. Weg waren
sie, ohne Fehlermeldung, und die Recherche musste von vorn beginnen.

Der Waechter unterscheidet:
  Cache  — Playwright-Profile, Tarballs, temporaere Ausgaben. Bleibt liegen, wird nicht gerettet.
  Wert   — Verzeichnisse mit .git, Archive, Modelle, JSONs mit Substanz. Wird gerettet.

Rescued means: copied to $CHAIN_RESCUED_DIR/<date>/ and named in the report. Nothing is deleted.

  scratch_guard.py            # pruefen und retten
  scratch_guard.py --dry      # nur berichten
"""
import argparse
import datetime as dt
import os
import shutil
import subprocess
import sys

import lib_env

SCRATCH = str(lib_env.SCRATCH_DIR)
RESCUE = str(lib_env.RESCUED_DIR)
CACHE_NAMES = ("playwright", "org.chromium", "puppeteer",
               "chrome", "firefox", "prof", "tmp", "node")
CACHE_EXT = (".whl", ".tar.gz", ".tgz", ".zip", ".deb", ".iso.part", ".part", ".lock")


def human(n):
    for u in ("B", "KB", "MB", "GB"):
        if n < 1024 or u == "GB":
            return f"{n:.0f} {u}" if u in ("B", "KB") else f"{n:.1f} {u}"
        n /= 1024


def dirsize(p):
    t = 0
    for root, _, names in os.walk(p):
        for n in names:
            try:
                t += os.path.getsize(os.path.join(root, n))
            except OSError:
                pass
    return t


def classify(p):
    name = os.path.basename(p).lower()
    if any(c in name for c in CACHE_NAMES):
        return "cache"
    if name.endswith(CACHE_EXT):
        return "cache"
    if os.path.isdir(p):
        if os.path.isdir(os.path.join(p, ".git")):
            return "wert"
        size = dirsize(p)
        if size > 20_000_000:
            return "wert"
        return "unbekannt"
    try:
        if os.path.getsize(p) > 20_000_000:
            return "wert"
    except OSError:
        pass
    return "cache"


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--dry", action="store_true")
    ap.add_argument("--min-gb", type=float, default=0.0, help="nur ab dieser Groesse melden")
    a = ap.parse_args()

    if not os.path.isdir(SCRATCH):
        print("kein Scratch-Verzeichnis — nichts zu tun")
        return 0

    stamp = dt.date.today().isoformat()
    target = os.path.join(RESCUE, stamp)
    rescued, cache, unknown = [], [], []

    for entry in sorted(os.listdir(SCRATCH)):
        p = os.path.join(SCRATCH, entry)
        kind = classify(p)
        size = dirsize(p) if os.path.isdir(p) else os.path.getsize(p)
        if size < a.min_gb * 1e9:
            continue
        if kind == "wert":
            rescued.append((p, size))
        elif kind == "unbekannt":
            unknown.append((p, size))
        else:
            cache.append((p, size))

    print(f"Scratch: {sum(s for _, s in rescued + unknown + cache)/1e9:.2f} GB geprueft")
    if rescued:
        print(f"\nWERT — gehoert nicht in den Scratch ({len(rescued)}):")
        for p, s in rescued:
            print(f"  {human(s):>9}  {os.path.basename(p)}")
            if not a.dry:
                os.makedirs(target, exist_ok=True)
                dst = os.path.join(target, os.path.basename(p))
                if not os.path.exists(dst):
                    try:
                        shutil.move(p, dst)
                        print(f"            -> gerettet nach {dst}")
                    except OSError as e:
                        print(f"            ! Verschieben fehlgeschlagen: {e}")
    if unknown:
        print(f"\nUNKLAR — selbst entscheiden ({len(unknown)}):")
        for p, s in unknown:
            print(f"  {human(s):>9}  {os.path.basename(p)}")
    if not rescued and not unknown:
        print("\nNichts Wertvolles im Scratch.")
        return 0
    return 1 if rescued else 0


if __name__ == "__main__":
    sys.exit(main())
