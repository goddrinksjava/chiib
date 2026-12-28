package ui

import "core:testing"

VL_COUNT :: 50000
VL_EST :: Px(24)

vl_id_of :: proc(i: i32, user: rawptr) -> u64 {
	// stable ids: model index + salt (nonzero)
	return u64(i + 1) * 0x9E3779B97F4A7C15
}

vl_height_for :: proc(i: i32) -> Px {
	// deterministic pseudo-variable heights (24..40)
	return Px(24 + (i * 7) % 17)
}

@(test)
test_vlist_window_and_feedback :: proc(t: ^testing.T) {
	ctx := Context{measure_proc = mock_measure, measure_font_size = 16}
	defer destroy_context(&ctx)
	vl: VList_State
	defer vlist_free(&vl)
	sc: Scroll_State
	sopts := Scroll_Opts{key = 0x51C001, width = sizing_fixed(300), height = sizing_fixed(400), axes = {.Y}}

	run_frame :: proc(ctx: ^Context, vl: ^VList_State, sc: ^Scroll_State, sopts: Scroll_Opts, gen: u64) -> (i32, i32) {
		begin_frame(ctx, {300, 400}, 1, 0)
		panel := scroll_begin(ctx, sopts, sc)
		first, last := vlist_begin(ctx, vl, sc, 400, VL_COUNT, vl_id_of, gen, VL_EST, nil)
		for i in first..<last {
			box(ctx, Options{
				key = vl_id_of(i, nil),
				width = sizing_fixed(280), height = sizing_fixed(vl_height_for(i)),
			})
		}
		vlist_end(ctx, vl, sc)
		scroll_end(ctx, sopts, sc, panel)
		end_frame(ctx)
		return first, last
	}

	// frame 1: top window (~400/24 + margins)
	f1, l1 := run_frame(&ctx, &vl, &sc, sopts, 1)
	testing.expect(t, f1 == 0, "first window starts at 0")
	testing.expect(t, l1 > 16 && l1 < 40, "window ~17+margin rows at est height")

	// frame 2: feedback learned real heights; window recomputed
	f2, l2 := run_frame(&ctx, &vl, &sc, sopts, 1)
	testing.expect(t, f2 == 0)
	_ = l2

	// scroll deep: reveal row 25000, window must follow by cum math
	vlist_reveal(&vl, &sc, 25000)
	f3, l3 := run_frame(&ctx, &vl, &sc, sopts, 1)
	testing.expect(t, f3 <= 25000 && 25000 < l3, "reveal lands row in window")
	testing.expect(t, l3 - f3 < 60, "window stays small (~400px of rows + margins)")

	// anchor stability: heights change via gen bump (filter simulation:
	// same ids, but force rebuild) — the anchored row stays at the viewport top
	_, _ = run_frame(&ctx, &vl, &sc, sopts, 2)
	diff := f32(sc.scroll_y) - vl.cum[25000]
	if diff < 0 { diff = -diff }
	testing.expect(t, diff < 0.01, "anchor preserves the visible row position across rebuild")

	// far end
	vlist_reveal(&vl, &sc, VL_COUNT - 1)
	f5, l5 := run_frame(&ctx, &vl, &sc, sopts, 2)
	testing.expect(t, l5 == VL_COUNT, "window reaches model end")
	_ = f5

	// watermark: peak nodes bounded by window, not model
	testing.expect(t, ctx.peak_nodes < 1000, "peak_nodes bounded by window (vlist works)")
}

