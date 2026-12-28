package ui

import "core:mem"
import "core:testing"
import r "chiib:render"
import t "chiib:text"

ui_text_abs :: proc(v: f32) -> f32 { return v < 0 ? -v : v }

ui_text_metrics_bands :: proc(ctx: ^Context) -> [dynamic][4]f32 {
	out := make([dynamic][4]f32, 0, 4)
	for c in ctx.cmds.cmds {
		if c.tag == .Rect { append(&out, c.rect) }
	}
	return out
}

@(test)
test_measure_text_metrics_matches_boxes_and_walks :: proc(tst: ^testing.T) {
	ctx := new_test_context()
	defer destroy_context(&ctx)
	cache, face := t.for_tests(context.allocator)
	defer t.deinit(&cache)
	ctx.text_cache = &cache
	ctx.default_font = face

	sample := "the quick brown fox jumps over the lazy dog"
	run0 := t.shape_run(&cache, sample, face, 16, 0)
	mets := t.face_metrics(&cache, face, 16)
	line_h := mets.ascent + mets.descent + mets.line_gap

	m0 := measure_text_metrics(&ctx, sample, face, 16)
	testing.expect(tst, m0.line_count == 1)
	testing.expectf(tst, ui_text_abs(m0.width - run0.width) < 0.01, "default width %v vs %v", m0.width, run0.width)
	testing.expectf(tst, ui_text_abs(m0.height - line_h) < 0.01, "default height %v vs %v", m0.height, line_h)
	testing.expect(tst, len(m0.lines) == 1 && m0.lines[0].start == 0 &&
		m0.lines[0].vis_end == i32(len(sample)) && m0.lines[0].sel_end == i32(len(sample)))
	testing.expect(tst, len(m0.line_heights) == 1 && ui_text_abs(m0.line_heights[0] - line_h) < 0.01)
	testing.expect(tst, len(m0.trailer.glyphs) == 0, "no trailer without truncation")

	c := Text_Constraints{
		max_w = 120, wrap = .Word, letter_spacing = 0.5,
		line_height = 22, hinting = .Off,
	}
	m := measure_text_metrics(&ctx, sample, face, 16, c)
	run_sp := t.shape_run_params(&cache, sample, face, 16, t.shape_params(0.5, false))
	mm := t.measure_run(&cache, run_sp, sample, face, 16, 120, 0, .Word, 22)
	testing.expect(tst, m.line_count == mm.lines && mm.lines > 1, "wrapped line count agrees with measure_run")
	testing.expectf(tst, ui_text_abs(m.width - mm.width) < 0.01, "wrapped width %v vs %v", m.width, mm.width)
	testing.expectf(tst, ui_text_abs(m.height - f32(mm.lines) * 22) < 0.01, "wrapped height %v", m.height)
	testing.expect(tst, len(m.line_heights) == int(m.line_count))
	for lh in m.line_heights { testing.expect(tst, ui_text_abs(lh - 22) < 0.001) }
	testing.expect(tst, len(m.lines) == int(m.line_count))
	if len(m.lines) > 1 {
		testing.expect(tst, m.lines[0].start == 0 && m.lines[0].vis_end <= m.lines[0].sel_end)
		testing.expect(tst, m.lines[len(m.lines)-1].sel_end == i32(len(sample)))
	}

	// The equivalent declared box solves to the same fit height and emits
	// one band per measured line.
	KFit :: u64(0x9A1001)
	sel := pack_srgb8(4, 5, 6, 255)
	begin_frame(&ctx, {400, 300}, 1, 0)
	column(&ctx, Options{width = sizing_fixed(400), height = sizing_fixed(300)})
	label(&ctx, sample, Options{
		key = KFit, font = face, font_size = 16, width = sizing_fixed(120),
		height = sizing_fit(), wrap = .Word, letter_spacing = 0.5,
		line_height = 22, hinting = .Off, sel_color = sel,
	})
	text_set_selection(&ctx, KFit, 0, i32(len(sample)))
	end(&ctx)
	testing.expect(tst, end_frame(&ctx) == .None)
	ct := cur_tree(&ctx)
	fi := find_node_index(&ctx, KFit)
	testing.expect(tst, fi >= 0)
	if fi >= 0 {
		testing.expectf(tst, ui_text_abs(f32(ct.sizes[fi].y) - m.height) < 0.05,
			"declared box height %.2f vs metrics %.2f", f32(ct.sizes[fi].y), m.height)
	}
	bands := ui_text_metrics_bands(&ctx)
	testing.expectf(tst, len(bands) == int(m.line_count), "one band per measured line: %d vs %d", len(bands), m.line_count)
	for i in 0..<len(bands) {
		if i < int(m.line_count) {
			testing.expectf(tst, ui_text_abs(bands[i][3] - 22) < 0.01, "band line height %.2f", bands[i][3])
			testing.expectf(tst, ui_text_abs(bands[i][1] - f32(i) * 22) < 0.05, "band row y %.2f", bands[i][1])
		}
	}
	delete(bands)

	// .Char uses the same breaker as boxes.
	c_char := c
	c_char.wrap = .Char
	mc := measure_text_metrics(&ctx, sample, face, 16, c_char)
	mmc := t.measure_run(&cache, run_sp, sample, face, 16, 120, 0, .Char, 22)
	testing.expect(tst, mc.line_count == mmc.lines && mc.line_count > 1)
	testing.expectf(tst, ui_text_abs(mc.height - f32(mmc.lines) * 22) < 0.01, "char height")

	// Ellipsis: trailer shaped with the same parameters, width includes it,
	// and max_lines 0 with ellipsis behaves like a single-line box ceiling.
	ce := Text_Constraints{max_w = 60, wrap = .None, ellipsis = true, max_lines = 1}
	me := measure_text_metrics(&ctx, sample, face, 16, ce)
	ell := t.shape_run_params(&cache, "…", face, 16, t.shape_params(0, true))
	testing.expect(tst, me.line_count == 1 && len(me.trailer.glyphs) > 0, "ellipsis trailer fired")
	testing.expectf(tst, ui_text_abs(me.trailer.width - ell.width) < 0.01, "trailer shaped like box")
	testing.expectf(tst, me.width <= 60.01, "ellipsized line fits width: %.2f", me.width)
	testing.expect(tst, len(me.lines) == 1 && ui_text_abs(me.lines[0].width - me.width) < 0.001)
	me0 := measure_text_metrics(&ctx, sample, face, 16, Text_Constraints{max_w = 60, wrap = .None, ellipsis = true})
	testing.expect(tst, me0.line_count == me.line_count && len(me0.trailer.glyphs) > 0,
		"ellipsis with default max_lines caps to the last kept line")

	// Declared ellipsized box gets the same line height/count.
	KEll :: u64(0x9A1002)
	begin_frame(&ctx, {400, 100}, 1, 0)
	label(&ctx, sample, Options{
		key = KEll, font = face, font_size = 16, width = sizing_fixed(60),
		height = sizing_fit(), wrap = .None, ellipsize = true,
	})
	testing.expect(tst, end_frame(&ctx) == .None)
	cte := cur_tree(&ctx)
	ei := find_node_index(&ctx, KEll)
	if ei >= 0 {
		testing.expectf(tst, ui_text_abs(f32(cte.sizes[ei].y) - me.height) < 0.05,
			"ellipsized box height %.2f vs metrics %.2f", f32(cte.sizes[ei].y), me.height)
	}

	// Empty text and missing cache/font return zero metrics.
	m_empty := measure_text_metrics(&ctx, "", face, 16)
	testing.expect(tst, m_empty.line_count == 0 && len(m_empty.lines) == 0 && len(m_empty.line_heights) == 0 &&
		m_empty.width == 0 && m_empty.height == 0)
	ctx_nocache := new_test_context()
	defer destroy_context(&ctx_nocache)
	m_mock := measure_text_metrics(&ctx_nocache, sample, face, 16)
	testing.expect(tst, m_mock.line_count == 0 && m_mock.width == 0 && m_mock.height == 0)
	m_nofont := measure_text_metrics(&ctx, sample, t.FONT_NONE, 16)
	testing.expect(tst, m_nofont.line_count == 0 && m_nofont.width == 0 && m_nofont.height == 0)
}

