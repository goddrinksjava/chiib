#!/bin/sh
# Build the Luau static C-ABI shim (VM + Compiler + Ast + Common) used by
# chiib:luau on Linux desktop or Android (API 34+).
#
# Invariant: compiles a pinned upstream Luau release as C++17 (no CMake/ninja
# required, only g++/clang++, ar, git) plus luau/shim/src/chiib_luau_shim.cpp
# into a single static archive:
#   - Desktop: luau/shim/lib/linux_amd64/libchiib_luau.a
#   - Android: luau/shim/lib/android_{arm64,x86_64}/libchiib_luau.a
#
# Usage:
#   sh scripts/build-luau-shim.sh                     # Linux desktop amd64
#   sh scripts/build-luau-shim.sh --android arm64     # Android arm64 (needs ODIN_ANDROID_NDK)
#   sh scripts/build-luau-shim.sh --android all       # Android arm64 + x86_64
# Env overrides: LUAU_TAG (default 0.660), CXX (default c++), JOBS (default nproc).
set -eu

ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
SHIM="$ROOT/luau/shim"
LUAU_TAG="${LUAU_TAG:-0.660}"
LUAU_SRC="$SHIM/luau"
JOBS="${JOBS:-$(nproc 2>/dev/null || echo 4)}"

ANDROID_ABI=""
if [ "${1:-}" = "--android" ]; then
	ANDROID_ABI="${2:-all}"
fi

if [ ! -f "$LUAU_SRC/VM/include/lua.h" ]; then
	if ! command -v git >/dev/null 2>&1; then
		echo "build-luau-shim: git not found to fetch Luau $LUAU_TAG" >&2
		exit 1
	fi
	rm -rf "$LUAU_SRC"
	git clone --depth 1 --branch "$LUAU_TAG" https://github.com/luau-lang/luau.git "$LUAU_SRC"
fi

INCLUDES="-I$LUAU_SRC/Common/include -I$LUAU_SRC/Ast/include -I$LUAU_SRC/Compiler/include -I$LUAU_SRC/VM/include -I$LUAU_SRC/VM/src"

SRCS=$(
	find "$LUAU_SRC/Ast/src" "$LUAU_SRC/Compiler/src" "$LUAU_SRC/VM/src" \
		-maxdepth 1 -name '*.cpp' | sort
	printf '%s\n' "$SHIM/src/chiib_luau_shim.cpp"
)

build_target() {
	tgt_name=$1
	cxx_bin=$2
	ar_bin=$3
	extra_flags=$4
	objdir="$SHIM/build/$tgt_name/obj"
	outdir="$SHIM/lib/$tgt_name"

	for tool in "$ar_bin" "$cxx_bin"; do
		if ! command -v "$tool" >/dev/null 2>&1; then
			echo "build-luau-shim: $tool not found" >&2
			exit 1
		fi
	done

	mkdir -p "$objdir" "$outdir"
	cxxflags="-std=c++17 -O2 -fno-rtti -fPIC -DNDEBUG -DLUA_USE_LONGJMP=0 $INCLUDES $extra_flags"
	echo "build-luau-shim: compiling Luau $LUAU_TAG for $tgt_name with $cxx_bin (JOBS=$JOBS)..."

	active=0
	pids=""
	objs=""
	rebuilt=0
	for src in $SRCS; do
		base=$(printf '%s' "$src" | sed "s|$ROOT/||; s|/|_|g; s|\.cpp$|.o|")
		obj="$objdir/$base"
		objs="$objs $obj"
		if [ ! -f "$obj" ] || [ "$src" -nt "$obj" ]; then
			rebuilt=1
			"$cxx_bin" $cxxflags -c "$src" -o "$obj" &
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

	if [ "$rebuilt" -eq 0 ] && [ -f "$outdir/libchiib_luau.a" ]; then
		echo "build-luau-shim: $outdir/libchiib_luau.a up to date"
		return 0
	fi

	tmp_out="$outdir/libchiib_luau.a.tmp.$$"
	rm -f "$tmp_out"
	"$ar_bin" rcs "$tmp_out" $objs
	mv "$tmp_out" "$outdir/libchiib_luau.a"
	echo "build-luau-shim: wrote $outdir/libchiib_luau.a ($(wc -c < "$outdir/libchiib_luau.a") bytes)"
}

if [ -z "$ANDROID_ABI" ]; then
	build_target "linux_amd64" "${CXX:-c++}" "ar" ""
	exit 0
fi

SDK="${ANDROID_HOME:-${ANDROID_SDK_ROOT:-$HOME/Android/Sdk}}"
NDK="${ODIN_ANDROID_NDK:-${ANDROID_NDK_HOME:-${ANDROID_NDK_ROOT:-}}}"
if [ -z "$NDK" ] && [ -d "$SDK/ndk" ]; then
	NDK=$(ls -d "$SDK"/ndk/* 2>/dev/null | sort -V | tail -n 1 || true)
fi
if [ -z "$NDK" ] && [ -d "$SDK/ndk-bundle" ]; then
	NDK="$SDK/ndk-bundle"
fi
if [ -z "$NDK" ] || [ ! -d "$NDK" ]; then
	echo "build-luau-shim: Android NDK not found under $SDK/ndk (install NDK in Android Studio SDK Manager or set ANDROID_NDK_HOME)" >&2
	exit 1
fi
NDK_BIN="$NDK/toolchains/llvm/prebuilt/linux-x86_64/bin"
AR_BIN="$NDK_BIN/llvm-ar"

case "$ANDROID_ABI" in
	arm64|arm64-v8a) ABIS="arm64" ;;
	x86_64)          ABIS="x86_64" ;;
	all)             ABIS="arm64 x86_64" ;;
	*) echo "build-luau-shim: unsupported --android ABI '$ANDROID_ABI' (use arm64|x86_64|all)" >&2; exit 1 ;;
esac

for abi in $ABIS; do
	case "$abi" in
		arm64)  build_target "android_arm64"  "$NDK_BIN/aarch64-linux-android34-clang++" "$AR_BIN" "-static-libstdc++" ;;
		x86_64) build_target "android_x86_64" "$NDK_BIN/x86_64-linux-android34-clang++"  "$AR_BIN" "-static-libstdc++" ;;
	esac
done
