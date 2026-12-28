package widgets

import "core:testing"
import ui "chiib:ui"

@(test)
test_toast_ttl_wake_and_dismiss :: proc(t: ^testing.T) {
	ctx := wctx()
	defer ui.destroy_context(&ctx)
	HOST :: u64(0x405701)
	TQ :: u64(0x70A5701)
	q: Toast_Queue
	defer toast_queue_destroy(&q)

	id := toast_push(&q, 1000, "Saved", "Config updated", .Ok, 2500)
	testing.expect(t, id == 1, "first toast id is 1")

	frame :: proc(ctx: ^ui.Context, q: ^Toast_Queue, now: i64) {
		ui.begin_frame(ctx, {640, 480}, 1, now)
		ui.column(ctx, ui.Options{key = HOST, width = ui.sizing_fixed(640), height = ui.sizing_fixed(480)})
		_ = banner(ctx, 0xBA11E8, "Info message", .Info, true)
		_ = toasts(ctx, TQ, q, HOST)
		ui.end(ctx)
		_ = ui.end_frame(ctx)
	}

	// Let entrance animation settle.
	for i in 0..<25 {
		frame(&ctx, &q, 1000 + i64(i * 16))
	}
	testing.expect(t, ctx.wake_at_ms == 3500, "toast schedules exact expiry wakeup without polling")

	// Advance past expiry; toast transitions to closing and eventually drops.
	frame(&ctx, &q, 3500)
	testing.expect(t, len(q.items) == 1 && q.items[0].closing, "toast enters closing state at TTL")
	for i in 1..<40 {
		frame(&ctx, &q, 3500 + i64(i * 16))
	}
	testing.expect_value(t, len(q.items), 0)
}
