package ui

import "core:testing"

approx :: proc(a, b: f32, eps: f32 = 0.01) -> bool {
	d := a - b
	if d < 0 { d = -d }
	return d <= eps
}

@(test)
test_grow_measures_intrinsic_and_takes_leftover :: proc(t: ^testing.T) {
	ctx := new_test_context()
	defer destroy_context(&ctx)

	// Fit row: a Grow child contributes its intrinsic content width (never
	// collapses to zero) and keeps its own width when there is no leftover.
	begin_frame(&ctx, {600, 100}, 1, 0)
	row_key := key(&ctx, "fitrow")
	if idx := row(&ctx, {key = row_key, gap = 8}); idx >= 0 {
		label(&ctx, "Settings", {width = sizing_grow(1), height = sizing_fixed(20)})
		box(&ctx, {width = sizing_fixed(120), height = sizing_fixed(20)})
		box(&ctx, {width = sizing_fixed(96), height = sizing_fixed(20)})
		end(&ctx)
	}
	testing.expect(t, end_frame(&ctx) == .None)
	tree := cur_tree(&ctx)
	ri := find_node_index(&ctx, row_key)
	testing.expect(t, approx(f32(tree.sizes[1].x), 64), "Grow measures its content width")
	testing.expect(t, approx(f32(tree.sizes[ri].x), 296), "Fit row spans title + buttons + gaps")
	testing.expect(t, approx(f32(tree.rects[2].x), 72), "button starts after the title and gap")
	testing.expect(t, approx(f32(tree.rects[3].x), 200))

	// Fill row: the Grow child takes its content base plus the leftover.
	begin_frame(&ctx, {600, 100}, 1, 0)
	if idx := row(&ctx, {width = sizing_fill(1), height = sizing_fixed(20), gap = 8}); idx >= 0 {
		label(&ctx, "Settings", {width = sizing_grow(1), height = sizing_fixed(20)})
		box(&ctx, {width = sizing_fixed(120), height = sizing_fixed(20)})
		box(&ctx, {width = sizing_fixed(96), height = sizing_fixed(20)})
		end(&ctx)
	}
	testing.expect(t, end_frame(&ctx) == .None)
	tree = cur_tree(&ctx)
	testing.expect(t, approx(f32(tree.sizes[1].x), 600 - 120 - 96 - 16), "Grow fills the leftover beyond its content")
	testing.expect(t, approx(f32(tree.rects[2].x), 376))
	testing.expect(t, approx(f32(tree.rects[3].x), 504))
}

@(test)
test_stretch_fit_column_cross :: proc(t: ^testing.T) {
	ctx := new_test_context()
	defer destroy_context(&ctx)
	begin_frame(&ctx, {800, 600}, 1, 0)
	col_key := key(&ctx, "col")
	ka, kb: u64
	if idx := column(&ctx, {key = col_key, cross = .Stretch}); idx >= 0 {
		ka = key(&ctx, "a")
		kb = key(&ctx, "b")
		label(&ctx, "aaaa", {key = ka, height = sizing_fixed(20)})
		label(&ctx, "aa", {key = kb, height = sizing_fixed(20)})
		end(&ctx)
	}
	testing.expect(t, end_frame(&ctx) == .None)
	tree := cur_tree(&ctx)
	ci := find_node_index(&ctx, col_key)
	ai := find_node_index(&ctx, ka)
	bi := find_node_index(&ctx, kb)
	_ = ci
	testing.expect(t, approx(f32(tree.sizes[ci].x), 32), "fit column width is widest fit child")
	testing.expect(t, approx(f32(tree.sizes[ai].x), 32) && approx(f32(tree.sizes[bi].x), 32), "stretched fit children share the inner width")
}

