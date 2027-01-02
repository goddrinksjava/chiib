package vk_backend

import "core:testing"
import "core:fmt"
import vk "vendor:vulkan"
import ui "chiib:ui"
import t "chiib:text"
import r "chiib:render"
import img "chiib:images"

// Headless device + pipeline + draw + readback (llvmpipe/RADV present
// on dev machines; skips honestly when no ICD exists).
@(test)
test_acquire_and_present_result_classification :: proc(tst: ^testing.T) {
	testing.expect(tst, acquire_frame_result(.TIMEOUT) == .Skipped, "bounded acquire timeout is skipped")
	testing.expect(tst, acquire_frame_result(.NOT_READY) == .Skipped, "not-ready acquire is skipped")
	testing.expect(tst, acquire_frame_result(.ERROR_OUT_OF_DATE_KHR) == .Out_Of_Date, "out-of-date acquire")
	testing.expect(tst, acquire_frame_result(.ERROR_DEVICE_LOST) == .Device_Lost, "device-lost acquire")
	testing.expect(tst, acquire_frame_result(.SUCCESS) == .Ok, "successful acquire is Ok")
	testing.expect(tst, present_frame_result(.SUBOPTIMAL_KHR) == .Ok, "SUBOPTIMAL present is Ok")
	testing.expect(tst, present_frame_result(.SUCCESS) == .Ok, "successful present is Ok")
	testing.expect(tst, present_frame_result(.ERROR_OUT_OF_DATE_KHR) == .Out_Of_Date, "out-of-date present")
}

@(test)
test_headless_device_and_draw :: proc(tst: ^testing.T) {
	b: Backend
	err := device_create(&b, context.allocator, false, true)
	if err == .No_Device || err == .No_Instance {
		testing.expect(tst, true, "no Vulkan ICD on this machine; skipped")
		return
	}
	testing.expect(tst, err == .None, "device creation")
	defer backend_deinit(&b)

	scene_recreate(&b, 64, 48)
	testing.expect(tst, b.scene.img != 0, "scene target allocated")

	cl: r.CmdList
	defer r.cmdlist_free(&cl)
	append(&cl.rects, r.Rect_Payload{fill = r.srgb8(255, 0, 0, 255)})
	r.cmdlist_emit(&cl, r.Cmd{tag = .Rect, clip_idx = r.NO_CLIP, payload = 0, rect = {10, 10, 20, 20}})

	res := render_frame(&b, &cl, nil)
	testing.expect(tst, res == .Ok, "headless frame submits")

	bytes, ok := readback_scene(&b, context.allocator)
	testing.expect(tst, ok && len(bytes) == 64 * 48 * 8, "readback size")
	if ok {
		defer delete(bytes)
		center := img.read_half4(bytes, (20 * 64 + 20) * 8)
		testing.expect(tst, center.r > 0.9 && center.g < 0.1 && center.a > 0.9,
			"center pixel is red (premultiplied linear)")
		// all four quadrants (guards the quad-strip second triangle:
		// a missing T2 leaves BL/BR dark while center still passes)
		at :: proc(bytes: []u8, x, y: int) -> bool {
			i := (y*64+x)*8
			return img.half_to_f32(u16(bytes[i+6]) | u16(bytes[i+7])<<8) > 0.5
		}
		testing.expect(tst, at(bytes, 15, 15) && at(bytes, 25, 15) && at(bytes, 15, 25) && at(bytes, 25, 25),
			"all four quadrants painted (both triangles rasterize)")
		outside := img.read_half4(bytes, (2 * 64 + 2) * 8)
		testing.expect(tst, outside.a < 0.01, "outside unpainted (cleared)")
	}
	testing.expect(tst, b.validation_enabled, "validation layer enabled")
	testing.expectf(tst, b.validation_errors == 0, "validation errors: %d", b.validation_errors)
}

@(test)
test_all_blend_pipelines_smoke :: proc(tst: ^testing.T) {
	b: Backend
	err := device_create(&b, context.allocator, false, true)
	if err == .No_Device || err == .No_Instance {
		testing.expect(tst, true, "skipped: no ICD")
		return
	}
	testing.expect(tst, err == .None)
	defer backend_deinit(&b)
	scene_recreate(&b, 32, 32)

	cl: r.CmdList
	defer r.cmdlist_free(&cl)
	for blend in r.Blend_Mode {
		append(&cl.rects, r.Rect_Payload{fill = {1, 0.5, 0.25, 0.8}})
		pi := i32(len(cl.rects) - 1)
		r.cmdlist_emit(&cl, r.Cmd{tag = .Rect, blend = blend, clip_idx = r.NO_CLIP, payload = pi, rect = {4, 4, 16, 16}})
	}
	res := render_frame(&b, &cl, nil)
	testing.expect(tst, res == .Ok, "all blend variants submit")
	bytes, ok := readback_scene(&b, context.allocator)
	testing.expect(tst, ok)
	if ok {
		defer delete(bytes)
		c := img.read_half4(bytes, (10 * 32 + 10) * 8)
		testing.expect(tst, c.r == c.r && c.a == c.a, "finite result")
	}
}

// Regression: glyphs rasterized AFTER the first
// atlas upload (into an already-uploaded row) must still reach the
// GPU. Probe-verified failure mode: digits invisible on counts 1-9.
@(test)
test_new_glyphs_upload_after_first_frame :: proc(tst: ^testing.T) {
	b: Backend
	err := device_create(&b, context.allocator, false, true)
	if err == .No_Device || err == .No_Instance {
		testing.expect(tst, true, "skipped: no ICD")
		return
	}
	testing.expect(tst, err == .None)
	defer backend_deinit(&b)
	scene_recreate(&b, 480, 320)

	ctx: ui.Context
	ctx.measure_proc = proc(text: string, fs: ui.Px, mw: ui.Px) -> ui.Vec2 { return {50, 16} }
	ctx.measure_font_size = 16
	defer ui.destroy_context(&ctx)
	tc: t.Cache
	tc.disable_system_fonts = true
	testing.expect(tst, t.init(&tc, context.allocator) == .None)
	defer t.deinit(&tc)
	font_data := #load("../../text/testdata/fonts/LiberationSans-Regular.ttf", []u8)
	face, ferr := t.declare_font_from_bytes(&tc, font_data)
	testing.expect(tst, ferr == .None)
	ctx.text_cache = &tc
	ctx.default_font = face

	buf := make([]u8, 32)
	defer delete(buf)
	for count in 0..<6 {
		n := fmt.bprintf(buf, "Count: %d", count)
		ui.begin_frame(&ctx, {480, 320}, 1, i64(count * 16))
		ui.row(&ctx, ui.Options{width = ui.sizing_fill(1), height = ui.sizing_fill(1)})
		ui.column(&ctx, ui.Options{width = ui.sizing_fixed(320), height = ui.sizing_fit(), pad = {16, 16, 16, 16}})
		ui.label(&ctx, n, ui.Options{font = face, font_size = 16, text_color = ui.pack_srgb8(230, 230, 235, 255)})
		ui.end(&ctx)
		ui.end(&ctx)
		testing.expect(tst, ui.end_frame(&ctx) == .None)
		res := render_frame(&b, &ctx.cmds, &tc)
		testing.expect(tst, res == .Ok)
		bytes, ok := readback_scene(&b, context.allocator)
		testing.expect(tst, ok)
		if !ok { continue }
		ink := 0
		for yy in 14..<42 {
			for xx in 58..<112 {
				i := (yy*480+xx)*8
				rv := img.half_to_f32(u16(bytes[i]) | u16(bytes[i+1])<<8)
				if rv > 0.3 { ink += 1 }
			}
		}
		delete(bytes)
		testing.expect(tst, ink > 15, "digit visible on every count (new glyphs upload)")
	}
}

// Paint transforms: a 90°-rotated rect must paint its long
// axis vertical; an invalid (singular) transform is skipped+counted.
@(test)
test_xform_rotation_probe :: proc(tst: ^testing.T) {
	b: Backend
	err := device_create(&b, context.allocator, false, true)
	if err == .No_Device || err == .No_Instance {
		testing.expect(tst, true, "skipped: no ICD")
		return
	}
	testing.expect(tst, err == .None)
	defer backend_deinit(&b)
	scene_recreate(&b, 64, 48)

	cl: r.CmdList
	defer r.cmdlist_free(&cl)
	append(&cl.rects, r.Rect_Payload{fill = r.srgb8(255, 0, 0, 255)})
	cmd := r.Cmd{tag = .Rect, clip_idx = r.NO_CLIP, payload = 0, rect = {12, 19, 40, 10}}
	append(&cl.xforms, r.xform_rotate_about(32, 24, 1.5707963))
	r.cmd_set_xform(&cmd, 0)
	r.cmdlist_emit(&cl, cmd)

	res := render_frame(&b, &cl, nil)
	testing.expect(tst, res == .Ok, "rotated frame submits")
	bytes, ok := readback_scene(&b, context.allocator)
	testing.expect(tst, ok)
	if ok {
		defer delete(bytes)
		at :: proc(bytes: []u8, x, y: int) -> bool {
			i := (y*64+x)*8
			return img.half_to_f32(u16(bytes[i+6]) | u16(bytes[i+7])<<8) > 0.5
		}
		testing.expect(tst, at(bytes, 32, 10), "rotated: top arm painted")
		testing.expect(tst, at(bytes, 32, 38), "rotated: bottom arm painted")
		testing.expect(tst, !at(bytes, 14, 24), "rotated: left end empty")
		testing.expect(tst, !at(bytes, 50, 24), "rotated: right end empty")
	}
}

import sw "chiib:backends/software"

Diff_Resolve :: struct { idx, gen: u32, chain: ^img.Mip_Chain }

diff_resolve :: proc(idx: u32, gen: u32, user: rawptr) -> ^img.Mip_Chain {
	ctx := cast(^Diff_Resolve)user
	if ctx != nil && idx == ctx.idx && gen == ctx.gen { return ctx.chain }
	return nil
}

@(test)
test_path_gpu_fill_concave_and_rules :: proc(tst: ^testing.T) {
	b: Backend
	err := device_create(&b, context.allocator, false, true)
	if err == .No_Device || err == .No_Instance {
		testing.expect(tst, true, "skipped: no ICD")
		return
	}
	testing.expect(tst, err == .None)
	defer backend_deinit(&b)
	W4, H4 :: 96, 64
	scene_recreate(&b, W4, H4)

	cl: r.CmdList
	defer r.cmdlist_free(&cl)
	// concave L-shape
	lpts := []r.Vec2_Like{{0, 0}, {38, 0}, {38, 16}, {16, 16}, {16, 38}, {0, 38}}
	for p in lpts { append(&cl.path_pts, p) }
	append(&cl.paths, r.Path_Payload{pts_off = 0, pts_cnt = 6, fill = {1, 1, 1, 1}, rule = .Nonzero, closed = true})
	r.cmdlist_emit(&cl, r.Cmd{tag = .Path, clip_idx = r.NO_CLIP, payload = 0, rect = {6, 6, 38, 38}})
	// Even_Odd square with hole
	hole := []r.Vec2_Like{
		{0, 0}, {38, 0}, {38, 38}, {0, 38}, {0, 0},
		{12, 12}, {26, 12}, {26, 26}, {12, 26}, {12, 12},
	}
	off := i32(len(cl.path_pts))
	for p in hole { append(&cl.path_pts, p) }
	append(&cl.paths, r.Path_Payload{pts_off = off, pts_cnt = i32(len(hole)), fill = {1, 1, 1, 1}, rule = .Even_Odd, closed = true})
	r.cmdlist_emit(&cl, r.Cmd{tag = .Path, clip_idx = r.NO_CLIP, payload = 1, rect = {52, 6, 38, 38}})

	res := render_frame(&b, &cl, nil)
	testing.expect(tst, res == .Ok)
	bytes, ok := readback_scene(&b, context.allocator)
	testing.expect(tst, ok)
	if !ok { return }
	defer delete(bytes)
	at :: proc(bytes: []u8, x, y: int) -> f32 {
		return img.read_half4(bytes, (y * W4 + x) * 8).a
	}
	testing.expect(tst, at(bytes, 10, 40) > 0.8, "concave vertical arm filled")
	testing.expect(tst, at(bytes, 30, 15) > 0.8, "concave horizontal arm filled")
	testing.expect(tst, at(bytes, 40, 40) < 0.05, "concave notch empty")
	testing.expect(tst, at(bytes, 55, 24) > 0.8, "Even_Odd ring filled")
	testing.expect(tst, at(bytes, 70, 24) < 0.05, "Even_Odd hole empty")
	testing.expect(tst, b.validation_enabled && b.validation_errors == 0, "no validation errors")
}

