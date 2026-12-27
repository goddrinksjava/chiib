package vk_backend

import "core:testing"
import vk "vendor:vulkan"
import r "chiib:render"
import img "chiib:images"

@(private = "file")
Test_Canvas_User :: struct {
	device:           vk.Device,
	queue:            vk.Queue,
	clear_color:      [4]f32,
	produce_calls:    int,
	teardown_calls:   int,
	teardown_ok:      bool,
	device_stored:    bool,
	seen_extent:      vk.Extent2D,
	seen_generation:  u64,
	seen_depth_image: vk.Image,
	seen_depth_view:  vk.ImageView,
	seen_extra_count: int,
	seen_extras_ok:   bool,
	// fallback 1.2 render pass + framebuffer (app-owned)
	rp:            vk.RenderPass,
	fb:            vk.Framebuffer,
	fb_generation: u64,
	// per-test resolved device procs (avoids vendor:vulkan globals)
	cmd_begin_rendering:   vk.ProcCmdBeginRendering,
	cmd_end_rendering:     vk.ProcCmdEndRendering,
	create_render_pass:    vk.ProcCreateRenderPass,
	destroy_render_pass:   vk.ProcDestroyRenderPass,
	create_framebuffer:    vk.ProcCreateFramebuffer,
	destroy_framebuffer:   vk.ProcDestroyFramebuffer,
	cmd_begin_render_pass: vk.ProcCmdBeginRenderPass,
	cmd_end_render_pass:   vk.ProcCmdEndRenderPass,
	device_wait_idle:      vk.ProcDeviceWaitIdle,
}

