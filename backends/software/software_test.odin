package software

import "core:simd"
import "core:testing"
import "core:mem"
import r "chiib:render"
import img "chiib:images"
import ui "chiib:ui"
import wdg "chiib:widgets"
import t "chiib:text"

W, H :: 64, 48

setup :: proc() -> (Backend, Pixmap, r.CmdList) {
	b: Backend
	backend_init(&b, context.allocator)
	p := pixmap_new(&b, W, H)
	pixmap_clear(&p, {})
	cl: r.CmdList
	return b, p, cl
}

teardown :: proc(b: ^Backend, p: ^Pixmap, cl: ^r.CmdList) {
	r.cmdlist_free(cl)
	pixmap_free(p, b)
	backend_deinit(b)
}

px_at :: proc(p: ^Pixmap, x, y: i32) -> r.Color {
	i := int(y * p.w + x) * 4
	return {p.px[i], p.px[i+1], p.px[i+2], p.px[i+3]}
}

approx :: proc(a, b, tol: f32) -> bool {
	d := a - b
	if d < 0 { d = -d }
	return d <= tol
}

rect_rec :: proc(cl: ^r.CmdList, x, y, w, h: f32, fill: r.Color) {
	pi := i32(len(cl.rects))
	append(&cl.rects, r.Rect_Payload{fill = fill})
	r.cmdlist_emit(cl, r.Cmd{tag = .Rect, blend = .Over, coverage = .Analytic, clip_idx = r.NO_CLIP, payload = pi, rect = {x, y, w, h}})
}

@(test)
test_exact_opaque_rect :: proc(tst: ^testing.T) {
	b, p, cl := setup()
	defer teardown(&b, &p, &cl)
	rect_rec(&cl, 10, 10, 20, 20, r.srgb8(255, 0, 0, 255))
	render(&b, &p, &cl, {}, nil, nil)
	// exact golden: interior pixel is exactly linear red premult (1,0,0,1)
	testing.expect(tst, px_at(&p, 15, 15) == r.Color{1, 0, 0, 1}, "interior exact")
	testing.expect(tst, px_at(&p, 10, 10) == r.Color{1, 0, 0, 1}, "corner exact (integer edge)")
	testing.expect(tst, px_at(&p, 29, 29) == r.Color{1, 0, 0, 1})
	testing.expect(tst, px_at(&p, 9, 15) == r.Color{}, "outside unpainted")
	testing.expect(tst, px_at(&p, 30, 15) == r.Color{}, "outside unpainted")
	out := composite_to_srgb8(&p, context.allocator)
	defer delete(out)
	// sRGB8 golden: pure red
	si := (15 * W + 15) * 4
	testing.expect(tst, out[si] == 255 && out[si+1] == 0 && out[si+2] == 0 && out[si+3] == 255)
}

@(test)
test_blend_math :: proc(tst: ^testing.T) {
	b, p, cl := setup()
	defer teardown(&b, &p, &cl)
	// over: 50% white over opaque black
	pi0 := i32(len(cl.rects)); append(&cl.rects, r.Rect_Payload{fill = {0, 0, 0, 1}})
	r.cmdlist_emit(&cl, r.Cmd{tag = .Rect, clip_idx = r.NO_CLIP, payload = pi0, rect = {0, 0, W, H}})
	pi1 := i32(len(cl.rects)); append(&cl.rects, r.Rect_Payload{fill = {1, 1, 1, 0.5}})
	r.cmdlist_emit(&cl, r.Cmd{tag = .Rect, clip_idx = r.NO_CLIP, payload = pi1, rect = {0, 0, W, H}})
	render(&b, &p, &cl, {}, nil, nil)
	c := px_at(&p, 5, 5)
	testing.expect(tst, approx(c.r, 0.5, 1e-6) && approx(c.a, 1, 1e-6), "over math exact")

	// additive + copy on a fresh target
	pixmap_clear(&p, {})
	clear(&cl.cmds)
	clear(&cl.rects)
	pi := i32(len(cl.rects)); append(&cl.rects, r.Rect_Payload{fill = {1, 0, 0, 1}})
	r.cmdlist_emit(&cl, r.Cmd{tag = .Rect, blend = .Additive, clip_idx = r.NO_CLIP, payload = pi, rect = {0, 0, W, H}})
	pi = i32(len(cl.rects)); append(&cl.rects, r.Rect_Payload{fill = {0, 1, 0, 1}})
	r.cmdlist_emit(&cl, r.Cmd{tag = .Rect, blend = .Additive, clip_idx = r.NO_CLIP, payload = pi, rect = {0, 0, W, H}})
	render(&b, &p, &cl, {}, nil, nil)
	c = px_at(&p, 5, 5)
	testing.expect(tst, approx(c.r, 1, 1e-6) && approx(c.g, 1, 1e-6) && approx(c.a, 2, 1e-6), "additive sums premult")

	pi = i32(len(cl.rects)); append(&cl.rects, r.Rect_Payload{fill = {0, 0, 1, 1}})
	r.cmdlist_emit(&cl, r.Cmd{tag = .Rect, blend = .Copy, clip_idx = r.NO_CLIP, payload = pi, rect = {0, 0, 10, 10}})
	render(&b, &p, &cl, {}, nil, nil)
	c = px_at(&p, 5, 5)
	testing.expect(tst, approx(c.b, 1, 1e-6) && approx(c.r, 0, 1e-6) && approx(c.a, 1, 1e-6), "copy replaces")
}

@(test)
test_rect_clip_scissor :: proc(tst: ^testing.T) {
	b, p, cl := setup()
	defer teardown(&b, &p, &cl)
	ci := r.cmdlist_push_clip(&cl, r.ClipEntry{kind = .Rect, rect = {10, 10, 20, 20}})
	pi := i32(len(cl.rects)); append(&cl.rects, r.Rect_Payload{fill = {1, 0, 0, 1}})
	r.cmdlist_emit(&cl, r.Cmd{tag = .Rect, payload = pi, clip_idx = ci, rect = {0, 0, W, H}})
	render(&b, &p, &cl, {}, nil, nil)
	testing.expect(tst, px_at(&p, 15, 15).a == 1, "inside clip painted")
	testing.expect(tst, px_at(&p, 5, 5).a == 0, "outside clip scissored")
	testing.expect(tst, px_at(&p, 29, 29).a == 1)
	testing.expect(tst, px_at(&p, 30, 15).a == 0)
}

test_chain: img.Mip_Chain
test_chain_ok := false

resolve_test :: proc(idx: u32, gen: u32, user: rawptr) -> ^img.Mip_Chain {
	_ = user
	if idx == 7 && gen == 1 && test_chain_ok { return &test_chain }
	return nil
}

make_test_chain :: proc() {
	px := []u8{
		255, 0, 0, 255, 0, 255, 0, 255,
		0, 0, 255, 255, 255, 255, 255, 255,
	}
	desc := img.Tex_Desc{format = .Rgba8_Srgb, trc = .Srgb, w = 2, h = 2, pixels = px}
	l0, err := img.convert(desc, context.allocator)
	if err != .None { return }
	chain, cerr := img.mip_chain(l0, 2, 2, context.allocator)
	delete(l0)
	if cerr == .None {
		test_chain = chain
		test_chain_ok = true
	}
}

