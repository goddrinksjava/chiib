package vk_backend

// Texture registry + glyph/clip atlas uploads (plan §5/§8).

import "core:log"
import "core:mem"
import vk "vendor:vulkan"
import r "chiib:render"
import img "chiib:images"
import t "chiib:text"

Tex_Handle :: struct { idx: u32, gen: u32 }

texture_register :: proc(b: ^Backend, desc: img.Tex_Desc) -> (Tex_Handle, img.Tex_Error) {
	lim := img.Limits{max_dim = max_dim(b), max_total_bytes = 0}
	if verr := img.validate(desc, lim); verr != .None { return {}, verr }
	l0, cerr := img.convert(desc, b.allocator)
	if cerr != .None { return {}, cerr }
	chain, merr := img.mip_chain(l0, desc.w, desc.h, b.allocator)
	delete(l0, b.allocator)
	if merr != .None { return {}, merr }

	im, ierr := tex_image_create(b, desc.w, desc.h, .R16G16B16A16_SFLOAT, {.TRANSFER_DST, .SAMPLED}, u32(chain.levels))
	if ierr != .None {
		img_chain_free(b, &chain)
		return {}, .Alloc_Failed
	}
	staging_acquire_external(b)
	for lv in 0..<int(chain.levels) {
		lw, lh := img.level_dims_strict(chain.w, chain.h, i32(lv))
		off := img.level_offset(chain, i32(lv))
		sz := int(lw) * int(lh) * 8
		upload_mip_level(b, im.img, u32(lv), chain.data[off:off+sz], lw, lh)
	}
	im.view = image_view(b, &im, {.COLOR}, u32(chain.levels))
	if im.view == 0 {
		image_free(b, &im)
		img_chain_free(b, &chain)
		return {}, .Alloc_Failed
	}
	flush_staging_pending(b)

	if room_err := texture_registry_ensure_slot_room(b); room_err != .None {
		image_free(b, &im)
		img_chain_free(b, &chain)
		return {}, room_err
	}
	idx: u32
	if len(b.free_list) > 0 {
		idx = pop(&b.free_list)
	} else {
		if len(b.texs) >= int(max_user_textures(b)) {
			image_free(b, &im)
			img_chain_free(b, &chain)
			return {}, .Too_Large
		}
		idx = u32(len(b.texs))
		append(&b.texs, Tex_Entry{})
	}
	e := &b.texs[idx]
	gen := e.gen + 1
	if gen == 0 { gen = 1 }
	gpu_bytes := len(chain.data)
	// Free CPU mip pixels immediately after GPU upload; only metadata (levels/dims) stays.
	img_chain_free(b, &chain)
	e.gen = gen
	e.chain = chain
	e.gpu_bytes = gpu_bytes
	e.image = im
	e.alive = true
	e.is_canvas = false
	e.canvas_idx = -1
	e.content_epoch += 1
	b.tex_bytes_used += gpu_bytes
	b.desc_dirty = true
	return Tex_Handle{idx, gen}, .None
}

img_chain_free :: proc(b: ^Backend, chain: ^img.Mip_Chain) {
	if chain.data != nil { delete(chain.data, b.allocator) }
	chain.data = nil
}

// --- dynamic bindless texture descriptor set --------------------------------

// texture_next_capacity doubles `capacity` geometrically (2,4,8,...) capped
// at `limit`.
texture_next_capacity :: proc(capacity, limit: u32) -> u32 {
	if capacity >= limit { return limit }
	next := capacity * 2
	if capacity == 0 { next = 2 }
	if next < capacity || next > limit { next = limit }
	if next <= capacity { next = limit }
	return next
}

