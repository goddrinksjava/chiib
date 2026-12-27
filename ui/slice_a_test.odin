package ui

import "core:testing"
import r "chiib:render"
import t "chiib:text"

@(test)
test_level_lift_sticky_paint_and_hit :: proc(tst: ^testing.T) {
	ctx := new_test_context()
	defer destroy_context(&ctx)

	HDR :: u64(0x5A1001)
	HDR_CHILD :: u64(0x5A1002)
	ROW :: u64(0x5A1003)

	build := proc(ctx: ^Context) {
		begin_frame(ctx, {200, 200}, 1, 0)
		column(ctx, {width = sizing_fixed(200), height = sizing_fixed(200)})
		// sticky header declared BEFORE row, overlapping same rect
		overlay(ctx, {key = HDR, width = sizing_fixed(200), height = sizing_fixed(40), bg = rgb(255, 0, 0), sticky_top = 0, sticky_top_set = true, clickable = true})
		box(ctx, {key = HDR_CHILD, width = sizing_fixed(200), height = sizing_fixed(40), bg = rgb(255, 100, 0), clickable = true})
		end(ctx)
		box(ctx, {key = ROW, width = sizing_fixed(200), height = sizing_fixed(40), bg = rgb(0, 0, 255), clickable = true})
		end(ctx)
		_ = end_frame(ctx)
	}
	build(&ctx)
	tt := cur_tree(&ctx)
	hi := find_node_index(&ctx, HDR)
	hci := find_node_index(&ctx, HDR_CHILD)
	ri := find_node_index(&ctx, ROW)
	testing.expect(tst, node_flag(&tt.nodes[hi], .Level_Lift), "sticky header stamps Level_Lift")
	testing.expect(tst, node_flag(&tt.nodes[hci], .Level_Lift), "Level_Lift propagates to subtree")
	testing.expect(tst, !node_flag(&tt.nodes[ri], .Level_Lift), "regular row is not lifted")

	// sticky header must paint AFTER regular row in walk_order
	pos_h, pos_r := -1, -1
	for i in 0..<len(tt.nodes) {
		if ctx.walk_order[i] == hi { pos_h = i }
		if ctx.walk_order[i] == ri { pos_r = i }
	}
	testing.expect(tst, pos_h > pos_r, "sticky header paints after row")

	// hit priority: put row overlapping sticky header at (10,10)
	begin_frame(&ctx, {200, 200}, 1, 16)
	overlay(&ctx, {width = sizing_fixed(200), height = sizing_fixed(200)})
	box(&ctx, {key = HDR, width = sizing_fixed(200), height = sizing_fixed(40), sticky_top = 0, sticky_top_set = true, clickable = true})
	box(&ctx, {key = ROW, width = sizing_fixed(200), height = sizing_fixed(40), clickable = true})
	end(&ctx)
	_ = end_frame(&ctx)

	push_event(&ctx, Event{kind = .Press, pos = {10, 10}, button = .Left})
	begin_frame(&ctx, {200, 200}, 1, 32)
	overlay(&ctx, {width = sizing_fixed(200), height = sizing_fixed(200)})
	box(&ctx, {key = HDR, width = sizing_fixed(200), height = sizing_fixed(40), sticky_top = 0, sticky_top_set = true, clickable = true})
	box(&ctx, {key = ROW, width = sizing_fixed(200), height = sizing_fixed(40), clickable = true})
	end(&ctx)
	testing.expect(tst, claim(&ctx, HDR), "lifted sticky header wins hit over later row")
	_ = end_frame(&ctx)
}