@(test)
test_image_nearest_exact_and_miss :: proc(tst: ^testing.T) {
	if !test_chain_ok { make_test_chain() }
	testing.expect(tst, test_chain_ok)
	defer delete(test_chain.data)

	b, p, cl := setup()
	defer teardown(&b, &p, &cl)
	pi := i32(len(cl.images))
	append(&cl.images, r.Image_Payload{tex_idx = 7, tex_gen = 1, src = {0, 0, 2, 2}, tint = {1, 1, 1, 1}, filter = .Nearest})
	r.cmdlist_emit(&cl, r.Cmd{tag = .Image, clip_idx = r.NO_CLIP, payload = pi, rect = {10, 10, 2, 2}})
	// stale generation: draws nothing, counted
	pi2 := i32(len(cl.images))
	append(&cl.images, r.Image_Payload{tex_idx = 7, tex_gen = 99, src = {0, 0, 2, 2}, tint = {1, 1, 1, 1}, filter = .Nearest})
	r.cmdlist_emit(&cl, r.Cmd{tag = .Image, clip_idx = r.NO_CLIP, payload = pi2, rect = {20, 10, 2, 2}})
	render(&b, &p, &cl, {}, resolve_test, nil)
	testing.expect(tst, px_at(&p, 10, 10) == r.Color{1, 0, 0, 1}, "red texel exact")
	testing.expect(tst, px_at(&p, 11, 10) == r.Color{0, 1, 0, 1}, "green texel exact")
	testing.expect(tst, px_at(&p, 10, 11) == r.Color{0, 0, 1, 1}, "blue texel exact")
	testing.expect(tst, px_at(&p, 20, 10) == r.Color{}, "stale gen draws nothing")
	testing.expect(tst, b.tex_miss >= 1, "miss counted")
}

@(test)
test_glyph_blit_synthetic :: proc(tst: ^testing.T) {
	b, p, cl := setup()
	defer teardown(&b, &p, &cl)
	alpha := make([]u8, 8 * 8)
	defer delete(alpha)
	for i in 0..<len(alpha) { alpha[i] = 255 }
	atlas := Glyph_Atlas{alpha = alpha, w = 8, h = 8}
	// one white glyph inst at (10,10), run color red
	append(&cl.glyphs, r.Glyph_Inst{glyph_index = 1, face = 0, atlas = {0, 0, 8, 8}, offset = {10, 10}})
	append(&cl.runs, r.Glyph_Run{inst_off = 0, inst_cnt = 1, color = {1, 0, 0, 1}})
	r.cmdlist_emit(&cl, r.Cmd{tag = .Text, clip_idx = r.NO_CLIP, payload = 0, rect = {10, 10, 8, 8}})
	render(&b, &p, &cl, atlas, nil, nil)
	testing.expect(tst, px_at(&p, 12, 12) == r.Color{1, 0, 0, 1}, "glyph blit exact at integer pos")
	testing.expect(tst, px_at(&p, 9, 12).a == 0, "outside glyph unpainted")
}

@(test)
test_glyph_color_premultiplied_atlas_decode :: proc(tst: ^testing.T) {
	b, p, cl := setup()
	defer teardown(&b, &p, &cl)
	// premultiplied sRGB-encoded red at alpha 128/255: byte 128 -> un-premult
	// back to full red, decode linear 1.0, tint white, alpha 128/255
	color := make([]u8, 8 * 8 * 4)
	defer delete(color)
	color[0] = 128; color[1] = 0; color[2] = 0; color[3] = 128
	atlas := Glyph_Atlas{color = color, w = 8, h = 8}
	append(&cl.glyphs, r.Glyph_Inst{glyph_index = 1, face = 0, atlas = {0, 0, 1, 1}, offset = {10, 10}, is_color = true})
	append(&cl.runs, r.Glyph_Run{inst_off = 0, inst_cnt = 1, color = {1, 1, 1, 1}})
	r.cmdlist_emit(&cl, r.Cmd{tag = .Text, clip_idx = r.NO_CLIP, payload = 0, rect = {10, 10, 1, 1}})
	render(&b, &p, &cl, atlas, nil, nil)
	c := px_at(&p, 10, 10)
	a := f32(128) / 255.0
	testing.expectf(tst, approx(c.r, a, 0.02) && approx(c.a, a, 0.01), "premultiplied color glyph un-premultiplies before decode (got %v)", c)
}

@(test)
test_layer_composite :: proc(tst: ^testing.T) {
	b, p, cl := setup()
	defer teardown(&b, &p, &cl)
	rect_rec(&cl, 0, 0, W, H, {1, 0, 0, 1}) // layer 0 red everywhere
	pi := i32(len(cl.rects))
	append(&cl.rects, r.Rect_Payload{fill = {0, 1, 0, 1}})
	r.cmdlist_emit(&cl, r.Cmd{tag = .Rect, layer = 1, clip_idx = r.NO_CLIP, payload = pi, rect = {0, 0, 10, H}})
	render(&b, &p, &cl, {}, nil, nil)
	testing.expect(tst, px_at(&p, 5, 5) == r.Color{0, 1, 0, 1}, "layer1 green over red")
	testing.expect(tst, px_at(&p, 30, 5) == r.Color{1, 0, 0, 1}, "layer0 red remains")
}

@(test)
test_path_fill_and_stroke :: proc(tst: ^testing.T) {
	b, p, cl := setup()
	defer teardown(&b, &p, &cl)
	// square, node-local (paint translates by rect origin (20,10)):
	// absolute (20,10)-(40,30), stroke white width 2 (ring 1px each side)
	pts := []r.Vec2_Like{{0, 0}, {20, 0}, {20, 20}, {0, 20}}
	for pt in pts { append(&cl.path_pts, pt) }
	pi := i32(len(cl.paths))
	append(&cl.paths, r.Path_Payload{
		pts_off = 0, pts_cnt = 4,
		fill = {1, 0, 0, 1},
		stroke = {1, 1, 1, 1}, stroke_width = 2, rule = .Nonzero, closed = true,
	})
	r.cmdlist_emit(&cl, r.Cmd{tag = .Path, clip_idx = r.NO_CLIP, payload = pi, rect = {20, 10, 20, 20}})
	render(&b, &p, &cl, {}, nil, nil)
	center := px_at(&p, 30, 20)
	testing.expect(tst, approx(center.r, 1, 0.05) && approx(center.g, 0, 0.05), "fill center red")
	edge := px_at(&p, 20, 20) // on the stroke ring (left edge x=20, ring [19,21])
	testing.expect(tst, edge.g > 0.5, "stroke ring paints white over fill edge")
	testing.expect(tst, px_at(&p, 10, 10).a == 0, "outside unpainted")
}

