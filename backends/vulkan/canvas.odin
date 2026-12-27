package vk_backend

// GPU canvas registry and frame integration (see docs/custom-rendering.md).
// A canvas is a texture registry slot whose target is recorded by an
// app-owned producer proc.
// The library owns targets, resize bucketing, layout transitions, and
// teardown drain; the app owns pipelines, descriptors, buffers, and
// samplers.

import vk "vendor:vulkan"
import img "chiib:images"

// Gpu_Canvas is the concrete handle passed to a canvas producer. Device
// handles are read-only and valid for the canvas lifetime; per-call
// fields are valid only inside produce().
Gpu_Canvas :: struct {
	instance:               vk.Instance,
	physical:               vk.PhysicalDevice,
	device:                 vk.Device,
	queue:                  vk.Queue,
	qfamily:                u32,
	api_version:            u32,
	has_dynamic_rendering:  bool,
	get_instance_proc_addr: vk.ProcGetInstanceProcAddr,
	get_device_proc_addr:   vk.ProcGetDeviceProcAddr,

	cmd:              vk.CommandBuffer,
	target:           vk.Image,
	view:             vk.ImageView,
	attachments:      []vk.ImageView,
	depth_image:      vk.Image,
	depth:            vk.ImageView,
	format:           vk.Format,
	depth_format:     vk.Format,
	extent:           vk.Extent2D,
	generation:       u64,
	device_recreated: bool,
}

// Canvas_Desc registers a canvas: its producer proc, optional teardown
// proc, app user pointer, initial extent, depth / extra color attachment
// request, and declared colorimetry.
Canvas_Desc :: struct {
	produce:           proc(gpu: ^Gpu_Canvas, user: rawptr),
	teardown:          proc(user: rawptr),
	user:              rawptr,
	w, h:              i32,
	depth:             bool,
	extra_attachments: i32,
	format:            img.Pix_Format,
	primaries:         img.Primaries,
	trc:               img.Trc,
}

@(private)
Canvas_Entry :: struct {
	alive:           bool,
	tex_idx:         u32,
	tex_gen:         u32,
	desc:            Canvas_Desc,
	vk_format:       vk.Format,
	depth_format:    vk.Format,
	extent_w:        i32,
	extent_h:        i32,
	alloc_w:         i32,
	alloc_h:         i32,
	generation:      u64,
	dirty:           bool,
	pending_realloc: bool,
	layout_init:     bool,
	in_produce:      bool,
	record_count:    u64,
	color:           Vk_Image,
	extras:          [dynamic]Vk_Image,
	extra_views:     [dynamic]vk.ImageView,
	depth:           Vk_Image,
}

// canvas_bucket_dim rounds d up to the grow-only 64 px allocation bucket,
// clamped to max_d.
canvas_bucket_dim :: proc(d, max_d: i32) -> i32 {
	dd := d
	if dd < 1 { dd = 1 }
	v := ((dd + 63) / 64) * 64
	if max_d > 0 && v > max_d { v = max_d }
	return v
}

// canvas_vk_format maps a declared image format to its Vulkan format.
// Returns ok = false for unsupported formats.
canvas_vk_format :: proc(f: img.Pix_Format) -> (vk.Format, bool) {
	switch f {
	case .Rgba16_Float: return .R16G16B16A16_SFLOAT, true
	case .Rgba32_Float: return .R32G32B32A32_SFLOAT, true
	case .Rgba8_Srgb: return .R8G8B8A8_SRGB, true
	case .Bgra8_Srgb: return .B8G8R8A8_SRGB, true
	case .Rgb10_A2: return .A2B10G10R10_UNORM_PACK32, true
	case .R8: return .R8_UNORM, true
	}
	return .UNDEFINED, false
}