@(test)
test_path_gpu_open_stroke_caps_joins :: proc(tst: ^testing.T) {
	b: Backend
	err := device_create(&b, context.allocator, false, true)
	if err == .No_Device || err == .No_Instance {
		testing.expect(tst, true, "skipped: no ICD")
		return
	}
	testing.expect(tst, err == .None)
	defer backend_deinit(&b)
	W4, H4 :: 96, 64
	scene_recreate(&b, W4, H4)

	cl: r.CmdList
	defer r.cmdlist_free(&cl)
	// square cap line at y=12
	append(&cl.path_pts, r.Vec2_Like{10, 12}, r.Vec2_Like{50, 12})
	append(&cl.paths, r.Path_Payload{pts_off = 0, pts_cnt = 2, stroke = {1, 1, 1, 1}, stroke_width = 6, cap = .Square, closed = false})
	r.cmdlist_emit(&cl, r.Cmd{tag = .Path, clip_idx = r.NO_CLIP, payload = 0, rect = {0, 0, W4, H4}})
	// butt cap line at y=28
	append(&cl.path_pts, r.Vec2_Like{10, 28}, r.Vec2_Like{50, 28})
	append(&cl.paths, r.Path_Payload{pts_off = 2, pts_cnt = 2, stroke = {1, 1, 1, 1}, stroke_width = 6, cap = .Butt, closed = false})
	r.cmdlist_emit(&cl, r.Cmd{tag = .Path, clip_idx = r.NO_CLIP, payload = 1, rect = {0, 0, W4, H4}})
	// round cap line at y=44
	append(&cl.path_pts, r.Vec2_Like{10, 44}, r.Vec2_Like{50, 44})
	append(&cl.paths, r.Path_Payload{pts_off = 4, pts_cnt = 2, stroke = {1, 1, 1, 1}, stroke_width = 6, cap = .Round, closed = false})
	r.cmdlist_emit(&cl, r.Cmd{tag = .Path, clip_idx = r.NO_CLIP, payload = 2, rect = {0, 0, W4, H4}})

	res := render_frame(&b, &cl, nil)
	testing.expect(tst, res == .Ok)
	bytes, ok := readback_scene(&b, context.allocator)
	testing.expect(tst, ok)
	if !ok { return }
	defer delete(bytes)
	at :: proc(bytes: []u8, x, y: int) -> f32 {
		return img.read_half4(bytes, (y * W4 + x) * 8).a
	}
	testing.expect(tst, at(bytes, 35, 12) > 0.8, "square line body")
	testing.expect(tst, at(bytes, 8, 12) > 0.8, "Square cap extends")
	testing.expect(tst, at(bytes, 35, 28) > 0.8, "butt line body")
	testing.expect(tst, at(bytes, 8, 28) < 0.05, "Butt cap stops at endpoint")
	testing.expect(tst, at(bytes, 8, 44) > 0.8, "Round cap extends")
	testing.expect(tst, at(bytes, 7, 41) < 0.15, "Round cap corner outside radius")

	// joins: corner at (84,12) bending down; test outer corner pixel
	bend := []r.Vec2_Like{{70, 12}, {84, 12}, {84, 40}}
	expect_alpha := proc(b: ^Backend, join: r.Join_Style, pts: []r.Vec2_Like) -> (f32, bool) {
		cl2: r.CmdList
		defer r.cmdlist_free(&cl2)
		for p in pts { append(&cl2.path_pts, p) }
		append(&cl2.paths, r.Path_Payload{pts_off = 0, pts_cnt = i32(len(pts)), stroke = {1, 1, 1, 1}, stroke_width = 6, cap = .Butt, join = join, closed = false})
		r.cmdlist_emit(&cl2, r.Cmd{tag = .Path, clip_idx = r.NO_CLIP, payload = 0, rect = {0, 0, W4, H4}})
		res2 := render_frame(b, &cl2, nil)
		if res2 != .Ok { return 0, false }
		bs, ok2 := readback_scene(b, context.allocator)
		if !ok2 { return 0, false }
		defer delete(bs)
		return img.read_half4(bs, (10 * W4 + 86) * 8).a, true
	}
	ma, mok := expect_alpha(&b, .Miter, bend)
	testing.expect(tst, mok && ma > 0.8, "Miter join fills outer corner")
	ba, bok := expect_alpha(&b, .Bevel, bend)
	testing.expect(tst, bok && ba < 0.1, "Bevel join cuts outer corner")
	ra, rok := expect_alpha(&b, .Round, bend)
	testing.expect(tst, rok && ra > 0.35, "Round join fills outer arc")
	testing.expect(tst, b.validation_enabled && b.validation_errors == 0, "no validation errors")
}

@(test)
test_path_gpu_clip_mask :: proc(tst: ^testing.T) {
	b: Backend
	err := device_create(&b, context.allocator, false, true)
	if err == .No_Device || err == .No_Instance {
		testing.expect(tst, true, "skipped: no ICD")
		return
	}
	testing.expect(tst, err == .None)
	defer backend_deinit(&b)
	W4, H4 :: 64, 48
	scene_recreate(&b, W4, H4)

	cl: r.CmdList
	defer r.cmdlist_free(&cl)
	tri := []r.Vec2_Like{{8, 4}, {48, 4}, {28, 44}}
	for p in tri { append(&cl.path_pts, p) }
	ci := r.cmdlist_push_clip(&cl, r.ClipEntry{kind = .Path, rect = {8, 4, 40, 40}, path_off = 0, path_cnt = 3})
	append(&cl.rects, r.Rect_Payload{fill = {1, 1, 1, 1}})
	r.cmdlist_emit(&cl, r.Cmd{tag = .Rect, clip_idx = ci, payload = 0, rect = {0, 0, W4, H4}})

	res := render_frame(&b, &cl, nil)
	testing.expect(tst, res == .Ok)
	bytes, ok := readback_scene(&b, context.allocator)
	testing.expect(tst, ok)
	if !ok { return }
	defer delete(bytes)
	at :: proc(bytes: []u8, x, y: int) -> f32 {
		return img.read_half4(bytes, (y * W4 + x) * 8).a
	}
	testing.expect(tst, at(bytes, 28, 20) > 0.8, "inside triangular clip painted")
	testing.expect(tst, at(bytes, 10, 40) < 0.05, "outside clip polygon masked")
	testing.expect(tst, at(bytes, 2, 2) < 0.05, "outside clip bounds masked")
	testing.expect(tst, b.validation_enabled && b.validation_errors == 0, "no validation errors")
}

@(test)
test_path_gpu_matches_software :: proc(tst: ^testing.T) {
	b: Backend
	err := device_create(&b, context.allocator, false, true)
	if err == .No_Device || err == .No_Instance {
		testing.expect(tst, true, "skipped: no ICD")
		return
	}
	testing.expect(tst, err == .None)
	defer backend_deinit(&b)
	W4, H4 :: 96, 80
	scene_recreate(&b, W4, H4)

	sb: sw.Backend
	sw.backend_init(&sb, context.allocator)
	defer sw.backend_deinit(&sb)
	pix := sw.pixmap_new(&sb, W4, H4)
	defer sw.pixmap_free(&pix, &sb)
	sw.pixmap_clear(&pix, {})

	cl: r.CmdList
	defer r.cmdlist_free(&cl)
	// concave fill
	lpts := []r.Vec2_Like{{0, 0}, {38, 0}, {38, 16}, {16, 16}, {16, 38}, {0, 38}}
	for p in lpts { append(&cl.path_pts, p) }
	append(&cl.paths, r.Path_Payload{pts_off = 0, pts_cnt = 6, fill = {0.2, 0.5, 0.9, 1}, rule = .Nonzero, closed = true})
	r.cmdlist_emit(&cl, r.Cmd{tag = .Path, clip_idx = r.NO_CLIP, payload = 0, rect = {6, 6, 38, 38}})
	// Even_Odd hole
	hole := []r.Vec2_Like{
		{0, 0}, {38, 0}, {38, 38}, {0, 38}, {0, 0},
		{12, 12}, {26, 12}, {26, 26}, {12, 26}, {12, 12},
	}
	off := i32(len(cl.path_pts))
	for p in hole { append(&cl.path_pts, p) }
	append(&cl.paths, r.Path_Payload{pts_off = off, pts_cnt = i32(len(hole)), fill = {0.9, 0.3, 0.2, 1}, rule = .Even_Odd, closed = true})
	r.cmdlist_emit(&cl, r.Cmd{tag = .Path, clip_idx = r.NO_CLIP, payload = 1, rect = {52, 6, 38, 38}})
	// square-capped horizontal stroke
	off2 := i32(len(cl.path_pts))
	append(&cl.path_pts, r.Vec2_Like{10, 56}, r.Vec2_Like{50, 56})
	append(&cl.paths, r.Path_Payload{pts_off = off2, pts_cnt = 2, stroke = {1, 1, 1, 1}, stroke_width = 5, cap = .Square, closed = false})
	r.cmdlist_emit(&cl, r.Cmd{tag = .Path, clip_idx = r.NO_CLIP, payload = 2, rect = {0, 0, W4, H4}})
	// miter bend
	off3 := i32(len(cl.path_pts))
	append(&cl.path_pts, r.Vec2_Like{58, 50}, r.Vec2_Like{72, 50}, r.Vec2_Like{72, 74})
	append(&cl.paths, r.Path_Payload{pts_off = off3, pts_cnt = 3, stroke = {0.3, 0.9, 0.4, 1}, stroke_width = 5, cap = .Butt, join = .Miter, closed = false})
	r.cmdlist_emit(&cl, r.Cmd{tag = .Path, clip_idx = r.NO_CLIP, payload = 3, rect = {0, 0, W4, H4}})

	sw.render(&sb, &pix, &cl, {}, nil, nil)
	res := render_frame(&b, &cl, nil)
	testing.expect(tst, res == .Ok)
	bytes, ok := readback_scene(&b, context.allocator)
	testing.expect(tst, ok)
	if !ok { return }
	defer delete(bytes)
	fails := 0
	max_diff: f32 = 0
	for yy in 0..<H4 {
		for xx in 0..<W4 {
			ii := (yy * W4 + xx) * 4
			gc := img.read_half4(bytes, ii * 2)
			ca := pix.px[ii+3]
			if gc.a < 0.15 && ca < 0.15 { continue }
			cc := r.Color{pix.px[ii], pix.px[ii+1], pix.px[ii+2], ca}
			d := max(max(abs(cc.r - gc.r), abs(cc.g - gc.g)), max(abs(cc.b - gc.b), abs(cc.a - gc.a)))
			if d > max_diff { max_diff = d }
			if d > 0.30 { fails += 1 }
		}
	}
	testing.expectf(tst, fails == 0, "path CPU/GPU mismatches=%d max_diff=%.3f", fails, max_diff)
	testing.expect(tst, b.validation_enabled && b.validation_errors == 0, "no validation errors")
}

