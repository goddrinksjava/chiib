package logging

// Bounded, thread-safe structured log ring + core:log.Logger adapter for the
// Inspector Logs tab. Captures both explicit `inspect_log_push` calls and
// standard `core:log` output (with optional passthrough to a console logger).

import "base:runtime"
import "core:log"
import "core:mem"
import "core:strings"
import "core:sync"
import ui "chiib:ui"

// Log_Ref and Log_Line are defined in `chiib:ui` so both `chiib:logging` and
// `chiib:widgets` share the exact same types without coupling `logging` to
// `widgets` or `widgets` to `app`.
Log_Ref  :: ui.Log_Ref
Log_Line :: ui.Log_Line

DEFAULT_LOG_RING_CAP :: 2048

// Log_Ring owns a thread-safe bounded history of structured Log_Lines and
// unique tag names.
Log_Ring :: struct {
	mu:        sync.Mutex,
	allocator: mem.Allocator,
	max_lines: int,
	lines:     [dynamic]Log_Line,
	tags:      [dynamic]string,
	// Snapshot slice rebuilt lazily on the UI thread for zero-lock rendering.
	ui_lines:  [dynamic]Log_Line,
	ui_tags:   [dynamic]string,
	gen:       u64,
	ui_gen:    u64,
}

log_ring_init :: proc(r: ^Log_Ring, max_lines := DEFAULT_LOG_RING_CAP, allocator := context.allocator) {
	r.allocator = allocator
	r.max_lines = max_lines > 0 ? max_lines : DEFAULT_LOG_RING_CAP
	r.lines = make([dynamic]Log_Line, 0, min(r.max_lines, 128), allocator)
	r.tags = make([dynamic]string, 0, 16, allocator)
	r.ui_lines = make([dynamic]Log_Line, 0, min(r.max_lines, 128), allocator)
	r.ui_tags = make([dynamic]string, 0, 16, allocator)
}

@(private = "file")
free_log_line_strings :: proc(ln: ^Log_Line, al: mem.Allocator) {
	if len(ln.text) > 0 { delete(ln.text, al) }
	if len(ln.detail) > 0 { delete(ln.detail, al) }
	// `ln.tag` is interned inside `r.tags` so it is freed when `r.tags` is destroyed.
}

log_ring_clear :: proc(r: ^Log_Ring) {
	if r == nil { return }
	sync.mutex_lock(&r.mu)
	defer sync.mutex_unlock(&r.mu)
	al := r.allocator.procedure != nil ? r.allocator : context.allocator
	for &ln in r.lines {
		free_log_line_strings(&ln, al)
	}
	clear(&r.lines)
	r.gen += 1
}

log_ring_destroy :: proc(r: ^Log_Ring) {
	if r == nil { return }
	sync.mutex_lock(&r.mu)
	al := r.allocator.procedure != nil ? r.allocator : context.allocator
	for &ln in r.lines {
		free_log_line_strings(&ln, al)
	}
	delete(r.lines)
	for t in r.tags {
		if len(t) > 0 { delete(t, al) }
	}
	delete(r.tags)
	delete(r.ui_lines)
	delete(r.ui_tags)
	sync.mutex_unlock(&r.mu)
	r^ = {}
}

@(private = "file")
intern_tag_locked :: proc(r: ^Log_Ring, tag: string) -> string {
	if len(tag) == 0 { return "" }
	for existing in r.tags {
		if existing == tag { return existing }
	}
	al := r.allocator.procedure != nil ? r.allocator : context.allocator
	cloned := strings.clone(tag, al)
	append(&r.tags, cloned)
	return cloned
}

// log_ring_push appends a structured log entry (cloning strings into `r.allocator`).
// Safe to call from any thread.
log_ring_push :: proc(
	r: ^Log_Ring,
	level: log.Level,
	tag: string,
	text: string,
	detail := "",
	ref: Log_Ref = {},
) {
	if r == nil { return }
	sync.mutex_lock(&r.mu)
	defer sync.mutex_unlock(&r.mu)
	al := r.allocator.procedure != nil ? r.allocator : context.allocator

	if r.max_lines > 0 && len(r.lines) >= r.max_lines {
		// Drop oldest 10% in one shift to keep amortized O(1) cost.
		drop := max(r.max_lines / 10, 1)
		if drop > len(r.lines) { drop = len(r.lines) }
		for i in 0 ..< drop {
			free_log_line_strings(&r.lines[i], al)
		}
		copy(r.lines[0:], r.lines[drop:])
		resize(&r.lines, len(r.lines) - drop)
	}

	interned_tag := intern_tag_locked(r, tag)
	append(&r.lines, Log_Line{
		text      = strings.clone(text, al),
		has_level = true,
		level     = level,
		tag       = interned_tag,
		detail    = len(detail) > 0 ? strings.clone(detail, al) : "",
		ref       = ref,
	})
	r.gen += 1
}

// log_ring_sync_ui refreshes the UI-thread snapshot slices if new entries arrived.
log_ring_sync_ui :: proc(r: ^Log_Ring) -> ([]Log_Line, []string) {
	if r == nil { return nil, nil }
	sync.mutex_lock(&r.mu)
	defer sync.mutex_unlock(&r.mu)
	if r.ui_gen != r.gen {
		clear(&r.ui_lines)
		for ln in r.lines { append(&r.ui_lines, ln) }
		clear(&r.ui_tags)
		for t in r.tags { append(&r.ui_tags, t) }
		r.ui_gen = r.gen
	}
	return r.ui_lines[:], r.ui_tags[:]
}

