package vk_backend

// Slice 8b headless Vulkan tests: host validation skip-and-count,
// CPU/GPU conformance for gradients and backdrop blur, and a
// backdrop-reading app-registered custom shader.

import "core:testing"
import r "chiib:render"
import img "chiib:images"
import sw "chiib:backends/software"

@(private = "file")
Pt :: struct { x, y: int }

@(private = "file")
TEST_CUSTOM_FRAG :: #load("shaders/custom_test.frag.spv", []u8)

@(private = "file")
gpu_px :: proc(bytes: []u8, W: int, x, y: int) -> r.Color {
	return img.read_half4(bytes, (y * W + x) * 8)
}

@(private = "file")
cpu_px :: proc(p: ^sw.Pixmap, x, y: int) -> r.Color {
	i := (y * int(p.w) + x) * 4
	return {p.px[i], p.px[i+1], p.px[i+2], p.px[i+3]}
}

@(private = "file")
close1 :: proc(a, b, tol: f32) -> bool {
	d := a - b
	if d < 0 { d = -d }
	return d <= tol
}

@(private = "file")
expect_gpu_cpu_close :: proc(tst: ^testing.T, label: string, g: r.Color, c: r.Color, tol: f32) {
	ok := close1(g.r, c.r, tol) && close1(g.g, c.g, tol) && close1(g.b, c.b, tol) && close1(g.a, c.a, tol)
	if !ok {
		testing.expectf(tst, false, "%s gpu=(%v,%v,%v,%v) cpu=(%v,%v,%v,%v)", label, g.r, g.g, g.b, g.a, c.r, c.g, c.b, c.a)
	}
}

@(private = "file")
emit_rect :: proc(cl: ^r.CmdList, rect: [4]f32, fill: r.Color) {
	pi := i32(len(cl.rects))
	append(&cl.rects, r.Rect_Payload{fill = fill})
	r.cmdlist_emit(cl, r.Cmd{tag = .Rect, blend = .Over, coverage = .Analytic, clip_idx = r.NO_CLIP, payload = pi, rect = rect})
}

@(test)
test_effect_custom_validation_skip_and_count :: proc(tst: ^testing.T) {
	b: Backend
	err := device_create(&b, context.allocator, false, true)
	if err == .No_Device || err == .No_Instance {
		testing.expect(tst, true, "skipped: no Vulkan ICD")
		return
	}
	testing.expect(tst, err == .None)
	defer backend_deinit(&b)
	testing.expect(tst, size_of(Effect_Head_UBO) == EFFECT_HEAD_STRIDE, "Effect_Head_UBO stride")
	testing.expect(tst, size_of(Grad_UBO) == GRAD_STRIDE, "Grad_UBO stride")
	W, H :: 64, 48
	scene_recreate(&b, W, H)

	sid, serr := custom_shader_register(&b, Custom_Shader_Desc{
		frag_spv = TEST_CUSTOM_FRAG, data_size = 16, reads_backdrop = true, name = "validation-test",
	})
	testing.expect(tst, serr == .None && sid != 0, "custom shader registered")
	defer custom_shader_unregister(&b, sid)

	cl: r.CmdList
	defer r.cmdlist_free(&cl)
	emit_rect(&cl, {4, 4, 12, 12}, r.srgb8(255, 0, 0, 255))
	emit_rect(&cl, {30, 4, 12, 12}, r.srgb8(0, 0, 255, 255))

	blob16 := [16]u8{1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16}
	off0, _ := r.cmdlist_push_custom_data(&cl, blob16[:])
	off1, _ := r.cmdlist_push_custom_data(&cl, blob16[:])
	off2, _ := r.cmdlist_push_custom_data(&cl, blob16[:])
	short8 := [8]u8{7, 7, 7, 7, 7, 7, 7, 7}
	off3, _ := r.cmdlist_push_custom_data(&cl, short8[:])
	emit_custom :: proc(cl: ^r.CmdList, sid: u32, off, ln: i32, rect: [4]f32) {
		pi := i32(len(cl.customs))
		append(&cl.customs, r.Custom_Payload{shader_id = sid, data_off = off, data_len = ln})
		r.cmdlist_emit(cl, r.Cmd{tag = .Custom, blend = .Over, coverage = .Analytic, clip_idx = r.NO_CLIP, payload = pi, rect = rect})
	}
	// 1) unregistered shader id
	emit_custom(&cl, sid + 99, off0, 16, {16, 16, 16, 16})
	// 2) misaligned data_off
	emit_custom(&cl, sid, off1 + 4, 16, {16, 16, 16, 16})
	// 3) out-of-bounds data_off
	emit_custom(&cl, sid, 4096, 16, {16, 16, 16, 16})
	// 4) data_len != manifest data_size
	emit_custom(&cl, sid, off3, 8, {16, 16, 16, 16})
	_ = off2

	res := render_frame(&b, &cl, nil)
	testing.expect(tst, res == .Ok, "frame with malformed custom records submits")
	testing.expect(tst, b.errors == 4, "each malformed custom record skipped and counted")
	testing.expect(tst, b.validation_errors == 0, "no Vulkan validation errors")
	bytes, ok := readback_scene(&b, context.allocator)
	testing.expect(tst, ok)
	if ok {
		defer delete(bytes)
		c0 := gpu_px(bytes, W, 8, 8)
		c1 := gpu_px(bytes, W, 36, 8)
		testing.expect(tst, c0.r > 0.9 && c0.g < 0.1, "rect before malformed records painted")
		testing.expect(tst, c1.b > 0.9 && c1.r < 0.1, "rect after malformed records painted")
	}
}