@(test)
test_wrap_x_rows_gap_lines_align_content :: proc(t: ^testing.T) {
	ctx := new_test_context()
	defer destroy_context(&ctx)
	begin_frame(&ctx, {800, 600}, 1, 0)
	wrap_key := key(&ctx, "wrapx")
	if idx := wrap_row(&ctx, {
		key = wrap_key, width = sizing_fixed(100), height = sizing_fixed(120),
		gap = 10, gap_lines = 5, align_content = .Center,
	}); idx >= 0 {
		for i in 0..<3 {
			box(&ctx, {width = sizing_fixed(40), height = sizing_fixed(20)})
		}
		end(&ctx)
	}
	testing.expect(t, end_frame(&ctx) == .None)
	tree := cur_tree(&ctx)
	// two rows: [40, 40] and [40]; height 20+5+20 = 45; centered in 120
	// leaves 75 above/below -> lead 37.5
	testing.expect(t, approx(f32(tree.rects[1].y), 37.5), "first row centered")
	testing.expect(t, approx(f32(tree.rects[2].y), 37.5), "same row shares y")
	testing.expect(t, approx(f32(tree.rects[3].y), 62.5), "second row below gap_lines")
	testing.expect(t, approx(f32(tree.rects[1].x), 0) && approx(f32(tree.rects[2].x), 50))
	testing.expect(t, approx(f32(tree.rects[3].x), 0), "wrapped row starts at the left edge")
	wi := find_node_index(&ctx, wrap_key)
	testing.expect(t, approx(f32(tree.content[wi].y), 45), "content height is the wrapped span")
}

@(test)
test_wrap_y_columns_gap_lines_stretch :: proc(t: ^testing.T) {
	ctx := new_test_context()
	defer destroy_context(&ctx)
	begin_frame(&ctx, {800, 600}, 1, 0)
	wrap_key := key(&ctx, "wrapy")
	if idx := wrap_column(&ctx, {
		key = wrap_key, width = sizing_fixed(100), height = sizing_fixed(60),
		gap = 10, gap_lines = 5, align_content = .Stretch,
	}); idx >= 0 {
		for i in 0..<3 {
			box(&ctx, {width = sizing_fixed(20), height = sizing_fixed(25)})
		}
		end(&ctx)
	}
	testing.expect(t, end_frame(&ctx) == .None)
	tree := cur_tree(&ctx)
	// two columns: heights 25+10+25 = 60 then 25; widths 20 each + 5 gap
	// = 45; Stretch leaves 55/2 = 27.5 per column -> 47.5 wide each
	testing.expect(t, approx(f32(tree.rects[1].y), 0) && approx(f32(tree.rects[2].y), 35), "first column stacked")
	testing.expect(t, approx(f32(tree.rects[3].y), 0), "second column starts at the top")
	testing.expect(t, approx(f32(tree.rects[3].x), 52.5), "stretched columns are 47.5 + gap_lines")
}

@(test)
test_shrink_frozen_and_fill_clamp_redistribution :: proc(t: ^testing.T) {
	ctx := new_test_context()
	defer destroy_context(&ctx)
	// shrink: A floor 70 freezes; the remaining deficit re-divides to B
	begin_frame(&ctx, {200, 100}, 1, 0)
	if idx := row(&ctx, {width = sizing_fixed(100), height = sizing_fixed(20)}); idx >= 0 {
		a := sizing_fixed(80)
		a.min = 70
		box(&ctx, {width = a, height = sizing_fixed(10), shrink = 1})
		box(&ctx, {width = sizing_fixed(80), height = sizing_fixed(10), shrink = 1})
		end(&ctx)
	}
	testing.expect(t, end_frame(&ctx) == .None)
	tree := cur_tree(&ctx)
	testing.expect(t, approx(f32(tree.sizes[1].x), 70) && approx(f32(tree.sizes[2].x), 30), "floored donor freezes; remainder re-divides")

	// Fill clamp: A hits its max 20; B takes the rest
	begin_frame(&ctx, {200, 100}, 1, 0)
	if idx := row(&ctx, {width = sizing_fixed(100), height = sizing_fixed(20)}); idx >= 0 {
		a := sizing_fill(1)
		a.max = 20
		box(&ctx, {width = a, height = sizing_fixed(10)})
		box(&ctx, {width = sizing_fill(1), height = sizing_fixed(10)})
		end(&ctx)
	}
	testing.expect(t, end_frame(&ctx) == .None)
	tree = cur_tree(&ctx)
	testing.expect(t, approx(f32(tree.sizes[1].x), 20) && approx(f32(tree.sizes[2].x), 80), "clamped Fill re-divides among the rest")
}