@(test)
test_level_lift_overlay_scrollbar_hit :: proc(tst: ^testing.T) {
	ctx := new_test_context()
	defer destroy_context(&ctx)
	st: Scroll_State
	st.content_h = 1000
	opts := Scroll_Opts{key = 0x5A2001, width = sizing_fixed(200), height = sizing_fixed(200), axes = {.Y}}
	thumb_key := key_from(opts.key, "scroll_thumb_v")
	ROW :: u64(0x5A2002)

	frame :: proc(ctx: ^Context, st: ^Scroll_State, opts: Scroll_Opts) {
		begin_frame(ctx, {200, 200}, 1, 0)
		p := scroll_begin(ctx, opts, st)
		// Deeper clickable row spanning full width under the overlay thumb
		box(ctx, {key = ROW, width = sizing_fixed(200), height = sizing_fixed(1000), clickable = true})
		scrollbar_thumb(ctx, opts, st, true)
		scroll_end(ctx, opts, st, p)
		_ = end_frame(ctx)
	}
	frame(&ctx, &st, opts)
	frame(&ctx, &st, opts)

	tr, ok := last_rect(&ctx, thumb_key)
	testing.expect(tst, ok, "thumb rect exists")
	push_event(&ctx, Event{kind = .Press, pos = {tr.x + tr.w * 0.5, tr.y + tr.h * 0.5}, button = .Left})
	frame(&ctx, &st, opts)
	testing.expect(tst, claim(&ctx, thumb_key), "overlay scrollbar thumb wins click over deeper row")
}

@(test)
test_scroll_y_gutter0_fill_child_not_collapsed :: proc(tst: ^testing.T) {
	ctx := new_test_context()
	defer destroy_context(&ctx)
	st: Scroll_State
	opts := Scroll_Opts{key = 0x5A3001, width = sizing_fixed(300), height = sizing_fixed(200), axes = {.Y}, gutter = 0}
	CHILD :: u64(0x5A3002)

	begin_frame(&ctx, {400, 300}, 1, 0)
	p := scroll_begin(&ctx, opts, &st)
	box(&ctx, {key = CHILD, width = sizing_fill(1), height = sizing_fixed(40)})
	scroll_end(&ctx, opts, &st, p)
	_ = end_frame(&ctx)

	ci := find_node_index(&ctx, CHILD)
	testing.expectf(tst, cur_tree(&ctx).sizes[ci].x == 300, "expected fill child width 300, got %v", cur_tree(&ctx).sizes[ci].x)
}

@(test)
test_scroll_y_gutter_frame1_inner_width :: proc(tst: ^testing.T) {
	ctx := new_test_context()
	defer destroy_context(&ctx)
	st: Scroll_State
	opts := Scroll_Opts{key = 0x5A3011, width = sizing_fill(1), height = sizing_fixed(200), axes = {.Y}, gutter = 12}
	CHILD :: u64(0x5A3012)

	begin_frame(&ctx, {300, 200}, 1, 0)
	row(&ctx, {width = sizing_fixed(300), height = sizing_fixed(200)})
	p := scroll_begin(&ctx, opts, &st)
	box(&ctx, {key = CHILD, width = sizing_fill(1), height = sizing_fixed(40)})
	scroll_end(&ctx, opts, &st, p)
	end(&ctx)
	_ = end_frame(&ctx)

	ci := find_node_index(&ctx, CHILD)
	testing.expectf(tst, cur_tree(&ctx).sizes[ci].x == 288, "expected guttered fill child width 288 on frame 1, got %v", cur_tree(&ctx).sizes[ci].x)
}

@(test)
test_scroll_shift_wheel_preserves_ev_delta_on_decline :: proc(tst: ^testing.T) {
	ctx := new_test_context()
	defer destroy_context(&ctx)
	st: Scroll_State
	st.content_w = 500
	st.scroll_x = 300 // at max (500 - 200)
	st.want_x = 300
	st.held_x = 300
	opts := Scroll_Opts{key = 0x5A3021, width = sizing_fixed(200), height = sizing_fixed(200), axes = {.X, .Y}}

	frame :: proc(ctx: ^Context, st: ^Scroll_State, opts: Scroll_Opts) {
		begin_frame(ctx, {300, 300}, 1, 0)
		p := scroll_begin(ctx, opts, st)
		box(ctx, {width = sizing_fixed(500), height = sizing_fixed(500)})
		scroll_end(ctx, opts, st, p)
		_ = end_frame(ctx)
	}
	frame(&ctx, &st, opts)
	// leave 100 px room to scroll X so it partially consumes (100/48 = 2.083 lines) out of 5 lines
	st.scroll_x = 200
	st.want_x = 200
	st.held_x = 200
	push_event(&ctx, Event{kind = .Wheel, pos = {50, 50}, delta = {0, 5}, mods = Mods_Shift})
	frame(&ctx, &st, opts)
	// Look at the event remaining delta: it must not have been overwritten with rotated dx!
	testing.expect(tst, len(ctx.events) == 1)
	if len(ctx.events) == 1 {
		ev := ctx.events[0]
		testing.expectf(tst, ev.delta.x == 0 && ev.delta.y > 0, "expected unrotated remainder in delta.y (dx=0, dy>0), got (%v, %v)", ev.delta.x, ev.delta.y)
	}
}

