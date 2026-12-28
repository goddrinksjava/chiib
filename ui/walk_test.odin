package ui

import "core:testing"
import r "chiib:render"
import t "chiib:text"

walk_ctx :: proc() -> Context {
	return Context{measure_proc = mock_measure, measure_font_size = 16}
}

count_tag :: proc(cl: ^r.CmdList, tag: r.Cmd_Tag) -> int {
	n := 0
	for c in cl.cmds { if c.tag == tag { n += 1 } }
	return n
}

@(test)
test_clip_intersect_preserves_path_shape :: proc(tst: ^testing.T) {
	parent := r.ClipEntry{kind = .Path, rect = {10, 10, 100, 100}, path_off = 5, path_cnt = 4}
	own := r.ClipEntry{kind = .Rect, rect = {20, 20, 30, 30}}
	a := clip_intersect(parent, own, true)
	testing.expect(tst, a.kind == .Path && a.path_off == 5 && a.path_cnt == 4, "path parent preserved under rect clip")
	testing.expect(tst, a.rect[0] == 20 && a.rect[1] == 20 && a.rect[2] == 30 && a.rect[3] == 30, "bounds cropped to intersection")
	rect_parent := r.ClipEntry{kind = .Rect, rect = {20, 20, 30, 30}}
	path_child := r.ClipEntry{kind = .Path, rect = {10, 10, 100, 100}, path_off = 7, path_cnt = 3}
	b := clip_intersect(rect_parent, path_child, true)
	testing.expect(tst, b.kind == .Path && b.path_off == 7 && b.path_cnt == 3, "path child preserved under rect clip")
	testing.expect(tst, b.rect[0] == 20 && b.rect[1] == 20 && b.rect[2] == 30 && b.rect[3] == 30, "bounds cropped to intersection")
}

@(test)
test_walk_rect_and_paint_order :: proc(tst: ^testing.T) {
	ctx := walk_ctx()
	defer destroy_context(&ctx)
	begin_frame(&ctx, Vec2{400, 200}, 1, 0)
	row(&ctx, Options{width = sizing_fixed(400), height = sizing_fixed(200)})
	box(&ctx, Options{key = 0xA1, width = sizing_fixed(100), height = sizing_fixed(50), bg = pack_srgb8(255, 0, 0, 255)})
	box(&ctx, Options{key = 0xA2, width = sizing_fixed(100), height = sizing_fixed(50), bg = pack_srgb8(0, 255, 0, 255), z = 5})
	box(&ctx, Options{key = 0xA3, width = sizing_fixed(100), height = sizing_fixed(50)}) // transparent: no record
	end(&ctx)
	testing.expect(tst, end_frame(&ctx) == .None)

	cl := &ctx.cmds
	testing.expect(tst, count_tag(cl, .Rect) == 2, "root + transparent box emit nothing")
	// paint order: z=0 red first, then z=5 green
	reds := 0
	greens := 0
	first_red := -1
	for i in 0..<len(cl.cmds) {
		p := cl.rects[cl.cmds[i].payload]
		if p.fill.r > 0.9 && p.fill.g < 0.1 { reds += 1; if first_red < 0 { first_red = i } }
		if p.fill.g > 0.9 && p.fill.r < 0.1 { greens += 1 }
	}
	testing.expect(tst, reds == 1 && greens == 1)
	testing.expect(tst, first_red == 0, "z=0 paints before z=5")
}

@(test)
test_walk_alpha_scope :: proc(tst: ^testing.T) {
	ctx := walk_ctx()
	defer destroy_context(&ctx)
	begin_frame(&ctx, Vec2{400, 200}, 1, 0)
	row(&ctx, Options{width = sizing_fixed(400), height = sizing_fixed(200)})
	box(&ctx, Options{width = sizing_fixed(50), height = sizing_fixed(50), bg = pack_srgb8(255, 255, 255, 255)})
	push_alpha(&ctx, 0.5)
	box(&ctx, Options{width = sizing_fixed(50), height = sizing_fixed(50), bg = pack_srgb8(255, 255, 255, 255)})
	pop_alpha(&ctx)
	box(&ctx, Options{width = sizing_fixed(50), height = sizing_fixed(50), bg = pack_srgb8(255, 255, 255, 255)})
	end(&ctx)
	testing.expect(tst, end_frame(&ctx) == .None)

	cl := &ctx.cmds
	testing.expect(tst, count_tag(cl, .Rect) == 3)
	a0 := cl.rects[cl.cmds[0].payload].fill.a
	a1 := cl.rects[cl.cmds[1].payload].fill.a
	a2 := cl.rects[cl.cmds[2].payload].fill.a
	testing.expect(tst, a0 == 1.0 && a1 == 0.5 && a2 == 1.0, "alpha scope applies, pops, restores")
	// siblings after the faded box are NOT faded (restore-frame proof)
}

@(test)
test_walk_disabled_scope :: proc(tst: ^testing.T) {
	ctx := walk_ctx()
	defer destroy_context(&ctx)
	KF :: u64(0xD15AB1E)
	begin_frame(&ctx, Vec2{400, 100}, 1, 0)
	row(&ctx, Options{width = sizing_fixed(400), height = sizing_fixed(100)})
	push_disabled(&ctx, true)
	box(&ctx, Options{key = KF, width = sizing_fixed(50), height = sizing_fixed(50), focusable = true, clickable = true})
	pop_disabled(&ctx)
	box(&ctx, Options{key = 0xD15AB1E2, width = sizing_fixed(50), height = sizing_fixed(50), focusable = true})
	end(&ctx)
	testing.expect(tst, end_frame(&ctx) == .None)
	tt := cur_tree(&ctx)
	for i in 0..<len(tt.nodes) {
		if tt.nodes[i].key == KF {
			testing.expect(tst, node_flag(&tt.nodes[i], .Disabled), "disabled scope snapshots flag")
		}
		if tt.nodes[i].key == 0xD15AB1E2 {
			testing.expect(tst, !node_flag(&tt.nodes[i], .Disabled), "pop restores enabled")
		}
	}
}

@(test)
test_walk_clip_stamp :: proc(tst: ^testing.T) {
	ctx := walk_ctx()
	defer destroy_context(&ctx)
	begin_frame(&ctx, Vec2{400, 200}, 1, 0)
	row(&ctx, Options{width = sizing_fixed(400), height = sizing_fixed(200)})
	row(&ctx, Options{width = sizing_fixed(200), height = sizing_fixed(100), clip = .Local, radius = 8})
	box(&ctx, Options{width = sizing_fixed(50), height = sizing_fixed(50), bg = pack_srgb8(10, 20, 30, 255)})
	end(&ctx)
	box(&ctx, Options{width = sizing_fixed(50), height = sizing_fixed(50), bg = pack_srgb8(200, 0, 0, 255)})
	end(&ctx)
	testing.expect(tst, end_frame(&ctx) == .None)

	cl := &ctx.cmds
	testing.expect(tst, len(cl.clips) >= 1, "clip entry emitted")
	// find the inner box record (10,20,30): must carry clip_idx >= 0;
	// the outer red box must carry NO_CLIP
	found_inner := false
	found_outer := false
	for c in cl.cmds {
		if c.tag != .Rect { continue }
		if c.rect[0] == 0 && c.rect[2] == 50 {
			testing.expect(tst, c.clip_idx >= 0, "inner inherits Local clip")
			found_inner = true
		}
		if c.rect[0] == 200 {
			testing.expect(tst, c.clip_idx == r.NO_CLIP, "outer unaffected by inner clip")
			found_outer = true
		}
	}
	testing.expect(tst, found_inner && found_outer)
}