@(test)
test_effects_gpu_cpu_conformance :: proc(tst: ^testing.T) {
	b: Backend
	err := device_create(&b, context.allocator, false, true)
	if err == .No_Device || err == .No_Instance {
		testing.expect(tst, true, "skipped: no Vulkan ICD")
		return
	}
	testing.expect(tst, err == .None)
	defer backend_deinit(&b)
	W, H :: 96, 64
	scene_recreate(&b, W, H)

	sb: sw.Backend
	sw.backend_init(&sb, context.allocator)
	defer sw.backend_deinit(&sb)
	sp := sw.pixmap_new(&sb, W, H)
	defer sw.pixmap_free(&sp, &sb)

	cl: r.CmdList
	defer r.cmdlist_free(&cl)
	run_both :: proc(tst: ^testing.T, b: ^Backend, sb: ^sw.Backend, sp: ^sw.Pixmap, cl: ^r.CmdList) -> ([]u8, bool) {
		sw.pixmap_clear(sp, {})
		sw.render(sb, sp, cl, {}, nil, nil)
		res := render_frame(b, cl, nil)
		if res != .Ok || b.errors != 0 || b.validation_errors != 0 {
			testing.expectf(tst, false, "gpu render res=%v errors=%d validation=%d", res, b.errors, b.validation_errors)
			return nil, false
		}
		bytes, ok := readback_scene(b, context.allocator)
		return bytes, ok
	}

	// 1) multi-stop linear gradient
	{
		stops := [?]r.Gradient_Stop{
			{0.0, {1, 0, 0, 1}},
			{0.5, {0, 1, 0, 1}},
			{1.0, {0, 0, 1, 1}},
		}
		for s in stops { append(&cl.grad_stops, s) }
		append(&cl.effects, r.Effect_Payload{kind = .Gradient, grad_kind = .Linear, p0 = {0, 0.5}, p1 = {1, 0.5}, stop_off = 0, stop_cnt = 3})
		r.cmdlist_emit(&cl, r.Cmd{tag = .Effect, blend = .Over, coverage = .Analytic, clip_idx = r.NO_CLIP, payload = 0, rect = {8, 8, 64, 32}})
		bytes, ok := run_both(tst, &b, &sb, &sp, &cl)
		if ok {
			defer delete(bytes)
			pts := []Pt{{16, 24}, {40, 24}, {64, 24}}
			for p in pts {
				expect_gpu_cpu_close(tst, "linear", gpu_px(bytes, W, p.x, p.y), cpu_px(&sp, p.x, p.y), 0.1)
			}
			expect_gpu_cpu_close(tst, "linear outside", gpu_px(bytes, W, 2, 24), cpu_px(&sp, 2, 24), 0.02)
		}
	}

	// 2) radial gradient
	{
		clear(&cl.cmds); clear(&cl.effects); clear(&cl.grad_stops)
		stops := [?]r.Gradient_Stop{
			{0.0, {1, 0, 0, 1}},
			{0.5, {0, 1, 0, 1}},
			{1.0, {0, 0, 1, 1}},
		}
		for s in stops { append(&cl.grad_stops, s) }
		append(&cl.effects, r.Effect_Payload{kind = .Gradient, grad_kind = .Radial, p0 = {0.5, 0.5}, p1 = {0.5, 0}, radius = 0.5, stop_off = 0, stop_cnt = 3})
		r.cmdlist_emit(&cl, r.Cmd{tag = .Effect, blend = .Over, coverage = .Analytic, clip_idx = r.NO_CLIP, payload = 0, rect = {16, 16, 48, 32}})
		bytes, ok := run_both(tst, &b, &sb, &sp, &cl)
		if ok {
			defer delete(bytes)
			pts := []Pt{{40, 32}, {56, 32}, {30, 28}}
			for p in pts {
				expect_gpu_cpu_close(tst, "radial", gpu_px(bytes, W, p.x, p.y), cpu_px(&sp, p.x, p.y), 0.1)
			}
		}
	}

	// 3) four-corner gradient
	{
		clear(&cl.cmds); clear(&cl.effects)
		append(&cl.effects, r.Effect_Payload{
			kind = .Gradient, grad_kind = .Four_Corner,
			corners = {{1, 0, 0, 1}, {0, 1, 0, 1}, {0, 0, 1, 1}, {1, 1, 1, 1}},
		})
		r.cmdlist_emit(&cl, r.Cmd{tag = .Effect, blend = .Over, coverage = .Analytic, clip_idx = r.NO_CLIP, payload = 0, rect = {8, 8, 64, 40}})
		bytes, ok := run_both(tst, &b, &sb, &sp, &cl)
		if ok {
			defer delete(bytes)
			pts := []Pt{{40, 28}, {20, 16}, {60, 40}}
			for p in pts {
				expect_gpu_cpu_close(tst, "four-corner", gpu_px(bytes, W, p.x, p.y), cpu_px(&sp, p.x, p.y), 0.12)
			}
		}
	}

	// 4) backdrop blur over a sharp two-tone backdrop
	{
		clear(&cl.cmds); clear(&cl.effects); clear(&cl.rects)
		emit_rect(&cl, {0, 0, 48, H}, {1, 0, 0, 1})
		emit_rect(&cl, {48, 0, 48, H}, {0, 0, 1, 1})
		append(&cl.effects, r.Effect_Payload{
			kind = .Backdrop_Blur, radius = 5,
			radii = {8, 8, 8, 8},
			tint = {},
		})
		r.cmdlist_emit(&cl, r.Cmd{tag = .Effect, blend = .Over, coverage = .Analytic, clip_idx = r.NO_CLIP, payload = 0, rect = {32, 16, 32, 32}})
		bytes, ok := run_both(tst, &b, &sb, &sp, &cl)
		if ok {
			pts := []Pt{{40, 32}, {47, 32}, {48, 32}, {56, 32}}
			for p in pts {
				expect_gpu_cpu_close(tst, "blur", gpu_px(bytes, W, p.x, p.y), cpu_px(&sp, p.x, p.y), 0.12)
			}
			expect_gpu_cpu_close(tst, "blur outside", gpu_px(bytes, W, 10, 32), cpu_px(&sp, 10, 32), 0.03)
			// blurred seam mixes red and blue on the GPU too
			seam := gpu_px(bytes, W, 47, 32)
			testing.expect(tst, seam.r > 0.2 && seam.b > 0.2, "blurred seam mixes both halves")
			delete(bytes)
		}
		// second frame exercises snapshot-inited layout transitions
		bytes2, ok2 := run_both(tst, &b, &sb, &sp, &cl)
		if ok2 {
			defer delete(bytes2)
			expect_gpu_cpu_close(tst, "blur frame2", gpu_px(bytes2, W, 47, 32), cpu_px(&sp, 47, 32), 0.12)
		}
	}

	// 5) blurred effect inside a pushed layer (snapshot from layer target)
	{
		clear(&cl.cmds); clear(&cl.effects); clear(&cl.rects)
		pi0 := i32(len(cl.rects))
		append(&cl.rects, r.Rect_Payload{fill = {1, 0, 0, 1}})
		r.cmdlist_emit(&cl, r.Cmd{tag = .Rect, blend = .Over, coverage = .Analytic, clip_idx = r.NO_CLIP, layer = 1, payload = pi0, rect = {0, 0, 48, H}})
		pi1 := i32(len(cl.rects))
		append(&cl.rects, r.Rect_Payload{fill = {0, 0, 1, 1}})
		r.cmdlist_emit(&cl, r.Cmd{tag = .Rect, blend = .Over, coverage = .Analytic, clip_idx = r.NO_CLIP, layer = 1, payload = pi1, rect = {48, 0, 48, H}})
		append(&cl.effects, r.Effect_Payload{kind = .Backdrop_Blur, radius = 5, tint = {1, 1, 1, 0.25}})
		r.cmdlist_emit(&cl, r.Cmd{tag = .Effect, blend = .Over, coverage = .Analytic, clip_idx = r.NO_CLIP, layer = 1, payload = 0, rect = {32, 16, 32, 32}})
		bytes, ok := run_both(tst, &b, &sb, &sp, &cl)
		if ok {
			defer delete(bytes)
			expect_gpu_cpu_close(tst, "layer blur seam", gpu_px(bytes, W, 47, 32), cpu_px(&sp, 47, 32), 0.12)
			expect_gpu_cpu_close(tst, "layer blur inside", gpu_px(bytes, W, 40, 32), cpu_px(&sp, 40, 32), 0.12)
		}
	}
}