@(test)
test_text_metrics_caret_byte_and_boundary_walks :: proc(tst: ^testing.T) {
	ctx := new_test_context()
	defer destroy_context(&ctx)
	cache, face := t.for_tests(context.allocator)
	defer t.deinit(&cache)
	ctx.text_cache = &cache
	ctx.default_font = face

	// Empty metrics answer 0 everywhere and no boundary array.
	empty := measure_text_metrics(&ctx, "", face, 16)
	testing.expect(tst, text_metrics_caret_x_at(&empty, 0) == 0)
	testing.expect(tst, text_metrics_byte_at_x(&empty, 10) == 0)
	empty_bounds := text_metrics_boundary_xs(&empty)
	testing.expect(tst, len(empty_bounds) == 0)
	delete(empty_bounds)

	// ASCII round trip on every cluster boundary.
	ascii := "Hello, caret!"
	m := measure_text_metrics(&ctx, ascii, face, 16)
	bounds := text_metrics_boundary_xs(&m)
	defer delete(bounds)
	testing.expectf(tst, len(bounds) == len(ascii) + 1, "ASCII boundaries %d", len(bounds))
	testing.expect(tst, bounds[0] == 0)
	if len(bounds) == len(ascii) + 1 {
		testing.expectf(tst, ui_text_abs(bounds[len(bounds)-1] - m.width) < 0.01,
			"last boundary is line extent: %.3f vs %.3f", bounds[len(bounds)-1], m.width)
		prev: f32 = -1
		for b in 0..=len(ascii) {
			x := text_metrics_caret_x_at(&m, i32(b))
			testing.expectf(tst, x >= prev, "caret walk monotonic at %d", b)
			testing.expectf(tst, ui_text_abs(x - bounds[b]) < 0.001, "boundary[%d] %.3f vs caret %.3f", b, bounds[b], x)
			testing.expectf(tst, text_metrics_byte_at_x(&m, x) == i32(b), "byte_at_x round trip at %d", b)
			prev = x
		}
	}
	testing.expect(tst, text_metrics_caret_x_at(&m, 0) == 0)
	testing.expectf(tst, ui_text_abs(text_metrics_caret_x_at(&m, i32(len(ascii))) - m.width) < 0.01, "end caret at extent")
	testing.expectf(tst, ui_text_abs(text_metrics_caret_x_at(&m, i32(len(ascii)) + 50) - m.width) < 0.01,
		"past-end caret returns full extent")
	testing.expect(tst, text_metrics_byte_at_x(&m, m.width * 4) == i32(len(ascii)), "past-end byte returns untrimmed end")

	// Multibyte cluster: bytes inside Ω snap forward to the next boundary.
	mb := "aΩb"
	mmb := measure_text_metrics(&ctx, mb, face, 16)
	mb_bounds := text_metrics_boundary_xs(&mmb)
	defer delete(mb_bounds)
	testing.expect(tst, len(mb_bounds) == 4, "a, Ω, b boundaries")
	if len(mb_bounds) == 4 {
		testing.expect(tst, ui_text_abs(text_metrics_caret_x_at(&mmb, 1) - mb_bounds[1]) < 0.001)
		testing.expect(tst, ui_text_abs(text_metrics_caret_x_at(&mmb, 2) - mb_bounds[2]) < 0.001,
			"inside Ω snaps to next boundary")
		testing.expect(tst, ui_text_abs(text_metrics_caret_x_at(&mmb, 3) - mb_bounds[2]) < 0.001)
		testing.expect(tst, ui_text_abs(mb_bounds[2] - mmb.width) > 0.001 || len(mb_bounds) == 3)
	}

	// Combining mark shares the base cluster; byte inside it snaps forward.
	comb := "e\u0301x"
	mc := measure_text_metrics(&ctx, comb, face, 16)
	cb := text_metrics_boundary_xs(&mc)
	defer delete(cb)
	testing.expect(tst, len(cb) == 3, "base+mark and x clusters")
	if len(cb) == 3 {
		testing.expect(tst, ui_text_abs(text_metrics_caret_x_at(&mc, 1) - cb[1]) < 0.001, "byte in mark snaps to next boundary")
		testing.expect(tst, ui_text_abs(text_metrics_caret_x_at(&mc, 2) - cb[1]) < 0.001)
		testing.expect(tst, ui_text_abs(text_metrics_caret_x_at(&mc, 3) - cb[1]) < 0.001)
	}

	// Wrapped lines are line-relative and line-indexed.
	sample := "the quick brown fox jumps over the lazy dog"
	mw := measure_text_metrics(&ctx, sample, face, 16, Text_Constraints{max_w = 120, wrap = .Word})
	testing.expect(tst, mw.line_count > 1)
	if mw.line_count > 1 {
		b2 := mw.lines[1].start
		testing.expectf(tst, ui_text_abs(text_metrics_caret_x_at(&mw, b2)) < 0.001,
			"second line start caret x relative 0: %.3f", text_metrics_caret_x_at(&mw, b2))
		testing.expectf(tst, text_metrics_caret_x_at(&mw, b2 + 3) < 80, "second line caret stays line-relative")
		testing.expectf(tst, text_metrics_byte_at_line_x(&mw, 1, 0) == mw.lines[1].start,
			"line 1 x=0 maps to line start")
		testing.expectf(tst, text_metrics_byte_at_line_x(&mw, 99, 0) == mw.lines[mw.line_count-1].start,
			"line index clamps to last line")
		testing.expectf(tst, text_metrics_byte_at_line_x(&mw, -5, mw.width * 4) == mw.lines[0].sel_end,
			"negative line clamps to first line and past-end x returns untrimmed end")
	}
}