@(test)
test_wrap_float_places_after_siblings :: proc(tst: ^testing.T) {
	ctx := new_test_context()
	defer destroy_context(&ctx)

	ANCH :: u64(0x5A4001)
	FLT :: u64(0x5A4002)

	// Wrap_X
	begin_frame(&ctx, {400, 300}, 1, 0)
	wrap_row(&ctx, {width = sizing_fixed(300), height = sizing_fixed(200)})
	box(&ctx, {width = sizing_fixed(80), height = sizing_fixed(30)})
	box(&ctx, {key = ANCH, width = sizing_fixed(60), height = sizing_fixed(30)})
	box(&ctx, {key = FLT, width = sizing_fixed(40), height = sizing_fixed(20), float = Float_Spec{anchor = ANCH, at = .Below}})
	end(&ctx)
	_ = end_frame(&ctx)

	ai := find_node_index(&ctx, ANCH)
	fi := find_node_index(&ctx, FLT)
	ar := cur_tree(&ctx).rects[ai]
	fr := cur_tree(&ctx).rects[fi]
	testing.expectf(tst, fr.x == ar.x && fr.y == ar.y + ar.h, "Wrap_X float anchored at (%v,%v), expected (%v,%v)", fr.x, fr.y, ar.x, ar.y + ar.h)

	// Wrap_Y
	begin_frame(&ctx, {400, 300}, 1, 16)
	wrap_column(&ctx, {width = sizing_fixed(300), height = sizing_fixed(200)})
	box(&ctx, {width = sizing_fixed(80), height = sizing_fixed(30)})
	box(&ctx, {key = ANCH, width = sizing_fixed(60), height = sizing_fixed(30)})
	box(&ctx, {key = FLT, width = sizing_fixed(40), height = sizing_fixed(20), float = Float_Spec{anchor = ANCH, at = .Below}})
	end(&ctx)
	_ = end_frame(&ctx)

	ai = find_node_index(&ctx, ANCH)
	fi = find_node_index(&ctx, FLT)
	ar = cur_tree(&ctx).rects[ai]
	fr = cur_tree(&ctx).rects[fi]
	testing.expectf(tst, fr.x == ar.x && fr.y == ar.y + ar.h, "Wrap_Y float anchored at (%v,%v), expected (%v,%v)", fr.x, fr.y, ar.x, ar.y + ar.h)
}

@(test)
test_root_pct_sizing :: proc(tst: ^testing.T) {
	ctx := new_test_context()
	defer destroy_context(&ctx)

	begin_frame(&ctx, {800, 600}, 1, 0)
	box(&ctx, {width = sizing_pct(0.5), height = sizing_pct(0.25)})
	_ = end_frame(&ctx)

	rr := root_rect(&ctx)
	testing.expectf(tst, rr.w == 400 && rr.h == 150, "expected root pct (400,150), got (%v,%v)", rr.w, rr.h)
}

@(test)
test_wrap_y_stretch_uses_column_width :: proc(tst: ^testing.T) {
	ctx := new_test_context()
	defer destroy_context(&ctx)

	KA :: u64(0x5A5001)
	KB :: u64(0x5A5002)
	KC :: u64(0x5A5003)

	begin_frame(&ctx, {400, 300}, 1, 0)
	wrap_column(&ctx, {width = sizing_fixed(300), height = sizing_fixed(60), cross = .Stretch})
	// col 1: wide 80 + narrow fit (text len 2 -> 16px)
	box(&ctx, {key = KA, width = sizing_fixed(80), height = sizing_fixed(30)})
	label(&ctx, "ab", {key = KB, height = sizing_fixed(30)})
	// col 2: 50px fixed
	box(&ctx, {key = KC, width = sizing_fixed(50), height = sizing_fixed(30)})
	end(&ctx)
	_ = end_frame(&ctx)

	bi := find_node_index(&ctx, KB)
	bw := cur_tree(&ctx).sizes[bi].x
	testing.expectf(tst, bw == 80, "expected Fit child stretched to column width 80, got %v", bw)
}