// tex_desc_set_alloc creates a dedicated descriptor pool and image set with
// `capacity` variable descriptor slots (or the full layout count on devices
// without variable descriptor count support). The layout's binding 2 (image
// array) keeps its device-limit maximum so `desc_layouts[2]` stays stable
// across growth; binding 2 must be the highest binding number.
// tex_desc_set_alloc allocates a dedicated pool and texture descriptor set for
// `capacity` sampled images. Some mobile drivers (notably Qualcomm Adreno)
// charge the full layout binding count (`b.tex_limit`) against the descriptor
// pool even when `VARIABLE_DESCRIPTOR_COUNT` requests a smaller `capacity`;
// when that returns `ERROR_OUT_OF_POOL_MEMORY`, retry with a pool sized for
// `b.tex_limit`.
tex_desc_set_alloc :: proc(b: ^Backend, capacity: u32) -> (vk.DescriptorSet, vk.DescriptorPool, Error) {
	if b == nil || b.device == nil || b.desc_layouts[2] == 0 || capacity == 0 {
		log.errorf("[chiib/vk] tex_desc_set_alloc invalid args: layout=%v cap=%d tex_limit=%d", b != nil ? b.desc_layouts[2] : 0, capacity, b != nil ? b.tex_limit : 0)
		return 0, 0, .Out_Of_Memory
	}
	try_alloc :: proc(b: ^Backend, pool_sampled_count, set_capacity: u32) -> (vk.DescriptorSet, vk.DescriptorPool, vk.Result) {
		sizes := [3]vk.DescriptorPoolSize{
			{type = .COMBINED_IMAGE_SAMPLER, descriptorCount = 1},
			{type = .SAMPLED_IMAGE, descriptorCount = pool_sampled_count},
			{type = .SAMPLER, descriptorCount = 6},
		}
		pci := vk.DescriptorPoolCreateInfo{
			sType = .DESCRIPTOR_POOL_CREATE_INFO,
			maxSets = 1,
			poolSizeCount = 3,
			pPoolSizes = &sizes[0],
		}
		if b.has_update_after_bind { pci.flags += {.UPDATE_AFTER_BIND} }
		pool: vk.DescriptorPool
		if res := b.disp.CreateDescriptorPool(b.device, &pci, nil, &pool); res != .SUCCESS {
			return 0, 0, res
		}
		layout := b.desc_layouts[2]
		ai := vk.DescriptorSetAllocateInfo{
			sType = .DESCRIPTOR_SET_ALLOCATE_INFO,
			descriptorPool = pool,
			descriptorSetCount = 1,
			pSetLayouts = &layout,
		}
		count := set_capacity
		var_alloc: vk.DescriptorSetVariableDescriptorCountAllocateInfo
		if texture_variable_count_enabled(b) {
			var_alloc = vk.DescriptorSetVariableDescriptorCountAllocateInfo{
				sType = .DESCRIPTOR_SET_VARIABLE_DESCRIPTOR_COUNT_ALLOCATE_INFO,
				descriptorSetCount = 1,
				pDescriptorCounts = &count,
			}
			ai.pNext = &var_alloc
		}
		ds: vk.DescriptorSet
		res := b.disp.AllocateDescriptorSets(b.device, &ai, &ds)
		if res != .SUCCESS {
			b.disp.DestroyDescriptorPool(b.device, pool, nil)
			return 0, 0, res
		}
		return ds, pool, .SUCCESS
	}

	ds, pool, res := try_alloc(b, capacity, capacity)
	if res == .ERROR_OUT_OF_POOL_MEMORY && capacity < b.tex_limit {
		ds, pool, res = try_alloc(b, b.tex_limit, capacity)
	}
	if res != .SUCCESS {
		log.errorf("[chiib/vk] tex_desc_set_alloc failed: %v (cap=%d tex_limit=%d)", res, capacity, b.tex_limit)
		return 0, 0, .Out_Of_Memory
	}
	return ds, pool, .None
}

