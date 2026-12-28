#!/bin/sh
# Build and install chiib, chiib-rpc, chiib-dap, chiib-hot, chiib-icons, and
# chiib-inspect into ${PREFIX:-$HOME/.local}/bin.
# Builds run in parallel (JOBS, default min(nproc, 6)). Optimized (-o:speed)
# tools use -use-separate-modules so they stay optimized while compiling much
# faster than a single build unit.
set -eu

ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
cd "$ROOT"

PREFIX="${PREFIX:-$HOME/.local}"
BINDIR="$PREFIX/bin"
mkdir -p "$BINDIR"

VER_FLAG=""
if [ -n "${CHIIB_VERSION:-}" ]; then
  VER_FLAG="-define:CHIIB_VERSION=$CHIIB_VERSION"
fi

if [ -z "${JOBS:-}" ]; then
  ncpu=$(nproc 2>/dev/null || echo 4)
  if [ "$ncpu" -gt 6 ]; then JOBS=6; else JOBS="$ncpu"; fi
fi

tmpdir=$(mktemp -d "${TMPDIR:-/tmp}/chiib-install-tools.XXXXXX")
trap 'rm -rf "$tmpdir"' EXIT
mkdir -p "$tmpdir/logs"

job_idx=0
active_pids=""
active_cnt=0
entries=""

wait_one() {
  set -- $active_pids
  first=$1
  shift
  active_pids="$*"
  active_cnt=$((active_cnt - 1))
  wait "$first" || true
}

spawn() {
  name=$1
  shift
  while [ "$active_cnt" -ge "$JOBS" ]; do
    wait_one
  done
  job_idx=$((job_idx + 1))
  log="$tmpdir/logs/$job_idx.log"
  rcf="$tmpdir/logs/$job_idx.rc"
  (
    rc=0
    "$@" >"$log" 2>&1 || rc=$?
    printf '%s\n' "$rc" >"$rcf"
    exit "$rc"
  ) &
  pid=$!
  active_pids="$active_pids $pid"
  active_cnt=$((active_cnt + 1))
  entries="$entries $job_idx:$name"
}

build_hot() {
  odin build tools/chiib-hot -collection:chiib=. -define:CHIIB_INSPECT=true \
    -o:speed -use-separate-modules -out:"$BINDIR/chiib-hot"
}

build_chiib() {
  odin build tools/chiib -collection:chiib=. $VER_FLAG -o:minimal -out:"$BINDIR/chiib"
}

build_rpc() {
  odin build tools/chiib-rpc -collection:chiib=. $VER_FLAG -o:minimal -out:"$BINDIR/chiib-rpc"
}

build_dap() {
  odin build tools/chiib-dap -collection:chiib=. $VER_FLAG -o:minimal -out:"$BINDIR/chiib-dap"
}

build_icons() {
  odin build tools/chiib-icons -collection:chiib=. -o:speed -use-separate-modules \
    -out:"$BINDIR/chiib-icons"
}

build_inspect() {
  odin build tools/chiib-inspect -collection:chiib=. $VER_FLAG -o:speed \
    -use-separate-modules -out:"$BINDIR/chiib-inspect"
}

echo "Installing chiib-hot (-o:speed -use-separate-modules) -> $BINDIR/chiib-hot"
spawn "chiib-hot" build_hot
echo "Installing chiib (-o:minimal) -> $BINDIR/chiib"
spawn "chiib" build_chiib
echo "Installing chiib-rpc (-o:minimal) -> $BINDIR/chiib-rpc"
spawn "chiib-rpc" build_rpc
echo "Installing chiib-dap (-o:minimal) -> $BINDIR/chiib-dap"
spawn "chiib-dap" build_dap
echo "Installing chiib-icons (-o:speed -use-separate-modules) -> $BINDIR/chiib-icons"
spawn "chiib-icons" build_icons
echo "Installing chiib-inspect (-o:speed -use-separate-modules) -> $BINDIR/chiib-inspect"
spawn "chiib-inspect" build_inspect

for p in $active_pids; do
  wait "$p" || true
done
active_pids=""
active_cnt=0

failed=0
for entry in $entries; do
  idx=${entry%%:*}
  name=${entry#*:}
  log="$tmpdir/logs/$idx.log"
  rcf="$tmpdir/logs/$idx.rc"
  rc=$(cat "$rcf" 2>/dev/null || echo 1)
  if [ "$rc" -ne 0 ]; then
    echo "FAILED installing $name (exit $rc):" >&2
    cat "$log" >&2
    failed=1
  fi
done
[ "$failed" -eq 0 ] || exit 1

echo "Installed: $BINDIR/chiib, $BINDIR/chiib-rpc, $BINDIR/chiib-dap, $BINDIR/chiib-hot, $BINDIR/chiib-icons, $BINDIR/chiib-inspect"