@(test)
test_custom_shader_applies_rrect_and_path_clips :: proc(tst: ^testing.T) {
	b: Backend
	err := device_create(&b, context.allocator, false, true)
	if err == .No_Device || err == .No_Instance {
		testing.expect(tst, true, "skipped: no Vulkan ICD")
		return
	}
	testing.expect(tst, err == .None)
	defer backend_deinit(&b)
	W, H :: 96, 64
	scene_recreate(&b, W, H)

	sid, serr := custom_shader_register(&b, Custom_Shader_Desc{
		frag_spv = TEST_CUSTOM_FRAG, data_size = 16, reads_backdrop = true, name = "clip-exposure",
	})
	testing.expect(tst, serr == .None && sid != 0, "custom shader registered")
	defer custom_shader_unregister(&b, sid)

	cl: r.CmdList
	defer r.cmdlist_free(&cl)
	emit_rect(&cl, {16, 16, 24, 24}, r.srgb8(255, 0, 0, 255))
	emit_rect(&cl, {54, 18, 24, 22}, r.srgb8(255, 0, 0, 255))
	tint := [4]f32{1, 1, 1, 1}
	off, ln := r.cmdlist_push_custom_data(&cl, (cast([^]u8)&tint[0])[:16])
	// rounded-rect clip over the left red square
	rr_clip := r.cmdlist_push_clip(&cl, r.ClipEntry{
		kind = .RRect, rect = {16, 16, 24, 24}, radii = {8, 8, 8, 8},
	})
	append(&cl.customs, r.Custom_Payload{shader_id = sid, data_off = off, data_len = ln})
	r.cmdlist_emit(&cl, r.Cmd{tag = .Custom, blend = .Over, coverage = .Analytic, clip_idx = rr_clip, payload = 0, rect = {16, 16, 24, 24}})
	// path clip (triangle) over the right red block
	append(&cl.path_pts, r.Vec2_Like{54, 40}, r.Vec2_Like{78, 40}, r.Vec2_Like{66, 18})
	path_clip := r.cmdlist_push_clip(&cl, r.ClipEntry{
		kind = .Path, rect = {54, 18, 24, 22}, path_off = 0, path_cnt = 3,
	})
	append(&cl.customs, r.Custom_Payload{shader_id = sid, data_off = off, data_len = ln})
	r.cmdlist_emit(&cl, r.Cmd{tag = .Custom, blend = .Over, coverage = .Analytic, clip_idx = path_clip, payload = 1, rect = {54, 18, 24, 22}})

	res := render_frame(&b, &cl, nil)
	testing.expect(tst, res == .Ok, "custom clip frame submits")
	testing.expect(tst, b.errors == 0 && b.validation_errors == 0, "no backend or validation errors")
	bytes, ok := readback_scene(&b, context.allocator)
	testing.expect(tst, ok)
	if !ok { return }
	defer delete(bytes)
	inside_rr := gpu_px(bytes, W, 28, 28)
	corner_rr := gpu_px(bytes, W, 17, 17)
	testing.expectf(tst, inside_rr.b > 0.85 && inside_rr.r < 0.1, "rrect clip keeps inside (got %v)", inside_rr)
	testing.expectf(tst, corner_rr.r > 0.85 && corner_rr.b < 0.1, "rrect clip masks rounded corner (got %v)", corner_rr)
	inside_path := gpu_px(bytes, W, 66, 34)
	outside_path := gpu_px(bytes, W, 56, 20)
	testing.expectf(tst, inside_path.b > 0.85 && inside_path.r < 0.1, "path clip keeps triangle inside (got %v)", inside_path)
	testing.expectf(tst, outside_path.r > 0.85 && outside_path.b < 0.1, "path clip masks outside triangle (got %v)", outside_path)
}

