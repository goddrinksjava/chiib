package ui

import "core:mem"
import "core:testing"
import r "chiib:render"

mock_measure :: proc(text: string, font_size: Px, max_w: Px) -> Vec2 {
	// deterministic fake metrics: 8px per char, 16px line, wraps at max_w
	per := Px(8)
	w := Px(len(text)) * per
	if max_w > 0 && w > max_w && max_w >= per {
		lines := Px(int(w / max_w) + 1)
		return {max_w, lines * 16}
	}
	return {w, 16}
}

new_test_context :: proc(alloc := context.allocator) -> Context {
	ctx := Context{measure_proc = mock_measure, measure_font_size = 16, motion_scale = 1}
	keymap_init(&ctx)
	return ctx
}

find_node_index :: proc(ctx: ^Context, key: u64) -> i32 {
	t := cur_tree(ctx)
	for i in 0..<len(t.nodes) {
		if t.nodes[i].key == key { return i32(i) }
	}
	return -1
}

@(test)
test_node_size :: proc(t: ^testing.T) {
	testing.expect(t, size_of(Node) == 32)
	testing.expect(t, offset_of(Node, key) == 16)
	testing.expect(t, offset_of(Node, extra_idx) == 12)
	testing.expect(t, offset_of(Node, decor_idx) == 28)
	testing.expect(t, size_of(Decl) == 32)
	testing.expect(t, size_of(Extra_Entry) == 104) // slice 5: max member is Text_Extra (88) + header
	testing.expect(t, size_of(Custom_Extra) == 16)
	testing.expect(t, size_of(Text_Extra) == 88) // sep copied into text_bytes as offset/len
	testing.expect(t, size_of(Texture_Extra) == 36) // real fields (slice 3a)
	testing.expect(t, size_of(Path_Extra) == 56) // arena ranges incl. starts, no dynamic (slice 3a)
}

@(test)
test_row_layout :: proc(t: ^testing.T) {
	ctx := new_test_context()
	defer destroy_context(&ctx)
	begin_frame(&ctx, {800, 600}, 1, 0)
	root_k := key(&ctx, "root")
	if idx := row(&ctx, {key = root_k, width = sizing_fill(), height = sizing_fixed(40)}); idx >= 0 {
		a := box(&ctx, {key = key(&ctx, "a"), width = sizing_fixed(100), height = sizing_fixed(20)})
		b := box(&ctx, {key = key(&ctx, "b"), width = sizing_fixed(50), height = sizing_fixed(20)})
		testing.expect(t, a >= 0 && b >= 0)
		end(&ctx)
	}
	err := end_frame(&ctx)
	testing.expect(t, err == .None)
	r := root_rect(&ctx)
	testing.expect(t, r.w == 800 && r.h == 40, "root rect mismatch")
	ct := cur_tree(&ctx)
	testing.expect(t, ct.rects[1].x == 0 && ct.rects[1].w == 100)
	testing.expect(t, ct.rects[2].x == 100 && ct.rects[2].w == 50)
}

@(test)
test_column_fit :: proc(t: ^testing.T) {
	ctx := new_test_context()
	defer destroy_context(&ctx)
	begin_frame(&ctx, {800, 600}, 1, 0)
	if idx := column(&ctx, {key = key(&ctx, "col")}); idx >= 0 {
		box(&ctx, {width = sizing_fixed(30), height = sizing_fixed(10)})
		box(&ctx, {width = sizing_fixed(40), height = sizing_fixed(15)})
		end(&ctx)
	}
	testing.expect(t, end_frame(&ctx) == .None)
	r := root_rect(&ctx)
	// Fit/Fit column: width = widest kid, height = sum
	testing.expect(t, r.w == 40 && r.h == 25, "column fit mismatch")
}

