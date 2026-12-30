package vk_backend

// Vulkan platform surfaces, swapchain targets, pre-rotation geometry,
// and per-window scene attachment lifecycle.

import "core:c"
import "core:log"
import vk "vendor:vulkan"
import plat "chiib:platform"
import r "chiib:render"

// --- surface / swapchain / scene ---------------------------------------------

target_at :: proc(b: ^Backend, th: Target_Handle) -> ^Swapchain_Target {
	idx := int(th)
	if idx < 0 || idx >= len(b.targets) { return nil }
	t := &b.targets[idx]
	if !t.alive { return nil }
	return t
}

// target_ready reports whether the target has a live swapchain.
target_ready :: proc(b: ^Backend, th: Target_Handle) -> bool {
	t := target_at(b, th)
	return t != nil && t.swapchain != 0
}

// target_is_transparent reports whether the target's swapchain was
// created with PRE_MULTIPLIED composite alpha.
target_is_transparent :: proc(b: ^Backend, th: Target_Handle) -> bool {
	t := target_at(b, th)
	return t != nil && t.transparent
}

// target_supports_premultiplied queries the surface capabilities for
// PRE_MULTIPLIED composite alpha regardless of the currently selected
// swapchain composite mode (underlay capability is a surface property).
target_supports_premultiplied :: proc(b: ^Backend, th: Target_Handle) -> bool {
	t := target_at(b, th)
	if t == nil || t.surface == 0 { return false }
	caps: vk.SurfaceCapabilitiesKHR
	if b.disp.GetPhysicalDeviceSurfaceCapabilitiesKHR(b.physical, t.surface, &caps) != .SUCCESS { return false }
	return .PRE_MULTIPLIED in caps.supportedCompositeAlpha
}

// target_logical_size returns the UI dimensions of a target in the current
// display orientation. Under Android pre-rotation this matches the display
// extent even when the identity swapchain extent is transposed (90/270).
target_logical_size :: proc(b: ^Backend, th: Target_Handle) -> (w, h: i32) {
	t := target_at(b, th)
	if t == nil { return 0, 0 }
	return t.logical_w, t.logical_h
}

// composite_alpha_is_transparent reports whether a chosen composite-alpha
// mode yields premultiplied-alpha compositing. Android's Vulkan WSI usually
// advertises only INHERIT; on a translucent ANativeWindow (RGBA_8888)
// INHERIT honors the buffer's per-pixel alpha as premultiplied.
composite_alpha_is_transparent :: proc(alpha: vk.CompositeAlphaFlagsKHR, prefer_transparent: bool, inherit_honors_alpha: bool) -> bool {
	if .PRE_MULTIPLIED in alpha { return true }
	return inherit_honors_alpha && prefer_transparent && .INHERIT in alpha
}

// choose_composite_alpha selects a supported composite-alpha mode. A
// transparent/underlay preference tries PRE_MULTIPLIED, POST_MULTIPLIED,
// INHERIT, then OPAQUE; an opaque request prefers OPAQUE first.
choose_composite_alpha :: proc(supported: vk.CompositeAlphaFlagsKHR, transparent: bool) -> vk.CompositeAlphaFlagsKHR {
	pref_trans := [4]vk.CompositeAlphaFlagKHR{.PRE_MULTIPLIED, .POST_MULTIPLIED, .INHERIT, .OPAQUE}
	pref_opaque := [4]vk.CompositeAlphaFlagKHR{.OPAQUE, .INHERIT, .PRE_MULTIPLIED, .POST_MULTIPLIED}
	order := transparent ? pref_trans : pref_opaque
	for m in order {
		if m in supported { return {m} }
	}
	return {.OPAQUE}
}

// clamp_surface_transform maps a surface transform bit-set to one of the
// four rotation modes; mirror or unsupported combinations fall back to identity.
// choose_present_mode picks the swapchain present mode from the
// configured preference and the surface's advertised modes.
// .Fifo always selects .FIFO (guaranteed by Vulkan spec); .Mailbox
// selects .MAILBOX when advertised and falls back to .FIFO; .Immediate
// selects .IMMEDIATE -> .MAILBOX -> .FIFO.
choose_present_mode :: proc(pref: Present_Mode_Preference, available: []vk.PresentModeKHR) -> vk.PresentModeKHR {
	switch pref {
	case .Immediate:
		for m in available {
			if m == .IMMEDIATE { return .IMMEDIATE }
		}
		for m in available {
			if m == .MAILBOX { return .MAILBOX }
		}
	case .Mailbox:
		for m in available {
			if m == .MAILBOX { return .MAILBOX }
		}
	case .Fifo:
	}
	return .FIFO
}