@(test)
test_text_hit_current_and_previous_geometry :: proc(tst: ^testing.T) {
	ctx := new_test_context()
	defer destroy_context(&ctx)
	cache, face := t.for_tests(context.allocator)
	defer t.deinit(&cache)
	ctx.text_cache = &cache
	ctx.default_font = face

	K :: u64(0x9A2001)
	sample := "one two three four five six seven eight nine ten"
	sel := pack_srgb8(4, 5, 6, 255)
	build :: proc(ctx: ^Context, face: t.Font_Id, sample: string, sel: Packed_Color, call_hit: bool, k: u64) -> (i32, Text_Hit, bool, bool) {
		begin_frame(ctx, {400, 300}, 1, 0)
		column(ctx, Options{width = sizing_fixed(400), height = sizing_fixed(300)})
		idx := label(ctx, sample, Options{
			key = k, font = face, font_size = 16, width = sizing_fixed(300), height = sizing_fixed(120),
			wrap = .Word, line_height = 22, sel_color = sel, letter_spacing = 0.5,
			text_align = Align2{x = .End, y = .Center},
		})
		text_set_selection(ctx, k, 0, i32(len(sample)))
		hit: Text_Hit
		ok: bool
		if call_hit {
			hit, ok = text_hit(ctx, idx, Px(200), Px(30))
		}
		end(ctx)
		return idx, hit, ok, end_frame(ctx) == .None
	}
	// First frame: no previous geometry, text_hit answers false.
	_, _, first_ok, frame_ok := build(&ctx, face, sample, sel, true, K)
	testing.expect(tst, frame_ok && !first_ok, "first frame text_hit has no previous geometry")

	// Second frame: current text/style with the previous rect.
	begin_frame(&ctx, {400, 300}, 1, 0)
	column(&ctx, Options{width = sizing_fixed(400), height = sizing_fixed(300)})
	idx := label(&ctx, sample, Options{
		key = K, font = face, font_size = 16, width = sizing_fixed(300), height = sizing_fixed(120),
		wrap = .Word, line_height = 22, sel_color = sel, letter_spacing = 0.5,
		text_align = Align2{x = .End, y = .Center},
	})
	pidx, pok := lookup_prev(&ctx, K)
	testing.expect(tst, pok)
	pr := prev_tree(&ctx).rects[pidx]
	m := measure_text_metrics(&ctx, sample, face, 16, Text_Constraints{
		max_w = 300, wrap = .Word, letter_spacing = 0.5, line_height = 22,
	})
	block_h := f32(m.line_count) * 22
	block_y := f32(pr.y) + (f32(pr.h) - block_h) * 0.5
	testing.expect(tst, m.line_count >= 2 && m.lines[0].width < 295, "scenario wraps with End-alignment gap")
	if m.line_count >= 2 {
		ln1 := m.lines[1]
		tx1 := f32(pr.x) + (f32(pr.w) - ln1.width) * 1
		y1 := block_y + 22 + 3
		h1, ok1 := text_hit(&ctx, idx, Px(tx1 + 0.1), Px(y1))
		testing.expect(tst, ok1 && h1.inside, "inside second aligned row")
		testing.expectf(tst, h1.byte == ln1.start, "second row hit byte %d vs %d", h1.byte, ln1.start)
		hprev, okp := text_hit_prev(&ctx, pidx, Px(tx1 + 0.1), Px(y1))
		testing.expect(tst, okp && hprev == h1.byte, "text_hit_prev shares the geometry core")
		hl, hl_ok := text_hit(&ctx, idx, Px(tx1 - 1), Px(y1))
		testing.expect(tst, hl_ok && !hl.inside, "left of End-aligned line is outside")
		above, above_ok := text_hit(&ctx, idx, Px(pr.x + 4), Px(block_y - 2))
		testing.expect(tst, above_ok && !above.inside && above.byte == m.lines[0].start,
			"above block clamps to text start")
		below, below_ok := text_hit(&ctx, idx, Px(pr.x + 4), Px(block_y + block_h + 2))
		testing.expect(tst, below_ok && !below.inside && below.byte == m.lines[m.line_count-1].sel_end,
			"below block clamps to last line end")
	}
	// Anonymous node returns false.
	anon_idx := label(&ctx, "anon", Options{width = sizing_fixed(40), height = sizing_fixed(20)})
	_, anon_ok := text_hit(&ctx, anon_idx, Px(pr.x + 2), Px(pr.y + 2))
	testing.expect(tst, !anon_ok)
	// Bad index/missing node returns false.
	_, bad_ok := text_hit(&ctx, 99999, 0, 0)
	testing.expect(tst, !bad_ok)
	end(&ctx)
	testing.expect(tst, end_frame(&ctx) == .None)
}

