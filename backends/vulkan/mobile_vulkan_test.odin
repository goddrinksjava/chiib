package vk_backend

import "core:testing"
import vk "vendor:vulkan"
import r "chiib:render"
import img "chiib:images"

@(test)
test_vulkan_mobile_policy_helpers :: proc(tst: ^testing.T) {
	testing.expect(tst, choose_composite_alpha({.INHERIT}, true) == {.INHERIT}, "INHERIT-only surface chosen for transparent request")
	testing.expect(tst, choose_composite_alpha({.INHERIT}, false) == {.INHERIT}, "INHERIT-only surface chosen for opaque request")
	testing.expect(tst, choose_composite_alpha({.OPAQUE, .PRE_MULTIPLIED, .INHERIT}, false) == {.OPAQUE}, "opaque prefers OPAQUE")
	testing.expect(tst, choose_composite_alpha({.OPAQUE, .PRE_MULTIPLIED, .INHERIT}, true) == {.PRE_MULTIPLIED}, "transparent prefers PRE_MULTIPLIED")
	testing.expect(tst, choose_composite_alpha({.OPAQUE, .POST_MULTIPLIED}, true) == {.POST_MULTIPLIED}, "transparent falls back to POST_MULTIPLIED")
	testing.expect(tst, choose_composite_alpha({.OPAQUE, .PRE_MULTIPLIED}, false) == {.OPAQUE}, "opaque does not select PRE when OPAQUE exists")
	testing.expect(tst, choose_composite_alpha({}, true) == {.OPAQUE}, "empty capability set has OPAQUE fallback")
	testing.expect(tst, composite_alpha_is_transparent({.PRE_MULTIPLIED}, false, false), "PRE_MULTIPLIED is transparent")
	testing.expect(tst, !composite_alpha_is_transparent({.INHERIT}, true, false), "INHERIT opaque window is not transparent")
	testing.expect(tst, composite_alpha_is_transparent({.INHERIT}, true, true), "translucent Android INHERIT is transparent")
	testing.expect(tst, !composite_alpha_is_transparent({.INHERIT}, false, true), "opaque request ignores INHERIT translucency")
	testing.expect(tst, !composite_alpha_is_transparent({.OPAQUE}, true, true), "OPAQUE stays opaque")

	testing.expect(tst, clamp_surface_transform({.ROTATE_90}) == {.ROTATE_90}, "ROTATE_90 kept")
	testing.expect(tst, clamp_surface_transform({.ROTATE_180}) == {.ROTATE_180}, "ROTATE_180 kept")
	testing.expect(tst, clamp_surface_transform({.ROTATE_270}) == {.ROTATE_270}, "ROTATE_270 kept")
	testing.expect(tst, clamp_surface_transform({.HORIZONTAL_MIRROR_ROTATE_90}) == {.IDENTITY}, "mirror combination falls back to identity")
	testing.expect(tst, clamp_surface_transform({}) == {.IDENTITY}, "empty transform is identity")
	testing.expect(tst, pre_rot_index({.IDENTITY}) == 0 && pre_rot_index({.ROTATE_90}) == 1 &&
		pre_rot_index({.ROTATE_180}) == 2 && pre_rot_index({.ROTATE_270}) == 3, "pre-rotation index mapping")
	iw, ih := swap_extent_for_rotation(2242, 1080, {.ROTATE_90})
	testing.expect(tst, iw == 1080 && ih == 2242, "90-degree swapchain uses identity extent")
	iw2, ih2 := swap_extent_for_rotation(2242, 1080, {.ROTATE_270})
	testing.expect(tst, iw2 == 1080 && ih2 == 2242, "270-degree swapchain uses identity extent")
	iw3, ih3 := swap_extent_for_rotation(2242, 1080, {.IDENTITY})
	testing.expect(tst, iw3 == 2242 && ih3 == 1080, "identity keeps extent")

	// derive_swapchain_geometry: display extent stays logical; identity
	// swapchain extent swaps on 90/270; 180 keeps the extent.
	min_ext := vk.Extent2D{1, 1}
	max_ext := vk.Extent2D{8192, 8192}
	g0 := derive_swapchain_geometry(vk.Extent2D{2242, 1080}, min_ext, max_ext, {.IDENTITY})
	testing.expect(tst, g0.logical_w == 2242 && g0.logical_h == 1080 && g0.swap_w == 2242 && g0.swap_h == 1080 && g0.pre_rot == 0,
		"identity geometry keeps display/swap extent")
	g90 := derive_swapchain_geometry(vk.Extent2D{2242, 1080}, min_ext, max_ext, {.ROTATE_90})
	testing.expect(tst, g90.logical_w == 2242 && g90.logical_h == 1080 && g90.swap_w == 1080 && g90.swap_h == 2242 &&
		g90.pre_transform == {.ROTATE_90} && g90.pre_rot == 1, "90-degree geometry swaps swapchain only")
	g180 := derive_swapchain_geometry(vk.Extent2D{2242, 1080}, min_ext, max_ext, {.ROTATE_180})
	testing.expect(tst, g180.logical_w == 2242 && g180.logical_h == 1080 && g180.swap_w == 2242 && g180.swap_h == 1080 &&
		g180.pre_transform == {.ROTATE_180} && g180.pre_rot == 2, "180-degree geometry keeps extent")
	g270 := derive_swapchain_geometry(vk.Extent2D{2242, 1080}, min_ext, max_ext, {.ROTATE_270})
	testing.expect(tst, g270.logical_w == 2242 && g270.logical_h == 1080 && g270.swap_w == 1080 && g270.swap_h == 2242 &&
		g270.pre_transform == {.ROTATE_270} && g270.pre_rot == 3, "270-degree geometry swaps swapchain only")
	gclamp := derive_swapchain_geometry(vk.Extent2D{2242, 1080}, vk.Extent2D{1200, 1500}, vk.Extent2D{2000, 2000}, {.ROTATE_90})
	testing.expect(tst, gclamp.logical_w == 2242 && gclamp.logical_h == 1080 &&
		gclamp.swap_w == 1200 && gclamp.swap_h == 2000, "swap extent clamps to surface min/max")
}

