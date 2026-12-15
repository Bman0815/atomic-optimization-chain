#!/usr/bin/env python3
"""mi_preflight.py — local pre/post-measurement, map, gap and binary-gate checks.

Runs 100% locally on the target machine using config/chain.env (no SSH, no external services).

Subcommands:
  pre [--posten ID]          before a measurement round: lock free/ours, STATE.md present,
                             target tree clean (if it is a git repo), server health
                             (when SERVE_HEALTH_URL is set)
  state                      STATE.md present and non-empty
  map <rundendir>            before a kernel/change build: MAP.md has the mandatory fields
  post [ledger.jsonl]        after a round: >= 4 arms, empty arm near its reference, mode A/B
                             pairs, arm-equal sha (<= 3 salts), optional KANON + slot gates,
                             SYNTH rows with gap_us >= GAP_MIN_US
  gap <log> [...] [--min N] [--allow-hot-ok]
  gap --selftest             9 synthetic cases: 6 must be RED, 3 GREEN
  vgpr [args...]             run VGPR_GATE_CMD when configured (else SKIP)

Exit 0 = all gates green; exit 1 = at least one gate is red (the failing gate is named).
Reads files and config only — it measures nothing.

Config keys (config/chain.env): STATE_ANCHOR_RX, KANON, SERVE_HEALTH_URL, SERVE_EXPECT_SLOTS,
SERVE_LOG_FILE, VGPR_GATE_CMD, LEER_SCHWELLE_MS, GAP_MIN_US, MAP_FIELDS, POST_MS_KEYS.
"""
from __future__ import annotations

import argparse
import json
import re
import subprocess
import sys
import tempfile
from pathlib import Path

import lib_env


def cfg(key: str, default: str = "") -> str:
    return lib_env.get(key, default)


def sh(cmd: str, timeout: int = 25) -> tuple[int, str]:
    try:
        r = subprocess.run(["bash", "-c", cmd], capture_output=True, text=True, timeout=timeout)
        return r.returncode, (r.stdout + r.stderr).strip()
    except Exception as exc:  # noqa: BLE001
        return 1, str(exc)


def check(ok: bool, name: str, detail: str = "") -> bool:
    print(("  OK   " if ok else "  FAIL ") + name + (f" — {detail}" if detail else ""))
    return ok


# ---------------------------------------------------------------- pre
def cmd_pre(args: argparse.Namespace) -> bool:
    ok = True
    print("== PRE ==")
    # 1. Hardware lock
    lockf = lib_env.BOXLOCK_FILE
    if lockf.is_file():
        holder = lockf.read_text(encoding="utf-8", errors="ignore").strip()
        my = (args.posten or "").strip().lower()
        mine = bool(my) and my in holder.lower()
        if holder and not mine:
            ok &= check(False, "lock held by another task", f"{holder} — do not measure")
        elif holder:
            check(True, "lock belongs to this task", holder[:80])
        else:
            check(True, "lock free")
    else:
        check(True, "lock free")

    # 2. STATE.md
    ok &= check(lib_env.STATE_FILE.is_file(), "STATE.md present", str(lib_env.STATE_FILE))
    rx = cfg("STATE_ANCHOR_RX", "")
    if rx and lib_env.STATE_FILE.is_file():
        txt = lib_env.STATE_FILE.read_text(encoding="utf-8", errors="replace")
        m = re.search(rx, txt, re.M)
        ok &= check(bool(m), "STATE.md matches STATE_ANCHOR_RX",
                    (m.group(0)[:60] if m else "pattern not found"))

    # 3. Target tree clean (only if it is a git repository)
    eng = lib_env.ENGINE_DIR
    if (eng / ".git").exists():
        rc, dirty = sh(f"git -C {str(eng)!r} status --porcelain | head -5")
        ok &= check(rc == 0 and not dirty, "target git tree clean", dirty[:120] if dirty else "")
    else:
        print(f"  INFO  no git repo at {eng} — tree check skipped")

    # 4. Optional server health
    hurl = cfg("SERVE_HEALTH_URL", "")
    if hurl:
        rc, _ = sh(f"curl -sf -m 4 {hurl!r} >/dev/null")
        ok &= check(rc == 0, f"server health ({hurl})")

    return ok


