#!/bin/sh
# Package prebuilt native shim archives for release distribution.
#
# Layout matches the chiib repo tree so extracting into a project's
# `vendor/chiib/` root populates:
#   - Linux desktop ThorVG vector shim
#   - Linux desktop Luau shim
#   - Android arm64/x86_64 Luau shims
#   - Linux desktop + Android arm64/x86_64 SQLite3 static archives
#   - Linux desktop + Android arm64/x86_64 ICU4X static archives
#   - Android arm64/x86_64 FreeType + HarfBuzz static archives
#
# Usage: sh scripts/package-shims.sh [out.tar.gz]
set -eu

ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
OUT="${1:-$ROOT/dist/chiib-shims-linux-x86_64.tar.gz}"

case "$OUT" in
	/*) ;;
	*) OUT="$(pwd)/$OUT" ;;
esac

FILES="
images/vector_shim/lib/linux_amd64/libchiib_vector.a
luau/shim/lib/linux_amd64/libchiib_luau.a
luau/shim/lib/android_arm64/libchiib_luau.a
luau/shim/lib/android_x86_64/libchiib_luau.a
db/sqlite/lib/linux_amd64/libchiib_sqlite.a
db/sqlite/lib/android_arm64/libchiib_sqlite.a
db/sqlite/lib/android_x86_64/libchiib_sqlite.a
i18n/icu4x_shim/lib/linux_amd64/libchiib_icu4x.a
i18n/icu4x_shim/lib/android_arm64/libchiib_icu4x.a
i18n/icu4x_shim/lib/android_x86_64/libchiib_icu4x.a
.android-deps/arm64/libfreetype.a
.android-deps/arm64/libharfbuzz.a
.android-deps/x86_64/libfreetype.a
.android-deps/x86_64/libharfbuzz.a
"

for f in $FILES; do
	if [ ! -f "$ROOT/$f" ]; then
		echo "package-shims: missing $f (build it first)" >&2
		exit 1
	fi
done

mkdir -p "$(dirname -- "$OUT")"
# shellcheck disable=SC2086
tar -C "$ROOT" -czf "$OUT" $FILES
echo "package-shims: wrote $OUT ($(wc -c < "$OUT") bytes)"