@(test)
test_text_helpers_steady_zero_alloc :: proc(tst: ^testing.T) {
	ctx := new_test_context()
	defer destroy_context(&ctx)
	cache, face := t.for_tests(context.allocator)
	defer t.deinit(&cache)
	ctx.text_cache = &cache
	ctx.default_font = face

	sample := "steady state wrapped text for measure and hit"
	K :: u64(0x9A3001)
	build :: proc(ctx: ^Context, face: t.Font_Id, sample: string, k: u64) {
		begin_frame(ctx, {400, 300}, 1, 0)
		column(ctx, Options{width = sizing_fixed(400), height = sizing_fixed(300)})
		idx := label(ctx, sample, Options{
			key = k, font = face, font_size = 16, width = sizing_fixed(120), height = sizing_fixed(100),
			wrap = .Word, letter_spacing = 0.5, line_height = 22,
			text_align = Align2{x = .End, y = .Center},
		})
		_ = measure_text_metrics(ctx, sample, face, 16, Text_Constraints{
			max_w = 120, wrap = .Word, letter_spacing = 0.5, line_height = 22,
		})
		_, _ = text_hit(ctx, idx, Px(10), Px(20))
		end(ctx)
		_ = end_frame(ctx)
	}
	for _ in 0..<4 { build(&ctx, face, sample, K) }
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	old := context.allocator
	context.allocator = mem.tracking_allocator(&track)
	build(&ctx, face, sample, K)
	context.allocator = old
	testing.expectf(tst, track.total_allocation_count == 0, "measure/hit steady allocs %d", track.total_allocation_count)
}

// --- app-owned Rich_Text ---

