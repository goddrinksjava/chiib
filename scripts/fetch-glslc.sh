#!/bin/sh
# Fetch the pinned LunarG Vulkan SDK glslc (+ spirv-val) into a gitignored cache.
# Artifacts are compiled with this exact toolchain; system glslc versions are
# not byte-compatible across releases. Pinned to LunarG Vulkan SDK 1.4.370.0
# (shaderc v2026.5-rc1, spirv-tools v2026.5).
#
# Prints the path to glslc on stdout; diagnostics go to stderr.
# Cache root: $CHIIB_TOOLS_DIR (default: <repo>/.tools).
# To use another compiler, set GLSLC=/path/to/glslc for compile-vulkan-shaders.sh
# (this script is only called when GLSLC is unset).
set -eu

ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
TOOLS_DIR=${CHIIB_TOOLS_DIR:-"$ROOT/.tools"}
SDK_VERSION=1.4.370.0
TAG="vulkansdk-$SDK_VERSION-linux-x86_64"
DEST="$TOOLS_DIR/$TAG"
BIN="$DEST/bin/glslc"
VAL="$DEST/bin/spirv-val"

case "$(uname -s):$(uname -m)" in
	Linux:x86_64) ;;
	*)
		echo "fetch-glslc: pinned Vulkan SDK archive is Linux x86_64; set GLSLC to a matching compiler" >&2
		exit 1
		;;
esac

if [ -x "$BIN" ] && [ -x "$VAL" ]; then
	printf '%s\n' "$BIN"
	exit 0
fi

TARBALL="vulkansdk-linux-x86_64-${SDK_VERSION}.tar.xz"
URL="https://sdk.lunarg.com/sdk/download/${SDK_VERSION}/linux/${TARBALL}"
TARBALL_SHA256=bb620dd5874ca198e07aebaff9a5824af6dc15074927dc93c43dc525bf42fdc4

downloads="$TOOLS_DIR/downloads"
mkdir -p "$downloads"
archive="$downloads/$TARBALL"

if [ ! -f "$archive" ] || ! printf '%s  %s\n' "$TARBALL_SHA256" "$archive" | sha256sum -c - >/dev/null 2>&1; then
	tmp="$archive.tmp.$$"
	echo "download $URL" >&2
	if ! curl -L --fail --retry 2 --silent --show-error -o "$tmp" "$URL"; then
		rm -f "$tmp"
		echo "download failed: $URL" >&2
		exit 1
	fi
	if ! printf '%s  %s\n' "$TARBALL_SHA256" "$tmp" | sha256sum -c - >/dev/null 2>&1; then
		rm -f "$tmp"
		echo "SHA-256 mismatch for $URL" >&2
		exit 1
	fi
	mv "$tmp" "$archive"
fi

work=$(mktemp -d "${TMPDIR:-/tmp}/chiib-glslc.XXXXXX")
trap 'rm -rf "$work"' EXIT
tar -xJf "$archive" -C "$work" \
	"${SDK_VERSION}/x86_64/bin/glslc" \
	"${SDK_VERSION}/x86_64/bin/spirv-val"

[ -x "$work/${SDK_VERSION}/x86_64/bin/glslc" ] || {
	echo "glslc binary missing from $TARBALL" >&2
	exit 1
}
[ -x "$work/${SDK_VERSION}/x86_64/bin/spirv-val" ] || {
	echo "spirv-val binary missing from $TARBALL" >&2
	exit 1
}

rm -rf "$DEST"
mkdir -p "$DEST/bin"
cp "$work/${SDK_VERSION}/x86_64/bin/glslc" "$BIN"
cp "$work/${SDK_VERSION}/x86_64/bin/spirv-val" "$VAL"
chmod +x "$BIN" "$VAL"
"$BIN" --version > "$DEST/VERSION"

if ! "$BIN" --version >/dev/null 2>&1; then
	echo "pinned glslc failed to run from $DEST" >&2
	exit 1
fi
rm -f "$archive"
printf '%s\n' "$BIN"
