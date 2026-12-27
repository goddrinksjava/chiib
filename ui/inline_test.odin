package ui

import "core:testing"
import t "chiib:text"

inline_test_ctx :: proc(tst: ^testing.T) -> (Context, ^t.Cache, t.Font_Id) {
	ctx := new_test_context()
	c, face := t.for_tests(context.allocator)
	cache := new(t.Cache)
	cache^ = c
	ctx.text_cache = cache
	ctx.default_font = face
	return ctx, cache, face
}

inline_test_destroy :: proc(ctx: ^Context, cache: ^t.Cache) {
	t.deinit(cache)
	free(cache)
	destroy_context(ctx)
}

@(test)
test_inline_layout_text_atom_fragments :: proc(tst: ^testing.T) {
	ctx, cache, face := inline_test_ctx(tst)
	defer inline_test_destroy(&ctx, cache)
	K_PARA :: u64(0x1A0001)
	K_A :: u64(0x1A0002)
	K_BOX :: u64(0x1A0003)
	K_B :: u64(0x1A0004)
	build :: proc(ctx: ^Context, face: t.Font_Id) {
		begin_frame(ctx, {300, 200}, 1, 0)
		if inline_scope(ctx, Options{key = K_PARA, width = sizing_fixed(180), height = sizing_fit(), wrap = .Word, font = face, font_size = 16}) {
			label(ctx, "alpha beta gamma ", Options{key = K_A})
			box(ctx, Options{key = K_BOX, width = sizing_fixed(24), height = sizing_fixed(24), bg = rgb(200, 50, 50)})
			label(ctx, " delta", Options{key = K_B})
		}
		_ = end_frame(ctx)
	}
	build(&ctx, face)
	build(&ctx, face)
	pi := find_node_index(&ctx, K_PARA)
	ai := find_node_index(&ctx, K_A)
	bi := find_node_index(&ctx, K_B)
	xi := find_node_index(&ctx, K_BOX)
	testing.expect(tst, pi >= 0 && ai >= 0 && bi >= 0 && xi >= 0)
	tt := cur_tree(&ctx)
	pr := tt.rects[pi]
	xfrags := inline_frags_of(tt, xi)
	testing.expect(tst, len(xfrags) == 0, "atomic box has no fragment record")
	xr := tt.rects[xi]
	testing.expect(tst, xr.x >= pr.x && xr.y >= pr.y && xr.x + xr.w <= pr.x + pr.w + 0.1 && xr.y + xr.h <= pr.y + pr.h + 0.1, "atomic box placed inside paragraph")
	af := inline_frags_of(tt, ai)
	bf := inline_frags_of(tt, bi)
	testing.expect(tst, len(af) + len(bf) >= 2, "text runs emitted fragments")
	testing.expect(tst, tt.rects[ai].w > 0 && tt.rects[bi].w > 0, "fragmented nodes have bounding rects")
	testing.expect(tst, tt.rects[pi].h >= 24, "line height grows for the 24px atom")
}

@(test)
test_inline_link_hit_focus_semantics :: proc(tst: ^testing.T) {
	ctx, cache, face := inline_test_ctx(tst)
	defer inline_test_destroy(&ctx, cache)
	K_PARA :: u64(0x1B0001)
	K_PRE :: u64(0x1B0002)
	K_LINK :: u64(0x1B0003)
	K_POST :: u64(0x1B0004)
	build :: proc(ctx: ^Context, face: t.Font_Id) -> Signal {
		begin_frame(ctx, {300, 160}, 1, 0)
		if inline_scope(ctx, Options{key = K_PARA, width = sizing_fixed(160), height = sizing_fit(), wrap = .Word, font = face, font_size = 16}) {
			label(ctx, "see ", Options{key = K_PRE})
			label(ctx, "the wrapped link", Options{key = K_LINK, clickable = true, focusable = true, underline = true, sem = Sem_Opts{role = .Link, label = "link"}})
			label(ctx, " now", Options{key = K_POST})
		}
		sig := signal(ctx, K_LINK)
		_ = end_frame(ctx)
		return sig
	}
	_ = build(&ctx, face)
	_ = build(&ctx, face)
	li := find_node_index(&ctx, K_LINK)
	testing.expect(tst, li >= 0)
	frags := inline_frags_of(cur_tree(&ctx), li)
	testing.expect(tst, len(frags) >= 1, "link has fragments")
	if len(frags) == 0 { return }
	r := frags[0].rect
	cx := r.x + r.w * 0.5
	cy := r.y + r.h * 0.5
	push_event(&ctx, Event{kind = .Move, pos = Vec2{cx, cy}})
	sig := build(&ctx, face)
	testing.expect(tst, sig.hovering, "pointer over link fragment hovers")
	push_event(&ctx, Event{kind = .Press, pos = Vec2{cx, cy}, button = .Left})
	sig = build(&ctx, face)
	push_event(&ctx, Event{kind = .Release, pos = Vec2{cx, cy}, button = .Left})
	sig = build(&ctx, face)
	testing.expect(tst, sig.left_clicked, "click on link fragment claims link")
	testing.expect(tst, ctx.focus_id == K_LINK, "click focuses the link node")
	// text helpers use the same fragments.
	li = find_node_index(&ctx, K_LINK)
	sr := text_span_rects(&ctx, li, 0, 3, frame_allocator(&ctx))
	testing.expect(tst, len(sr) >= 1, "text_span_rects returns inline fragment rects")
	_, hit_ok := text_hit(&ctx, li, cx, cy)
	testing.expect(tst, hit_ok, "text_hit maps inline fragments")
	// semantics: one Link entry with fragment rects
	_ = build(&ctx, face)
	entries := sem_entries(&ctx)
	found := false
	for e in entries {
		if e.key == K_LINK {
			found = true
			testing.expect(tst, e.role == .Link, "link semantic role")
			rs := sem_rects(&ctx, e)
			testing.expect(tst, len(rs) >= 1, "semantic entry carries fragment rects")
		}
	}
	testing.expect(tst, found, "link semantic entry emitted")
}