@(test)
test_scroll_wheel_chaining :: proc(t: ^testing.T) {
	ctx := Context{measure_proc = mock_measure, measure_font_size = 16}
	defer destroy_context(&ctx)
	inner_st: Scroll_State
	inner_st.content_h = 2000
	outer_st: Scroll_State
	outer_st.content_h = 2000
	inner_o := Scroll_Opts{key = 0xC001, width = sizing_fixed(200), height = sizing_fixed(100), axes = {.Y}}
	outer_o := Scroll_Opts{key = 0xC002, width = sizing_fixed(300), height = sizing_fixed(300), axes = {.Y}}

	// establish geometry (frame 1 declares; panels get rects)
	{
		ctx2 := &ctx
		begin_frame(ctx2, {300, 300}, 1, 0)
		op := scroll_begin(ctx2, outer_o, &outer_st)
		ip := scroll_begin(ctx2, inner_o, &inner_st)
		box(ctx2, Options{width = sizing_fixed(50), height = sizing_fixed(50)})
		scroll_end(ctx2, inner_o, &inner_st, ip)
		scroll_end(ctx2, outer_o, &outer_st, op)
		end_frame(ctx2)
	}
	// wheel over inner panel: dy=3 lines → inner scrolls 3*48=144 (clamped to 1900 max)
	push_event(&ctx, Event{kind = .Wheel, pos = {50, 50}, delta = {0, 3}})
	{
		ctx2 := &ctx
		begin_frame(ctx2, {300, 300}, 1, 16)
		op := scroll_begin(ctx2, outer_o, &outer_st)
		ip := scroll_begin(ctx2, inner_o, &inner_st)
		box(ctx2, Options{width = sizing_fixed(50), height = sizing_fixed(50)})
		scroll_end(ctx2, inner_o, &inner_st, ip)
		scroll_end(ctx2, outer_o, &outer_st, op)
		end_frame(ctx2)
	}
	testing.expect(t, inner_st.scroll_y == 144, "inner claimed wheel")
	testing.expect(t, outer_st.scroll_y == 0, "outer untouched when inner takes it")

	// push inner to its limit, then wheel: declines → outer chains
	inner_st.scroll_y = 1900 // max = 2000-100
	push_event(&ctx, Event{kind = .Wheel, pos = {50, 50}, delta = {0, 3}})
	{
		ctx2 := &ctx
		begin_frame(ctx2, {300, 300}, 1, 32)
		op := scroll_begin(ctx2, outer_o, &outer_st)
		ip := scroll_begin(ctx2, inner_o, &inner_st)
		box(ctx2, Options{width = sizing_fixed(50), height = sizing_fixed(50)})
		scroll_end(ctx2, inner_o, &inner_st, ip)
		scroll_end(ctx2, outer_o, &outer_st, op)
		end_frame(ctx2)
	}
	testing.expect(t, inner_st.scroll_y == 1900, "inner at limit unchanged")
	testing.expect(t, outer_st.scroll_y == 144, "outer chained the declined wheel")

	// Ctrl-wheel: zoom gesture, neither claims
	push_event(&ctx, Event{kind = .Wheel, pos = {50, 50}, delta = {0, 3}, mods = Mods_Ctrl})
	before_y := outer_st.scroll_y
	{
		ctx2 := &ctx
		begin_frame(ctx2, {300, 300}, 1, 48)
		op := scroll_begin(ctx2, outer_o, &outer_st)
		ip := scroll_begin(ctx2, inner_o, &inner_st)
		box(ctx2, Options{width = sizing_fixed(50), height = sizing_fixed(50)})
		scroll_end(ctx2, inner_o, &inner_st, ip)
		scroll_end(ctx2, outer_o, &outer_st, op)
		end_frame(ctx2)
	}
	testing.expect(t, outer_st.scroll_y == before_y, "ctrl-wheel skipped (zoom)")
}

@(private = "file")
VL_Model :: struct {
	ids: []u64,
}

vl_model_id_of :: proc(i: i32, user: rawptr) -> u64 {
	m := cast(^VL_Model)user
	return m.ids[i]
}

vl_id_height :: proc(id: u64) -> Px {
	return Px(10 + (id % 5) * 4)
}