def cmd_state(_args: argparse.Namespace) -> bool:
    print("== STATE ==")
    ok = lib_env.STATE_FILE.is_file() and lib_env.STATE_FILE.stat().st_size > 0
    check(ok, "STATE.md present and non-empty", str(lib_env.STATE_FILE))
    return ok


# ---------------------------------------------------------------- map
DEFAULT_MAP_FIELDS = "what,where,how,why,live_kernel,synth_kernel"


def cmd_map(args: argparse.Namespace) -> bool:
    print("== MAP ==")
    p = Path(args.rundendir) / "MAP.md"
    ok = check(p.is_file(), "MAP.md exists", str(p))
    if not p.is_file():
        return False
    txt = p.read_text(encoding="utf-8", errors="replace").lower()
    fields = [f.strip().lower() for f in cfg("MAP_FIELDS", DEFAULT_MAP_FIELDS).split(",") if f.strip()]
    missing = [f for f in fields if f not in txt]
    ok &= check(not missing, "MAP mandatory fields",
                ("missing: " + ", ".join(missing)) if missing else "all present")
    return ok


# ---------------------------------------------------------------- gap (numeric)
def gap_scan(text: str, min_us: int, allow_hot_ok: bool = False):
    """Check every result row (us_med=) of a SYNTH log for an explicit pause regime.

    Three error classes: (1) no gap_us= -> regime unknown, not reportable;
    (2) gap_us < min -> continuous-load regime, deltas inflated; (3) wall_us < gap_us ->
    the sleep did not take effect, the row is not what it claims.
    """
    ok = True
    rows = []
    for nr, line in enumerate(text.splitlines(), 1):
        # canonical row: us_med= ... gap_us= ; legacy: "Pause 2000 us: .. | med .."
        legacy = re.search(r"\bPause\s+(\d+)\s+us:.*?\bmed\s+([0-9.]+)", line)
        if legacy:
            line = f"FORM name=pause_{legacy.group(1)}us gap_us={legacy.group(1)} us_med={legacy.group(2)}"
        if not re.search(r"\bus_med=[0-9.]+", line):
            continue
        nm = re.search(r"\bname=(\S+)", line) or re.search(r"\bform=(\S+)", line)
        nm = nm.group(1) if nm else f"line{nr}"
        g = re.search(r"\bgap_us=(-?\d+)", line)
        w = re.search(r"\bwall_us=([0-9.]+)", line)
        if not g:
            rows.append((False, nr, nm, "no gap_us= — regime unknown, not reportable"))
            ok = False
            continue
        gv = int(g.group(1))
        if gv < min_us:
            if allow_hot_ok and "ALLOW_HOT" in line:
                rows.append((True, nr, nm, f"gap_us={gv} < {min_us} (ALLOW_HOT: diagnostic only, do not report)"))
            else:
                rows.append((False, nr, nm, f"gap_us={gv} < {min_us} — continuous-load regime"))
                ok = False
            continue
        if w and float(w.group(1)) < gv:
            rows.append((False, nr, nm, f"wall_us={w.group(1)} < gap_us={gv} — sleep did not take effect"))
            ok = False
            continue
        rows.append((True, nr, nm, f"gap_us={gv}" + (f" wall_us={w.group(1)}" if w else "")))
    if not rows:
        rows.append((False, 0, "-", "no result row (us_med=) found"))
        ok = False
    return ok, rows


def cmd_gap(args: argparse.Namespace) -> bool:
    min_us = args.min if args.min is not None else int(cfg("GAP_MIN_US", "2000"))
    if args.selftest:
        return gap_selftest(min_us)
    if not args.logs:
        print("mi_preflight.py gap <log> [...] [--min N] [--allow-hot-ok] | gap --selftest", file=sys.stderr)
        return False
    ok = True
    for raw in args.logs:
        p = Path(raw)
        ok &= check(p.is_file(), f"log present: {p.name}", str(p))
        if not p.is_file():
            continue
        g_ok, rows = gap_scan(p.read_text(encoding="utf-8", errors="replace"), min_us, args.allow_hot_ok)
        for r_ok, nr, nm, det in rows:
            print(("  OK   " if r_ok else "  FAIL ") + f"{p.name}:{nr} {nm} — {det}")
        ok &= g_ok
    return ok