// texture_descriptor_write_array rewrites bindless slots [0, tex_capacity):
// live registry entries bind their images and every unused slot (including
// the reserved final dummy slot) binds the dummy image.
texture_descriptor_write_array :: proc(b: ^Backend, set: vk.DescriptorSet) {
	if b == nil || set == 0 || b.tex_capacity == 0 { return }
	n_tex := int(b.tex_capacity)
	writes := make([dynamic]vk.WriteDescriptorSet, 0, n_tex, b.allocator)
	infos := make([dynamic]vk.DescriptorImageInfo, 0, n_tex, b.allocator)
	defer delete(writes)
	defer delete(infos)
	for slot in 0..<n_tex {
		view := b.dummy_img.view
		if slot < len(b.texs) && slot < int(max_user_textures(b)) && b.texs[slot].alive && b.texs[slot].image.view != 0 {
			view = b.texs[slot].image.view
		}
		append(&infos, vk.DescriptorImageInfo{imageView = view, imageLayout = .SHADER_READ_ONLY_OPTIMAL})
		append(&writes, vk.WriteDescriptorSet{
			sType = .WRITE_DESCRIPTOR_SET,
			dstSet = set, dstBinding = 2, dstArrayElement = u32(slot),
			descriptorCount = 1, descriptorType = .SAMPLED_IMAGE,
			pImageInfo = &infos[len(infos) - 1],
		})
	}
	if len(writes) > 0 {
		b.disp.UpdateDescriptorSets(b.device, u32(len(writes)), raw_data(writes), 0, nil)
	}
}

// texture_descriptor_write_samplers writes the six (address x filter)
// sampler variants into the image set's binding 1.
texture_descriptor_write_samplers :: proc(b: ^Backend, set: vk.DescriptorSet) {
	if b == nil || set == 0 { return }
	writes := make([dynamic]vk.WriteDescriptorSet, 0, 6, b.allocator)
	infos := make([dynamic]vk.DescriptorImageInfo, 0, 6, b.allocator)
	defer delete(writes)
	defer delete(infos)
	for vi in 0..<6 {
		smp := sampler_variant(b, r.Address_Mode(vi / 2), vi % 2 == 1)
		append(&infos, vk.DescriptorImageInfo{sampler = smp})
		append(&writes, vk.WriteDescriptorSet{
			sType = .WRITE_DESCRIPTOR_SET,
			dstSet = set, dstBinding = 1, dstArrayElement = u32(vi),
			descriptorCount = 1, descriptorType = .SAMPLER,
			pImageInfo = &infos[len(infos) - 1],
		})
	}
	b.disp.UpdateDescriptorSets(b.device, u32(len(writes)), raw_data(writes), 0, nil)
}

// texture_descriptor_write_bindings initializes all three bindings of the
// image descriptor set (clip/dummy combined sampler, bindless image array,
// sampler variants). Used after initial allocation and after growth.
texture_descriptor_write_bindings :: proc(b: ^Backend, set: vk.DescriptorSet) {
	if b == nil || set == 0 { return }
	clip_view := b.dummy_img.view
	clip_layout: vk.ImageLayout = .SHADER_READ_ONLY_OPTIMAL
	if b.clip_atlas_img.view != 0 {
		clip_view = b.clip_atlas_img.view
		clip_layout = .GENERAL
	}
	desc_write_image(b, set, 0, .COMBINED_IMAGE_SAMPLER, clip_view,
		sampler_variant(b, .Clamp_To_Edge, false), clip_layout)
	texture_descriptor_write_array(b, set)
	texture_descriptor_write_samplers(b, set)
}

