package inspect

// Controller-side logging helpers over chiib:logging. apps that only need a
// thread-safe log ring in release builds import chiib:logging directly so the
// inspector package is not required.

import "core:log"
import "core:strings"
import app "chiib:app"
import lg "chiib:logging"
import wdg "chiib:widgets"

Log_Ring :: lg.Log_Ring
DEFAULT_LOG_RING_CAP :: lg.DEFAULT_LOG_RING_CAP

log_ring_init :: proc(r: ^Log_Ring, max_lines := DEFAULT_LOG_RING_CAP, allocator := context.allocator) {
	lg.log_ring_init(r, max_lines, allocator)
}
log_ring_clear :: proc(r: ^Log_Ring) { lg.log_ring_clear(r) }
log_ring_destroy :: proc(r: ^Log_Ring) { lg.log_ring_destroy(r) }
log_ring_push :: proc(
	r: ^Log_Ring,
	level: log.Level,
	tag: string,
	text: string,
	detail := "",
	ref: wdg.Log_Ref = {},
) {
	lg.log_ring_push(r, level, tag, text, detail, ref)
}
log_ring_sync_ui :: proc(r: ^Log_Ring) -> ([]wdg.Log_Line, []string) {
	return lg.log_ring_sync_ui(r)
}

// --- Controller convenience & core:log.Logger adapter -----------------------

// inspect_log_ring returns the ring the controller's Logs tab reads: the
// shared logging.Log_Ring app service when installed, else ctrl.log_ring.
inspect_log_ring :: proc(ctrl: ^Controller) -> ^Log_Ring {
	if ctrl == nil { return nil }
	if ctrl.log_ring_external != nil { return ctrl.log_ring_external }
	return &ctrl.log_ring
}

// inspect_attach_logging binds the shared chiib:logging app service ring to
// `ctrl` so overlay logs and remote logs observe the same entries.
inspect_attach_logging :: proc(ctrl: ^Controller, a: ^app.Context) {
	if ctrl == nil || a == nil { return }
	if r := app.service_get(a, lg.Log_Ring); r != nil {
		ctrl.log_ring_external = r
	}
}

// inspect_log_push appends a structured log entry to the controller log ring and notifies
// any registered extension `on_log` observers. Safe to call from any thread.
inspect_log_push :: proc(
	ctrl: ^Controller,
	level: log.Level,
	tag: string,
	text: string,
	detail := "",
	ref: wdg.Log_Ref = {},
) {
	if ctrl == nil { return }
	log_ring_push(inspect_log_ring(ctrl), level, tag, text, detail, ref)
	// Notify extensions (read-only view of the pushed line).
	ln := wdg.Log_Line{
		text      = text,
		has_level = true,
		level     = level,
		tag       = tag,
		detail    = detail,
		ref       = ref,
	}
	for &ext in ctrl.extensions {
		if ext.on_log != nil {
			ext.on_log(&ln, ext.user)
		}
	}
	controller_mark_dirty(ctrl)
}

// Logger_Data holds state for a core:log.Logger that routes into an Inspector Controller.
Logger_Data :: struct {
	ctrl:        ^Controller,
	default_tag: string,
	passthrough: log.Logger, // optional underlying logger (e.g. console)
}

@(private = "file")
inspect_logger_proc :: proc(
	data: rawptr,
	level: log.Level,
	text: string,
	options: log.Options,
	location := #caller_location,
) {
	ld := cast(^Logger_Data)data
	if ld == nil { return }
	if ld.passthrough.procedure != nil && level >= ld.passthrough.lowest_level {
		ld.passthrough.procedure(ld.passthrough.data, level, text, options, location)
	}
	if ld.ctrl != nil {
		// Support optional `[tag] message` prefix convention from standard core:log calls.
		tag := ld.default_tag
		msg := text
		if len(text) > 3 && text[0] == '[' {
			if close_b := strings.index_byte(text, ']'); close_b > 1 && close_b < 24 {
				tag = text[1:close_b]
				msg = strings.trim_left_space(text[close_b + 1:])
			}
		}
		if len(tag) == 0 { tag = "app" }
		inspect_log_push(ld.ctrl, level, tag, msg)
	}
}

// inspect_logger creates a core:log.Logger that captures logs into `ctrl.log_ring`
// and optionally forwards them to `passthrough`. `storage` must outlive the logger.
inspect_logger :: proc(
	storage: ^Logger_Data,
	ctrl: ^Controller,
	default_tag := "app",
	passthrough: log.Logger = {},
	lowest := log.Level.Debug,
) -> log.Logger {
	storage^ = Logger_Data{
		ctrl        = ctrl,
		default_tag = default_tag,
		passthrough = passthrough,
	}
	return log.Logger{
		procedure    = inspect_logger_proc,
		data         = storage,
		lowest_level = lowest,
		options      = log.Default_Console_Logger_Opts,
	}
}