@(private = "file")
vl_model_frame :: proc(ctx: ^Context, vl: ^VList_State, sc: ^Scroll_State, sopts: Scroll_Opts, m: ^VL_Model, gen: u64) -> (i32, i32) {
	begin_frame(ctx, {300, 400}, 1, 0)
	panel := scroll_begin(ctx, sopts, sc)
	first, last := vlist_begin(ctx, vl, sc, 400, i32(len(m.ids)), vl_model_id_of, gen, 24, m)
	for i in first..<last {
		id := m.ids[i]
		box(ctx, Options{
			key = vlist_row_key(vl, id),
			width = sizing_fixed(200), height = sizing_fixed(vl_id_height(id)),
		})
	}
	vlist_end(ctx, vl, sc)
	scroll_end(ctx, sopts, sc, panel)
	_ = end_frame(ctx)
	return first, last
}

@(test)
test_vlist_evicts_removed_ids_on_remap :: proc(t: ^testing.T) {
	ctx := Context{measure_proc = mock_measure, measure_font_size = 16}
	defer destroy_context(&ctx)
	vl: VList_State
	defer vlist_free(&vl)
	sc: Scroll_State
	sopts := Scroll_Opts{key = 0x51C010, width = sizing_fixed(300), height = sizing_fixed(400), axes = {.Y}}
	m1 := VL_Model{ids = []u64{1, 2, 3}}
	for _ in 0..<3 { _, _ = vl_model_frame(&ctx, &vl, &sc, sopts, &m1, 1) }
	_, ok1 := vlist_height_find(&vl, 1)
	_, ok2 := vlist_height_find(&vl, 2)
	_, ok3 := vlist_height_find(&vl, 3)
	testing.expect(t, ok1 && ok2 && ok3, "heights cached for live ids")
	m2 := VL_Model{ids = []u64{2, 4}}
	_, _ = vl_model_frame(&ctx, &vl, &sc, sopts, &m2, 2)
	_, gone1 := vlist_height_find(&vl, 1)
	_, gone3 := vlist_height_find(&vl, 3)
	_, kept2 := vlist_height_find(&vl, 2)
	testing.expect(t, !gone1 && !gone3, "removed ids evicted on model remap")
	testing.expect(t, kept2, "surviving id keeps its cached height")
	_, _ = vl_model_frame(&ctx, &vl, &sc, sopts, &m2, 2)
	_, new4 := vlist_height_find(&vl, 4)
	testing.expect(t, new4, "new id learns its measured height")
}

@(private = "file")
vl_scale_frame :: proc(ctx: ^Context, vl: ^VList_State, sc: ^Scroll_State, sopts: Scroll_Opts, scale: f32, ids: []u64) {
	m := VL_Model{ids = ids}
	begin_frame(ctx, {300, 400}, scale, 0)
	panel := scroll_begin(ctx, sopts, sc)
	first, last := vlist_begin(ctx, vl, sc, 400, i32(len(ids)), vl_model_id_of, 1, Px(20 * scale), &m)
	for i in first..<last {
		id := ids[i]
		box(ctx, Options{
			key = vlist_row_key(vl, id),
			width = sizing_fixed(200), height = sizing_fixed(Px(20 * scale)),
		})
	}
	vlist_end(ctx, vl, sc)
	scroll_end(ctx, sopts, sc, panel)
	_ = end_frame(ctx)
}

@(test)
test_vlist_dpi_change_rescales_cached_heights :: proc(t: ^testing.T) {
	ctx := Context{measure_proc = mock_measure, measure_font_size = 16}
	defer destroy_context(&ctx)
	vl: VList_State
	defer vlist_free(&vl)
	sc: Scroll_State
	sopts := Scroll_Opts{key = 0x51C011, width = sizing_fixed(300), height = sizing_fixed(400), axes = {.Y}}
	ids := []u64{1, 2, 3, 4, 5, 6, 7, 8}
	for _ in 0..<2 { vl_scale_frame(&ctx, &vl, &sc, sopts, 1, ids) }
	h1, _ := vlist_height_find(&vl, 1)
	testing.expect(t, h1 == 20, "cached height at scale 1")
	vl_scale_frame(&ctx, &vl, &sc, sopts, 2, ids)
	h2, _ := vlist_height_find(&vl, 1)
	testing.expect(t, h2 == 40, "DPI change rescales cached heights")
	testing.expect(t, vl.total_h == 320, "total extent rescales with the heights")
}