@(test)
test_inline_selection_copy_skips_atomic_box_and_joins_runs :: proc(tst: ^testing.T) {
	ctx, cache, face := inline_test_ctx(tst)
	defer inline_test_destroy(&ctx, cache)
	K_PARA :: u64(0x1C0001)
	K_AREA :: u64(0x1C0002)
	K_A :: u64(0x1C0003)
	K_B :: u64(0x1C0004)
	K_CHIP :: u64(0x1C0005)
	K_CHIP_LABEL :: u64(0x1C0006)
	K_C :: u64(0x1C0007)
	build :: proc(ctx: ^Context, face: t.Font_Id) {
		begin_frame(ctx, {320, 160}, 1, 0)
		if selection_area_scope(ctx, Options{key = K_AREA, width = sizing_fixed(300), height = sizing_fit()}) {
			if inline_scope(ctx, Options{key = K_PARA, width = sizing_fixed(280), height = sizing_fit(), wrap = .None, font = face, font_size = 16}) {
				label(ctx, "Hello ", Options{key = K_A})
				label(ctx, "world", Options{key = K_B})
				if row_scope(ctx, Options{key = K_CHIP, width = sizing_fixed(40), height = sizing_fixed(20), bg = rgb(80, 90, 120)}) {
					label(ctx, "SKIP", Options{key = K_CHIP_LABEL})
				}
				label(ctx, "!", Options{key = K_C})
			}
		}
		area_select(ctx, K_AREA, Text_Pt{key = K_A, byte = 0}, Text_Pt{key = K_C, byte = 1})
		_ = end_frame(ctx)
	}
	build(&ctx, face)
	build(&ctx, face)
	sel, has := selection_text(&ctx)
	testing.expectf(tst, has && sel == "Hello world!", "selection copy joins inline runs with empty separators and skips atoms: %q has=%v", sel, has)
}

@(test)
test_inline_nested_group_and_box_container :: proc(tst: ^testing.T) {
	ctx, cache, face := inline_test_ctx(tst)
	defer inline_test_destroy(&ctx, cache)
	K_PARA :: u64(0x1D0001)
	K_GROUP :: u64(0x1D0002)
	K_GT :: u64(0x1D0003)
	K_ICON :: u64(0x1D0004)
	K_CHIP :: u64(0x1D0005)
	K_CHIP_TXT :: u64(0x1D0006)
	K_POST :: u64(0x1D0007)
	build :: proc(ctx: ^Context, face: t.Font_Id) -> Signal {
		begin_frame(ctx, {360, 180}, 1, 0)
		if inline_scope(ctx, Options{key = K_PARA, width = sizing_fixed(320), height = sizing_fit(), wrap = .Word, font = face, font_size = 16}) {
			label(ctx, "Before ", Options{})
			if inline_scope(ctx, Options{key = K_GROUP, clickable = true, focusable = true, sem = Sem_Opts{role = .Link, label = "docs"}}) {
				label(ctx, "Docs ", Options{key = K_GT})
				box(ctx, Options{key = K_ICON, width = sizing_fixed(14), height = sizing_fixed(14), bg = rgb(80, 180, 90)})
			}
			if row_scope(ctx, Options{key = K_CHIP, width = sizing_fixed(90), height = sizing_fixed(26), bg = rgb(60, 80, 140), pad = pad_xy(6, 3), cross = .Center}) {
				label(ctx, "Chip", Options{key = K_CHIP_TXT})
			}
			label(ctx, " after", Options{key = K_POST})
		}
		sig := signal(ctx, K_GROUP)
		_ = end_frame(ctx)
		return sig
	}
	_ = build(&ctx, face)
	_ = build(&ctx, face)
	tt := cur_tree(&ctx)
	gi := find_node_index(&ctx, K_GROUP)
	ii := find_node_index(&ctx, K_ICON)
	ci := find_node_index(&ctx, K_CHIP)
	cti := find_node_index(&ctx, K_CHIP_TXT)
	testing.expect(tst, gi >= 0 && ii >= 0 && ci >= 0 && cti >= 0)
	gf := inline_frags_of(tt, gi)
	testing.expect(tst, len(gf) >= 1, "nested inline group has fragments")
	testing.expect(tst, len(inline_frags_of(tt, ci)) == 0, "box container is atomic")
	cr := tt.rects[ci]
	ctr := tt.rects[cti]
	testing.expect(tst, ctr.x >= cr.x && ctr.y >= cr.y && ctr.x + ctr.w <= cr.x + cr.w + 0.1, "box container lays out its children")
	if len(gf) > 0 {
		ir := tt.rects[ii]
		g0 := gf[0].rect
		testing.expect(tst, ir.x + ir.w <= g0.x + g0.w + 0.1 && ir.y >= g0.y && ir.y + ir.h <= g0.y + g0.h + 0.1, "group fragment covers its icon")
		cx := g0.x + g0.w * 0.5
		cy := g0.y + g0.h * 0.5
		push_event(&ctx, Event{kind = .Move, pos = Vec2{cx, cy}})
		sig := build(&ctx, face)
		testing.expect(tst, sig.hovering, "group fragment hover works")
	}
}