@(test)
test_cpu_gpu_differential :: proc(tst: ^testing.T) {
	b: Backend
	err := device_create(&b, context.allocator, false, true)
	if err == .No_Device || err == .No_Instance {
		testing.expect(tst, true, "skipped: no ICD")
		return
	}
	testing.expect(tst, err == .None)
	defer backend_deinit(&b)
	W2, H2 :: 96, 64
	scene_recreate(&b, W2, H2)

	cache, face := t.for_tests(context.allocator)
	defer t.deinit(&cache)

	sb: sw.Backend
	sw.backend_init(&sb, context.allocator)
	defer sw.backend_deinit(&sb)
	pix := sw.pixmap_new(&sb, W2, H2)
	defer sw.pixmap_free(&pix, &sb)
	sw.pixmap_clear(&pix, {})

	cl: r.CmdList
	defer r.cmdlist_free(&cl)

	// 1. solid rect
	append(&cl.rects, r.Rect_Payload{fill = {1, 0, 0, 1}})
	pi := i32(len(cl.rects) - 1)
	r.cmdlist_emit(&cl, r.Cmd{tag = .Rect, clip_idx = r.NO_CLIP, payload = pi, rect = {4, 4, 12, 12}})

	// 2. rounded border shadow rect
	append(&cl.rects, r.Rect_Payload{
		fill = {0.2, 0.4, 0.8, 0.8}, border = {1, 1, 1, 1}, border_w = 2,
		radius_tl = 6, radius_tr = 6, radius_br = 6, radius_bl = 6,
		shadow = {0, 0, 0, 0.5}, shadow_blur = 6, shadow_dx = 2, shadow_dy = 2,
	})
	pi = i32(len(cl.rects) - 1)
	r.cmdlist_emit(&cl, r.Cmd{tag = .Rect, clip_idx = r.NO_CLIP, payload = pi, rect = {20, 4, 24, 16}})

	// 3. rotated rect
	append(&cl.rects, r.Rect_Payload{fill = {0, 1, 0, 1}})
	pi = i32(len(cl.rects) - 1)
	xcmd := r.Cmd{tag = .Rect, clip_idx = r.NO_CLIP, payload = pi, rect = {50, 4, 20, 10}}
	append(&cl.xforms, r.xform_rotate_about(60, 9, 1.5707963))
	r.cmd_set_xform(&xcmd, 0)
	r.cmdlist_emit(&cl, xcmd)

	// 4. rrect clip + yellow rect
	ci := r.cmdlist_push_clip(&cl, r.ClipEntry{kind = .RRect, rect = {4, 24, 20, 16}, radii = {4, 1, 1, 4}, gen = 1})
	append(&cl.rects, r.Rect_Payload{fill = {1, 1, 0, 1}})
	pi = i32(len(cl.rects) - 1)
	r.cmdlist_emit(&cl, r.Cmd{tag = .Rect, clip_idx = ci, payload = pi, rect = {4, 24, 20, 16}})

	// 5. texture image + stale handle
	tex_chain: img.Mip_Chain
	tex_ok := false
	resctx: Diff_Resolve
	handle: Tex_Handle
	handle_ok := false
	{
		px := make([]u8, 4 * 4 * 4, context.allocator)
		for i in 0..<16 { px[i*4+0] = 200; px[i*4+1] = 90; px[i*4+2] = 40; px[i*4+3] = 255 }
		desc := img.Tex_Desc{format = .Rgba8_Srgb, primaries = .Bt709, trc = .Srgb, w = 4, h = 4, pixels = px}
		l0, cerr := img.convert(desc, context.allocator)
		if cerr == .None {
			c, merr := img.mip_chain(l0, 4, 4, context.allocator)
			if merr == .None { tex_chain = c; tex_ok = true }
		}
		if l0 != nil { delete(l0, context.allocator) }
		h, rerr := texture_register(&b, desc)
		if rerr == .None { handle = h; handle_ok = true }
		delete(px, context.allocator)
	}
	defer if tex_ok { delete(tex_chain.data) }
	defer if handle_ok { texture_unregister(&b, handle) }
	if handle_ok {
		resctx = Diff_Resolve{idx = handle.idx, gen = handle.gen, chain = &tex_chain}
		append(&cl.images, r.Image_Payload{tex_idx = handle.idx, tex_gen = handle.gen, src = {0, 0, 4, 4}, tint = {1, 1, 1, 0.5}, filter = .Linear})
		pi = i32(len(cl.images) - 1)
		r.cmdlist_emit(&cl, r.Cmd{tag = .Image, clip_idx = r.NO_CLIP, payload = pi, rect = {28, 24, 20, 20}})
		append(&cl.images, r.Image_Payload{tex_idx = handle.idx, tex_gen = handle.gen + 1, src = {0, 0, 4, 4}, tint = {1, 1, 1, 1}, filter = .Linear})
		pi = i32(len(cl.images) - 1)
		r.cmdlist_emit(&cl, r.Cmd{tag = .Image, clip_idx = r.NO_CLIP, payload = pi, rect = {52, 24, 12, 12}})
	}

	// 6. path triangle
	append(&cl.path_pts, r.Vec2_Like{8, 0}, r.Vec2_Like{16, 16}, r.Vec2_Like{0, 16})
	append(&cl.paths, r.Path_Payload{pts_off = 0, pts_cnt = 3, fill = {1, 1, 1, 1}, rule = .Nonzero, closed = true})
	pi = i32(len(cl.paths) - 1)
	r.cmdlist_emit(&cl, r.Cmd{tag = .Path, clip_idx = r.NO_CLIP, payload = pi, rect = {70, 4, 16, 16}})

	// 7. text through glyph atlas from the shared cache
	run := t.shape_run(&cache, "A", face, 20, 0)
	mets := t.face_metrics(&cache, face, 20)
	line_h := mets.ascent + mets.descent + mets.line_gap
	gi_off := i32(len(cl.glyphs))
	for g in run.glyphs {
		ent, rerr := t.rasterize_glyph(&cache, g.face, g.glyph_index, 20, true)
		if rerr != .None { continue }
		append(&cl.glyphs, r.Glyph_Inst{
			glyph_index = g.glyph_index, face = u32(g.face),
			atlas = {ent.rect.x, ent.rect.y, ent.rect.w, ent.rect.h},
			advance = g.advance,
			offset = {70 + g.x_offset + f32(ent.left), 24 + mets.ascent - f32(ent.top) - g.y_offset},
			cluster = g.cluster, is_color = ent.color,
		})
	}
	gi_cnt := i32(len(cl.glyphs)) - gi_off
	append(&cl.runs, r.Glyph_Run{inst_off = gi_off, inst_cnt = gi_cnt, size_px = 20, baseline = mets.ascent, line_h = line_h, color = {1, 1, 1, 1}})
	append(&cl.cmds, r.Cmd{tag = .Text, clip_idx = r.NO_CLIP, payload = i32(len(cl.runs) - 1), rect = {70, 24, max(run.width, 1), line_h}})

	atlas := sw.Glyph_Atlas{alpha = cache.atlas_alpha, color = cache.atlas_color, w = cache.atlas_w, h = cache.atlas_h}
	sw.render(&sb, &pix, &cl, atlas, diff_resolve, &resctx)

	res := render_frame(&b, &cl, &cache)
	testing.expect(tst, res == .Ok, "GPU differential frame submits")
	bytes, ok := readback_scene(&b, context.allocator)
	testing.expect(tst, ok, "readback")
	if !ok { return }
	defer delete(bytes)

	// feature probes
	i1 := (10 * W2 + 10) * 4
	cpu_r := r.Color{pix.px[i1], pix.px[i1+1], pix.px[i1+2], pix.px[i1+3]}
	gpu_r := img.read_half4(bytes, i1 * 2)
	testing.expect(tst, cpu_r.r > 0.8 && gpu_r.r > 0.8 && cpu_r.a > 0.8 && gpu_r.a > 0.8, "solid rect visible both")
	gpu_r = img.read_half4(bytes, i1 * 2)
	testing.expect(tst, abs(cpu_r.r - gpu_r.r) < 0.08 && abs(cpu_r.a - gpu_r.a) < 0.08, "solid rect matches")

	i2 := (9 * W2 + 60) * 4
	cpu_g := r.Color{pix.px[i2], pix.px[i2+1], pix.px[i2+2], pix.px[i2+3]}
	gpu_g := img.read_half4(bytes, i2 * 2)
	testing.expect(tst, cpu_g.g > 0.8 && gpu_g.g > 0.8 && abs(cpu_g.g - gpu_g.g) < 0.08, "rotated rect matches")

	i3 := (30 * W2 + 10) * 4
	cpu_c := r.Color{pix.px[i3], pix.px[i3+1], pix.px[i3+2], pix.px[i3+3]}
	gpu_c := img.read_half4(bytes, i3 * 2)
	testing.expect(tst, cpu_c.a > 0.8 && gpu_c.a > 0.8 && abs(cpu_c.r - gpu_c.r) < 0.1, "clip inside matches")
	i4 := (58 * W2 + 2) * 4
	testing.expect(tst, pix.px[i4+3] < 0.02 && img.read_half4(bytes, i4 * 2).a < 0.02, "clip outside transparent")

	i5 := (34 * W2 + 38) * 4
	cpu_i := r.Color{pix.px[i5], pix.px[i5+1], pix.px[i5+2], pix.px[i5+3]}
	gpu_i := img.read_half4(bytes, i5 * 2)
	testing.expect(tst, cpu_i.a > 0.15 && gpu_i.a > 0.15, "image visible both")
	testing.expect(tst, abs(cpu_i.r - gpu_i.r) < 0.12 && abs(cpu_i.a - gpu_i.a) < 0.12, "image tint matches")

	i6 := (30 * W2 + 58) * 4
	testing.expect(tst, pix.px[i6+3] < 0.02 && img.read_half4(bytes, i6 * 2).a < 0.02, "stale texture draws nothing")

	i7 := (12 * W2 + 78) * 4
	testing.expect(tst, pix.px[i7+3] > 0.8 && img.read_half4(bytes, i7 * 2).a > 0.8, "path visible both")

	cpu_ink, gpu_ink: f32
	for yy in 24..<48 {
		for xx in 70..<92 {
			if xx >= W2 || yy >= H2 { continue }
			ii := (yy * W2 + xx) * 4
			cpu_ink += pix.px[ii+3]
			gpu_ink += img.read_half4(bytes, ii * 2).a
		}
	}
	testing.expect(tst, cpu_ink > 5 && gpu_ink > 5, "text rendered both")
	testing.expect(tst, abs(cpu_ink - gpu_ink) < max(cpu_ink, gpu_ink) * 0.35 + 5, "text ink within tolerance")

	fails := 0
	max_diff: f32 = 0
	for yy in 0..<H2 {
		for xx in 0..<W2 {
			ii := (yy * W2 + xx) * 4
			gc := img.read_half4(bytes, ii * 2)
			ca := pix.px[ii+3]
			if gc.a < 0.15 && ca < 0.15 { continue }
			cc := r.Color{pix.px[ii], pix.px[ii+1], pix.px[ii+2], ca}
			d := max(max(abs(cc.r - gc.r), abs(cc.g - gc.g)), max(abs(cc.b - gc.b), abs(cc.a - gc.a)))
			if d > max_diff { max_diff = d }
			if d > 0.28 { fails += 1 }
		}
	}
	testing.expectf(tst, fails == 0, "CPU/GPU visible pixel mismatches=%d max_diff=%.3f", fails, max_diff)
	testing.expect(tst, b.validation_enabled, "validation layer enabled")
	testing.expectf(tst, b.validation_errors == 0, "validation errors: %d", b.validation_errors)
}

