package logging

import "core:log"
import "core:testing"
import app "chiib:app"

@(test)
test_log_ring_push_sync_clear :: proc(t: ^testing.T) {
	r: Log_Ring
	log_ring_init(&r, 4)
	defer log_ring_destroy(&r)
	log_ring_push(&r, .Info, "app", "hello", "detail")
	log_ring_push(&r, .Error, "net", "boom")
	lines, tags := log_ring_sync_ui(&r)
	testing.expect_value(t, len(lines), 2)
	testing.expect_value(t, len(tags), 2)
	testing.expect_value(t, lines[0].text, "hello")
	testing.expect_value(t, lines[1].level, log.Level.Error)
	log_ring_clear(&r)
	lines, _ = log_ring_sync_ui(&r)
	testing.expect_value(t, len(lines), 0)
}

@(test)
test_logging_install_service_push_and_shutdown :: proc(t: ^testing.T) {
	a: app.Context
	app.init(&a)
	defer app.shutdown(&a)

	r := install(&a, {max_lines = 8})
	testing.expect(t, r != nil)
	testing.expect_value(t, ring(&a), r)
	push(&a, .Info, "app", "hello")
	push(&a, .Error, "net", "boom")
	lines, tags := log_ring_sync_ui(r)
	testing.expect_value(t, len(lines), 2)
	testing.expect_value(t, len(tags), 2)
	testing.expect_value(t, lines[0].text, "hello")
	testing.expect_value(t, lines[1].level, log.Level.Error)
	clear_ring(&a)
	lines, _ = log_ring_sync_ui(r)
	testing.expect_value(t, len(lines), 0)
}