def gap_selftest(min_us: int) -> bool:
    tmp = Path(tempfile.mkdtemp(prefix="gap_selftest_"))
    files = {
        "hot": "FORM name=kopf gap_us=0 us_med=1254.70 wall_us=1300.0 gbs_med=414.8\n",
        "pause": f"FORM name=kopf gap_us={max(min_us, 2000)} us_med=792.20 wall_us={max(min_us, 2000) + 795.0}\n",
        "nokey": "FORM name=kopf us_first=700.0 us_med=710.0 us_max=720.0\n",
        "shortwall": f"FORM name=kopf gap_us={max(min_us, 2000)} us_med=792.0 wall_us=900.0\n",
        "allowhot": f"FORM name=kopf gap_us={min(500, max(min_us - 1, 1))} ALLOW_HOT us_med=980.8 wall_us=1100.0\n",
        "empty": "only a header, no measurement\n",
        "legacy_hot": "    Pause       0 us: first  1240.12 | min  1200.00 | med  1254.70 | max  1443.00 us\n",
        "legacy_pause": f"    Pause    {max(min_us, 2000)} us: first 793.10 | min 780.10 | med 792.20 | max 801.00 us\n",
    }
    paths = {}
    for k, v in files.items():
        q = tmp / f"{k}.log"
        q.write_text(v, encoding="utf-8")
        paths[k] = q
    expects = [
        ("continuous load gap=0", "hot", False, {}),
        ("pause run gap=min", "pause", True, {}),
        ("no gap_us=", "nokey", False, {}),
        ("wall < gap", "shortwall", False, {}),
        ("ALLOW_HOT without clearance", "allowhot", False, {}),
        ("ALLOW_HOT with --allow-hot-ok", "allowhot", True, {"allow_hot_ok": True}),
        ("legacy 'Pause 0 us'", "legacy_hot", False, {}),
        ("legacy 'Pause min us'", "legacy_pause", True, {}),
        ("empty log", "empty", False, {}),
    ]
    print("== GAP SELFTEST (each verdict is the expectation) ==")
    ok = True
    for name, key, want, kw in expects:
        got, rows = gap_scan(paths[key].read_text(encoding="utf-8"), min_us, **kw)
        good = got == want
        ok &= good
        print(("  OK   " if good else "  FAIL ") + f"{name}: gate={'GREEN' if got else 'RED'} "
              f"(want {'GREEN' if want else 'RED'}) — {rows[0][3]}")
    return ok