@(test)
test_fill_distribution :: proc(t: ^testing.T) {
	ctx := new_test_context()
	defer destroy_context(&ctx)
	begin_frame(&ctx, {300, 100}, 1, 0)
	if idx := row(&ctx, {key = key(&ctx, "row"), width = sizing_fixed(300), height = sizing_fixed(20)}); idx >= 0 {
		box(&ctx, {width = sizing_fixed(60), height = sizing_fixed(20)})
		box(&ctx, {width = sizing_fill(1), height = sizing_fixed(20)})
		box(&ctx, {width = sizing_fill(1), height = sizing_fixed(20)})
		end(&ctx)
	}
	testing.expect(t, end_frame(&ctx) == .None)
	ct := cur_tree(&ctx)
	// 300 - 60 = 240 leftover, two fills -> 120 each
	testing.expect(t, ct.sizes[2].x == 120 && ct.sizes[3].x == 120)
	testing.expect(t, ct.rects[2].x == 60 && ct.rects[3].x == 180)
}

@(test)
test_duplicate_key_anonymous :: proc(t: ^testing.T) {
	ctx := new_test_context()
	defer destroy_context(&ctx)
	begin_frame(&ctx, {100, 100}, 1, 0)
	k := key(&ctx, "dup")
	box(&ctx, {key = k, width = sizing_fixed(10), height = sizing_fixed(10)})
	box(&ctx, {key = k, width = sizing_fixed(10), height = sizing_fixed(10)})
	ct := cur_tree(&ctx)
	testing.expect(t, ct.nodes[0].key == k)
	testing.expect(t, ct.nodes[1].key == 0, "second duplicate must be anonymous")
	testing.expect(t, ctx.dup_count == 1)
}

@(test)
test_last_rect_second_frame :: proc(t: ^testing.T) {
	ctx := new_test_context()
	defer destroy_context(&ctx)
	k_root := key(&ctx, "r")
	k_a := key(&ctx, "a")
	declare := proc(ctx: ^Context, kr, ka: u64) {
		if idx := row(ctx, {key = kr, width = sizing_fixed(200), height = sizing_fixed(20)}); idx >= 0 {
			box(ctx, {key = ka, width = sizing_fixed(42), height = sizing_fixed(20)})
			end(ctx)
		}
	}
	begin_frame(&ctx, {800, 600}, 1, 0)
	declare(&ctx, k_root, k_a)
	testing.expect(t, end_frame(&ctx) == .None)
	// first frame: no previous
	_, ok := last_rect(&ctx, k_a)
	testing.expect(t, !ok)
	begin_frame(&ctx, {800, 600}, 1, 16)
	r, ok2 := last_rect(&ctx, k_a)
	testing.expect(t, ok2 && r.w == 42)
	declare(&ctx, k_root, k_a)
	testing.expect(t, end_frame(&ctx) == .None)
}

@(test)
test_balance_overpop :: proc(t: ^testing.T) {
	ctx := new_test_context()
	defer destroy_context(&ctx)
	begin_frame(&ctx, {100, 100}, 1, 0)
	// under-pop: an open container left unclosed is a typed error,
	// recovered by end_frame's force-close (must not crash or trap)
	row(&ctx, {width = sizing_fixed(50), height = sizing_fixed(20)})
	testing.expect(t, end_frame(&ctx) == .Unbalanced, "under-pop binds Unbalanced")
	testing.expect(t, len(ctx.open) == 0, "force-closed by end_frame")
}