@(private = "file")
canvas_pick_depth_format :: proc(b: ^Backend) -> vk.Format {
	candidates := [?]vk.Format{.D32_SFLOAT, .D24_UNORM_S8_UINT, .D16_UNORM}
	for f in candidates {
		props: vk.FormatProperties
		b.disp.GetPhysicalDeviceFormatProperties(b.physical, f, &props)
		if props.optimalTilingFeatures & {.DEPTH_STENCIL_ATTACHMENT} != {} { return f }
	}
	return .D32_SFLOAT
}

@(private = "file")
canvas_alloc_targets :: proc(b: ^Backend, c: ^Canvas_Entry, alloc_w, alloc_h: i32) -> Error {
	color, cerr := tex_image_create(b, alloc_w, alloc_h, c.vk_format, {.COLOR_ATTACHMENT, .SAMPLED, .TRANSFER_SRC}, 1)
	if cerr != .None { return cerr }
	color.view = image_view(b, &color, {.COLOR}, 1)
	if color.view == 0 {
		image_free(b, &color)
		return .Out_Of_Memory
	}
	c.color = color

	n_extra := int(c.desc.extra_attachments)
	if n_extra > 0 {
		c.extras = make([dynamic]Vk_Image, 0, n_extra, b.allocator)
		c.extra_views = make([dynamic]vk.ImageView, 0, n_extra, b.allocator)
		for _ in 0..<n_extra {
			ex, eerr := tex_image_create(b, alloc_w, alloc_h, c.vk_format, {.COLOR_ATTACHMENT, .SAMPLED, .TRANSFER_SRC}, 1)
			if eerr != .None {
				canvas_free_targets(b, c)
				return eerr
			}
			ex.view = image_view(b, &ex, {.COLOR}, 1)
			if ex.view == 0 {
				image_free(b, &ex)
				canvas_free_targets(b, c)
				return .Out_Of_Memory
			}
			append(&c.extras, ex)
			append(&c.extra_views, ex.view)
		}
	}
	if c.desc.depth {
		if c.depth_format == .UNDEFINED { c.depth_format = canvas_pick_depth_format(b) }
		dep, derr := tex_image_create(b, alloc_w, alloc_h, c.depth_format, {.DEPTH_STENCIL_ATTACHMENT}, 1)
		if derr != .None {
			canvas_free_targets(b, c)
			return derr
		}
		dep.view = image_view(b, &dep, {.DEPTH}, 1)
		if dep.view == 0 {
			image_free(b, &dep)
			canvas_free_targets(b, c)
			return .Out_Of_Memory
		}
		c.depth = dep
	}
	return .None
}

@(private = "file")
canvas_free_targets :: proc(b: ^Backend, c: ^Canvas_Entry) {
	image_free(b, &c.color)
	for &ex in c.extras { image_free(b, &ex) }
	delete(c.extras)
	c.extras = {}
	delete(c.extra_views)
	c.extra_views = {}
	image_free(b, &c.depth)
}

@(private = "file")
canvas_resolve :: proc(b: ^Backend, h: Tex_Handle) -> ^Canvas_Entry {
	e := texture_resolve(b, h)
	if e == nil || !e.is_canvas || e.canvas_idx < 0 || int(e.canvas_idx) >= len(b.canvases) { return nil }
	c := &b.canvases[e.canvas_idx]
	if !c.alive { return nil }
	return c
}

