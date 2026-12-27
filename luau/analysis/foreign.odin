package luau_analysis

// Foreign interface to the optional Luau.Analysis static shim built by
// `scripts/build-luau-analysis-shim.sh`.
//
// Invariant: All C++ exceptions and Luau::Frontend internals stop inside
// `luau/analysis/shim/chiib_luau_analysis_shim.cpp`. Odin interacts solely via
// opaque `^Checker_Handle` pointers and C diagnostic arrays freed via
// `checker_free_diags`. No `foreign` blocks exist outside this file.

import "core:c"

when ODIN_OS == .Linux && ODIN_ARCH == .amd64 {
	foreign import chiib_luau_analysis {
		"../shim/lib/linux_amd64/libchiib_luau_analysis.a",
		"../shim/lib/linux_amd64/libchiib_luau.a",
		"system:stdc++",
		"system:m",
	}
}

Checker_Handle :: struct {}

C_Diag :: struct {
	line:     i32,
	col:      i32,
	end_line: i32,
	end_col:  i32,
	severity: u8,
	message:  cstring,
}

@(default_calling_convention = "c", link_prefix = "chiib_luau_")
foreign chiib_luau_analysis {
	checker_create     :: proc() -> ^Checker_Handle ---
	checker_destroy    :: proc(ck: ^Checker_Handle) ---
	checker_load_defs  :: proc(ck: ^Checker_Handle, pkg_name: cstring, src: [^]u8, src_len: c.size_t) -> c.int ---
	checker_check      :: proc(ck: ^Checker_Handle, mod_name: cstring, src: [^]u8, src_len: c.size_t, out_diags: ^[^]C_Diag, out_count: ^c.size_t) -> c.int ---
	checker_free_diags :: proc(diags: [^]C_Diag, count: c.size_t) ---
}