@(test)
test_inline_underline_style_and_span_walk :: proc(tst: ^testing.T) {
	ctx, cache, face := inline_test_ctx(tst)
	defer inline_test_destroy(&ctx, cache)
	K_PARA :: u64(0x1E0001)
	K_A :: u64(0x1E0002)
	K_RICH :: u64(0x1E0003)
	rt: Rich_Text
	rich_text_init(&rt)
	defer rich_text_destroy(&rt)
	rich_text_add(&rt, "plain ")
	rich_text_add(&rt, "under", Span_Style{underline = true})
	begin_frame(&ctx, {320, 120}, 1, 0)
	if inline_scope(&ctx, Options{key = K_PARA, width = sizing_fixed(280), height = sizing_fit(), wrap = .None, font = face, font_size = 16}) {
		label(&ctx, "box under", Options{key = K_A, underline = true})
		label_rich(&ctx, &rt, Options{key = K_RICH})
	}
	testing.expect(tst, end_frame(&ctx) == .None)
	tt := cur_tree(&ctx)
	ai := find_node_index(&ctx, K_A)
	ri := find_node_index(&ctx, K_RICH)
	testing.expect(tst, ai >= 0 && ri >= 0)
	if ai >= 0 {
		te := text_extra_of(&ctx, ai)
		testing.expect(tst, te != nil && text_style_of(tt, te).underline, "box underline stored in Text_Style")
	}
	if ri >= 0 {
		te := text_extra_of(&ctx, ri)
		testing.expect(tst, te != nil && te.spans_cnt == 1 && tt.text_spans[te.spans_idx].underline, "span underline stored in Text_Span")
	}
	testing.expect(tst, len(ctx.cmds.rects) >= 2, "walk emitted underline rects")
}