@(test)
test_open_path_stroke_caps_and_joins :: proc(tst: ^testing.T) {
	// horizontal line y=20 x in [20,50] width 6 (hw=3)
	render_line :: proc(b: ^Backend, p: ^Pixmap, cl: ^r.CmdList, cap: r.Cap_Style, pts: []r.Vec2_Like, closed: bool) {
		clear(&cl.cmds); clear(&cl.paths); clear(&cl.path_pts); clear(&cl.rects)
		for pt in pts { append(&cl.path_pts, pt) }
		append(&cl.paths, r.Path_Payload{
			pts_off = 0, pts_cnt = i32(len(pts)),
			fill = {}, stroke = {1, 1, 1, 1}, stroke_width = 6,
			cap = cap, join = .Miter, closed = closed,
		})
		r.cmdlist_emit(cl, r.Cmd{tag = .Path, clip_idx = r.NO_CLIP, payload = 0, rect = {0, 0, W, H}})
		pixmap_clear(p, {})
		render(b, p, cl, {}, nil, nil)
	}
	{
		b, p, cl := setup()
		defer teardown(&b, &p, &cl)
		line_pts := []r.Vec2_Like{{20, 20}, {50, 20}}
		render_line(&b, &p, &cl, .Butt, line_pts, false)
		testing.expect(tst, px_at(&p, 35, 20).a > 0.9, "open line body stroked")
		testing.expect(tst, px_at(&p, 35, 17).a > 0.9, "stroke inner edge painted")
		testing.expect(tst, px_at(&p, 35, 16).a < 0.05, "outside half-width unpainted")
		testing.expect(tst, px_at(&p, 19, 20).a < 0.05, "Butt cap stops at endpoint")
		render_line(&b, &p, &cl, .Square, line_pts, false)
		testing.expect(tst, px_at(&p, 18, 20).a > 0.9, "Square cap extends by hw")
		testing.expect(tst, px_at(&p, 52, 20).a > 0.9, "Square cap extends at end")
		testing.expect(tst, px_at(&p, 16, 20).a < 0.05, "Square cap bounded")
		render_line(&b, &p, &cl, .Round, line_pts, false)
		testing.expect(tst, px_at(&p, 18, 20).a > 0.9, "Round cap paints at endpoint + 2")
		testing.expect(tst, px_at(&p, 17, 17).a < 0.2, "Round cap corner outside radius unpainted")
	}
	// joins: corner at (34,20) turning down, width 6 (hw=3)
	{
		b, p, cl := setup()
		defer teardown(&b, &p, &cl)
		bend := []r.Vec2_Like{{20, 20}, {34, 20}, {34, 40}}
		mk :: proc(b: ^Backend, p: ^Pixmap, cl: ^r.CmdList, pts: []r.Vec2_Like, join: r.Join_Style) {
			clear(&cl.cmds); clear(&cl.paths); clear(&cl.path_pts)
			for pt in pts { append(&cl.path_pts, pt) }
			append(&cl.paths, r.Path_Payload{
				pts_off = 0, pts_cnt = i32(len(pts)),
				stroke = {1, 1, 1, 1}, stroke_width = 6,
				cap = .Butt, join = join, closed = false,
			})
			r.cmdlist_emit(cl, r.Cmd{tag = .Path, clip_idx = r.NO_CLIP, payload = 0, rect = {0, 0, W, H}})
			pixmap_clear(p, {})
			render(b, p, cl, {}, nil, nil)
		}
		mk(&b, &p, &cl, bend, .Miter)
		testing.expect(tst, px_at(&p, 36, 18).a > 0.9, "Miter join fills outer corner")
		mk(&b, &p, &cl, bend, .Bevel)
		testing.expect(tst, px_at(&p, 36, 18).a < 0.05, "Bevel join cuts outer corner")
		testing.expect(tst, px_at(&p, 35, 19).a > 0.5, "Bevel still joins the bend near corner")
		mk(&b, &p, &cl, bend, .Round)
		testing.expect(tst, px_at(&p, 36, 18).a > 0.5, "Round join fills outer arc")
	}
	// open path never fills even if fill color is set
	{
		b, p, cl := setup()
		defer teardown(&b, &p, &cl)
		tri := []r.Vec2_Like{{10, 10}, {50, 10}, {30, 40}}
		for pt in tri { append(&cl.path_pts, pt) }
		append(&cl.paths, r.Path_Payload{
			pts_off = 0, pts_cnt = 3, fill = {1, 0, 0, 1}, closed = false,
		})
		r.cmdlist_emit(&cl, r.Cmd{tag = .Path, clip_idx = r.NO_CLIP, payload = 0, rect = {0, 0, W, H}})
		render(&b, &p, &cl, {}, nil, nil)
		testing.expect(tst, px_at(&p, 30, 20).a < 0.01, "open path never fills")
	}
}

@(test)
test_path_points_outside_record_rect_paint :: proc(tst: ^testing.T) {
	b, p, cl := setup()
	defer teardown(&b, &p, &cl)
	tri := []r.Vec2_Like{{0, 0}, {40, 0}, {20, 40}}
	for pt in tri { append(&cl.path_pts, pt) }
	append(&cl.paths, r.Path_Payload{pts_off = 0, pts_cnt = 3, fill = {1, 1, 1, 1}, closed = true})
	r.cmdlist_emit(&cl, r.Cmd{tag = .Path, clip_idx = r.NO_CLIP, payload = 0, rect = {10, 10, 4, 4}})
	render(&b, &p, &cl, {}, nil, nil)
	testing.expect(tst, px_at(&p, 20, 10).a > 0.8, "path points outside the record rect still paint")
}

@(test)
test_rounded_rect_visual :: proc(tst: ^testing.T) {
	b, p, cl := setup()
	defer teardown(&b, &p, &cl)
	pi := i32(len(cl.rects))
	append(&cl.rects, r.Rect_Payload{fill = {1, 1, 1, 1}, radius_tl = 10, radius_tr = 10, radius_br = 10, radius_bl = 10})
	r.cmdlist_emit(&cl, r.Cmd{tag = .Rect, clip_idx = r.NO_CLIP, payload = pi, rect = {10, 10, 40, 40}})
	render(&b, &p, &cl, {}, nil, nil)
	// corner pixel (10,10): center (10.5,10.5), center of rect (30,30) half 20 rad 10
	// sd = |(10.5,10.5)-(20,20)|... q=(19.5-10, 19.5-10)=(9.5,9.5) inside-ish:
	// exact sd = len(max(q,0)) + min(max(qx,qy),0) - rad = 0 + 9.5... wait sign:
	// q = abs(p-c)-(h-rad) = (19.5-10, 19.5-10) = (9.5, 9.5); sd = 13.44 + 0 - 10 = 3.44 -> cov 0
	corner := px_at(&p, 10, 10)
	testing.expect(tst, corner.a == 0, "rounded corner cuts out")
	// pixel just inside the arc along diagonal: (17,17) center (17.5,17.5):
	// |d|=(12.5,12.5), q=(2.5,2.5), sd=3.54-10 <0 -> cov 1
	testing.expect(tst, px_at(&p, 17, 17).a == 1, "inside arc painted")
}

@(test)
test_end_to_end_ui_frame :: proc(tst: ^testing.T) {
	// seam proof: a ui-built frame renders through the software
	// backend with zero ui-side changes
	ctx := ui.Context{measure_proc = proc(text: string, fs: ui.Px, mw: ui.Px) -> ui.Vec2 { return {50, 16} }, measure_font_size = 16}
	defer ui_destroy(&ctx)
	tc: t.Cache
	tc.disable_system_fonts = true
	testing.expect(tst, t.init(&tc, context.allocator) == .None)
	defer t.deinit(&tc)
	font_data := #load("../../text/testdata/fonts/LiberationSans-Regular.ttf", []u8)
	face, ferr := t.declare_font_from_bytes(&tc, font_data)
	testing.expect(tst, ferr == .None)
	ctx.text_cache = &tc
	ctx.default_font = face

	ui.begin_frame(&ctx, {W, H}, 1, 0)
	ui.row(&ctx, ui.Options{width = ui.sizing_fixed(W), height = ui.sizing_fixed(H), bg = ui.pack_srgb8(255, 255, 255, 255)})
	ui.label(&ctx, "Hi", ui.Options{key = 0xE2E2, font = face, font_size = 16, width = ui.sizing_fixed(100), height = ui.sizing_fixed(24)})
	ui.end(&ctx)
	testing.expect(tst, ui.end_frame(&ctx) == .None)

	b: Backend
	backend_init(&b, context.allocator)
	defer backend_deinit(&b)
	p := pixmap_new(&b, W, H)
	defer pixmap_free(&p, &b)
	pixmap_clear(&p, {})
	atlas := Glyph_Atlas{alpha = tc.atlas_alpha, color = tc.atlas_color, w = tc.atlas_w, h = tc.atlas_h}
	render(&b, &p, &ctx.cmds, atlas, nil, nil)
	// background corner: exact white
	testing.expect(tst, px_at(&p, W - 1, H - 1) == r.Color{1, 1, 1, 1}, "bg exact")
	// some glyph ink pixels exist in the label area (dark on white)
	ink := 0
	for y in 0..<24 {
		for x in 0..<60 {
			c := px_at(&p, i32(x), i32(y))
			if c.a > 0.99 && c.r < 0.5 { ink += 1 }
		}
	}
	testing.expect(tst, ink > 5, "glyph pixels rendered")
}

ui_destroy :: proc(ctx: ^ui.Context) {
	ui.destroy_context(ctx)
}