@(private = "file")
test_produce_clear :: proc(gpu: ^Gpu_Canvas, user: rawptr) {
	u := cast(^Test_Canvas_User)user
	if !u.device_stored {
		u.device = gpu.device
		u.queue = gpu.queue
		gdpa := gpu.get_device_proc_addr
		if gdpa != nil {
			u.cmd_begin_rendering = cast(vk.ProcCmdBeginRendering)gdpa(gpu.device, "vkCmdBeginRendering")
			u.cmd_end_rendering = cast(vk.ProcCmdEndRendering)gdpa(gpu.device, "vkCmdEndRendering")
			u.create_render_pass = cast(vk.ProcCreateRenderPass)gdpa(gpu.device, "vkCreateRenderPass")
			u.destroy_render_pass = cast(vk.ProcDestroyRenderPass)gdpa(gpu.device, "vkDestroyRenderPass")
			u.create_framebuffer = cast(vk.ProcCreateFramebuffer)gdpa(gpu.device, "vkCreateFramebuffer")
			u.destroy_framebuffer = cast(vk.ProcDestroyFramebuffer)gdpa(gpu.device, "vkDestroyFramebuffer")
			u.cmd_begin_render_pass = cast(vk.ProcCmdBeginRenderPass)gdpa(gpu.device, "vkCmdBeginRenderPass")
			u.cmd_end_render_pass = cast(vk.ProcCmdEndRenderPass)gdpa(gpu.device, "vkCmdEndRenderPass")
			u.device_wait_idle = cast(vk.ProcDeviceWaitIdle)gdpa(gpu.device, "vkDeviceWaitIdle")
		}
		u.device_stored = true
	}
	u.produce_calls += 1
	u.seen_extent = gpu.extent
	u.seen_generation = gpu.generation
	u.seen_depth_image = gpu.depth_image
	u.seen_depth_view = gpu.depth
	u.seen_extra_count = len(gpu.attachments)
	u.seen_extras_ok = true
	for a in gpu.attachments {
		if a == 0 { u.seen_extras_ok = false }
	}
	cv := vk.ClearValue{color = vk.ClearColorValue{float32 = u.clear_color}}
	if gpu.has_dynamic_rendering {
		catt := vk.RenderingAttachmentInfo{
			sType = .RENDERING_ATTACHMENT_INFO,
			imageView = gpu.view,
			imageLayout = .COLOR_ATTACHMENT_OPTIMAL,
			loadOp = .CLEAR,
			storeOp = .STORE,
			clearValue = cv,
		}
		ri := vk.RenderingInfo{
			sType = .RENDERING_INFO,
			renderArea = {extent = gpu.extent},
			layerCount = 1,
			colorAttachmentCount = 1,
			pColorAttachments = &catt,
		}
		if gpu.depth != 0 {
			dv := vk.ClearValue{depthStencil = vk.ClearDepthStencilValue{depth = 1.0}}
			datt := vk.RenderingAttachmentInfo{
				sType = .RENDERING_ATTACHMENT_INFO,
				imageView = gpu.depth,
				imageLayout = .DEPTH_STENCIL_ATTACHMENT_OPTIMAL,
				loadOp = .CLEAR,
				storeOp = .STORE,
				clearValue = dv,
			}
			ri.pDepthAttachment = &datt
		}
		u.cmd_begin_rendering(gpu.cmd, &ri)
		u.cmd_end_rendering(gpu.cmd)
		return
	}
	if u.rp == 0 {
		att := vk.AttachmentDescription{
			format = gpu.format,
			samples = {._1},
			loadOp = .CLEAR,
			storeOp = .STORE,
			initialLayout = .COLOR_ATTACHMENT_OPTIMAL,
			finalLayout = .COLOR_ATTACHMENT_OPTIMAL,
		}
		ref := vk.AttachmentReference{attachment = 0, layout = .COLOR_ATTACHMENT_OPTIMAL}
		sub := vk.SubpassDescription{pipelineBindPoint = .GRAPHICS, colorAttachmentCount = 1, pColorAttachments = &ref}
		dep := vk.SubpassDependency{
			srcSubpass = vk.SUBPASS_EXTERNAL,
			dstSubpass = 0,
			srcStageMask = {.COLOR_ATTACHMENT_OUTPUT, .EARLY_FRAGMENT_TESTS},
			dstStageMask = {.COLOR_ATTACHMENT_OUTPUT},
			srcAccessMask = {},
			dstAccessMask = {.COLOR_ATTACHMENT_WRITE},
			dependencyFlags = {.BY_REGION},
		}
		rpci := vk.RenderPassCreateInfo{
			sType = .RENDER_PASS_CREATE_INFO,
			attachmentCount = 1,
			pAttachments = &att,
			subpassCount = 1,
			pSubpasses = &sub,
			dependencyCount = 1,
			pDependencies = &dep,
		}
		u.create_render_pass(gpu.device, &rpci, nil, &u.rp)
	}
	if u.fb == 0 || u.fb_generation != gpu.generation {
		if u.fb != 0 { u.destroy_framebuffer(gpu.device, u.fb, nil) }
		fci := vk.FramebufferCreateInfo{
			sType = .FRAMEBUFFER_CREATE_INFO,
			renderPass = u.rp,
			attachmentCount = 1,
			pAttachments = &gpu.view,
			width = gpu.extent.width,
			height = gpu.extent.height,
			layers = 1,
		}
		u.create_framebuffer(gpu.device, &fci, nil, &u.fb)
		u.fb_generation = gpu.generation
	}
	rpbi := vk.RenderPassBeginInfo{
		sType = .RENDER_PASS_BEGIN_INFO,
		renderPass = u.rp,
		framebuffer = u.fb,
		renderArea = {extent = gpu.extent},
		clearValueCount = 1,
		pClearValues = &cv,
	}
	u.cmd_begin_render_pass(gpu.cmd, &rpbi, .INLINE)
	u.cmd_end_render_pass(gpu.cmd)
}

@(private = "file")
test_teardown :: proc(user: rawptr) {
	u := cast(^Test_Canvas_User)user
	u.teardown_calls += 1
	if u.fb != 0 && u.destroy_framebuffer != nil { u.destroy_framebuffer(u.device, u.fb, nil); u.fb = 0 }
	if u.rp != 0 && u.destroy_render_pass != nil { u.destroy_render_pass(u.device, u.rp, nil); u.rp = 0 }
	// Runs while the exposed device is still alive (contract: drain ->
	// teardown -> free targets -> destroy device).
	if u.device != nil && u.device_wait_idle != nil {
		if u.device_wait_idle(u.device) == .SUCCESS { u.teardown_ok = true }
	}
}

@(private = "file")
test_emit_image :: proc(cl: ^r.CmdList, h: Tex_Handle, src_w, src_h: f32, dst: [4]f32, filter := r.Filter_Mode.Linear) {
	append(&cl.images, r.Image_Payload{
		tex_idx = h.idx,
		tex_gen = h.gen,
		src = {0, 0, src_w, src_h},
		tint = {1, 1, 1, 1},
		filter = filter,
		address = .Clamp_To_Edge,
	})
	r.cmdlist_emit(cl, r.Cmd{tag = .Image, clip_idx = r.NO_CLIP, payload = i32(len(cl.images) - 1), rect = dst})
}