// choose_scene_format resolves Scene_Format into the Vulkan offscreen
// scene format: .Auto selects R8G8B8A8_SRGB (4 B/px) for windowed
// targets and R16G16B16A16_SFLOAT (8 B/px) for headless targets.
choose_scene_format :: proc(pref: Scene_Format, for_surface: bool) -> vk.Format {
	switch pref {
	case .Rgba8_Srgb:   return .R8G8B8A8_SRGB
	case .Rgba16_Float: return .R16G16B16A16_SFLOAT
	case .Auto:
		return for_surface ? .R8G8B8A8_SRGB : .R16G16B16A16_SFLOAT
	}
	return .R16G16B16A16_SFLOAT
}

scene_format_bytes_per_pixel :: proc(fmt: vk.Format) -> int {
	if fmt == .R8G8B8A8_SRGB { return 4 }
	return 8
}

clamp_surface_transform :: proc(xform: vk.SurfaceTransformFlagsKHR) -> vk.SurfaceTransformFlagsKHR {
	if .ROTATE_90 in xform { return {.ROTATE_90} }
	if .ROTATE_180 in xform { return {.ROTATE_180} }
	if .ROTATE_270 in xform { return {.ROTATE_270} }
	return {.IDENTITY}
}

// pre_rot_index converts a clamped surface transform into the composite
// push-constant rotation index (90/180/270 clockwise -> 1/2/3).
pre_rot_index :: proc(xform: vk.SurfaceTransformFlagsKHR) -> u32 {
	if .ROTATE_90 in xform { return 1 }
	if .ROTATE_180 in xform { return 2 }
	if .ROTATE_270 in xform { return 3 }
	return 0
}

// swap_extent_for_rotation returns the identity (natural) orientation
// swapchain extent: 90/270-degree pre-rotated swapchains keep images in
// identity orientation while the UI renders in the current display extent.
swap_extent_for_rotation :: proc(w, h: i32, xform: vk.SurfaceTransformFlagsKHR) -> (iw, ih: i32) {
	if .ROTATE_90 in xform || .ROTATE_270 in xform { return h, w }
	return w, h
}

// pre_rotate_rect maps a logical-orientation dirty rect [x, y, w, h]
// into physical swapchain coordinates matching comp.frag's pre_rot
// UV mapping, clamped to the swapchain's identity-orientation extent.
pre_rotate_rect :: proc(
	dr: r.Dirty_Rect,
	logical_w, logical_h: i32,
	pre_transform: vk.SurfaceTransformFlagsKHR,
) -> vk.Rect2D {
	x0 := clamp(dr.x, 0, logical_w)
	y0 := clamp(dr.y, 0, logical_h)
	x1 := clamp(dr.x + dr.w, x0, logical_w)
	y1 := clamp(dr.y + dr.h, y0, logical_h)
	rw := x1 - x0
	rh := y1 - y0
	if rw <= 0 || rh <= 0 {
		return {}
	}
	if .ROTATE_90 in pre_transform {
		// comp.frag: uv = (fuv.y, 1 - fuv.x) => fx = logical_h - ly, fy = lx
		return vk.Rect2D{
			offset = {logical_h - y1, x0},
			extent = {u32(rh), u32(rw)},
		}
	}
	if .ROTATE_180 in pre_transform {
		// comp.frag: uv = (1 - fuv.x, 1 - fuv.y)
		return vk.Rect2D{
			offset = {logical_w - x1, logical_h - y1},
			extent = {u32(rw), u32(rh)},
		}
	}
	if .ROTATE_270 in pre_transform {
		// comp.frag: uv = (1 - fuv.y, fuv.x) => fx = ly, fy = logical_w - lx
		return vk.Rect2D{
			offset = {y0, logical_w - x1},
			extent = {u32(rh), u32(rw)},
		}
	}
	return vk.Rect2D{
		offset = {x0, y0},
		extent = {u32(rw), u32(rh)},
	}
}