@(test)
test_walk_wrap_zero_width_guard :: proc(tst: ^testing.T) {
	ctx := walk_ctx()
	defer destroy_context(&ctx)
	cache, face := t.for_tests(context.allocator)
	defer t.deinit(&cache)
	ctx.text_cache = &cache
	begin_frame(&ctx, {200, 200}, 1, 0)
	k := key(&ctx, "zero")
	label(&ctx, "abc", Options{
		key = k, font = face, font_size = 16, wrap = .Word,
		width = sizing_fixed(0), height = sizing_fit(),
	})
	testing.expect(tst, end_frame(&ctx) == .None)
	ct := cur_tree(&ctx)
	idx := find_node_index(&ctx, k)
	m := t.face_metrics(&cache, face, 16)
	line_h := m.ascent + m.descent + m.line_gap
	testing.expectf(tst, abs_f32(f32(ct.sizes[idx].y) - 3 * line_h) < 0.01, "wrapped at floor width: %v vs %v", ct.sizes[idx].y, 3 * line_h)
}

abs_f32 :: proc(v: f32) -> f32 { return v < 0 ? -v : v }

count_glyph :: proc(ctx: ^Context, gid: u32, face: t.Font_Id) -> int {
	n := 0
	for g in ctx.cmds.glyphs {
		if g.glyph_index == gid && g.face == u32(face) { n += 1 }
	}
	return n
}

@(test)
test_walk_ellipsize_single_and_multi_line :: proc(tst: ^testing.T) {
	ctx := walk_ctx()
	defer destroy_context(&ctx)
	cache, face := t.for_tests(context.allocator)
	defer t.deinit(&cache)
	ctx.text_cache = &cache
	ell := t.shape_run(&cache, "…", face, 16, 0)
	testing.expect(tst, len(ell.glyphs) == 1)
	gid := ell.glyphs[0].glyph_index

	// single-line: ellipsize draws the trailer; without it the overflow is
	// cut silently
	begin_frame(&ctx, {300, 100}, 1, 0)
	label(&ctx, "hello world", Options{
		key = key(&ctx, "el"), font = face, font_size = 16,
		width = sizing_fixed(48), height = sizing_fixed(20), ellipsize = true,
	})
	testing.expect(tst, end_frame(&ctx) == .None)
	truncated_glyphs := len(ctx.cmds.glyphs)
	testing.expect(tst, count_glyph(&ctx, gid, face) == 1, "ellipsize draws the trailer")
	testing.expect(tst, truncated_glyphs > 0 && truncated_glyphs < 12, "trailer cut the line")

	begin_frame(&ctx, {300, 100}, 1, 0)
	label(&ctx, "hello world", Options{
		key = key(&ctx, "el"), font = face, font_size = 16, wrap = .None,
		width = sizing_fixed(48), height = sizing_fixed(20),
	})
	testing.expect(tst, end_frame(&ctx) == .None)
	testing.expect(tst, count_glyph(&ctx, gid, face) == 0, "no ellipsize flag: no trailer")
	testing.expect(tst, len(ctx.cmds.glyphs) > 0, "cut still draws fitting glyphs")

	// multi-line: max_lines caps the wrapped block and the last kept line
	// carries the trailer
	begin_frame(&ctx, {300, 100}, 1, 0)
	mk := key(&ctx, "el2")
	label(&ctx, "hello world again", Options{
		key = mk, font = face, font_size = 16,
		max_lines = 2, ellipsize = true,
		width = sizing_fixed(60), height = sizing_fit(),
	})
	testing.expect(tst, end_frame(&ctx) == .None)
	ct := cur_tree(&ctx)
	mi := find_node_index(&ctx, mk)
	m := t.face_metrics(&cache, face, 16)
	line_h := m.ascent + m.descent + m.line_gap
	testing.expect(tst, abs_f32(f32(ct.sizes[mi].y) - 2 * line_h) < 0.01, "max_lines caps the height")
	testing.expect(tst, count_glyph(&ctx, gid, face) == 1, "multi-line last kept line gets the trailer")
}

@(test)
test_walk_spans_color_cursor_and_size :: proc(tst: ^testing.T) {
	ctx := walk_ctx()
	defer destroy_context(&ctx)
	cache, face := t.for_tests(context.allocator)
	defer t.deinit(&cache)
	ctx.text_cache = &cache

	red := pack_srgb8(255, 0, 0, 255)
	blue := pack_srgb8(0, 0, 255, 255)
	spans := []Text_Span{{start = 0, end = 2, color = red}, {start = 3, end = 5, color = blue}}
	begin_frame(&ctx, {400, 100}, 1, 0)
	label(&ctx, "aaXbb", Options{
		key = key(&ctx, "sp"), font = face, font_size = 16,
		width = sizing_fixed(200), height = sizing_fixed(24), spans = spans,
	})
	testing.expect(tst, end_frame(&ctx) == .None)
	cl := &ctx.cmds
	testing.expectf(tst, len(cl.runs) == 3, "three color runs, got %d", len(cl.runs))
	if len(cl.runs) == 3 {
		testing.expect(tst, cl.runs[0].inst_cnt == 2 && cl.runs[1].inst_cnt == 1 && cl.runs[2].inst_cnt == 2, "forward cursor groups each color once")
		wanted := [3]r.Color{r.packed_srgb(u32(red)), r.packed_srgb(u32(pack_srgb8(0, 0, 0, 255))), r.packed_srgb(u32(blue))}
		for i in 0..<3 {
			got := cl.runs[i].color
			testing.expect(tst, got == wanted[i], "span color run order")
		}
	}

	// geometry span: a larger middle font size splits the run and keeps
	// per-glyph sizes
	begin_frame(&ctx, {400, 100}, 1, 0)
	size_spans := []Text_Span{{start = 0, end = 1, font_size = 24}}
	label(&ctx, "AB", Options{
		key = key(&ctx, "sp2"), font = face, font_size = 16,
		width = sizing_fixed(100), height = sizing_fixed(32), spans = size_spans,
	})
	testing.expect(tst, end_frame(&ctx) == .None)
	cl = &ctx.cmds
	testing.expectf(tst, len(cl.runs) == 2, "size change splits runs, got %d", len(cl.runs))
	if len(cl.runs) == 2 {
		testing.expect(tst, cl.runs[0].size_px == 24 && cl.runs[1].size_px == 16, "per-span glyph sizes")
	}
}

@(test)
test_walk_text_real_backend :: proc(tst: ^testing.T) {
	ctx := walk_ctx()
	defer destroy_context(&ctx)
	tc: t.Cache
	tc.disable_system_fonts = true
	testing.expect(tst, t.init(&tc, context.allocator) == .None)
	defer t.deinit(&tc)
	font_data := #load("../text/testdata/fonts/LiberationSans-Regular.ttf", []u8)
	face, ferr := t.declare_font_from_bytes(&tc, font_data)
	testing.expect(tst, ferr == .None)
	ctx.text_cache = &tc
	ctx.default_font = face

	begin_frame(&ctx, Vec2{400, 100}, 1, 0)
	row(&ctx, Options{width = sizing_fixed(400), height = sizing_fixed(100)})
	label(&ctx, "Hi", Options{key = 0x7E57, font = face, font_size = 16, width = sizing_fixed(200), height = sizing_fixed(24)})
	end(&ctx)
	testing.expect(tst, end_frame(&ctx) == .None)

	cl := &ctx.cmds
	testing.expect(tst, count_tag(cl, .Text) == 1, "one text record")
	if count_tag(cl, .Text) == 1 {
		for c in cl.cmds {
			if c.tag == .Text {
				run := cl.runs[c.payload]
				testing.expect(tst, run.inst_cnt == 2, "H and i glyphs")
				testing.expect(tst, cl.glyphs[run.inst_off].atlas[2] > 0, "rasterized atlas rect")
				testing.expect(tst, run.color.a == 1.0, "default ink opaque")
			}
		}
	}
}

@(test)
test_flatten_path_quad :: proc(tst: ^testing.T) {
	// quad from (0,0) ctrl (50,100) to (100,0): flattened points must
	// stay within tolerance band and include endpoints
	cmds := []Path_Cmd{path_move(0, 0), path_quad(50, 100, 100, 0), path_close()}
	pts := flatten_path(cmds, 0.25, context.allocator)
	defer delete(pts)
	testing.expect(tst, len(pts) >= 8, "subdivided")
	testing.expect(tst, pts[0] == Vec2{0, 0})
	testing.expect(tst, pts[len(pts)-1] == Vec2{0, 0}, "close returns to start")
	// apex near y=50 (quadratic Bezier midpoint at t=0.5: 0.25*0+0.5*100+0.25*0=50)
	max_y: f32 = 0
	for p in pts { if f32(p.y) > max_y { max_y = f32(p.y) } }
	testing.expect(tst, max_y > 45 && max_y < 55, "apex near 50")
}