@(test)
test_custom_draw_layer_is_zero_on_z_gt_0 :: proc(tst: ^testing.T) {
	ctx := new_test_context()
	defer destroy_context(&ctx)

	got_layer := u16(999)
	dproc :: proc(dl: ^Draw_List, rect: Rect, user: rawptr) {
		(cast(^u16)user)^ = dl.layer
	}
	begin_frame(&ctx, {200, 200}, 1, 0)
	custom_draw(&ctx, {width = sizing_fixed(50), height = sizing_fixed(50), z = 10}, dproc, &got_layer)
	_ = end_frame(&ctx)

	testing.expectf(tst, got_layer == 0, "expected dl.layer == 0 on z=10 box, got %d", got_layer)
}

@(test)
test_zero_blur_shadow_emits :: proc(tst: ^testing.T) {
	ctx := new_test_context()
	defer destroy_context(&ctx)

	begin_frame(&ctx, {200, 200}, 1, 0)
	box(&ctx, {width = sizing_fixed(50), height = sizing_fixed(50), shadow = rgba(0, 0, 0, 200), shadow_blur = 0, shadow_dx = 4, shadow_dy = 4})
	_ = end_frame(&ctx)

	testing.expectf(tst, len(ctx.cmds.rects) == 1, "expected zero-blur shadow rect emitted, got %d rects", len(ctx.cmds.rects))
	if len(ctx.cmds.rects) == 1 {
		p := ctx.cmds.rects[0]
		testing.expect(tst, p.shadow.a > 0 && p.shadow_dx == 4 && p.shadow_dy == 4 && p.shadow_blur == 0, "shadow payload populated")
	}
}

@(test)
test_clip_intersect_rrect_with_smaller_rect :: proc(tst: ^testing.T) {
	parent := r.ClipEntry{kind = .RRect, rect = {0, 0, 200, 200}, radii = {12, 12, 12, 12}}
	own := r.ClipEntry{kind = .Rect, rect = {20, 20, 100, 80}}
	got := clip_intersect(parent, own, true)
	testing.expectf(tst, got.rect == own.rect, "expected smaller inner rect bounds %v, got %v", own.rect, got.rect)
	testing.expect(tst, got.kind == .Rect, "expected sharp .Rect when smaller than RRect parent")

	same := r.ClipEntry{kind = .Rect, rect = {0, 0, 200, 200}}
	got_same := clip_intersect(parent, same, true)
	testing.expect(tst, got_same.kind == .RRect, "equal rect inside RRect keeps RRect")
}

@(test)
test_walk_culls_offscreen_and_empty_clip :: proc(tst: ^testing.T) {
	ctx := new_test_context()
	defer destroy_context(&ctx)

	begin_frame(&ctx, {200, 200}, 1, 0)
	absolute(&ctx, {width = sizing_fixed(200), height = sizing_fixed(200), clip = .Local})
	// completely outside clip
	box(&ctx, {width = sizing_fixed(40), height = sizing_fixed(40), fixed_pos = {300, 300}, bg = rgb(255, 0, 0)})
	// inside clip
	box(&ctx, {width = sizing_fixed(40), height = sizing_fixed(40), fixed_pos = {10, 10}, bg = rgb(0, 255, 0)})
	// inside 0-height clip
	row(&ctx, {width = sizing_fixed(100), height = sizing_fixed(0), clip = .Local})
	box(&ctx, {width = sizing_fixed(40), height = sizing_fixed(40), bg = rgb(0, 0, 255)})
	end(&ctx)
	end(&ctx)
	_ = end_frame(&ctx)

	testing.expectf(tst, len(ctx.cmds.rects) == 1, "expected only 1 visible rect emitted after culling, got %d", len(ctx.cmds.rects))
}

