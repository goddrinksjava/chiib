#!/bin/sh
# Optional Android cross-compile gate (Slice A1). Requires ODIN_ANDROID_NDK
# (NDK r30 or compatible). Runs typecheck for both target ABIs at API 34 and,
# when ODIN_ANDROID_FT_LIBS is set to a directory containing
#   <root>/x86_64/{libfreetype.a,libharfbuzz.a}
#   <root>/arm64/{libfreetype.a,libharfbuzz.a}
# links a real shared library consumer importing ui/text/vk_backend/shell/
# http/material3/images/platform/android and verifies NEEDED contains only
# Bionic/platform libraries (no Wayland/Fontconfig/
# soname deps and no libvulkan.so.1). libfreetype.a contains FreeType with
# libpng merged in (single system:freetype archive layout); PNG's zlib
# dependency resolves against the NDK public libz.so via -lz at final link.
# The static HarfBuzz archive must include the hb-ft bridge (compiled with
# HAVE_FREETYPE) and must not pull libc++ runtime symbols (HAVE_PTHREAD,
# -fno-exceptions -fno-rtti); the Spike A0 amalgam archive lacked hb-ft.cc and
# is not sufficient for a real link.
set -eu
ROOT=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
cd "$ROOT"

if [ -z "${ODIN_ANDROID_NDK:-}" ]; then
	echo "skip: ODIN_ANDROID_NDK not set"
	exit 0
fi
export ODIN_ANDROID_NDK

pkgs="platform platform/mobile platform/android render ui widgets widgets/material3 buffer images text http storage db i18n capabilities backends/software backends/vulkan shell video audio audio/aaudio video/android"
for pair in x86_64:linux_amd64 arm64:linux_arm64; do
	target=${pair#*:}
	abi=${pair%%:*}
	for pkg in $pkgs; do
		odin check "$pkg" -collection:chiib=. \
			-target:"$target" -subtarget:android -minimum-os-version:34 -no-entry-point
	done
	echo "android check OK: $abi"
done

if [ -z "${ODIN_ANDROID_FT_LIBS:-}" ]; then
	echo "skip link test: ODIN_ANDROID_FT_LIBS not set"
	exit 0
fi

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
cat > "$tmp/main.odin" <<'ODIN'
package androidlink
import ui "chiib:ui"
import t "chiib:text"
import vk_backend "chiib:backends/vulkan"
import sh "chiib:shell"
import h "chiib:http"
import m3 "chiib:widgets/material3"
import im "chiib:images"
import and "chiib:platform/android"

@(export)
android_link_probe :: proc() {
	ctx: ui.Context
	ui.init(&ctx, context.allocator)
	ui.destroy_context(&ctx)
	c: t.Cache
	if t.init(&c, context.allocator) == .None { t.deinit(&c) }
	b: vk_backend.Backend
	if vk_backend.device_create(&b, context.allocator, false, false) == .None { vk_backend.backend_deinit(&b) }
	s: sh.Shell
	_ = sh.shell_step_window(&s, nil, nil, nil, 0)
	tr := h.default_transport({})
	if tr.destroy != nil { tr.destroy(tr.user) }
	_ = m3.scheme_from_seed(ui.hex(0x6750A4), false)
	_ = and.monet_scheme_source()
	_, _ = im.decode_bytes(nil, context.allocator)
}
ODIN

for pair in x86_64:linux_amd64 arm64:linux_arm64; do
	abi=${pair%%:*}
	target=${pair#*:}
	libdir="$ODIN_ANDROID_FT_LIBS/$abi"
	[ -f "$libdir/libfreetype.a" ] && [ -f "$libdir/libharfbuzz.a" ] || {
		echo "missing FreeType/HarfBuzz archives in $libdir" >&2
		exit 1
	}
	so="$tmp/libprobe-$abi.so"
	odin build "$tmp" -collection:chiib=. -target:"$target" -subtarget:android \
		-minimum-os-version:34 -build-mode:shared -no-entry-point \
		-extra-linker-flags:"-L$libdir -lz" -out:"$so"
	needed=$(readelf -d "$so" | sed -n 's/.*Shared library: \[\(.*\)\]/\1/p')
	for lib in $needed; do
		case "$lib" in
			libandroid.so|libjnigraphics.so|libnativewindow.so|liblog.so|libdl.so|libm.so|libc.so|libz.so) ;;
			*)
				echo "unexpected NEEDED in $abi probe: $lib" >&2
				exit 1
				;;
		esac
	done
	case "$needed" in
		*wayland*|*fontconfig*|*freetype.so*|*harfbuzz.so*|*vulkan.so.1*)
			echo "forbidden NEEDED dependency in $abi probe: $needed" >&2
			exit 1
			;;
	esac
	echo "android link OK: $abi ($(echo $needed | tr '\n' ' '))"
done