@(test)
test_rich_text_label_spans_and_reuse :: proc(tst: ^testing.T) {
	ctx := new_test_context()
	defer destroy_context(&ctx)
	cache, face := t.for_tests(context.allocator)
	defer t.deinit(&cache)
	ctx.text_cache = &cache
	ctx.default_font = face

	rt: Rich_Text
	rich_text_init(&rt)
	defer rich_text_destroy(&rt)
	ink := pack_srgb8(230, 230, 235, 255)
	red := pack_srgb8(220, 40, 40, 255)
	blue := pack_srgb8(40, 80, 220, 255)
	rich_text_add(&rt, "hello ")
	rich_text_add(&rt, "red", Span_Style{color = red})
	rich_text_add(&rt, "", Span_Style{color = blue}) // empty no-op
	rich_text_add(&rt, " big", Span_Style{font_size = 24})
	rich_text_add(&rt, " default", Span_Style{color = ink, font = face, font_size = 16})
	testing.expect(tst, len(rt.pieces) == 4, "empty piece ignored")
	testing.expect(tst, string(rt.text[:]) == "hello red big default")

	K :: u64(0x9A4001)
	begin_frame(&ctx, {500, 200}, 1, 0)
	column(&ctx, Options{width = sizing_fixed(500), height = sizing_fixed(200)})
	idx := label_rich(&ctx, &rt, Options{
		key = K, font = face, font_size = 16, text_color = ink,
		width = sizing_fixed(400), height = sizing_fixed(32), wrap = .None,
	})
	testing.expect(tst, idx >= 0)
	tt := cur_tree(&ctx)
	n := &tt.nodes[idx]
	testing.expect(tst, n.extra_idx >= 0)
	if n.extra_idx >= 0 {
		te := &tt.extras[n.extra_idx].data.(Text_Extra)
		testing.expect(tst, extra_text(tt, te) == "hello red big default")
		testing.expect(tst, te.spans_cnt == 2, "base-equivalent piece dropped")
		if te.spans_cnt == 2 {
			lo := int(te.spans_idx)
			sp0 := tt.text_spans[lo]
			sp1 := tt.text_spans[lo + 1]
			testing.expect(tst, sp0.start == 6 && sp0.end == 9 && sp0.color == red &&
				sp0.font == face && sp0.font_size == 16 && sp0.weight == 0 && sp0.slant == nil,
				"color span over 'red'")
			testing.expect(tst, sp1.start == 9 && sp1.end == 13 && sp1.color == ink &&
				sp1.font == face && sp1.font_size == 24,
				"geometry-only span keeps resolved base color")
		}
	}
	end(&ctx)
	ferr := end_frame(&ctx)
	testing.expectf(tst, ferr == .None, "rich label frame error %v", ferr)
	// Walk draws a 24px run and a red run from the resolved spans.
	found_big, found_red := false, false
	for run in ctx.cmds.runs {
		if run.size_px == 24 { found_big = true }
		if run.color == r_packed(red) { found_red = true }
	}
	testing.expect(tst, found_big && found_red, "spans drive walk size/color runs")

	// Container ambient inheritance reaches label_rich; base font/size/color
	// resolve from the container when Options leave them zero.
	KC :: u64(0x9A4002)
	begin_frame(&ctx, {500, 200}, 1, 0)
	column(&ctx, Options{
		width = sizing_fixed(500), height = sizing_fixed(200),
		font = face, font_size = 20, text_color = ink,
	})
	label_rich(&ctx, &rt, Options{
		key = KC, width = sizing_fixed(400), height = sizing_fixed(32), wrap = .None,
	})
	end(&ctx)
	testing.expect(tst, end_frame(&ctx) == .None)
	tc := cur_tree(&ctx)
	ci := find_node_index(&ctx, KC)
	if ci >= 0 {
		ne := &tc.nodes[ci]
		te := &tc.extras[ne.extra_idx].data.(Text_Extra)
		testing.expect(tst, te.style == i32(face) && transmute(f32)te.packed == 20 && te.color == ink)
		if te.spans_cnt == 2 {
			lo := int(te.spans_idx)
			testing.expect(tst, tc.text_spans[lo].font_size == 24, "base size inherited then piece overridden")
		}
	}

	// clear + reuse and default-ink fallback on geometry-only spans.
	rich_text_clear(&rt)
	testing.expect(tst, len(rt.text) == 0 && len(rt.pieces) == 0)
	rich_text_add(&rt, "plain")
	rich_text_add(&rt, "big", Span_Style{font_size = 24})
	KDef :: u64(0x9A4003)
	begin_frame(&ctx, {400, 120}, 1, 0)
	label_rich(&ctx, &rt, Options{
		key = KDef, font = face, font_size = 16, width = sizing_fixed(300),
		height = sizing_fixed(40), wrap = .None,
	})
	testing.expect(tst, end_frame(&ctx) == .None)
	td := cur_tree(&ctx)
	di := find_node_index(&ctx, KDef)
	if di >= 0 {
		ne := &td.nodes[di]
		te := &td.extras[ne.extra_idx].data.(Text_Extra)
		testing.expect(tst, extra_text(td, te) == "plainbig")
		testing.expect(tst, te.color == DEFAULT_TEXT_INK, "default ink resolved at declaration")
		if te.spans_cnt == 1 {
			sp := td.text_spans[te.spans_idx]
			testing.expect(tst, sp.start == 5 && sp.end == 8 && sp.color == DEFAULT_TEXT_INK,
				"geometry-only span uses default ink, never transparent")
		} else {
			testing.expectf(tst, false, "expected one span, got %d", te.spans_cnt)
		}
	}
}

r_packed :: proc(c: Packed_Color) -> r.Color {
	return r.packed_srgb(u32(c))
}

// --- dynamic weight/slant resolution through UI options and Rich_Text ---

UIText_Discover_Map :: struct {
	regular: t.Face_Id,
	bold:    t.Face_Id,
	italic:  t.Face_Id,
	ready:   bool,
}

ui_text_discover_map: UIText_Discover_Map

ui_text_discover_family :: proc(cache: ^t.Cache, family: string, weight: u16, slant: t.Font_Slant) -> (t.Face_Id, bool) {
	if !ui_text_discover_map.ready || family != "Arimo" { return t.FACE_NONE, false }
	if slant == .Italic || slant == .Oblique { return ui_text_discover_map.italic, true }
	if weight >= 600 { return ui_text_discover_map.bold, true }
	return ui_text_discover_map.regular, true
}