@(test)
test_vulkan_tex_limit_capacity_and_dummy_slot :: proc(tst: ^testing.T) {
	testing.expect(tst, tex_limit_for_device(false, 16384, 0) == 16384, "normal limit has no engine cap")
	testing.expect(tst, tex_limit_for_device(true, 16, 64) == 64, "update-after-bind uses UAB limit")
	testing.expect(tst, tex_limit_for_device(false, 32, 4096) == 32, "small mobile limit respected")
	testing.expect(tst, tex_limit_for_device(true, 32, 0) == 0, "zero UAB limit yields zero")
	testing.expect(tst, tex_array_limit_for_device(false, 16384, 0, 16384, 0) == 16383, "array slots reserve clip sampler")
	testing.expect(tst, tex_array_limit_for_device(true, 32, 64, 32, 64) == 63, "array slots use UAB limits")
	testing.expect(tst, tex_array_limit_for_device(false, 128, 0, 64, 0) == 63, "descriptor-set total limit respected")
	testing.expect(tst, tex_array_limit_for_device(false, 1, 0, 1, 0) == 0, "limit below two slots rejected")
	testing.expect(tst, tex_array_limit_for_device(true, 201_326_592, 201_326_592, 201_326_592, 201_326_592) == MAX_TEX_DESCRIPTORS,
		"huge driver sampled-image limits clamp to MAX_TEX_DESCRIPTORS")
	testing.expect(tst, texture_next_capacity(2, 1000) == 4 && texture_next_capacity(4, 1000) == 8, "capacity doubles")
	testing.expect(tst, texture_next_capacity(8, 12) == 12, "capacity caps at device limit")
	testing.expect(tst, texture_next_capacity(12, 12) == 12, "capacity stops at device limit")

	b: Backend
	err := device_create(&b, context.allocator, false, true)
	if err == .No_Device || err == .No_Instance {
		testing.expect(tst, true, "no Vulkan ICD; skipped")
		return
	}
	testing.expect(tst, err == .None, "device creation")
	defer backend_deinit(&b)
	testing.expect(tst, b.tex_limit >= 2, "device sampled-image limit used as ceiling")
	testing.expect(tst, b.tex_capacity >= 2 && b.tex_capacity <= b.tex_limit, "capacity starts within device limit")
	if texture_variable_count_enabled(&b) {
		testing.expect(tst, b.tex_capacity == 2, "variable-count device starts at dummy + one slot")
	} else {
		testing.expect(tst, b.tex_capacity == b.tex_limit, "non-variable-count device uses full limit")
	}
	testing.expect(tst, max_user_textures(&b) == b.tex_capacity - 1, "dummy slot reserved from user registry")
	testing.expect(tst, dummy_tex_slot(&b) == b.tex_capacity - 1, "dummy slot is last descriptor slot")
}