@(test)
test_vulkan_thick_border_and_fail_closed_clip :: proc(tst: ^testing.T) {
	b: Backend
	err := device_create(&b, context.allocator, false, true)
	if err == .No_Device || err == .No_Instance { return }
	testing.expect(tst, err == .None)
	defer backend_deinit(&b)
	scene_recreate(&b, 64, 64)

	cl: r.CmdList
	defer r.cmdlist_free(&cl)

	// 1. Thick border (2 * border_w >= min(w, h)) must fill with border color (green), not fill (red).
	append(&cl.rects, r.Rect_Payload{
		fill = {1, 0, 0, 1},
		border = {0, 1, 0, 1},
		border_w = 12,
	})
	r.cmdlist_emit(&cl, r.Cmd{tag = .Rect, blend = .Over, clip_idx = r.NO_CLIP, payload = 0, rect = {4, 4, 20, 20}})

	// 2. Oversized path clip (> CLIP_ATLAS_SIZE) must fail closed (0 alpha), not draw unclipped.
	append(&cl.path_pts, r.Vec2_Like{36, 4}, r.Vec2_Like{60, 4}, r.Vec2_Like{48, 28})
	append(&cl.clips, r.ClipEntry{kind = .Path, rect = {36, 4, 3000, 3000}, path_off = 0, path_cnt = 3})
	append(&cl.rects, r.Rect_Payload{fill = {0, 0, 1, 1}})
	r.cmdlist_emit(&cl, r.Cmd{tag = .Rect, blend = .Over, clip_idx = 0, payload = 1, rect = {36, 4, 24, 24}})

	testing.expect(tst, render_frame(&b, &cl, nil) == .Ok)
	bytes, ok := readback_scene(&b, context.allocator)
	testing.expect(tst, ok)
	defer delete(bytes)

	// Center of thick-bordered rect (14, 14) must be green (border), not red (fill)
	c_border := img.read_half4(bytes, (14 * 64 + 14) * 8)
	testing.expectf(tst, c_border.g > 0.9 && c_border.r < 0.05, "thick border fills with border color: %v", c_border)

	// Center of oversized path-clipped rect (48, 16) must be transparent (fail closed)
	c_clip := img.read_half4(bytes, (16 * 64 + 48) * 8)
	testing.expectf(tst, c_clip.a < 0.02 && b.clip_miss > 0, "oversized path clip fails closed: a=%v miss=%d", c_clip.a, b.clip_miss)
	testing.expectf(tst, b.validation_errors == 0, "validation errors: %d", b.validation_errors)
}

@(test)
test_vulkan_texture_registry_grows_dynamically :: proc(tst: ^testing.T) {
	b: Backend
	err := device_create(&b, context.allocator, false, true)
	if err == .No_Device || err == .No_Instance {
		testing.expect(tst, true, "skipped: no ICD")
		return
	}
	testing.expect(tst, err == .None, "device creation")
	defer backend_deinit(&b)
	scene_recreate(&b, 64, 64)

	if !texture_variable_count_enabled(&b) || b.tex_capacity >= b.tex_limit {
		testing.expect(tst, b.tex_capacity == b.tex_limit, "fixed-capacity device uses device limit")
		testing.expect(tst, true, "device offers no variable descriptor count growth; skipped")
		return
	}
	initial := b.tex_capacity
	testing.expect(tst, initial == 2, "initial capacity is dummy + one slot")

	px1 := make([]u8, 8 * 8 * 4)
	defer delete(px1)
	for i in 0..<8 * 8 { px1[i*4+0] = 255; px1[i*4+3] = 255 }
	h1, e1 := texture_register(&b, img.Tex_Desc{format = .Rgba8_Srgb, primaries = .Bt709, trc = .Srgb, w = 8, h = 8, pixels = px1})
	testing.expect(tst, e1 == .None, "first texture fits initial capacity")
	if e1 != .None { return }
	defer texture_unregister(&b, h1)

	px2 := make([]u8, 8 * 8 * 4)
	defer delete(px2)
	for i in 0..<8 * 8 { px2[i*4+1] = 255; px2[i*4+3] = 255 }
	h2, e2 := texture_register(&b, img.Tex_Desc{format = .Rgba8_Srgb, primaries = .Bt709, trc = .Srgb, w = 8, h = 8, pixels = px2})
	testing.expect(tst, e2 == .None, "second texture triggers capacity growth")
	if e2 != .None { return }
	h2_alive := true
	defer if h2_alive { texture_unregister(&b, h2) }

	testing.expect(tst, b.tex_capacity > initial && b.tex_capacity <= b.tex_limit, "capacity grew past initial within device limit")
	testing.expect(tst, texture_resolve(&b, h1) != nil && texture_resolve(&b, h2) != nil, "existing handles survive growth")

	cl: r.CmdList
	defer r.cmdlist_free(&cl)
	append(&cl.images, r.Image_Payload{tex_idx = h1.idx, tex_gen = h1.gen, src = {0, 0, 8, 8}, tint = {1, 1, 1, 1}, filter = .Nearest})
	r.cmdlist_emit(&cl, r.Cmd{tag = .Image, clip_idx = r.NO_CLIP, payload = i32(len(cl.images) - 1), rect = {0, 0, 16, 16}})
	append(&cl.images, r.Image_Payload{tex_idx = h2.idx, tex_gen = h2.gen, src = {0, 0, 8, 8}, tint = {1, 1, 1, 1}, filter = .Nearest})
	r.cmdlist_emit(&cl, r.Cmd{tag = .Image, clip_idx = r.NO_CLIP, payload = i32(len(cl.images) - 1), rect = {16, 0, 16, 16}})
	testing.expect(tst, render_frame(&b, &cl, nil) == .Ok, "frame with grown registry submits")
	bytes, ok := readback_scene(&b, context.allocator)
	testing.expect(tst, ok)
	if ok {
		defer delete(bytes)
		red := img.read_half4(bytes, (8 * 64 + 8) * 8)
		green := img.read_half4(bytes, (8 * 64 + 24) * 8)
		testing.expectf(tst, red.r > 0.9 && red.g < 0.1 && red.a > 0.9, "old handle still draws red: %v", red)
		testing.expectf(tst, green.g > 0.9 && green.r < 0.1 && green.a > 0.9, "new handle draws green: %v", green)
	}

	texture_unregister(&b, h2)
	h2_alive = false
	testing.expect(tst, texture_resolve(&b, h2) == nil, "unregistered handle resolves nil")
	testing.expect(tst, len(b.retire_queue) > 0, "unregister queued retirement")
	free_before := len(b.free_list)
	texture_registry_reclaim(&b)
	testing.expect(tst, len(b.retire_queue) == 0, "reclaim drains retire queue")
	testing.expect(tst, len(b.free_list) == free_before + 1, "reclaimed slot returns to free list")
	testing.expectf(tst, b.validation_errors == 0, "validation errors: %d", b.validation_errors)
}

@(test)
test_vulkan_deferred_retire_and_layer_cap :: proc(tst: ^testing.T) {
	b: Backend
	err := device_create(&b, context.allocator, false, true)
	if err == .No_Device || err == .No_Instance { return }
	testing.expect(tst, err == .None)
	defer backend_deinit(&b)
	scene_recreate(&b, 64, 64)

	// Register a texture, confirm CPU chain.data was freed immediately after upload,
	// then unregister via deferred retirement and step 4 frames.
	px := make([]u8, 8 * 8 * 4)
	defer delete(px)
	for i in 0..<len(px) { px[i] = 255 }
	th, terr := texture_register(&b, img.Tex_Desc{format = .Rgba8_Srgb, trc = .Srgb, w = 8, h = 8, pixels = px})
	testing.expect(tst, terr == .None)
	entry := texture_resolve(&b, th)
	testing.expect(tst, entry != nil && entry.chain.data == nil, "CPU mip data freed immediately after upload")

	cl: r.CmdList
	defer r.cmdlist_free(&cl)
	append(&cl.rects, r.Rect_Payload{fill = {1, 0, 0, 1}})
	r.cmdlist_emit(&cl, r.Cmd{tag = .Rect, blend = .Over, clip_idx = r.NO_CLIP, payload = 0, rect = {0, 0, 32, 32}})
	testing.expect(tst, render_frame(&b, &cl, nil) == .Ok)

	texture_unregister(&b, th)
	testing.expect(tst, len(b.retire_queue) > 0, "unregister queued deferred retirement")

	// Render 4 more frames to flush retirement queue safely across MAX_IN_FLIGHT slots.
	for _ in 0..<4 {
		testing.expect(tst, render_frame(&b, &cl, nil) == .Ok)
	}
	testing.expect(tst, len(b.retire_queue) == 0, "deferred retirement queue flushed cleanly")

	// Out-of-bounds layer (> MAX_LAYERS) is clamped safely and counted in b.errors.
	r.cmdlist_reset(&cl)
	append(&cl.rects, r.Rect_Payload{fill = {0, 1, 0, 1}})
	r.cmdlist_emit(&cl, r.Cmd{tag = .Rect, blend = .Over, coverage = .Analytic, clip_idx = r.NO_CLIP, layer = 99, payload = 0, rect = {0, 0, 16, 16}})
	prev_err := b.errors
	testing.expect(tst, render_frame(&b, &cl, nil) == .Ok)
	testing.expect(tst, b.errors > prev_err, "layer > MAX_LAYERS counted as error and clamped")
	testing.expectf(tst, b.validation_errors == 0, "validation errors: %d", b.validation_errors)
}

@(test)
test_vulkan_glyph_upload_row_wrap_no_clip :: proc(tst: ^testing.T) {
	// Regression: when Frame 1 uploads row 0 (height h0) and Frame 2 packs a
	// glyph into the remainder of row 0 AND wraps to row 1 (cursor_y > h0),
	// upload_glyphs must upload from the top of row 0 (y = 0), not from h0
	// (which left only the bottom sliver of the row-0 glyphs visible on GPU).
	b: Backend
	err := device_create(&b, context.allocator, false, true)
	if err == .No_Device || err == .No_Instance { return }
	testing.expect(tst, err == .None)
	defer backend_deinit(&b)
	scene_recreate(&b, 64, 64)

	cache: t.Cache
	cache.disable_system_fonts = true
	testing.expect(tst, t.init(&cache, context.allocator) == .None)
	defer t.deinit(&cache)

	// Frame 1: seed row 0 with a 10px-tall glyph at (0, 0).
	r0, e0 := t.atlas_alloc(&cache, 10, 10, false)
	testing.expect(tst, e0 == .None)
	for yy in r0.y ..< r0.y + r0.h {
		for xx in r0.x ..< r0.x + r0.w {
			cache.atlas_alpha[int(yy) * int(cache.atlas_w) + int(xx)] = 255
		}
	}
	append(&cache.glyphs, t.Glyph_Entry{rect = r0})

	cl: r.CmdList
	defer r.cmdlist_free(&cl)
	testing.expect(tst, render_frame(&b, &cl, &cache) == .Ok)

	// Frame 2: pack a 14px-tall glyph into row 0 (same y = 0!), then force a wrap to row 1.
	r1, e1 := t.atlas_alloc(&cache, 14, 14, false)
	testing.expect(tst, e1 == .None && r1.y == 0, "second glyph lands on row 0")
	for yy in r1.y ..< r1.y + r1.h {
		for xx in r1.x ..< r1.x + r1.w {
			cache.atlas_alpha[int(yy) * int(cache.atlas_w) + int(xx)] = 255
		}
	}
	append(&cache.glyphs, t.Glyph_Entry{rect = r1})

	// Wide glyph forces row wrap so cache.atlas_cursor_y > b.glyph_up_y.
	r2, e2 := t.atlas_alloc(&cache, cache.atlas_w - 4, 10, false)
	testing.expect(tst, e2 == .None && r2.y > 0, "third glyph wraps to row 1")
	append(&cache.glyphs, t.Glyph_Entry{rect = r2})

	// Draw r1 at (10, 10) -> size 14x14. Its top half (y = 12) must be painted!
	r.cmdlist_reset(&cl)
	append(&cl.glyphs, r.Glyph_Inst{
		atlas = {r1.x, r1.y, r1.w, r1.h},
		offset = {10, 10},
	})
	append(&cl.runs, r.Glyph_Run{inst_off = 0, inst_cnt = 1, color = {1, 1, 1, 1}})
	r.cmdlist_emit(&cl, r.Cmd{tag = .Text, blend = .Over, clip_idx = r.NO_CLIP, payload = 0, rect = {10, 10, 14, 14}})

	testing.expect(tst, render_frame(&b, &cl, &cache) == .Ok)
	bytes, ok := readback_scene(&b, context.allocator)
	testing.expect(tst, ok)
	defer delete(bytes)

	top_px := img.read_half4(bytes, (12 * 64 + 17) * 8)
	bot_px := img.read_half4(bytes, (22 * 64 + 17) * 8)
	testing.expectf(tst, top_px.a > 0.8 && bot_px.a > 0.8,
		"both top (a=%v) and bottom (a=%v) of row-0 glyph must be uploaded after row wrap", top_px.a, bot_px.a)
	testing.expectf(tst, b.validation_errors == 0, "validation errors: %d", b.validation_errors)
}