// Swapchain_Geometry is the pure extent/transform derivation for one
// swapchain recreation (testable without a Vulkan surface).
Swapchain_Geometry :: struct {
	logical_w, logical_h: i32, // current display/UI orientation extent
	swap_w, swap_h:       i32, // identity-orientation swapchain extent
	pre_transform:        vk.SurfaceTransformFlagsKHR,
	pre_rot:              u32, // composite UV rotation index
}

// derive_swapchain_geometry maps the surface's current display extent and
// transform to the Android pre-rotation contract: UI stays in current
// display orientation, swapchain images stay in identity orientation, and
// preTransform matches currentTransform. The swap extent is clamped to the
// surface's allowed min/max image extents.
derive_swapchain_geometry :: proc(
	current_extent, min_extent, max_extent: vk.Extent2D,
	current_transform: vk.SurfaceTransformFlagsKHR,
) -> Swapchain_Geometry {
	g := Swapchain_Geometry{
		logical_w = i32(current_extent.width),
		logical_h = i32(current_extent.height),
		pre_transform = clamp_surface_transform(current_transform),
	}
	g.pre_rot = pre_rot_index(g.pre_transform)
	g.swap_w, g.swap_h = swap_extent_for_rotation(g.logical_w, g.logical_h, g.pre_transform)
	if g.swap_w < i32(min_extent.width) { g.swap_w = i32(min_extent.width) }
	if g.swap_h < i32(min_extent.height) { g.swap_h = i32(min_extent.height) }
	if max_extent.width > 0 && g.swap_w > i32(max_extent.width) { g.swap_w = i32(max_extent.width) }
	if max_extent.height > 0 && g.swap_h > i32(max_extent.height) { g.swap_h = i32(max_extent.height) }
	return g
}

// target_set_opaque_clear selects the layer-0 scene clear color for a
// target: true clears to opaque black on .Opaque windows, false clears
// to transparent. Takes effect on the next frame; no swapchain change.
target_set_opaque_clear :: proc(b: ^Backend, th: Target_Handle, opaque_clear: bool) {
	t := target_at(b, th)
	if t != nil { t.opaque_clear = opaque_clear }
}

// target_attach binds a Vulkan surface and per-slot semaphores to a
// window and selects it as the legacy single-window default when none
// is set. Swapchain creation is deferred to the first target_recreate
// (gated by target_ready once the window receives its initial configure).
// The caller owns the returned handle and must target_detach it before
// the OS window is destroyed.
// create_platform_surface creates a VkSurfaceKHR from a platform-neutral
// native surface handle and verifies queue-family present support.
create_platform_surface :: proc(b: ^Backend, surf: plat.Native_Surface) -> (vk.SurfaceKHR, Error) {
	if b == nil || b.instance == nil || b.device == nil || surf.surface == nil {
		return 0, .No_Surface
	}
	surface: vk.SurfaceKHR
	res: vk.Result = .ERROR_INITIALIZATION_FAILED
	switch surf.backend {
	case .Wayland:
		if surf.display == nil || b.disp.CreateWaylandSurfaceKHR == nil { return 0, .No_Surface }
		ci := vk.WaylandSurfaceCreateInfoKHR{
			sType = .WAYLAND_SURFACE_CREATE_INFO_KHR,
			display = transmute(^vk.wl_display)surf.display,
			surface = transmute(^vk.wl_surface)surf.surface,
		}
		res = b.disp.CreateWaylandSurfaceKHR(b.instance, &ci, nil, &surface)
	case .Android:
		if b.disp.CreateAndroidSurfaceKHR == nil { return 0, .No_Surface }
		ci := vk.AndroidSurfaceCreateInfoKHR{
			sType = .ANDROID_SURFACE_CREATE_INFO_KHR,
			window = transmute(^vk.ANativeWindow)surf.surface,
		}
		res = b.disp.CreateAndroidSurfaceKHR(b.instance, &ci, nil, &surface)
	case .None, .Win32:
		return 0, .No_Surface
	}
	if res != .SUCCESS { return 0, .No_Surface }
	supported: b32
	if b.disp.GetPhysicalDeviceSurfaceSupportKHR(b.physical, b.qfamily, surface, &supported) != .SUCCESS || !supported {
		b.disp.DestroySurfaceKHR(b.instance, surface, nil)
		return 0, .No_Surface
	}
	return surface, .None
}