@(test)
test_device_version_negotiation :: proc(tst: ^testing.T) {
	b: Backend
	err := device_create_with_config(&b, context.allocator, false, Device_Config{enable_validation = true})
	if err == .No_Device || err == .No_Instance {
		testing.expect(tst, true, "no Vulkan ICD on this machine; skipped")
		return
	}
	testing.expect(tst, err == .None, "device creation")
	if err == .None {
		testing.expect(tst, b.api_version >= vk.API_VERSION_1_2, "negotiated >= 1.2")
		if b.api_version >= vk.API_VERSION_1_3 {
			testing.expect(tst, b.has_dynamic_rendering, "1.3+ enables dynamicRendering when supported")
		}
		testing.expect(tst, b.validation_enabled, "validation layer enabled")
		testing.expectf(tst, b.validation_errors == 0, "validation errors: %d", b.validation_errors)
		backend_deinit(&b)
	}

	b2: Backend
	err2 := device_create_with_config(&b2, context.allocator, false, Device_Config{
		enable_validation = true,
		min_api_version = vk.API_VERSION_1_2,
		max_api_version = vk.API_VERSION_1_2,
	})
	if err2 != .None {
		testing.expect(tst, false, "1.2-capped device creation")
		return
	}
	defer backend_deinit(&b2)
	testing.expect(tst, b2.api_version == vk.API_VERSION_1_2, "max_api_version clamps negotiated version")
	testing.expect(tst, !b2.has_dynamic_rendering, "1.2 device has no dynamicRendering")
	testing.expect(tst, !b2.has_synchronization2, "1.2 device has no synchronization2")
	testing.expect(tst, b2.validation_enabled && b2.validation_errors == 0, "no validation errors")
}

@(test)
test_canvas_clear_and_composite :: proc(tst: ^testing.T) {
	b: Backend
	err := device_create(&b, context.allocator, false, true)
	if err == .No_Device || err == .No_Instance {
		testing.expect(tst, true, "no Vulkan ICD on this machine; skipped")
		return
	}
	testing.expect(tst, err == .None)
	defer backend_deinit(&b)
	scene_recreate(&b, 64, 48)

	u: Test_Canvas_User
	u.clear_color = {0.25, 0.5, 0.75, 1.0}
	h, cerr := canvas_register(&b, Canvas_Desc{
		produce = test_produce_clear,
		teardown = test_teardown,
		user = &u,
		w = 32, h = 32,
		format = .Rgba16_Float,
		primaries = .Bt709,
		trc = .Linear,
	})
	testing.expect(tst, cerr == .None, "canvas registered")
	if cerr != .None { return }
	defer canvas_unregister(&b, h)
	testing.expect(tst, canvas_generation(&b, h) == 1, "initial generation 1")

	cl: r.CmdList
	defer r.cmdlist_free(&cl)
	test_emit_image(&cl, h, 32, 32, {4, 4, 24, 24})
	res := render_frame(&b, &cl, nil)
	testing.expect(tst, res == .Ok, "frame submits")
	bytes, ok := readback_scene(&b, context.allocator)
	testing.expect(tst, ok)
	if ok {
		defer delete(bytes)
		px := img.read_half4(bytes, (16 * 64 + 16) * 8)
		testing.expectf(tst, abs(px.r - 0.25) < 0.05 && abs(px.g - 0.5) < 0.05 &&
			abs(px.b - 0.75) < 0.05 && abs(px.a - 1.0) < 0.05,
			"composited pixel matches cleared color (got %v)", px)
	}
	testing.expect(tst, canvas_record_count(&b, h) == 1, "one recording")
	testing.expect(tst, b.validation_enabled && b.validation_errors == 0, "no validation errors")
}

