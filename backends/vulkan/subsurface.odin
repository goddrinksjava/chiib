package vk_backend

// Child swapchain target for composited subsurfaces (slice S2).
// INVARIANT: target_mutex serializes per-target state and is never held
// together with sub.geom_mutex while waiting fences / acquiring images /
// recording commands; queue_mutex / sub_queue_mutex guard only the brief
// QueueSubmit / QueuePresentKHR calls.

import "core:sync"
import vk "vendor:vulkan"
import plat "chiib:platform"

Subsurface_Target_Handle :: distinct i32
INVALID_SUBSURFACE_TARGET :: Subsurface_Target_Handle(-1)

// Subsurface_Frame is handed to the producer proc inside an active
// render pass targeting the acquired swapchain image (COLOR_ATTACHMENT
// layout); producers record clear/draw commands into cmd.
Subsurface_Frame :: struct {
	device: vk.Device,
	cmd:    vk.CommandBuffer,
	image:  vk.Image,
	view:   vk.ImageView,
	format: vk.Format,
	extent: vk.Extent2D,
}

Subsurface_Produce_Proc :: proc(frame: ^Subsurface_Frame, user: rawptr)

Subsurface_Target :: struct {
	alive:            bool,
	hooks:            plat.Subsurface_Sync_Hooks,
	native_surface:   plat.Native_Surface,
	surface:          vk.SurfaceKHR,
	swapchain:        vk.SwapchainKHR,
	swap_fmt:         vk.Format,
	swap_extent:      vk.Extent2D,
	swap_images:      [dynamic]vk.Image,
	swap_views:       [dynamic]vk.ImageView,
	swap_fbs:         [dynamic]vk.Framebuffer,
	render_pass:      vk.RenderPass,
	sem_image_avail:  [2]vk.Semaphore,
	sem_render_done:  [dynamic]vk.Semaphore,
	cmd_pools:        [2]vk.CommandPool,
	cmd_bufs:         [2]vk.CommandBuffer,
	fences:           [2]vk.Fence,
	slot:             int,
	present_mode:     vk.PresentModeKHR,
	target_mutex:     sync.Mutex,
	desired_w:        i32,
	desired_h:        i32,
	opaque:           bool,
	recreate_pending: bool,
}

SUB_ACQUIRE_TIMEOUT_NS :: u64(50_000_000)

@(private = "file")
sub_target_mapped :: proc(t: ^Subsurface_Target) -> bool {
	if t == nil { return false }
	if t.hooks.is_mapped == nil { return true }
	return t.hooks.is_mapped(t.hooks.user)
}

@(private = "file")
sub_target_lock_geom :: proc(t: ^Subsurface_Target) {
	if t != nil && t.hooks.lock_geom != nil { t.hooks.lock_geom(t.hooks.user) }
}

@(private = "file")
sub_target_unlock_geom :: proc(t: ^Subsurface_Target) {
	if t != nil && t.hooks.unlock_geom != nil { t.hooks.unlock_geom(t.hooks.user) }
}

@(private = "file")
subsurface_target_at :: proc(b: ^Backend, h: Subsurface_Target_Handle) -> ^Subsurface_Target {
	idx := int(h)
	if idx < 0 || idx >= len(b.sub_targets) { return nil }
	t := &b.sub_targets[idx]
	if !t.alive { return nil }
	return t
}

@(private = "file")
subsurface_queue_wait_idle :: proc(b: ^Backend) {
	sync.mutex_lock(&b.sub_queue_mutex)
	if b.sub_queue_shared { sync.mutex_lock(&b.queue_mutex) }
	_ = b.disp.QueueWaitIdle(b.sub_queue)
	if b.sub_queue_shared { sync.mutex_unlock(&b.queue_mutex) }
	sync.mutex_unlock(&b.sub_queue_mutex)
}

@(private = "file")
subsurface_target_destroy_swapchain :: proc(b: ^Backend, t: ^Subsurface_Target) {
	for fb in t.swap_fbs { if fb != 0 { b.disp.DestroyFramebuffer(b.device, fb, nil) } }
	clear(&t.swap_fbs)
	for v in t.swap_views { if v != 0 { b.disp.DestroyImageView(b.device, v, nil) } }
	clear(&t.swap_views)
	clear(&t.swap_images)
	for s in t.sem_render_done { if s != 0 { b.disp.DestroySemaphore(b.device, s, nil) } }
	clear(&t.sem_render_done)
	if t.render_pass != 0 { b.disp.DestroyRenderPass(b.device, t.render_pass, nil); t.render_pass = 0 }
	if t.swapchain != 0 { b.disp.DestroySwapchainKHR(b.device, t.swapchain, nil); t.swapchain = 0 }
	t.swap_extent = {0, 0}
}