@(test)
test_z_inherits_from_parent :: proc(t: ^testing.T) {
	ctx := new_test_context()
	defer destroy_context(&ctx)
	begin_frame(&ctx, {200, 100}, 1, 0)
	row(&ctx, {z = 7, width = sizing_fixed(200), height = sizing_fixed(100)})
	box(&ctx, {width = sizing_fixed(10), height = sizing_fixed(10)})
	box(&ctx, {z = 2, width = sizing_fixed(10), height = sizing_fixed(10)})
	row(&ctx, {width = sizing_fixed(10), height = sizing_fixed(10)})
	box(&ctx, {width = sizing_fixed(5), height = sizing_fixed(5)})
	end(&ctx)
	end(&ctx)
	testing.expect(t, end_frame(&ctx) == .None)
	tt := cur_tree(&ctx)
	testing.expect(t, tt.zs[0] == 7)
	testing.expect(t, tt.zs[1] == 7, "zero z inherits parent")
	testing.expect(t, tt.zs[2] == 9, "non-zero z adds relative to parent")
	testing.expect(t, tt.zs[4] == 7, "inheritance crosses anonymous container")
}

@(test)
test_leaf_clip_restores_for_sibling :: proc(t: ^testing.T) {
	ctx := new_test_context()
	defer destroy_context(&ctx)
	begin_frame(&ctx, {300, 100}, 1, 0)
	row(&ctx, {width = sizing_fixed(300), height = sizing_fixed(100)})
	box(&ctx, {key = 0xC1, width = sizing_fixed(50), height = sizing_fixed(50), clip = .Local, bg = pack_srgb8(10, 20, 30, 255)})
	box(&ctx, {key = 0xC2, width = sizing_fixed(50), height = sizing_fixed(50), bg = pack_srgb8(200, 10, 10, 255)})
	end(&ctx)
	testing.expect(t, end_frame(&ctx) == .None)
	cl := &ctx.cmds
	seen_a := false
	seen_b := false
	for c in cl.cmds {
		if c.tag != .Rect { continue }
		if c.rect[2] == 50 && c.payload >= 0 {
			p := cl.rects[c.payload]
			if p.fill.r < 0.1 && p.fill.g < 0.1 {
				testing.expect(t, c.clip_idx >= 0, "clipped leaf carries clip")
				seen_a = true
			} else if p.fill.r > 0.5 {
				testing.expect(t, c.clip_idx == r.NO_CLIP, "leaf clip does not leak to sibling")
				seen_b = true
			}
		}
	}
	testing.expect(t, seen_a && seen_b)
}

@(test)
test_keymap_reuse_and_prev :: proc(t: ^testing.T) {
	ctx := new_test_context()
	defer destroy_context(&ctx)
	// find three keys with the same initial slot at cap 16
	mask: u64 = 15
	slot_of :: proc(k: u64, m: u64) -> u64 { return (k ~ (k >> 29)) & m }
	k1: u64 = 1
	for slot_of(k1, mask) != 0 { k1 += 1 }
	k2: u64 = k1 + 1
	for slot_of(k2, mask) != slot_of(k1, mask) { k2 += 1 }

	ctx.build_index = 1
	testing.expect(t, keymap_insert(&ctx, k1, 10))
	testing.expect(t, keymap_insert(&ctx, k2, 11))
	testing.expect(t, !keymap_insert(&ctx, k1, 12), "duplicate in same frame rejected")

	// consecutive frame: prev_idx is the last frame's index
	ctx.build_index = 2
	testing.expect(t, keymap_insert(&ctx, k1, 20))
	si, ok, cur := keymap_lookup(&ctx, k1)
	testing.expect(t, ok && cur)
	testing.expect(t, ctx.keymap[si].prev_idx == 10 && ctx.keymap[si].cur_idx == 20, "prev preserved")
	// second key left dead one generation: its slot must not be clobbered while
	// still reachable in the probe chain when a colliding insert happens at 3 gens
	ctx.build_index = 3
	testing.expect(t, keymap_insert(&ctx, k2, 21), "k2 re-inserted after gap")
	testing.expect(t, keymap_insert(&ctx, k1, 30))
	si2, ok2, cur2 := keymap_lookup(&ctx, k2)
	testing.expect(t, ok2 && cur2 && ctx.keymap[si2].cur_idx == 21, "colliding chain intact")
}