@(test)
test_walk_path_copy_contract :: proc(tst: ^testing.T) {
	ctx := walk_ctx()
	defer destroy_context(&ctx)
	begin_frame(&ctx, Vec2{400, 200}, 1, 0)
	row(&ctx, Options{width = sizing_fixed(400), height = sizing_fixed(200)})
	pts := []Vec2{{0, 0}, {50, 0}, {50, 50}, {0, 50}}
	path(&ctx, Options{key = 0x9A7001, width = sizing_fixed(100), height = sizing_fixed(100)},
		pts, r.srgb8(255, 0, 0, 255), stroke_none(), .Even_Odd)
	pts[0] = {999, 999} // caller mutation after declaration must not affect frame copy
	end(&ctx)
	testing.expect(tst, end_frame(&ctx) == .None)

	cl := &ctx.cmds
	testing.expect(tst, count_tag(cl, .Path) == 1)
	for c in cl.cmds {
		if c.tag == .Path {
			p := cl.paths[c.payload]
			testing.expect(tst, p.pts_cnt == 4)
			p0 := cl.path_pts[p.pts_off]
			testing.expect(tst, p0.x == 0 && p0.y == 0, "copied at declaration")
			testing.expect(tst, p.fill.r > 0.9 && p.fill.a == 1.0)
			testing.expect(tst, p.closed && p.rule == .Even_Odd)
		}
	}
}

@(test)
test_walk_path_open_forwards_closed_bit :: proc(tst: ^testing.T) {
	ctx := walk_ctx()
	defer destroy_context(&ctx)
	begin_frame(&ctx, Vec2{400, 200}, 1, 0)
	row(&ctx, Options{width = sizing_fixed(400), height = sizing_fixed(200)})
	pts := []Vec2{{0, 0}, {50, 20}, {100, 0}}
	path(&ctx, Options{key = 0x9A7002, width = sizing_fixed(100), height = sizing_fixed(30)},
		pts, {}, Stroke{color = {1, 1, 1, 1}, width = 2, cap = .Square, join = .Bevel}, .Nonzero, false)
	end(&ctx)
	testing.expect(tst, end_frame(&ctx) == .None)
	cl := &ctx.cmds
	testing.expect(tst, count_tag(cl, .Path) == 1)
	for c in cl.cmds {
		if c.tag == .Path {
			p := cl.paths[c.payload]
			testing.expect(tst, !p.closed, "open path forwards closed=false")
			testing.expect(tst, p.cap == .Square && p.join == .Bevel, "cap/join forwarded")
		}
	}
}

@(test)
test_walk_texture_fit :: proc(tst: ^testing.T) {
	// pure fit math
	d := Rect{0, 0, 100, 100}
	dst, src := texture_fit_rect(d, 200, 100, .Fit)
	testing.expect(tst, dst.w == 100 && dst.h == 50 && dst.y == 25, "contain centered")
	testing.expect(tst, src.w == 200 && src.h == 100)
	dst2, src2 := texture_fit_rect(d, 200, 100, .Native)
	testing.expect(tst, dst2.w == 100 && dst2.h == 100 && dst2.x == 0 && dst2.y == 0, "native clamps dst to box")
	testing.expect(tst, src2.x == 50 && src2.y == 0 && src2.w == 100 && src2.h == 100, "native crops centered src")
	dst3, src3 := texture_fit_rect(d, 200, 100, .Stretch)
	testing.expect(tst, dst3 == d && src3.w == 200)

	ctx := walk_ctx()
	defer destroy_context(&ctx)
	begin_frame(&ctx, Vec2{400, 200}, 1, 0)
	row(&ctx, Options{width = sizing_fixed(400), height = sizing_fixed(200)})
	texture(&ctx, Options{key = 0x7E21, width = sizing_fixed(100), height = sizing_fixed(100)}, 3, 1, 200, 100)
	end(&ctx)
	testing.expect(tst, end_frame(&ctx) == .None)
	cl := &ctx.cmds
	testing.expect(tst, count_tag(cl, .Image) == 1)
	for c in cl.cmds {
		if c.tag == .Image {
			testing.expect(tst, c.rect[3] == 50 && c.rect[1] == 25, "record carries fitted dst")
			p := cl.images[c.payload]
			testing.expect(tst, p.tex_idx == 3 && p.tex_gen == 1)
			testing.expect(tst, p.src[2] == 200 && p.src[3] == 100)
		}
	}
}

@(test)
test_walk_decor_border_shadow_radii :: proc(tst: ^testing.T) {
	ctx := walk_ctx()
	defer destroy_context(&ctx)
	begin_frame(&ctx, Vec2{400, 200}, 1, 0)
	row(&ctx, Options{width = sizing_fixed(400), height = sizing_fixed(200)})
	box(&ctx, Options{
		key = 0xDEC0,
		width = sizing_fixed(80), height = sizing_fixed(40),
		bg = pack_srgb8(200, 30, 30, 255),
		radii4 = {0, 6, 12, 18}, radii4_set = true,
		border = pack_srgb8(0, 0, 255, 255), border_w = 2,
		shadow = pack_srgb8(0, 0, 0, 128), shadow_blur = 6, shadow_dy = 3,
	})
	end(&ctx)
	testing.expect(tst, end_frame(&ctx) == .None)

	cl := &ctx.cmds
	found := false
	for c in cl.cmds {
		if c.tag != .Rect || c.rect[2] != 80 { continue }
		p := cl.rects[c.payload]
		testing.expect(tst, p.border_w == 2 && p.border.b > 0.9, "border in payload")
		testing.expect(tst, p.radius_br == 12 && p.radius_bl == 18, "per-corner radii in payload")
		testing.expect(tst, p.shadow_blur == 6 && p.shadow_dy == 3 && p.shadow.a > 0.4, "shadow in payload")
		found = true
	}
	testing.expect(tst, found, "decorated box emitted one rect")
}

draw_emit_all :: proc(dl: ^Draw_List, rect: Rect, user: rawptr) {
	dl_rect(dl, Rect{1, 2, 10, 12}, {1, 0, 0, 1}, {2, 2, 2, 2})
	dl_line(dl, {0, 0}, {20, 20}, {0, 1, 0, 1}, 2)
	dl_circle(dl, {10, 10}, 5, {0, 0, 1, 1})
	pts := []Vec2{{0, 0}, {10, 0}, {10, 10}}
	dl_path(dl, {0, 0}, pts, {1, 1, 0, 1}, stroke_none())
	dl_texture(dl, Texture_Id{idx = 3, gen = 1}, Rect{0, 0, 10, 10}, Rect{0, 0, 100, 100}, {1, 1, 1, 1})
}