@(private = "file")
subsurface_target_release :: proc(b: ^Backend, t: ^Subsurface_Target) {
	subsurface_target_destroy_swapchain(b, t)
	for slot in 0..<2 {
		if t.fences[slot] != 0 { b.disp.DestroyFence(b.device, t.fences[slot], nil); t.fences[slot] = 0 }
		if t.cmd_pools[slot] != 0 { b.disp.DestroyCommandPool(b.device, t.cmd_pools[slot], nil); t.cmd_pools[slot] = 0 }
		t.cmd_bufs[slot] = {}
		if t.sem_image_avail[slot] != 0 { b.disp.DestroySemaphore(b.device, t.sem_image_avail[slot], nil); t.sem_image_avail[slot] = 0 }
	}
	if t.surface != 0 {
		b.disp.DestroySurfaceKHR(b.instance, t.surface, nil)
		t.surface = 0
	}
}

@(private = "file")
subsurface_target_recreate_swapchain :: proc(b: ^Backend, t: ^Subsurface_Target, desired_w, desired_h: i32) -> bool {
	if t.surface == 0 || desired_w <= 0 || desired_h <= 0 { return false }
	// The caller holds target_mutex. Wait our in-flight submits and drain
	// the child queue before destroying the old swapchain (oldSwapchain=0).
	for slot in 0..<2 {
		if t.fences[slot] != 0 {
			_ = b.disp.WaitForFences(b.device, 1, &t.fences[slot], true, max(u64))
		}
	}
	subsurface_queue_wait_idle(b)
	subsurface_target_destroy_swapchain(b, t)

	fmts: [dynamic]vk.SurfaceFormatKHR
	defer delete(fmts)
	nf: u32 = 0
	if b.disp.GetPhysicalDeviceSurfaceFormatsKHR(b.physical, t.surface, &nf, nil) != .SUCCESS || nf == 0 { return false }
	resize(&fmts, int(nf))
	if b.disp.GetPhysicalDeviceSurfaceFormatsKHR(b.physical, t.surface, &nf, raw_data(fmts)) != .SUCCESS || nf == 0 { return false }
	chosen := fmts[0]
	for f in fmts {
		if f.format == .B8G8R8A8_UNORM || f.format == .R8G8B8A8_UNORM {
			chosen = f
			break
		}
	}
	caps: vk.SurfaceCapabilitiesKHR
	if b.disp.GetPhysicalDeviceSurfaceCapabilitiesKHR(b.physical, t.surface, &caps) != .SUCCESS { return false }
	w := desired_w
	h := desired_h
	if caps.currentExtent.width != 0xFFFFFFFF && caps.currentExtent.height != 0xFFFFFFFF {
		if caps.currentExtent.width > 0 && caps.currentExtent.height > 0 {
			w = i32(caps.currentExtent.width)
			h = i32(caps.currentExtent.height)
		}
	} else {
		if w < i32(caps.minImageExtent.width) { w = i32(caps.minImageExtent.width) }
		if h < i32(caps.minImageExtent.height) { h = i32(caps.minImageExtent.height) }
		if caps.maxImageExtent.width > 0 && w > i32(caps.maxImageExtent.width) { w = i32(caps.maxImageExtent.width) }
		if caps.maxImageExtent.height > 0 && h > i32(caps.maxImageExtent.height) { h = i32(caps.maxImageExtent.height) }
	}
	if w <= 0 || h <= 0 { return false }

	// Present mode: prefer MAILBOX, then IMMEDIATE, then FIFO.
	modes: [dynamic]vk.PresentModeKHR
	defer delete(modes)
	nm: u32 = 0
	_ = b.disp.GetPhysicalDeviceSurfacePresentModesKHR(b.physical, t.surface, &nm, nil)
	resize(&modes, int(nm))
	if nm > 0 { _ = b.disp.GetPhysicalDeviceSurfacePresentModesKHR(b.physical, t.surface, &nm, raw_data(modes)) }
	t.present_mode = .FIFO
	have_mailbox, have_immediate := false, false
	for m in modes {
		if m == .MAILBOX { have_mailbox = true }
		if m == .IMMEDIATE { have_immediate = true }
	}
	if have_mailbox { t.present_mode = .MAILBOX }
	else if have_immediate { t.present_mode = .IMMEDIATE }

	alpha := choose_composite_alpha(caps.supportedCompositeAlpha, !t.opaque)
	min_images := max(u32(2), caps.minImageCount)
	if caps.maxImageCount > 0 && min_images > caps.maxImageCount { min_images = caps.maxImageCount }

	ci := vk.SwapchainCreateInfoKHR{
		sType = .SWAPCHAIN_CREATE_INFO_KHR,
		surface = t.surface,
		minImageCount = min_images,
		imageFormat = chosen.format,
		imageColorSpace = chosen.colorSpace,
		imageExtent = {u32(w), u32(h)},
		imageArrayLayers = 1,
		imageUsage = {.COLOR_ATTACHMENT},
		imageSharingMode = .EXCLUSIVE,
		preTransform = clamp_surface_transform(caps.currentTransform),
		compositeAlpha = alpha,
		presentMode = t.present_mode,
		clipped = true,
		oldSwapchain = 0,
	}
	if b.disp.CreateSwapchainKHR(b.device, &ci, nil, &t.swapchain) != .SUCCESS || t.swapchain == 0 {
		t.swapchain = 0
		return false
	}
	t.swap_fmt = chosen.format
	t.swap_extent = {u32(w), u32(h)}
	ni: u32 = 0
	if b.disp.GetSwapchainImagesKHR(b.device, t.swapchain, &ni, nil) != .SUCCESS || ni == 0 { return false }
	resize(&t.swap_images, int(ni))
	if b.disp.GetSwapchainImagesKHR(b.device, t.swapchain, &ni, raw_data(t.swap_images)) != .SUCCESS { return false }

	t.render_pass = make_render_pass(b, chosen.format, .LOAD, .COLOR_ATTACHMENT_OPTIMAL, .COLOR_ATTACHMENT_OPTIMAL)
	if t.render_pass == 0 { return false }
	sei := vk.SemaphoreCreateInfo{sType = .SEMAPHORE_CREATE_INFO}
	for im in t.swap_images {
		sub := vk.ImageSubresourceRange{aspectMask = {.COLOR}, baseMipLevel = 0, levelCount = 1, baseArrayLayer = 0, layerCount = 1}
		vci := vk.ImageViewCreateInfo{sType = .IMAGE_VIEW_CREATE_INFO, image = im, viewType = .D2, format = chosen.format, subresourceRange = sub}
		v: vk.ImageView
		if b.disp.CreateImageView(b.device, &vci, nil, &v) != .SUCCESS { return false }
		append(&t.swap_views, v)
		fci := vk.FramebufferCreateInfo{
			sType = .FRAMEBUFFER_CREATE_INFO, renderPass = t.render_pass,
			attachmentCount = 1, pAttachments = &v, width = u32(w), height = u32(h), layers = 1,
		}
		fb: vk.Framebuffer
		if b.disp.CreateFramebuffer(b.device, &fci, nil, &fb) != .SUCCESS { return false }
		append(&t.swap_fbs, fb)
		sem: vk.Semaphore
		if b.disp.CreateSemaphore(b.device, &sei, nil, &sem) != .SUCCESS { return false }
		append(&t.sem_render_done, sem)
	}
	// Pitfall #6: reset the viewport source before the first present of a
	// new (possibly smaller) swapchain buffer (called under geom lock).
	if t.hooks.reset_viewport_source != nil {
		sub_target_lock_geom(t)
		t.hooks.reset_viewport_source(t.hooks.user, w, h)
		sub_target_unlock_geom(t)
	}
	return true
}