target_attach :: proc(b: ^Backend, surf: plat.Native_Surface, transparent := false) -> (Target_Handle, Error) {
	surface, serr := create_platform_surface(b, surf)
	if serr != .None { return INVALID_TARGET, serr }
	target := Swapchain_Target{alive = true, surface = surface, last_slot = -1, prefer_transparent = transparent}
	target.swap_views.allocator = b.allocator
	target.swap_images.allocator = b.allocator
	target.swap_fbs.allocator = b.allocator
	target.sem_render_done.allocator = b.allocator
	sei := vk.SemaphoreCreateInfo{sType = .SEMAPHORE_CREATE_INFO}
	ok := true
	for slot in 0..<MAX_IN_FLIGHT {
		if b.disp.CreateSemaphore(b.device, &sei, nil, &target.sem_image_avail[slot]) != .SUCCESS { ok = false }
	}
	if ok {
		cs, cp, cerr := alloc_desc_set(b, b.comp_layout)
		if cerr != .None {
			ok = false
		} else {
			target.comp_set = cs
			target.comp_pool = cp
			smp := sampler_variant(b, .Clamp_To_Edge, false)
			desc_write_image(b, target.comp_set, 0, .COMBINED_IMAGE_SAMPLER, b.dummy_img.view, smp, .SHADER_READ_ONLY_OPTIMAL)
		}
	}
	if !ok {
		for slot in 0..<MAX_IN_FLIGHT {
			if target.sem_image_avail[slot] != 0 { b.disp.DestroySemaphore(b.device, target.sem_image_avail[slot], nil) }
		}
		if target.comp_set != 0 && target.comp_pool != 0 {
			s := target.comp_set
			b.disp.FreeDescriptorSets(b.device, target.comp_pool, 1, &s)
		}
		b.disp.DestroySurfaceKHR(b.instance, surface, nil)
		return INVALID_TARGET, .No_Surface
	}
	append(&b.targets, target)
	th := Target_Handle(len(b.targets) - 1)
	if b.default_target == INVALID_TARGET { b.default_target = th }
	return th, .None
}

window_attach :: proc(b: ^Backend, surf: plat.Native_Surface, transparent := false) -> Error {
	th, err := target_attach(b, surf, transparent)
	if err != .None { return err }
	b.default_target = th
	return .None
}