// texture_registry_grow doubles the bindless descriptor capacity up to the
// device's tex_limit. Existing handles remain valid because the index space
// is unchanged and only the reserved dummy slot moves to the new last slot.
texture_registry_grow :: proc(b: ^Backend) -> img.Tex_Error {
	if b == nil || !texture_variable_count_enabled(b) || b.tex_capacity >= b.tex_limit {
		return .Too_Large
	}
	next := texture_next_capacity(b.tex_capacity, b.tex_limit)
	if next <= b.tex_capacity { return .Too_Large }
	if b.device != nil { wait_all_fences(b) }
	new_set, new_pool, err := tex_desc_set_alloc(b, next)
	if err != .None { return .Alloc_Failed }
	old_pool := b.tex_desc_pool
	b.inst_sets[2] = new_set
	b.tex_desc_pool = new_pool
	b.tex_capacity = next
	texture_descriptor_write_bindings(b, new_set)
	if old_pool != 0 { b.disp.DestroyDescriptorPool(b.device, old_pool, nil) }
	b.desc_dirty = true
	return .None
}

// texture_registry_ensure_slot_room makes sure a new registry slot can be
// assigned: a free retired slot, spare capacity, or a grown descriptor set.
texture_registry_ensure_slot_room :: proc(b: ^Backend) -> img.Tex_Error {
	if b == nil { return .Bad_Desc }
	if len(b.free_list) > 0 || len(b.texs) < int(max_user_textures(b)) { return .None }
	if err := texture_registry_grow(b); err != .None { return err }
	if len(b.texs) < int(max_user_textures(b)) { return .None }
	return .Too_Large
}

// texture_registry_reclaim drains submitted GPU work and flushes the retire
// queue so unregistered slots and images are reusable/free immediately.
// Callers use it after evicting textures under memory/registry pressure.
texture_registry_reclaim :: proc(b: ^Backend) {
	if b == nil || b.device == nil || len(b.retire_queue) == 0 { return }
	wait_all_fences(b)
	for s in 0..<MAX_IN_FLIGHT {
		if b.slot_done_serials[s] < b.frame_serial { b.slot_done_serials[s] = b.frame_serial }
	}
	retire_flush(b)
}

// tex_array_bind_slot points one bindless texture slot at `view`
// (dummy image to unbind before destroying a view still referenced by
// the descriptor set).
tex_array_bind_slot :: proc(b: ^Backend, slot: u32, view: vk.ImageView) {
	if slot >= max_user_textures(b) || b.device == nil || b.inst_sets[2] == 0 { return }
	ii := vk.DescriptorImageInfo{imageView = view, imageLayout = .SHADER_READ_ONLY_OPTIMAL}
	w := vk.WriteDescriptorSet{
		sType = .WRITE_DESCRIPTOR_SET,
		dstSet = b.inst_sets[2], dstBinding = 2, dstArrayElement = slot,
		descriptorCount = 1, descriptorType = .SAMPLED_IMAGE,
		pImageInfo = &ii,
	}
	b.disp.UpdateDescriptorSets(b.device, 1, &w, 0, nil)
}

texture_unregister :: proc(b: ^Backend, h: Tex_Handle) {
	if int(h.idx) >= len(b.texs) { return }
	e := &b.texs[h.idx]
	if !e.alive || e.gen != h.gen { return }
	if e.is_canvas {
		canvas_unregister(b, h)
		return
	}
	b.tex_bytes_used -= e.gpu_bytes
	e.gpu_bytes = 0
	if e.is_external {
		free_external_descriptors(b, &e.ext_desc, &e.ext_pool)
	}
	e.ext_sig = 0
	if e.is_external {
		external_cache_retire(b, e)
	} else {
		retire_image(b, e.image)
		e.image = {}
	}
	img_chain_free(b, &e.chain)
	if e.pending_pixels != nil { delete(e.pending_pixels, b.allocator) }
	e.pending_pixels = nil
	e.is_streaming = false
	was_external := e.is_external
	e.is_external = false
	e.upload_dirty = false
	e.alive = false
	retire_tex_slot(b, h.idx)
	b.desc_dirty = true
	if was_external {
		// External AHB images are backed by AImage-owned buffers; drain the
		// GPU and free the retired VkImage before returning so the caller
		// can release its AImage safely.
		wait_all_fences(b)
		for s in 0..<MAX_IN_FLIGHT { b.slot_done_serials[s] = b.slot_serials[s] }
		retire_flush(b)
	}
}

