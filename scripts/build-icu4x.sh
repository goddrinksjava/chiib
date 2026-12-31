#!/bin/sh
# Build the ICU4X 2.0 static C-ABI archive (`libchiib_icu4x.a`) used by
# `chiib:i18n` for full-locale Gregorian date/time, decimal, and CLDR plural
# formatting.
#
# Usage:
#   sh scripts/build-icu4x.sh            # builds linux_amd64
#   sh scripts/build-icu4x.sh --android  # builds android_arm64 + android_x86_64
#
# Outputs (gitignored):
#   i18n/icu4x_shim/lib/linux_amd64/libchiib_icu4x.a
#   i18n/icu4x_shim/lib/android_arm64/libchiib_icu4x.a
#   i18n/icu4x_shim/lib/android_x86_64/libchiib_icu4x.a
set -eu

ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
SHIM="$ROOT/i18n/icu4x_shim"
OUTDIR="$SHIM/lib"

DO_LINUX=1
DO_ANDROID=0
for arg in "$@"; do
	case "$arg" in
		--linux)   DO_LINUX=1; DO_ANDROID=0 ;;
		--android) DO_LINUX=0; DO_ANDROID=1 ;;
		--all)     DO_LINUX=1; DO_ANDROID=1 ;;
		*) echo "unknown arg: $arg" >&2; exit 1 ;;
	esac
done

command -v cargo >/dev/null 2>&1 || {
	echo "build-icu4x: cargo not found on PATH" >&2
	exit 1
}

if [ "$DO_LINUX" = "1" ]; then
	echo "== linux_amd64: ICU4X =="
	cargo build --manifest-path "$SHIM/Cargo.toml" --release
	mkdir -p "$OUTDIR/linux_amd64"
	cp "$SHIM/target/release/libchiib_icu4x.a" "$OUTDIR/linux_amd64/libchiib_icu4x.a"
	echo "linux_amd64 OK: $(wc -c < "$OUTDIR/linux_amd64/libchiib_icu4x.a") B"
fi

if [ "$DO_ANDROID" = "1" ]; then
	for pair in "android_arm64:aarch64-linux-android" "android_x86_64:x86_64-linux-android"; do
		abi=${pair%%:*}
		tgt=${pair#*:}
		echo "== $abi: ICU4X ($tgt) =="
		cargo build --manifest-path "$SHIM/Cargo.toml" --release --target "$tgt"
		mkdir -p "$OUTDIR/$abi"
		cp "$SHIM/target/$tgt/release/libchiib_icu4x.a" "$OUTDIR/$abi/libchiib_icu4x.a"
		echo "$abi OK: $(wc -c < "$OUTDIR/$abi/libchiib_icu4x.a") B"
	done
fi