@(test)
test_inline_vertical_align_option_b :: proc(tst: ^testing.T) {
	ctx, cache, face := inline_test_ctx(tst)
	defer inline_test_destroy(&ctx, cache)
	K_PARA :: u64(0x1F0001)
	K_TXT :: u64(0x1F0002)
	K_BASE :: u64(0x1F0003)
	K_TTOP :: u64(0x1F0004)
	K_TBOT :: u64(0x1F0005)
	K_TCEN :: u64(0x1F0006)
	K_LTOP :: u64(0x1F0007)
	K_LCEN :: u64(0x1F0008)
	K_LBOT :: u64(0x1F0009)
	begin_frame(&ctx, {600, 160}, 1, 0)
	if inline_scope(&ctx, Options{key = K_PARA, width = sizing_fixed(560), height = sizing_fit(), wrap = .None, font = face, font_size = 16}) {
		label(&ctx, "Ag", Options{key = K_TXT})
		box(&ctx, Options{key = K_BASE, width = sizing_fixed(10), height = sizing_fixed(24), inline_align = .Baseline})
		box(&ctx, Options{key = K_TTOP, width = sizing_fixed(10), height = sizing_fixed(24), inline_align = .Text_Top})
		box(&ctx, Options{key = K_TBOT, width = sizing_fixed(10), height = sizing_fixed(24), inline_align = .Text_Bottom})
		box(&ctx, Options{key = K_TCEN, width = sizing_fixed(10), height = sizing_fixed(24), inline_align = .Text_Center})
		box(&ctx, Options{key = K_LTOP, width = sizing_fixed(10), height = sizing_fixed(32), inline_align = .Line_Top})
		box(&ctx, Options{key = K_LCEN, width = sizing_fixed(10), height = sizing_fixed(32), inline_align = .Line_Center})
		box(&ctx, Options{key = K_LBOT, width = sizing_fixed(10), height = sizing_fixed(32), inline_align = .Line_Bottom})
	}
	testing.expect(tst, end_frame(&ctx) == .None)
	tt := cur_tree(&ctx)
	ti := find_node_index(&ctx, K_TXT)
	frags := inline_frags_of(tt, ti)
	if !testing.expect(tst, len(frags) == 1) { return }
	tf := frags[0]
	line_top := f32(tf.rect.y)
	line_h := f32(tf.rect.h)
	baseline := line_top + f32(tf.baseline)
	mets := face_metrics(&ctx, face, 16)
	lh := mets.ascent + mets.descent + mets.line_gap
	a_text := lh * 0.5 + (mets.ascent - mets.descent) * 0.5
	d_text := lh - a_text
	testing.expect(tst, a_text > 0 && d_text > 0)
	_ = find_node_index
	// helper lookup by key from the tree directly
	box_rect :: proc(tt: ^Frame_Tree, key: u64) -> Rect {
		for i in 0..<len(tt.nodes) { if tt.nodes[i].key == key { return tt.rects[i] } }
		return {}
	}
	br := box_rect(tt, K_BASE)
	testing.expectf(tst, ui_text_abs(f32(br.y + br.h) - baseline) < 0.05, "Baseline bottom %.2f vs %.2f", f32(br.y + br.h), baseline)
	tr := box_rect(tt, K_TTOP)
	testing.expectf(tst, ui_text_abs(f32(tr.y) - (baseline - a_text)) < 0.05, "Text_Top top %.2f vs %.2f", f32(tr.y), baseline - a_text)
	btr := box_rect(tt, K_TBOT)
	testing.expectf(tst, ui_text_abs(f32(btr.y + btr.h) - (baseline + d_text)) < 0.05, "Text_Bottom bottom")
	ctr := box_rect(tt, K_TCEN)
	testing.expectf(tst, ui_text_abs((f32(ctr.y) + f32(ctr.y + ctr.h)) * 0.5 - (baseline + (d_text - a_text) * 0.5)) < 0.05, "Text_Center center")
	lt := box_rect(tt, K_LTOP)
	testing.expectf(tst, ui_text_abs(f32(lt.y) - line_top) < 0.05, "Line_Top top")
	lc := box_rect(tt, K_LCEN)
	testing.expectf(tst, ui_text_abs((f32(lc.y) + f32(lc.y + lc.h)) * 0.5 - (line_top + line_h * 0.5)) < 0.05, "Line_Center center")
	lb := box_rect(tt, K_LBOT)
	testing.expectf(tst, ui_text_abs(f32(lb.y + lb.h) - (line_top + line_h)) < 0.05, "Line_Bottom bottom")
}