@(test)
test_custom_draw_emits_and_inherits_state :: proc(tst: ^testing.T) {
	ctx := walk_ctx()
	defer destroy_context(&ctx)
	begin_frame(&ctx, Vec2{400, 200}, 1, 0)
	row(&ctx, Options{width = sizing_fixed(400), height = sizing_fixed(200), clip = .Local})
	push_alpha(&ctx, 0.5)
	custom_draw(&ctx, Options{key = 0xD1A001, width = sizing_fixed(150), height = sizing_fixed(80), squish = 0.5}, draw_emit_all)
	pop_alpha(&ctx)
	end(&ctx)
	testing.expect(tst, end_frame(&ctx) == .None)
	cl := &ctx.cmds
	testing.expect(tst, count_tag(cl, .Rect) == 2, "dl_rect + dl_circle")
	testing.expect(tst, count_tag(cl, .Path) == 2, "dl_line + dl_path")
	testing.expect(tst, count_tag(cl, .Image) == 1, "dl_texture")

	rects := 0
	paths := 0
	xf_seen: i32 = r.NO_XFORM
	clip_seen: i32 = r.NO_CLIP
	for &c in cl.cmds {
		if c.coverage != .Analytic || c.blend != .Over { continue }
		if c.clip_idx < 0 { continue }
		testing.expect(tst, c.clip_idx >= 0, "all custom records inherit node clip")
		clip_seen = c.clip_idx
		xi := r.cmd_xform_idx(&c)
		testing.expect(tst, xi >= 0, "all custom records inherit node transform")
		if xf_seen == r.NO_XFORM { xf_seen = xi } else { testing.expect(tst, xi == xf_seen) }
		switch c.tag {
		case .Rect:
			p := cl.rects[c.payload]
			testing.expect(tst, p.fill.a == 0.5 || p.fill.a == 0, "alpha scope baked into rect")
			rects += 1
			if p.fill.b > 0.9 {
				testing.expect(tst, p.radius_tl == 5 && p.radius_br == 5, "circle is rounded rect radius")
			}
		case .Path:
			p := cl.paths[c.payload]
			if !p.closed {
				testing.expect(tst, p.stroke.a == 0.5 && p.stroke_width == 2, "line stroke alpha/width")
			} else {
				testing.expect(tst, p.fill.a == 0.5 && p.pts_cnt == 3, "triangle path copied")
			}
			paths += 1
		case .Image:
			p := cl.images[c.payload]
			testing.expect(tst, p.tex_idx == 3 && p.tex_gen == 1, "texture handle")
			testing.expect(tst, p.tint.a == 0.5, "texture tint alpha baked")
		case .Text, .Effect, .Custom:
		}
	}
	testing.expect(tst, rects == 2 && paths == 2)
	testing.expect(tst, clip_seen >= 0 && xf_seen >= 0)
}

draw_stack_test :: proc(dl: ^Draw_List, rect: Rect, user: rawptr) {
	// outer reference
	dl_rect(dl, Rect{0, 0, 20, 20}, {1, 1, 1, 1})
	dl_push_alpha(dl, 0.5)
	dl_push_alpha(dl, 0.5)
	dl_push_xform(dl, r.xform_translate(5, 7))
	dl_push_clip(dl, Clip_Rect{rect = Rect{0, 0, 50, 50}})
	dl_push_clip(dl, Clip_Rect{rect = Rect{25, 0, 50, 50}})
	dl_push_aa(dl, .Aliased)
	dl_push_blend(dl, .Additive)
	dl_set_layer(dl, 3)
	dl_rect(dl, Rect{2, 3, 10, 10}, {1, 0, 0, 1})
	dl_restore_layer(dl)
	dl_pop_blend(dl)
	dl_pop_aa(dl)
	dl_pop_clip(dl)
	dl_pop_clip(dl)
	dl_pop_xform(dl)
	dl_pop_alpha(dl)
	dl_pop_alpha(dl)
	// restored reference
	dl_rect(dl, Rect{0, 0, 10, 10}, {0, 1, 0, 1})
}

@(test)
test_draw_list_stacks_compose_restore :: proc(tst: ^testing.T) {
	ctx := walk_ctx()
	defer destroy_context(&ctx)
	begin_frame(&ctx, Vec2{400, 200}, 1, 0)
	row(&ctx, Options{width = sizing_fixed(400), height = sizing_fixed(200)})
	custom_draw(&ctx, Options{key = 0xD1A002, width = sizing_fixed(100), height = sizing_fixed(100)}, draw_stack_test)
	end(&ctx)
	testing.expect(tst, end_frame(&ctx) == .None)
	cl := &ctx.cmds
	testing.expect(tst, count_tag(cl, .Rect) == 3, "outer + inner + restored")
	var_inner := -1
	var_outer := -1
	var_restored := -1
	for i in 0..<len(cl.cmds) {
		c := &cl.cmds[i]
		if c.tag != .Rect { continue }
		p := cl.rects[c.payload]
		if p.fill.r > 0.9 && p.fill.g < 0.1 {
			var_inner = i
		} else if p.fill.r < 0.1 && p.fill.g > 0.9 {
			var_restored = i
		} else if p.fill.r > 0.9 && p.fill.g > 0.9 && var_outer < 0 {
			var_outer = i
		}
	}
	testing.expect(tst, var_inner >= 0 && var_outer >= 0 && var_restored >= 0)
	ci := cl.cmds[var_inner]
	pi := cl.rects[ci.payload]
	testing.expect(tst, pi.fill.a == 0.25, "nested alpha multiplies 0.5*0.5")
	testing.expect(tst, ci.coverage == .Aliased && ci.blend == .Additive && ci.layer == 3, "aa/blend/layer stacks baked")
	testing.expect(tst, ci.clip_idx >= 0, "nested clip emits effective clip")
	if ci.clip_idx >= 0 {
		e := cl.clips[ci.clip_idx]
		testing.expect(tst, e.kind == .Rect && e.rect[0] == 25 && e.rect[2] == 25 && e.rect[3] == 50, "clip intersection is effective")
	}
	xi := r.cmd_xform_idx(&ci)
	testing.expect(tst, xi >= 0 && cl.xforms[xi].tx == 5 && cl.xforms[xi].ty == 7, "xform stack composed")
	// restored record: base state
	cr := cl.cmds[var_restored]
	pr := cl.rects[cr.payload]
	testing.expect(tst, pr.fill.a == 1.0, "alpha restored")
	testing.expect(tst, cr.coverage == .Analytic && cr.blend == .Over && cr.layer == 0, "aa/blend/layer restored")
	testing.expect(tst, cr.clip_idx == r.NO_CLIP && r.cmd_xform_idx(&cr) == r.NO_XFORM, "clip/xform restored")
}

draw_unbalanced :: proc(dl: ^Draw_List, rect: Rect, user: rawptr) {
	dl_push_alpha(dl, 0.5)
	dl_rect(dl, Rect{0, 0, 10, 10}, {1, 1, 1, 1})
	// deliberately no pop
}

draw_sibling :: proc(dl: ^Draw_List, rect: Rect, user: rawptr) {
	dl_rect(dl, Rect{0, 0, 10, 10}, {1, 1, 1, 1})
}

@(test)
test_draw_list_unbalanced_reported_no_leak :: proc(tst: ^testing.T) {
	ctx := walk_ctx()
	defer destroy_context(&ctx)
	begin_frame(&ctx, Vec2{400, 200}, 1, 0)
	row(&ctx, Options{width = sizing_fixed(400), height = sizing_fixed(200)})
	custom_draw(&ctx, Options{key = 0xD1A003, width = sizing_fixed(50), height = sizing_fixed(50)}, draw_unbalanced)
	custom_draw(&ctx, Options{key = 0xD1A004, width = sizing_fixed(50), height = sizing_fixed(50)}, draw_sibling)
	box(&ctx, Options{key = 0xD1A005, width = sizing_fixed(50), height = sizing_fixed(50), bg = pack_srgb8(255, 0, 0, 255)})
	end(&ctx)
	testing.expect(tst, end_frame(&ctx) == .Unbalanced, "unbalanced push reported")
	cl := &ctx.cmds
	rects := 0
	for c in cl.cmds {
		if c.tag != .Rect { continue }
		p := cl.rects[c.payload]
		if p.fill.r > 0.9 { rects += 1 }
		if c.rect[0] == 50 && p.fill.r > 0.99 && p.fill.g > 0.99 {
			// sibling custom rect must be at full alpha (not leaked 0.5)
			testing.expect(tst, p.fill.a == 1.0, "sibling custom draw not affected by unbalanced push")
		}
	}
	testing.expect(tst, rects >= 2)
}

draw_text_proc :: proc(dl: ^Draw_List, rect: Rect, user: rawptr) {
	face := cast(^t.Font_Id)user
	dl_text(dl, {4, 4}, "Hi", face^, 16, {1, 1, 1, 1})
}

