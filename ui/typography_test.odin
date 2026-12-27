package ui

import "core:testing"
import "core:mem"
import t "chiib:text"

typo_abs :: proc(v: f32) -> f32 { return v < 0 ? -v : v }

typo_find_band_at_y :: proc(ctx: ^Context, y: f32) -> ([4]f32, bool) {
	for c in ctx.cmds.cmds {
		if c.tag == .Rect && typo_abs(c.rect[1] - y) < 0.01 {
			return c.rect, true
		}
	}
	return {}, false
}

typo_collect_bands :: proc(ctx: ^Context, allocator := context.allocator) -> [dynamic][4]f32 {
	out := make([dynamic][4]f32, 0, 4, allocator)
	for c in ctx.cmds.cmds {
		if c.tag == .Rect { append(&out, c.rect) }
	}
	return out
}

typo_te :: proc(ctx: ^Context, key: u64) -> (^Text_Extra, bool) {
	idx, ok := lookup_cur(ctx, key)
	if !ok { return nil, false }
	tt := cur_tree(ctx)
	n := &tt.nodes[idx]
	if n.extra_idx < 0 || int(n.extra_idx) >= len(tt.extras) { return nil, false }
	e := &tt.extras[n.extra_idx]
	if e.kind != .Text { return nil, false }
	return &e.data.(Text_Extra), true
}