@(test)
test_anim_fixes_and_dt_cap :: proc(tst: ^testing.T) {
	// half_life_ms <= 0 snaps to target
	testing.expectf(tst, anim_step(0, 1, 0, 0.01, 16) == 1, "half_life<=0 snaps to target")
	// post-step epsilon snap
	testing.expectf(tst, anim_step(0.985, 1, 16, 0.01, 16) == 1, "post-step epsilon snaps to target")

	ctx := new_test_context()
	defer destroy_context(&ctx)
	AK :: u64(0x5A6001)

	begin_frame(&ctx, {100, 100}, 1, 0)
	v0 := anim_from(&ctx, AK, 0, 1, 100, 0.001)
	testing.expect(tst, v0 == 0, "born at from on frame 0")
	testing.expect(tst, ctx.wake_at_ms >= 0, "anim_from wakes next frame when current != target")
	_ = end_frame(&ctx)

	// active frame gap 120ms must clamp dt_ms to 50ms
	begin_frame(&ctx, {100, 100}, 1, 120)
	testing.expectf(tst, ctx.dt_ms == 50, "expected dt_ms capped at 50, got %d", ctx.dt_ms)
	v1 := anim(&ctx, AK, 1, 100, 0.001)
	v2 := anim(&ctx, AK, 1, 100, 0.001)
	testing.expectf(tst, v1 == v2, "calling anim twice in same frame must not double-step (%v vs %v)", v1, v2)
	testing.expect(tst, ctx.wake_at_ms >= 0, "anim wakes next frame while moving")
	_ = end_frame(&ctx)
}

@(test)
test_vlist_header_footer_extent_and_reveal_bound :: proc(tst: ^testing.T) {
	ctx := new_test_context()
	defer destroy_context(&ctx)
	vl: VList_State
	defer vlist_free(&vl)
	sc: Scroll_State
	sopts := Scroll_Opts{key = 0x5A7001, width = sizing_fixed(200), height = sizing_fixed(100), axes = {.Y}}
	ids := []u64{1, 2, 3, 4, 5, 6, 7, 8, 9, 10}
	id_of :: proc(i: i32, user: rawptr) -> u64 { return u64(i + 1) }

	frame :: proc(ctx: ^Context, vl: ^VList_State, sc: ^Scroll_State, sopts: Scroll_Opts, n: i32) {
		begin_frame(ctx, {200, 100}, 1, 0)
		p := scroll_begin(ctx, sopts, sc)
		// header 50px
		box(ctx, {width = sizing_fixed(200), height = sizing_fixed(50)})
		f, l := vlist_begin(ctx, vl, sc, 100, n, proc(i: i32, u: rawptr) -> u64 { return u64(i + 1) }, 1, 20, nil)
		for i in f..<l {
			box(ctx, {key = vlist_row_key(vl, u64(i + 1)), width = sizing_fixed(200), height = sizing_fixed(20)})
		}
		vlist_end(ctx, vl, sc)
		// footer 30px
		box(ctx, {width = sizing_fixed(200), height = sizing_fixed(30)})
		scroll_end(ctx, sopts, sc, p)
		_ = end_frame(ctx)
	}
	frame(&ctx, &vl, &sc, sopts, i32(len(ids)))
	testing.expectf(tst, sc.last_content_h == 280, "expected measured content_h 280 (50+200+30), got %v", sc.last_content_h)
	testing.expectf(tst, sc.content_h == 0, "vlist must not overwrite scroll.content_h, got %v", sc.content_h)

	sc.scroll_y = 40
	vlist_reveal(&vl, &sc, i32(len(ids))) // out of bounds (index == count)
	testing.expectf(tst, sc.scroll_y == 40, "vlist_reveal(count) must be rejected, got scroll_y=%v", sc.scroll_y)
	_ = id_of
}