// target_recreate rebuilds the target's swapchain at (w_in, h_in), selecting
// physical extent/preTransform from surface capabilities, deriving logical
// upright dimensions, choosing a supported composite-alpha mode, and
// destroying the old swapchain before creating the new one.
target_recreate :: proc(b: ^Backend, th: Target_Handle, w_in, h_in: i32, transparent := false) -> Error {
	t := target_at(b, th)
	if t == nil || t.surface == 0 { return .Swapchain_Failed }
	w := w_in
	h := h_in
	if w <= 0 || h <= 0 { return .Swapchain_Failed }
	b.disp.DeviceWaitIdle(b.device)

	// formats: prefer UNORM (composite does the one transfer itself)
	fmts := [dynamic]vk.SurfaceFormatKHR{}
	defer delete(fmts)
	nf: u32 = 0
	b.disp.GetPhysicalDeviceSurfaceFormatsKHR(b.physical, t.surface, &nf, nil)
	if nf == 0 { return .Swapchain_Failed }
	resize(&fmts, int(nf))
	b.disp.GetPhysicalDeviceSurfaceFormatsKHR(b.physical, t.surface, &nf, raw_data(fmts))
	if nf == 0 { return .Swapchain_Failed }
	chosen := fmts[0]
	t.swap_is_srgb_fmt = false
	for f in fmts {
		if f.format == .B8G8R8A8_UNORM || f.format == .R8G8B8A8_UNORM {
			chosen = f
			break
		}
	}
	for f in fmts {
		if (f.format == .B8G8R8A8_SRGB || f.format == .R8G8B8A8_SRGB) && chosen.format != .B8G8R8A8_UNORM && chosen.format != .R8G8B8A8_UNORM {
			chosen = f
			t.swap_is_srgb_fmt = true
		}
	}
	t.swap_fmt = chosen.format
	caps: vk.SurfaceCapabilitiesKHR
	if b.disp.GetPhysicalDeviceSurfaceCapabilitiesKHR(b.physical, t.surface, &caps) != .SUCCESS {
		return .Swapchain_Failed
	}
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
	if w <= 0 || h <= 0 { return .Swapchain_Failed }
	min_images := max(u32(2), caps.minImageCount)
	if caps.maxImageCount > 0 && min_images > caps.maxImageCount { min_images = caps.maxImageCount }

	// Android pre-rotation: UI layout stays in the current display extent
	// (w x h), while swapchain images stay in the natural/identity extent
	// (swapped on 90/270). The composite rotates the scene clockwise into
	// those identity images and preTransform tells the compositor not to
	// rotate them again.
	geom := derive_swapchain_geometry(
		vk.Extent2D{u32(w), u32(h)}, caps.minImageExtent, caps.maxImageExtent, caps.currentTransform)
	if geom.swap_w <= 0 || geom.swap_h <= 0 { return .Swapchain_Failed }
	t.pre_transform = geom.pre_transform
	t.logical_w = geom.logical_w
	t.logical_h = geom.logical_h
	swap_w, swap_h := geom.swap_w, geom.swap_h
	prefer_transparent := transparent || t.prefer_transparent
	t.prefer_transparent = prefer_transparent
	alpha := choose_composite_alpha(caps.supportedCompositeAlpha, prefer_transparent)
	t.composite_alpha = alpha
	// Android Vulkan WSI commonly advertises only INHERIT; with a
	// translucent ANativeWindow (RGBA_8888) that inherits the window's
	// premultiplied alpha, so .Underlay hole-punching works. An opaque
	// window still reports false honestly.
	inherit_honors_alpha := false
	when ODIN_PLATFORM_SUBTARGET == .Android {
		inherit_honors_alpha = true
	}
	t.transparent = composite_alpha_is_transparent(alpha, prefer_transparent, inherit_honors_alpha)

	// present mode selection (default FIFO everywhere; MAILBOX opt-in)
	modes := [dynamic]vk.PresentModeKHR{}
	defer delete(modes)
	nm: u32 = 0
	b.disp.GetPhysicalDeviceSurfacePresentModesKHR(b.physical, t.surface, &nm, nil)
	resize(&modes, int(nm))
	b.disp.GetPhysicalDeviceSurfacePresentModesKHR(b.physical, t.surface, &nm, raw_data(modes))
	t.present_mode = choose_present_mode(b.present_mode, modes[:])

	ci := vk.SwapchainCreateInfoKHR{
		sType = .SWAPCHAIN_CREATE_INFO_KHR,
		surface = t.surface,
		minImageCount = min_images,
		imageFormat = chosen.format,
		imageColorSpace = chosen.colorSpace,
		imageExtent = {u32(swap_w), u32(swap_h)},
		imageArrayLayers = 1,
		imageUsage = {.COLOR_ATTACHMENT},
		imageSharingMode = .EXCLUSIVE,
		preTransform = t.pre_transform,
		compositeAlpha = t.composite_alpha,
		presentMode = t.present_mode,
		clipped = true,
		oldSwapchain = 0,
	}
	// Destroy the old swapchain BEFORE creating the new one: Mesa's
	// WSI creates a wp_fifo_v1 object per live swapchain on the
	// wl_surface, and a second one is a fatal protocol error
	// (probe-verified: "second fifo surface" kills the surface).
	// We are between presents (DeviceWaitIdle above), so the brief
	// no-presentable-image gap is unobservable.
	if t.swapchain != 0 {
		for fb in t.swap_fbs { b.disp.DestroyFramebuffer(b.device, fb, nil) }
		clear(&t.swap_fbs)
		for v in t.swap_views { b.disp.DestroyImageView(b.device, v, nil) }
		clear(&t.swap_views)
		clear(&t.swap_images)
		b.disp.DestroySwapchainKHR(b.device, t.swapchain, nil)
		t.swapchain = 0
	}
	if b.disp.CreateSwapchainKHR(b.device, &ci, nil, &t.swapchain) != .SUCCESS {
		t.swapchain = 0
		return .Swapchain_Failed
	}
	t.swap_extent = {u32(swap_w), u32(swap_h)}

	// (re)create views
	for v in t.swap_views { b.disp.DestroyImageView(b.device, v, nil) }
	clear(&t.swap_views)
	clear(&t.swap_images)
	ni: u32 = 0
	b.disp.GetSwapchainImagesKHR(b.device, t.swapchain, &ni, nil)
	resize(&t.swap_images, int(ni))
	b.disp.GetSwapchainImagesKHR(b.device, t.swapchain, &ni, raw_data(t.swap_images))
	for im in t.swap_images {
		sub := vk.ImageSubresourceRange{aspectMask = {.COLOR}, baseMipLevel = 0, levelCount = 1, baseArrayLayer = 0, layerCount = 1}
		vci := vk.ImageViewCreateInfo{sType = .IMAGE_VIEW_CREATE_INFO, image = im, viewType = .D2, format = chosen.format, subresourceRange = sub}
		v: vk.ImageView
		b.disp.CreateImageView(b.device, &vci, nil, &v)
		append(&t.swap_views, v)
	}

	// composite passes for this target's swapchain format (recreated with it)
	old_comp_pass := t.comp_pass
	old_comp_pass_partial := t.comp_pass_partial
	if t.comp_pass != 0 { b.disp.DestroyRenderPass(b.device, t.comp_pass, nil); t.comp_pass = 0 }
	if t.comp_pass_partial != 0 { b.disp.DestroyRenderPass(b.device, t.comp_pass_partial, nil); t.comp_pass_partial = 0 }
	t.comp_pass = make_render_pass(b, chosen.format, .DONT_CARE, .UNDEFINED, .PRESENT_SRC_KHR)
	t.comp_pass_partial = make_render_pass(b, chosen.format, .DONT_CARE, .PRESENT_SRC_KHR, .PRESENT_SRC_KHR)
	if t.comp_pass == 0 || t.comp_pass_partial == 0 { return .Swapchain_Failed }
	// invalidate composite pipelines tied to the old render passes/format
	{
		i := 0
		for i < len(b.pipes) {
			p := &b.pipes[i]
			if (old_comp_pass != 0 && p.key.rp == old_comp_pass) ||
				(old_comp_pass_partial != 0 && p.key.rp == old_comp_pass_partial) ||
				(p.key.rp == 0 && p.key.tag >= 200) {
				b.disp.DestroyPipeline(b.device, p.pipe, nil)
				ordered_remove(&b.pipes, i)
			} else {
				i += 1
			}
		}
	}
	for fb in t.swap_fbs { b.disp.DestroyFramebuffer(b.device, fb, nil) }
	clear(&t.swap_fbs)
	for vi in 0..<len(t.swap_views) {
		fci := vk.FramebufferCreateInfo{
			sType = .FRAMEBUFFER_CREATE_INFO,
			renderPass = t.comp_pass,
			attachmentCount = 1,
			pAttachments = &t.swap_views[vi],
			width = u32(swap_w), height = u32(swap_h), layers = 1,
		}
		fb: vk.Framebuffer
		b.disp.CreateFramebuffer(b.device, &fci, nil, &fb)
		append(&t.swap_fbs, fb)
	}
	// Per-swapchain-image render-done semaphores (VUID-vkQueueSubmit-pSignalSemaphores-00067).
	for s in t.sem_render_done { if s != 0 { b.disp.DestroySemaphore(b.device, s, nil) } }
	clear(&t.sem_render_done)
	sei := vk.SemaphoreCreateInfo{sType = .SEMAPHORE_CREATE_INFO}
	for _ in 0..<len(t.swap_images) {
		sem: vk.Semaphore
		if b.disp.CreateSemaphore(b.device, &sei, nil, &sem) != .SUCCESS { return .Out_Of_Memory }
		append(&t.sem_render_done, sem)
	}
	resize(&t.swap_last_seq, len(t.swap_images))
	for i in 0 ..< len(t.swap_last_seq) {
		t.swap_last_seq[i] = 0
	}
	r.dirty_grid_invalidate(&t.dirty)

	// Per-target offscreen scene target in upright logical dimensions
	// (does not clobber other windows).
	target_scene_recreate(b, t, t.logical_w, t.logical_h)
	// Also keep shared scratch (snapshot/blur_tmp) at least as large as this target.
	scene_recreate(b, max(b.scene_w, t.logical_w), max(b.scene_h, t.logical_h))
	b.desc_dirty = true
	return .None
}