@(test)
test_inline_ellipsis_and_hidden_overflow :: proc(tst: ^testing.T) {
	ctx, cache, face := inline_test_ctx(tst)
	defer inline_test_destroy(&ctx, cache)
	K_PARA :: u64(0x200001)
	K_TEXT :: u64(0x200002)
	K_BOX :: u64(0x200003)
	K_TAIL :: u64(0x200004)
	K_PARA2 :: u64(0x200005)
	K_LONG :: u64(0x200006)
	build :: proc(ctx: ^Context, face: t.Font_Id) {
		begin_frame(ctx, {300, 200}, 1, 0)
		if column_scope(ctx, Options{width = sizing_fixed(280), height = sizing_fit()}) {
			if inline_scope(ctx, Options{key = K_PARA, width = sizing_fixed(60), height = sizing_fit(), wrap = .Word, font = face, font_size = 16, max_lines = 1, ellipsize = true}) {
				label(ctx, "Hi", Options{key = K_TEXT})
				box(ctx, Options{key = K_BOX, width = sizing_fixed(40), height = sizing_fixed(16), bg = rgb(200, 80, 80)})
				label(ctx, " tail", Options{key = K_TAIL})
			}
			if inline_scope(ctx, Options{key = K_PARA2, width = sizing_fixed(90), height = sizing_fit(), wrap = .Word, font = face, font_size = 16, max_lines = 1, ellipsize = true}) {
				label(ctx, "alpha beta gamma delta", Options{key = K_LONG})
			}
		}
		_ = end_frame(ctx)
	}
	build(&ctx, face)
	build(&ctx, face)
	tt := cur_tree(&ctx)
	// Atom was on the kept line, then dropped to make room for the ellipsis.
	bi := find_node_index(&ctx, K_BOX)
	tail_i := find_node_index(&ctx, K_TAIL)
	testing.expect(tst, bi >= 0 && tail_i >= 0)
	testing.expect(tst, node_flag(&tt.nodes[bi], .Hidden), "dropped atom hidden")
	testing.expect(tst, node_flag(&tt.nodes[tail_i], .Hidden), "overflow text run hidden")
	pi := find_node_index(&ctx, K_PARA)
	testing.expect(tst, len(tt.inline_ellipses) == 2, "one ellipsis per truncated inline container")
	found_ell := false
	for e in tt.inline_ellipses {
		if e.node == pi && e.width > 0 { found_ell = true }
	}
	testing.expect(tst, found_ell, "ellipsis belongs to truncated inline container")
	testing.expect(tst, f32(tt.rects[pi].h) < 40, "truncated container is one line tall")
	// Fully truncated text run and dropped atom are not hit-testable or semantic.
	testing.expect(tst, !point_hits_prev_node(&ctx, tt, bi, Vec2{tt.rects[bi].x + 1, tt.rects[bi].y + 1}))
	// Partial truncation of one long text run clamps visible selection bytes.
	li := find_node_index(&ctx, K_LONG)
	lf := inline_frags_of(tt, li)
	if testing.expect(tst, len(lf) >= 1) {
		full := extra_text(tt, text_extra_of(&ctx, li))
		vis := inline_node_visible_text_len(&ctx, tt, li, i32(len(full)))
		testing.expect(tst, vis > 0 && vis < i32(len(full)), "truncated text run exposes only visible bytes")
		testing.expect(tst, lf[len(lf)-1].byte_end == vis, "fragment end matches visible byte clamp")
	}
}

@(test)
test_inline_max_lines_without_ellipsis_hides_overflow :: proc(tst: ^testing.T) {
	ctx, cache, face := inline_test_ctx(tst)
	defer inline_test_destroy(&ctx, cache)
	K_ROOT :: u64(0x210001)
	K_HARD :: u64(0x210002)
	K_HIDDEN :: u64(0x210003)
	K_ATOMS :: u64(0x210004)
	K_A1 :: u64(0x210005)
	K_A2 :: u64(0x210006)
	build :: proc(ctx: ^Context, face: t.Font_Id) {
		begin_frame(ctx, {200, 160}, 1, 0)
		if column_scope(ctx, Options{key = K_ROOT, width = sizing_fixed(180), height = sizing_fit()}) {
			if inline_scope(ctx, Options{width = sizing_fixed(160), height = sizing_fit(), wrap = .Word, font = face, font_size = 16, max_lines = 1}) {
				label(ctx, "line one\n", Options{key = K_HARD})
				label(ctx, "line two", Options{key = K_HIDDEN, clickable = true, focusable = true, sem = Sem_Opts{role = .Link, label = "hidden link"}})
			}
			if inline_scope(ctx, Options{key = K_ATOMS, width = sizing_fixed(40), height = sizing_fit(), wrap = .Word, font = face, font_size = 16, max_lines = 1, ellipsize = true}) {
				box(ctx, Options{key = K_A1, width = sizing_fixed(30), height = sizing_fixed(16)})
				box(ctx, Options{key = K_A2, width = sizing_fixed(30), height = sizing_fixed(16)})
			}
		}
		_ = end_frame(ctx)
	}
	build(&ctx, face)
	build(&ctx, face)
	tt := cur_tree(&ctx)
	hi := find_node_index(&ctx, K_HIDDEN)
	a2i := find_node_index(&ctx, K_A2)
	testing.expect(tst, node_flag(&tt.nodes[hi], .Hidden), "hard-break overflow hidden")
	testing.expect(tst, node_flag(&tt.nodes[a2i], .Hidden), "second atom hidden")
	testing.expect(tst, len(tt.inline_ellipses) == 0, "no ellipsis without text or without ellipsize")
	testing.expect(tst, !point_hits_prev_node(&ctx, tt, hi, Vec2{tt.rects[hi].x, tt.rects[hi].y}))
	// Hidden focusable link is not a tab stop or semantic node.
	focus_keys := tab_target(&ctx, 1)
	testing.expect(tst, focus_keys != K_HIDDEN)
	entries := sem_entries(&ctx)
	for e in entries { testing.expect(tst, e.key != K_HIDDEN, "hidden link has no semantic entry") }
}

