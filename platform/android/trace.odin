#+build linux:android
package androidhost

// Native Android ATrace bindings (libandroid, API 23+) for Perfetto system
// trace integration.
//
// INVARIANT (contained unsafe, flagged per AGENTS.md): FFI to `libandroid`'s
// `ATrace_*` symbols lives here only. `trace_begin` checks `ATrace_isEnabled()`
// before copying the section name into a fixed stack buffer (zero heap
// allocation, truncated safely at 127 bytes with a NUL terminator).

import "core:c"

foreign import libandroid "system:android"

@(default_calling_convention = "c")
foreign libandroid {
	ATrace_isEnabled    :: proc() -> c.bool ---
	ATrace_beginSection :: proc(section_name: cstring) ---
	ATrace_endSection   :: proc() ---
}

// trace_enabled reports whether Android system tracing / Perfetto is currently
// capturing app-level ATrace sections.
trace_enabled :: proc() -> bool {
	return bool(ATrace_isEnabled())
}

// trace_begin starts an ATrace section named `name` when tracing is enabled.
// Zero heap allocations; names longer than 127 bytes are truncated.
trace_begin :: proc(name: string) {
	if !ATrace_isEnabled() { return }
	buf: [128]u8
	n := min(len(name), len(buf) - 1)
	for i in 0 ..< n {
		buf[i] = name[i]
	}
	buf[n] = 0
	ATrace_beginSection(cstring(raw_data(buf[:])))
}

// trace_end closes the most recently opened ATrace section when tracing is enabled.
trace_end :: proc() {
	if !ATrace_isEnabled() { return }
	ATrace_endSection()
}