@(test)
test_area_fragments_skip_anon_and_text_hit_font_size :: proc(tst: ^testing.T) {
	ctx := new_test_context()
	defer destroy_context(&ctx)
	AREA :: u64(0x5A8001)
	K1 :: u64(0x5A8002)
	K2 :: u64(0x5A8003)

	begin_frame(&ctx, {400, 200}, 1, 0)
	selection_area_begin(&ctx, {key = AREA, width = sizing_fixed(400), height = sizing_fixed(200)})
	column(&ctx, {width = sizing_fixed(400), height = sizing_fixed(200)})
	label(&ctx, "anon") // key == 0
	label(&ctx, "hello", {key = K1})
	label(&ctx, "abcd", {key = K2, font_size = 32})
	end(&ctx)
	selection_area_end(&ctx)
	_ = end_frame(&ctx)

	it := text_fragments_begin(&ctx, AREA)
	cnt := 0
	for {
		f, ok := text_fragments_next(&ctx, &it)
		if !ok { break }
		testing.expect(tst, f.key != 0, "anonymous label must be skipped by text_fragments_next")
		cnt += 1
	}
	testing.expectf(tst, cnt == 2, "expected 2 keyed fragments, got %d", cnt)

	// next frame: test text_hit_prev in mock mode with font_size = 32 (per = 16 px/byte)
	begin_frame(&ctx, {400, 200}, 1, 16)
	k2_prev, ok := lookup_prev(&ctx, K2)
	testing.expect(tst, ok)
	if ok {
		r2 := prev_tree(&ctx).rects[k2_prev]
		b, inside := text_hit_prev(&ctx, k2_prev, r2.x + 33, r2.y + 20)
		testing.expectf(tst, b == 2 && inside, "expected byte 2 and inside for font_size=32, got b=%d inside=%v", b, inside)
	}
	_ = end_frame(&ctx)
}

@(test)
test_declared_focusable_skips_inert_keyboard :: proc(tst: ^testing.T) {
	ctx := new_test_context()
	defer destroy_context(&ctx)
	TGT :: u64(0x5A9001)
	OWN :: u64(0x5A9002)

	begin_frame(&ctx, {200, 200}, 1, 0)
	row(&ctx, {width = sizing_fixed(200), height = sizing_fixed(100)})
	push_inert(&ctx, true, {.Keyboard})
	box(&ctx, {key = TGT, width = sizing_fixed(50), height = sizing_fixed(20), focusable = true})
	pop_inert(&ctx)
	box(&ctx, {key = OWN, width = sizing_fixed(50), height = sizing_fixed(20), focusable = true})
	set_focus(&ctx, OWN)
	testing.expect(tst, !declared_focusable(&ctx, TGT), "inert-keyboard node must not be declared_focusable")
	testing.expect(tst, !focus_restore(&ctx, OWN, TGT), "focus_restore must reject inert-keyboard target")
	end(&ctx)
	_ = end_frame(&ctx)
}

@(test)
test_text_hit_prev_max_lines_real_cache :: proc(tst: ^testing.T) {
	cache, face := t.for_tests(context.allocator)
	defer t.deinit(&cache)
	ctx := new_test_context()
	defer destroy_context(&ctx)
	ctx.text_cache = &cache
	K :: u64(0x5A9101)

	begin_frame(&ctx, {100, 200}, 1, 0)
	label(&ctx, "one two three four five six seven eight nine ten", {
		key = K, font = face, font_size = 16, width = sizing_fixed(80), max_lines = 1,
	})
	_ = end_frame(&ctx)

	begin_frame(&ctx, {100, 200}, 1, 16)
	idx, ok := lookup_prev(&ctx, K)
	testing.expect(tst, ok)
	if ok {
		rc := prev_tree(&ctx).rects[idx]
		_, inside := text_hit_prev(&ctx, idx, rc.x + 10, rc.y + 80)
		testing.expect(tst, !inside, "y below max_lines=1 must not report inside")
	}
	_ = end_frame(&ctx)
}