@(test)
test_end_to_end_editor_frame :: proc(tst: ^testing.T) {
	// Editor build (real text, highlights + marks +
	// selection) -> walk wire -> software pixmap. Ink present,
	// highlight tint present, no drops, no backend errors.
	ctx := ui.Context{measure_proc = proc(text: string, fs: ui.Px, mw: ui.Px) -> ui.Vec2 { return {ui.Px(len(text)) * 8, 16} }, measure_font_size = 16}
	defer ui_destroy(&ctx)
	tc: t.Cache
	tc.disable_system_fonts = true
	testing.expect(tst, t.init(&tc, context.allocator) == .None)
	defer t.deinit(&tc)
	font_data := #load("../../text/testdata/fonts/LiberationSans-Regular.ttf", []u8)
	face, ferr := t.declare_font_from_bytes(&tc, font_data)
	testing.expect(tst, ferr == .None)
	ctx.text_cache = &tc
	ctx.default_font = face

	st := wdg.editor_state_new("select a, b\nfrom t where x = 1")
	defer wdg.editor_state_destroy(&st)
	eo := wdg.Editor_Style{
		plain_bg = ui.pack_srgb8(18, 20, 26, 255),
		text_color = ui.pack_srgb8(215, 220, 230, 255),
		selection = ui.pack_srgb8(55, 95, 180, 170),
		mark = ui.pack_srgb8(205, 180, 70, 110),
	}
	wdg.editor_set_highlights(&st, []wdg.Editor_Highlight{
		{lo = 0, hi = 6, color = ui.pack_srgb8(140, 190, 255, 255)},
		{lo = 12, hi = 16, color = ui.pack_srgb8(140, 190, 255, 255)},
	})
	wdg.editor_set_marks(&st, []wdg.Editor_Mark{{lo = 7, hi = 11}})

	ui.begin_frame(&ctx, {480, 320}, 1, 0)
	ui.set_focus(&ctx, 0xED175705)
	ui.row(&ctx, ui.Options{width = ui.sizing_fixed(480), height = ui.sizing_fixed(320)})
	_ = wdg.editor(&ctx, 0xED175705, ui.Options{width = ui.sizing_fixed(460), height = ui.sizing_fixed(300), font = face, font_size = 15}, eo, &st)
	ui.end(&ctx)
	testing.expect(tst, ui.end_frame(&ctx) == .None)
	testing.expect(tst, ctx.glyph_dropped == 0, "no glyph drops on the real path")

	b: Backend
	backend_init(&b, context.allocator)
	defer backend_deinit(&b)
	p := pixmap_new(&b, 480, 320)
	defer pixmap_free(&p, &b)
	pixmap_clear(&p, {})
	atlas := Glyph_Atlas{alpha = tc.atlas_alpha, color = tc.atlas_color, w = tc.atlas_w, h = tc.atlas_h}
	render(&b, &p, &ctx.cmds, atlas, nil, nil)
	testing.expect(tst, b.errors == 0, "no backend errors")

	ink := 0
	highlight_px := false
	for y in 0..<p.h {
		for x in 0..<p.w {
			c := px_at(&p, i32(x), i32(y))
			if c.r + c.g + c.b > 0.6 { ink += 1 }
			if c.b > 0.5 && c.b > c.r + 0.15 && c.g > 0.3 { highlight_px = true }
		}
	}
	testing.expect(tst, ink > 200, "glyph ink present")
	testing.expect(tst, highlight_px, "highlight tint present")
}

// Garbage-wire robustness: random hostile CmdLists (bad indices, NaN /
// huge coords, random tags) must never crash — records skip + count.
@(test)
test_garbage_wire_no_crash :: proc(tst: ^testing.T) {
	b, p, cl := setup()
	defer teardown(&b, &p, &cl)
	seed: u64 = 0xC0FFEE
	next :: proc(s: ^u64) -> u64 {
		s^ += 0x9E3779B97F4A7C15
		z := s^
		z = (z ~ (z >> 30)) * 0xBF58476D1CE4E5B9
		z = (z ~ (z >> 27)) * 0x94D049BB133111EB
		return z ~ (z >> 31)
	}
	fv :: proc(s: ^u64) -> f32 {
		v := next(s)
		switch v % 6 {
		case 0: return f32(next(s) % 200) - 50
		case 1: return 1e30
		case 2: return transmute(f32)u32(next(s)) // arbitrary bits incl NaN
		case 3: return -1e30
		case 4: return 0
		case: return f32(next(s) % 100000)
		}
	}
	for iter in 0..<200 {
		clear(&cl.cmds)
		clear(&cl.rects); clear(&cl.runs); clear(&cl.images); clear(&cl.paths)
		clear(&cl.clips); clear(&cl.glyphs); clear(&cl.path_pts)
		for i in 0..<int(next(&seed) % 40) {
			// sprinkle some valid side-table entries to hit happy paths too
			switch next(&seed) % 5 {
			case 0: append(&cl.rects, r.Rect_Payload{fill = {1, 1, 1, 1}})
			case 1: append(&cl.clips, r.ClipEntry{kind = .Rect, rect = {0, 0, 32, 32}})
			case 2: append(&cl.glyphs, r.Glyph_Inst{atlas = {0, 0, 4, 4}, offset = {5, 5}})
			case 3: append(&cl.runs, r.Glyph_Run{inst_off = 0, inst_cnt = 1, color = {1, 0, 0, 1}})
			case: append(&cl.path_pts, r.Vec2_Like{fv(&seed), fv(&seed)})
			}
			c: r.Cmd
			c.tag = r.Cmd_Tag(next(&seed) % 6)
			c.blend = r.Blend_Mode(next(&seed) % len(r.Blend_Mode))
			c.coverage = r.Coverage_Mode(next(&seed) % 2)
			c.clip_idx = i32(next(&seed) % 4) - 2 // -2..1 (some valid, some bad)
			c.layer = u16(next(&seed) % 3)
			c.payload = i32(next(&seed) % 4) - 1
			c.rect = {fv(&seed), fv(&seed), fv(&seed), fv(&seed)}
			append(&cl.cmds, c)
		}
		// must simply return (a crash fails the whole suite)
		render(&b, &p, &cl, {}, nil, nil)
		pixmap_clear(&p, {})
	}
	testing.expect(tst, b.errors + b.tex_miss + b.clip_miss > 0, "garbage counted, not crashed")
}