@(test)
test_nested_fill_heights :: proc(t: ^testing.T) {
	ctx := new_test_context()
	defer destroy_context(&ctx)
	begin_frame(&ctx, {200, 300}, 1, 0)
	column(&ctx, {width = sizing_fixed(200), height = sizing_fixed(300)})
	row(&ctx, {width = sizing_fill(1), height = sizing_fill(1)})
	box(&ctx, {key = 0xF111, width = sizing_fixed(50), height = sizing_fill(1)})
	box(&ctx, {key = 0xF112, width = sizing_fixed(50), height = sizing_fixed(40)})
	end(&ctx)
	row(&ctx, {width = sizing_fill(1), height = sizing_fill(1)})
	column(&ctx, {width = sizing_fill(1), height = sizing_fill(1)})
	box(&ctx, {key = 0xF113, width = sizing_fixed(10), height = sizing_fill(1)})
	end(&ctx)
	end(&ctx)
	end(&ctx)
	testing.expect(t, end_frame(&ctx) == .None)
	begin_frame(&ctx, {200, 300}, 1, 16)
	column(&ctx, {width = sizing_fixed(200), height = sizing_fixed(300)})
	row(&ctx, {width = sizing_fill(1), height = sizing_fill(1)})
	box(&ctx, {key = 0xF111, width = sizing_fixed(50), height = sizing_fill(1)})
	box(&ctx, {key = 0xF112, width = sizing_fixed(50), height = sizing_fixed(40)})
	end(&ctx)
	row(&ctx, {width = sizing_fill(1), height = sizing_fill(1)})
	column(&ctx, {width = sizing_fill(1), height = sizing_fill(1)})
	box(&ctx, {key = 0xF113, width = sizing_fixed(10), height = sizing_fill(1)})
	end(&ctx)
	end(&ctx)
	end(&ctx)
	testing.expect(t, end_frame(&ctx) == .None)
	r1, ok1 := last_rect(&ctx, 0xF111)
	r2, ok2 := last_rect(&ctx, 0xF112)
	r3, ok3 := last_rect(&ctx, 0xF113)
	testing.expect(t, ok1 && ok2 && ok3)
	// first row root 300 split: row1 gets 1 share after row2? both fill(1)
	// with fixed 40 inside row1; row1 height + row2 height = 300 - gap(0)
	testing.expect(t, r1.h > 0, "nested cross-axis Fill has height")
	testing.expect(t, r2.h == 40)
	testing.expect(t, r3.h > 0, "deep nested Fill height propagates")
}

@(test)
test_label_fixed_sizing :: proc(t: ^testing.T) {
	ctx := new_test_context()
	defer destroy_context(&ctx)
	begin_frame(&ctx, {300, 100}, 1, 0)
	row(&ctx, {width = sizing_fixed(300), height = sizing_fixed(100)})
	label(&ctx, "Hello", {key = 0x1AB1, width = sizing_fixed(50), height = sizing_fixed(20)})
	label(&ctx, "Hi", {key = 0x1AB2})
	end(&ctx)
	testing.expect(t, end_frame(&ctx) == .None)
	tt := cur_tree(&ctx)
	// node 1 is the fixed label: must use declared sizes, not measured 40x16
	found_fixed := false
	found_fit := false
	for i in 0..<len(tt.nodes) {
		if tt.nodes[i].key == 0x1AB1 {
			testing.expect(t, tt.sizes[i].x == 50 && tt.sizes[i].y == 20, "Fixed label uses declared size")
			found_fixed = true
		}
		if tt.nodes[i].key == 0x1AB2 {
			testing.expect(t, tt.sizes[i].x == 16, "Fit label uses measured width")
			found_fit = true
		}
	}
	testing.expect(t, found_fixed && found_fit)
}