@(test)
test_custom_draw_text_real_backend :: proc(tst: ^testing.T) {
	ctx := walk_ctx()
	defer destroy_context(&ctx)
	tc: t.Cache
	tc.disable_system_fonts = true
	testing.expect(tst, t.init(&tc, context.allocator) == .None)
	defer t.deinit(&tc)
	font_data := #load("../text/testdata/fonts/LiberationSans-Regular.ttf", []u8)
	face, ferr := t.declare_font_from_bytes(&tc, font_data)
	testing.expect(tst, ferr == .None)
	ctx.text_cache = &tc
	ctx.default_font = face

	begin_frame(&ctx, Vec2{200, 100}, 1, 0)
	row(&ctx, Options{width = sizing_fixed(200), height = sizing_fixed(100)})
	push_alpha(&ctx, 0.5)
	face_copy := face
	custom_draw(&ctx, Options{key = 0xD1A006, width = sizing_fixed(100), height = sizing_fixed(40)}, draw_text_proc, &face_copy)
	pop_alpha(&ctx)
	end(&ctx)
	testing.expect(tst, end_frame(&ctx) == .None)
	cl := &ctx.cmds
	testing.expect(tst, count_tag(cl, .Text) == 1, "dl_text emits a text record")
	if count_tag(cl, .Text) == 1 {
		for c in cl.cmds {
			if c.tag == .Text {
				run := cl.runs[c.payload]
				testing.expect(tst, run.inst_cnt == 2, "two glyphs")
				testing.expect(tst, run.color.a == 0.5, "alpha scope baked into text")
			}
		}
	}
}

@(test)
test_walk_effects_and_custom_shader :: proc(tst: ^testing.T) {
	ctx := walk_ctx()
	defer destroy_context(&ctx)
	begin_frame(&ctx, Vec2{400, 200}, 1, 0)
	row(&ctx, Options{width = sizing_fixed(400), height = sizing_fixed(200), clip = .Local})
	push_alpha(&ctx, 0.5)
	stops := []Gradient_Stop{
		{0.0, {1, 0, 0, 1}},
		{0.5, {0, 1, 0, 1}},
		{1.0, {0, 0, 1, 1}},
	}
	gradient(&ctx, Options{key = 0x8B001, width = sizing_fixed(100), height = sizing_fixed(50), radius = 8}, gradient_linear({0.25, 0.5}, {0.75, 0.5}, stops))
	effect(&ctx, Options{
		key = 0x8B002, width = sizing_fixed(80), height = sizing_fixed(40),
		radii4 = {4, 8, 12, 16}, radii4_set = true, rotation = 0.5,
	}, effect_blur(6, {0.2, 0.4, 0.6, 0.8}))
	data := [8]u8{1, 2, 3, 4, 5, 6, 7, 8}
	custom_shader(&ctx, Options{key = 0x8B003, width = sizing_fixed(60), height = sizing_fixed(30)}, 7, data[:])
	data[0] = 99
	stops[0].offset = 0.9
	pop_alpha(&ctx)
	end(&ctx)
	testing.expect(tst, end_frame(&ctx) == .None)

	cl := &ctx.cmds
	testing.expect(tst, count_tag(cl, .Effect) == 2, "gradient + blur effects emitted")
	testing.expect(tst, count_tag(cl, .Custom) == 1, "custom shader record emitted")
	found_grad := false
	found_blur := false
	found_custom := false
	for i in 0..<len(cl.cmds) {
		c := &cl.cmds[i]
		switch c.tag {
		case .Effect:
			p := cl.effects[c.payload]
			if p.kind == .Gradient {
				testing.expect(tst, p.grad_kind == .Linear)
				testing.expect(tst, p.p0[0] == 0.25 && p.p0[1] == 0.5 && p.p1[0] == 0.75 && p.p1[1] == 0.5, "normalized endpoints")
				testing.expect(tst, p.radii[0] == 8, "walk clamp radii from decor")
				testing.expect(tst, p.stop_cnt == 3, "three stops")
				testing.expect(tst, p.stop_off == 0)
				testing.expect(tst, cl.grad_stops[0].offset == 0.0, "stops copied at declaration")
				testing.expect(tst, cl.grad_stops[0].color.a == 0.5, "alpha baked into stop color")
				testing.expect(tst, cl.grad_stops[2].color.b == 1 && cl.grad_stops[2].color.a == 0.5)
				testing.expect(tst, c.clip_idx >= 0, "inherits node clip")
				testing.expect(tst, c.blend == .Over && c.coverage == .Analytic)
				found_grad = true
			} else if p.kind == .Backdrop_Blur {
				testing.expect(tst, p.radius == 6, "blur radius")
				testing.expect(tst, p.tint.a == 0.4 && p.tint.g == 0.4, "tint alpha baked")
				testing.expect(tst, p.radii[0] == 4 && p.radii[1] == 8 && p.radii[2] == 12 && p.radii[3] == 16)
				testing.expect(tst, c.clip_idx >= 0, "inherits clip")
				testing.expect(tst, r.cmd_xform_idx(c) >= 0, "inherits rotation transform")
				found_blur = true
			}
		case .Custom:
			p := cl.customs[c.payload]
			testing.expect(tst, p.shader_id == 7 && p.data_len == 8)
			testing.expect(tst, p.data_off == 0 && p.data_off % 256 == 0, "aligned custom data")
			testing.expect(tst, cl.custom_data[p.data_off] == 1, "data copied at declaration")
			testing.expect(tst, c.clip_idx >= 0, "custom inherits clip")
			found_custom = true
		case .Rect, .Text, .Image, .Path:
		}
	}
	testing.expect(tst, found_grad && found_blur && found_custom)
}

@(test)
test_walk_radial_four_corner_and_zero_alpha_skip :: proc(tst: ^testing.T) {
	ctx := walk_ctx()
	defer destroy_context(&ctx)
	begin_frame(&ctx, Vec2{400, 200}, 1, 0)
	row(&ctx, Options{width = sizing_fixed(400), height = sizing_fixed(200)})
	push_alpha(&ctx, 0.5)
	gradient(&ctx, Options{key = 0x8B010, width = sizing_fixed(40), height = sizing_fixed(40), rotation = 0.25},
		gradient_radial({0.5, 0.5}, 0.25, []Gradient_Stop{{0, {1, 1, 1, 1}}, {1, {0, 0, 0, 1}}}))
	gradient(&ctx, Options{key = 0x8B011, width = sizing_fixed(40), height = sizing_fixed(40)},
		gradient_corners({1, 0, 0, 1}, {0, 1, 0, 1}, {0, 0, 1, 1}, {1, 1, 1, 1}))
	pop_alpha(&ctx)
	push_alpha(&ctx, 0.0)
	gradient(&ctx, Options{key = 0x8B012, width = sizing_fixed(20), height = sizing_fixed(20)}, gradient_linear({0, 0}, {1, 0}, []Gradient_Stop{{0, {1, 1, 1, 1}}}))
	custom_shader(&ctx, Options{key = 0x8B013, width = sizing_fixed(20), height = sizing_fixed(20)}, 3, []u8{1})
	effect(&ctx, Options{key = 0x8B014, width = sizing_fixed(20), height = sizing_fixed(20)}, effect_blur(4))
	pop_alpha(&ctx)
	end(&ctx)
	testing.expect(tst, end_frame(&ctx) == .None)

	cl := &ctx.cmds
	testing.expect(tst, count_tag(cl, .Effect) == 2, "faded effects skipped")
	testing.expect(tst, count_tag(cl, .Custom) == 0, "faded custom skipped")
	for &c in cl.cmds {
		if c.tag != .Effect { continue }
		p := cl.effects[c.payload]
		if p.grad_kind == .Radial {
			testing.expect(tst, p.p0[0] == 0.5 && p.p0[1] == 0.5)
			testing.expect(tst, p.p1[0] == 0.25 && p.radius == 0.25, "radial radius")
			testing.expect(tst, cl.grad_stops[p.stop_off].color.a == 0.5)
			testing.expect(tst, r.cmd_xform_idx(&c) >= 0)
		} else if p.grad_kind == .Four_Corner {
			testing.expect(tst, p.stop_cnt == 0, "corners carry no stops")
			testing.expect(tst, p.corners[0].r == 1 && p.corners[0].a == 0.5, "corner alpha baked")
			testing.expect(tst, p.corners[3].r == 1 && p.corners[3].g == 1 && p.corners[3].a == 0.5)
		}
	}
}