// subsurface_target_attach creates a Vulkan surface and child target for
// a platform native child surface. The caller owns the returned handle and
// must detach it before destroying the subsurface/parent window.
subsurface_target_attach :: proc(b: ^Backend, surf: plat.Native_Surface, hooks: plat.Subsurface_Sync_Hooks = {}, opaque := true) -> (Subsurface_Target_Handle, Error) {
	surface, serr := create_platform_surface(b, surf)
	if serr != .None { return INVALID_SUBSURFACE_TARGET, serr }
	t := Subsurface_Target{
		alive = true, hooks = hooks, native_surface = surf,
		surface = surface, opaque = opaque, present_mode = .FIFO,
	}
	t.swap_images.allocator = b.allocator
	t.swap_views.allocator = b.allocator
	t.swap_fbs.allocator = b.allocator
	t.sem_render_done.allocator = b.allocator
	sei := vk.SemaphoreCreateInfo{sType = .SEMAPHORE_CREATE_INFO}
	fi := vk.FenceCreateInfo{sType = .FENCE_CREATE_INFO, flags = {.SIGNALED}}
	cpci := vk.CommandPoolCreateInfo{sType = .COMMAND_POOL_CREATE_INFO, queueFamilyIndex = b.qfamily, flags = {.RESET_COMMAND_BUFFER}}
	ok := true
	for slot in 0..<2 {
		if b.disp.CreateSemaphore(b.device, &sei, nil, &t.sem_image_avail[slot]) != .SUCCESS { ok = false; break }
		if b.disp.CreateFence(b.device, &fi, nil, &t.fences[slot]) != .SUCCESS { ok = false; break }
		if b.disp.CreateCommandPool(b.device, &cpci, nil, &t.cmd_pools[slot]) != .SUCCESS { ok = false; break }
		cbi := vk.CommandBufferAllocateInfo{sType = .COMMAND_BUFFER_ALLOCATE_INFO, commandPool = t.cmd_pools[slot], level = .PRIMARY, commandBufferCount = 1}
		if b.disp.AllocateCommandBuffers(b.device, &cbi, &t.cmd_bufs[slot]) != .SUCCESS { ok = false; break }
	}
	if !ok {
		subsurface_target_release(b, &t)
		return INVALID_SUBSURFACE_TARGET, .Out_Of_Memory
	}
	append(&b.sub_targets, t)
	return Subsurface_Target_Handle(len(b.sub_targets) - 1), .None
}

