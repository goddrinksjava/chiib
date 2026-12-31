#!/bin/sh
# Build the pinned SQLite3 amalgamation static archives used by `chiib:db`
# on Linux desktop and Android (arm64 / x86_64).
#
# Invariant: compiles official SQLite 3.55.0 (`sqlite3.c`) with FTS5, JSON1,
# serialized threading, and no dynamic extension loader (`SQLITE_OMIT_LOAD_EXTENSION`)
# so all platforms share identical SQLite semantics with zero JNI and no libdl
# dependency.
#
# Usage:
#   sh scripts/build-sqlite.sh            # builds linux_amd64 (and Android if NDK found)
#   sh scripts/build-sqlite.sh --linux    # linux_amd64 only
#   sh scripts/build-sqlite.sh --android  # android_arm64 + android_x86_64 only
#
# Outputs (gitignored):
#   db/sqlite/lib/linux_amd64/libchiib_sqlite.a
#   db/sqlite/lib/android_arm64/libchiib_sqlite.a
#   db/sqlite/lib/android_x86_64/libchiib_sqlite.a
set -eu

ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
BASE="$ROOT/db/sqlite"
SRC_DIR="$BASE/src"
BUILD_DIR="$BASE/build"
LIB_DIR="$BASE/lib"

SQLITE_YEAR=2026
SQLITE_VER=3550000
SQLITE_ZIP="sqlite-amalgamation-$SQLITE_VER.zip"
SQLITE_URL="https://www.sqlite.org/$SQLITE_YEAR/$SQLITE_ZIP"
SQLITE_SHA256="c3408626159420e3096ff78825648787eb92e3e1250ecbae1ea096cfeb1fd782"

SQLITE_DEFS="-DSQLITE_ENABLE_FTS5 -DSQLITE_ENABLE_JSON1 -DSQLITE_THREADSAFE=1 -DSQLITE_DQS=0 -DSQLITE_OMIT_LOAD_EXTENSION -DSQLITE_DEFAULT_MEMSTATUS=0 -DSQLITE_OMIT_DEPRECATED"

DO_LINUX=1
DO_ANDROID=auto
for arg in "$@"; do
	case "$arg" in
		--linux)   DO_LINUX=1; DO_ANDROID=0 ;;
		--android) DO_LINUX=0; DO_ANDROID=1 ;;
		*) echo "unknown arg: $arg" >&2; exit 1 ;;
	esac
done

mkdir -p "$SRC_DIR" "$BUILD_DIR" "$LIB_DIR"

ZIP_PATH="$SRC_DIR/$SQLITE_ZIP"
if [ ! -f "$ZIP_PATH" ] || ! printf '%s  %s\n' "$SQLITE_SHA256" "$ZIP_PATH" | sha256sum -c - >/dev/null 2>&1; then
	tmp="$ZIP_PATH.tmp.$$"
	echo "download $SQLITE_URL" >&2
	curl -fsSL --retry 2 -o "$tmp" "$SQLITE_URL"
	if ! printf '%s  %s\n' "$SQLITE_SHA256" "$tmp" | sha256sum -c - >/dev/null 2>&1; then
		rm -f "$tmp"
		echo "SHA-256 mismatch for $SQLITE_URL" >&2
		exit 1
	fi
	mv "$tmp" "$ZIP_PATH"
fi

AMALG_DIR="$SRC_DIR/sqlite-amalgamation-$SQLITE_VER"
if [ ! -f "$AMALG_DIR/sqlite3.c" ]; then
	if command -v unzip >/dev/null 2>&1; then
		unzip -oq "$ZIP_PATH" -d "$SRC_DIR"
	elif command -v python3 >/dev/null 2>&1; then
		python3 -c "import zipfile,sys; zipfile.ZipFile(sys.argv[1]).extractall(sys.argv[2])" "$ZIP_PATH" "$SRC_DIR"
	else
		echo "build-sqlite: need unzip or python3 to extract $ZIP_PATH" >&2
		exit 1
	fi
fi

if [ "$DO_LINUX" = "1" ]; then
	CC="${CC:-cc}"
	mkdir -p "$BUILD_DIR/linux_amd64" "$LIB_DIR/linux_amd64"
	echo "== linux_amd64: SQLite $SQLITE_VER =="
	"$CC" -O2 -fPIC $SQLITE_DEFS -c "$AMALG_DIR/sqlite3.c" -o "$BUILD_DIR/linux_amd64/sqlite3.o"
	rm -f "$LIB_DIR/linux_amd64/libchiib_sqlite.a"
	ar rcs "$LIB_DIR/linux_amd64/libchiib_sqlite.a" "$BUILD_DIR/linux_amd64/sqlite3.o"
	echo "linux_amd64 OK: $(wc -c < "$LIB_DIR/linux_amd64/libchiib_sqlite.a") B"
fi

resolve_ndk() {
	sdk=${ANDROID_HOME:-${ANDROID_SDK_ROOT:-}}
	if [ -z "$sdk" ]; then
		for cand in "$HOME/Android/Sdk" "$HOME/Library/Android/sdk"; do
			if [ -d "$cand" ]; then sdk=$cand; break; fi
		done
	fi
	ndk=${ANDROID_NDK_HOME:-${ANDROID_NDK_ROOT:-${ODIN_ANDROID_NDK:-}}}
	if [ -z "$ndk" ] && [ -n "$sdk" ]; then
		if [ -d "$sdk/ndk" ]; then
			ndk=$(ls -1d "$sdk/ndk"/* 2>/dev/null | sort -V | tail -n 1 || true)
		fi
		if [ -z "$ndk" ] && [ -d "$sdk/ndk-bundle" ]; then
			ndk="$sdk/ndk-bundle"
		fi
	fi
	printf '%s' "$ndk"
}

if [ "$DO_ANDROID" != "0" ]; then
	NDK=$(resolve_ndk)
	if [ -z "$NDK" ] || [ ! -d "$NDK" ]; then
		if [ "$DO_ANDROID" = "1" ]; then
			echo "build-sqlite: Android NDK not found" >&2
			exit 1
		fi
		echo "build-sqlite: Android NDK not found, skipping Android archives" >&2
		exit 0
	fi
	case "$(uname -s)" in
		Linux) HOST_TAG=linux-x86_64 ;;
		Darwin) HOST_TAG=darwin-x86_64 ;;
		*) echo "unsupported host: $(uname -s)" >&2; exit 1 ;;
	esac
	TOOLCHAIN="$NDK/toolchains/llvm/prebuilt/$HOST_TAG"
	for pair in "android_arm64:aarch64-linux-android34-clang" "android_x86_64:x86_64-linux-android34-clang"; do
		abi=${pair%%:*}
		cc_bin="$TOOLCHAIN/bin/${pair#*:}"
		mkdir -p "$BUILD_DIR/$abi" "$LIB_DIR/$abi"
		echo "== $abi: SQLite $SQLITE_VER =="
		"$cc_bin" -O2 -fPIC $SQLITE_DEFS -c "$AMALG_DIR/sqlite3.c" -o "$BUILD_DIR/$abi/sqlite3.o"
		rm -f "$LIB_DIR/$abi/libchiib_sqlite.a"
		"$TOOLCHAIN/bin/llvm-ar" rcs "$LIB_DIR/$abi/libchiib_sqlite.a" "$BUILD_DIR/$abi/sqlite3.o"
		echo "$abi OK: $(wc -c < "$LIB_DIR/$abi/libchiib_sqlite.a") B"
	done
fi