@(test)
test_justify_between_around_evenly :: proc(t: ^testing.T) {
	ctx := new_test_context()
	defer destroy_context(&ctx)
	begin_frame(&ctx, {400, 200}, 1, 0)
	if idx := column(&ctx, {width = sizing_fixed(110), height = sizing_fixed(60)}); idx >= 0 {
		for j in ([3]Justify{.Between, .Around, .Evenly}) {
			row(&ctx, {width = sizing_fixed(110), height = sizing_fixed(20), gap = 0, justify = j})
			box(&ctx, {width = sizing_fixed(30), height = sizing_fixed(20)})
			box(&ctx, {width = sizing_fixed(30), height = sizing_fixed(20)})
			end(&ctx)
		}
		end(&ctx)
	}
	testing.expect(t, end_frame(&ctx) == .None)
	tree := cur_tree(&ctx)
	// root 0; rows at 1, 4, 7; children at +1/+2
	between1 := tree.rects[2].x
	between2 := tree.rects[3].x
	around1 := tree.rects[5].x
	around2 := tree.rects[6].x
	evenly1 := tree.rects[8].x
	evenly2 := tree.rects[9].x
	testing.expect(t, approx(f32(between1), 0) && approx(f32(between2), 80), "Between spreads the gap")
	testing.expect(t, approx(f32(around1), 12.5) && approx(f32(around2), 67.5), "Around splits equal edges")
	testing.expect(t, approx(f32(evenly1), 50.0 / 3.0) && approx(f32(evenly2), 190.0 / 3.0), "Evenly splits n+1 gaps")
}


@(test)
test_overlap_positions :: proc(t: ^testing.T) {
	ctx := new_test_context()
	defer destroy_context(&ctx)
	begin_frame(&ctx, {400, 100}, 1, 0)
	if idx := row(&ctx, {width = sizing_fixed(200), height = sizing_fixed(20)}); idx >= 0 {
		box(&ctx, {width = sizing_fixed(50), height = sizing_fixed(10)})
		box(&ctx, {width = sizing_fixed(50), height = sizing_fixed(10), overlap = {lead = 10, trail = 5}})
		box(&ctx, {width = sizing_fixed(50), height = sizing_fixed(10)})
		end(&ctx)
	}
	testing.expect(t, end_frame(&ctx) == .None)
	tree := cur_tree(&ctx)
	testing.expect(t, approx(f32(tree.rects[1].x), 0))
	testing.expect(t, approx(f32(tree.rects[2].x), 40), "lead pulls the child back")
	testing.expect(t, approx(f32(tree.rects[3].x), 85), "trail gives back space after the child")
}