texture_resolve :: proc(b: ^Backend, h: Tex_Handle) -> ^Tex_Entry {
	if int(h.idx) >= len(b.texs) { return nil }
	e := &b.texs[h.idx]
	if !e.alive || e.gen != h.gen { return nil }
	return e
}

// texture_create_streaming allocates one 1-mip RGBA16F GPU image and a
// reusable host-side staging slice for per-frame level-0 updates. The
// descriptor set is refreshed once here; updates never set desc_dirty.
texture_create_streaming :: proc(b: ^Backend, w, h: i32) -> (Tex_Handle, img.Tex_Error) {
	if w <= 0 || h <= 0 { return {}, .Bad_Desc }
	if w > max_dim(b) || h > max_dim(b) { return {}, .Too_Large }
	im, ierr := tex_image_create(b, w, h, .R16G16B16A16_SFLOAT, {.TRANSFER_DST, .SAMPLED}, 1)
	if ierr != .None { return {}, .Alloc_Failed }
	im.view = image_view(b, &im, {.COLOR}, 1)
	if im.view == 0 {
		image_free(b, &im)
		return {}, .Alloc_Failed
	}
	cb := begin_temp_cmd(b)
	img_barrier(b, cb, im.img, .UNDEFINED, .SHADER_READ_ONLY_OPTIMAL, {.COLOR}, 1,
		{.TOP_OF_PIPE}, {.FRAGMENT_SHADER}, {}, {.SHADER_READ})
	end_temp_cmd(b, cb)
	pending := make([]byte, int(w) * int(h) * 8, b.allocator)
	if pending == nil {
		image_free(b, &im)
		return {}, .Alloc_Failed
	}
	if room_err := texture_registry_ensure_slot_room(b); room_err != .None {
		delete(pending, b.allocator)
		image_free(b, &im)
		return {}, room_err
	}
	idx: u32
	if len(b.free_list) > 0 {
		idx = pop(&b.free_list)
	} else {
		if len(b.texs) >= int(max_user_textures(b)) {
			delete(pending, b.allocator)
			image_free(b, &im)
			return {}, .Too_Large
		}
		idx = u32(len(b.texs))
		append(&b.texs, Tex_Entry{})
	}
	e := &b.texs[idx]
	gen := e.gen + 1
	if gen == 0 { gen = 1 }
	e.gen = gen
	e.chain = img.Mip_Chain{w = w, h = h, levels = 1, data = nil}
	e.gpu_bytes = len(pending)
	e.image = im
	e.alive = true
	e.is_canvas = false
	e.is_streaming = true
	e.canvas_idx = -1
	e.pending_pixels = pending
	e.upload_dirty = false
	e.content_epoch += 1
	b.tex_bytes_used += len(pending)
	b.desc_dirty = true
	return Tex_Handle{idx, gen}, .None
}

// texture_update_linear copies a linear premultiplied RGBA16F level-0
// frame (w*h*8 bytes) into a streaming texture's host staging slice and
// marks it for the next render_frame_to in-frame upload. No heap
// allocation occurs; length or handle mismatch returns .Bad_Desc.
texture_update_linear :: proc(b: ^Backend, h: Tex_Handle, rgba16f: []byte) -> img.Tex_Error {
	e := texture_resolve(b, h)
	if e == nil || !e.is_streaming { return .Bad_Desc }
	need := int(e.chain.w) * int(e.chain.h) * 8
	if len(rgba16f) != need { return .Bad_Desc }
	copy(e.pending_pixels, rgba16f)
	e.upload_dirty = true
	e.content_epoch += 1
	return .None
}

