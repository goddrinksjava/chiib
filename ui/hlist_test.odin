package ui

import "core:mem"
import "core:testing"

@(private = "file")
hlist_test_id :: proc(i: i32, _: rawptr) -> u64 {
	return u64(i + 1) * 101
}

@(test)
test_hlist_window_variable_widths_and_reveal :: proc(t: ^testing.T) {
	ctx: Context
	init(&ctx)
	defer destroy_context(&ctx)

	hl: HList_State
	defer hlist_free(&hl)
	sc: Scroll_State

	run :: proc(ctx: ^Context, hl: ^HList_State, sc: ^Scroll_State, now: i64) -> (i32, i32) {
		begin_frame(ctx, {300, 120}, 1, now)
		first, last: i32
		if scroll_scope(ctx, {key = key_from(0, "hs"), width = fixed(300), height = fixed(120), flow = .Row}, sc) {
			if f, l, ok := hlist_scope(ctx, hl, sc, 300, 100, hlist_test_id, 1, 100); ok {
				first, last = f, l
				for i in f..<l {
					// Variable widths: even = 80px, odd = 120px
					w: Px = (i % 2 == 0) ? 80 : 120
					box(ctx, {key = hlist_item_key(hl, hlist_test_id(i, nil)), width = fixed(w), height = fill()})
				}
			}
		}
		_ = end_frame(ctx)
		return first, last
	}

	f0, l0 := run(&ctx, &hl, &sc, 100)
	testing.expect(t, f0 == 0 && l0 > 0 && l0 < 15, "only visible window + edge items declared")

	// Frame 2 picks up measured widths (80 / 120).
	_, _ = run(&ctx, &hl, &sc, 116)
	testing.expect(t, hl.cum[1] == 80, "item 0 measured width = 80")
	testing.expect(t, hl.cum[2] == 200, "item 0+1 measured width = 80+120")

	// Reveal item 50 scrolls directly to cum[50].
	hlist_reveal(&hl, &sc, 50)
	f2, l2 := run(&ctx, &hl, &sc, 132)
	testing.expect(t, f2 <= 50 && l2 > 50, "item 50 is inside the declared window")
}

@(test)
test_hlist_snap_step_settles_to_nearest_item :: proc(t: ^testing.T) {
	ctx: Context
	init(&ctx)
	defer destroy_context(&ctx)

	hl: HList_State
	defer hlist_free(&hl)
	sc: Scroll_State

	// Seed 10 items of 100px each.
	begin_frame(&ctx, {300, 120}, 1, 100)
	if scroll_scope(&ctx, {key = key_from(0, "snap_hs"), width = fixed(300), height = fixed(120), flow = .Row}, &sc) {
		if f, l, ok := hlist_scope(&ctx, &hl, &sc, 300, 10, hlist_test_id, 1, 100); ok {
			for i in f..<l {
				box(&ctx, {key = hlist_item_key(&hl, hlist_test_id(i, nil)), width = fixed(100), height = fill()})
			}
		}
	}
	_ = end_frame(&ctx)

	// Place scroll_x at 165 -> closer to item 2 (200px) than item 1 (100px).
	sc.scroll_x = 165
	begin_frame(&ctx, {300, 120}, 1, 150)
	idx := hlist_snap_step(&ctx, &hl, &sc)
	testing.expect_value(t, idx, i32(2))
	testing.expect(t, sc.scroll_x > 165 && sc.scroll_x <= 200, "snaps toward 200px")
	testing.expect(t, ctx.wake_at_ms >= 0, "wakes while settling")
	_ = end_frame(&ctx)

	// With motion_scale == 0, snaps immediately and does not wake.
	ctx.motion_scale = 0
	begin_frame(&ctx, {300, 120}, 1, 166)
	idx2 := hlist_snap_step(&ctx, &hl, &sc)
	testing.expect_value(t, idx2, i32(2))
	testing.expect_value(t, sc.scroll_x, Px(200))
	testing.expect_value(t, ctx.wake_at_ms, i64(-1))
	_ = end_frame(&ctx)
}

@(test)
test_hlist_steady_state_zero_alloc :: proc(t: ^testing.T) {
	ta: mem.Tracking_Allocator
	mem.tracking_allocator_init(&ta, context.allocator)
	defer mem.tracking_allocator_destroy(&ta)
	context.allocator = mem.tracking_allocator(&ta)

	ctx: Context
	init(&ctx)
	defer destroy_context(&ctx)

	hl: HList_State
	defer hlist_free(&hl)
	sc: Scroll_State

	step :: proc(ctx: ^Context, hl: ^HList_State, sc: ^Scroll_State, now: i64) {
		begin_frame(ctx, {300, 120}, 1, now)
		if scroll_scope(ctx, {key = key_from(0, "zs"), width = fixed(300), height = fixed(120), flow = .Row}, sc) {
			if f, l, ok := hlist_scope(ctx, hl, sc, 300, 200, hlist_test_id, 1, 100); ok {
				for i in f..<l {
					box(ctx, {key = hlist_item_key(hl, hlist_test_id(i, nil)), width = fixed(100), height = fill()})
				}
			}
		}
		_ = end_frame(ctx)
	}

	sc.scroll_x = 250
	for i in 0..<6 {
		sc.scroll_x += 10
		step(&ctx, &hl, &sc, i64(100 + i * 16))
	}
	base := ta.total_allocation_count
	for i in 0..<10 {
		sc.scroll_x += 12
		step(&ctx, &hl, &sc, i64(200 + i * 16))
	}
	testing.expect_value(t, ta.total_allocation_count, base)
}