@(test)
test_truncated_inline_and_block_copy_find_full_text :: proc(tst: ^testing.T) {
	ctx, cache, face := inline_test_ctx(tst)
	defer inline_test_destroy(&ctx, cache)
	K_ROOT :: u64(0x220001)
	K_AREA_I :: u64(0x220002)
	K_PARA :: u64(0x220003)
	K_A :: u64(0x220004)
	K_B :: u64(0x220005)
	K_AREA_B :: u64(0x220006)
	K_BLOCK :: u64(0x220007)
	build :: proc(ctx: ^Context, face: t.Font_Id, which: u64) {
		begin_frame(ctx, {300, 200}, 1, 0)
		if column_scope(ctx, Options{key = K_ROOT, width = sizing_fixed(280), height = sizing_fit()}) {
			if selection_area_scope(ctx, Options{key = K_AREA_I, width = sizing_fixed(260), height = sizing_fit()}) {
				if inline_scope(ctx, Options{key = K_PARA, width = sizing_fixed(40), height = sizing_fit(), wrap = .Word, font = face, font_size = 16, max_lines = 1, ellipsize = true}) {
					label(ctx, "Hi ", Options{key = K_A})
					label(ctx, "hidden tail", Options{key = K_B})
				}
			}
			if selection_area_scope(ctx, Options{key = K_AREA_B, width = sizing_fixed(260), height = sizing_fit()}) {
				label(ctx, "alpha beta gamma", Options{
					key = K_BLOCK, width = sizing_fixed(40), height = sizing_fit(), wrap = .Word,
					font = face, font_size = 16, max_lines = 1, ellipsize = true,
				})
			}
		}
		if which != 0 { select_all(ctx, which) }
		_ = end_frame(ctx)
	}
	build(&ctx, face, K_AREA_I)
	build(&ctx, face, K_AREA_I)
	tt := cur_tree(&ctx)
	bi := find_node_index(&ctx, K_B)
	testing.expect(tst, node_flag(&tt.nodes[bi], .Hidden), "tail hidden from paint/hit")
	sel, has := selection_text(&ctx)
	testing.expectf(tst, has && sel == "Hi hidden tail", "select-all copies full truncated inline text: %q has=%v", sel, has)
	matches := make([dynamic]Find_Match, 0, 2, context.allocator)
	defer delete(matches)
	find_in_area(&ctx, K_AREA_I, "hidden", &matches, context.allocator)
	testing.expect(tst, len(matches) == 1 && matches[0].start.src == K_B && matches[0].start.byte == 0, "find_in_area searches hidden inline tail")

	// Block label with ellipsis must behave the same way.
	build(&ctx, face, K_AREA_B)
	sel, has = selection_text(&ctx)
	testing.expectf(tst, has && sel == "alpha beta gamma", "select-all copies full block ellipsis text: %q", sel)
	clear(&matches)
	find_in_area(&ctx, K_AREA_B, "gamma", &matches, context.allocator)
	testing.expect(tst, len(matches) == 1 && matches[0].start.src == K_BLOCK && matches[0].start.byte == 11, "find_in_area searches block ellipsized tail")
}

