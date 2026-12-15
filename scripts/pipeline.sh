#!/usr/bin/env bash
# pipeline.sh — Run atomic tasks through build_ctx -> agent CLI -> report_gate -> ledger.
#
# Deterministic: no LLM in the flow, only calls. Runs 100% locally using config/chain.env.
#
# Usage:
#   pipeline.sh A001 [A002 ...]                      # positional task IDs
#   pipeline.sh --sys SYSTEMPROMPT-KERNEL.md --out run/kette A001
#   pipeline.sh --dry-run A001
#   pipeline.sh --sys SYSTEMPROMPT.md --out run/kette --tasks tasks --start A001 --end A010 \
#               --np 1 --resume                      # range style (used by kette_batch/strands/offen)
#
# Options:
#   --sys FILE       system prompt (name in prompts/ or absolute path; default SYSTEMPROMPT.md)
#   --out DIR        output root (default $CHAIN_RUN_DIR/kette). Each task gets <out>/<ID>/
#                    with w<i>.md (report), w<i>.log (worker output), ctx-w<i>.md, ledger.jsonl
#   --goal TEXT      goal line appended to the context
#   --tasks DIR      directory of task files (default $CHAIN_TASKS_DIR)
#   --start ID       first task ID of a range (with --end)
#   --end ID         last task ID of a range
#   --np N           variants per task (default 1): w1..wN
#   --parallel N     accepted for compatibility; runs are sequential
#   --engine E       accepted for compatibility (box|cloud); backend comes from config/chain.env
#   --resume         skip a variant whose ledger entry already says status ok*
#   --strict         stop at first failed run
#   --brake N        abort after N consecutive failures (default 3; 0 = off)
#   --backend X      override AGENT_BACKEND for this run (e.g. mock)
#   --model X        override AGENT_MODEL for this run
#   --no-src         do not attach source snippets
#   --dry-run        build context and print, do not run the agent
#   --help|-h
set -uo pipefail
# shellcheck source=lib_env.sh
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib_env.sh"

SYS="SYSTEMPROMPT.md"
OUT="$CHAIN_RUN_DIR/kette"
GOAL="$CHAIN_GOAL_LINE"
TASKS_DIR="${TASKS:-$CHAIN_TASKS_DIR}"
START=""; END=""; NP=1; RESUME=0; STRICT=0; BRAKE=3; DRY=0; NO_SRC=0
IDS=()

while [ $# -gt 0 ]; do
  case "$1" in
    --sys)      SYS="$2"; shift 2 ;;
    --out)      OUT="$2"; shift 2 ;;
    --goal)     GOAL="$2"; shift 2 ;;
    --tasks)    TASKS_DIR="$2"; shift 2 ;;
    --start)    START="$2"; shift 2 ;;
    --end)      END="$2"; shift 2 ;;
    --np)       NP="$2"; shift 2 ;;
    --parallel) shift 2 ;;          # compatibility (sequential anyway)
    --engine)   shift 2 ;;          # compatibility (backend comes from config/chain.env)
    --resume)   RESUME=1; shift ;;
    --strict)   STRICT=1; shift ;;
    --brake)    BRAKE="$2"; shift 2 ;;
    --backend)  export AGENT_BACKEND="$2"; shift 2 ;;
    --model)    export AGENT_MODEL="$2"; shift 2 ;;
    --no-src)   NO_SRC=1; shift ;;
    --dry-run)  DRY=1; shift ;;
    --help|-h)
      sed -n '2,32p' "$0"; exit 0 ;;
    -*) echo "pipeline.sh: unknown option: $1" >&2; exit 2 ;;
    *)  IDS+=("$1"); shift ;;
  esac
done

