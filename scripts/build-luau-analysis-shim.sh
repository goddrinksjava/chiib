#!/bin/sh
# Build the optional Luau.Analysis static C-ABI shim used by `chiib:luau/analysis`.
#
# Reuses the pinned Luau source tree fetched by `scripts/build-luau-shim.sh`
# (`luau/shim/luau/`) and produces `luau/shim/lib/linux_amd64/libchiib_luau_analysis.a`.
# Only apps/tools that import `chiib:luau/analysis` link this archive.
#
# Usage: sh scripts/build-luau-analysis-shim.sh
set -eu

ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
SHIM="$ROOT/luau/shim"
LUAU_SRC="$SHIM/luau"
OBJDIR="$SHIM/build/linux_amd64/analysis_obj"
OUTDIR="$SHIM/lib/linux_amd64"
CXX="${CXX:-c++}"
JOBS="${JOBS:-$(nproc 2>/dev/null || echo 4)}"

if [ ! -f "$LUAU_SRC/Analysis/include/Luau/Frontend.h" ]; then
	echo "build-luau-analysis-shim: run scripts/build-luau-shim.sh first to fetch Luau sources" >&2
	exit 1
fi

mkdir -p "$OBJDIR" "$OUTDIR"

INCLUDES="-I$LUAU_SRC/Common/include -I$LUAU_SRC/Ast/include -I$LUAU_SRC/Config/include -I$LUAU_SRC/EqSat/include -I$LUAU_SRC/Analysis/include -I$LUAU_SRC/Compiler/include -I$LUAU_SRC/VM/include"
CXXFLAGS="-std=c++17 -O2 -fno-rtti -fPIC -DNDEBUG -include cstdint $INCLUDES"

SRCS=$(
	find "$LUAU_SRC/Config/src" "$LUAU_SRC/EqSat/src" "$LUAU_SRC/Analysis/src" \
		-maxdepth 1 -name '*.cpp' | sort
	printf '%s\n' "$ROOT/luau/analysis/shim/chiib_luau_analysis_shim.cpp"
)

echo "build-luau-analysis-shim: compiling Luau.Analysis with $CXX (JOBS=$JOBS)..."

active=0
pids=""
objs=""
rebuilt=0
for src in $SRCS; do
	base=$(printf '%s' "$src" | sed "s|$ROOT/||; s|/|_|g; s|\.cpp$|.o|")
	obj="$OBJDIR/$base"
	objs="$objs $obj"
	if [ ! -f "$obj" ] || [ "$src" -nt "$obj" ]; then
		rebuilt=1
		"$CXX" $CXXFLAGS -c "$src" -o "$obj" &
		pids="$pids $!"
		active=$((active + 1))
		if [ "$active" -ge "$JOBS" ]; then
			for p in $pids; do wait "$p"; done
			pids=""
			active=0
		fi
	fi
done
for p in $pids; do wait "$p"; done

if [ "$rebuilt" -eq 0 ] && [ -f "$OUTDIR/libchiib_luau_analysis.a" ]; then
	echo "build-luau-analysis-shim: $OUTDIR/libchiib_luau_analysis.a up to date"
	exit 0
fi

TMP_OUT="$OUTDIR/libchiib_luau_analysis.a.tmp.$$"
rm -f "$TMP_OUT"
ar rcs "$TMP_OUT" $objs
mv "$TMP_OUT" "$OUTDIR/libchiib_luau_analysis.a"
echo "build-luau-analysis-shim: wrote $OUTDIR/libchiib_luau_analysis.a ($(wc -c < "$OUTDIR/libchiib_luau_analysis.a") bytes)"