@(test)
test_vlist_pixel_wheel_prediction_is_physical :: proc(t: ^testing.T) {
	ctx := Context{measure_proc = mock_measure, measure_font_size = 16}
	defer destroy_context(&ctx)
	vl: VList_State
	defer vlist_free(&vl)
	sc: Scroll_State
	sopts := Scroll_Opts{key = 0x51C012, width = sizing_fixed(300), height = sizing_fixed(400), axes = {.Y}}
	m := VL_Model{ids = make([]u64, 1000)}
	defer delete(m.ids)
	for i in 0..<len(m.ids) { m.ids[i] = u64(i + 1) }
	_, _ = vl_model_frame(&ctx, &vl, &sc, sopts, &m, 1)
	push_event(&ctx, Event{kind = .Wheel, pos = {50, 50}, delta = {0, 120}, wheel_pixels = true})
	first, last := vl_model_frame(&ctx, &vl, &sc, sopts, &m, 1)
	testing.expect(t, sc.scroll_y == 120, "pixel wheel scrolled the panel")
	testing.expect(t, first <= 8 && last < 40, "120 px trackpad wheel predicts rows, not 122 rows")
}

@(private = "file")
vl_header_frame :: proc(ctx: ^Context, vl: ^VList_State, sc: ^Scroll_State, sopts: Scroll_Opts, ids: []u64) -> (i32, i32) {
	m := VL_Model{ids = ids}
	begin_frame(ctx, {300, 300}, 1, 0)
	panel := scroll_begin(ctx, sopts, sc)
	column(ctx, Options{width = sizing_fit(), height = sizing_fit()})
	box(ctx, Options{key = 0x51C0F0, width = sizing_fixed(100), height = sizing_fixed(50)})
	first, last := vlist_begin(ctx, vl, sc, 200, i32(len(ids)), vl_model_id_of, 1, 20, &m)
	for i in first..<last {
		id := ids[i]
		box(ctx, Options{
			key = vlist_row_key(vl, id),
			width = sizing_fixed(100), height = sizing_fixed(20),
		})
	}
	vlist_end(ctx, vl, sc)
	end(ctx)
	scroll_end(ctx, sopts, sc, panel)
	_ = end_frame(ctx)
	return first, last
}

@(test)
test_vlist_under_header_uses_content_offset :: proc(t: ^testing.T) {
	ctx := Context{measure_proc = mock_measure, measure_font_size = 16}
	defer destroy_context(&ctx)
	vl: VList_State
	defer vlist_free(&vl)
	sc: Scroll_State
	sopts := Scroll_Opts{key = 0x51C013, width = sizing_fixed(300), height = sizing_fixed(200), axes = {.Y}}
	ids := make([]u64, 100)
	defer delete(ids)
	for i in 0..<len(ids) { ids[i] = u64(i + 1) }
	_, _ = vl_header_frame(&ctx, &vl, &sc, sopts, ids)
	sc.scroll_y = 200
	first, _ := vl_header_frame(&ctx, &vl, &sc, sopts, ids)
	testing.expect(t, first == 5, "leading header shifts the vlist window by its content offset")
}

@(private = "file")
vl_pair_frame :: proc(ctx: ^Context, vl1, vl2: ^VList_State, sc1, sc2: ^Scroll_State, o1, o2: Scroll_Opts, ids: []u64) {
	m := VL_Model{ids = ids}
	begin_frame(ctx, {600, 400}, 1, 0)
	row(ctx, Options{width = sizing_fixed(600), height = sizing_fixed(400)})
	p1 := scroll_begin(ctx, o1, sc1)
	f1, l1 := vlist_begin(ctx, vl1, sc1, 400, i32(len(ids)), vl_model_id_of, 1, 20, &m)
	for i in f1..<l1 {
		id := ids[i]
		box(ctx, Options{key = vlist_row_key(vl1, id), width = sizing_fixed(100), height = sizing_fixed(10 + Px(id))})
	}
	vlist_end(ctx, vl1, sc1)
	scroll_end(ctx, o1, sc1, p1)
	p2 := scroll_begin(ctx, o2, sc2)
	f2, l2 := vlist_begin(ctx, vl2, sc2, 400, i32(len(ids)), vl_model_id_of, 1, 20, &m)
	for i in f2..<l2 {
		id := ids[i]
		box(ctx, Options{key = vlist_row_key(vl2, id), width = sizing_fixed(100), height = sizing_fixed(30 + Px(id))})
	}
	vlist_end(ctx, vl2, sc2)
	scroll_end(ctx, o2, sc2, p2)
	end(ctx)
	_ = end_frame(ctx)
}