@(test)
test_gradient_cpu_twin :: proc(tst: ^testing.T) {
	// pure stop evaluation contract
	stops := []r.Gradient_Stop{
		{0.0, {1, 0, 0, 1}},
		{0.5, {0, 1, 0, 1}},
		{1.0, {0, 0, 1, 1}},
	}
	testing.expect(tst, eval_gradient_stops(stops, -1) == stops[0].color, "clamp low")
	testing.expect(tst, eval_gradient_stops(stops, 2) == stops[2].color, "clamp high")
	mid := eval_gradient_stops(stops, 0.25)
	testing.expect(tst, approx(mid.r, 0.5, 1e-5) && approx(mid.g, 0.5, 1e-5), "linear stop interpolation")

	// linear
	{
		b, p, cl := setup()
		defer teardown(&b, &p, &cl)
		for s in stops { append(&cl.grad_stops, s) }
		append(&cl.effects, r.Effect_Payload{
			kind = .Gradient, grad_kind = .Linear,
			p0 = {0, 0.5}, p1 = {1, 0.5},
			stop_off = 0, stop_cnt = 3,
		})
		r.cmdlist_emit(&cl, r.Cmd{tag = .Effect, blend = .Over, coverage = .Analytic, clip_idx = r.NO_CLIP, payload = 0, rect = {8, 8, 32, 16}})
		render(&b, &p, &cl, {}, nil, nil)
		testing.expect(tst, b.errors == 0)
		c_left := px_at(&p, 16, 16) // u = 8.5/32 ≈ 0.266 → red/green mix
		testing.expect(tst, c_left.r > 0.3 && c_left.g > 0.3 && c_left.b < 0.02 && approx(c_left.a, 1, 1e-4), "linear red-green mix")
		c_right := px_at(&p, 32, 16) // u = 24.5/32 ≈ 0.766 → green/blue mix
		testing.expect(tst, c_right.g > 0.3 && c_right.b > 0.3 && c_right.r < 0.02, "linear green-blue mix")
		testing.expect(tst, px_at(&p, 4, 16).a == 0, "outside rect unpainted")
	}
	// radial + rounded corners + clip
	{
		b, p, cl := setup()
		defer teardown(&b, &p, &cl)
		for s in stops { append(&cl.grad_stops, s) }
		ci := r.cmdlist_push_clip(&cl, r.ClipEntry{kind = .Rect, rect = {16, 8, 20, 32}})
		append(&cl.effects, r.Effect_Payload{
			kind = .Gradient, grad_kind = .Radial,
			p0 = {0.5, 0.5}, p1 = {0.5, 0}, radius = 0.5,
			radii = {8, 8, 8, 8},
			stop_off = 0, stop_cnt = 3,
		})
		r.cmdlist_emit(&cl, r.Cmd{tag = .Effect, blend = .Over, coverage = .Analytic, clip_idx = ci, payload = 0, rect = {16, 8, 32, 32}})
		render(&b, &p, &cl, {}, nil, nil)
		testing.expect(tst, b.errors == 0)
		center := px_at(&p, 32, 24)
		testing.expect(tst, center.r > 0.8 && center.g < 0.15 && center.b < 0.05, "radial center stop")
		edge := px_at(&p, 35, 24) // u≈0.61 → t≈0.22 → red/green mix
		testing.expect(tst, edge.r > 0.3 && edge.g > 0.3 && edge.b < 0.05, "radial mid mix")
		testing.expect(tst, px_at(&p, 16, 8).a < 0.05, "rounded corner cut")
		testing.expect(tst, px_at(&p, 42, 24).a == 0, "clip restricts gradient")
	}
	// four-corner bilinear
	{
		b, p, cl := setup()
		defer teardown(&b, &p, &cl)
		append(&cl.effects, r.Effect_Payload{
			kind = .Gradient, grad_kind = .Four_Corner,
			corners = {{1, 0, 0, 1}, {0, 1, 0, 1}, {0, 0, 1, 1}, {1, 1, 1, 1}},
		})
		r.cmdlist_emit(&cl, r.Cmd{tag = .Effect, blend = .Over, coverage = .Analytic, clip_idx = r.NO_CLIP, payload = 0, rect = {8, 8, 32, 16}})
		render(&b, &p, &cl, {}, nil, nil)
		testing.expect(tst, b.errors == 0)
		midc := px_at(&p, 24, 16)
		testing.expect(tst, approx(midc.r, 0.5, 0.08) && approx(midc.g, 0.5, 0.08) && approx(midc.b, 0.5, 0.08), "four-corner center average")
		tlc := px_at(&p, 9, 9)
		testing.expect(tst, tlc.r > 0.8 && tlc.g < 0.3 && tlc.b < 0.3, "near top-left red")
	}
}

@(test)
test_backdrop_blur_cpu_twin :: proc(tst: ^testing.T) {
	// sharp two-tone backdrop: left red, right blue
	{
		b, p, cl := setup()
		defer teardown(&b, &p, &cl)
		rect_rec(&cl, 0, 0, 32, H, {1, 0, 0, 1})
		rect_rec(&cl, 32, 0, 32, H, {0, 0, 1, 1})
		// blur straddling the seam with rounded corners, transparent tint
		append(&cl.effects, r.Effect_Payload{
			kind = .Backdrop_Blur, radius = 6,
			radii = {8, 8, 8, 8},
			tint = {},
		})
		r.cmdlist_emit(&cl, r.Cmd{tag = .Effect, blend = .Over, coverage = .Analytic, clip_idx = r.NO_CLIP, payload = 0, rect = {14, 12, 36, 24}})
		render(&b, &p, &cl, {}, nil, nil)
		testing.expect(tst, b.errors == 0)
		seam := px_at(&p, 31, 24)
		testing.expect(tst, seam.r > 0.25 && seam.b > 0.25 && approx(seam.a, 1, 0.05), "seam averages both halves")
		seam_r := px_at(&p, 32, 24)
		testing.expect(tst, seam_r.r > 0.25 && seam_r.b > 0.25, "seam other side also averaged")
		far_in := px_at(&p, 17, 24)
		testing.expect(tst, far_in.r > 0.8 && far_in.b < 0.15, "deep inside keeps red tone")
		outside := px_at(&p, 5, 24)
		testing.expect(tst, outside == r.Color{1, 0, 0, 1}, "outside blur bounds untouched (sharp)")
		outside_r := px_at(&p, 60, 24)
		testing.expect(tst, outside_r == r.Color{0, 0, 1, 1}, "outside right half untouched")
		corner := px_at(&p, 14, 12)
		testing.expect(tst, corner == r.Color{1, 0, 0, 1}, "rounded corner leaves backdrop untouched")
	}
	// clip restricts the blurred composite
	{
		b, p, cl := setup()
		defer teardown(&b, &p, &cl)
		rect_rec(&cl, 0, 0, 32, H, {1, 0, 0, 1})
		rect_rec(&cl, 32, 0, 32, H, {0, 0, 1, 1})
		ci := r.cmdlist_push_clip(&cl, r.ClipEntry{kind = .Rect, rect = {0, 0, 32, H}})
		append(&cl.effects, r.Effect_Payload{kind = .Backdrop_Blur, radius = 6, tint = {1, 1, 1, 0.25}})
		r.cmdlist_emit(&cl, r.Cmd{tag = .Effect, blend = .Over, coverage = .Analytic, clip_idx = ci, payload = 0, rect = {14, 12, 36, 24}})
		render(&b, &p, &cl, {}, nil, nil)
		testing.expect(tst, b.errors == 0)
		inside := px_at(&p, 30, 24)
		testing.expect(tst, inside.r > 0.25 && inside.b > 0.2, "clipped side blurred+tinted")
		beyond := px_at(&p, 40, 24)
		testing.expect(tst, beyond == r.Color{0, 0, 1, 1}, "outside clip untouched")
	}
	// malformed payload skips + counts
	{
		b, p, cl := setup()
		defer teardown(&b, &p, &cl)
		append(&cl.effects, r.Effect_Payload{kind = .Gradient, grad_kind = .Linear, stop_off = 10, stop_cnt = 2})
		r.cmdlist_emit(&cl, r.Cmd{tag = .Effect, blend = .Over, coverage = .Analytic, clip_idx = r.NO_CLIP, payload = 0, rect = {8, 8, 20, 20}})
		render(&b, &p, &cl, {}, nil, nil)
		testing.expect(tst, b.errors == 1, "bad stop range counted")
		testing.expect(tst, px_at(&p, 12, 12).a == 0, "malformed effect paints nothing")
	}
}

@(test)
test_custom_shader_skipped_counted :: proc(tst: ^testing.T) {
	b, p, cl := setup()
	defer teardown(&b, &p, &cl)
	append(&cl.customs, r.Custom_Payload{shader_id = 1, data_off = 0, data_len = 0})
	r.cmdlist_emit(&cl, r.Cmd{tag = .Custom, blend = .Over, coverage = .Analytic, clip_idx = r.NO_CLIP, payload = 0, rect = {10, 10, 20, 20}})
	render(&b, &p, &cl, {}, nil, nil)
	testing.expect(tst, b.custom_skipped == 1, "custom shader skipped and counted")
	testing.expect(tst, b.errors == 0, "capability gate is not an error")
	testing.expect(tst, px_at(&p, 12, 12).a == 0, "no pixels painted")
}