// upload_streaming_textures stages dirty streaming textures during the
// render frame's staging window and schedules their copy barriers.
upload_streaming_textures :: proc(b: ^Backend) {
	for i in 0..<len(b.texs) {
		e := &b.texs[i]
		if !e.alive || !e.is_streaming || !e.upload_dirty { continue }
		off := stage_bytes(b, e.pending_pixels)
		if off < 0 { continue }
		region := vk.BufferImageCopy{
			bufferOffset = vk.DeviceSize(off),
			imageSubresource = {aspectMask = {.COLOR}, mipLevel = 0, baseArrayLayer = 0, layerCount = 1},
			imageExtent = {u32(e.chain.w), u32(e.chain.h), 1},
		}
		append(&b.staging_pending, Pending_Copy{kind = .Image_Streaming, src_off = off, image = e.image.img, region = region})
		e.upload_dirty = false
	}
}

upload_mip_level :: proc(b: ^Backend, im: vk.Image, lv: u32, data: []byte, w, h: i32) {
	if len(data) == 0 { return }
	off := stage_bytes(b, data)
	if off < 0 { return }
	region := vk.BufferImageCopy{
		bufferOffset = vk.DeviceSize(off),
		imageSubresource = {aspectMask = {.COLOR}, mipLevel = lv, baseArrayLayer = 0, layerCount = 1},
		imageExtent = {u32(w), u32(h), 1},
	}
	append(&b.staging_pending, Pending_Copy{kind = .Image_Mip, src_off = off, image = im, region = region})
}

upload_subrect :: proc(b: ^Backend, im: ^Vk_Image, data: []byte, img_w, dx, dy, w, h: i32) {
	if w <= 0 || h <= 0 || len(data) == 0 { return }
	off := stage_bytes(b, data)
	if off < 0 { return }
	region := vk.BufferImageCopy{
		bufferRowLength = u32(img_w),
		imageSubresource = {aspectMask = {.COLOR}, mipLevel = 0, baseArrayLayer = 0, layerCount = 1},
		imageOffset = {dx, dy, 0},
		imageExtent = {u32(w), u32(h), 1},
	}
	append(&b.staging_pending, Pending_Copy{kind = .Image_GENERAL, src_off = off, image = im.img, region = region})
}

// --- glyph atlas -----------------------------------------------------------

ensure_glyph_atlas :: proc(b: ^Backend, cache: ^t.Cache) -> bool {
	if cache.atlas_alpha == nil { return false }
	if cache.atlas_w <= 0 || cache.atlas_h <= 0 { return false }
	dims_changed := b.glyph_alpha_img.img == 0 || b.glyph_atlas_w != cache.atlas_w || b.glyph_atlas_h != cache.atlas_h
	if dims_changed {
		wait_all_fences(b)
		image_free(b, &b.glyph_alpha_img)
		image_free(b, &b.glyph_color_img)
		b.glyph_atlas_w = cache.atlas_w
		b.glyph_atlas_h = cache.atlas_h
		ai, aerr := tex_image_create(b, cache.atlas_w, cache.atlas_h, .R8_UNORM, {.TRANSFER_DST, .SAMPLED}, 1)
		if aerr != .None { b.glyph_atlas_w = 0; b.glyph_atlas_h = 0; return false }
		b.glyph_alpha_img = ai
		b.glyph_alpha_img.view = image_view(b, &ai, {.COLOR}, 1)
		if b.glyph_alpha_img.view == 0 { image_free(b, &b.glyph_alpha_img); return false }
		cb := begin_temp_cmd(b)
		img_barrier(b, cb, ai.img, .UNDEFINED, .GENERAL, {.COLOR}, 1, {.TOP_OF_PIPE}, {.TRANSFER}, {}, {.TRANSFER_WRITE})
		end_temp_cmd(b, cb)
		b.glyph_uploaded_count = 0
		b.glyph_up_y = 0
		b.glyph_alpha_row_y = 0
		b.glyph_color_up_y = 0
		b.glyph_color_row_y = 0
		b.glyph_atlas_epoch += 1
		b.desc_dirty = true
	}
	if cache.atlas_color != nil && b.glyph_color_img.img == 0 {
		// premultiplied sRGB-encoded bytes; the shader un-premultiplies in
		// the encoded domain and decodes explicitly (matches the Rust
		// colour-atlas contract, filtered as UNORM so alpha stays linear)
		ci, cerr := tex_image_create(b, cache.atlas_w, cache.atlas_h, .R8G8B8A8_UNORM, {.TRANSFER_DST, .SAMPLED}, 1)
		if cerr == .None {
			b.glyph_color_img = ci
			b.glyph_color_img.view = image_view(b, &ci, {.COLOR}, 1)
			if b.glyph_color_img.view != 0 {
				cb := begin_temp_cmd(b)
				img_barrier(b, cb, ci.img, .UNDEFINED, .GENERAL, {.COLOR}, 1, {.TOP_OF_PIPE}, {.TRANSFER}, {}, {.TRANSFER_WRITE})
				end_temp_cmd(b, cb)
				b.glyph_color_up_y = 0
				b.glyph_color_row_y = 0
				b.glyph_atlas_epoch += 1
				b.desc_dirty = true
			} else {
				image_free(b, &b.glyph_color_img)
			}
		}
	}
	return b.glyph_alpha_img.img != 0 && b.glyph_alpha_img.view != 0
}

