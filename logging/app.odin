package logging

// App-level Log_Ring installer: registers a ring service that inspector,
// remote snapshots, and app callbacks share.

import "core:log"
import app "chiib:app"
import wdg "chiib:widgets"

// Install_Config configures logging.install.
Install_Config :: struct {
	max_lines: int, // 0 -> DEFAULT_LOG_RING_CAP
}

@(private = "file")
destroy_ring :: proc(a: ^app.Context, user: rawptr) {
	_ = user
	ring := app.service_get(a, Log_Ring)
	if ring == nil { return }
	al := a.allocator
	log_ring_destroy(ring)
	free(ring, al)
}

// install allocates and registers a Log_Ring service on `a`, destroyed on app
// shutdown. Returns the installed ring.
install :: proc(a: ^app.Context, cfg: Install_Config = {}) -> ^Log_Ring {
	if a == nil { return nil }
	if existing := app.service_get(a, Log_Ring); existing != nil { return existing }
	ring := new(Log_Ring, a.allocator)
	log_ring_init(ring, cfg.max_lines > 0 ? cfg.max_lines : DEFAULT_LOG_RING_CAP, a.allocator)
	app.service_set(a, ring)
	app.on_deinit(a, destroy_ring)
	return ring
}

// ring returns the installed Log_Ring service (nil when logging.install was
// not called).
ring :: proc(a: ^app.Context) -> ^Log_Ring {
	return app.service_get(a, Log_Ring)
}

// push appends a structured entry to the installed ring; no-op when no ring is
// installed. Pass a Log_Ref for clickable source jumps in the Logs tab.
push :: proc(
	a: ^app.Context,
	level: log.Level,
	tag: string,
	text: string,
	detail := "",
	ref: wdg.Log_Ref = {},
) {
	r := ring(a)
	if r != nil {
		log_ring_push(r, level, tag, text, detail, ref)
	}
}

// clear_ring empties the installed ring; no-op when no ring is installed.
clear_ring :: proc(a: ^app.Context) {
	r := ring(a)
	if r != nil { log_ring_clear(r) }
}