@(test)
test_vulkan_copy_alpha_regression :: proc(tst: ^testing.T) {
	b: Backend
	err := device_create(&b, context.allocator, false, true)
	if err == .No_Device || err == .No_Instance {
		testing.expect(tst, true, "skipped: no ICD")
		return
	}
	testing.expect(tst, err == .None)
	defer backend_deinit(&b)
	W, H :: 64, 32
	scene_recreate(&b, W, H)

	sb: sw.Backend
	sw.backend_init(&sb, context.allocator)
	defer sw.backend_deinit(&sb)
	pix := sw.pixmap_new(&sb, W, H)
	defer sw.pixmap_free(&pix, &sb)
	sw.pixmap_clear(&pix, {})

	cl: r.CmdList
	defer r.cmdlist_free(&cl)
	// opaque background
	append(&cl.rects, r.Rect_Payload{fill = {0.2, 0.4, 0.6, 1}})
	r.cmdlist_emit(&cl, r.Cmd{tag = .Rect, blend = .Over, coverage = .Aliased, clip_idx = r.NO_CLIP, payload = 0, rect = {0, 0, W, H}})
	// copy alpha 0: must clear to transparent
	append(&cl.rects, r.Rect_Payload{fill = {1, 0.5, 0.25, 0}})
	r.cmdlist_emit(&cl, r.Cmd{tag = .Rect, blend = .Copy, coverage = .Aliased, clip_idx = r.NO_CLIP, payload = 1, rect = {4, 4, 20, 20}})
	// copy alpha 0.5: must yield premultiplied 0.5-alpha source
	append(&cl.rects, r.Rect_Payload{fill = {1, 0.5, 0.25, 0.5}})
	r.cmdlist_emit(&cl, r.Cmd{tag = .Rect, blend = .Copy, coverage = .Aliased, clip_idx = r.NO_CLIP, payload = 2, rect = {28, 4, 20, 20}})
	// erase: clears destination including alpha
	append(&cl.rects, r.Rect_Payload{fill = {0.1, 0.2, 0.3, 1}})
	r.cmdlist_emit(&cl, r.Cmd{tag = .Rect, blend = .Over, coverage = .Aliased, clip_idx = r.NO_CLIP, payload = 3, rect = {4, 22, 44, 8}})
	append(&cl.rects, r.Rect_Payload{fill = {0, 0, 0, 1}})
	r.cmdlist_emit(&cl, r.Cmd{tag = .Rect, blend = .Erase, coverage = .Aliased, clip_idx = r.NO_CLIP, payload = 4, rect = {8, 24, 8, 4}})

	sw.render(&sb, &pix, &cl, {}, nil, nil)
	testing.expect(tst, render_frame(&b, &cl, nil) == .Ok, "frame submits")
	bytes, ok := readback_scene(&b, context.allocator)
	testing.expect(tst, ok)
	if !ok { return }
	defer delete(bytes)

	check_px :: proc(tst: ^testing.T, pix: ^sw.Pixmap, bytes: []u8, x, y: int, label: string) {
		i := (y * W + x) * 4
		cpu := r.Color{pix.px[i], pix.px[i+1], pix.px[i+2], pix.px[i+3]}
		gpu := img.read_half4(bytes, i * 2)
		testing.expectf(tst, abs(cpu.r - gpu.r) < 0.06 && abs(cpu.g - gpu.g) < 0.06 &&
			abs(cpu.b - gpu.b) < 0.06 && abs(cpu.a - gpu.a) < 0.06,
			"%s: cpu=%v gpu=%v", label, cpu, gpu)
	}
	check_px(tst, &pix, bytes, 10, 10, "copy alpha 0")
	check_px(tst, &pix, bytes, 32, 10, "copy alpha 0.5")
	check_px(tst, &pix, bytes, 12, 26, "erase hole")
	check_px(tst, &pix, bytes, 30, 26, "unaffected beside erase")
	testing.expectf(tst, b.validation_errors == 0, "validation errors: %d", b.validation_errors)
}

@(test)
test_vulkan_copy_erase_all_passes :: proc(tst: ^testing.T) {
	b: Backend
	err := device_create(&b, context.allocator, false, true)
	if err == .No_Device || err == .No_Instance {
		testing.expect(tst, true, "skipped: no ICD")
		return
	}
	testing.expect(tst, err == .None)
	defer backend_deinit(&b)
	W, H :: 160, 72
	scene_recreate(&b, W, H)

	cache, face := t.for_tests(context.allocator)
	defer t.deinit(&cache)

	sb: sw.Backend
	sw.backend_init(&sb, context.allocator)
	defer sw.backend_deinit(&sb)
	pix := sw.pixmap_new(&sb, W, H)
	defer sw.pixmap_free(&pix, &sb)
	sw.pixmap_clear(&pix, {})

	cl: r.CmdList
	defer r.cmdlist_free(&cl)

	// opaque background
	append(&cl.rects, r.Rect_Payload{fill = {0.2, 0.4, 0.6, 1}})
	r.cmdlist_emit(&cl, r.Cmd{tag = .Rect, blend = .Over, coverage = .Aliased, clip_idx = r.NO_CLIP, payload = 0, rect = {0, 0, W, H}})

	// Rect: Copy (top row), Erase (bottom row)
	append(&cl.rects, r.Rect_Payload{fill = {1, 0.5, 0.25, 0.5}})
	r.cmdlist_emit(&cl, r.Cmd{tag = .Rect, blend = .Copy, coverage = .Aliased, clip_idx = r.NO_CLIP, payload = i32(len(cl.rects)-1), rect = {4, 8, 20, 20}})
	append(&cl.rects, r.Rect_Payload{fill = {0, 0, 0, 1}})
	r.cmdlist_emit(&cl, r.Cmd{tag = .Rect, blend = .Erase, coverage = .Aliased, clip_idx = r.NO_CLIP, payload = i32(len(cl.rects)-1), rect = {4, 44, 20, 20}})

	// Path
	append(&cl.path_pts, r.Vec2_Like{0, 0}, r.Vec2_Like{20, 0}, r.Vec2_Like{20, 20}, r.Vec2_Like{0, 20})
	append(&cl.paths, r.Path_Payload{pts_off = 0, pts_cnt = 4, fill = {1, 0.2, 0.1, 0.5}, closed = true, rule = .Nonzero})
	r.cmdlist_emit(&cl, r.Cmd{tag = .Path, blend = .Copy, coverage = .Analytic, clip_idx = r.NO_CLIP, payload = 0, rect = {34, 8, 20, 20}})
	append(&cl.paths, r.Path_Payload{pts_off = 0, pts_cnt = 4, fill = {0, 0, 0, 1}, closed = true, rule = .Nonzero})
	r.cmdlist_emit(&cl, r.Cmd{tag = .Path, blend = .Erase, coverage = .Analytic, clip_idx = r.NO_CLIP, payload = 1, rect = {34, 44, 20, 20}})

	// Image
	px := make([]u8, 4 * 4 * 4)
	defer delete(px)
	for i in 0..<16 { px[i*4+0] = 200; px[i*4+1] = 100; px[i*4+2] = 50; px[i*4+3] = 255 }
	desc := img.Tex_Desc{format = .Rgba8_Srgb, primaries = .Bt709, trc = .Srgb, w = 4, h = 4, pixels = px}
	handle, herr := texture_register(&b, desc)
	testing.expect(tst, herr == .None)
	defer if herr == .None { texture_unregister(&b, handle) }
	l0, cerr := img.convert(desc, context.allocator)
	tex_chain: img.Mip_Chain
	tex_ok := false
	if cerr == .None {
		c, merr := img.mip_chain(l0, 4, 4, context.allocator)
		if merr == .None { tex_chain = c; tex_ok = true }
		delete(l0, context.allocator)
	}
	defer if tex_ok { delete(tex_chain.data) }
	if herr == .None {
		append(&cl.images, r.Image_Payload{tex_idx = handle.idx, tex_gen = handle.gen, src = {0, 0, 4, 4}, tint = {1, 1, 1, 0.5}, filter = .Nearest})
		r.cmdlist_emit(&cl, r.Cmd{tag = .Image, blend = .Copy, coverage = .Aliased, clip_idx = r.NO_CLIP, payload = i32(len(cl.images)-1), rect = {64, 8, 20, 20}})
		append(&cl.images, r.Image_Payload{tex_idx = handle.idx, tex_gen = handle.gen, src = {0, 0, 4, 4}, tint = {1, 1, 1, 1}, filter = .Nearest})
		r.cmdlist_emit(&cl, r.Cmd{tag = .Image, blend = .Erase, coverage = .Aliased, clip_idx = r.NO_CLIP, payload = i32(len(cl.images)-1), rect = {64, 44, 20, 20}})
	}

	// Text: a single monochrome glyph at two cells
	run := t.shape_run(&cache, "A", face, 18, 0)
	mets := t.face_metrics(&cache, face, 18)
	line_h := mets.ascent + mets.descent + mets.line_gap
	emit_glyphs :: proc(cl: ^r.CmdList, cache: ^t.Cache, run: t.Shaped_Run, mets: t.Face_Metrics, base_x, base_y: f32) -> (start, count: i32) {
		gi_off := i32(len(cl.glyphs))
		for g in run.glyphs {
			ent, rerr := t.rasterize_glyph(cache, g.face, g.glyph_index, 18, true)
			if rerr != .None { continue }
			append(&cl.glyphs, r.Glyph_Inst{
				glyph_index = g.glyph_index, face = u32(g.face),
				atlas = {ent.rect.x, ent.rect.y, ent.rect.w, ent.rect.h},
				advance = g.advance,
				offset = {base_x + g.x_offset + f32(ent.left), base_y + mets.ascent - f32(ent.top) - g.y_offset},
				cluster = g.cluster, is_color = ent.color,
			})
		}
		return gi_off, i32(len(cl.glyphs)) - gi_off
	}
	gstart, gcount := emit_glyphs(&cl, &cache, run, mets, 94, 8)
	append(&cl.runs, r.Glyph_Run{inst_off = gstart, inst_cnt = gcount, size_px = 18, baseline = mets.ascent, line_h = line_h, color = {0.9, 0.8, 0.7, 0.5}})
	r.cmdlist_emit(&cl, r.Cmd{tag = .Text, blend = .Copy, coverage = .Analytic, clip_idx = r.NO_CLIP, payload = i32(len(cl.runs)-1), rect = {94, 8, max(run.width, 1), line_h}})
	gstart, gcount = emit_glyphs(&cl, &cache, run, mets, 94, 44)
	append(&cl.runs, r.Glyph_Run{inst_off = gstart, inst_cnt = gcount, size_px = 18, baseline = mets.ascent, line_h = line_h, color = {1, 1, 1, 1}})
	r.cmdlist_emit(&cl, r.Cmd{tag = .Text, blend = .Erase, coverage = .Analytic, clip_idx = r.NO_CLIP, payload = i32(len(cl.runs)-1), rect = {94, 44, max(run.width, 1), line_h}})

	// Grad
	for s in ([]r.Gradient_Stop{{0, {1, 0, 0, 0.5}}, {1, {0, 0, 1, 0.5}}}) { append(&cl.grad_stops, s) }
	append(&cl.effects, r.Effect_Payload{kind = .Gradient, grad_kind = .Linear, p0 = {0, 0.5}, p1 = {1, 0.5}, stop_off = 0, stop_cnt = 2})
	r.cmdlist_emit(&cl, r.Cmd{tag = .Effect, blend = .Copy, coverage = .Aliased, clip_idx = r.NO_CLIP, payload = i32(len(cl.effects)-1), rect = {124, 8, 20, 20}})
	append(&cl.grad_stops, r.Gradient_Stop{0, {1, 1, 1, 1}}, r.Gradient_Stop{1, {1, 1, 1, 1}})
	append(&cl.effects, r.Effect_Payload{kind = .Gradient, grad_kind = .Linear, p0 = {0, 0.5}, p1 = {1, 0.5}, stop_off = 2, stop_cnt = 2})
	r.cmdlist_emit(&cl, r.Cmd{tag = .Effect, blend = .Erase, coverage = .Aliased, clip_idx = r.NO_CLIP, payload = i32(len(cl.effects)-1), rect = {124, 44, 20, 20}})

	atlas := sw.Glyph_Atlas{alpha = cache.atlas_alpha, color = cache.atlas_color, w = cache.atlas_w, h = cache.atlas_h}
	resolve_ctx := Diff_Resolve{}
	if herr == .None { resolve_ctx = Diff_Resolve{idx = handle.idx, gen = handle.gen, chain = &tex_chain} }
	sw.render(&sb, &pix, &cl, atlas, diff_resolve, &resolve_ctx)

	testing.expect(tst, render_frame(&b, &cl, &cache) == .Ok, "frame submits")
	bytes, ok := readback_scene(&b, context.allocator)
	testing.expect(tst, ok)
	if !ok { return }
	defer delete(bytes)

	// per-pass cell-center checks: Copy leaves partial alpha, Erase clears to 0
	copy_centers := [5][2]int{{14, 18}, {44, 18}, {74, 18}, {94, 18}, {134, 18}}
	erase_centers := [5][2]int{{14, 54}, {44, 54}, {74, 54}, {94, 54}, {134, 54}}
	for i in 0..<5 {
		if i == 3 { continue }
		cx, cy := copy_centers[i][0], copy_centers[i][1]
		gc := img.read_half4(bytes, (cy * W + cx) * 8)
		testing.expectf(tst, gc.a > 0.3 && gc.a < 0.7, "Copy pass %d keeps source alpha, got %v", i, gc.a)
		ex, ey := erase_centers[i][0], erase_centers[i][1]
		ge := img.read_half4(bytes, (ey * W + ex) * 8)
		testing.expectf(tst, ge.a < 0.05, "Erase pass %d clears alpha, got %v", i, ge.a)
	}
	// Text pass: find the strongest glyph ink pixel in each cell and confirm Copy/Erase altered alpha there.
	{
		min_x, min_y := 94, 8
		min_a: f32 = 2
		for yy in 8..<32 { for xx in 94..<118 {
			a := pix.px[(yy*W+xx)*4+3]
			if a < min_a { min_a = a; min_x = xx; min_y = yy }
		}}
		ga := img.read_half4(bytes, (min_y*W+min_x)*8).a
		testing.expectf(tst, min_a < 0.98 && ga < 0.98 && abs(ga - min_a) < 0.35, "Text Copy alpha matches software (%v vs %v)", ga, min_a)
		min_a = 2
		for yy in 44..<68 { for xx in 94..<118 {
			a := pix.px[(yy*W+xx)*4+3]
			if a < min_a { min_a = a; min_x = xx; min_y = yy }
		}}
		ga = img.read_half4(bytes, (min_y*W+min_x)*8).a
		testing.expectf(tst, min_a < 0.5 && ga < 0.5 && abs(ga - min_a) < 0.2, "Text Erase alpha matches software (%v vs %v)", ga, min_a)
	}
	// whole-scene GPU vs software conformance
	fails := 0
	max_diff: f32 = 0
	for yy in 0..<H {
		for xx in 0..<W {
			ii := (yy * W + xx) * 4
			gc := img.read_half4(bytes, ii * 2)
			ca := pix.px[ii+3]
			if gc.a < 0.15 && ca < 0.15 { continue }
			cc := r.Color{pix.px[ii], pix.px[ii+1], pix.px[ii+2], ca}
			d := max(max(abs(cc.r - gc.r), abs(cc.g - gc.g)), max(abs(cc.b - gc.b), abs(cc.a - gc.a)))
			if d > max_diff { max_diff = d }
			if d > 0.35 { fails += 1 }
		}
	}
	testing.expectf(tst, fails == 0, "Copy/Erase CPU/GPU mismatches=%d max_diff=%.3f", fails, max_diff)
	testing.expectf(tst, b.validation_errors == 0, "validation errors: %d", b.validation_errors)
}