swapchain_recreate :: proc(b: ^Backend, w_in, h_in: i32) -> Error {
	transparent := false
	if t := target_at(b, b.default_target); t != nil { transparent = t.prefer_transparent }
	return target_recreate(b, b.default_target, w_in, h_in, transparent)
}

// target_detach releases a target's GPU resources (waits idle first)
// and leaves the handle permanently dead. Must run before the owning
// OS window is destroyed (teardown order).
target_detach :: proc(b: ^Backend, th: Target_Handle) {
	idx := int(th)
	if idx < 0 || idx >= len(b.targets) { return }
	t := &b.targets[idx]
	if !t.alive { return }
	if b.device != nil { b.disp.DeviceWaitIdle(b.device) }
	if t.comp_pass != 0 || t.comp_pass_partial != 0 {
		i := 0
		for i < len(b.pipes) {
			if (t.comp_pass != 0 && b.pipes[i].key.rp == t.comp_pass) ||
				(t.comp_pass_partial != 0 && b.pipes[i].key.rp == t.comp_pass_partial) {
				b.disp.DestroyPipeline(b.device, b.pipes[i].pipe, nil)
				ordered_remove(&b.pipes, i)
			} else {
				i += 1
			}
		}
		if t.comp_pass != 0 {
			b.disp.DestroyRenderPass(b.device, t.comp_pass, nil)
			t.comp_pass = 0
		}
		if t.comp_pass_partial != 0 {
			b.disp.DestroyRenderPass(b.device, t.comp_pass_partial, nil)
			t.comp_pass_partial = 0
		}
	}
	if b.device != nil {
		for fb in t.swap_fbs { b.disp.DestroyFramebuffer(b.device, fb, nil) }
		for v in t.swap_views { b.disp.DestroyImageView(b.device, v, nil) }
		if t.swapchain != 0 { b.disp.DestroySwapchainKHR(b.device, t.swapchain, nil) }
		for slot in 0..<MAX_IN_FLIGHT {
			if t.sem_image_avail[slot] != 0 { b.disp.DestroySemaphore(b.device, t.sem_image_avail[slot], nil) }
		}
		for s in t.sem_render_done { if s != 0 { b.disp.DestroySemaphore(b.device, s, nil) } }
		if t.scene_fb != 0 { b.disp.DestroyFramebuffer(b.device, t.scene_fb, nil) }
		image_free(b, &t.scene)
		if t.comp_set != 0 && t.comp_pool != 0 {
			cs := t.comp_set
			b.disp.FreeDescriptorSets(b.device, t.comp_pool, 1, &cs)
		}
	}
	if t.surface != 0 { b.disp.DestroySurfaceKHR(b.instance, t.surface, nil) }
	delete(t.swap_fbs)
	delete(t.swap_views)
	delete(t.swap_images)
	delete(t.sem_render_done)
	delete(t.swap_last_seq)
	r.dirty_grid_deinit(&t.dirty)
	t^ = {}
	if b.default_target == th { b.default_target = INVALID_TARGET }
}