@(test)
test_custom_layout_per_axis_forced_and_clamp :: proc(tst: ^testing.T) {
	ctx := new_test_context()
	defer destroy_context(&ctx)

	proc_force_x :: proc(ctx: ^Context, node: i32, kids: []i32, space: Space,
		pass: Layout_Pass, user: rawptr,
		measure: proc(ctx: ^Context, kid: i32, space: Space) -> Vec2,
		place: proc(ctx: ^Context, kid: i32, pos: Vec2)) -> Layout_Result {
		switch pass {
		case .Width:
			sz := measure(ctx, kids[0], Space{avail = space.avail, has_forced_x = true, forced = {5, 999}})
			return {size = sz, content = sz}
		case .Height:
			sz := measure(ctx, kids[0], Space{avail = space.avail})
			return {size = sz, content = sz}
		case .Place:
			place(ctx, kids[0], {0, 0})
			return {size = {100, 100}, content = {100, 100}}
		}
		return {}
	}

	KID :: u64(0x5A9201)
	ws := sizing_fixed(40)
	ws.min = 20
	ws.max = 60
	begin_frame(&ctx, {200, 200}, 1, 0)
	custom_layout(&ctx, {width = sizing_fit(), height = sizing_fit()}, proc_force_x)
	box(&ctx, {key = KID, width = ws, height = sizing_fixed(35)})
	end(&ctx)
	_ = end_frame(&ctx)

	ki := find_node_index(&ctx, KID)
	sz := cur_tree(&ctx).sizes[ki]
	testing.expectf(tst, sz.x == 20 && sz.y == 35, "expected clamped forced x=20 and unforced y=35, got (%v, %v)", sz.x, sz.y)
}

@(test)
test_path_subpaths_no_bridging_edge :: proc(tst: ^testing.T) {
	cmds := []Path_Cmd{
		path_move(0, 0), path_line(100, 0), path_line(100, 100), path_line(0, 100), path_close(),
		path_move(30, 30), path_line(70, 30), path_line(70, 70), path_line(30, 70), path_close(),
	}
	pts, starts := flatten_path_subpaths(cmds, 0.25, context.allocator)
	defer delete(pts)
	defer delete(starts)
	testing.expectf(tst, len(starts) == 2 && starts[0] == 0 && starts[1] == 5, "expected starts [0, 5], got %v", starts)

	// Disjoint squares with NO repeated close vertex: a bridging edge would
	// skew winding/parity along the corridor between them.
	disjoint := []Vec2{
		{0, 0}, {20, 0}, {20, 20}, {0, 20},
		{40, 20}, {60, 20}, {60, 40}, {40, 40},
	}
	dstarts := []i32{0, 4}
	testing.expect(tst, point_in_polygon({10, 10}, disjoint, {0, 0}, .Even_Odd, dstarts), "inside first square")
	testing.expect(tst, point_in_polygon({50, 30}, disjoint, {0, 0}, .Even_Odd, dstarts), "inside second square")
	testing.expect(tst, !point_in_polygon({30, 25}, disjoint, {0, 0}, .Even_Odd, dstarts), "gap between disjoint subpaths must miss")

	// Hit-test through ui.path with starts
	ctx := new_test_context()
	defer destroy_context(&ctx)
	KP :: u64(0x5A9301)
	begin_frame(&ctx, {200, 200}, 1, 0)
	overlay(&ctx, {width = sizing_fixed(200), height = sizing_fixed(200)})
	path(&ctx, {key = KP, width = sizing_fixed(100), height = sizing_fixed(100), clickable = true},
		disjoint, r.srgb8(255, 255, 255, 255), stroke_none(), .Even_Odd, true, dstarts)
	end(&ctx)
	_ = end_frame(&ctx)

	push_event(&ctx, Event{kind = .Press, pos = {30, 25}, button = .Left})
	begin_frame(&ctx, {200, 200}, 1, 16)
	overlay(&ctx, {width = sizing_fixed(200), height = sizing_fixed(200)})
	path(&ctx, {key = KP, width = sizing_fixed(100), height = sizing_fixed(100), clickable = true},
		disjoint, r.srgb8(255, 255, 255, 255), stroke_none(), .Even_Odd, true, dstarts)
	end(&ctx)
	testing.expect(tst, !claim(&ctx, KP), "hit-test respects subpath starts")
	_ = end_frame(&ctx)
}