@(test)
test_streaming_texture_upload_and_update :: proc(tst: ^testing.T) {
	b: Backend
	err := device_create(&b, context.allocator, false, true)
	if err == .No_Device || err == .No_Instance {
		testing.expect(tst, true, "skipped: no ICD")
		return
	}
	testing.expect(tst, err == .None)
	defer backend_deinit(&b)
	scene_recreate(&b, 64, 48)

	h, terr := texture_create_streaming(&b, 4, 4)
	testing.expect(tst, terr == .None, "streaming create")
	defer texture_unregister(&b, h)
	testing.expect(tst, b.desc_dirty, "creation sets desc_dirty once")

	frame_buf := make([]byte, 4 * 4 * 8)
	defer delete(frame_buf)
	for i in 0..<16 { img.write_half4(frame_buf, i * 8, {1, 0, 0, 1}) }
	testing.expect(tst, texture_update_linear(&b, h, frame_buf) == .None)
	testing.expect(tst, texture_update_linear(&b, h, frame_buf[:16]) == .Bad_Desc, "short update rejected")
	stale := h
	stale.gen += 1
	testing.expect(tst, texture_update_linear(&b, stale, frame_buf) == .Bad_Desc, "stale handle rejected")

	cl: r.CmdList
	defer r.cmdlist_free(&cl)
	append(&cl.images, r.Image_Payload{tex_idx = h.idx, tex_gen = h.gen, src = {0, 0, 4, 4}, tint = {1, 1, 1, 1}, filter = .Nearest})
	r.cmdlist_emit(&cl, r.Cmd{tag = .Image, clip_idx = r.NO_CLIP, payload = 0, rect = {12, 10, 4, 4}})

	testing.expect(tst, render_frame(&b, &cl, nil) == .Ok, "first streaming frame submits")
	testing.expect(tst, !b.desc_dirty, "render clears desc_dirty")
	bytes, ok := readback_scene(&b, context.allocator)
	testing.expect(tst, ok)
	if ok {
		c := img.read_half4(bytes, (11 * 64 + 13) * 8)
		testing.expect(tst, c.r > 0.9 && c.g < 0.1 && c.a > 0.9, "uploaded red frame visible")
		delete(bytes)
	}

	// second update to green: no descriptor rewrite, in-frame staged copy
	for i in 0..<16 { img.write_half4(frame_buf, i * 8, {0, 1, 0, 1}) }
	testing.expect(tst, texture_update_linear(&b, h, frame_buf) == .None)
	testing.expect(tst, b.desc_dirty == false, "update never sets desc_dirty")
	testing.expect(tst, render_frame(&b, &cl, nil) == .Ok, "second streaming frame submits")
	testing.expect(tst, b.desc_dirty == false, "still no descriptor rewrite")
	bytes2, ok2 := readback_scene(&b, context.allocator)
	testing.expect(tst, ok2)
	if ok2 {
		c := img.read_half4(bytes2, (11 * 64 + 13) * 8)
		testing.expect(tst, c.g > 0.9 && c.r < 0.1 && c.a > 0.9, "updated green frame visible")
		delete(bytes2)
	}
	testing.expectf(tst, b.validation_errors == 0, "validation errors: %d", b.validation_errors)

	// unregister frees the host staging slice and retires the image
	texture_unregister(&b, h)
	e := &b.texs[h.idx]
	testing.expect(tst, !e.alive && e.pending_pixels == nil, "unregister releases streaming state")
}

@(test)
test_backend_trim_caches_clears_tess_cache :: proc(tst: ^testing.T) {
	b: Backend
	err := device_create(&b, context.allocator, false, true)
	if err == .No_Device || err == .No_Instance {
		testing.expect(tst, true, "skipped: no ICD")
		return
	}
	testing.expect(tst, err == .None)
	defer backend_deinit(&b)
	scene_recreate(&b, 64, 48)

	out: [dynamic]Path_Vert
	defer delete(out)
	pts := []r.Vec2_Like{{0, 0}, {20, 0}, {20, 10}, {0, 10}}
	first, count := tess_cache_lookup_or_fill(&b.tess_cache, &b.tess_scratch, pts, .Nonzero, false, 1, &out)
	testing.expect(tst, first == 0 && count > 0, "tess cache populated")
	testing.expect(tst, len(b.tess_cache.entries) == 1 && len(b.tess_cache.verts) > 0, "cache holds geometry")

	backend_trim_caches(&b)
	testing.expect(tst, len(b.tess_cache.entries) == 0 && len(b.tess_cache.verts) == 0 && len(b.tess_cache.buckets) == 0,
		"trim clears tessellation cache")
	testing.expect(tst, b.tess_cache.allocator.procedure != nil, "cache allocator rebound")
	clear(&out)
	first2, count2 := tess_cache_lookup_or_fill(&b.tess_cache, &b.tess_scratch, pts, .Nonzero, false, 2, &out)
	testing.expect(tst, first2 == 0 && count2 == count, "paths re-tessellate after trim")
	testing.expect(tst, b.tess_cache.misses == 1 && b.tess_cache.hits == 0, "fresh cache starts cold")
	backend_trim_caches(nil)
}

@(test)
test_pre_rotate_rect_all_orientations :: proc(tst: ^testing.T) {
	// Logical display is 800x400 (landscape); rect at (64, 32, 128, 64).
	lw, lh := i32(800), i32(400)
	dr := r.Dirty_Rect{x = 64, y = 32, w = 128, h = 64}

	// IDENTITY: swap_extent = 800x400
	r0 := pre_rotate_rect(dr, lw, lh, {.IDENTITY})
	testing.expect_value(tst, r0.offset, vk.Offset2D{64, 32})
	testing.expect_value(tst, r0.extent, vk.Extent2D{128, 64})

	// ROTATE_90: swap_extent = 400x800; fx = lh - (y + h) = 304, fy = x = 64, ext = (h, w) = (64, 128)
	r90 := pre_rotate_rect(dr, lw, lh, {.ROTATE_90})
	testing.expect_value(tst, r90.offset, vk.Offset2D{304, 64})
	testing.expect_value(tst, r90.extent, vk.Extent2D{64, 128})
	testing.expect(tst, r90.offset.x >= 0 && r90.offset.x + i32(r90.extent.width) <= lh, "90 deg within swap_w")
	testing.expect(tst, r90.offset.y >= 0 && r90.offset.y + i32(r90.extent.height) <= lw, "90 deg within swap_h")

	// ROTATE_180: swap_extent = 800x400; fx = lw - (x + w) = 608, fy = lh - (y + h) = 304
	r180 := pre_rotate_rect(dr, lw, lh, {.ROTATE_180})
	testing.expect_value(tst, r180.offset, vk.Offset2D{608, 304})
	testing.expect_value(tst, r180.extent, vk.Extent2D{128, 64})

	// ROTATE_270: swap_extent = 400x800; fx = y = 32, fy = lw - (x + w) = 608, ext = (h, w) = (64, 128)
	r270 := pre_rotate_rect(dr, lw, lh, {.ROTATE_270})
	testing.expect_value(tst, r270.offset, vk.Offset2D{32, 608})
	testing.expect_value(tst, r270.extent, vk.Extent2D{64, 128})
	testing.expect(tst, r270.offset.x >= 0 && r270.offset.x + i32(r270.extent.width) <= lh, "270 deg within swap_w")
	testing.expect(tst, r270.offset.y >= 0 && r270.offset.y + i32(r270.extent.height) <= lw, "270 deg within swap_h")
}