@(test)
test_paint_xform_rotation_and_squish :: proc(tst: ^testing.T) {
	// rotation: a 40x10 rect rotated 90deg about its center paints
	// as 10 wide x 40 tall
	{
		b, p, cl := setup()
		defer teardown(&b, &p, &cl)
		pi := i32(len(cl.rects))
		append(&cl.rects, r.Rect_Payload{fill = {1, 0, 0, 1}})
		cmd := r.Cmd{tag = .Rect, blend = .Over, coverage = .Analytic, clip_idx = r.NO_CLIP, payload = pi, rect = {12, 19, 40, 10}}
		xf := r.xform_rotate_about(32, 24, 1.5707963)
		append(&cl.xforms, xf)
		r.cmd_set_xform(&cmd, 0)
		r.cmdlist_emit(&cl, cmd)
		render(&b, &p, &cl, {}, nil, nil)
		testing.expect(tst, b.errors == 0, "rotation renders clean")
		testing.expect(tst, px_at(&p, 32, 10).r > 0.9, "rotated: top painted (long axis vertical)")
		testing.expect(tst, px_at(&p, 32, 38).r > 0.9, "rotated: bottom painted")
		testing.expect(tst, px_at(&p, 14, 24).r < 0.1, "rotated: left empty (was the long axis)")
		testing.expect(tst, px_at(&p, 50, 24).r < 0.1, "rotated: right empty")
	}
	// squish: 0.5 scale about center halves the painted extent
	{
		b, p, cl := setup()
		defer teardown(&b, &p, &cl)
		pi := i32(len(cl.rects))
		append(&cl.rects, r.Rect_Payload{fill = {0, 1, 0, 1}})
		cmd := r.Cmd{tag = .Rect, blend = .Over, coverage = .Analytic, clip_idx = r.NO_CLIP, payload = pi, rect = {12, 14, 40, 20}}
		xf := r.xform_scale_about(32, 24, 0.5)
		append(&cl.xforms, xf)
		r.cmd_set_xform(&cmd, 0)
		r.cmdlist_emit(&cl, cmd)
		render(&b, &p, &cl, {}, nil, nil)
		testing.expect(tst, px_at(&p, 32, 24).g > 0.9, "squished: center painted")
		testing.expect(tst, px_at(&p, 14, 24).g < 0.1, "squished: edge empty (halved)")
		testing.expect(tst, px_at(&p, 24, 24).g > 0.9, "squished: inside halved extent")
	}
	// singular transform: skipped + counted, never a crash
	{
		b, p, cl := setup()
		defer teardown(&b, &p, &cl)
		pi := i32(len(cl.rects))
		append(&cl.rects, r.Rect_Payload{fill = {0, 0, 1, 1}})
		cmd := r.Cmd{tag = .Rect, blend = .Over, coverage = .Analytic, clip_idx = r.NO_CLIP, payload = pi, rect = {10, 10, 20, 20}}
		append(&cl.xforms, r.Xform{a = 0, b = 0, c = 0, d = 0})
		r.cmd_set_xform(&cmd, 0)
		r.cmdlist_emit(&cl, cmd)
		render(&b, &p, &cl, {}, nil, nil)
		testing.expect(tst, b.errors >= 1, "singular counted")
		testing.expect(tst, px_at(&p, 15, 15).b < 0.1, "singular paints nothing")
	}
}

@(test)
test_shadow_outer_clip_preserves_shadow_while_clipping_child :: proc(tst: ^testing.T) {
	b, p, cl := setup()
	defer teardown(&b, &p, &cl)
	// Card at (16, 12, 32x20) with drop shadow on NO_CLIP (outer clip),
	// plus overflowing red child clipped to card rect.
	card_clip := r.cmdlist_push_clip(&cl, r.ClipEntry{kind = .Rect, rect = {16, 12, 32, 20}})
	pi_card := i32(len(cl.rects))
	append(&cl.rects, r.Rect_Payload{
		fill = {0.2, 0.2, 0.25, 1},
		shadow = {0, 0, 0, 1},
		shadow_blur = 6,
		shadow_dy = 3,
	})
	r.cmdlist_emit(&cl, r.Cmd{tag = .Rect, blend = .Over, coverage = .Analytic, clip_idx = r.NO_CLIP, payload = pi_card, rect = {16, 12, 32, 20}})
	pi_child := i32(len(cl.rects))
	append(&cl.rects, r.Rect_Payload{fill = {1, 0, 0, 1}})
	r.cmdlist_emit(&cl, r.Cmd{tag = .Rect, blend = .Over, coverage = .Analytic, clip_idx = card_clip, payload = pi_child, rect = {16, 14, 46, 10}})
	render(&b, &p, &cl, {}, nil, nil)
	testing.expect(tst, b.errors == 0)
	// Below card (y=35, x=32): shadow is visible (alpha > 0)
	testing.expect(tst, px_at(&p, 32, 35).a > 0.05, "card drop shadow survives outside card rect")
	// Right of card (x=54, y=18): overflowing red child was clipped away
	testing.expect(tst, px_at(&p, 54, 18).r < 0.05, "overflowing child clipped outside card rect")
	// Inside card (x=32, y=18): child painted red
	testing.expect(tst, px_at(&p, 32, 18).r > 0.9, "child paints inside card rect")
}

@(test)
test_erase_full_fringe_and_clip :: proc(tst: ^testing.T) {
	b, p, cl := setup()
	defer teardown(&b, &p, &cl)
	paint_opaque :: proc(cl: ^r.CmdList) {
		pi := i32(len(cl.rects))
		append(&cl.rects, r.Rect_Payload{fill = {1, 1, 1, 1}})
		r.cmdlist_emit(cl, r.Cmd{tag = .Rect, blend = .Over, coverage = .Aliased, clip_idx = r.NO_CLIP, payload = pi, rect = {0, 0, W, H}})
	}
	// full coverage erase, including a zero-alpha source fill (early-exit guard)
	paint_opaque(&cl)
	pi := i32(len(cl.rects))
	append(&cl.rects, r.Rect_Payload{fill = {0, 0, 0, 0}})
	r.cmdlist_emit(&cl, r.Cmd{tag = .Rect, blend = .Erase, coverage = .Aliased, clip_idx = r.NO_CLIP, payload = pi, rect = {8, 8, 16, 16}})
	render(&b, &p, &cl, {}, nil, nil)
	testing.expect(tst, px_at(&p, 12, 12) == r.Color{}, "full-coverage erase clears to transparent")
	testing.expect(tst, px_at(&p, 2, 2) == r.Color{1, 1, 1, 1}, "outside erase untouched")

	// rounded-corner AA fringe: proportional premultiplied fade
	pixmap_clear(&p, {})
	clear(&cl.cmds); clear(&cl.rects)
	paint_opaque(&cl)
	pi = i32(len(cl.rects))
	append(&cl.rects, r.Rect_Payload{fill = {0, 0, 0, 1}, radius_tl = 8, radius_tr = 8, radius_br = 8, radius_bl = 8})
	r.cmdlist_emit(&cl, r.Cmd{tag = .Rect, blend = .Erase, coverage = .Analytic, clip_idx = r.NO_CLIP, payload = pi, rect = {8, 8, 24, 24}})
	render(&b, &p, &cl, {}, nil, nil)
	testing.expect(tst, px_at(&p, 20, 20) == r.Color{}, "rounded erase interior transparent")
	// corner pixel (8,8) is on the rounded corner fringe: partial coverage -> alpha in (0,1)
	edge := px_at(&p, 10, 10)
	testing.expect(tst, edge.a > 0.01 && edge.a < 0.99, "rounded corner fringe proportional fade")
	testing.expect(tst, approx(edge.r, edge.a, 1e-5) && approx(edge.g, edge.a, 1e-5), "fringe stays premultiplied proportional")
	testing.expect(tst, px_at(&p, 2, 2).a == 1, "far outside untouched")

	// clipped erase leaves outside pixels untouched
	pixmap_clear(&p, {})
	clear(&cl.cmds); clear(&cl.rects); clear(&cl.clips)
	paint_opaque(&cl)
	ci := r.cmdlist_push_clip(&cl, r.ClipEntry{kind = .Rect, rect = {16, 16, 12, 12}})
	pi = i32(len(cl.rects))
	append(&cl.rects, r.Rect_Payload{fill = {0, 0, 0, 1}})
	r.cmdlist_emit(&cl, r.Cmd{tag = .Rect, blend = .Erase, coverage = .Aliased, clip_idx = ci, payload = pi, rect = {0, 0, W, H}})
	render(&b, &p, &cl, {}, nil, nil)
	testing.expect(tst, px_at(&p, 20, 20).a == 0, "inside clip erased")
	testing.expect(tst, px_at(&p, 10, 20).a == 1, "outside clip untouched")
	testing.expect(tst, px_at(&p, 30, 20).a == 1, "outside clip untouched right")

	// path erase with zero-alpha fill still punches coverage
	pixmap_clear(&p, {})
	clear(&cl.cmds); clear(&cl.rects); clear(&cl.clips); clear(&cl.paths); clear(&cl.path_pts)
	paint_opaque(&cl)
	append(&cl.path_pts, r.Vec2_Like{0, 0}, r.Vec2_Like{16, 0}, r.Vec2_Like{16, 16}, r.Vec2_Like{0, 16})
	append(&cl.paths, r.Path_Payload{pts_off = 0, pts_cnt = 4, fill = {0, 0, 0, 0}, closed = true})
	r.cmdlist_emit(&cl, r.Cmd{tag = .Path, blend = .Erase, coverage = .Aliased, clip_idx = r.NO_CLIP, payload = 0, rect = {12, 12, 16, 16}})
	render(&b, &p, &cl, {}, nil, nil)
	testing.expect(tst, px_at(&p, 20, 20).a == 0, "path erase clears closed fill")
	testing.expect(tst, px_at(&p, 2, 2).a == 1, "path erase outside untouched")
}