@(test)
test_drag_selection_to_ellipsis_copies_full_inline_text :: proc(tst: ^testing.T) {
	ctx, cache, face := inline_test_ctx(tst)
	defer inline_test_destroy(&ctx, cache)
	K_ROOT :: u64(0x230001)
	K_AREA :: u64(0x230002)
	K_PARA :: u64(0x230003)
	K_A :: u64(0x230004)
	K_B :: u64(0x230005)
	K_AREA2 :: u64(0x230006)
	K_PARA2 :: u64(0x230007)
	K_LONG :: u64(0x230008)
	build :: proc(ctx: ^Context, face: t.Font_Id) {
		begin_frame(ctx, {320, 220}, 1, 0)
		if column_scope(ctx, Options{key = K_ROOT, width = sizing_fixed(300), height = sizing_fit()}) {
			if selection_area_scope(ctx, Options{key = K_AREA, width = sizing_fixed(280), height = sizing_fit()}) {
				if inline_scope(ctx, Options{key = K_PARA, width = sizing_fixed(40), height = sizing_fit(), wrap = .Word, font = face, font_size = 16, max_lines = 1, ellipsize = true}) {
					label(ctx, "Hi ", Options{key = K_A})
					label(ctx, "hidden tail", Options{key = K_B})
				}
			}
			if selection_area_scope(ctx, Options{key = K_AREA2, width = sizing_fixed(280), height = sizing_fit()}) {
				if inline_scope(ctx, Options{key = K_PARA2, width = sizing_fixed(60), height = sizing_fit(), wrap = .Word, font = face, font_size = 16, max_lines = 1, ellipsize = true}) {
					label(ctx, "alpha beta gamma delta", Options{key = K_LONG})
				}
			}
		}
		_ = end_frame(ctx)
	}
	build(&ctx, face)
	build(&ctx, face)
	tt := cur_tree(&ctx)
	// Forward drag from the visible text onto the ellipsis.
	ai := find_node_index(&ctx, K_A)
	ar := tt.rects[ai]
	pi := find_node_index(&ctx, K_PARA)
	testing.expect(tst, len(tt.inline_ellipses) == 2 && pi >= 0)
	var_rect := Rect{}
	for e in tt.inline_ellipses {
		if e.node == pi { var_rect = e.rect }
	}
	testing.expect(tst, var_rect.w > 0)
	push_event(&ctx, Event{kind = .Move, pos = Vec2{ar.x + 2, ar.y + ar.h * 0.5}})
	push_event(&ctx, Event{kind = .Press, pos = Vec2{ar.x + 2, ar.y + ar.h * 0.5}, button = .Left})
	build(&ctx, face)
	push_event(&ctx, Event{kind = .Move, pos = Vec2{var_rect.x + var_rect.w * 0.5, var_rect.y + var_rect.h * 0.5}})
	build(&ctx, face)
	push_event(&ctx, Event{kind = .Release, pos = Vec2{var_rect.x + var_rect.w * 0.5, var_rect.y + var_rect.h * 0.5}, button = .Left})
	build(&ctx, face)
	sel, has := selection_text(&ctx)
	testing.expectf(tst, has && sel == "Hi hidden tail", "drag to ellipsis copies full inline text: %q has=%v", sel, has)

	// Partial single-run truncation: drag from start to ellipsis copies full run.
	li := find_node_index(&ctx, K_LONG)
	lr := tt.rects[li]
	pi2 := find_node_index(&ctx, K_PARA2)
	e2 := Rect{}
	for e in tt.inline_ellipses { if e.node == pi2 { e2 = e.rect } }
	testing.expect(tst, e2.w > 0)
	push_event(&ctx, Event{kind = .Move, pos = Vec2{lr.x + 1, lr.y + lr.h * 0.5}})
	push_event(&ctx, Event{kind = .Press, pos = Vec2{lr.x + 1, lr.y + lr.h * 0.5}, button = .Left})
	build(&ctx, face)
	push_event(&ctx, Event{kind = .Move, pos = Vec2{e2.x + e2.w * 0.5, e2.y + e2.h * 0.5}})
	build(&ctx, face)
	push_event(&ctx, Event{kind = .Release, pos = Vec2{e2.x + e2.w * 0.5, e2.y + e2.h * 0.5}, button = .Left})
	build(&ctx, face)
	sel, has = selection_text(&ctx)
	testing.expectf(tst, has && sel == "alpha beta gamma delta", "drag on partially truncated run copies full text: %q", sel)
	// Reverse drag: press on ellipsis, drag back onto visible text.
	push_event(&ctx, Event{kind = .Move, pos = Vec2{var_rect.x + var_rect.w * 0.5, var_rect.y + var_rect.h * 0.5}})
	push_event(&ctx, Event{kind = .Press, pos = Vec2{var_rect.x + var_rect.w * 0.5, var_rect.y + var_rect.h * 0.5}, button = .Left})
	build(&ctx, face)
	push_event(&ctx, Event{kind = .Move, pos = Vec2{ar.x + 2, ar.y + ar.h * 0.5}})
	build(&ctx, face)
	push_event(&ctx, Event{kind = .Release, pos = Vec2{ar.x + 2, ar.y + ar.h * 0.5}, button = .Left})
	build(&ctx, face)
	sel, has = selection_text(&ctx)
	testing.expectf(tst, has && sel == "Hi hidden tail", "reverse drag from ellipsis copies full inline text: %q", sel)

}

@(test)
test_inline_fit_includes_padding :: proc(tst: ^testing.T) {
	ctx, cache, face := inline_test_ctx(tst)
	defer inline_test_destroy(&ctx, cache)
	K_PARA :: u64(0x240001)
	K_TXT :: u64(0x240002)
	begin_frame(&ctx, {400, 200}, 1, 0)
	if inline_scope(&ctx, Options{
		key = K_PARA, width = sizing_fit(), height = sizing_fit(),
		pad = pad_xy(14, 10), wrap = .None, font = face, font_size = 16,
	}) {
		label(&ctx, "Padded inline", Options{key = K_TXT})
	}
	testing.expect(tst, end_frame(&ctx) == .None)
	tt := cur_tree(&ctx)
	pi := find_node_index(&ctx, K_PARA)
	ti := find_node_index(&ctx, K_TXT)
	testing.expect(tst, pi >= 0 && ti >= 0)
	pr := tt.rects[pi]
	frags := inline_frags_of(tt, ti)
	if testing.expect(tst, len(frags) == 1) {
		f := frags[0]
		testing.expectf(tst, ui_text_abs(f32(f.rect.x - pr.x) - 14) < 0.05, "text offset by left pad: %.2f", f32(f.rect.x - pr.x))
		testing.expectf(tst, ui_text_abs(f32(f.rect.y - pr.y) - 10) < 0.05, "text offset by top pad: %.2f", f32(f.rect.y - pr.y))
		testing.expectf(tst, ui_text_abs(f32(pr.w) - (f32(f.rect.w) + 28)) < 0.1, "fit width includes horizontal pad: %.2f vs %.2f", f32(pr.w), f32(f.rect.w) + 28)
		testing.expectf(tst, ui_text_abs(f32(pr.h) - (f32(f.rect.h) + 20)) < 0.1, "fit height includes vertical pad: %.2f vs %.2f", f32(pr.h), f32(f.rect.h) + 20)
	}
}