if [ "${#IDS[@]}" -eq 0 ]; then
  if [ -n "$START" ] && [ -n "$END" ]; then
    s="${START#A}"; e="${END#A}"
    case "$s$e" in ''|*[!0-9]*) echo "pipeline.sh: --start/--end must look like A001" >&2; exit 2 ;; esac
    for n in $(seq $((10#$s)) $((10#$e))); do IDS+=("$(printf 'A%03d' "$n")"); done
  else
    echo "pipeline.sh: no task IDs given (positional IDs or --start/--end)" >&2; exit 2
  fi
fi

case "$SYS" in /*) ;; *) SYS="$CHAIN_PROMPTS_DIR/$SYS" ;; esac
[ -f "$SYS" ] || { echo "pipeline.sh: missing system prompt: $SYS" >&2; exit 2; }

mkdir -p "$OUT"
overall_rc=0; fails=0; done_ok=0

ledger_has_ok() {  # $1=ledger, $2=variant idx -> 0 if a line has status ok* and idx == N
  [ -s "$1" ] || return 1
  python3 - "$1" "$2" <<'PY'
import json, sys
path, idx = sys.argv[1], sys.argv[2]
try:
    for line in open(path, encoding="utf-8", errors="replace"):
        try:
            r = json.loads(line)
        except Exception:
            continue
        if str(r.get("status", "")).startswith("ok") and str(r.get("idx", 1)) == idx:
            sys.exit(0)
except OSError:
    pass
sys.exit(1)
PY
}

for id in "${IDS[@]}"; do
  task_file="$id"
  [ -f "$task_file" ] || task_file="$TASKS_DIR/${id}.md"
  [ -f "$task_file" ] || task_file="$TASKS_DIR/$id"
  if [ ! -f "$task_file" ]; then
    echo "[pipeline] MISSING task file for $id ($TASKS_DIR/$id.md)" >&2
    overall_rc=1
    [ "$STRICT" = 1 ] && break
    continue
  fi

  # Skip parked tasks
  if head -c 600 "$task_file" | grep -q 'GEPARKT\|PARKED'; then
    echo "[pipeline] SKIP parked task: $id"
    continue
  fi

  base_id="$(basename "$task_file" .md)"
  tdir="$OUT/$base_id"
  mkdir -p "$tdir"

  for i in $(seq 1 "$NP"); do
    if [ "$RESUME" = 1 ] && ledger_has_ok "$tdir/ledger.jsonl" "$i"; then
      echo "[pipeline] $base_id w$i: skip (resume, ledger ok)"
      continue
    fi
    ctx="$tdir/ctx-w$i.md"
    log="$tdir/w$i.log"
    res="$tdir/w$i.md"

    bargs=("$task_file" --sys "$SYS" --goal "$GOAL" --out "$ctx")
    [ "$NO_SRC" = 1 ] && bargs+=(--no-src)
    if ! python3 "$CHAIN_SCRIPTS_DIR/build_ctx.py" "${bargs[@]}"; then
      echo "[pipeline] $base_id w$i: build_ctx failed" >&2
      overall_rc=1
      continue
    fi

    if [ "$DRY" = 1 ]; then
      echo "[pipeline] $base_id w$i: DRY-RUN ok (ctx=$(wc -c < "$ctx") B, backend=$AGENT_BACKEND)"
      continue
    fi

    export MI_POSTEN="$base_id" MI_IDX="$i" MI_STRAND="${MI_STRAND:-}"
    t0=$(date +%s)
    run_agent_cli "$ctx" "$log"
    rc=$?
    dt=$(( $(date +%s) - t0 ))

    # Report = whatever the worker wrote to stdout (or exited with). If empty, keep a stub so
    # report_gate rejects it explicitly rather than silently missing the file.
    if [ -s "$log" ]; then
      cp -f "$log" "$res"
    elif [ ! -s "$res" ]; then
      echo "(no output from worker backend=$AGENT_BACKEND rc=$rc)" > "$res"
    fi

    gate_ok=1
    if ! python3 "$CHAIN_SCRIPTS_DIR/report_gate.py" --check "$res" >/dev/null 2>&1; then
      gate_ok=0
    fi

    if [ "$rc" -eq 0 ] && [ "$gate_ok" -eq 1 ]; then status="ok"; else status="failed"; fi

    python3 - "$tdir/ledger.jsonl" "$base_id" "$i" "$rc" "$gate_ok" "$dt" "$AGENT_BACKEND" "$AGENT_MODEL" "$status" <<'PY'
import json, sys, datetime
lp, tid, idx, rc, gate_ok, dt, backend, model, status = sys.argv[1:10]
rec = {
    "ts": datetime.datetime.now().isoformat(timespec="seconds"),
    "posten": tid,
    "idx": int(idx),
    "status": status,
    "rc": int(rc),
    "report_gate_ok": bool(int(gate_ok)),
    "elapsed_s": int(dt),
    "backend": backend,
    "model": model,
    "report": f"w{idx}.md",
}
with open(lp, "a", encoding="utf-8") as f:
    f.write(json.dumps(rec) + "\n")
PY

    echo "[pipeline] $base_id w$i: status=$status rc=$rc gate_ok=$gate_ok elapsed=${dt}s out=$res"

    if [ -n "${POST_RUN_HOOK:-}" ]; then
      eval "$POST_RUN_HOOK \"\$base_id\" \"\$tdir\"" >/dev/null 2>&1 || true
    fi

    if [ "$status" = "ok" ]; then
      done_ok=$((done_ok + 1)); fails=0
    else
      overall_rc=1; fails=$((fails + 1))
      if [ "$STRICT" = 1 ]; then
        echo "[pipeline] strict: stopping after failed run $base_id w$i" >&2
        break 2
      fi
      if [ "$BRAKE" -gt 0 ] && [ "$fails" -ge "$BRAKE" ]; then
        echo "[pipeline] brake: $fails consecutive failures — stopping" >&2
        break 2
      fi
    fi
  done
done

echo "[pipeline] done: ok=$done_ok failed=$fails"
exit "$overall_rc"
