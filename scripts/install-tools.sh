#!/bin/sh
# Build and install chiib, chiib-rpc, chiib-dap, chiib-hot, chiib-icons, and
# chiib-inspect into ${PREFIX:-$HOME/.local}/bin.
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

echo "Installing chiib-hot (-o:speed) -> $BINDIR/chiib-hot"
odin build tools/chiib-hot -collection:chiib=. -define:CHIIB_INSPECT=true -o:speed -out:"$BINDIR/chiib-hot"

echo "Installing chiib (-o:minimal) -> $BINDIR/chiib"
odin build tools/chiib -collection:chiib=. $VER_FLAG -o:minimal -out:"$BINDIR/chiib"

echo "Installing chiib-rpc (-o:minimal) -> $BINDIR/chiib-rpc"
odin build tools/chiib-rpc -collection:chiib=. $VER_FLAG -o:minimal -out:"$BINDIR/chiib-rpc"

echo "Installing chiib-dap (-o:minimal) -> $BINDIR/chiib-dap"
odin build tools/chiib-dap -collection:chiib=. $VER_FLAG -o:minimal -out:"$BINDIR/chiib-dap"

echo "Installing chiib-icons (-o:speed) -> $BINDIR/chiib-icons"
odin build tools/chiib-icons -collection:chiib=. -o:speed -out:"$BINDIR/chiib-icons"

echo "Installing chiib-inspect (-o:speed) -> $BINDIR/chiib-inspect"
odin build tools/chiib-inspect -collection:chiib=. $VER_FLAG -o:speed -out:"$BINDIR/chiib-inspect"

echo "Installed: $BINDIR/chiib, $BINDIR/chiib-rpc, $BINDIR/chiib-dap, $BINDIR/chiib-hot, $BINDIR/chiib-icons, $BINDIR/chiib-inspect"
