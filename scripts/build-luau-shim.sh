#!/bin/sh
# Build the Luau static C-ABI shim (VM + Compiler + Ast + Common) used by
# chiib:luau on Linux desktop.
#
# Invariant: compiles a pinned upstream Luau release as C++17 (no CMake/ninja
# required, only g++/clang++, ar, git) plus luau/shim/src/chiib_luau_shim.cpp
# into a single static archive `luau/shim/lib/linux_amd64/libchiib_luau.a`.
#
# Usage: sh scripts/build-luau-shim.sh
# Env overrides: LUAU_TAG (default 0.660), CXX (default c++), JOBS (default nproc).
set -eu

ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
SHIM="$ROOT/luau/shim"
LUAU_TAG="${LUAU_TAG:-0.660}"
LUAU_SRC="$SHIM/luau"
OBJDIR="$SHIM/build/linux_amd64/obj"
OUTDIR="$SHIM/lib/linux_amd64"
CXX="${CXX:-c++}"
JOBS="${JOBS:-$(nproc 2>/dev/null || echo 4)}"

for tool in ar "$CXX"; do
	if ! command -v "$tool" >/dev/null 2>&1; then
		echo "build-luau-shim: $tool not found on PATH" >&2
		exit 1
	fi
done

if [ ! -f "$LUAU_SRC/VM/include/lua.h" ]; then
	if ! command -v git >/dev/null 2>&1; then
		echo "build-luau-shim: git not found to fetch Luau $LUAU_TAG" >&2
		exit 1
	fi
	rm -rf "$LUAU_SRC"
	git clone --depth 1 --branch "$LUAU_TAG" https://github.com/luau-lang/luau.git "$LUAU_SRC"
fi

mkdir -p "$OBJDIR" "$OUTDIR"

INCLUDES="-I$LUAU_SRC/Common/include -I$LUAU_SRC/Ast/include -I$LUAU_SRC/Compiler/include -I$LUAU_SRC/VM/include -I$LUAU_SRC/VM/src"
CXXFLAGS="-std=c++17 -O2 -fno-rtti -fPIC -DNDEBUG -DLUA_USE_LONGJMP=0 $INCLUDES"

# Collect all C++ sources for Ast, Compiler, VM + our shim (Common is header-only).
SRCS=$(
	find "$LUAU_SRC/Ast/src" "$LUAU_SRC/Compiler/src" "$LUAU_SRC/VM/src" \
		-maxdepth 1 -name '*.cpp' | sort
	printf '%s\n' "$SHIM/src/chiib_luau_shim.cpp"
)

echo "build-luau-shim: compiling Luau $LUAU_TAG with $CXX (JOBS=$JOBS)..."

# Compile in parallel (only rebuilds when source is newer than object).
active=0
pids=""
objs=""
for src in $SRCS; do
	base=$(printf '%s' "$src" | sed "s|$ROOT/||; s|/|_|g; s|\.cpp$|.o|")
	obj="$OBJDIR/$base"
	objs="$objs $obj"
	if [ ! -f "$obj" ] || [ "$src" -nt "$obj" ]; then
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

TMP_OUT="$OUTDIR/libchiib_luau.a.tmp.$$"
rm -f "$TMP_OUT"
ar rcs "$TMP_OUT" $objs
mv "$TMP_OUT" "$OUTDIR/libchiib_luau.a"
echo "build-luau-shim: wrote $OUTDIR/libchiib_luau.a ($(wc -c < "$OUTDIR/libchiib_luau.a") bytes)"