upload_glyphs :: proc(b: ^Backend, cache: ^t.Cache) {
	if !ensure_glyph_atlas(b, cache) { return }
	if b.glyph_alpha_reset_gen != cache.alpha_reset_gen {
		b.glyph_up_y = 0
		b.glyph_alpha_row_y = 0
		b.glyph_alpha_reset_gen = cache.alpha_reset_gen
		b.glyph_uploaded_count = 0
	}
	if b.glyph_color_reset_gen != cache.color_reset_gen {
		b.glyph_color_up_y = 0
		b.glyph_color_row_y = 0
		b.glyph_color_reset_gen = cache.color_reset_gen
		b.glyph_uploaded_count = 0
	}
	y1_a := cache.atlas_cursor_y + cache.atlas_row_h
	if y1_a > cache.atlas_h { y1_a = cache.atlas_h }
	y1_c := cache.color_cursor_y + cache.color_row_h
	if y1_c > cache.atlas_h { y1_c = cache.atlas_h }
	has_color := cache.atlas_color != nil && b.glyph_color_img.img != 0
	need_alpha := int(b.glyph_uploaded_count) < len(cache.glyphs) || b.glyph_up_y < y1_a
	need_color := has_color && (int(b.glyph_uploaded_count) < len(cache.glyphs) || b.glyph_color_up_y < y1_c)
	if !need_alpha && !need_color { return }
	w := cache.atlas_w
	if need_alpha {
		// Start from the top of the previously active row so glyphs packed into
		// its remaining horizontal space before wrapping to a new row are uploaded.
		y0 := min(b.glyph_alpha_row_y, cache.atlas_cursor_y)
		if y1_a > y0 {
			alpha := cache.atlas_alpha[y0*w : y1_a*w]
			upload_subrect(b, &b.glyph_alpha_img, alpha, w, 0, y0, w, y1_a-y0)
		}
		b.glyph_up_y = y1_a
		b.glyph_alpha_row_y = cache.atlas_cursor_y
	}
	if need_color {
		y0 := min(b.glyph_color_row_y, cache.color_cursor_y)
		if y1_c > y0 {
			color := cache.atlas_color[y0*w*4 : y1_c*w*4]
			upload_subrect(b, &b.glyph_color_img, color, w, 0, y0, w, y1_c-y0)
		}
		b.glyph_color_up_y = y1_c
		b.glyph_color_row_y = cache.color_cursor_y
	}
	b.glyph_uploaded_count = len(cache.glyphs)
	b.glyph_atlas_epoch += 1
}