// subsurface_target_set_desired records the producer swapchain extent
// (physical pixels) requested by the shell's latest placement.
subsurface_target_set_desired :: proc(b: ^Backend, h: Subsurface_Target_Handle, w, hh: i32) {
	t := subsurface_target_at(b, h)
	if t == nil { return }
	sync.atomic_store(&t.desired_w, w)
	sync.atomic_store(&t.desired_h, hh)
}

// subsurface_target_present acquires, records (via produce inside an
// active COLOR_ATTACHMENT render pass), submits and presents one child
// frame. Thread-safe; returns false when the subsurface is unmapped or
// no frame could be acquired.
subsurface_target_present :: proc(b: ^Backend, h: Subsurface_Target_Handle, produce: Subsurface_Produce_Proc, user: rawptr) -> bool {
	t := subsurface_target_at(b, h)
	if t == nil { return false }
	if !sub_target_mapped(t) { return false }
	sync.mutex_lock(&t.target_mutex)
	defer sync.mutex_unlock(&t.target_mutex)

	for _attempt in 0..<2 {
		if !sub_target_mapped(t) { return false }
		dw := sync.atomic_load(&t.desired_w)
		dh := sync.atomic_load(&t.desired_h)
		if dw <= 0 || dh <= 0 { return false }
		need := t.swapchain == 0 || t.recreate_pending ||
			i32(t.swap_extent.width) != dw || i32(t.swap_extent.height) != dh
		if need {
			if !subsurface_target_recreate_swapchain(b, t, dw, dh) { return false }
			t.recreate_pending = false
		}
		if !sub_target_mapped(t) { return false }
		slot := t.slot
		if t.fences[slot] != 0 {
			res := b.disp.WaitForFences(b.device, 1, &t.fences[slot], true, max(u64))
			if res != .SUCCESS { return false }
		}
		img_idx: u32 = 0
		acq := b.disp.AcquireNextImageKHR(b.device, t.swapchain, SUB_ACQUIRE_TIMEOUT_NS, t.sem_image_avail[slot], 0, &img_idx)
		if acq == .ERROR_OUT_OF_DATE_KHR {
			t.recreate_pending = true
			continue
		}
		if acq == .TIMEOUT || acq == .NOT_READY { return false }
		if acq == .SUBOPTIMAL_KHR { t.recreate_pending = true }
		if acq != .SUCCESS && acq != .SUBOPTIMAL_KHR { return false }
		if int(img_idx) >= len(t.swap_images) || int(img_idx) >= len(t.swap_fbs) || int(img_idx) >= len(t.sem_render_done) {
			return false
		}
		if b.disp.ResetFences(b.device, 1, &t.fences[slot]) != .SUCCESS { return false }
		if b.disp.ResetCommandPool(b.device, t.cmd_pools[slot], {}) != .SUCCESS { return false }
		cb := t.cmd_bufs[slot]
		bi := vk.CommandBufferBeginInfo{sType = .COMMAND_BUFFER_BEGIN_INFO, flags = {.ONE_TIME_SUBMIT}}
		if b.disp.BeginCommandBuffer(cb, &bi) != .SUCCESS { return false }
		img_barrier(b, cb, t.swap_images[img_idx], .UNDEFINED, .COLOR_ATTACHMENT_OPTIMAL, {.COLOR}, 1,
			{.TOP_OF_PIPE}, {.COLOR_ATTACHMENT_OUTPUT}, {}, {.COLOR_ATTACHMENT_WRITE})
		rpbi := vk.RenderPassBeginInfo{
			sType = .RENDER_PASS_BEGIN_INFO,
			renderPass = t.render_pass,
			framebuffer = t.swap_fbs[img_idx],
			renderArea = {extent = t.swap_extent},
		}
		b.disp.CmdBeginRenderPass(cb, &rpbi, .INLINE)
		frame := Subsurface_Frame{
			device = b.device, cmd = cb, image = t.swap_images[img_idx],
			view = t.swap_views[img_idx], format = t.swap_fmt, extent = t.swap_extent,
		}
		if produce != nil { produce(&frame, user) }
		b.disp.CmdEndRenderPass(cb)
		img_barrier(b, cb, t.swap_images[img_idx], .COLOR_ATTACHMENT_OPTIMAL, .PRESENT_SRC_KHR, {.COLOR}, 1,
			{.COLOR_ATTACHMENT_OUTPUT}, {.BOTTOM_OF_PIPE}, {.COLOR_ATTACHMENT_WRITE}, {})
		if b.disp.EndCommandBuffer(cb) != .SUCCESS { return false }

		wait_stage := vk.PipelineStageFlags{.COLOR_ATTACHMENT_OUTPUT}
		si := vk.SubmitInfo{
			sType = .SUBMIT_INFO,
			waitSemaphoreCount = 1, pWaitSemaphores = &t.sem_image_avail[slot],
			pWaitDstStageMask = &wait_stage,
			commandBufferCount = 1, pCommandBuffers = &cb,
			signalSemaphoreCount = 1, pSignalSemaphores = &t.sem_render_done[img_idx],
		}
		sync.mutex_lock(&b.sub_queue_mutex)
		if b.sub_queue_shared { sync.mutex_lock(&b.queue_mutex) }
		sub_res := b.disp.QueueSubmit(b.sub_queue, 1, &si, t.fences[slot])
		if b.sub_queue_shared { sync.mutex_unlock(&b.queue_mutex) }
		sync.mutex_unlock(&b.sub_queue_mutex)
		if sub_res != .SUCCESS { return false }

		pres := vk.PresentInfoKHR{
			sType = .PRESENT_INFO_KHR,
			waitSemaphoreCount = 1, pWaitSemaphores = &t.sem_render_done[img_idx],
			swapchainCount = 1, pSwapchains = &t.swapchain, pImageIndices = &img_idx,
		}
		pres_res: vk.Result = .SUCCESS
		sub_target_lock_geom(t)
		sync.mutex_lock(&b.sub_queue_mutex)
		if b.sub_queue_shared { sync.mutex_lock(&b.queue_mutex) }
		pres_res = b.disp.QueuePresentKHR(b.sub_queue, &pres)
		if b.sub_queue_shared { sync.mutex_unlock(&b.queue_mutex) }
		sync.mutex_unlock(&b.sub_queue_mutex)
		sub_target_unlock_geom(t)
		if pres_res == .ERROR_OUT_OF_DATE_KHR || pres_res == .SUBOPTIMAL_KHR {
			t.recreate_pending = true
		}
		if pres_res != .SUCCESS && pres_res != .SUBOPTIMAL_KHR && pres_res != .ERROR_OUT_OF_DATE_KHR {
			return false
		}
		if t.hooks.on_present_committed != nil { t.hooks.on_present_committed(t.hooks.user) }
		t.slot = (slot + 1) % 2
		return true
	}
	return false
}

// subsurface_target_detach waits the target's in-flight fences under
// target_mutex, drains the child queue, and destroys swapchain, views,
// semaphores, command pools and Vulkan surface. Must run before
// pl.subsurface_destroy and parent target_detach/window_destroy.
subsurface_target_detach :: proc(b: ^Backend, h: Subsurface_Target_Handle) {
	idx := int(h)
	if idx < 0 || idx >= len(b.sub_targets) { return }
	t := &b.sub_targets[idx]
	if !t.alive { return }
	sync.mutex_lock(&t.target_mutex)
	for slot in 0..<2 {
		if t.fences[slot] != 0 {
			_ = b.disp.WaitForFences(b.device, 1, &t.fences[slot], true, max(u64))
		}
	}
	subsurface_queue_wait_idle(b)
	subsurface_target_release(b, t)
	t.alive = false
	sync.mutex_unlock(&t.target_mutex)
}