@(test)
test_vulkan_partial_scene_parity :: proc(tst: ^testing.T) {
	b: Backend
	err := device_create(&b, context.allocator, false, true)
	if err == .No_Device || err == .No_Instance {
		testing.expect(tst, true, "skipped: no ICD")
		return
	}
	testing.expect(tst, err == .None)
	defer backend_deinit(&b)
	testing.expect(tst, b.scene_pass_partial_clear != 0, "scene_pass_partial_clear created")
	scene_recreate(&b, 256, 256)

	dirty: r.Dirty_Grid
	defer r.dirty_grid_deinit(&dirty)
	scene_inited := false

	cl: r.CmdList
	defer r.cmdlist_free(&cl)

	build :: proc(cl: ^r.CmdList, mx, my: f32, mcol: r.Color) {
		r.cmdlist_reset(cl)
		// Static red rect at top-left
		append(&cl.rects, r.Rect_Payload{fill = {1, 0, 0, 1}})
		r.cmdlist_emit(cl, r.Cmd{tag = .Rect, blend = .Over, coverage = .Analytic, clip_idx = r.NO_CLIP, payload = 0, rect = {12, 12, 40, 40}})
		// Moving rect on right/bottom
		append(&cl.rects, r.Rect_Payload{fill = mcol})
		r.cmdlist_emit(cl, r.Cmd{tag = .Rect, blend = .Over, coverage = .Analytic, clip_idx = r.NO_CLIP, payload = 1, rect = {mx, my, 40, 40}})
	}

	// Frame 1: Full
	build(&cl, 136, 136, {0, 1, 0, 1})
	res1, o1 := render_frame_headless_cached(&b, &cl, nil, &dirty, &scene_inited)
	testing.expect_value(tst, res1, Frame_Result.Ok)
	testing.expect_value(tst, o1, r.Dirty_Outcome.Full)

	// Frame 2: Identical -> Skipped
	res2, o2 := render_frame_headless_cached(&b, &cl, nil, &dirty, &scene_inited)
	testing.expect_value(tst, res2, Frame_Result.Skipped)
	testing.expect_value(tst, o2, r.Dirty_Outcome.Skip)

	// Frame 3: Move second rect to (192, 192) -> Partial
	build(&cl, 192, 192, {0, 0, 1, 1})
	res3, o3 := render_frame_headless_cached(&b, &cl, nil, &dirty, &scene_inited)
	testing.expect_value(tst, res3, Frame_Result.Ok)
	testing.expect_value(tst, o3, r.Dirty_Outcome.Partial)
	wait_all_fences(&b)
	partial_bytes, ok_p := readback_scene(&b, context.allocator)
	testing.expect(tst, ok_p, "readback after partial")
	defer if ok_p { delete(partial_bytes) }

	// Reference full render of the exact same frame 3
	testing.expect_value(tst, render_frame(&b, &cl, nil), Frame_Result.Ok)
	wait_all_fences(&b)
	full_bytes, ok_f := readback_scene(&b, context.allocator)
	testing.expect(tst, ok_f, "readback after full")
	defer if ok_f { delete(full_bytes) }

	if ok_p && ok_f {
		testing.expect_value(tst, len(partial_bytes), len(full_bytes))
		mismatches := 0
		for i in 0 ..< len(partial_bytes) {
			if partial_bytes[i] != full_bytes[i] {
				mismatches += 1
			}
		}
		testing.expectf(tst, mismatches == 0, "partial vs full scene readback byte mismatches: %d", mismatches)
	}
	testing.expect_value(tst, b.frames_skipped, u64(1))
	testing.expect_value(tst, b.frames_partial, u64(1))
	testing.expectf(tst, b.validation_errors == 0, "validation errors: %d", b.validation_errors)
}

@(test)
test_choose_present_mode :: proc(tst: ^testing.T) {
	both := []vk.PresentModeKHR{.FIFO, .MAILBOX, .IMMEDIATE}
	fifo_only := []vk.PresentModeKHR{.FIFO}

	// Default zero value is .Fifo -> always .FIFO.
	cfg: Device_Config
	testing.expect_value(tst, cfg.present_mode, Present_Mode_Preference.Fifo)
	testing.expect_value(tst, choose_present_mode(.Fifo, both), vk.PresentModeKHR.FIFO)
	testing.expect_value(tst, choose_present_mode(.Fifo, fifo_only), vk.PresentModeKHR.FIFO)

	// Opt-in .Mailbox selects .MAILBOX when advertised, else .FIFO.
	testing.expect_value(tst, choose_present_mode(.Mailbox, both), vk.PresentModeKHR.MAILBOX)
	testing.expect_value(tst, choose_present_mode(.Mailbox, fifo_only), vk.PresentModeKHR.FIFO)
}

@(test)
test_lazy_effect_scratch_and_trim :: proc(tst: ^testing.T) {
	b: Backend
	err := device_create(&b, context.allocator, false, true)
	if err == .No_Device || err == .No_Instance {
		testing.expect(tst, true, "skipped: no ICD")
		return
	}
	testing.expect(tst, err == .None)
	defer backend_deinit(&b)

	scene_recreate(&b, 128, 128)
	// Plain rect frame must NOT allocate snapshot/blur_tmp scratch.
	cl: r.CmdList
	defer r.cmdlist_free(&cl)
	append(&cl.rects, r.Rect_Payload{fill = {1, 0, 0, 1}})
	r.cmdlist_emit(&cl, r.Cmd{tag = .Rect, blend = .Over, coverage = .Analytic, clip_idx = r.NO_CLIP, payload = 0, rect = {8, 8, 40, 40}})
	testing.expect_value(tst, render_frame(&b, &cl, nil), Frame_Result.Ok)
	wait_all_fences(&b)
	testing.expect(tst, b.snapshot.img == 0 && b.blur_tmp.img == 0 && b.blur_tmp_fb == 0,
		"plain scene must not allocate backdrop/blur scratch")

	// Frame with Backdrop_Blur allocates scratch lazily.
	append(&cl.effects, r.Effect_Payload{kind = .Backdrop_Blur, radius = 8, tint = {1, 1, 1, 0.2}})
	r.cmdlist_emit(&cl, r.Cmd{tag = .Effect, blend = .Over, coverage = .Analytic, clip_idx = r.NO_CLIP, payload = 0, rect = {16, 16, 64, 64}})
	testing.expect_value(tst, render_frame(&b, &cl, nil), Frame_Result.Ok)
	wait_all_fences(&b)
	testing.expect(tst, b.snapshot.img != 0 && b.blur_tmp.img != 0 && b.blur_tmp_fb != 0,
		"Backdrop_Blur lazily allocates scratch")

	// backend_trim_caches releases scratch targets.
	backend_trim_caches(&b)
	testing.expect(tst, b.snapshot.img == 0 && b.blur_tmp.img == 0 && b.blur_tmp_fb == 0,
		"trim releases backdrop/blur scratch")

	// Next Backdrop_Blur frame recreates scratch cleanly.
	testing.expect_value(tst, render_frame(&b, &cl, nil), Frame_Result.Ok)
	wait_all_fences(&b)
	testing.expect(tst, b.snapshot.img != 0 && b.blur_tmp.img != 0 && b.blur_tmp_fb != 0,
		"scratch recreated after trim")
	testing.expectf(tst, b.validation_errors == 0, "validation errors: %d", b.validation_errors)
}

@(test)
test_choose_scene_format :: proc(tst: ^testing.T) {
	cfg: Device_Config
	testing.expect_value(tst, cfg.scene_format, Scene_Format.Auto)
	testing.expect_value(tst, choose_scene_format(.Auto, true), vk.Format.R8G8B8A8_SRGB)
	testing.expect_value(tst, choose_scene_format(.Auto, false), vk.Format.R16G16B16A16_SFLOAT)
	testing.expect_value(tst, choose_scene_format(.Rgba8_Srgb, false), vk.Format.R8G8B8A8_SRGB)
	testing.expect_value(tst, choose_scene_format(.Rgba16_Float, true), vk.Format.R16G16B16A16_SFLOAT)
	testing.expect_value(tst, scene_format_bytes_per_pixel(.R8G8B8A8_SRGB), 4)
	testing.expect_value(tst, scene_format_bytes_per_pixel(.R16G16B16A16_SFLOAT), 8)
}

@(test)
test_vulkan_srgb8_scene_and_partial_parity :: proc(tst: ^testing.T) {
	b: Backend
	err := device_create_with_config(&b, context.allocator, false, Device_Config{
		enable_validation = true,
		scene_format = .Rgba8_Srgb,
	})
	if err == .No_Device || err == .No_Instance {
		testing.expect(tst, true, "skipped: no ICD")
		return
	}
	testing.expect(tst, err == .None)
	defer backend_deinit(&b)
	testing.expect_value(tst, b.scene_fmt, vk.Format.R8G8B8A8_SRGB)

	scene_recreate(&b, 256, 256)
	dirty: r.Dirty_Grid
	defer r.dirty_grid_deinit(&dirty)
	scene_inited := false

	cl: r.CmdList
	defer r.cmdlist_free(&cl)

	build :: proc(cl: ^r.CmdList, mx, my: f32, mcol: r.Color) {
		r.cmdlist_reset(cl)
		// Static opaque red rect + backdrop blur region at top-left
		append(&cl.rects, r.Rect_Payload{fill = {1, 0, 0, 1}})
		r.cmdlist_emit(cl, r.Cmd{tag = .Rect, blend = .Over, coverage = .Analytic, clip_idx = r.NO_CLIP, payload = 0, rect = {12, 12, 40, 40}})
		append(&cl.effects, r.Effect_Payload{kind = .Backdrop_Blur, radius = 4, tint = {1, 1, 1, 0.25}})
		r.cmdlist_emit(cl, r.Cmd{tag = .Effect, blend = .Over, coverage = .Analytic, clip_idx = r.NO_CLIP, payload = 0, rect = {20, 20, 32, 32}})
		// Moving rect on right/bottom
		append(&cl.rects, r.Rect_Payload{fill = mcol})
		r.cmdlist_emit(cl, r.Cmd{tag = .Rect, blend = .Over, coverage = .Analytic, clip_idx = r.NO_CLIP, payload = 1, rect = {mx, my, 40, 40}})
	}

	// Frame 1: Full
	build(&cl, 136, 136, {0, 1, 0, 1})
	res1, o1 := render_frame_headless_cached(&b, &cl, nil, &dirty, &scene_inited)
	testing.expect_value(tst, res1, Frame_Result.Ok)
	testing.expect_value(tst, o1, r.Dirty_Outcome.Full)

	// Frame 2: Identical -> Skipped
	res2, o2 := render_frame_headless_cached(&b, &cl, nil, &dirty, &scene_inited)
	testing.expect_value(tst, res2, Frame_Result.Skipped)
	testing.expect_value(tst, o2, r.Dirty_Outcome.Skip)

	// Frame 3: Move rect -> Partial
	build(&cl, 192, 192, {0, 0, 1, 1})
	res3, o3 := render_frame_headless_cached(&b, &cl, nil, &dirty, &scene_inited)
	testing.expect_value(tst, res3, Frame_Result.Ok)
	testing.expect_value(tst, o3, r.Dirty_Outcome.Partial)
	wait_all_fences(&b)
	partial_bytes, ok_p := readback_scene(&b, context.allocator)
	testing.expect(tst, ok_p, "srgb8 readback after partial")
	defer if ok_p { delete(partial_bytes) }

	// Reference full render
	testing.expect_value(tst, render_frame(&b, &cl, nil), Frame_Result.Ok)
	wait_all_fences(&b)
	full_bytes, ok_f := readback_scene(&b, context.allocator)
	testing.expect(tst, ok_f, "srgb8 readback after full")
	defer if ok_f { delete(full_bytes) }

	if ok_p && ok_f {
		testing.expect_value(tst, len(partial_bytes), 256 * 256 * 4)
		testing.expect_value(tst, len(full_bytes), 256 * 256 * 4)
		// Blue rect at (200, 200) -> sRGB8 (0, 0, 255, 255)
		px := (200 * 256 + 200) * 4
		testing.expect(tst, partial_bytes[px + 0] == 0 && partial_bytes[px + 1] == 0 &&
			partial_bytes[px + 2] == 255 && partial_bytes[px + 3] == 255, "blue rect in sRGB8 scene")
		mismatches := 0
		for i in 0 ..< len(partial_bytes) {
			if partial_bytes[i] != full_bytes[i] { mismatches += 1 }
		}
		testing.expectf(tst, mismatches == 0, "sRGB8 partial vs full mismatches: %d", mismatches)
	}
	testing.expectf(tst, b.validation_errors == 0, "validation errors: %d", b.validation_errors)
}