@(test)
test_cubic_flatness_and_exp2 :: proc(t: ^testing.T) {
	// straight-line cubic: zero deviation
	testing.expect(t, cubic_flatness({0, 0}, {1.0 / 3.0, 0}, {2.0 / 3.0, 0}, {1, 0}) < 1e-6)
	// symmetric arch: controls at the 1/3 and 2/3 points raised by 1
	fl := cubic_flatness({0, 0}, {1.0 / 3.0, 1}, {2.0 / 3.0, 1}, {1, 0})
	testing.expect(t, fl > 0.9 && fl < 1.2, "deviation squared ~ 1")
	// NaN tolerance clamps to >= 1e-3 and still terminates
	pts := flatten_path([]Path_Cmd{path_move(0, 0), path_cubic(0, 1, 1, 1, 1, 0)}, transmute(f32)u32(0x7FC00000), context.allocator)
	defer delete(pts)
	testing.expect(t, len(pts) > 2 && len(pts) < 10000, "NaN tol clamped finite")

	testing.expect(t, exp2_neg(0) == 1)
	testing.expect(t, exp2_neg(1) > 0.49 && exp2_neg(1) < 0.51)
	testing.expect(t, exp2_neg(200) == 0, "large x clamps before int")
	testing.expect(t, exp2_neg(-3) == 1)
	testing.expect(t, exp2_neg(transmute(f32)u32(0x7FC00000)) == 0, "NaN guard")
}

@(test)
test_overlay_ambient_style_keys_and_scopes :: proc(t: ^testing.T) {
	ctx := new_test_context()
	defer destroy_context(&ctx)
	begin_frame(&ctx, {300, 200}, 1, 0)
	row(&ctx, {key = 0xA0001, width = sizing_fixed(300), height = sizing_fixed(200), font = 7, font_size = 20, text_color = pack_srgb8(10, 20, 30, 255)})
	overlay(&ctx, {key = 0xA0002, width = sizing_fixed(120), height = sizing_fixed(80)})
	box(&ctx, {width = sizing_fixed(120), height = sizing_fixed(80)})
	box(&ctx, {width = sizing_fixed(40), height = sizing_fixed(40)})
	end(&ctx)
	label(&ctx, "inherited", {key = 0xA0003})
	label(&ctx, "override", {key = 0xA0004, font_size = 12})
	push_key(&ctx, "section", "one")
	box(&ctx, {key = key(&ctx, "item"), width = sizing_fixed(10), height = sizing_fixed(10)})
	pop_key(&ctx)
	box(&ctx, {key = key(&ctx, "item"), width = sizing_fixed(10), height = sizing_fixed(10)})
	end(&ctx)
	testing.expect(t, end_frame(&ctx) == .None)
	tt := cur_tree(&ctx)
	// overlay children share the content origin
	idx_overlay := i32(-1)
	for i in 0..<len(tt.nodes) { if tt.nodes[i].key == 0xA0002 { idx_overlay = i32(i) } }
	testing.expect(t, idx_overlay >= 0)
	testing.expect(t, tt.rects[idx_overlay + 1].x == tt.rects[idx_overlay + 2].x &&
	                    tt.rects[idx_overlay + 1].y == tt.rects[idx_overlay + 2].y, "overlay stacks kids")
	// ambient text style inheritance + override
	for ei in 0..<len(tt.extras) {
		e := &tt.extras[ei]
		if e.kind != .Text { continue }
		te := &e.data.(Text_Extra)
		switch tt.nodes[e.node].key {
		case 0xA0003:
			testing.expect(t, te.style == 7 && transmute(f32)te.packed == 20 && te.color == pack_srgb8(10, 20, 30, 255), "ambient style inherited")
		case 0xA0004:
			testing.expect(t, te.style == 7 && transmute(f32)te.packed == 12 && te.color == pack_srgb8(10, 20, 30, 255), "size overridden, rest inherited")
		}
	}
	// key_from separator and push_key scope
	k_a := key_from(5, "a", "bc")
	k_b := key_from(5, "ab", "c")
	testing.expect(t, k_a != k_b, "0xFF segment separator disambiguates")
	testing.expect(t, key_from_i(5, "row", 1) != key_from_i(5, "row", 2), "indexed keys distinct")
	// scoped keys derived from pushed scope did not duplicate
	testing.expect(t, ctx.dup_count == 0, "push_key/pop_key produce distinct and stable keys")

	// deferred scope container closes on early return
	early :: proc(ctx: ^Context) {
		row_scope(ctx, {width = sizing_fixed(10), height = sizing_fixed(10)})
		return
	}
	begin_frame(&ctx, {100, 100}, 1, 16)
	early(&ctx)
	testing.expect(t, len(ctx.open) == 0, "row_scope closed on return")
	testing.expect(t, end_frame(&ctx) == .None)
}