@(test)
test_options_weight_slant_and_rich_dynamic_resolution :: proc(tst: ^testing.T) {
	arimo_regular := #load("../text/testdata/fonts/Arimo-Regular.ttf", []u8)
	arimo_bold := #load("../text/testdata/fonts/Arimo-Bold.ttf", []u8)
	arimo_italic := #load("../text/testdata/fonts/Arimo-Italic.ttf", []u8)

	cache: t.Cache
	cache.disable_system_fonts = true
	testing.expect(tst, t.init(&cache, context.allocator) == .None)
	defer t.deinit(&cache)
	regular, e1 := t.load_face_copy(&cache, arimo_regular)
	bold_face, e2 := t.load_face_copy(&cache, arimo_bold)
	italic_face, e3 := t.load_face_copy(&cache, arimo_italic)
	testing.expect(tst, e1 == .None && e2 == .None && e3 == .None)
	ui_text_discover_map = UIText_Discover_Map{regular = regular, bold = bold_face, italic = italic_face, ready = true}
	defer { ui_text_discover_map.ready = false }
	cache.impl.discover_family = ui_text_discover_family

	role, derr := t.declare_font(&cache, t.Font_Spec{families = {"Arimo"}, weight = 400})
	testing.expect(tst, derr == .None && t.role_primary_face(&cache, role) == regular)
	ctx := new_test_context()
	defer destroy_context(&ctx)
	ctx.text_cache = &cache
	ctx.default_font = role

	// Public resolver forwards and stays FONT_NONE at 0.
	testing.expect(tst, resolve_font(&ctx, t.FONT_NONE, u16(700)) == t.FONT_NONE)
	bold_role := resolve_font(&ctx, role, u16(700))
	testing.expect(tst, bold_role != role && t.role_primary_face(&cache, bold_role) == bold_face)
	italic_role := resolve_font(&ctx, role, nil, Maybe(t.Font_Slant)(t.Font_Slant.Italic))
	testing.expect(tst, italic_role != role && t.role_primary_face(&cache, italic_role) == italic_face)

	// Per-box Options.weight/slant resolve the box font; container options
	// are per-box only and never inherit.
	KB :: u64(0x9A5001)
	KI :: u64(0x9A5002)
	KChild :: u64(0x9A5003)
	begin_frame(&ctx, {500, 200}, 1, 0)
	column(&ctx, Options{width = sizing_fixed(500), height = sizing_fixed(200)})
	label(&ctx, "bold", Options{
		key = KB, font_size = 16, width = sizing_fixed(120), height = sizing_fixed(24),
		weight = u16(700), wrap = .None,
	})
	label(&ctx, "italic", Options{
		key = KI, font_size = 16, width = sizing_fixed(120), height = sizing_fixed(24),
		slant = Maybe(t.Font_Slant)(t.Font_Slant.Italic), wrap = .None,
	})
	column(&ctx, Options{
		width = sizing_fixed(200), height = sizing_fit(),
		weight = u16(700), slant = Maybe(t.Font_Slant)(t.Font_Slant.Italic),
	})
	label(&ctx, "child", Options{
		key = KChild, font_size = 16, width = sizing_fixed(120), height = sizing_fixed(24), wrap = .None,
	})
	end(&ctx)
	end(&ctx)
	testing.expect(tst, end_frame(&ctx) == .None)
	tt := cur_tree(&ctx)
	get_font :: proc(ctx: ^Context, tt: ^Frame_Tree, key: u64) -> t.Font_Id {
		idx := find_node_index(ctx, key)
		if idx < 0 { return t.FONT_NONE }
		te := text_extra_of(ctx, idx)
		if te == nil { return t.FONT_NONE }
		return t.Font_Id(te.style)
	}
	testing.expect(tst, get_font(&ctx, tt, KB) == bold_role, "Options.weight resolves box face")
	testing.expect(tst, get_font(&ctx, tt, KI) == italic_role, "Options.slant resolves box face")
	testing.expect(tst, get_font(&ctx, tt, KChild) == role, "container weight/slant do not inherit")
	// Zero-value Options.weight/slant inherit (no derived role).
	testing.expect(tst, resolve_font(&ctx, role) == role)

	// Rich_Text resolves piece weight/slant to derived roles and shaping
	// draws their real faces.
	rt: Rich_Text
	rich_text_init(&rt)
	defer rich_text_destroy(&rt)
	rich_text_add(&rt, "base ")
	rich_text_add(&rt, "bold", Span_Style{weight = 700})
	rich_text_add(&rt, " ", Span_Style{})
	rich_text_add(&rt, "italic", Span_Style{slant = Maybe(t.Font_Slant)(t.Font_Slant.Italic)})
	KR :: u64(0x9A5004)
	begin_frame(&ctx, {500, 200}, 1, 0)
	column(&ctx, Options{width = sizing_fixed(500), height = sizing_fixed(200)})
	ridx := label_rich(&ctx, &rt, Options{
		key = KR, font = role, font_size = 16, width = sizing_fixed(400),
		height = sizing_fixed(40), wrap = .None,
	})
	testing.expect(tst, ridx >= 0)
	tr := cur_tree(&ctx)
	if ridx >= 0 && tr.nodes[ridx].extra_idx >= 0 {
		te := &tr.extras[tr.nodes[ridx].extra_idx].data.(Text_Extra)
		testing.expect(tst, te.spans_cnt == 2, "piece weight/slant spans emitted")
		if te.spans_cnt == 2 {
			lo := int(te.spans_idx)
			sp0 := tr.text_spans[lo]
			sp1 := tr.text_spans[lo + 1]
			testing.expectf(tst, sp0.font == bold_role, "bold piece font role %d vs %d", sp0.font, bold_role)
			testing.expect(tst, sp1.font == italic_role, "italic piece font role")
			testing.expect(tst, sp0.weight == 700 && sp0.slant == nil)
			testing.expect(tst, sp1.weight == 0 && sp1.slant == (Maybe(t.Font_Slant))(t.Font_Slant.Italic))
		}
	}
	end(&ctx)
	testing.expect(tst, end_frame(&ctx) == .None)
	bold_glyphs, italic_glyphs := 0, 0
	for g in ctx.cmds.glyphs {
		if g.face == u32(bold_face) { bold_glyphs += 1 }
		if g.face == u32(italic_face) { italic_glyphs += 1 }
	}
	testing.expect(tst, bold_glyphs > 0, "shaped bold piece uses the bold face")
	testing.expect(tst, italic_glyphs > 0, "shaped italic piece uses the italic face")
}