@(test)
test_text_options_align_and_letter_spacing :: proc(tst: ^testing.T) {
	ctx := new_test_context()
	defer destroy_context(&ctx)
	cache, face := t.for_tests(context.allocator)
	defer t.deinit(&cache)
	ctx.text_cache = &cache
	ctx.default_font = face

	K0 :: u64(0x7A0001)
	K1 :: u64(0x7A0002)
	K2 :: u64(0x7A0003)
	K3 :: u64(0x7A0004)
	text := "abc"
	sel := pack_srgb8(1, 2, 3, 255)

	begin_frame(&ctx, {500, 400}, 1, 0)
	column(&ctx, Options{width = sizing_fixed(500), height = sizing_fixed(400)})
	label(&ctx, text, Options{
		key = K0, font = face, font_size = 16, width = sizing_fixed(220), height = sizing_fixed(30),
		wrap = .None, sel_color = sel, text_align = Align2{x = .Start, y = .Start},
	})
	text_set_selection(&ctx, K0, 0, 3)
	label(&ctx, text, Options{
		key = K1, font = face, font_size = 16, width = sizing_fixed(220), height = sizing_fixed(30),
		wrap = .None, sel_color = sel, text_align = Align2{x = .Center, y = .Start},
	})
	text_set_selection(&ctx, K1, 0, 3)
	label(&ctx, text, Options{
		key = K2, font = face, font_size = 16, width = sizing_fixed(220), height = sizing_fixed(30),
		wrap = .None, sel_color = sel, text_align = Align2{x = .End, y = .Start},
	})
	text_set_selection(&ctx, K2, 0, 3)
	label(&ctx, text, Options{
		key = K3, font = face, font_size = 16, width = sizing_fixed(220), height = sizing_fixed(30),
		wrap = .None, sel_color = sel, letter_spacing = 2,
		text_align = Align2{x = .End, y = .Start},
	})
	text_set_selection(&ctx, K3, 0, 3)
	end(&ctx)
	testing.expect(tst, end_frame(&ctx) == .None)

	plain := t.shape_run(&cache, text, face, 16, 0)
	spaced := t.shape_run_params(&cache, text, face, 16, t.shape_params(2, true))
	mt := t.face_metrics(&cache, face, 16)
	line_h := mt.ascent + mt.descent + mt.line_gap
	tt := cur_tree(&ctx)
	expect_align :: proc(tst: ^testing.T, ctx: ^Context, tt: ^Frame_Tree, key: u64, want_x, want_w, line_h: f32) {
		idx := find_node_index(ctx, key)
		r := tt.rects[idx]
		band, ok := typo_find_band_at_y(ctx, f32(r.y))
		testing.expectf(tst, ok, "band at y %.2f", f32(r.y))
		if !ok { return }
		testing.expectf(tst, typo_abs(band[0] - want_x) < 0.05, "aligned x %.3f vs %.3f", band[0], want_x)
		testing.expectf(tst, typo_abs(band[2] - want_w) < 0.05, "line width %.3f vs %.3f", band[2], want_w)
		testing.expectf(tst, typo_abs(band[3] - line_h) < 0.01, "band height %.2f vs %.2f", band[3], line_h)
	}
	r0 := tt.rects[find_node_index(&ctx, K0)]
	r1 := tt.rects[find_node_index(&ctx, K1)]
	r2 := tt.rects[find_node_index(&ctx, K2)]
	r3 := tt.rects[find_node_index(&ctx, K3)]
	expect_align(tst, &ctx, tt, K0, f32(r0.x), plain.width, line_h)
	expect_align(tst, &ctx, tt, K1, f32(r1.x) + (f32(r1.w) - plain.width) * 0.5, plain.width, line_h)
	expect_align(tst, &ctx, tt, K2, f32(r2.x) + f32(r2.w) - plain.width, plain.width, line_h)
	expect_align(tst, &ctx, tt, K3, f32(r3.x) + f32(r3.w) - spaced.width, spaced.width, line_h)

	// Glyph pen positions advance by the letter spacing too.
	testing.expectf(tst, len(ctx.cmds.runs) == 4, "one run per label, got %d", len(ctx.cmds.runs))
	if len(ctx.cmds.runs) == 4 {
		pr := ctx.cmds.runs[0]
		sr := ctx.cmds.runs[3]
		pg0 := ctx.cmds.glyphs[pr.inst_off]
		pg1 := ctx.cmds.glyphs[pr.inst_off + 1]
		sg0 := ctx.cmds.glyphs[sr.inst_off]
		sg1 := ctx.cmds.glyphs[sr.inst_off + 1]
		base_dx := pg1.offset[0] - pg0.offset[0]
		spaced_dx := sg1.offset[0] - sg0.offset[0]
		testing.expectf(tst, typo_abs((spaced_dx - base_dx) - 2) < 0.02,
			"glyph pen spacing delta %.3f", spaced_dx - base_dx)
	}

	// Letter spacing changes wrap breaks.
	wrap_text := "aaaa bbbb"
	wrap_plain := t.shape_run_params(&cache, wrap_text, face, 16, t.shape_params(0, true))
	wrap_spaced := t.shape_run_params(&cache, wrap_text, face, 16, t.shape_params(2, true))
	w_mid := (wrap_plain.width + wrap_spaced.width) * 0.5
	m_plain := t.measure_run(&cache, wrap_plain, wrap_text, face, 16, w_mid, 0, .Word)
	m_spaced := t.measure_run(&cache, wrap_spaced, wrap_text, face, 16, w_mid, 0, .Word)
	testing.expect(tst, m_plain.lines == 1 && m_spaced.lines > 1, "spacing pushes wrapped text to another line")
	KW :: u64(0x7A0005)
	begin_frame(&ctx, {500, 300}, 1, 0)
	label(&ctx, wrap_text, Options{
		key = KW, font = face, font_size = 16, width = sizing_fixed(Px(w_mid)), height = sizing_fit(),
		wrap = .Word, letter_spacing = 2,
	})
	testing.expect(tst, end_frame(&ctx) == .None)
	ct := cur_tree(&ctx)
	kw := find_node_index(&ctx, KW)
	testing.expectf(tst, typo_abs(f32(ct.sizes[kw].y) - f32(m_spaced.lines) * line_h) < 0.05,
		"wrapped height %.2f vs %d lines", f32(ct.sizes[kw].y), m_spaced.lines)
}