// canvas_register allocates storage targets and claims a registry slot
// for a producer-backed canvas. Returns the texture handle to pass to
// ui.texture; the canvas starts dirty at generation 1. Invalid
// descriptors return Bad_Desc, oversize extents or a full registry
// return Too_Large, and allocation failure returns Alloc_Failed.
canvas_register :: proc(b: ^Backend, desc: Canvas_Desc) -> (Tex_Handle, img.Tex_Error) {
	if desc.produce == nil { return {}, .Bad_Desc }
	if desc.w <= 0 || desc.h <= 0 { return {}, .Bad_Desc }
	if desc.extra_attachments < 0 || desc.extra_attachments > 7 { return {}, .Bad_Desc }
	vk_format, ok := canvas_vk_format(desc.format)
	if !ok { return {}, .Bad_Desc }
	lim := max_dim(b)
	if desc.w > lim || desc.h > lim { return {}, .Too_Large }

	use_free := len(b.free_list) > 0
	tex_idx: u32
	if use_free {
		tex_idx = b.free_list[len(b.free_list) - 1]
	} else {
		if len(b.texs) >= int(max_user_textures(b)) {
			if room_err := texture_registry_ensure_slot_room(b); room_err != .None { return {}, room_err }
		}
		if len(b.texs) >= int(max_user_textures(b)) { return {}, .Too_Large }
		tex_idx = u32(len(b.texs))
	}

	ci := -1
	for c, i in b.canvases {
		if !c.alive { ci = i; break }
	}
	if ci < 0 {
		ci = len(b.canvases)
		append(&b.canvases, Canvas_Entry{})
	}
	c := &b.canvases[ci]
	c^ = Canvas_Entry{}
	c.desc = desc
	c.vk_format = vk_format
	c.depth_format = desc.depth ? canvas_pick_depth_format(b) : .UNDEFINED

	aw := canvas_bucket_dim(desc.w, lim)
	ah := canvas_bucket_dim(desc.h, lim)
	if err := canvas_alloc_targets(b, c, aw, ah); err != .None {
		c^ = {}
		return {}, .Alloc_Failed
	}

	if use_free {
		pop(&b.free_list)
	} else {
		append(&b.texs, Tex_Entry{})
	}
	e := &b.texs[tex_idx]
	gen := e.gen + 1
	if gen == 0 { gen = 1 }
	e.gen = gen
	e.chain = img.Mip_Chain{levels = 1}
	e.image = c.color
	e.alive = true
	e.is_canvas = true
	e.canvas_idx = i32(ci)

	c.alive = true
	c.tex_idx = tex_idx
	c.tex_gen = gen
	c.extent_w = desc.w
	c.extent_h = desc.h
	c.alloc_w = aw
	c.alloc_h = ah
	c.generation = 1
	c.dirty = true
	c.pending_realloc = false
	c.layout_init = false
	c.in_produce = false
	c.record_count = 0
	if int(tex_idx) < len(b.texs) {
		b.texs[tex_idx].content_epoch += 1
	}
	b.desc_dirty = true
	return Tex_Handle{tex_idx, gen}, .None
}

// canvas_resize requests a new logical extent in physical pixels. Returns
// false for a dead handle, an out-of-range extent, or an unchanged
// extent (the canvas stays clean). Otherwise marks the canvas dirty and
// schedules reallocation when the 64 px allocation bucket changes.
canvas_resize :: proc(b: ^Backend, h: Tex_Handle, w, h_px: i32) -> bool {
	c := canvas_resolve(b, h)
	if c == nil { return false }
	lim := max_dim(b)
	if w <= 0 || h_px <= 0 || w > lim || h_px > lim { return false }
	if w == c.extent_w && h_px == c.extent_h { return false }
	c.extent_w = w
	c.extent_h = h_px
	c.dirty = true
	if int(c.tex_idx) < len(b.texs) {
		b.texs[c.tex_idx].content_epoch += 1
	}
	aw := canvas_bucket_dim(w, lim)
	ah := canvas_bucket_dim(h_px, lim)
	if aw != c.alloc_w || ah != c.alloc_h { c.pending_realloc = true }
	return true
}

// canvas_invalidate marks a live canvas dirty so its producer records on
// the next frame.
canvas_invalidate :: proc(b: ^Backend, h: Tex_Handle) {
	c := canvas_resolve(b, h)
	if c == nil { return }
	c.dirty = true
	if int(c.tex_idx) < len(b.texs) {
		b.texs[c.tex_idx].content_epoch += 1
	}
}

// canvas_generation returns the canvas target generation (increments on
// every reallocation); 0 for a dead handle.
canvas_generation :: proc(b: ^Backend, h: Tex_Handle) -> u64 {
	c := canvas_resolve(b, h)
	if c == nil { return 0 }
	return c.generation
}