@(test)
test_canvas_dirty_only_recording :: proc(tst: ^testing.T) {
	b: Backend
	err := device_create(&b, context.allocator, false, true)
	if err == .No_Device || err == .No_Instance {
		testing.expect(tst, true, "no Vulkan ICD on this machine; skipped")
		return
	}
	testing.expect(tst, err == .None)
	defer backend_deinit(&b)
	scene_recreate(&b, 64, 48)

	u: Test_Canvas_User
	u.clear_color = {0.2, 0.4, 0.6, 1.0}
	h, cerr := canvas_register(&b, Canvas_Desc{
		produce = test_produce_clear,
		teardown = test_teardown,
		user = &u,
		w = 32, h = 32,
		format = .Rgba16_Float,
	})
	testing.expect(tst, cerr == .None)
	if cerr != .None { return }
	defer canvas_unregister(&b, h)

	cl: r.CmdList
	defer r.cmdlist_free(&cl)
	test_emit_image(&cl, h, 32, 32, {4, 4, 24, 24})

	check_pixel :: proc(tst: ^testing.T, b: ^Backend) {
		bytes, ok := readback_scene(b, context.allocator)
		testing.expect(tst, ok)
		if !ok { return }
		defer delete(bytes)
		px := img.read_half4(bytes, (16 * 64 + 16) * 8)
		testing.expectf(tst, abs(px.r - 0.2) < 0.05 && abs(px.g - 0.4) < 0.05 && abs(px.b - 0.6) < 0.05,
			"composited canvas intact (got %v)", px)
	}

	testing.expect(tst, render_frame(&b, &cl, nil) == .Ok)
	testing.expect(tst, canvas_record_count(&b, h) == 1, "frame 1 records")
	testing.expect(tst, u.produce_calls == 1)
	check_pixel(tst, &b)

	testing.expect(tst, render_frame(&b, &cl, nil) == .Ok)
	testing.expect(tst, canvas_record_count(&b, h) == 1, "clean frame does not re-record")
	testing.expect(tst, u.produce_calls == 1)
	check_pixel(tst, &b)

	canvas_invalidate(&b, h)
	testing.expect(tst, render_frame(&b, &cl, nil) == .Ok)
	testing.expect(tst, canvas_record_count(&b, h) == 2, "invalidated frame re-records")
	testing.expect(tst, u.produce_calls == 2)
	check_pixel(tst, &b)
	testing.expect(tst, b.validation_enabled && b.validation_errors == 0, "no validation errors")
}

@(test)
test_canvas_bucketed_resize_and_generation :: proc(tst: ^testing.T) {
	b: Backend
	err := device_create(&b, context.allocator, false, true)
	if err == .No_Device || err == .No_Instance {
		testing.expect(tst, true, "no Vulkan ICD on this machine; skipped")
		return
	}
	testing.expect(tst, err == .None)
	defer backend_deinit(&b)
	scene_recreate(&b, 128, 96)

	u: Test_Canvas_User
	u.clear_color = {0.1, 0.3, 0.5, 1.0}
	h, cerr := canvas_register(&b, Canvas_Desc{
		produce = test_produce_clear,
		teardown = test_teardown,
		user = &u,
		w = 32, h = 32,
		format = .Rgba16_Float,
	})
	testing.expect(tst, cerr == .None)
	if cerr != .None { return }
	defer canvas_unregister(&b, h)

	cl: r.CmdList
	defer r.cmdlist_free(&cl)
	test_emit_image(&cl, h, 32, 32, {4, 4, 100, 80})

	testing.expect(tst, render_frame(&b, &cl, nil) == .Ok)
	testing.expect(tst, canvas_generation(&b, h) == 1)
	testing.expect(tst, u.seen_generation == 1 && u.seen_extent == {32, 32}, "first produce sees 32x32 gen 1")
	testing.expect(tst, canvas_record_count(&b, h) == 1)

	// Same 64 px bucket: extent changes, allocation and generation do not.
	testing.expect(tst, canvas_resize(&b, h, 40, 48), "same-bucket resize reports change")
	testing.expect(tst, canvas_generation(&b, h) == 1, "same-bucket resize keeps generation")
	testing.expect(tst, render_frame(&b, &cl, nil) == .Ok)
	testing.expect(tst, canvas_generation(&b, h) == 1)
	testing.expect(tst, u.seen_generation == 1 && u.seen_extent == {40, 48}, "produce observes 40x48 gen 1")
	testing.expect(tst, canvas_record_count(&b, h) == 2)

	// Crossing a 64 px bucket: reallocation increments generation on the next frame.
	testing.expect(tst, canvas_resize(&b, h, 65, 48), "bucket-crossing resize reports change")
	testing.expect(tst, canvas_generation(&b, h) == 1, "generation bumps on allocation, not request")
	testing.expect(tst, render_frame(&b, &cl, nil) == .Ok)
	testing.expect(tst, canvas_generation(&b, h) == 2, "bucket crossing increments generation")
	testing.expect(tst, u.seen_generation == 2 && u.seen_extent == {65, 48}, "produce observes 65x48 gen 2")
	testing.expect(tst, canvas_record_count(&b, h) == 3)

	// Identical extent: no-op and stays clean.
	testing.expect(tst, !canvas_resize(&b, h, 65, 48), "unchanged extent is a no-op")
	testing.expect(tst, render_frame(&b, &cl, nil) == .Ok)
	testing.expect(tst, canvas_record_count(&b, h) == 3, "no-op resize does not dirty")
	testing.expect(tst, b.validation_enabled && b.validation_errors == 0, "no validation errors")
}

