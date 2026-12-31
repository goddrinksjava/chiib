package i18n

// Foreign interface to the ICU4X 2.x static C-ABI shim built by
// `scripts/build-icu4x.sh`.
//
// Invariant (contained unsafe, flagged per AGENTS.md): Every `foreign` import
// and raw C-ABI call in `chiib:i18n` lives in this file. All string outputs
// write into Odin-owned stack/heap buffers with explicit capacity; no heap
// allocations cross the FFI boundary.

import "core:c"

when ODIN_PLATFORM_SUBTARGET == .Android && ODIN_ARCH == .arm64 {
	foreign import chiib_icu4x {
		"icu4x_shim/lib/android_arm64/libchiib_icu4x.a",
		"system:m",
	}
} else when ODIN_PLATFORM_SUBTARGET == .Android && ODIN_ARCH == .amd64 {
	foreign import chiib_icu4x {
		"icu4x_shim/lib/android_x86_64/libchiib_icu4x.a",
		"system:m",
	}
} else when ODIN_OS == .Linux && ODIN_ARCH == .amd64 {
	foreign import chiib_icu4x {
		"icu4x_shim/lib/linux_amd64/libchiib_icu4x.a",
		"system:pthread",
		"system:dl",
		"system:m",
	}
}

@(default_calling_convention = "c")
foreign chiib_icu4x {
	chiib_icu_plural_category  :: proc(locale_ptr: [^]u8, locale_len: c.size_t, n: i64) -> u8 ---
	chiib_icu_format_int       :: proc(locale_ptr: [^]u8, locale_len: c.size_t, value: i64, out_buf: [^]u8, out_cap: c.size_t) -> i32 ---
	chiib_icu_format_decimal   :: proc(locale_ptr: [^]u8, locale_len: c.size_t, value: f64, frac_digits: i32, out_buf: [^]u8, out_cap: c.size_t) -> i32 ---
	chiib_icu_format_gregorian :: proc(locale_ptr: [^]u8, locale_len: c.size_t, year: i32, month, day, hour, minute, second, style: u8, out_buf: [^]u8, out_cap: c.size_t) -> i32 ---
}
