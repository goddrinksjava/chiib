#!/bin/sh
# Build the ThorVG static C-ABI shim (SVG + Lottie) used by chiib:images on
# Linux desktop.
#
# Invariant: the shim builds ThorVG v1.1.4 (CPU/SW engine, SIMD enabled,
# loaders: svg, lottie, png, jpg, webp, threads=false) plus a tiny C-ABI
# wrapper into a single static archive. Odin owns output pixel buffers and
# releases opaque handles.
#
# Usage: sh scripts/build-vector-shim.sh
# Requires: meson, ninja, g++/c++, ar (and git on first run to fetch ThorVG).
# Output: images/vector_shim/lib/linux_amd64/libchiib_vector.a (gitignored).
set -eu

ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
SHIM="$ROOT/images/vector_shim"
TVG_TAG="${THORVG_TAG:-v1.1.4}"
TVG_SRC="$SHIM/thorvg"
BUILDDIR="$SHIM/build/linux_amd64"
OUTDIR="$SHIM/lib/linux_amd64"
CXX="${CXX:-c++}"

for tool in meson ninja ar "$CXX"; do
	if ! command -v "$tool" >/dev/null 2>&1; then
		echo "build-vector-shim: $tool not found on PATH" >&2
		exit 1
	fi
done

if [ ! -f "$TVG_SRC/meson.build" ]; then
	if ! command -v git >/dev/null 2>&1; then
		echo "build-vector-shim: git not found to fetch ThorVG $TVG_TAG" >&2
		exit 1
	fi
	rm -rf "$TVG_SRC"
	git clone --depth 1 --branch "$TVG_TAG" https://github.com/thorvg/thorvg.git "$TVG_SRC"
fi

if [ ! -f "$BUILDDIR/build.ninja" ]; then
	meson setup "$BUILDDIR" "$TVG_SRC" \
		-Dbuildtype=release \
		--default-library=static \
		-Dstatic=true \
		-Dengines=cpu \
		-Dloaders=svg,lottie,png,jpg,webp \
		-Dsavers= \
		-Dbindings= \
		-Dtools= \
		-Dextra= \
		-Dthreads=false \
		-Dsimd=true \
		-Dpartial=false \
		-Dtests=false \
		-Dlog=false
fi

ninja -C "$BUILDDIR"

TVG_LIB=$(find "$BUILDDIR/src" -maxdepth 1 -name 'libthorvg*.a' | head -n 1)
if [ -z "$TVG_LIB" ] || [ ! -f "$TVG_LIB" ]; then
	echo "build-vector-shim: could not find built libthorvg static archive in $BUILDDIR/src" >&2
	exit 1
fi

"$CXX" -std=c++14 -O2 -fno-exceptions -fno-rtti -DTVG_STATIC \
	-I"$TVG_SRC/inc" \
	-c "$SHIM/src/shim.cpp" \
	-o "$BUILDDIR/chiib_vector_shim.o"

mkdir -p "$OUTDIR"
TMP_OUT="$OUTDIR/libchiib_vector.a.tmp.$$"
rm -f "$TMP_OUT"
ar -M <<EOF
CREATE $TMP_OUT
ADDLIB $TVG_LIB
ADDMOD $BUILDDIR/chiib_vector_shim.o
SAVE
END
EOF
mv "$TMP_OUT" "$OUTDIR/libchiib_vector.a"
echo "build-vector-shim: wrote $OUTDIR/libchiib_vector.a ($(wc -c < "$OUTDIR/libchiib_vector.a") bytes)"