@(test)
test_streaming_level0_chain_renders_identically :: proc(tst: ^testing.T) {
	// 1-level streaming chain (no mip pyramid, no extra conversion)
	rgba := make([]byte, 2 * 2 * 8)
	defer delete(rgba)
	cols := [4]r.Color{{1, 0, 0, 1}, {0, 1, 0, 1}, {0, 0, 1, 1}, {1, 1, 1, 1}}
	for i in 0..<4 { img.write_half4(rgba, i * 8, cols[i]) }
	chain := level0_chain(rgba, 2, 2)
	testing.expect(tst, chain.levels == 1 && raw_data(chain.data) == raw_data(rgba) && len(chain.data) == len(rgba), "borrows level-0 with no copy")
	Resolve :: struct { chain: ^img.Mip_Chain }
	resolve :: proc(idx, gen: u32, user: rawptr) -> ^img.Mip_Chain {
		r := cast(^Resolve)user
		if idx == 3 && gen == 1 { return r.chain }
		return nil
	}
	b, p, cl := setup()
	defer teardown(&b, &p, &cl)
	append(&cl.images, r.Image_Payload{tex_idx = 3, tex_gen = 1, src = {0, 0, 2, 2}, tint = {1, 1, 1, 1}, filter = .Nearest})
	r.cmdlist_emit(&cl, r.Cmd{tag = .Image, clip_idx = r.NO_CLIP, payload = 0, rect = {10, 10, 2, 2}})
	ctx := Resolve{chain = &chain}
	render(&b, &p, &cl, {}, resolve, &ctx)
	testing.expect(tst, px_at(&p, 10, 10) == r.Color{1, 0, 0, 1})
	testing.expect(tst, px_at(&p, 11, 10) == r.Color{0, 1, 0, 1})
	testing.expect(tst, px_at(&p, 10, 11) == r.Color{0, 0, 1, 1})
	testing.expect(tst, px_at(&p, 11, 11) == r.Color{1, 1, 1, 1})
}

@(test)
test_render_cached_parity_with_full :: proc(tst: ^testing.T) {
	b_cached, b_ref: Backend
	backend_init(&b_cached, context.allocator)
	backend_init(&b_ref, context.allocator)
	defer backend_deinit(&b_cached)
	defer backend_deinit(&b_ref)

	b_cached.clear_color = {0.02, 0.03, 0.05, 1.0}
	b_ref.clear_color = b_cached.clear_color

	p_cached := pixmap_new(&b_cached, 256, 256)
	p_ref := pixmap_new(&b_ref, 256, 256)
	defer pixmap_free(&p_cached, &b_cached)
	defer pixmap_free(&p_ref, &b_ref)

	cl: r.CmdList
	defer r.cmdlist_free(&cl)

	emit_rect :: proc(cl: ^r.CmdList, x, y, w, h: f32, fill: r.Color, extra: r.Rect_Payload = {}) {
		rp := extra
		rp.fill = fill
		idx := i32(len(cl.rects))
		append(&cl.rects, rp)
		r.cmdlist_emit(cl, r.Cmd{tag = .Rect, blend = .Over, coverage = .Analytic, clip_idx = r.NO_CLIP, payload = idx, rect = {x, y, w, h}})
	}

	assert_parity :: proc(tst: ^testing.T, a, b: ^Pixmap, label: string) {
		testing.expect_value(tst, a.w, b.w)
		testing.expect_value(tst, a.h, b.h)
		max_diff: f32 = 0
		for i in 0 ..< len(a.px) {
			d := a.px[i] - b.px[i]
			if d < 0 { d = -d }
			if d > max_diff { max_diff = d }
		}
		testing.expectf(tst, max_diff < 1e-5, "%s: max pixel diff %f >= 1e-5", label, max_diff)
	}

	build_frame :: proc(cl: ^r.CmdList, rx, ry: f32, col: r.Color, blur_bg: r.Color) {
		r.cmdlist_reset(cl)
		// Static rect with shadow at top-left
		emit_rect(cl, 12, 12, 44, 36, r.srgb8(210, 60, 60, 255), r.Rect_Payload{
			radius_tl = 6, radius_tr = 6, radius_br = 6, radius_bl = 6,
			shadow_dx = 4, shadow_dy = 4, shadow_blur = 6, shadow = r.srgb8(0, 0, 0, 140),
		})
		// Rect under backdrop blur at bottom-left
		emit_rect(cl, 20, 170, 50, 40, blur_bg)
		append(&cl.effects, r.Effect_Payload{kind = .Backdrop_Blur, radius = 6, tint = r.srgb8(255, 255, 255, 40)})
		r.cmdlist_emit(cl, r.Cmd{tag = .Effect, blend = .Over, coverage = .Analytic, clip_idx = r.NO_CLIP, payload = 0, rect = {10, 160, 80, 60}})
		// Moving rect on the right side
		emit_rect(cl, rx, ry, 32, 32, col)
	}

	// Frame 1: Full
	build_frame(&cl, 150, 30, r.srgb8(40, 200, 90, 255), r.srgb8(30, 80, 220, 255))
	o1 := render_cached(&b_cached, &p_cached, &cl, {}, nil, nil)
	testing.expect_value(tst, o1, r.Dirty_Outcome.Full)
	pixmap_clear(&p_ref, b_ref.clear_color)
	render(&b_ref, &p_ref, &cl, {}, nil, nil)
	assert_parity(tst, &p_cached, &p_ref, "frame 1 full")

	// Frame 2: Identical -> Skip (0 pixel writes)
	o2 := render_cached(&b_cached, &p_cached, &cl, {}, nil, nil)
	testing.expect_value(tst, o2, r.Dirty_Outcome.Skip)
	assert_parity(tst, &p_cached, &p_ref, "frame 2 skip")

	// Frame 3: Move right-side rect + change blur backdrop color -> Partial
	build_frame(&cl, 190, 80, r.srgb8(240, 180, 40, 255), r.srgb8(220, 40, 180, 255))
	o3 := render_cached(&b_cached, &p_cached, &cl, {}, nil, nil)
	testing.expect_value(tst, o3, r.Dirty_Outcome.Partial)
	pixmap_clear(&p_ref, b_ref.clear_color)
	render(&b_ref, &p_ref, &cl, {}, nil, nil)
	assert_parity(tst, &p_cached, &p_ref, "frame 3 partial")

	// Frame 4: Resize target -> Full
	p_cached2 := pixmap_new(&b_cached, 192, 192)
	p_ref2 := pixmap_new(&b_ref, 192, 192)
	defer pixmap_free(&p_cached2, &b_cached)
	defer pixmap_free(&p_ref2, &b_ref)
	o4 := render_cached(&b_cached, &p_cached2, &cl, {}, nil, nil)
	testing.expect_value(tst, o4, r.Dirty_Outcome.Full)
	pixmap_clear(&p_ref2, b_ref.clear_color)
	render(&b_ref, &p_ref2, &cl, {}, nil, nil)
	assert_parity(tst, &p_cached2, &p_ref2, "frame 4 resize full")

	testing.expect_value(tst, b_cached.frames_full, u64(2))
	testing.expect_value(tst, b_cached.frames_skipped, u64(1))
	testing.expect_value(tst, b_cached.frames_partial, u64(1))
}