// canvas_record_count returns how many times the producer proc has
// recorded since registration; 0 for a dead handle.
canvas_record_count :: proc(b: ^Backend, h: Tex_Handle) -> u64 {
	c := canvas_resolve(b, h)
	if c == nil { return 0 }
	return c.record_count
}

// canvas_unregister drains the GPU, runs the app teardown proc while the
// device is still alive, frees library targets, and releases the
// registry slot. Calling from inside produce is a contract violation
// (asserted in dev).
canvas_unregister :: proc(b: ^Backend, h: Tex_Handle) {
	c := canvas_resolve(b, h)
	if c == nil { return }
	assert(!c.in_produce, "canvas_unregister called from inside produce")
	c.alive = false
	c.dirty = false
	c.pending_realloc = false
	if b.device != nil { b.disp.DeviceWaitIdle(b.device) }
	tex_array_bind_slot(b, c.tex_idx, b.dummy_img.view)
	if c.desc.teardown != nil { c.desc.teardown(c.desc.user) }
	canvas_free_targets(b, c)
	if int(h.idx) < len(b.texs) {
		e := &b.texs[h.idx]
		e.alive = false
		e.is_canvas = false
		e.canvas_idx = -1
		e.image = {}
		e.chain = {}
		append(&b.free_list, h.idx)
		b.desc_dirty = true
	}
	c^ = {}
}

// canvases_prepare reallocates bucket-crossed canvases before frame
// welding. On allocation failure the old targets remain and the error is
// counted; the reallocation retries next frame.
canvases_prepare :: proc(b: ^Backend) {
	for &c in b.canvases {
		if !c.alive || !c.pending_realloc { continue }
		lim := max_dim(b)
		aw := canvas_bucket_dim(c.extent_w, lim)
		ah := canvas_bucket_dim(c.extent_h, lim)
		tmp := Canvas_Entry{
			desc = c.desc,
			vk_format = c.vk_format,
			depth_format = c.depth_format,
		}
		if canvas_alloc_targets(b, &tmp, aw, ah) != .None {
			b.errors += 1
			continue
		}
		// Unbind the old target from the bindless array and drain any
		// in-flight frame reading it before freeing (2-slot ring).
		wait_all_fences(b)
		tex_array_bind_slot(b, c.tex_idx, b.dummy_img.view)
		canvas_free_targets(b, &c)
		c.color = tmp.color
		c.extras = tmp.extras
		c.extra_views = tmp.extra_views
		c.depth = tmp.depth
		c.alloc_w = aw
		c.alloc_h = ah
		c.generation += 1
		c.pending_realloc = false
		c.layout_init = false
		if int(c.tex_idx) < len(b.texs) {
			b.texs[c.tex_idx].image = c.color
			b.texs[c.tex_idx].content_epoch += 1
		}
		b.desc_dirty = true
	}
}