@(test)
test_text_options_line_height_align_and_hit :: proc(tst: ^testing.T) {
	ctx := new_test_context()
	defer destroy_context(&ctx)
	cache, face := t.for_tests(context.allocator)
	defer t.deinit(&cache)
	ctx.text_cache = &cache
	ctx.default_font = face

	text := "one two three four five six seven"
	run := t.shape_run(&cache, text, face, 16, 0)
	sel := pack_srgb8(4, 5, 6, 255)
	KFit :: u64(0x7B0001)
	begin_frame(&ctx, {400, 300}, 1, 0)
	column(&ctx, Options{width = sizing_fixed(400), height = sizing_fixed(300)})
	label(&ctx, text, Options{
		key = KFit, font = face, font_size = 16, width = sizing_fixed(120), height = sizing_fit(),
		wrap = .Word, line_height = 22, sel_color = sel,
	})
	text_set_selection(&ctx, KFit, 0, i32(len(text)))
	end(&ctx)
	testing.expect(tst, end_frame(&ctx) == .None)
	ct := cur_tree(&ctx)
	m := t.measure_run(&cache, run, text, face, 16, 120, 0, .Word, 22)
	testing.expect(tst, m.lines > 1, "text wraps for line-height test")
	fit_idx := find_node_index(&ctx, KFit)
	testing.expectf(tst, typo_abs(f32(ct.sizes[fit_idx].y) - f32(m.lines) * 22) < 0.05,
		"Fit height is lines * line_height: %.2f vs %d*22", f32(ct.sizes[fit_idx].y), m.lines)
	bands := typo_collect_bands(&ctx)
	testing.expectf(tst, len(bands) == int(m.lines), "one band per wrapped line: %d vs %d", len(bands), m.lines)
	for i in 0..<len(bands) {
		if i < int(m.lines) {
			testing.expectf(tst, typo_abs(bands[i][3] - 22) < 0.01, "band height uses line_height: %.2f", bands[i][3])
			testing.expectf(tst, typo_abs(bands[i][1] - f32(i) * 22) < 0.05, "band row y %.2f", bands[i][1])
		}
	}
	delete(bands)
	// Default line height remains the face metrics sum.
	m_def := t.measure_run(&cache, run, text, face, 16, 120, 0, .Word)
	mt := t.face_metrics(&cache, face, 16)
	def_line_h := mt.ascent + mt.descent + mt.line_gap
	KDef :: u64(0x7B0002)
	begin_frame(&ctx, {400, 300}, 1, 0)
	label(&ctx, text, Options{
		key = KDef, font = face, font_size = 16, width = sizing_fixed(120), height = sizing_fit(), wrap = .Word,
	})
	testing.expect(tst, end_frame(&ctx) == .None)
	ct_def := cur_tree(&ctx)
	def_idx := find_node_index(&ctx, KDef)
	testing.expectf(tst, typo_abs(f32(ct_def.sizes[def_idx].y) - f32(m_def.lines) * def_line_h) < 0.05,
		"default line height unchanged")

	// Vertical Center alignment + hit testing on the shared line layout.
	KCenter :: u64(0x7B0003)
	begin_frame(&ctx, {400, 300}, 1, 0)
	column(&ctx, Options{width = sizing_fixed(400), height = sizing_fixed(300)})
	label(&ctx, text, Options{
		key = KCenter, font = face, font_size = 16, width = sizing_fixed(120), height = sizing_fixed(100),
		wrap = .Word, line_height = 22, sel_color = sel,
		text_align = Align2{x = .End, y = .Center},
	})
	text_set_selection(&ctx, KCenter, 0, i32(len(text)))
	end(&ctx)
	testing.expect(tst, end_frame(&ctx) == .None)
	ctc := cur_tree(&ctx)
	ci := find_node_index(&ctx, KCenter)
	rc := ctc.rects[ci]
	block_h := f32(m.lines) * 22
	block_y := f32(rc.y) + (f32(rc.h) - block_h) * 0.5
	cbands := typo_collect_bands(&ctx)
	testing.expectf(tst, len(cbands) == int(m.lines), "center bands %d", len(cbands))
	for i in 0..<len(cbands) {
		if i < int(m.lines) {
			testing.expectf(tst, typo_abs(cbands[i][1] - (block_y + f32(i) * 22)) < 0.05,
				"centered band y %.2f vs %.2f", cbands[i][1], block_y + f32(i) * 22)
		}
	}
	delete(cbands)
	// Next frame: hit test uses the same vertical block and aligned line x.
	begin_frame(&ctx, {400, 300}, 1, 16)
	pidx, ok := lookup_prev(&ctx, KCenter)
	testing.expect(tst, ok)
	if ok {
		pr := prev_tree(&ctx).rects[pidx]
		lay := text_layout_lines(run, text, 0, false, 0, .Word, 120, frame_allocator(&ctx))
		testing.expectf(tst, len(lay) == int(m.lines) && len(lay) >= 2, "layout lines %d", len(lay))
		if len(lay) >= 2 {
			ln1 := lay[1]
			tx1 := f32(pr.x) + (f32(pr.w) - ln1.width) * 1
			y1 := block_y + 22 + 2
			b, inside := text_hit_prev(&ctx, pidx, Px(tx1 + 0.1), Px(y1))
			testing.expectf(tst, inside, "inside second aligned row")
			testing.expectf(tst, b == ln1.byte_start, "hit maps to second row start byte: %d vs %d", b, ln1.byte_start)
			_, inside_outside := text_hit_prev(&ctx, pidx, Px(pr.x + 1), Px(y1))
			testing.expectf(tst, !inside_outside, "left of End-aligned line is outside glyph extents")
			_, inside_above := text_hit_prev(&ctx, pidx, Px(tx1 + 0.1), Px(block_y - 2))
			testing.expectf(tst, !inside_above, "above centered block is outside")
		}
	}
	_ = end_frame(&ctx)
}

