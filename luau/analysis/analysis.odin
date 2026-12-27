package luau_analysis

import "core:c"
import "core:mem"
import "core:strings"

// CHIIB_DEFS embeds the canonical `chiib.d.luau` type definitions so
// `checker_init` works out of the box on desktop and Android with zero
// external files.
CHIIB_DEFS :: #load("../chiib.d.luau", string)

// Severity distinguishes type/syntax errors from lint warnings.
Severity :: enum u8 {
	Error   = 0,
	Warning = 1,
}

// Diagnostic is one static type-checker or linter finding (1-indexed line/col).
Diagnostic :: struct {
	line:     i32,
	col:      i32,
	end_line: i32,
	end_col:  i32,
	severity: Severity,
	message:  string,
}

// Checker wraps a `Luau::Frontend` preloaded with `chiib.d.luau` (and any extra
// app-specific `.d.luau` definition files).
Checker :: struct {
	handle: ^Checker_Handle,
}

// checker_init creates a `Checker` and optionally preloads `CHIIB_DEFS`.
checker_init :: proc(ck: ^Checker, load_chiib_defs := true) -> bool {
	ck.handle = checker_create()
	if ck.handle == nil { return false }
	if load_chiib_defs {
		if !load_defs(ck, "@chiib", CHIIB_DEFS) {
			checker_destroy(ck.handle)
			ck.handle = nil
			return false
		}
	}
	return true
}

// checker_deinit destroys the underlying `Luau::Frontend`.
checker_deinit :: proc(ck: ^Checker) {
	if ck == nil || ck.handle == nil { return }
	checker_destroy(ck.handle)
	ck.handle = nil
}

// load_defs parses and registers a `.d.luau` type definition file into `ck`'s
// global environment (e.g. for app-registered plugins or custom widgets).
load_defs :: proc(ck: ^Checker, pkg_name, defs_source: string) -> bool {
	if ck == nil || ck.handle == nil { return false }
	pkg_c := strings.clone_to_cstring(pkg_name, context.temp_allocator)
	return checker_load_defs(ck.handle, pkg_c, raw_data(defs_source), c.size_t(len(defs_source))) != 0
}

// check runs Luau's `--!strict` static type-checker and linter on `source` and
// returns owned diagnostics allocated with `allocator`. Free with
// `diagnostics_destroy`.
check :: proc(ck: ^Checker, module_name, source: string, allocator := context.allocator) -> []Diagnostic {
	if ck == nil || ck.handle == nil { return nil }
	mod_c := strings.clone_to_cstring(module_name, context.temp_allocator)
	raw_diags: [^]C_Diag = nil
	count: c.size_t = 0
	if checker_check(ck.handle, mod_c, raw_data(source), c.size_t(len(source)), &raw_diags, &count) == 0 {
		return nil
	}
	defer checker_free_diags(raw_diags, count)
	if count == 0 || raw_diags == nil { return nil }

	out := make([]Diagnostic, int(count), allocator)
	for i in 0 ..< int(count) {
		d := raw_diags[i]
		out[i] = Diagnostic{
			line     = d.line,
			col      = d.col,
			end_line = d.end_line,
			end_col  = d.end_col,
			severity = d.severity == 0 ? .Error : .Warning,
			message  = d.message != nil ? strings.clone(string(d.message), allocator) : "",
		}
	}
	return out
}

// diagnostics_destroy frees a slice returned by `check`.
diagnostics_destroy :: proc(diags: []Diagnostic, allocator := context.allocator) {
	for d in diags {
		delete(d.message, allocator)
	}
	delete(diags, allocator)
}

// has_errors reports whether `diags` contains any `.Error` diagnostic.
has_errors :: proc(diags: []Diagnostic) -> bool {
	for d in diags {
		if d.severity == .Error { return true }
	}
	return false
}