draw_effect_stacks :: proc(dl: ^Draw_List, rect: Rect, user: rawptr) {
	dl_push_alpha(dl, 0.5)
	dl_push_xform(dl, r.xform_translate(5, 7))
	dl_push_clip(dl, Clip_Rect{rect = Rect{0, 0, 50, 50}})
	dl_push_aa(dl, .Aliased)
	dl_push_blend(dl, .Additive)
	dl_set_layer(dl, 3)
	stops := []Gradient_Stop{{0, {1, 0, 0, 1}}, {1, {0, 0, 1, 1}}}
	dl_gradient(dl, Rect{2, 3, 20, 10}, gradient_linear({0, 0}, {1, 0}, stops), {2, 2, 2, 2})
	dl_effect(dl, Rect{4, 5, 10, 20}, effect_blur(3, {0.5, 0.5, 0.5, 0.5}), {1, 1, 1, 1})
	dl_custom_shader(dl, Rect{6, 7, 8, 8}, 9, []u8{1, 2, 3})
	dl_custom_shader(dl, Rect{6, 7, 8, 8}, 10, []u8{4, 5})
	dl_restore_layer(dl)
	dl_pop_blend(dl)
	dl_pop_aa(dl)
	dl_pop_clip(dl)
	dl_pop_xform(dl)
	dl_pop_alpha(dl)
}

@(test)
test_draw_list_effect_custom_stacks :: proc(tst: ^testing.T) {
	ctx := walk_ctx()
	defer destroy_context(&ctx)
	begin_frame(&ctx, Vec2{400, 200}, 1, 0)
	row(&ctx, Options{width = sizing_fixed(400), height = sizing_fixed(200)})
	custom_draw(&ctx, Options{key = 0x8B020, width = sizing_fixed(100), height = sizing_fixed(100)}, draw_effect_stacks)
	end(&ctx)
	testing.expect(tst, end_frame(&ctx) == .None)

	cl := &ctx.cmds
	testing.expect(tst, count_tag(cl, .Effect) == 2, "dl_gradient + dl_effect")
	testing.expect(tst, count_tag(cl, .Custom) == 2, "two dl_custom_shader records")
	seen := 0
	for i in 0..<len(cl.cmds) {
		c := &cl.cmds[i]
		if c.tag != .Effect && c.tag != .Custom { continue }
		seen += 1
		testing.expect(tst, c.layer == 3, "layer stack applied")
		testing.expect(tst, c.coverage == .Aliased, "AA stack applied")
		testing.expect(tst, c.blend == .Additive, "blend stack applied")
		testing.expect(tst, c.clip_idx >= 0, "clip stack applied")
		xi := r.cmd_xform_idx(c)
		testing.expect(tst, xi >= 0 && cl.xforms[xi].tx == 5 && cl.xforms[xi].ty == 7, "xform stack applied")
		switch c.tag {
		case .Effect:
			p := cl.effects[c.payload]
			if p.kind == .Gradient {
				testing.expect(tst, p.stop_cnt == 2 && cl.grad_stops[p.stop_off].color.a == 0.5, "dl alpha baked in stops")
				testing.expect(tst, p.radii[0] == 2 && p.p0[0] == 0 && p.p1[0] == 1)
			} else {
				testing.expect(tst, p.radius == 3 && p.tint.a == 0.25, "dl alpha baked in blur tint")
				testing.expect(tst, p.radii[0] == 1)
			}
		case .Custom:
			p := cl.customs[c.payload]
			if p.shader_id == 9 {
				testing.expect(tst, p.data_off == 0 && p.data_len == 3)
				testing.expect(tst, cl.custom_data[0] == 1 && cl.custom_data[2] == 3)
			} else {
				testing.expect(tst, p.shader_id == 10 && p.data_off == 256 && p.data_len == 2, "second blob aligned")
				testing.expect(tst, cl.custom_data[256] == 4 && cl.custom_data[257] == 5)
			}
		case .Rect, .Text, .Image, .Path:
		}
	}
	testing.expect(tst, seen == 4)
}

@(test)
test_walk_squish_rotation_xform_stamp :: proc(tst: ^testing.T) {
	ctx := walk_ctx()
	defer destroy_context(&ctx)
	begin_frame(&ctx, Vec2{400, 200}, 1, 0)
	row(&ctx, Options{width = sizing_fixed(400), height = sizing_fixed(200)})
	box(&ctx, Options{
		key = 0x5915, width = sizing_fixed(100), height = sizing_fixed(50),
		bg = pack_srgb8(0, 200, 0, 255),
		squish = 0.5, squish_at = .TopLeft,
	})
	box(&ctx, Options{
		key = 0x907A7E, width = sizing_fixed(100), height = sizing_fixed(50),
		bg = pack_srgb8(0, 0, 200, 255),
		rotation = 1.5707963,
	})
	end(&ctx)
	testing.expect(tst, end_frame(&ctx) == .None)

	cl := &ctx.cmds
	testing.expect(tst, len(cl.xforms) >= 2, "two transforms interned")
	squished := false
	rotated := false
	for ci in 0..<len(cl.cmds) {
		c := &cl.cmds[ci]
		if c.tag != .Rect { continue }
		xi := r.cmd_xform_idx(c)
		if xi < 0 { continue }
		x := cl.xforms[xi]
		if c.rect[2] == 100 && !squished {
			// squish about top-left (0,0): scale 0.5, no translation
			testing.expect(tst, x.a == 0.5 && x.d == 0.5 && x.tx == 0 && x.ty == 0, "squish about corner")
			squished = true
		} else if c.rect[0] == 100 && !rotated {
			// rotation about rect center (150, 25): a≈0, c≈1
			testing.expect(tst, x.a < 0.01 && x.c > 0.99, "rotation quarter turn")
			rotated = true
		}
	}
	testing.expect(tst, squished && rotated, "both decor transforms stamped")
}

@(test)
test_float_escapes_local_clip_and_stamps_bound :: proc(tst: ^testing.T) {
	ctx := walk_ctx()
	defer destroy_context(&ctx)
	ANCH :: u64(0xB0A1)
	FLOAT :: u64(0xB0A2)
	BOUND :: u64(0xB0A3)
	begin_frame(&ctx, Vec2{400, 200}, 1, 0)
	row(&ctx, Options{width = sizing_fixed(400), height = sizing_fixed(200)})
	row(&ctx, Options{key = 0xB0A0, width = sizing_fixed(100), height = sizing_fixed(50), clip = .Local})
	box(&ctx, Options{key = ANCH, width = sizing_fixed(40), height = sizing_fixed(20)})
	box(&ctx, Options{
		key = FLOAT, width = sizing_fixed(120), height = sizing_fixed(60),
		bg = pack_srgb8(200, 20, 20, 255),
		float = Float_Spec{anchor = ANCH, at = .Below},
	})
	end(&ctx)
	end(&ctx)
	testing.expect(tst, end_frame(&ctx) == .None)
	local_idx := find_node_index(&ctx, 0xB0A0)
	float_idx := find_node_index(&ctx, FLOAT)
	testing.expect(tst, local_idx >= 0 && float_idx >= 0)
	if local_idx >= 0 && float_idx >= 0 {
		testing.expect(tst, ctx.walk_clip[local_idx] != r.NO_CLIP, "local box clipped")
		testing.expect(tst, ctx.walk_clip[float_idx] == r.NO_CLIP, "float escapes Local clip")
	}

	begin_frame(&ctx, Vec2{400, 200}, 1, 16)
	row(&ctx, Options{width = sizing_fixed(400), height = sizing_fixed(200)})
	row(&ctx, Options{
		key = BOUND, width = sizing_fixed(100), height = sizing_fixed(100),
		clip = .Bound, radius = 8,
	})
	row(&ctx, Options{width = sizing_fixed(80), height = sizing_fixed(40), clip = .Local})
	box(&ctx, Options{key = ANCH, width = sizing_fixed(40), height = sizing_fixed(20)})
	end(&ctx)
	box(&ctx, Options{
		key = FLOAT, width = sizing_fixed(120), height = sizing_fixed(60),
		bg = pack_srgb8(20, 200, 20, 255),
		float = Float_Spec{anchor = ANCH, at = .Below},
	})
	end(&ctx)
	end(&ctx)
	testing.expect(tst, end_frame(&ctx) == .None)
	bound_idx := find_node_index(&ctx, BOUND)
	float_idx = find_node_index(&ctx, FLOAT)
	testing.expect(tst, bound_idx >= 0 && float_idx >= 0)
	if bound_idx >= 0 && float_idx >= 0 {
		testing.expect(tst, ctx.walk_clip[bound_idx] != r.NO_CLIP, "bound emits clip")
		testing.expect(tst, ctx.walk_clip[float_idx] == ctx.walk_clip[bound_idx], "float takes Bound ancestor clip")
	}
}