@(test)
test_rich_text_steady_zero_alloc :: proc(tst: ^testing.T) {
	ctx := new_test_context()
	defer destroy_context(&ctx)
	cache, face := t.for_tests(context.allocator)
	defer t.deinit(&cache)
	ctx.text_cache = &cache
	ctx.default_font = face

	rt: Rich_Text
	rich_text_init(&rt, context.allocator)
	defer rich_text_destroy(&rt)
	rich_text_add(&rt, "plain ")
	rich_text_add(&rt, "accent", Span_Style{color = pack_srgb8(220, 60, 60, 255)})
	rich_text_add(&rt, "big", Span_Style{font_size = 24})

	K :: u64(0x9A4101)
	build :: proc(ctx: ^Context, rt: ^Rich_Text, face: t.Font_Id, k: u64) {
		begin_frame(ctx, {480, 200}, 1, 0)
		column(ctx, Options{width = sizing_fixed(480), height = sizing_fixed(200)})
		label_rich(ctx, rt, Options{
			key = k, font = face, font_size = 16, width = sizing_fixed(300),
			height = sizing_fixed(32), wrap = .None,
		})
		end(ctx)
		_ = end_frame(ctx)
	}
	for _ in 0..<4 { build(&ctx, &rt, face, K) }
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	old := context.allocator
	context.allocator = mem.tracking_allocator(&track)
	build(&ctx, &rt, face, K)
	context.allocator = old
	testing.expectf(tst, track.total_allocation_count == 0, "rich text steady allocs %d", track.total_allocation_count)
}

@(test)
test_text_hit_maps_attributed_geometry_spans :: proc(tst: ^testing.T) {
	ctx := new_test_context()
	defer destroy_context(&ctx)
	cache, face := t.for_tests(context.allocator)
	defer t.deinit(&cache)
	ctx.text_cache = &cache
	ctx.default_font = face

	rt: Rich_Text
	rich_text_init(&rt)
	defer rich_text_destroy(&rt)
	rich_text_add(&rt, "aaaa", Span_Style{font_size = 40})
	rich_text_add(&rt, "bbbb")

	KPlain :: u64(0x9A4201)
	KRich :: u64(0x9A4202)
	begin_frame(&ctx, {500, 200}, 1, 0)
	column(&ctx, Options{width = sizing_fixed(500), height = sizing_fixed(200)})
	label(&ctx, "aaaabbbb", Options{
		key = KPlain, font = face, font_size = 16, width = sizing_fixed(400),
		height = sizing_fixed(32), wrap = .None,
	})
	label_rich(&ctx, &rt, Options{
		key = KRich, font = face, font_size = 16, width = sizing_fixed(400),
		height = sizing_fixed(32), wrap = .None,
	})
	end(&ctx)
	_ = end_frame(&ctx)

	begin_frame(&ctx, {500, 200}, 1, 0)
	column(&ctx, Options{width = sizing_fixed(500), height = sizing_fixed(200)})
	pi := label(&ctx, "aaaabbbb", Options{
		key = KPlain, font = face, font_size = 16, width = sizing_fixed(400),
		height = sizing_fixed(32), wrap = .None,
	})
	ri := label_rich(&ctx, &rt, Options{
		key = KRich, font = face, font_size = 16, width = sizing_fixed(400),
		height = sizing_fixed(32), wrap = .None,
	})
	pp, pok := lookup_prev(&ctx, KPlain)
	rp, rok := lookup_prev(&ctx, KRich)
	testing.expect(tst, pok && rok)
	if pok && rok {
		pr := prev_tree(&ctx).rects[pp]
		rr := prev_tree(&ctx).rects[rp]
		ph, ph_ok := text_hit(&ctx, pi, pr.x + 30, pr.y + 6)
		rh, rh_ok := text_hit(&ctx, ri, rr.x + 30, rr.y + 6)
		testing.expect(tst, ph_ok && ph.inside && rh_ok && rh.inside, "both hit inside")
		testing.expectf(tst, rh.byte < ph.byte, "larger span advances fewer bytes: rich %d vs plain %d", rh.byte, ph.byte)
	}
	end(&ctx)
	_ = end_frame(&ctx)
}


