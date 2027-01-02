package vk_backend

// Clip baking + mask atlas: rect/rrect clips bake to SDF
// params in the instance; path clips render into the mask atlas (R8,
// row-packed, GENERAL layout for its whole life) and instances sample
// the region. Atlas cursor resets each frame; regions are re-rendered
// before use (no stale reads — sampling happens after the compile
// submit in the same frame).

import vk "vendor:vulkan"
import r "chiib:render"

CLIP_ATLAS_SIZE :: 2048

Clip_Bake :: struct {
	ctype: u32, // 0 none, 1 rect, 2 rrect, 3 path
	rect:  [4]f32,
	v1:    [4]f32, // radii (1/2) or atlas uv-origin+size in texels (3)
}

Pending_Path_Clip :: struct {
	region:     Atlas_Region,
	clip_rect:  [4]f32,
	vert_first: u32,
	vert_count: u32,
}

FAIL_CLOSED_CLIP :: Clip_Bake{ctype = 1, rect = {0, 0, 0, 0}}

clip_bake_for :: proc(b: ^Backend, cl: ^r.CmdList, idx: i32) -> Clip_Bake {
	if idx == r.NO_CLIP { return {} }
	if idx < 0 || int(idx) >= len(cl.clips) {
		b.clip_miss += 1
		return FAIL_CLOSED_CLIP
	}
	if int(idx) < len(b.clip_bakes) && b.clip_bakes[idx].valid && b.clip_bakes[idx].frame == b.frame_serial {
		return b.clip_bakes[idx].bake
	}
	e := &cl.clips[idx]
	bake: Clip_Bake
	switch e.kind {
	case .Rect:
		bake.ctype = 1
		bake.rect = e.rect
	case .RRect:
		bake.ctype = 2
		bake.rect = e.rect
		bake.v1 = e.radii
	case .Path:
		region, aok := clip_atlas_alloc(b, int(e.rect[2]), int(e.rect[3]))
		if !aok {
			b.clip_miss += 1
			// Fail closed (empty scissor = 0 coverage) instead of leaking unclipped.
			bake = FAIL_CLOSED_CLIP
		} else {
			queue_path_clip(b, cl, e, region)
			bake.ctype = 3
			bake.rect = e.rect
			bake.v1 = {f32(region.x) / CLIP_ATLAS_SIZE, f32(region.y) / CLIP_ATLAS_SIZE,
				f32(region.w) / CLIP_ATLAS_SIZE, f32(region.h) / CLIP_ATLAS_SIZE}
		}
	}
	if int(idx) >= len(b.clip_bakes) { resize(&b.clip_bakes, int(idx) + 1) }
	b.clip_bakes[idx] = Clip_Bake_Entry{bake = bake, valid = true, frame = b.frame_serial}
	return bake
}

Clip_Bake_Entry :: struct {
	bake:  Clip_Bake,
	valid: bool,
	frame: u64,
}

Atlas_Region :: struct { x, y, w, h: i32 }

clip_atlas_ensure :: proc(b: ^Backend) -> bool {
	if b.clip_atlas_img.img != 0 { return true }
	im, err := tex_image_create(b, CLIP_ATLAS_SIZE, CLIP_ATLAS_SIZE, .R8_UNORM,
		{.COLOR_ATTACHMENT, .SAMPLED, .TRANSFER_DST}, 1)
	if err != .None { return false }
	b.clip_atlas_img = im
	b.clip_atlas_img.view = image_view(b, &im, {.COLOR}, 1)
	b.clip_pass = make_render_pass(b, .R8_UNORM, .LOAD, .GENERAL, .GENERAL)
	{
		fci := vk.FramebufferCreateInfo{
			sType = .FRAMEBUFFER_CREATE_INFO,
			renderPass = b.clip_pass,
			attachmentCount = 1,
			pAttachments = &b.clip_atlas_img.view,
			width = CLIP_ATLAS_SIZE, height = CLIP_ATLAS_SIZE, layers = 1,
		}
		if b.disp.CreateFramebuffer(b.device, &fci, nil, &b.clip_fb) != .SUCCESS { b.errors += 1 }
	}
	cb := begin_temp_cmd(b)
	img_barrier(b, cb, im.img, .UNDEFINED, .GENERAL, {.COLOR}, 1, {.TOP_OF_PIPE}, {.TRANSFER}, {}, {.TRANSFER_WRITE})
	end_temp_cmd(b, cb)
	b.desc_dirty = true
	mark_effect_sets_dirty(b)
	return true
}