@(test)
test_float_anchored_placement :: proc(tst: ^testing.T) {
	ctx := walk_ctx()
	defer destroy_context(&ctx)
	ANCH :: u64(0xA11C0)
	POP :: u64(0xF09123)
	// anchor at top-left-ish, float Below it with keep_inside
	begin_frame(&ctx, Vec2{400, 200}, 1, 0)
	row(&ctx, Options{width = sizing_fixed(400), height = sizing_fixed(200)})
	box(&ctx, Options{key = ANCH, width = sizing_fixed(80), height = sizing_fixed(30)})
	box(&ctx, Options{
		key = POP, width = sizing_fixed(120), height = sizing_fixed(50),
		bg = pack_srgb8(10, 10, 10, 255),
		float = Float_Spec{anchor = ANCH, at = .Below, dy = 4, keep_inside = true},
	})
	end(&ctx)
	testing.expect(tst, end_frame(&ctx) == .None)
	// second identical frame: last_rect now reads frame 1's placement
	begin_frame(&ctx, Vec2{400, 200}, 1, 16)
	row(&ctx, Options{width = sizing_fixed(400), height = sizing_fixed(200)})
	box(&ctx, Options{key = ANCH, width = sizing_fixed(80), height = sizing_fixed(30)})
	box(&ctx, Options{
		key = POP, width = sizing_fixed(120), height = sizing_fixed(50),
		bg = pack_srgb8(10, 10, 10, 255),
		float = Float_Spec{anchor = ANCH, at = .Below, dy = 4, keep_inside = true},
	})
	end(&ctx)
	testing.expect(tst, end_frame(&ctx) == .None)
	r, ok := last_rect(&ctx, POP)
	testing.expect(tst, ok)
	testing.expect(tst, r.y == 34, "float placed below anchor + dy (next-frame readback)")
	testing.expect(tst, r.x == 0, "float left-aligned with anchor")

	// AboveEnd at right edge with keep_inside: flips if needed, stays in window
	begin_frame(&ctx, Vec2{400, 200}, 1, 16)
	row(&ctx, Options{width = sizing_fixed(400), height = sizing_fixed(200), justify = .End})
	box(&ctx, Options{key = ANCH, width = sizing_fixed(80), height = sizing_fixed(30)})
	box(&ctx, Options{
		key = POP, width = sizing_fixed(120), height = sizing_fixed(50),
		bg = pack_srgb8(10, 10, 10, 255),
		float = Float_Spec{anchor = ANCH, at = .AboveEnd, dy = 4, keep_inside = true},
	})
	end(&ctx)
	testing.expect(tst, end_frame(&ctx) == .None)
	begin_frame(&ctx, Vec2{400, 200}, 1, 32)
	row(&ctx, Options{width = sizing_fixed(400), height = sizing_fixed(200), justify = .End})
	box(&ctx, Options{key = ANCH, width = sizing_fixed(80), height = sizing_fixed(30)})
	box(&ctx, Options{
		key = POP, width = sizing_fixed(120), height = sizing_fixed(50),
		bg = pack_srgb8(10, 10, 10, 255),
		float = Float_Spec{anchor = ANCH, at = .AboveEnd, dy = 4, keep_inside = true},
	})
	end(&ctx)
	testing.expect(tst, end_frame(&ctx) == .None)
	r2, ok2 := last_rect(&ctx, POP)
	testing.expect(tst, ok2)
	testing.expect(tst, r2.x + r2.w <= 400 && r2.x >= 0, "keep_inside: horizontally inside window")
	testing.expect(tst, r2.y >= 0 && r2.y + r2.h <= 200, "keep_inside: vertically inside window (flipped below)")
}

@(test)
test_walk_own_shadow_not_clipped_by_local_clip :: proc(tst: ^testing.T) {
	ctx := walk_ctx()
	defer destroy_context(&ctx)
	begin_frame(&ctx, Vec2{400, 300}, 1, 0)
	column(&ctx, Options{width = sizing_fixed(400), height = sizing_fixed(300)})
	column(&ctx, Options{
		width = sizing_fixed(120), height = sizing_fixed(80),
		bg = pack_srgb8(40, 44, 52, 255),
		radius = 8,
		clip = .Local,
		shadow = pack_srgb8(0, 0, 0, 180), shadow_blur = 12, shadow_dy = 4,
	})
	box(&ctx, Options{width = sizing_fixed(200), height = sizing_fixed(30), bg = pack_srgb8(200, 40, 40, 255)})
	end(&ctx)
	end(&ctx)
	testing.expect(tst, end_frame(&ctx) == .None)

	cl := &ctx.cmds
	card_clip := i32(-99)
	child_clip := i32(-99)
	for c in cl.cmds {
		if c.tag != .Rect { continue }
		if c.rect[2] == 120 && c.rect[3] == 80 { card_clip = c.clip_idx }
		if c.rect[2] == 200 && c.rect[3] == 30 { child_clip = c.clip_idx }
	}
	testing.expect(tst, card_clip == r.NO_CLIP, "card's own decor/shadow uses outer clip (not clipped by own Local clip)")
	testing.expect(tst, child_clip >= 0, "overflowing child inside card inherits card's Local clip")
}

@(test)
test_label_default_word_wrap_and_opt_out :: proc(tst: ^testing.T) {
	ctx := walk_ctx()
	defer destroy_context(&ctx)
	cache, face := t.for_tests(context.allocator)
	defer t.deinit(&cache)
	ctx.text_cache = &cache

	long := "Arbitration check: palette/menu/tooltip above or below this card."
	m := t.face_metrics(&cache, face, 14)
	line_h := m.ascent + m.descent + m.line_gap

	// 1. Default wrap (.Word) wraps a Fit label inside a Fixed column (modal card)
	begin_frame(&ctx, {600, 300}, 1, 0)
	lk_fixed := key(&ctx, "lbl_fixed")
	lk_nowrap := key(&ctx, "lbl_nowrap")
	column(&ctx, Options{width = sizing_fixed(200), height = sizing_fit(), pad = pad_all(10)})
	label(&ctx, long, Options{key = lk_fixed, font = face, font_size = 14})
	label(&ctx, long, Options{key = lk_nowrap, font = face, font_size = 14, wrap = .None})
	end(&ctx)
	testing.expect(tst, end_frame(&ctx) == .None)
	ct := cur_tree(&ctx)
	fi := find_node_index(&ctx, lk_fixed)
	ni := find_node_index(&ctx, lk_nowrap)
	testing.expect(tst, ct.sizes[fi].x <= 180.01, "default wrapped Fit label fits inside fixed column inner width")
	testing.expect(tst, f32(ct.sizes[fi].y) >= 2 * line_h - 0.01, "default wrapped label spans multiple lines")
	testing.expect(tst, ct.sizes[ni].x > 200, "wrap=.None keeps full single-line width")
	testing.expect(tst, abs_f32(f32(ct.sizes[ni].y) - line_h) < 0.01, "wrap=.None stays 1 line tall")

	// 2. Default wrap (.Word) also clamps a Fit label inside a Fill split column
	begin_frame(&ctx, {400, 300}, 1, 16)
	lk_fill := key(&ctx, "lbl_fill")
	row(&ctx, Options{width = sizing_fixed(400), height = sizing_fixed(300)})
	column(&ctx, Options{width = sizing_fill(1), height = sizing_fill(1), pad = pad_all(10)})
	label(&ctx, long, Options{key = lk_fill, font = face, font_size = 14})
	end(&ctx)
	box(&ctx, Options{width = sizing_fill(1), height = sizing_fill(1)})
	end(&ctx)
	testing.expect(tst, end_frame(&ctx) == .None)
	ct2 := cur_tree(&ctx)
	fli := find_node_index(&ctx, lk_fill)
	testing.expect(tst, ct2.sizes[fli].x <= 180.01, "wrapped Fit label clamped to Fill column inner width (180px)")
	testing.expect(tst, f32(ct2.sizes[fli].y) >= 2 * line_h - 0.01, "wrapped Fit label in Fill column grows vertically")
}