@(test)
test_canvas_depth_and_extra_attachments :: proc(tst: ^testing.T) {
	b: Backend
	err := device_create(&b, context.allocator, false, true)
	if err == .No_Device || err == .No_Instance {
		testing.expect(tst, true, "no Vulkan ICD on this machine; skipped")
		return
	}
	testing.expect(tst, err == .None)
	defer backend_deinit(&b)
	scene_recreate(&b, 64, 48)

	u: Test_Canvas_User
	u.clear_color = {0.1, 0.2, 0.3, 1.0}
	h, cerr := canvas_register(&b, Canvas_Desc{
		produce = test_produce_clear,
		teardown = test_teardown,
		user = &u,
		w = 32, h = 32,
		depth = true,
		extra_attachments = 2,
		format = .Rgba16_Float,
	})
	testing.expect(tst, cerr == .None)
	if cerr != .None { return }
	defer canvas_unregister(&b, h)

	cl: r.CmdList
	defer r.cmdlist_free(&cl)
	test_emit_image(&cl, h, 32, 32, {4, 4, 24, 24})
	testing.expect(tst, render_frame(&b, &cl, nil) == .Ok)
	testing.expect(tst, u.produce_calls == 1)
	testing.expect(tst, u.seen_depth_image != 0 && u.seen_depth_view != 0, "depth handles exposed")
	testing.expect(tst, u.seen_extra_count == 2, "two extra attachments exposed")
	testing.expect(tst, u.seen_extras_ok, "extra attachment views valid")
	testing.expect(tst, b.validation_enabled && b.validation_errors == 0, "no validation errors")
}

@(test)
test_canvas_teardown_order :: proc(tst: ^testing.T) {
	b: Backend
	err := device_create(&b, context.allocator, false, true)
	if err == .No_Device || err == .No_Instance {
		testing.expect(tst, true, "no Vulkan ICD on this machine; skipped")
		return
	}
	testing.expect(tst, err == .None)
	scene_recreate(&b, 64, 48)

	// A: canvas_unregister drains, calls teardown once while the device is alive.
	u1: Test_Canvas_User
	u1.device = b.device
	u1.queue = b.queue
	u1.device_wait_idle = b.disp.DeviceWaitIdle
	u1.device_stored = true
	h1, e1 := canvas_register(&b, Canvas_Desc{
		produce = test_produce_clear,
		teardown = test_teardown,
		user = &u1,
		w = 16, h = 16,
		format = .Rgba16_Float,
	})
	testing.expect(tst, e1 == .None)
	canvas_unregister(&b, h1)
	testing.expect(tst, u1.teardown_calls == 1, "unregister calls teardown once")
	testing.expect(tst, u1.teardown_ok, "device alive during teardown")
	canvas_unregister(&b, h1)
	testing.expect(tst, u1.teardown_calls == 1, "second unregister is a no-op")

	// A2: texture_unregister delegates for canvas handles.
	u2: Test_Canvas_User
	u2.device = b.device
	u2.queue = b.queue
	u2.device_wait_idle = b.disp.DeviceWaitIdle
	u2.device_stored = true
	h2, e2 := canvas_register(&b, Canvas_Desc{
		produce = test_produce_clear,
		teardown = test_teardown,
		user = &u2,
		w = 16, h = 16,
		format = .Rgba16_Float,
	})
	testing.expect(tst, e2 == .None)
	texture_unregister(&b, h2)
	testing.expect(tst, u2.teardown_calls == 1 && u2.teardown_ok, "texture_unregister delegates to canvas teardown")

	// B: backend_deinit tears down still-registered canvases before device destroy.
	u3: Test_Canvas_User
	u3.device = b.device
	u3.queue = b.queue
	u3.device_wait_idle = b.disp.DeviceWaitIdle
	u3.device_stored = true
	h3, e3 := canvas_register(&b, Canvas_Desc{
		produce = test_produce_clear,
		teardown = test_teardown,
		user = &u3,
		w = 16, h = 16,
		format = .Rgba16_Float,
	})
	testing.expect(tst, e3 == .None)
	_ = h3
	backend_deinit(&b)
	testing.expect(tst, u3.teardown_calls == 1, "backend_deinit invokes teardown for registered canvases")
	testing.expect(tst, u3.teardown_ok, "teardown ran while the device was alive")
	testing.expectf(tst, b.validation_errors == 0, "validation errors: %d", b.validation_errors)
}
