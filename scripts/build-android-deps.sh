#!/bin/sh
# Reproducible Android static FreeType 2.13.3 (libpng 1.6.44 merged in for
# color-emoji CBDT/CBLC strikes; PNG's zlib references resolve against the
# NDK public libz.so via -lz at final link) + HarfBuzz 10.0.1 builder
# (Slice A2). Requires ODIN_ANDROID_NDK (NDK r30 or compatible). Outputs
#   <OUT_DIR>/arm64/{libfreetype.a,libharfbuzz.a}
#   <OUT_DIR>/x86_64/{libfreetype.a,libharfbuzz.a}
# for scripts/check-android.sh and scripts/build-android-apk.sh.
# Layout: libpng objects are merged into libfreetype.a so the text backend
# keeps one system:freetype archive import; zlib is NOT embedded there —
# consumers link the NDK public libz.so with -lz. Defaults:
# OUT_DIR=<repo>/.android-deps (gitignored). Optional
# FREETYPE_SRC / HARFBUZZ_SRC / LIBPNG_SRC accept a source directory or
# tarball; when absent the pinned official tarballs are downloaded and
# SHA-256 verified.
set -eu

INVOKE_PWD=$PWD
ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
cd "$ROOT"

abs_path() {
	case "$1" in
		/*) printf '%s' "$1" ;;
		*) printf '%s/%s' "$INVOKE_PWD" "$1" ;;
	esac
}

# Resolve Android NDK: explicit env override -> latest <SDK>/ndk/* -> <SDK>/ndk-bundle.
SDK=${ANDROID_HOME:-${ANDROID_SDK_ROOT:-}}
if [ -z "$SDK" ]; then
	for cand in "$HOME/Android/Sdk" "$HOME/Library/Android/sdk"; do
		if [ -d "$cand" ]; then SDK=$cand; break; fi
	done
fi
NDK=${ANDROID_NDK_HOME:-${ANDROID_NDK_ROOT:-${ODIN_ANDROID_NDK:-}}}
if [ -z "$NDK" ] && [ -n "$SDK" ]; then
	if [ -d "$SDK/ndk" ]; then
		NDK=$(ls -1d "$SDK/ndk"/* 2>/dev/null | sort -V | tail -n 1 || true)
	fi
	if [ -z "$NDK" ] && [ -d "$SDK/ndk-bundle" ]; then
		NDK="$SDK/ndk-bundle"
	fi
fi
[ -n "$NDK" ] && [ -d "$NDK" ] || {
	echo "Android NDK not found. Install 'NDK (Side by side)' in Android Studio SDK Manager, or set ANDROID_NDK_HOME / ANDROID_HOME." >&2
	exit 1
}
NDK=$(CDPATH= cd -- "$NDK" && pwd)
OUT_DIR=$(abs_path "${OUT_DIR:-$ROOT/.android-deps}")
JOBS=${JOBS:-$(nproc 2>/dev/null || echo 2)}

case "$(uname -s)" in
	Linux) HOST_TAG=linux-x86_64 ;;
	Darwin) HOST_TAG=darwin-x86_64 ;;
	*) echo "unsupported host: $(uname -s)" >&2; exit 1 ;;
esac
TOOLCHAIN="$NDK/toolchains/llvm/prebuilt/$HOST_TAG"
[ -x "$TOOLCHAIN/bin/llvm-ar" ] || {
	echo "missing NDK LLVM toolchain at $TOOLCHAIN" >&2
	exit 1
}

FT_VERSION=2.13.3
HB_VERSION=10.0.1
FT_TARBALL="freetype-$FT_VERSION.tar.xz"
HB_TARBALL="harfbuzz-$HB_VERSION.tar.xz"
FT_URL="https://download.savannah.gnu.org/releases/freetype/$FT_TARBALL"
HB_URL="https://github.com/harfbuzz/harfbuzz/releases/download/$HB_VERSION/$HB_TARBALL"
FT_SHA256=0550350666d427c74daeb85d5ac7bb353acba5f76956395995311a9c6f063289
HB_SHA256=b2cb13bd351904cb9038f907dc0dee0ae07127061242fe3556b2795c4e9748fc
PNG_VERSION=1.6.44
PNG_TARBALL="libpng-$PNG_VERSION.tar.xz"
PNG_URL="https://download.sourceforge.net/libpng/$PNG_TARBALL"
PNG_SHA256=60c4da1d5b7f0aa8d158da48e8f8afa9773c1c8baa5d21974df61f1886b8ce8e

fetch_tarball() {
	url=$1
	dest=$2
	sum=$3
	if [ -f "$dest" ] && printf '%s  %s\n' "$sum" "$dest" | sha256sum -c - >/dev/null 2>&1; then
		return 0
	fi
	mkdir -p "$(dirname -- "$dest")"
	tmp="$dest.tmp.$$"
	echo "download $url" >&2
	if ! curl -L --fail --retry 2 --silent --show-error -o "$tmp" "$url"; then
		rm -f "$tmp"
		echo "download failed: $url" >&2
		exit 1
	fi
	if ! printf '%s  %s\n' "$sum" "$tmp" | sha256sum -c - >/dev/null 2>&1; then
		rm -f "$tmp"
		echo "SHA-256 mismatch for $url" >&2
		exit 1
	fi
	mv "$tmp" "$dest"
}

# resolve_source <dest-parent> <root-name> <env-src> <tarball-name> <url> <sha>
# Prints the resolved source directory (extracts when a tarball is given).
resolve_source() {
	dest_parent=$1
	root_name=$2
	env_src=$3
	tarball=$4
	url=$5
	sum=$6
	mkdir -p "$dest_parent"
	if [ -n "$env_src" ]; then
		resolved=$(abs_path "$env_src")
		if [ -d "$resolved" ]; then
			printf '%s' "$resolved"
			return 0
		fi
		if [ -f "$resolved" ]; then
			rm -rf "$dest_parent/$root_name"
			tar -xf "$resolved" -C "$dest_parent"
			if [ ! -d "$dest_parent/$root_name" ]; then
				echo "unexpected archive layout in $resolved (no $root_name/)" >&2
				exit 1
			fi
			printf '%s' "$dest_parent/$root_name"
			return 0
		fi
		echo "source path not found: $resolved" >&2
		exit 1
	fi
	cache="$OUT_DIR/downloads/$tarball"
	fetch_tarball "$url" "$cache" "$sum"
	rm -rf "$dest_parent/$root_name"
	tar -xf "$cache" -C "$dest_parent"
	if [ ! -d "$dest_parent/$root_name" ]; then
		echo "unexpected archive layout in $cache (no $root_name/)" >&2
		exit 1
	fi
	printf '%s' "$dest_parent/$root_name"
}

mkdir -p "$OUT_DIR"
work=$(mktemp -d "${TMPDIR:-/tmp}/chiib-android-deps.XXXXXX")
trap 'rm -rf "$work"' EXIT

echo "== sources =="
FT_SRC=$(resolve_source "$work/src" "freetype-$FT_VERSION" "${FREETYPE_SRC:-}" "$FT_TARBALL" "$FT_URL" "$FT_SHA256")
HB_SRC=$(resolve_source "$work/src" "harfbuzz-$HB_VERSION" "${HARFBUZZ_SRC:-}" "$HB_TARBALL" "$HB_URL" "$HB_SHA256")
PNG_SRC=$(resolve_source "$work/src" "libpng-$PNG_VERSION" "${LIBPNG_SRC:-}" "$PNG_TARBALL" "$PNG_URL" "$PNG_SHA256")
echo "freetype: $FT_SRC"
echo "harfbuzz: $HB_SRC"
echo "libpng: $PNG_SRC"

build_abi() {
	abi=$1
	host_triple=$2
	clang_name=$3
	clangxx_name=$4

	clang="$TOOLCHAIN/bin/$clang_name"
	clangxx="$TOOLCHAIN/bin/$clangxx_name"
	[ -x "$clang" ] || { echo "missing compiler $clang" >&2; exit 1; }
	[ -x "$clangxx" ] || { echo "missing compiler $clangxx" >&2; exit 1; }

	echo "== $abi: libpng $PNG_VERSION =="
	rm -rf "$work/png-$abi" "$work/png-install-$abi"
	cp -a "$PNG_SRC" "$work/png-$abi"
	mkdir -p "$work/png-install-$abi"
	(
		cd "$work/png-$abi"
		PATH="$TOOLCHAIN/bin:$PATH" \
		CC="$clang" AR="$TOOLCHAIN/bin/llvm-ar" RANLIB="$TOOLCHAIN/bin/llvm-ranlib" \
		STRIP="$TOOLCHAIN/bin/llvm-strip" CFLAGS="-O2 -fPIC" LDFLAGS="" \
		./configure \
			--host="$host_triple" \
			--prefix="$work/png-install-$abi" \
			--disable-shared --enable-static --disable-tests --disable-tools \
			--disable-arm-neon \
			> "$work/png-$abi.log" 2>&1
		PATH="$TOOLCHAIN/bin:$PATH" make -j"$JOBS" >> "$work/png-$abi.log" 2>&1
		PATH="$TOOLCHAIN/bin:$PATH" make install >> "$work/png-$abi.log" 2>&1
	) || { tail -80 "$work/png-$abi.log" >&2; exit 1; }
	[ -f "$work/png-install-$abi/lib/libpng16.a" ] || {
		echo "libpng archive missing after build ($abi)" >&2
		exit 1
	}

	echo "== $abi: FreeType $FT_VERSION =="
	rm -rf "$work/ft-$abi" "$work/ft-install-$abi"
	cp -a "$FT_SRC" "$work/ft-$abi"
	mkdir -p "$work/ft-install-$abi"
	(
		cd "$work/ft-$abi"
		PATH="$TOOLCHAIN/bin:$PATH" \
		CC="$clang" AR="$TOOLCHAIN/bin/llvm-ar" RANLIB="$TOOLCHAIN/bin/llvm-ranlib" \
		STRIP="$TOOLCHAIN/bin/llvm-strip" CFLAGS="-O2 -fPIC" \
		LIBPNG_CFLAGS="-I$work/png-install-$abi/include" \
		LIBPNG_LIBS="-L$work/png-install-$abi/lib -lpng -lz" \
		./configure \
			--host="$host_triple" \
			--prefix="$work/ft-install-$abi" \
			--disable-shared --enable-static \
			--with-zlib=no --with-bzip2=no --with-png=yes \
			--with-harfbuzz=no --with-brotli=no \
			> "$work/ft-$abi.log" 2>&1
		PATH="$TOOLCHAIN/bin:$PATH" make -j"$JOBS" >> "$work/ft-$abi.log" 2>&1
		PATH="$TOOLCHAIN/bin:$PATH" make install >> "$work/ft-$abi.log" 2>&1
	) || { tail -80 "$work/ft-$abi.log" >&2; exit 1; }
	[ -f "$work/ft-install-$abi/lib/libfreetype.a" ] || {
		echo "FreeType archive missing after build ($abi)" >&2
		exit 1
	}

	echo "== $abi: HarfBuzz $HB_VERSION =="
	mkdir -p "$work/hb-$abi"
	ft_include="$work/ft-install-$abi/include/freetype2"
	cxxflags="-std=c++11 -O2 -fPIC -fno-exceptions -fno-rtti"
	defs="-DHAVE_FREETYPE -DHB_HAVE_FREETYPE -DHAVE_PTHREAD -DHAVE_UNISTD_H"
	includes="-I$ft_include -I$HB_SRC/src"
	if ! "$clangxx" $cxxflags $defs $includes -c "$HB_SRC/src/harfbuzz.cc" -o "$work/hb-$abi/harfbuzz.o" > "$work/hb-$abi.log" 2>&1; then
		tail -80 "$work/hb-$abi.log" >&2
		exit 1
	fi
	if ! "$clangxx" $cxxflags $defs $includes -c "$HB_SRC/src/hb-ft.cc" -o "$work/hb-$abi/hb-ft.o" >> "$work/hb-$abi.log" 2>&1; then
		tail -80 "$work/hb-$abi.log" >&2
		exit 1
	fi

	mkdir -p "$OUT_DIR/$abi"
	rm -f "$OUT_DIR/$abi/libfreetype.a" "$OUT_DIR/$abi/libharfbuzz.a"
	# Merge libpng objects into libfreetype.a so the text backend keeps one
	# system:freetype archive import. Do not embed static zlib: final links
	# use the NDK's public libz.so (-lz), which is already part of the
	# platform dependency set.
	merge="$work/merge-$abi"
	rm -rf "$merge"
	mkdir -p "$merge"
	(
		cd "$merge"
		"$TOOLCHAIN/bin/llvm-ar" x "$work/ft-install-$abi/lib/libfreetype.a"
		"$TOOLCHAIN/bin/llvm-ar" x "$work/png-install-$abi/lib/libpng16.a"
		"$TOOLCHAIN/bin/llvm-ar" rcs "$OUT_DIR/$abi/libfreetype.a" *.o
	)
	"$TOOLCHAIN/bin/llvm-ar" rcs "$OUT_DIR/$abi/libharfbuzz.a" \
		"$work/hb-$abi/harfbuzz.o" "$work/hb-$abi/hb-ft.o"

	echo "== $abi: verify =="
	if ! "$TOOLCHAIN/bin/llvm-nm" -g --defined-only "$OUT_DIR/$abi/libfreetype.a" 2>/dev/null | grep -q ' T png_create_read_struct$'; then
		echo "freetype archive lacks libpng support ($abi)" >&2
		exit 1
	fi
	if "$TOOLCHAIN/bin/llvm-nm" -g --defined-only "$OUT_DIR/$abi/libfreetype.a" 2>/dev/null | grep -q ' T inflate$'; then
		echo "freetype archive must not embed static zlib ($abi); link NDK libz.so with -lz" >&2
		exit 1
	fi
	if ! "$TOOLCHAIN/bin/llvm-nm" -u "$OUT_DIR/$abi/libfreetype.a" 2>/dev/null | grep -q ' U inflate$'; then
		echo "freetype archive lacks expected zlib references for NDK -lz ($abi)" >&2
		exit 1
	fi
	if ! "$TOOLCHAIN/bin/llvm-nm" -g --defined-only "$OUT_DIR/$abi/libharfbuzz.a" 2>/dev/null | grep -q ' T hb_ft_font_create$'; then
		echo "harfbuzz archive lacks hb_ft_font_create ($abi)" >&2
		exit 1
	fi
	bad=$("$TOOLCHAIN/bin/llvm-nm" -u "$OUT_DIR/$abi/libharfbuzz.a" 2>/dev/null | \
		grep -E '(__cxa_|__gxx_personality|_Unwind_|_Znwm|_Znam|_ZdlPv|_ZdaPv)' || true)
	if [ -n "$bad" ]; then
		echo "harfbuzz archive has libc++/C++ runtime references ($abi):" >&2
		printf '%s\n' "$bad" >&2
		exit 1
	fi
	echo "$abi OK: $(wc -c < "$OUT_DIR/$abi/libfreetype.a") B FreeType, $(wc -c < "$OUT_DIR/$abi/libharfbuzz.a") B HarfBuzz"
}

build_abi arm64 aarch64-linux-android aarch64-linux-android34-clang aarch64-linux-android34-clang++
build_abi x86_64 x86_64-linux-android x86_64-linux-android34-clang x86_64-linux-android34-clang++

# Keep the exact FreeType 2.13.3 headers alongside the archives so
# scripts/check.sh can verify the Odin ABI mirrors against them.
mkdir -p "$OUT_DIR/include"
rm -rf "$OUT_DIR/include/freetype2"
cp -a "$work/ft-install-arm64/include/freetype2" "$OUT_DIR/include/freetype2"

echo "android deps OK: $OUT_DIR/{arm64,x86_64}/{libfreetype.a,libharfbuzz.a}"