@(test)
test_two_vlists_with_shared_ids_do_not_collide :: proc(t: ^testing.T) {
	ctx := Context{measure_proc = mock_measure, measure_font_size = 16}
	defer destroy_context(&ctx)
	vl1, vl2: VList_State
	defer vlist_free(&vl1)
	defer vlist_free(&vl2)
	sc1, sc2: Scroll_State
	o1 := Scroll_Opts{key = 0x51C014, width = sizing_fixed(300), height = sizing_fixed(400), axes = {.Y}}
	o2 := Scroll_Opts{key = 0x51C015, width = sizing_fixed(300), height = sizing_fixed(400), axes = {.Y}}
	ids := []u64{1, 2, 3, 4}
	for _ in 0..<3 { vl_pair_frame(&ctx, &vl1, &vl2, &sc1, &sc2, o1, o2, ids) }
	h1, ok1 := vlist_height_find(&vl1, 1)
	h2, ok2 := vlist_height_find(&vl2, 1)
	testing.expect(t, ok1 && ok2, "both vlists cached their row heights")
	testing.expect(t, h1 == 11 && h2 == 31, "shared ids stay scoped to their own vlist")
}

@(test)
test_vlist_unmount_remount_no_row_count_error :: proc(t: ^testing.T) {
	ctx := Context{measure_proc = mock_measure, measure_font_size = 16}
	defer destroy_context(&ctx)
	vl: VList_State
	defer vlist_free(&vl)
	sc: Scroll_State
	o := Scroll_Opts{key = 0x51C016, width = sizing_fixed(300), height = sizing_fixed(200), axes = {.Y}}
	id_of :: proc(i: i32, _: rawptr) -> u64 { return u64(i) + 1 }

	// Frame 0: mount vlist.
	begin_frame(&ctx, {300, 200}, 1, 0)
	p := scroll_begin(&ctx, o, &sc)
	f, l := vlist_begin(&ctx, &vl, &sc, 200, 20, id_of, 1, 20, nil)
	for i := f; i < l; i += 1 {
		box(&ctx, {key = vlist_row_key(&vl, id_of(i, nil)), width = sizing_fixed(300), height = sizing_fixed(20)})
	}
	vlist_end(&ctx, &vl, &sc)
	scroll_end(&ctx, o, &sc, p)
	testing.expect_value(t, end_frame(&ctx), Error.None)

	// Frame 1: switch away (vlist unmounted).
	begin_frame(&ctx, {300, 200}, 1, 16)
	box(&ctx, {width = sizing_fixed(300), height = sizing_fixed(200)})
	testing.expect_value(t, end_frame(&ctx), Error.None)

	// Frame 2: switch back (remount vlist) — must not report Row_Count.
	begin_frame(&ctx, {300, 200}, 1, 32)
	p2 := scroll_begin(&ctx, o, &sc)
	f2, l2 := vlist_begin(&ctx, &vl, &sc, 200, 20, id_of, 1, 20, nil)
	for i := f2; i < l2; i += 1 {
		box(&ctx, {key = vlist_row_key(&vl, id_of(i, nil)), width = sizing_fixed(300), height = sizing_fixed(20)})
	}
	vlist_end(&ctx, &vl, &sc)
	scroll_end(&ctx, o, &sc, p2)
	testing.expect_value(t, end_frame(&ctx), Error.None)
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