@(test)
test_font_inheritance_override_body_inside_mono :: proc(tst: ^testing.T) {
	// Regression: Font_Id(0) used to alias the first loaded font AND mean
	// "unset/inherit", making it impossible to override back to body inside
	// a mono container or span. With 1-based Font_Id and FONT_NONE == 0,
	// body (1) inside mono (2) overrides cleanly.
	ctx := walk_ctx()
	defer destroy_context(&ctx)
	tc: t.Cache
	tc.disable_system_fonts = true
	testing.expect(tst, t.init(&tc, context.allocator) == .None)
	defer t.deinit(&tc)
	body_bytes := #load("../text/testdata/fonts/LiberationSans-Regular.ttf", []u8)
	mono_bytes := #load("../text/testdata/fonts/Cousine-Regular.ttf", []u8)
	body, berr := t.declare_font_from_bytes(&tc, body_bytes)
	mono, merr := t.declare_font_from_bytes(&tc, mono_bytes)
	testing.expect(tst, berr == .None && merr == .None)
	testing.expect(tst, body == t.Font_Id(1) && mono == t.Font_Id(2))
	ctx.text_cache = &tc
	ctx.default_font = body

	K_INH :: u64(0xF0A70001)
	K_OVR :: u64(0xF0A70002)
	begin_frame(&ctx, Vec2{400, 100}, 1, 0)
	column(&ctx, Options{width = sizing_fixed(400), height = sizing_fixed(100), font = mono})
	label(&ctx, "inherited", Options{key = K_INH, font_size = 16})
	label(&ctx, "override", Options{key = K_OVR, font = body, font_size = 16})
	end(&ctx)
	testing.expect(tst, end_frame(&ctx) == .None)

	tt := cur_tree(&ctx)
	idx_inh, ok1 := lookup_cur(&ctx, K_INH)
	idx_ovr, ok2 := lookup_cur(&ctx, K_OVR)
	testing.expect(tst, ok1 && ok2)
	if ok1 && ok2 {
		te_inh := &tt.extras[tt.nodes[idx_inh].extra_idx].data.(Text_Extra)
		te_ovr := &tt.extras[tt.nodes[idx_ovr].extra_idx].data.(Text_Extra)
		testing.expect(tst, t.Font_Id(te_inh.style) == mono, "FONT_NONE inherits parent mono")
		testing.expect(tst, t.Font_Id(te_ovr.style) == body, "explicit body overrides parent mono")
	}
}

@(test)
test_image_rounded_clip_and_border_over :: proc(tst: ^testing.T) {
	ctx := walk_ctx()
	defer destroy_context(&ctx)

	begin_frame(&ctx, Vec2{200, 200}, 1, 0)
	texture(&ctx, Options{
		width = sizing_fixed(80),
		height = sizing_fixed(80),
		bg = pack_srgb8(10, 20, 30, 255),
		radii4 = {12, 12, 12, 12},
		radii4_set = true,
		border_w = 2,
		border = pack_srgb8(255, 255, 255, 255),
	}, 1, 1, 80, 80)
	testing.expect(tst, end_frame(&ctx) == .None)

	cl := &ctx.cmds
	testing.expect(tst, len(cl.cmds) == 3, "bg rect, then image, then border-only rect")
	if len(cl.cmds) == 3 {
		bg_cmd := cl.cmds[0]
		img_cmd := cl.cmds[1]
		brd_cmd := cl.cmds[2]
		testing.expect(tst, bg_cmd.tag == .Rect)
		testing.expect(tst, img_cmd.tag == .Image)
		testing.expect(tst, brd_cmd.tag == .Rect)

		// Pre-image rect has fill and no border
		bg_p := cl.rects[bg_cmd.payload]
		testing.expect(tst, bg_p.fill.a > 0 && bg_p.border_w == 0)

		// Image command is clipped to the node's rounded rect
		testing.expect(tst, img_cmd.clip_idx != r.NO_CLIP)
		if img_cmd.clip_idx != r.NO_CLIP {
			ce := cl.clips[img_cmd.clip_idx]
			testing.expect(tst, ce.kind == .RRect)
			testing.expect(tst, ce.radii == [4]f32{12, 12, 12, 12})
		}

		// Post-image rect has border and transparent fill
		brd_p := cl.rects[brd_cmd.payload]
		testing.expect(tst, brd_p.fill.a == 0 && brd_p.border_w == 2 && brd_p.border.a > 0)
		testing.expect(tst, brd_p.radius_tl == 12 && brd_p.radius_br == 12)
	}
}

@(test)
test_dl_push_clip_is_node_local :: proc(tst: ^testing.T) {
	ctx := walk_ctx()
	defer destroy_context(&ctx)

	draw_cb :: proc(dl: ^Draw_List, rect: Rect, user: rawptr) {
		dl_push_clip(dl, Clip_Rect{rect = Rect{10, 20, 50, 40}})
		dl_rect(dl, Rect{12, 22, 20, 10}, {1, 0, 0, 1})
		dl_pop_clip(dl)

		pts := [3]Vec2{{5, 5}, {45, 5}, {25, 35}}
		dl_push_clip(dl, Clip_Path{rect = Rect{5, 5, 40, 30}, pts = pts[:]})
		dl_rect(dl, Rect{10, 10, 15, 15}, {0, 1, 0, 1})
		dl_pop_clip(dl)
	}

	begin_frame(&ctx, Vec2{400, 300}, 1, 0)
	row(&ctx, Options{width = sizing_fixed(400), height = sizing_fixed(300), pad = {l = 200, t = 100}})
	custom_draw(&ctx, Options{key = 0xC119001, width = sizing_fixed(100), height = sizing_fixed(80), clip = .Local}, draw_cb)
	end(&ctx)
	testing.expect(tst, end_frame(&ctx) == .None)

	cl := &ctx.cmds
	testing.expect(tst, len(cl.cmds) == 2, "two rect cmds emitted")
	if len(cl.cmds) == 2 {
		c0 := cl.cmds[0]
		testing.expect(tst, c0.clip_idx != r.NO_CLIP)
		if c0.clip_idx != r.NO_CLIP {
			ce := cl.clips[c0.clip_idx]
			testing.expect(tst, ce.kind == .Rect)
			testing.expect(tst, ce.rect == [4]f32{210, 120, 50, 40}, "Clip_Rect translated to target space")
		}
		c1 := cl.cmds[1]
		testing.expect(tst, c1.clip_idx != r.NO_CLIP)
		if c1.clip_idx != r.NO_CLIP {
			ce := cl.clips[c1.clip_idx]
			testing.expect(tst, ce.kind == .Path)
			testing.expect(tst, ce.rect == [4]f32{205, 105, 40, 30}, "Clip_Path rect translated to target space")
			testing.expect(tst, ce.path_cnt == 3)
			if ce.path_cnt == 3 {
				p0 := cl.path_pts[ce.path_off]
				testing.expect(tst, p0.x == 205 && p0.y == 105, "Clip_Path points translated to target space")
			}
		}
	}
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