// canvases_record_dirty transitions and records every dirty canvas into
// cb before the UI scene pass: attachments enter in color/depth
// attachment layouts, the producer records, and color targets exit in
// SHADER_READ_ONLY_OPTIMAL.
canvases_record_dirty :: proc(b: ^Backend, cb: vk.CommandBuffer) {
	for &c in b.canvases {
		if !c.alive || !c.dirty { continue }

		old_color: vk.ImageLayout = .SHADER_READ_ONLY_OPTIMAL
		src_stage: vk.PipelineStageFlags = {.FRAGMENT_SHADER}
		src_access: vk.AccessFlags = {.SHADER_READ}
		if !c.layout_init {
			old_color = .UNDEFINED
			src_stage = {.TOP_OF_PIPE}
			src_access = {}
		}
		img_barrier(b, cb, c.color.img, old_color, .COLOR_ATTACHMENT_OPTIMAL, {.COLOR}, 1,
			src_stage, {.COLOR_ATTACHMENT_OUTPUT}, src_access, {.COLOR_ATTACHMENT_WRITE})
		for &ex in c.extras {
			img_barrier(b, cb, ex.img, old_color, .COLOR_ATTACHMENT_OPTIMAL, {.COLOR}, 1,
				src_stage, {.COLOR_ATTACHMENT_OUTPUT}, src_access, {.COLOR_ATTACHMENT_WRITE})
		}
		if c.depth.img != 0 {
			old_depth: vk.ImageLayout = .DEPTH_STENCIL_ATTACHMENT_OPTIMAL
			dsrc_stage: vk.PipelineStageFlags = {.EARLY_FRAGMENT_TESTS, .LATE_FRAGMENT_TESTS}
			dsrc_access: vk.AccessFlags = {.DEPTH_STENCIL_ATTACHMENT_READ, .DEPTH_STENCIL_ATTACHMENT_WRITE}
			if !c.layout_init {
				old_depth = .UNDEFINED
				dsrc_stage = {.TOP_OF_PIPE}
				dsrc_access = {}
			}
			img_barrier(b, cb, c.depth.img, old_depth, .DEPTH_STENCIL_ATTACHMENT_OPTIMAL, {.DEPTH}, 1,
				dsrc_stage, {.EARLY_FRAGMENT_TESTS, .LATE_FRAGMENT_TESTS},
				dsrc_access, {.DEPTH_STENCIL_ATTACHMENT_READ, .DEPTH_STENCIL_ATTACHMENT_WRITE})
		}

		gpu := Gpu_Canvas{
			instance = b.instance,
			physical = b.physical,
			device = b.device,
			queue = b.queue,
			qfamily = b.qfamily,
			api_version = b.api_version,
			has_dynamic_rendering = b.has_dynamic_rendering,
			get_instance_proc_addr = b.disp.GetInstanceProcAddr,
			get_device_proc_addr = b.disp.GetDeviceProcAddr,
			cmd = cb,
			target = c.color.img,
			view = c.color.view,
			attachments = c.extra_views[:],
			depth_image = c.depth.img,
			depth = c.depth.view,
			format = c.vk_format,
			depth_format = c.depth_format,
			extent = {u32(c.extent_w), u32(c.extent_h)},
			generation = c.generation,
			device_recreated = false,
		}
		c.in_produce = true
		c.desc.produce(&gpu, c.desc.user)
		c.in_produce = false

		img_barrier(b, cb, c.color.img, .COLOR_ATTACHMENT_OPTIMAL, .SHADER_READ_ONLY_OPTIMAL, {.COLOR}, 1,
			{.COLOR_ATTACHMENT_OUTPUT}, {.FRAGMENT_SHADER}, {.COLOR_ATTACHMENT_WRITE}, {.SHADER_READ})
		for &ex in c.extras {
			img_barrier(b, cb, ex.img, .COLOR_ATTACHMENT_OPTIMAL, .SHADER_READ_ONLY_OPTIMAL, {.COLOR}, 1,
				{.COLOR_ATTACHMENT_OUTPUT}, {.FRAGMENT_SHADER}, {.COLOR_ATTACHMENT_WRITE}, {.SHADER_READ})
		}
		c.dirty = false
		c.layout_init = true
		c.record_count += 1
		if int(c.tex_idx) < len(b.texs) {
			b.texs[c.tex_idx].content_epoch += 1
		}
	}
}

// canvases_teardown_all invokes app teardown procs and frees targets for
// all still-registered canvases during backend_deinit (after device idle,
// before device destruction).
canvases_teardown_all :: proc(b: ^Backend) {
	for &c in b.canvases {
		if !c.alive { continue }
		c.alive = false
		c.dirty = false
		c.pending_realloc = false
		c.in_produce = false
		if c.desc.teardown != nil { c.desc.teardown(c.desc.user) }
		canvas_free_targets(b, &c)
		if int(c.tex_idx) < len(b.texs) {
			e := &b.texs[c.tex_idx]
			if e.is_canvas && e.gen == c.tex_gen {
				e.alive = false
				e.is_canvas = false
				e.canvas_idx = -1
				e.image = {}
			}
		}
		c = {}
	}
}