@(test)
test_timer_helpers :: proc(t: ^testing.T) {
	ctx := new_test_context()
	defer destroy_context(&ctx)

	tm: Timer
	testing.expect(t, !timer_running(&tm), "zero value idle")
	_, ok := timer_elapsed(&ctx, &tm)
	testing.expect(t, !ok)

	// start is idempotent and works at now_ms == 0
	ctx.now_ms = 0
	timer_start(&ctx, &tm)
	testing.expect(t, timer_running(&tm))
	ctx.now_ms = 100
	timer_start(&ctx, &tm)
	testing.expect(t, tm.t0 == 0, "start does not reset a running timer")
	e, ok2 := timer_elapsed(&ctx, &tm)
	testing.expect(t, ok2 && e == 100)
	// restart resets unconditionally
	timer_restart(&ctx, &tm)
	testing.expect(t, tm.t0 == 100 && tm.active)
	ctx.now_ms = 160
	e3, _ := timer_elapsed(&ctx, &tm)
	testing.expect(t, e3 == 60)
	// a backwards clock clamps elapsed to 0
	ctx.now_ms = 50
	e2, _ := timer_elapsed(&ctx, &tm)
	testing.expect(t, e2 == 0)
	ctx.now_ms = 160

	// timer_wake schedules the deadline only while still ahead
	ctx.wake_at_ms = -1
	timer_wake(&ctx, &tm, 50) // deadline 150 > 160 -> no wake
	testing.expect(t, ctx.wake_at_ms == -1, "no wake for elapsed deadline")
	timer_wake(&ctx, &tm, 90) // deadline 190
	testing.expect(t, ctx.wake_at_ms == 190, "wake at deadline")
	timer_stop(&tm)
	ctx.wake_at_ms = -1
	timer_wake(&ctx, &tm, 200)
	testing.expect(t, ctx.wake_at_ms == -1, "stopped timer schedules no wake")

	// timer_window: false before delay, true inside, false + auto-stop at end
	ctx.now_ms = 1000
	timer_start(&ctx, &tm)
	ctx.wake_at_ms = -1
	ctx.now_ms = 1040
	testing.expect(t, !timer_window(&ctx, &tm, 100, 300), "before delay")
	testing.expect(t, ctx.wake_at_ms == 1100, "wakes at the delay boundary")
	ctx.wake_at_ms = -1
	ctx.now_ms = 1100
	testing.expect(t, timer_window(&ctx, &tm, 100, 300), "inside window at delay")
	ctx.now_ms = 1200
	testing.expect(t, timer_window(&ctx, &tm, 100, 300), "inside window")
	ctx.now_ms = 1300
	testing.expect(t, !timer_window(&ctx, &tm, 100, 300), "hidden at until boundary")
	testing.expect(t, !timer_running(&tm), "window auto-stopped at until")
}