@(test)
test_inline_rich_span_font_size_expands_line_height :: proc(tst: ^testing.T) {
	ctx, cache, face := inline_test_ctx(tst)
	defer inline_test_destroy(&ctx, cache)
	K_PARA :: u64(0x250001)
	K_RICH :: u64(0x250002)
	rt: Rich_Text
	rich_text_init(&rt)
	defer rich_text_destroy(&rt)
	rich_text_add(&rt, "small ")
	rich_text_add(&rt, "BIG", Span_Style{font_size = 32})
	begin_frame(&ctx, {400, 200}, 1, 0)
	if inline_scope(&ctx, Options{
		key = K_PARA, width = sizing_fixed(300), height = sizing_fit(),
		wrap = .Word, font = face, font_size = 14,
	}) {
		label_rich(&ctx, &rt, Options{key = K_RICH})
	}
	testing.expect(tst, end_frame(&ctx) == .None)
	tt := cur_tree(&ctx)
	pi := find_node_index(&ctx, K_PARA)
	ri := find_node_index(&ctx, K_RICH)
	testing.expect(tst, pi >= 0 && ri >= 0)
	big_mets := face_metrics(&ctx, face, 32)
	big_lh := big_mets.ascent + big_mets.descent + big_mets.line_gap
	testing.expectf(tst, f32(tt.rects[pi].h) >= big_lh - 0.1, "rich 32px span expands line height: %.2f vs %.2f", f32(tt.rects[pi].h), big_lh)
}

@(test)
test_inline_nested_group_decoration_and_padding :: proc(tst: ^testing.T) {
	ctx, cache, face := inline_test_ctx(tst)
	defer inline_test_destroy(&ctx, cache)
	K_PARA :: u64(0x260001)
	K_GRP :: u64(0x260002)
	K_TXT :: u64(0x260003)
	begin_frame(&ctx, {300, 200}, 1, 0)
	if inline_scope(&ctx, Options{
		key = K_PARA, width = sizing_fixed(150), height = sizing_fit(),
		wrap = .Word, font = face, font_size = 16,
	}) {
		label(&ctx, "See ", Options{})
		if inline_scope(&ctx, Options{
			key = K_GRP,
			bg = rgb(50, 60, 80), border = rgb(100, 140, 200), border_w = 1,
			radius = 4, pad = pad_xy(6, 2),
		}) {
			label(&ctx, "highlighted wrapped code span", Options{key = K_TXT})
		}
		label(&ctx, " end", Options{})
	}
	testing.expect(tst, end_frame(&ctx) == .None)
	tt := cur_tree(&ctx)
	gi := find_node_index(&ctx, K_GRP)
	ti := find_node_index(&ctx, K_TXT)
	testing.expect(tst, gi >= 0 && ti >= 0)
	gfrags := inline_frags_of(tt, gi)
	tfrags := inline_frags_of(tt, ti)
	testing.expectf(tst, len(gfrags) >= 2, "group wrapped across multiple lines: %d", len(gfrags))
	if len(gfrags) >= 2 && len(tfrags) >= 2 {
		// Horizontal pad reserves 6px before the first text fragment.
		testing.expectf(tst, ui_text_abs(f32(tfrags[0].rect.x - gfrags[0].rect.x) - 6) < 0.05, "left group pad offset: %.2f", f32(tfrags[0].rect.x - gfrags[0].rect.x))
		// Walk emits one Rect command per group fragment with sliced corner radii.
		testing.expectf(tst, len(ctx.cmds.rects) == len(gfrags), "one bg rect per group fragment: %d vs %d", len(ctx.cmds.rects), len(gfrags))
		if len(ctx.cmds.rects) == len(gfrags) {
			first_r := ctx.cmds.rects[0]
			last_r := ctx.cmds.rects[len(gfrags)-1]
			testing.expect(tst, first_r.radius_tl > 0 && first_r.radius_bl > 0 && first_r.radius_tr == 0 && first_r.radius_br == 0, "first fragment rounds left corners only")
			testing.expect(tst, last_r.radius_tr > 0 && last_r.radius_br > 0 && last_r.radius_tl == 0 && last_r.radius_bl == 0, "last fragment rounds right corners only")
		}
	}
}