# ---------------------------------------------------------------- post
def cmd_post(args: argparse.Namespace) -> bool:
    ledger = Path(args.ledger)
    print("== POST ==")
    if not ledger.is_file():
        check(False, "ledger present", str(ledger))
        return False
    rows = []
    for line in ledger.read_text(encoding="utf-8", errors="replace").splitlines():
        line = line.strip()
        if not line:
            continue
        try:
            rows.append(json.loads(line))
        except json.JSONDecodeError:
            continue
    print(f"== POST: {len(rows)} rows from {ledger} ==")
    ok = check(len(rows) >= 4, "at least 4 arms")

    def val(r, *keys):
        for k in keys:
            for kk in r:
                if kk.lower() == k.lower() and isinstance(r[kk], (int, float)):
                    return float(r[kk])
        return None

    ms_keys = [k.strip() for k in cfg("POST_MS_KEYS", "ms_tok_fine,predicted_ms,fine").split(",") if k.strip()]
    ms = [(r, val(r, *ms_keys)) for r in rows]
    ms = [(r, v) for r, v in ms if v]
    leers = [v for r, v in ms if str(r.get("role", r.get("arm", ""))).lower().startswith(("leer", "empty"))]
    refs = [v for r, v in ms if str(r.get("role", r.get("arm", ""))).lower().startswith("ref")]
    ok &= check(bool(leers), "empty arm present", f"{len(leers)} rows")
    if leers and refs:
        sch = float(cfg("LEER_SCHWELLE_MS", "0.5"))
        d = min(abs(a - b) for a in leers for b in refs)
        ok &= check(d <= sch, f"|empty-ref| <= {sch} ms", f"{d:.4f} ms")

    modes = [str(r.get("mode", r.get("modus", ""))).upper() for r in rows]
    have_mode = sum(1 for m in modes if m in ("A", "B"))
    ok &= check(have_mode >= 2, "mode per arm logged (A/B)", f"{have_mode}/{len(rows)}")
    if have_mode >= 2:
        pairs = sum(1 for i in range(0, len(modes) - 1) if modes[i] == modes[i + 1] and modes[i] in ("A", "B"))
        ok &= check(pairs >= 2, "at least 2 same-mode pairs", str(pairs))

    shas = {str(r.get("full_sha", r.get("sha", ""))) for r in rows}
    shas = {s for s in shas if s and len(s) >= 8}
    ok &= check(len(shas) <= 3, "full_sha arm-equal (max 3 salts)", f"{len(shas)} distinct")

    kanon = cfg("KANON", "")
    if kanon:
        gates = [r for r in rows if str(r.get("gate96", "")).strip()]
        ok &= check(bool(gates) and all(kanon in str(r.get("gate96", "")) for r in gates),
                    "canon gate == " + kanon, f"{len(gates)} rows with gate")
    else:
        print("  INFO  KANON not set — canon gate skipped")

    expect_slots = cfg("SERVE_EXPECT_SLOTS", "")
    if expect_slots.strip().isdigit():
        slots = [val(r, "slots") for r in rows]
        slots = [s for s in slots if s]
        ok &= check(bool(slots) and all(int(s) == int(expect_slots) for s in slots),
                    f"slots == {expect_slots} in all arms", str(sorted(set(slots))[:4]))
    else:
        print("  INFO  SERVE_EXPECT_SLOTS not set — slot gate skipped")

    def raw_ci(r, key):
        for kk in r:
            if kk.lower() == key.lower():
                return r[kk]
        return None

    synth = [r for r in rows
             if str(raw_ci(r, "synth") or "").strip().lower() in ("1", "true", "yes", "ja")
             or raw_ci(r, "gap_us") is not None]
    min_gap = int(cfg("GAP_MIN_US", "2000"))
    if synth:
        gaps = [val(r, "gap_us") for r in synth]
        bad = [g for g in gaps if g is None or g < min_gap]
        ok &= check(not bad, f"SYNTH rows with gap_us >= {min_gap}",
                    f"{len(synth) - len(bad)}/{len(synth)} ok" + (f", violation: {bad[:4]}" if bad else ""))
    else:
        print("  INFO  no SYNTH rows (no gap_us=) — gap gate not applicable")
    return ok


# ---------------------------------------------------------------- vgpr
def cmd_vgpr(args: argparse.Namespace) -> int | None:
    gate = cfg("VGPR_GATE_CMD", "")
    if not gate:
        print("[vgpr] SKIP (VGPR_GATE_CMD not configured in config/chain.env)")
        return None
    rc, out = sh(gate + (" " + " ".join(args.rest) if args.rest else ""), timeout=60)
    if out:
        print(out)
    return rc


def main() -> int:
    ap = argparse.ArgumentParser(description="Local preflight & measurement gates")
    sub = ap.add_subparsers(dest="cmd", required=True)

    p_pre = sub.add_parser("pre")
    p_pre.add_argument("--posten", default="")

    sub.add_parser("state")

    p_map = sub.add_parser("map")
    p_map.add_argument("rundendir")

    p_post = sub.add_parser("post")
    p_post.add_argument("ledger", nargs="?", default="ledger.jsonl")

    p_gap = sub.add_parser("gap")
    p_gap.add_argument("logs", nargs="*")
    p_gap.add_argument("--min", type=int, default=None)
    p_gap.add_argument("--allow-hot-ok", action="store_true")
    p_gap.add_argument("--selftest", action="store_true")

    p_vgpr = sub.add_parser("vgpr")
    p_vgpr.add_argument("rest", nargs=argparse.REMAINDER)

    args = ap.parse_args()
    if args.cmd == "vgpr":
        rc = cmd_vgpr(args)
        if rc is None:
            return 0
        print("\nRESULT:", "GREEN" if rc == 0 else "RED — do not measure, fix first")
        return rc
    ok = {"pre": cmd_pre, "state": cmd_state, "map": cmd_map, "post": cmd_post, "gap": cmd_gap}[args.cmd](args)
    print("\nRESULT:", "GREEN" if ok else "RED — do not measure, fix first")
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main())
