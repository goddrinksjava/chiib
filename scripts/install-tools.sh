#!/bin/sh
# Build and install chiib-hot (-o:speed), chiib-ctl (-o:minimal), and
# chiib-icons (-o:speed) into ${PREFIX:-$HOME/.local}/bin.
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

echo "Installing chiib-ctl (-o:minimal) -> $BINDIR/chiib-ctl"
odin build tools/chiib-ctl -collection:chiib=. $VER_FLAG -o:minimal -out:"$BINDIR/chiib-ctl"

echo "Installing chiib-icons (-o:speed) -> $BINDIR/chiib-icons"
odin build tools/chiib-icons -collection:chiib=. -o:speed -out:"$BINDIR/chiib-icons"

echo "Installing chiib-inspect (-o:speed) -> $BINDIR/chiib-inspect"
odin build tools/chiib-inspect -collection:chiib=. $VER_FLAG -o:speed -out:"$BINDIR/chiib-inspect"

echo "Installed: $BINDIR/chiib-hot, $BINDIR/chiib-ctl, $BINDIR/chiib-icons, $BINDIR/chiib-inspect"