@(test)
test_wake_poll_timeout :: proc(t: ^testing.T) {
	ctx := new_test_context()
	defer destroy_context(&ctx)
	ctx.now_ms = 100
	ctx.wake_at_ms = -1
	testing.expect(t, poll_timeout_ms_at(&ctx, 100) == -1, "no wake blocks indefinitely")
	testing.expect(t, !wake_due(&ctx, 100), "no wake is never due")

	wake(&ctx, 500)
	testing.expect(t, ctx.wake_at_ms == 500)
	testing.expect(t, poll_timeout_ms_at(&ctx, 100) == 400, "unclamped remaining deadline")
	testing.expect(t, poll_timeout_ms(&ctx) == 400)
	testing.expect(t, !wake_due(&ctx, 100))
	// elapsed clock without begin_frame advances toward the deadline
	testing.expect(t, poll_timeout_ms_at(&ctx, 350) == 150)
	testing.expect(t, poll_timeout_ms_at(&ctx, 500) == 0)
	testing.expect(t, wake_due(&ctx, 500), "due at deadline")
	testing.expect(t, poll_timeout_ms_at(&ctx, 550) == 0)
	testing.expect(t, wake_due(&ctx, 550), "due past deadline")
	ctx.wake_at_ms = i64(max(i32)) + 1000
	testing.expect(t, poll_timeout_ms_at(&ctx, 0) == max(i32), "huge delay saturates at max(i32)")

	ctx.now_ms = 700
	ctx.wake_at_ms = -1
	wake_next_frame(&ctx)
	testing.expect(t, ctx.wake_at_ms == 700)
	testing.expect(t, poll_timeout_ms(&ctx) == 0)
	testing.expect(t, wake_due(&ctx, 700), "next-frame wake is due now")
}

@(test)
test_steady_state_zero_alloc :: proc(t: ^testing.T) {
	ctx := new_test_context()
	defer destroy_context(&ctx)
	build := proc(ctx: ^Context) {
		begin_frame(ctx, {300, 200}, 1, 0)
		column(ctx, {key = key(ctx, "root"), width = sizing_fixed(300), height = sizing_fixed(200), pad = pad_all(8), gap = 4})
		for i in 0..<4 {
			label(ctx, "steady state text", {key = key_i(ctx, "row", u64(i)), width = sizing_fixed(280), height = sizing_fixed(20)})
		}
		end(ctx)
		_ = end_frame(ctx)
	}
	for _ in 0..<3 { build(&ctx) }
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	old := context.allocator
	context.allocator = mem.tracking_allocator(&track)
	build(&ctx)
	context.allocator = old
	testing.expect(t, track.total_allocation_count == 0, "steady-state frame performs zero heap allocations")
}



@(test)
test_fill_height_weight_axis :: proc(t: ^testing.T) {
	// regression (slice-4 fps collapse): Fill-height distribution used
	// the WIDTH value as share weight — a Fixed(560)-wide Fill-height
	// panel solved 560x too tall (470855px), exploding vlist windows.
	ctx := new_test_context()
	defer destroy_context(&ctx)
	begin_frame(&ctx, {400, 300}, 1, 0)
	column(&ctx, Options{width = sizing_fill(1), height = sizing_fill(1)})
	box(&ctx, Options{key = 0xF111, width = sizing_fixed(560), height = sizing_fill(1)})
	label(&ctx, "x", Options{})
	end(&ctx)
	testing.expect(t, end_frame(&ctx) == .None)
	sz, ok := last_size(&ctx, 0xF111)
	_ = sz
	_ = ok
	// second frame: read solved size via last_rect
	begin_frame(&ctx, {400, 300}, 1, 16)
	column(&ctx, Options{width = sizing_fill(1), height = sizing_fill(1)})
	box(&ctx, Options{key = 0xF111, width = sizing_fixed(560), height = sizing_fill(1)})
	label(&ctx, "x", Options{})
	end(&ctx)
	testing.expect(t, end_frame(&ctx) == .None)
	r, ok2 := last_rect(&ctx, 0xF111)
	testing.expect(t, ok2)
	testing.expect(t, r.h > 200 && r.h <= 300, "fill-height panel bounded by window, not width-weighted")
}