@(test)
test_custom_shader_reads_backdrop :: proc(tst: ^testing.T) {
	b: Backend
	err := device_create(&b, context.allocator, false, true)
	if err == .No_Device || err == .No_Instance {
		testing.expect(tst, true, "skipped: no Vulkan ICD")
		return
	}
	testing.expect(tst, err == .None)
	defer backend_deinit(&b)
	W, H :: 96, 64
	scene_recreate(&b, W, H)

	sid, serr := custom_shader_register(&b, Custom_Shader_Desc{
		frag_spv = TEST_CUSTOM_FRAG, data_size = 16, reads_backdrop = true, name = "swap-tint",
	})
	testing.expect(tst, serr == .None && sid != 0, "custom shader registered")
	defer custom_shader_unregister(&b, sid)

	cl: r.CmdList
	defer r.cmdlist_free(&cl)
	emit_rect(&cl, {16, 16, 32, 16}, r.srgb8(255, 0, 0, 255))
	tint := [4]f32{1, 1, 1, 1}
	off, ln := r.cmdlist_push_custom_data(&cl, (cast([^]u8)&tint[0])[:16])
	append(&cl.customs, r.Custom_Payload{shader_id = sid, data_off = off, data_len = ln})
	ci := r.cmdlist_push_clip(&cl, r.ClipEntry{kind = .Rect, rect = {20, 20, 10, 10}})
	r.cmdlist_emit(&cl, r.Cmd{tag = .Custom, blend = .Over, coverage = .Analytic, clip_idx = ci, payload = 0, rect = {16, 16, 32, 16}})

	for frame in 0..<2 {
		res := render_frame(&b, &cl, nil)
		testing.expect(tst, res == .Ok, "custom shader frame submits")
		testing.expect(tst, b.errors == 0, "no backend errors")
		testing.expect(tst, b.validation_errors == 0, "no Vulkan validation errors")
		bytes, ok := readback_scene(&b, context.allocator)
		testing.expect(tst, ok)
		if ok {
			c := gpu_px(bytes, W, 24, 24)
			testing.expectf(tst, c.b > 0.85 && c.r < 0.1 && c.a > 0.85, "frame %d: red backdrop channel-swapped to blue (%v)", frame, c)
			unclipped := gpu_px(bytes, W, 32, 24)
			testing.expectf(tst, unclipped.r > 0.85 && unclipped.b < 0.1, "frame %d: pixel outside clip stays red (%v)", frame, unclipped)
			delete(bytes)
		}
	}
}