clip_atlas_alloc :: proc(b: ^Backend, w, h: int) -> (Atlas_Region, bool) {
	if w <= 0 || h <= 0 { return {}, false }
	if !clip_atlas_ensure(b) { return {}, false }
	if int(b.clip_cursor_x) + w + 2 > CLIP_ATLAS_SIZE {
		b.clip_cursor_x = 0
		b.clip_cursor_y += b.clip_row_h + 2
		b.clip_row_h = 0
	}
	if int(b.clip_cursor_y) + h + 2 > CLIP_ATLAS_SIZE { return {}, false }
	rgn := Atlas_Region{x = b.clip_cursor_x, y = b.clip_cursor_y, w = i32(w), h = i32(h)}
	found := -1
	for i in 0..<len(b.clip_regions) {
		if b.clip_regions[i].frame != b.frame_serial { found = i; break }
	}
	reg := Atlas_Region{x = rgn.x, y = rgn.y, w = rgn.w, h = rgn.h}
	if found >= 0 {
		b.clip_regions[found] = Clip_Region_Entry{reg = reg, frame = b.frame_serial}
	} else {
		append(&b.clip_regions, Clip_Region_Entry{reg = reg, frame = b.frame_serial})
	}
	b.clip_cursor_x += i32(w) + 2
	if i32(h) > b.clip_row_h { b.clip_row_h = i32(h) }
	return reg, true
}

Clip_Region_Entry :: struct {
	reg:   Atlas_Region,
	frame: u64,
}

// queue_path_clip tessellates the clip polygon into bake_clip_verts and
// queues a clip-atlas pass to be recorded inside the main frame command
// buffer (no per-clip vkQueueWaitIdle, no inst_bufs[3] clobbering).
queue_path_clip :: proc(b: ^Backend, cl: ^r.CmdList, e: ^r.ClipEntry, region: Atlas_Region) {
	if e.path_off < 0 || e.path_cnt < 0 || int(e.path_off) + int(e.path_cnt) > len(cl.path_pts) {
		b.errors += 1
		return
	}
	pts := cl.path_pts[int(e.path_off):int(e.path_off) + int(e.path_cnt)]
	first, count := tess_cache_lookup_or_fill(
		&b.tess_cache, &b.tess_scratch, pts, .Even_Odd, false, b.frame_serial, &b.bake_clip_verts,
	)
	append(&b.pending_path_clips, Pending_Path_Clip{
		region = region,
		clip_rect = e.rect,
		vert_first = first,
		vert_count = count,
	})
	append(&b.bake_clip_batches, Path_Batch{
		color  = {1, 1, 1, 1},
		offset = {f32(region.x) - e.rect[0], f32(region.y) - e.rect[1]},
	})
}

upload_clip_buffers :: proc(b: ^Backend, slot: int) {
	if len(b.pending_path_clips) == 0 { return }
	if len(b.bake_clip_verts) > 0 {
		upload_buffer(b, &b.clip_path_buf[slot], bytes_of(b.bake_clip_verts[:]), {.VERTEX_BUFFER, .TRANSFER_DST})
	}
	if len(b.bake_clip_batches) > 0 {
		upload_buffer(b, &b.clip_batch_buf[slot], bytes_of(b.bake_clip_batches[:]), {.VERTEX_BUFFER, .TRANSFER_DST})
	}
}