@(test)
test_sticky_top_and_bottom_in_scroll_panel :: proc(t: ^testing.T) {
	ctx := new_test_context()
	defer destroy_context(&ctx)
	st: Scroll_State
	st.content_h = 500
	st.want_y = 100
	st.scroll_y = 100
	begin_frame(&ctx, {200, 200}, 1, 0)
	opts := Scroll_Opts{
		key = key(&ctx, "panel"),
		width = sizing_fixed(100), height = sizing_fixed(100),
	}
	panel := scroll_begin(&ctx, opts, &st)
	header_key := key(&ctx, "hdr")
	box(&ctx, {key = header_key, width = sizing_fixed(100), height = sizing_fixed(20), sticky_top = 0, sticky_top_set = true})
	box(&ctx, {width = sizing_fixed(100), height = sizing_fixed(460)})
	footer_key := key(&ctx, "ftr")
	box(&ctx, {key = footer_key, width = sizing_fixed(100), height = sizing_fixed(20), sticky_bottom = 10, sticky_bottom_set = true})
	scroll_end(&ctx, opts, &st, panel)
	testing.expect(t, end_frame(&ctx) == .None)
	tree := cur_tree(&ctx)
	hi := find_node_index(&ctx, header_key)
	fi := find_node_index(&ctx, footer_key)
	testing.expect(t, approx(f32(tree.rects[hi].y), 0), "sticky top pins to the viewport top")
	testing.expect(t, approx(f32(tree.rects[fi].y), 70), "sticky bottom pins 10 px inside the viewport bottom")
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
test_grow_content_and_zero_base_and_cross_axis :: proc(tst: ^testing.T) {
	ctx := new_test_context()
	defer destroy_context(&ctx)

	K_FIT_PARENT :: u64(0x6001)
	K_GROW_ROW   :: u64(0x6002)
	K_STRETCH    :: u64(0x6003)
	K_CLAMP      :: u64(0x6004)
	K_Z1         :: u64(0x6005)
	K_Z2         :: u64(0x6006)

	// 1. ui.grow() (.Content) expands a .Fit Column parent instead of clipping.
	begin_frame(&ctx, {600, 400}, 1, 0)
	if column_scope(&ctx, {key = K_FIT_PARENT, width = Sizing{kind = .Fit, min = 100, max = inf_px()}, height = fit()}) {
		if row_scope(&ctx, {key = K_GROW_ROW, width = grow(), height = fixed(24)}) {
			box(&ctx, {width = fixed(180), height = fixed(24)})
		}
	}
	_ = end_frame(&ctx)
	pr := cur_tree(&ctx).rects[find_node_index(&ctx, K_FIT_PARENT)]
	rr := cur_tree(&ctx).rects[find_node_index(&ctx, K_GROW_ROW)]
	testing.expectf(tst, pr.w == 180 && rr.w == 180, "Fit parent + Grow child should expand to 180, got parent=%v row=%v", pr.w, rr.w)

	// 2. ui.grow() stretches to a wider fixed Column and clamps to a narrower fixed Column.
	begin_frame(&ctx, {600, 400}, 1, 16)
	if row_scope(&ctx, {width = fixed(600), height = fixed(200)}) {
		if column_scope(&ctx, {width = fixed(300), height = fixed(100)}) {
			if row_scope(&ctx, {key = K_STRETCH, width = grow(), height = fixed(24)}) {
				box(&ctx, {width = fixed(80), height = fixed(24)})
			}
		}
		if column_scope(&ctx, {width = fixed(120), height = fixed(100)}) {
			if row_scope(&ctx, {key = K_CLAMP, width = grow(), height = fixed(24)}) {
				box(&ctx, {width = fixed(240), height = fixed(24)})
			}
		}
	}
	_ = end_frame(&ctx)
	sw := cur_tree(&ctx).rects[find_node_index(&ctx, K_STRETCH)].w
	cw := cur_tree(&ctx).rects[find_node_index(&ctx, K_CLAMP)].w
	testing.expectf(tst, sw == 300, "Grow cross-axis should stretch 80 -> 300, got %v", sw)
	testing.expectf(tst, cw == 120, "Grow cross-axis should clamp 240 -> 120, got %v", cw)

	// 3. ui.grow(1, .Zero) splits 50/50 regardless of unequal child content.
	begin_frame(&ctx, {400, 200}, 1, 32)
	if row_scope(&ctx, {width = fixed(400), height = fixed(60)}) {
		if row_scope(&ctx, {key = K_Z1, width = grow(1, .Zero), height = fixed(40)}) {
			box(&ctx, {width = fixed(260), height = fixed(40)})
		}
		if row_scope(&ctx, {key = K_Z2, width = grow(1, .Zero), height = fixed(40)}) {
			box(&ctx, {width = fixed(40), height = fixed(40)})
		}
	}
	_ = end_frame(&ctx)
	z1w := cur_tree(&ctx).rects[find_node_index(&ctx, K_Z1)].w
	z2w := cur_tree(&ctx).rects[find_node_index(&ctx, K_Z2)].w
	testing.expectf(tst, z1w == 200 && z2w == 200, "grow(1, .Zero) should split 200/200, got %v/%v", z1w, z2w)
}