@(test)
test_label_copies_scratch_text :: proc(t: ^testing.T) {
	// regression (slice 5): label stored the caller's string pointer;
	// the editor freed its per-row scratch right after declaring, so
	// measure/walk shaped freed (reused) memory — glyphs changed
	// incoherently frame to frame. label() must copy (plan §3 string
	// policy); label_ref is the explicit borrowed variant.
	ctx := new_test_context()
	defer destroy_context(&ctx)
	begin_frame(&ctx, {400, 300}, 1, 0)
	column(&ctx, Options{width = sizing_fill(1), height = sizing_fill(1)})
	scratch := make([]u8, 5)
	copy(scratch, "Hello")
	label(&ctx, string(scratch), Options{width = sizing_fit(), height = sizing_fit()})
	// caller frees + scribbles immediately — declaration must survive
	delete(scratch)
	end(&ctx)
	testing.expect(t, end_frame(&ctx) == .None)
	tt := cur_tree(&ctx)
	found := ""
	for ei in 0..<len(tt.extras) {
		e := &tt.extras[ei]
		if e.kind == .Text { found = extra_text(tt, &e.data.(Text_Extra)) }
	}
	testing.expect(t, found == "Hello", "copied text survives caller free")

	// label_ref borrows: the caller's buffer is read as-is
	begin_frame(&ctx, {400, 300}, 1, 16)
	column(&ctx, Options{width = sizing_fill(1), height = sizing_fill(1)})
	lit := "borrowed"
	label_ref(&ctx, lit, Options{width = sizing_fit(), height = sizing_fit()})
	end(&ctx)
	testing.expect(t, end_frame(&ctx) == .None)
	tt2 := cur_tree(&ctx)
	found2 := ""
	for ei in 0..<len(tt2.extras) {
		e := &tt2.extras[ei]
		if e.kind == .Text { found2 = extra_text(tt2, &e.data.(Text_Extra)) }
	}
	testing.expect(t, found2 == "borrowed", "label_ref reads the borrowed bytes")
}

@(test)
test_scope_mark_and_unwind :: proc(t: ^testing.T) {
	ctx: Context
	keymap_init(&ctx)
	defer destroy_context(&ctx)

	begin_frame(&ctx, {400, 300}, 1, 0)
	column(&ctx, Options{key = key_from(0, "root"), width = fill(), height = fill()})
	push_alpha(&ctx, 0.8)
	push_key(&ctx, "outer")

	mark := scope_mark(&ctx)
	// Simulate a failing subtree that leaks containers, key, alpha, disabled, and inert scopes.
	push_key(&ctx, "inner")
	push_alpha(&ctx, 0.5)
	push_disabled(&ctx, true)
	push_inert(&ctx, true)
	column(&ctx, Options{width = fill(), height = fit()})
	row(&ctx, Options{width = fill(), height = fit()})
	box(&ctx, Options{width = fixed(10), height = fixed(10)})
	// No matching end() / pop_* calls!

	closed := scope_unwind(&ctx, mark)
	testing.expect_value(t, closed, 2)
	testing.expect_value(t, len(ctx.open), 1)
	testing.expect(t, scope_alpha(&ctx) > 0.79 && scope_alpha(&ctx) < 0.81, "alpha restored")
	testing.expect(t, !scope_disabled(&ctx), "disabled restored")
	testing.expect(t, scope_inert(&ctx) == {}, "inert restored")
	testing.expect_value(t, current_key_scope(&ctx), key_from(key_from(0, "root"), "outer"))

	// Host continues declaring siblings and closes cleanly.
	box(&ctx, Options{key = key(&ctx, "after"), width = fixed(20), height = fixed(20)})
	pop_key(&ctx)
	pop_alpha(&ctx)
	end(&ctx)
	testing.expect_value(t, end_frame(&ctx), Error.None)
}
