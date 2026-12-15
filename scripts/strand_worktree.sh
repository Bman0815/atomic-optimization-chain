#!/usr/bin/env bash
# strand_worktree.sh — Per-strand local git worktree + build directory.
#
# Prevents parallel strands from colliding in the shared target repository:
# each strand gets its own git worktree ($CHAIN_STRANDS_DIR/sN/tree) and
# build directory ($CHAIN_STRANDS_DIR/sN/build); the reference tree stays untouched.
#
# Usage:
#   strand_worktree.sh up [N]        # create s1..sN (default: 2)
#   strand_worktree.sh status        # show HEAD, dirty status, and optional anchor hash
#   strand_worktree.sh down          # remove strand worktrees (reference tree untouched)
set -euo pipefail
# shellcheck source=lib_env.sh
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib_env.sh"

REF="${REF:-$CHAIN_ENGINE_DIR}"
ROOT="${ROOT:-$CHAIN_STRANDS_DIR}"
ANCHOR="${CHAIN_ANCHOR_FILE:-}"

[ -d "$REF/.git" ] || { echo "strand_worktree.sh: CHAIN_ENGINE_DIR is not a git repo: $REF" >&2; exit 2; }

case "${1:-status}" in
  up)
    N="${2:-2}"
    mkdir -p "$ROOT"
    for i in $(seq 1 "$N"); do
      d="$ROOT/s$i/tree"
      b="$ROOT/s$i/build"
      mkdir -p "$ROOT/s$i" "$b"
      if [ ! -e "$d" ]; then
        git -C "$REF" worktree add --detach "$d" HEAD
      fi
      echo "s$i: $(git -C "$d" rev-parse --short HEAD) ($d)"
    done
    [ -n "$ANCHOR" ] && [ -f "$REF/$ANCHOR" ] && md5sum "$REF/$ANCHOR"
    ;;
  status)
    echo "-- Reference ($REF)"
    git -C "$REF" rev-parse --short HEAD
    git -C "$REF" status -s || true
    [ -n "$ANCHOR" ] && [ -f "$REF/$ANCHOR" ] && md5sum "$REF/$ANCHOR"
    for d in "$ROOT"/s*/tree; do
      [ -d "$d" ] || continue
      echo "-- $d"
      git -C "$d" rev-parse --short HEAD
      git -C "$d" status -s || true
    done
    ;;
  down)
    for d in "$ROOT"/s*/tree; do
      [ -e "$d" ] || continue
      git -C "$REF" worktree remove --force "$d" || true
    done
    git -C "$REF" worktree prune
    echo "worktrees removed (reference $REF untouched)"
    ;;
  *)
    echo "Usage: $0 {up [N]|status|down}" >&2
    exit 2 ;;
esac