@(test)
test_draw_proc_local_bounds_layer_z_signal_pressed_and_deadline :: proc(tst: ^testing.T) {
	ctx := new_test_context()
	defer destroy_context(&ctx)

	// 1. Draw_Proc receives node-local bounds {0, 0, w, h}, while dl.rect holds screen position.
	Got :: struct { bounds, screen: Rect }
	got: Got
	dproc :: proc(dl: ^Draw_List, bounds: Rect, user: rawptr) {
		g := cast(^Got)user
		g.bounds = bounds
		g.screen = dl.rect
	}
	begin_frame(&ctx, {300, 200}, 1, 0)
	absolute(&ctx, {width = sizing_fixed(300), height = sizing_fixed(200)})
	custom_draw(&ctx, {fixed_pos = {40, 25}, width = sizing_fixed(80), height = sizing_fixed(50)}, dproc, &got)
	end(&ctx)
	_ = end_frame(&ctx)
	testing.expect(tst, got.bounds == Rect{0, 0, 80, 50}, "Draw_Proc bounds are node-local {0,0,w,h}")
	testing.expect(tst, got.screen == Rect{40, 25, 80, 50}, "dl.rect preserves screen-space rect")

	// 2. Semantic Layer packing, Options.layer ordering, and auto-lifting inside higher parents.
	testing.expect(tst, layer_z(.Tooltip) > layer_z(.Toast, 4), "Tooltip layer above Toast")
	testing.expect(tst, layer_z(.Modal) > layer_z(.Popover, 4), "Modal layer above Popover")
	begin_frame(&ctx, {300, 200}, 1, 16)
	overlay(&ctx, {width = sizing_fixed(300), height = sizing_fixed(200)})
	n_pop := box(&ctx, {width = sizing_fixed(20), height = sizing_fixed(20), layer = .Popover, z = 3})
	n_tip := box(&ctx, {width = sizing_fixed(20), height = sizing_fixed(20), layer = .Tooltip})
	// Nested Popover inside Modal must automatically lift above Modal while staying < Tooltip.
	n_mod := overlay(&ctx, {width = sizing_fixed(100), height = sizing_fixed(100), layer = .Modal})
	n_nested_pop := box(&ctx, {width = sizing_fixed(20), height = sizing_fixed(20), layer = .Popover})
	end(&ctx)
	end(&ctx)
	_ = end_frame(&ctx)
	tr := cur_tree(&ctx)
	testing.expect_value(tst, tr.zs[n_pop], layer_z(.Popover, 3))
	testing.expect_value(tst, tr.zs[n_tip], layer_z(.Tooltip))
	testing.expect(tst, tr.zs[n_nested_pop] > tr.zs[n_mod] && tr.zs[n_nested_pop] < tr.zs[n_tip],
		"nested Popover inside Modal auto-lifts above Modal and stays below Tooltip")

	// 3. Signal.pressed and key_press default args.
	BK :: u64(0x5A9901)
	begin_frame(&ctx, {300, 200}, 1, 32)
	overlay(&ctx, {width = sizing_fixed(300), height = sizing_fixed(200)})
	box(&ctx, {key = BK, width = sizing_fixed(100), height = sizing_fixed(40), clickable = true, focusable = true})
	set_focus(&ctx, BK)
	end(&ctx)
	_ = end_frame(&ctx)

	push_event(&ctx, Event{kind = .Press, pos = {10, 10}, button = .Left})
	push_event(&ctx, Event{kind = .Key, code = .Escape})
	begin_frame(&ctx, {300, 200}, 1, 48)
	sig := signal(&ctx, BK)
	testing.expect(tst, sig.pressed, "Signal.pressed is true while button held on claimant")
	testing.expect(tst, key_press(&ctx, BK, .Escape), "key_press works with default base/mods")
	overlay(&ctx, {width = sizing_fixed(300), height = sizing_fixed(200)})
	box(&ctx, {key = BK, width = sizing_fixed(100), height = sizing_fixed(40), clickable = true, focusable = true})
	end(&ctx)
	_ = end_frame(&ctx)

	// 4. deadline_reached works across >250ms idle jump (where dt_ms == 0).
	since: i64 = -1
	begin_frame(&ctx, {300, 200}, 1, 100)
	testing.expect(tst, !deadline_reached(&ctx, &since, true, 400), "pending at t=100")
	testing.expect_value(tst, ctx.wake_at_ms, i64(500))
	_ = end_frame(&ctx)

	begin_frame(&ctx, {300, 200}, 1, 500)
	testing.expect_value(tst, ctx.dt_ms, i64(0))
	testing.expect(tst, deadline_reached(&ctx, &since, true, 400), "fires at t=500 despite idle dt_ms=0")
	_ = end_frame(&ctx)
}