@(test)
test_vulkan_layered_partial_and_batched_path_clips :: proc(tst: ^testing.T) {
	b: Backend
	err := device_create(&b, context.allocator, false, true)
	if err == .No_Device || err == .No_Instance {
		testing.expect(tst, true, "skipped: no ICD")
		return
	}
	testing.expect(tst, err == .None)
	defer backend_deinit(&b)
	scene_recreate(&b, 256, 256)

	dirty: r.Dirty_Grid
	defer r.dirty_grid_deinit(&dirty)
	scene_inited := false

	cl: r.CmdList
	defer r.cmdlist_free(&cl)

	build :: proc(cl: ^r.CmdList, layer_x: f32, layer_col: r.Color) {
		r.cmdlist_reset(cl)
		// Two disjoint path-clipped rects on layer 0 to exercise batched clip-atlas pass.
		p0 := i32(len(cl.path_pts))
		append(&cl.path_pts, r.Vec2_Like{8, 8}, r.Vec2_Like{72, 8}, r.Vec2_Like{40, 72})
		c0 := r.cmdlist_push_clip(cl, r.ClipEntry{kind = .Path, rect = {8, 8, 64, 64}, path_off = p0, path_cnt = 3})
		append(&cl.rects, r.Rect_Payload{fill = {0.9, 0.2, 0.2, 1}})
		r.cmdlist_emit(cl, r.Cmd{tag = .Rect, blend = .Over, coverage = .Analytic, clip_idx = c0, payload = 0, rect = {8, 8, 64, 64}})

		p1 := i32(len(cl.path_pts))
		append(&cl.path_pts, r.Vec2_Like{8, 136}, r.Vec2_Like{72, 136}, r.Vec2_Like{72, 200}, r.Vec2_Like{8, 168})
		c1 := r.cmdlist_push_clip(cl, r.ClipEntry{kind = .Path, rect = {8, 136, 64, 64}, path_off = p1, path_cnt = 4})
		append(&cl.rects, r.Rect_Payload{fill = {0.2, 0.7, 0.9, 1}})
		r.cmdlist_emit(cl, r.Cmd{tag = .Rect, blend = .Over, coverage = .Analytic, clip_idx = c1, payload = 1, rect = {8, 136, 64, 64}})

		// Static layer-1 overlay on the top-right.
		append(&cl.rects, r.Rect_Payload{fill = {0.2, 0.8, 0.3, 0.75}})
		r.cmdlist_emit(cl, r.Cmd{tag = .Rect, blend = .Over, coverage = .Analytic, clip_idx = r.NO_CLIP, layer = 1, payload = 2, rect = {150, 16, 64, 48}})

		// Moving layer-1 rect on the bottom-right (triggers partial redraw with c.layer > 0).
		append(&cl.rects, r.Rect_Payload{fill = layer_col})
		r.cmdlist_emit(cl, r.Cmd{tag = .Rect, blend = .Over, coverage = .Analytic, clip_idx = r.NO_CLIP, layer = 1, payload = 3, rect = {layer_x, 150, 48, 48}})
	}

	// Frame 1: Full
	build(&cl, 136, {0.9, 0.7, 0.1, 0.8})
	res1, o1 := render_frame_headless_cached(&b, &cl, nil, &dirty, &scene_inited)
	testing.expect_value(tst, res1, Frame_Result.Ok)
	testing.expect_value(tst, o1, r.Dirty_Outcome.Full)

	// Frame 2: Move layer-1 rect -> must stay Partial (no .Full fallback for layer > 0)
	build(&cl, 184, {0.4, 0.3, 0.95, 0.85})
	res2, o2 := render_frame_headless_cached(&b, &cl, nil, &dirty, &scene_inited)
	testing.expect_value(tst, res2, Frame_Result.Ok)
	testing.expect_value(tst, o2, r.Dirty_Outcome.Partial)
	testing.expect_value(tst, b.frames_partial, u64(1))
	wait_all_fences(&b)
	partial_bytes, ok_p := readback_scene(&b, context.allocator)
	testing.expect(tst, ok_p, "readback after layered partial")
	defer if ok_p { delete(partial_bytes) }

	// Reference full render of frame 2
	testing.expect_value(tst, render_frame(&b, &cl, nil), Frame_Result.Ok)
	wait_all_fences(&b)
	full_bytes, ok_f := readback_scene(&b, context.allocator)
	testing.expect(tst, ok_f, "readback after layered full")
	defer if ok_f { delete(full_bytes) }

	if ok_p && ok_f {
		testing.expect_value(tst, len(partial_bytes), len(full_bytes))
		mismatches := 0
		for i in 0 ..< len(partial_bytes) {
			if partial_bytes[i] != full_bytes[i] { mismatches += 1 }
		}
		testing.expectf(tst, mismatches == 0, "layered partial vs full mismatches: %d", mismatches)
	}
	testing.expectf(tst, b.validation_errors == 0, "validation errors: %d", b.validation_errors)
}

@(test)
test_choose_present_mode_immediate_fallbacks :: proc(t: ^testing.T) {
	all := [?]vk.PresentModeKHR{.FIFO, .MAILBOX, .IMMEDIATE}
	no_imm := [?]vk.PresentModeKHR{.FIFO, .MAILBOX}
	fifo_only := [?]vk.PresentModeKHR{.FIFO}

	testing.expect_value(t, choose_present_mode(.Immediate, all[:]), vk.PresentModeKHR.IMMEDIATE)
	testing.expect_value(t, choose_present_mode(.Immediate, no_imm[:]), vk.PresentModeKHR.MAILBOX)
	testing.expect_value(t, choose_present_mode(.Immediate, fifo_only[:]), vk.PresentModeKHR.FIFO)
	testing.expect_value(t, choose_present_mode(.Mailbox, all[:]), vk.PresentModeKHR.MAILBOX)
	testing.expect_value(t, choose_present_mode(.Fifo, all[:]), vk.PresentModeKHR.FIFO)
}

@(test)
test_sparkline_clip_gradient_gpu :: proc(tst: ^testing.T) {
	b: Backend
	err := device_create(&b, context.allocator, false, true)
	if err == .No_Device || err == .No_Instance {
		testing.expect(tst, true, "skipped: no ICD")
		return
	}
	testing.expect(tst, err == .None)
	defer backend_deinit(&b)
	// Scene wider than CLIP_ATLAS_SIZE (2048) to catch frustum-clipping of
	// path clips beyond x = 2048 as well as negative-viewport top-row artifacts.
	W, H :: 2400, 300
	scene_recreate(&b, W, H)

	cl: r.CmdList
	defer r.cmdlist_free(&cl)

	// Place sparkline crossing x = 2048 (1980..2205) and at y = 137 (> 0).
	ox: f32 = 1980
	oy: f32 = 137
	sw: f32 = 225
	sh: f32 = 48
	pad_y: f32 = 3.2
	plot_h := sh - 2 * pad_y

	// Wave matching opintel dbo.sp_provision_l2: 16 points of sin(phase + k*0.55)
	// Subdivided with monotonic Catmull-Rom (matching widgets.sparkline)
	vals := [16]f32{
		23.000, 21.820, 18.628, 14.365, 10.301, 7.624, 7.053, 8.712,
		12.164, 16.410, 20.233, 22.567, 22.845, 20.996, 17.446, 13.153,
	}
	lo := vals[0]
	hi := vals[0]
	for v in vals {
		if v < lo { lo = v }
		if v > hi { hi = v }
	}
	rng := hi - lo
	raw: [16]r.Vec2_Like
	for k in 0 ..< 16 {
		u := f32(k) / 15.0
		t := clamp((vals[k] - lo) / rng, 0, 1)
		raw[k] = {ox + u * sw, oy + pad_y + (1.0 - t) * plot_h}
	}
	off := i32(len(cl.path_pts))
	tau: f32 = 0.35
	for i in 0 ..< 15 {
		p0 := raw[max(i - 1, 0)]
		p1 := raw[i]
		p2 := raw[i + 1]
		p3 := raw[min(i + 2, 15)]
		append(&cl.path_pts, p1)
		y_lo := min(p1.y, p2.y)
		y_hi := max(p1.y, p2.y)
		m1x := (p2.x - p0.x) * tau
		m1y := (p2.y - p0.y) * tau
		m2x := (p3.x - p1.x) * tau
		m2y := (p3.y - p1.y) * tau
		for s in 1 ..< 5 {
			tt := f32(s) / 5.0
			t2 := tt * tt
			t3 := t2 * tt
			h1 := 2 * t3 - 3 * t2 + 1
			h2 := -2 * t3 + 3 * t2
			h3 := t3 - 2 * t2 + tt
			h4 := t3 - t2
			x := h1 * p1.x + h2 * p2.x + h3 * m1x + h4 * m2x
			y := clamp(h1 * p1.y + h2 * p2.y + h3 * m1y + h4 * m2y, y_lo, y_hi)
			append(&cl.path_pts, r.Vec2_Like{x, y})
		}
	}
	append(&cl.path_pts, raw[15])
	append(&cl.path_pts, r.Vec2_Like{ox + sw, oy + sh})
	append(&cl.path_pts, r.Vec2_Like{ox, oy + sh})
	cnt := i32(len(cl.path_pts)) - off

	ci := r.cmdlist_push_clip(&cl, r.ClipEntry{
		kind = .Path,
		rect = {ox, oy, sw, sh},
		path_off = off,
		path_cnt = cnt,
	})
	append(&cl.grad_stops, r.Gradient_Stop{offset = 0, color = {0.5, 0.7, 1.0, 0.5}})
	append(&cl.grad_stops, r.Gradient_Stop{offset = 1, color = {0.5, 0.7, 1.0, 0.0}})
	append(&cl.effects, r.Effect_Payload{
		kind = .Gradient,
		grad_kind = .Linear,
		p0 = {0, 0},
		p1 = {0, 1},
		stop_off = 0,
		stop_cnt = 2,
	})
	r.cmdlist_emit(&cl, r.Cmd{tag = .Effect, clip_idx = ci, payload = 0, rect = {ox, oy, sw, sh}})

	res := render_frame(&b, &cl, nil)
	testing.expect(tst, res == .Ok)
	bytes, ok := readback_scene(&b, context.allocator)
	testing.expect(tst, ok)
	if !ok { return }
	defer delete(bytes)

	at_a :: proc(bytes: []u8, x, y: int) -> f32 {
		return img.read_half4(bytes, (y * W + x) * 8).a
	}
	// Under left descent (x = 1980 + 15 = 1995 < 2048, y = 137 + 24)
	al := at_a(bytes, 1995, 161)
	// Under right hump (x = 1980 + 170 = 2150 > 2048, y = 137 + 24)
	ar := at_a(bytes, 2150, 161)
	// Top row (y = 137, above curve peak at 137 + 3.2): must be completely empty across entire width!
	max_top: f32 = 0
	for dx in 0 ..< int(sw) {
		a := at_a(bytes, int(ox) + dx, int(oy))
		if a > max_top { max_top = a }
	}
	testing.expectf(tst, al > 0.1, "left descent alpha expected > 0.1, got %f", al)
	testing.expectf(tst, ar > 0.1, "right hump (>2048px) alpha expected > 0.1, got %f", ar)
	testing.expectf(tst, max_top < 0.01, "top row above curve should be empty, got max alpha %f", max_top)
	testing.expectf(tst, b.validation_errors == 0, "validation errors: %d", b.validation_errors)
}