@(test)
test_text_span_hit_and_rects :: proc(tst: ^testing.T) {
	ctx := new_test_context()
	defer destroy_context(&ctx)
	cache, face := t.for_tests(context.allocator)
	defer t.deinit(&cache)
	ctx.text_cache = &cache
	ctx.default_font = face

	K :: u64(0x9A4301)
	text := "hello world"
	// Frame 1 warm; first-frame span geometry has no previous rect.
	begin_frame(&ctx, {400, 100}, 1, 0)
	column(&ctx, Options{width = sizing_fixed(400), height = sizing_fixed(100)})
	first_idx := label(&ctx, text, Options{
		key = K, font = face, font_size = 16, width = sizing_fixed(300),
		height = sizing_fixed(24), wrap = .None,
	})
	_, first_ok := text_span_hit(&ctx, first_idx, 6, 11, Px(10), Px(5))
	first_rects := text_span_rects(&ctx, first_idx, 6, 11, context.allocator)
	testing.expect(tst, !first_ok && len(first_rects) == 0, "first frame has no span geometry")
	if first_rects != nil { delete(first_rects) }
	end(&ctx)
	_ = end_frame(&ctx)

	begin_frame(&ctx, {400, 100}, 1, 0)
	column(&ctx, Options{width = sizing_fixed(400), height = sizing_fixed(100)})
	idx := label(&ctx, text, Options{
		key = K, font = face, font_size = 16, width = sizing_fixed(300),
		height = sizing_fixed(24), wrap = .None,
	})
	rects := text_span_rects(&ctx, idx, 6, 11)
	defer delete(rects)
	m := measure_text_metrics(&ctx, text, face, 16)
	bounds := text_metrics_boundary_xs(&m)
	defer delete(bounds)
	rect := cur_tree(&ctx).rects[idx]
	testing.expect(tst, len(rects) == 1, "single line span is one rect")
	if len(rects) == 1 {
		testing.expectf(tst, ui_text_abs(f32(rects[0].x) - (f32(rect.x) + bounds[6])) < 0.01,
			"span x0 %.2f vs %.2f", rects[0].x, f32(rect.x) + bounds[6])
		testing.expectf(tst, ui_text_abs(f32(rects[0].x + rects[0].w) - (f32(rect.x) + bounds[11])) < 0.01,
			"span x1 %.2f vs %.2f", rects[0].x + rects[0].w, f32(rect.x) + bounds[11])
		testing.expectf(tst, ui_text_abs(f32(rects[0].y) - f32(rect.y)) < 0.01 && rects[0].h > 0, "span y/height")
		mid_x := f32(rects[0].x + rects[0].w) * 0.5
		mid_y := f32(rects[0].y) + f32(rects[0].h) * 0.5
		hit, ok := text_span_hit(&ctx, idx, 6, 11, Px(mid_x), Px(mid_y))
		testing.expect(tst, ok && hit.inside, "middle of span hits")
		testing.expectf(tst, hit.byte >= 6 && hit.byte <= 11, "span hit byte %d", hit.byte)
		prefix_hit, prefix_ok := text_span_hit(&ctx, idx, 6, 11, Px(f32(rect.x) + 2), Px(mid_y))
		testing.expect(tst, prefix_ok && !prefix_hit.inside, "prefix is outside span")
		out_hit, out_ok := text_span_hit(&ctx, idx, 6, 11, Px(mid_x), Px(f32(rect.y) - 2))
		testing.expect(tst, out_ok && !out_hit.inside && out_hit.byte == 0, "above span line clamps")
		empty_rects := text_span_rects(&ctx, idx, 6, 6)
		testing.expect(tst, len(empty_rects) == 0)
		delete(empty_rects)
	}
	end(&ctx)
	_ = end_frame(&ctx)

	// Wrapped range yields one fragment per visual line.
	K2 :: u64(0x9A4302)
	wrap_text := "the quick brown fox jumps over the lazy dog repeatedly"
	for fi in 0..<2 {
		begin_frame(&ctx, {400, 200}, 1, 0)
		column(&ctx, Options{width = sizing_fixed(400), height = sizing_fixed(200)})
		label(&ctx, wrap_text, Options{
			key = K2, font = face, font_size = 16, width = sizing_fixed(120),
			height = sizing_fit(), wrap = .Word, line_height = 22,
		})
		if fi == 1 {
			widx := find_node_index(&ctx, K2)
			wm := measure_text_metrics(&ctx, wrap_text, face, 16, Text_Constraints{
				max_w = 120, wrap = .Word, line_height = 22,
			})
			wrects := text_span_rects(&ctx, widx, 0, i32(len(wrap_text)))
			testing.expectf(tst, len(wrects) == int(wm.line_count), "wrapped fragments %d vs lines %d", len(wrects), wm.line_count)
			if len(wrects) == int(wm.line_count) {
				for r, li in wrects {
					testing.expectf(tst, ui_text_abs(f32(r.h) - 22) < 0.01, "fragment height %.2f", r.h)
					if li > 0 { testing.expect(tst, r.y > wrects[li-1].y) }
				}
			}
			delete(wrects)
		}
		end(&ctx)
		_ = end_frame(&ctx)
	}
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