@(test)
test_vulkan_dual_src_blend_false_pipeline_fallback :: proc(tst: ^testing.T) {
	b: Backend
	err := device_create(&b, context.allocator, false, true)
	if err == .No_Device || err == .No_Instance {
		testing.expect(tst, true, "no Vulkan ICD; skipped")
		return
	}
	testing.expect(tst, err == .None, "device creation")
	defer backend_deinit(&b)
	scene_recreate(&b, 32, 32)

	sr, dr, sa, da := blend_config(.Copy, false)
	testing.expect(tst, sr == .ONE && dr == .ONE_MINUS_SRC_ALPHA && sa == .ONE && da == .ONE_MINUS_SRC_ALPHA,
		"Copy fallback uses single-source blend factors")
	old_dual := b.has_dual_src_blend
	b.has_dual_src_blend = false
	pipe := pipeline_get(&b, .Rect, .Copy, false, b.scene_pass)
	testing.expect(tst, pipe != 0, "Copy pipeline creates without dualSrcBlend")

	cl: r.CmdList
	defer r.cmdlist_free(&cl)
	append(&cl.rects, r.Rect_Payload{fill = {1, 0.2, 0.1, 0.7}})
	r.cmdlist_emit(&cl, r.Cmd{tag = .Rect, blend = .Copy, coverage = .Aliased, clip_idx = r.NO_CLIP, payload = 0, rect = {4, 4, 16, 16}})
	res := render_frame(&b, &cl, nil)
	testing.expect(tst, res == .Ok, "frame with fallback Copy pipeline submits")
	bytes, ok := readback_scene(&b, context.allocator)
	testing.expect(tst, ok)
	if ok {
		defer delete(bytes)
		px := img.read_half4(bytes, (12 * 32 + 12) * 8)
		testing.expectf(tst, px.r > 0.6 && px.r < 0.8 && px.g > 0.08 && px.g < 0.2 && px.a > 0.6 && px.a < 0.8, "Copy fallback paints premultiplied alpha=0.7 (got %v)", px)
	}
	b.has_dual_src_blend = old_dual
	testing.expectf(tst, b.validation_errors == 0, "validation errors: %d", b.validation_errors)
}

@(private = "file")
comp_probe_pixel :: proc(bytes: []u8, x, y: int) -> (r0, g0, b0: f32) {
	p := img.read_half4(bytes, (y * 4 + x) * 8)
	return p.r, p.g, p.b
}

@(private = "file")
Comp_Corner_Color :: struct { tl, tr, bl, br: [3]f32 }