@(test)
test_text_options_hinting_sparse_style_and_ellipsis :: proc(tst: ^testing.T) {
	ctx := new_test_context()
	defer destroy_context(&ctx)
	cache, face := t.for_tests(context.allocator)
	defer t.deinit(&cache)
	ctx.text_cache = &cache
	ctx.default_font = face

	text := "counter Increment 0123"
	sel := pack_srgb8(7, 8, 9, 255)
	KDef :: u64(0x7C0001)
	KOff :: u64(0x7C0002)
	KOn :: u64(0x7C0003)
	KStyled :: u64(0x7C0004)
	KChild :: u64(0x7C0005)

	begin_frame(&ctx, {700, 500}, 1, 0)
	column(&ctx, Options{width = sizing_fixed(700), height = sizing_fixed(500)})
	label(&ctx, text, Options{
		key = KDef, font = face, font_size = 34, width = sizing_fixed(500), height = sizing_fixed(50),
		wrap = .None, sel_color = sel,
	})
	text_set_selection(&ctx, KDef, 0, i32(len(text)))
	label(&ctx, text, Options{
		key = KOff, font = face, font_size = 34, width = sizing_fixed(500), height = sizing_fixed(50),
		wrap = .None, sel_color = sel, hinting = .Off,
	})
	text_set_selection(&ctx, KOff, 0, i32(len(text)))
	label(&ctx, text, Options{
		key = KOn, font = face, font_size = 34, width = sizing_fixed(500), height = sizing_fixed(50),
		wrap = .None, sel_color = sel, hinting = .On,
	})
	text_set_selection(&ctx, KOn, 0, i32(len(text)))
	label(&ctx, "styled", Options{
		key = KStyled, font = face, font_size = 16, width = sizing_fixed(200), height = sizing_fixed(40),
		wrap = .None, letter_spacing = 1.5, line_height = 24,
		text_align = Align2{x = .End, y = .Center}, hinting = .Off,
	})
	column(&ctx, Options{
		width = sizing_fixed(300), height = sizing_fit(),
		letter_spacing = 3, line_height = 30, text_align = Align2{x = .Center, y = .Center}, hinting = .Off,
	})
	label(&ctx, "child", Options{key = KChild, font = face, font_size = 16, width = sizing_fixed(200), height = sizing_fit(), wrap = .None})
	end(&ctx)
	end(&ctx)
	testing.expect(tst, end_frame(&ctx) == .None)

	tt := cur_tree(&ctx)
	te_def, ok_def := typo_te(&ctx, KDef)
	te_off, ok_off := typo_te(&ctx, KOff)
	te_on, ok_on := typo_te(&ctx, KOn)
	te_styled, ok_styled := typo_te(&ctx, KStyled)
	te_child, ok_child := typo_te(&ctx, KChild)
	testing.expect(tst, ok_def && ok_off && ok_on && ok_styled && ok_child)
	if ok_def && ok_off && ok_on && ok_styled && ok_child {
		testing.expect(tst, te_def.style_idx == -1, "default label keeps no style record")
		testing.expect(tst, te_child.style_idx == -1, "new style fields do not inherit through containers")
		testing.expectf(tst, len(tt.text_styles) == 3, "sparse styles only for Off/On/Styled: %d", len(tt.text_styles))
		if te_off.style_idx >= 0 && te_on.style_idx >= 0 && te_styled.style_idx >= 0 {
			st_off := tt.text_styles[te_off.style_idx]
			st_on := tt.text_styles[te_on.style_idx]
			st_st := tt.text_styles[te_styled.style_idx]
			testing.expect(tst, st_off.hinting == .Off && st_on.hinting == .On, "hinting mode stored")
			testing.expect(tst, st_st.line_height == 24 && st_st.letter_spacing == 1.5, "style spacing/line height stored")
			testing.expect(tst, st_st.text_align == Align2{x = .End, y = .Center}, "style alignment stored")
			testing.expect(tst, st_st.hinting == .Off, "style hinting stored")
		}
	}
	testing.expect(tst, size_of(Text_Style) == 16, "Text_Style stays 16 bytes")

	def_rect := tt.rects[find_node_index(&ctx, KDef)]
	off_rect := tt.rects[find_node_index(&ctx, KOff)]
	on_rect := tt.rects[find_node_index(&ctx, KOn)]
	bd, okd := typo_find_band_at_y(&ctx, f32(def_rect.y))
	bo, oko := typo_find_band_at_y(&ctx, f32(off_rect.y))
	bn, okn := typo_find_band_at_y(&ctx, f32(on_rect.y))
	testing.expect(tst, okd && oko && okn)
	if okd && oko && okn {
		testing.expectf(tst, typo_abs(bn[2] - bd[2]) < 0.01, "Default and On both hint: %.3f vs %.3f", bn[2], bd[2])
		testing.expectf(tst, typo_abs(bo[2] - bd[2]) > 0.5, "Off shapes unhinted: %.3f vs %.3f", bo[2], bd[2])
	}
	hinted_n, unhinted_n := 0, 0
	for ge in cache.glyphs {
		if ge.hinted { hinted_n += 1 } else { unhinted_n += 1 }
	}
	testing.expectf(tst, hinted_n > 0 && unhinted_n > 0, "hinted/unhinted raster caches separate (hinted %d, unhinted %d)", hinted_n, unhinted_n)

	// Ellipsis trailer uses the box's letter spacing and hinting mode.
	KEll :: u64(0x7C0006)
	begin_frame(&ctx, {400, 100}, 1, 0)
	label(&ctx, "hello world", Options{
		key = KEll, font = face, font_size = 16, width = sizing_fixed(60), height = sizing_fixed(30),
		wrap = .None, ellipsize = true, letter_spacing = 2, hinting = .Off,
	})
	testing.expect(tst, end_frame(&ctx) == .None)
	ell := t.shape_run_params(&cache, "…", face, 16, t.shape_params(2, false))
	testing.expect(tst, len(ell.glyphs) > 0)
	if len(ell.glyphs) > 0 {
		ell_gid := ell.glyphs[0].glyph_index
		matches := 0
		for g in ctx.cmds.glyphs {
			if g.glyph_index == ell_gid {
				matches += 1
				testing.expectf(tst, typo_abs(g.advance - ell.glyphs[0].advance) < 0.001,
					"ellipsis advance carries spacing: %.3f vs %.3f", g.advance, ell.glyphs[0].advance)
			}
		}
		testing.expectf(tst, matches == 1, "one spaced ellipsis glyph, got %d", matches)
	}
}

@(test)
test_styled_text_steady_zero_alloc :: proc(tst: ^testing.T) {
	cache, face := t.for_tests(context.allocator)
	defer t.deinit(&cache)
	ctx := new_test_context()
	defer destroy_context(&ctx)
	ctx.text_cache = &cache
	build :: proc(ctx: ^Context, face: t.Font_Id) {
		begin_frame(ctx, {480, 320}, 1, 0)
		row(ctx, Options{width = sizing_fixed(480), height = sizing_fixed(320)})
		label(ctx, "styled steady state", Options{
			key = u64(0xAAA0F001), font = face, font_size = 16,
			width = sizing_fixed(220), height = sizing_fit(), wrap = .Word,
			letter_spacing = 0.5, line_height = 20,
			text_align = Align2{x = .Center, y = .Center}, hinting = .Off,
		})
		end(ctx)
		_ = end_frame(ctx)
	}
	for _ in 0..<4 { build(&ctx, face) }
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	old := context.allocator
	context.allocator = mem.tracking_allocator(&track)
	build(&ctx, face)
	context.allocator = old
	testing.expectf(tst, track.total_allocation_count == 0, "styled text steady allocs %d", track.total_allocation_count)
}