@(test)
test_composite_rect_to_bgra8_premult :: proc(tst: ^testing.T) {
	b: Backend
	backend_init(&b, context.allocator)
	defer backend_deinit(&b)

	p := pixmap_new(&b, 8, 8)
	defer pixmap_free(&p, &b)

	// Fill pixmap with 50% alpha straight sRGB(200, 100, 50) stored premultiplied linear.
	c := r.srgb8(200, 100, 50, 128)
	pm := r.premultiplied(c)
	pixmap_clear(&p, pm)

	buf := make([]u8, 8 * 8 * 4)
	defer delete(buf)
	for i in 0 ..< len(buf) { buf[i] = 0xAA }

	// Blit only [2..6, 2..6] in transparent ARGB8888 mode.
	composite_rect_to_bgra8_premult(&p, r.Dirty_Rect{2, 2, 4, 4}, raw_data(buf), 8 * 4, false)

	// Outside rect untouched (sentinel 0xAA).
	testing.expect_value(tst, buf[0], u8(0xAA))
	testing.expect_value(tst, buf[(7 * 8 + 7) * 4 + 3], u8(0xAA))

	// Inside rect: premultiplied sRGB BGRA8.
	inside := (3 * 8 + 3) * 4
	testing.expect_value(tst, buf[inside + 3], u8(128))
	// R ≈ 200 * (128/255) ≈ 100, G ≈ 100 * 0.502 ≈ 50, B ≈ 50 * 0.502 ≈ 25
	testing.expect(tst, buf[inside + 2] >= 99 && buf[inside + 2] <= 102, "premultiplied R channel")
	testing.expect(tst, buf[inside + 1] >= 49 && buf[inside + 1] <= 52, "premultiplied G channel")
	testing.expect(tst, buf[inside + 0] >= 24 && buf[inside + 0] <= 26, "premultiplied B channel")

	// Opaque XRGB8888 mode: alpha byte forced to 255, RGB un-premultiplied sRGB.
	composite_rect_to_bgra8_premult(&p, r.Dirty_Rect{2, 2, 4, 4}, raw_data(buf), 8 * 4, true)
	testing.expect_value(tst, buf[inside + 3], u8(255))
	testing.expect(tst, buf[inside + 2] >= 199 && buf[inside + 2] <= 201, "opaque R channel")
	testing.expect(tst, buf[inside + 1] >= 99 && buf[inside + 1] <= 101, "opaque G channel")
	testing.expect(tst, buf[inside + 0] >= 49 && buf[inside + 0] <= 51, "opaque B channel")
}

@(test)
test_linear_to_srgb_simd_matches_exact :: proc(tst: ^testing.T) {
	max_err_u8 := 0
	for i := 0; i <= 4096; i += 4 {
		v0 := f32(min(i + 0, 4096)) / 4096.0
		v1 := f32(min(i + 1, 4096)) / 4096.0
		v2 := f32(min(i + 2, 4096)) / 4096.0
		v3 := f32(min(i + 3, 4096)) / 4096.0
		got := linear_to_srgb_simd(F32x4{v0, v1, v2, v3})
		xs := [4]f32{v0, v1, v2, v3}
		gs := simd.to_array(got)
		for lane in 0 ..< 4 {
			ref_u8 := int(clamp01(r.linear_to_srgb(xs[lane])) * 255.0 + 0.5)
			got_u8 := int(clamp01(gs[lane]) * 255.0 + 0.5)
			d := ref_u8 - got_u8
			if d < 0 { d = -d }
			if d > max_err_u8 { max_err_u8 = d }
		}
	}
	testing.expect_value(tst, max_err_u8, 0)
}

@(test)
test_partial_redraw_with_extra_layers_matches_full :: proc(tst: ^testing.T) {
	w, h: i32 = 256, 256
	b_cached: Backend
	backend_init(&b_cached, context.allocator)
	defer backend_deinit(&b_cached)
	b_ref: Backend
	backend_init(&b_ref, context.allocator)
	defer backend_deinit(&b_ref)

	p_cached := pixmap_new(&b_cached, w, h)
	defer pixmap_free(&p_cached, &b_cached)
	p_ref := pixmap_new(&b_ref, w, h)
	defer pixmap_free(&p_ref, &b_ref)

	build_scene :: proc(cl: ^r.CmdList, move_x: f32) {
		r.cmdlist_reset(cl)
		// Background rect on layer 0
		append(&cl.rects, r.Rect_Payload{fill = r.srgb8(20, 24, 32, 255)})
		r.cmdlist_emit(cl, r.Cmd{tag = .Rect, blend = .Over, clip_idx = r.NO_CLIP, payload = 0, rect = {0, 0, 256, 256}, layer = 0})
		// Static offscreen layer 1 panel on left
		append(&cl.rects, r.Rect_Payload{fill = r.srgb8(200, 60, 60, 160)})
		r.cmdlist_emit(cl, r.Cmd{tag = .Rect, blend = .Over, clip_idx = r.NO_CLIP, payload = 1, rect = {10, 10, 50, 50}, layer = 1})
		// Moving offscreen layer 1 rect on bottom-right (small dirty region)
		append(&cl.rects, r.Rect_Payload{fill = r.srgb8(60, 180, 240, 180)})
		r.cmdlist_emit(cl, r.Cmd{tag = .Rect, blend = .Over, clip_idx = r.NO_CLIP, payload = 2, rect = {move_x, 180, 32, 32}, layer = 1})
		// Overlay rect back on layer 0 overlapping the moving layer 1 rect
		append(&cl.rects, r.Rect_Payload{fill = r.srgb8(240, 220, 80, 128)})
		r.cmdlist_emit(cl, r.Cmd{tag = .Rect, blend = .Over, clip_idx = r.NO_CLIP, payload = 3, rect = {190, 190, 24, 24}, layer = 0})
	}

	cl: r.CmdList
	defer r.cmdlist_free(&cl)

	// Frame 1: full baseline
	build_scene(&cl, 180)
	o1 := render_cached(&b_cached, &p_cached, &cl, {}, nil, nil)
	testing.expect_value(tst, o1, r.Dirty_Outcome.Full)

	// Frame 2: small change inside layer 1 must stay .Partial and match full render
	build_scene(&cl, 188)
	o2 := render_cached(&b_cached, &p_cached, &cl, {}, nil, nil)
	testing.expect_value(tst, o2, r.Dirty_Outcome.Partial)
	testing.expect_value(tst, b_cached.frames_partial, u64(1))

	pixmap_clear(&p_ref, b_ref.clear_color)
	render(&b_ref, &p_ref, &cl, {}, nil, nil)

	for i in 0 ..< len(p_ref.px) {
		diff := p_cached.px[i] - p_ref.px[i]
		if diff < 0 { diff = -diff }
		testing.expect(tst, diff < 1e-5, "partial layered render matches full render pixel-for-pixel")
		if diff >= 1e-5 { break }
	}
}