@(private = "file")
comp_check_corner :: proc(tst: ^testing.T, bytes: []u8, x, y: int, want: [3]f32, label: string) {
	r0, g0, b0 := comp_probe_pixel(bytes, x, y)
	testing.expectf(tst, abs(r0 - want[0]) < 0.2 && abs(g0 - want[1]) < 0.2 && abs(b0 - want[2]) < 0.2,
		"%s: got (%v,%v,%v) want %v", label, r0, g0, b0, want)
}

@(test)
test_vulkan_comp_pre_rot_headless_pixels :: proc(tst: ^testing.T) {
	b: Backend
	err := device_create(&b, context.allocator, false, true)
	if err == .No_Device || err == .No_Instance {
		testing.expect(tst, true, "no Vulkan ICD; skipped")
		return
	}
	testing.expect(tst, err == .None, "device creation")
	defer backend_deinit(&b)
	scene_recreate(&b, 4, 4)

	// Paint four solid scene quadrants: TL red, TR green, BL blue, BR white.
	cl: r.CmdList
	defer r.cmdlist_free(&cl)
	quads := []struct{ color: [4]f32, rect: [4]f32 }{
		{{1, 0, 0, 1}, {0, 0, 2, 2}},
		{{0, 1, 0, 1}, {2, 0, 2, 2}},
		{{0, 0, 1, 1}, {0, 2, 2, 2}},
		{{1, 1, 1, 1}, {2, 2, 2, 2}},
	}
	for q in quads {
		append(&cl.rects, r.Rect_Payload{fill = r.Color{r = q.color[0], g = q.color[1], b = q.color[2], a = q.color[3]}})
		r.cmdlist_emit(&cl, r.Cmd{tag = .Rect, blend = .Over, coverage = .Aliased, clip_idx = r.NO_CLIP, payload = i32(len(cl.rects)-1), rect = q.rect})
	}
	testing.expect(tst, render_frame(&b, &cl, nil) == .Ok, "scene quadrants render")
	scene_bytes, scene_ok := readback_scene(&b, context.allocator)
	testing.expect(tst, scene_ok)
	if scene_ok {
		defer delete(scene_bytes)
		sr, sg, _ := comp_probe_pixel(scene_bytes, 0, 0)
		tr, tg, _ := comp_probe_pixel(scene_bytes, 3, 0)
		br, bg, bb := comp_probe_pixel(scene_bytes, 3, 3)
		testing.expectf(tst, sr > 0.8 && tg > 0.8 && br > 0.8 && bg > 0.8 && bb > 0.8, "scene quadrant sanity")
	}

	dst, derr := tex_image_create(&b, 4, 4, .R16G16B16A16_SFLOAT, {.COLOR_ATTACHMENT, .TRANSFER_SRC}, 1)
	testing.expect(tst, derr == .None, "probe destination image")
	dst.view = image_view(&b, &dst, {.COLOR}, 1)
	fb: vk.Framebuffer
	defer {
		if fb != 0 { b.disp.DestroyFramebuffer(b.device, fb, nil) }
		image_free(&b, &dst)
	}
	rp := make_render_pass(&b, .R16G16B16A16_SFLOAT, .DONT_CARE, .UNDEFINED, .TRANSFER_SRC_OPTIMAL)
	if rp == 0 { testing.expect(tst, false, "probe render pass"); return }
	defer b.disp.DestroyRenderPass(b.device, rp, nil)
	fci := vk.FramebufferCreateInfo{
		sType = .FRAMEBUFFER_CREATE_INFO, renderPass = rp,
		attachmentCount = 1, pAttachments = &dst.view, width = 4, height = 4, layers = 1,
	}
	testing.expect(tst, b.disp.CreateFramebuffer(b.device, &fci, nil, &fb) == .SUCCESS, "probe framebuffer")

	ds, dpool, ds_err := alloc_desc_set(&b, b.comp_layout)
	testing.expect(tst, ds_err == .None, "probe descriptor set")
	if ds_err != .None { return }
	defer {
		if ds != 0 && dpool != 0 { b.disp.FreeDescriptorSets(b.device, dpool, 1, &ds) }
	}
	desc_write_image(&b, ds, 0, .COMBINED_IMAGE_SAMPLER, b.scene.view,
		sampler_variant(&b, .Clamp_To_Edge, false), .SHADER_READ_ONLY_OPTIMAL)

	pipe := comp_pipeline_get(&b, 0, true, rp)
	testing.expect(tst, pipe != 0, "composite probe pipeline")

	// Expected source colors for output corners TL, TR, BL, BR per rotation.
	red := [3]f32{1, 0, 0}
	green := [3]f32{0, 1, 0}
	blue := [3]f32{0, 0, 1}
	white := [3]f32{1, 1, 1}
	expected := [4]Comp_Corner_Color{
		{tl = red, tr = green, bl = blue, br = white},
		{tl = blue, tr = red, bl = white, br = green},
		{tl = white, tr = blue, bl = green, br = red},
		{tl = green, tr = white, bl = red, br = blue},
	}

	hb := host_buffer_alloc(&b, 4 * 4 * 8, {.TRANSFER_DST})
	if hb.buf == 0 { testing.expect(tst, false, "probe readback buffer"); return }
	defer buffer_free(&b, &hb)

	for rot in 0..<4 {
		cb := begin_temp_cmd(&b)
		rpbi := vk.RenderPassBeginInfo{
			sType = .RENDER_PASS_BEGIN_INFO, renderPass = rp, framebuffer = fb,
			renderArea = {extent = {4, 4}},
		}
		b.disp.CmdBeginRenderPass(cb, &rpbi, .INLINE)
		vp := vk.Viewport{width = 4, height = 4, maxDepth = 1}
		sc := vk.Rect2D{extent = {4, 4}}
		b.disp.CmdSetViewport(cb, 0, 1, &vp)
		b.disp.CmdSetScissor(cb, 0, 1, &sc)
		b.disp.CmdBindPipeline(cb, .GRAPHICS, pipe)
		b.disp.CmdBindDescriptorSets(cb, .GRAPHICS, b.comp_pipe_layout, 0, 1, &ds, 0, nil)
		pc := Comp_Push{lw = 10000.0, premult = 0, pre_rot = u32(rot)}
		b.disp.CmdPushConstants(cb, b.comp_pipe_layout, {.FRAGMENT}, 0, 16, &pc)
		b.disp.CmdDraw(cb, 3, 1, 0, 0)
		b.disp.CmdEndRenderPass(cb)
		region := vk.BufferImageCopy{
			imageSubresource = {aspectMask = {.COLOR}, mipLevel = 0, baseArrayLayer = 0, layerCount = 1},
			imageExtent = {4, 4, 1},
		}
		b.disp.CmdCopyImageToBuffer(cb, dst.img, .TRANSFER_SRC_OPTIMAL, hb.buf, 1, &region)
		end_temp_cmd(&b, cb)

		mapped: rawptr
		if b.disp.MapMemory(b.device, hb.mem, 0, vk.DeviceSize(4 * 4 * 8), {}, &mapped) != .SUCCESS {
			testing.expect(tst, false, "map probe readback")
			return
		}
		out := (cast([^]u8)mapped)[:4 * 4 * 8]
		// Copy before unmapping because the next iteration overwrites hb.
		pix := make([]u8, len(out))
		defer delete(pix)
		copy(pix, out)
		b.disp.UnmapMemory(b.device, hb.mem)

		exp := expected[rot]
		comp_check_corner(tst, pix, 0, 0, exp.tl, "TL")
		comp_check_corner(tst, pix, 3, 0, exp.tr, "TR")
		comp_check_corner(tst, pix, 0, 3, exp.bl, "BL")
		comp_check_corner(tst, pix, 3, 3, exp.br, "BR")
	}
	testing.expectf(tst, b.validation_errors == 0, "validation errors: %d", b.validation_errors)
}