// target_scene_recreate rebuilds one Swapchain_Target's own linear scene image
// and framebuffer without affecting other windows' targets.
target_scene_recreate :: proc(b: ^Backend, t: ^Swapchain_Target, w, h: i32) {
	if t == nil || w <= 0 || h <= 0 { return }
	if t.scene_w == w && t.scene_h == h && t.scene.img != 0 && t.scene_fb != 0 { return }
	if t.scene_fb != 0 { b.disp.DestroyFramebuffer(b.device, t.scene_fb, nil); t.scene_fb = 0 }
	image_free(b, &t.scene)
	im, err := tex_image_create(b, w, h, b.scene_fmt, {.COLOR_ATTACHMENT, .SAMPLED, .TRANSFER_SRC}, 1)
	if err != .None { b.errors += 1; return }
	im.view = image_view(b, &im, {.COLOR}, 1)
	t.scene = im
	t.scene_w = w
	t.scene_h = h
	t.scene_initialized = false
	r.dirty_grid_invalidate(&t.dirty)
	fci := vk.FramebufferCreateInfo{
		sType = .FRAMEBUFFER_CREATE_INFO,
		renderPass = b.scene_pass,
		attachmentCount = 1,
		pAttachments = &t.scene.view,
		width = u32(w), height = u32(h), layers = 1,
	}
	if b.disp.CreateFramebuffer(b.device, &fci, nil, &t.scene_fb) != .SUCCESS { b.errors += 1 }
	if t.comp_set != 0 && t.scene.view != 0 {
		desc_write_image(b, t.comp_set, 0, .COMBINED_IMAGE_SAMPLER, t.scene.view,
			sampler_variant(b, .Clamp_To_Edge, false), .SHADER_READ_ONLY_OPTIMAL)
	}
}