// record_pending_path_clips records all queued path-clip draws into a
// single clip-atlas render pass inside the active frame command buffer
// before the scene pass, followed by one barrier so fragment shaders
// read the freshly rasterized mask regions.
record_pending_path_clips :: proc(b: ^Backend, cb: vk.CommandBuffer, slot: int) {
	if len(b.pending_path_clips) == 0 || b.clip_atlas_img.img == 0 || b.clip_fb == 0 { return }
	pipe := pipeline_get(b, .Path, .Additive, false, b.clip_pass)
	if pipe == 0 { return }

	min_x := b.pending_path_clips[0].region.x
	min_y := b.pending_path_clips[0].region.y
	max_x := min_x + b.pending_path_clips[0].region.w
	max_y := min_y + b.pending_path_clips[0].region.h
	for i in 1 ..< len(b.pending_path_clips) {
		reg := b.pending_path_clips[i].region
		if reg.x < min_x { min_x = reg.x }
		if reg.y < min_y { min_y = reg.y }
		if reg.x + reg.w > max_x { max_x = reg.x + reg.w }
		if reg.y + reg.h > max_y { max_y = reg.y + reg.h }
	}
	if max_x <= min_x || max_y <= min_y { return }

	clear_att := vk.ClearAttachment{
		aspectMask = {.COLOR},
		clearValue = vk.ClearValue{color = vk.ClearColorValue{float32 = {0, 0, 0, 0}}},
	}
	frame := vk.RenderPassBeginInfo{
		sType = .RENDER_PASS_BEGIN_INFO,
		renderPass = b.clip_pass,
		framebuffer = b.clip_fb,
		renderArea = {{min_x, min_y}, {u32(max_x - min_x), u32(max_y - min_y)}},
		clearValueCount = 0,
	}
	b.disp.CmdBeginRenderPass(cb, &frame, .INLINE)
	b.disp.CmdBindPipeline(cb, .GRAPHICS, pipe)
	ds := b.clip_dummy_set
	b.disp.CmdBindDescriptorSets(cb, .GRAPHICS, pipe_layouts_for(b, .Path), 0, 1, &ds, 0, nil)
	have_bufs := b.clip_path_buf[slot].buf != 0 && b.clip_batch_buf[slot].buf != 0
	if have_bufs {
		bufs := [2]vk.Buffer{b.clip_path_buf[slot].buf, b.clip_batch_buf[slot].buf}
		offs := [2]vk.DeviceSize{0, 0}
		b.disp.CmdBindVertexBuffers(cb, 0, 2, &bufs[0], &offs[0])
	}
	pc := [4]f32{f32(CLIP_ATLAS_SIZE), f32(CLIP_ATLAS_SIZE), 0, 0}
	b.disp.CmdPushConstants(cb, pipe_layouts_for(b, .Path), {.VERTEX, .FRAGMENT}, 0, 16, &pc[0])
	// Translate each clip polygon into its atlas region via Path_Batch.offset
	// rather than a negative viewport origin: keeps every vertex inside the
	// atlas NDC frustum regardless of screen coordinates (> CLIP_ATLAS_SIZE or
	// negative) and avoids negative-viewport edge artifacts on RADV.
	vp := vk.Viewport{
		x = 0, y = 0,
		width = CLIP_ATLAS_SIZE, height = CLIP_ATLAS_SIZE,
		minDepth = 0, maxDepth = 1,
	}
	b.disp.CmdSetViewport(cb, 0, 1, &vp)

	for pc_item, idx in b.pending_path_clips {
		reg := pc_item.region
		clear_rect := vk.ClearRect{
			rect = {{reg.x, reg.y}, {u32(reg.w), u32(reg.h)}},
			baseArrayLayer = 0, layerCount = 1,
		}
		b.disp.CmdClearAttachments(cb, 1, &clear_att, 1, &clear_rect)
		if pc_item.vert_count > 0 && have_bufs {
			sc := vk.Rect2D{offset = {reg.x, reg.y}, extent = {u32(reg.w), u32(reg.h)}}
			b.disp.CmdSetScissor(cb, 0, 1, &sc)
			b.disp.CmdDraw(cb, pc_item.vert_count, 1, pc_item.vert_first, u32(idx))
		}
	}
	b.disp.CmdEndRenderPass(cb)
	img_barrier(b, cb, b.clip_atlas_img.img, .GENERAL, .GENERAL, {.COLOR}, 1,
		{.COLOR_ATTACHMENT_OUTPUT}, {.FRAGMENT_SHADER},
		{.COLOR_ATTACHMENT_WRITE}, {.SHADER_READ})
}

ensure_inst_capacity_raw :: proc(b: ^Backend, vb: ^Vk_Buffer, need: int, usage: vk.BufferUsageFlags) {
	if need <= vb.cap { return }
	nb, err := buffer_alloc(b, max(need, 4096), usage)
	if err != .None { b.errors += 1; return }
	retire_buffer(b, vb^)
	vb^ = nb
}

ensure_inst_capacity :: proc(b: ^Backend, which: int, need_bytes: int) {
	slot := b.frame_slot % MAX_IN_FLIGHT
	ensure_inst_capacity_raw(b, &b.inst_bufs[slot][which], need_bytes, {.VERTEX_BUFFER, .TRANSFER_DST})
}
