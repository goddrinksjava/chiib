package vk_backend

// Vulkan shader modules, descriptor layouts/pools, backend resources,
// effect scratch targets, and offscreen scene target recreation.

import "core:log"
import vk "vendor:vulkan"
import r "chiib:render"
import t "chiib:text"

// --- shader modules ----------------------------------------------------------

SHADER_RECT_VERT :: #load("shaders/rect.vert.spv", []u8)
SHADER_RECT_FRAG :: #load("shaders/rect.frag.spv", []u8)
SHADER_TEXT_VERT :: #load("shaders/text.vert.spv", []u8)
SHADER_TEXT_FRAG :: #load("shaders/text.frag.spv", []u8)
SHADER_IMAGE_VERT :: #load("shaders/image.vert.spv", []u8)
SHADER_IMAGE_FRAG :: #load("shaders/image.frag.spv", []u8)
SHADER_IMAGE_YCBCR_FRAG :: #load("shaders/image_ycbcr.frag.spv", []u8)
SHADER_PATH_VERT :: #load("shaders/path.vert.spv", []u8)
SHADER_PATH_FRAG :: #load("shaders/path.frag.spv", []u8)
SHADER_COMP_VERT :: #load("shaders/comp.vert.spv", []u8)
SHADER_COMP_FRAG :: #load("shaders/comp.frag.spv", []u8)
SHADER_EFFECT_VERT :: #load("shaders/effect.vert.spv", []u8)
SHADER_GRAD_FRAG :: #load("shaders/grad.frag.spv", []u8)
SHADER_BLUR_FRAG :: #load("shaders/blur.frag.spv", []u8)

make_shader_module :: proc(b: ^Backend, spirv: []u8) -> vk.ShaderModule {
	ci := vk.ShaderModuleCreateInfo{sType = .SHADER_MODULE_CREATE_INFO, codeSize = len(spirv), pCode = transmute([^]u32)raw_data(spirv)}
	m: vk.ShaderModule
	if b.disp.CreateShaderModule(b.device, &ci, nil, &m) != .SUCCESS {
		b.errors += 1
		return 0
	}
	return m
}

// --- backend resources -------------------------------------------------------

sampler_variant :: proc(b: ^Backend, address: r.Address_Mode, nearest: bool) -> vk.Sampler {
	idx := int(address) * 2 + (nearest ? 1 : 0)
	if b.sampler_variants[idx] == 0 {
		b.sampler_variants[idx] = make_sampler(b, address, nearest)
	}
	return b.sampler_variants[idx]
}

backend_resources :: proc(b: ^Backend) -> Error {
	b.canvases.allocator = b.allocator
	b.custom_shaders.allocator = b.allocator
	b.bake_effect_heads.allocator = b.allocator
	b.bake_grads.allocator = b.allocator
	b.effect_runs.allocator = b.allocator
	tess_scratch_init(&b.tess_scratch, b.allocator)
	tess_cache_init(&b.tess_cache, b.allocator)
	b.bake_path_batches.allocator = b.allocator
	b.path_batch_ranges.allocator = b.allocator
	b.submit_cleared.allocator = b.allocator
	// shader modules
	b.shaders[0] = make_shader_module(b, SHADER_RECT_VERT)
	b.shaders[1] = make_shader_module(b, SHADER_RECT_FRAG)
	b.shaders[2] = make_shader_module(b, SHADER_TEXT_VERT)
	b.shaders[3] = make_shader_module(b, SHADER_TEXT_FRAG)
	b.shaders[4] = make_shader_module(b, SHADER_IMAGE_VERT)
	b.shaders[5] = make_shader_module(b, SHADER_IMAGE_FRAG)
	b.path_vert = make_shader_module(b, SHADER_PATH_VERT)
	b.path_frag = make_shader_module(b, SHADER_PATH_FRAG)
	b.comp_vert = make_shader_module(b, SHADER_COMP_VERT)
	b.comp_frag = make_shader_module(b, SHADER_COMP_FRAG)
	b.blit_pipe_shader = b.comp_frag
	b.effect_vert = make_shader_module(b, SHADER_EFFECT_VERT)
	b.grad_frag = make_shader_module(b, SHADER_GRAD_FRAG)
	b.blur_frag = make_shader_module(b, SHADER_BLUR_FRAG)

	// synchronous helper command pool (uploads/readback)
	cpci := vk.CommandPoolCreateInfo{sType = .COMMAND_POOL_CREATE_INFO, queueFamilyIndex = b.qfamily, flags = {.RESET_COMMAND_BUFFER}}
	if b.disp.CreateCommandPool(b.device, &cpci, nil, &b.temp_pool) != .SUCCESS { return .Out_Of_Memory }
	cbi := vk.CommandBufferAllocateInfo{sType = .COMMAND_BUFFER_ALLOCATE_INFO, commandPool = b.temp_pool, level = .PRIMARY, commandBufferCount = 1}
	if b.disp.AllocateCommandBuffers(b.device, &cbi, &b.temp_buf) != .SUCCESS { return .Out_Of_Memory }

	// MAX_IN_FLIGHT frame slots: one command pool/buffer + fence each.
	// Fences start SIGNALED so the first use of a slot never blocks.
	fi := vk.FenceCreateInfo{sType = .FENCE_CREATE_INFO, flags = {.SIGNALED}}
	for slot in 0..<MAX_IN_FLIGHT {
		if b.disp.CreateCommandPool(b.device, &cpci, nil, &b.cmd_pools[slot]) != .SUCCESS { return .Out_Of_Memory }
		scbi := vk.CommandBufferAllocateInfo{sType = .COMMAND_BUFFER_ALLOCATE_INFO, commandPool = b.cmd_pools[slot], level = .PRIMARY, commandBufferCount = 1}
		if b.disp.AllocateCommandBuffers(b.device, &scbi, &b.cmd_bufs[slot]) != .SUCCESS { return .Out_Of_Memory }
		if b.disp.CreateFence(b.device, &fi, nil, &b.fences[slot]) != .SUCCESS { return .Out_Of_Memory }
	}

	// descriptor layouts per tag (+ composite + effect/custom)
	b.desc_layouts[0] = layout_rect(b)
	b.desc_layouts[1] = layout_text(b)
	b.desc_layouts[2] = layout_image(b)
	b.desc_layouts[3] = layout_path(b)
	b.comp_layout = layout_comp(b)
	b.effect_layout = layout_effect(b)
	b.effect_pipe_layout = effect_pipe_layout_create(b)
	b.ycbcr_sigs.allocator = b.allocator
	when ODIN_PLATFORM_SUBTARGET == .Android {
		if b.has_ahb_import {
			b.ycbcr_frag = make_shader_module(b, SHADER_IMAGE_YCBCR_FRAG)
		}
	}

	// Main pool for non-texture sets; inst_sets[2] owns its dedicated pool
	// (tex_desc_pool) so the bindless array capacity can grow independently.
	sizes := [5]vk.DescriptorPoolSize{
		{type = .STORAGE_BUFFER, descriptorCount = 8},
		{type = .SAMPLER, descriptorCount = 16},
		{type = .COMBINED_IMAGE_SAMPLER, descriptorCount = 64},
		{type = .UNIFORM_TEXEL_BUFFER, descriptorCount = 16},
		{type = .UNIFORM_BUFFER_DYNAMIC, descriptorCount = 128},
	}
	pci := vk.DescriptorPoolCreateInfo{
		sType = .DESCRIPTOR_POOL_CREATE_INFO,
		maxSets = 64,
		poolSizeCount = 5,
		pPoolSizes = &sizes[0],
		flags = {.FREE_DESCRIPTOR_SET},
	}
	if b.has_update_after_bind { pci.flags += {.UPDATE_AFTER_BIND} }
	if b.disp.CreateDescriptorPool(b.device, &pci, nil, &b.desc_pool) != .SUCCESS {
		log.errorf("[chiib/vk] CreateDescriptorPool(main) failed")
		return .Out_Of_Memory
	}
	b.desc_pools.allocator = b.allocator
	b.retire_queue.allocator = b.allocator
	append(&b.desc_pools, b.desc_pool)
	if err := effect_init_sets(b); err != .None {
		log.errorf("[chiib/vk] effect_init_sets failed: %v", err)
		return err
	}

	if err := staging_ring_init(b); err != .None {
		log.errorf("[chiib/vk] staging_ring_init failed: %v", err)
		return err
	}

	// dummy 1x1 texture (all unused tex slots point here)
	{
		dummy, derr := tex_image_create(b, 1, 1, .R8G8B8A8_UNORM, {.TRANSFER_DST, .SAMPLED}, 1)
		if derr != .None {
			log.errorf("[chiib/vk] dummy tex_image_create failed: %v", derr)
			return .Out_Of_Memory
		}
		b.dummy_img = dummy
		white := [4]u8{255, 255, 255, 255}
		upload_image_bytes(b, &b.dummy_img, white[:], 1, 1, 1, 4)
		b.dummy_img.view = image_view(b, &b.dummy_img, {.COLOR}, 1)
	}
	// glyph/clip atlases created lazily on first text/clip use

	b.scene_pass_clear = make_render_pass(b, b.scene_fmt, .CLEAR, .UNDEFINED, .SHADER_READ_ONLY_OPTIMAL)
	b.scene_pass_partial_clear = make_render_pass(b, b.scene_fmt, .CLEAR, .SHADER_READ_ONLY_OPTIMAL, .SHADER_READ_ONLY_OPTIMAL)
	b.scene_pass = make_render_pass(b, b.scene_fmt, .LOAD, .COLOR_ATTACHMENT_OPTIMAL, .SHADER_READ_ONLY_OPTIMAL)
	b.blur_pass = make_render_pass(b, b.scene_fmt, .DONT_CARE, .SHADER_READ_ONLY_OPTIMAL, .SHADER_READ_ONLY_OPTIMAL)
	if b.scene_pass == 0 || b.scene_pass_clear == 0 || b.scene_pass_partial_clear == 0 || b.blur_pass == 0 { return .Out_Of_Memory }

	// persistent sets per tag; the image set comes from its dedicated pool
	// so its variable descriptor count can grow without touching the others
	for i in 0..<4 {
		if i == 2 { continue }
		ai := vk.DescriptorSetAllocateInfo{sType = .DESCRIPTOR_SET_ALLOCATE_INFO, descriptorPool = b.desc_pool, descriptorSetCount = 1, pSetLayouts = &b.desc_layouts[i]}
		if res := b.disp.AllocateDescriptorSets(b.device, &ai, &b.inst_sets[i]); res != .SUCCESS {
			log.errorf("[chiib/vk] AllocateDescriptorSets(inst_sets[%d]) failed: %v", i, res)
			return .Out_Of_Memory
		}
	}
	{
		image_set, image_pool, image_err := tex_desc_set_alloc(b, b.tex_capacity)
		if image_err != .None {
			log.errorf("[chiib/vk] tex_desc_set_alloc(cap=%d, uab=%v, var=%v) failed: %v", b.tex_capacity, b.has_update_after_bind, b.has_variable_descriptor_count, image_err)
			return image_err
		}
		b.inst_sets[2] = image_set
		b.tex_desc_pool = image_pool
	}
	{
		ai := vk.DescriptorSetAllocateInfo{sType = .DESCRIPTOR_SET_ALLOCATE_INFO, descriptorPool = b.desc_pool, descriptorSetCount = 1, pSetLayouts = &b.comp_layout}
		if b.disp.AllocateDescriptorSets(b.device, &ai, &b.comp_set) != .SUCCESS { return .Out_Of_Memory }
	}
	{
		ai := vk.DescriptorSetAllocateInfo{sType = .DESCRIPTOR_SET_ALLOCATE_INFO, descriptorPool = b.desc_pool, descriptorSetCount = 1, pSetLayouts = &b.desc_layouts[3]}
		if b.disp.AllocateDescriptorSets(b.device, &ai, &b.clip_dummy_set) != .SUCCESS { return .Out_Of_Memory }
	}
	mark_effect_sets_dirty(b)
	// Bind dummy fallback views/samplers before lazy atlas creation.
	{
		smp := sampler_variant(b, .Clamp_To_Edge, false)
		desc_write_image(b, b.inst_sets[0], 0, .COMBINED_IMAGE_SAMPLER, b.dummy_img.view, smp, .SHADER_READ_ONLY_OPTIMAL)
		desc_write_image(b, b.inst_sets[1], 0, .COMBINED_IMAGE_SAMPLER, b.dummy_img.view, smp, .SHADER_READ_ONLY_OPTIMAL)
		desc_write_image(b, b.inst_sets[1], 1, .COMBINED_IMAGE_SAMPLER, b.dummy_img.view, smp, .SHADER_READ_ONLY_OPTIMAL)
		desc_write_image(b, b.inst_sets[1], 2, .COMBINED_IMAGE_SAMPLER, b.dummy_img.view, smp, .SHADER_READ_ONLY_OPTIMAL)
		desc_write_image(b, b.inst_sets[3], 1, .COMBINED_IMAGE_SAMPLER, b.dummy_img.view, smp, .SHADER_READ_ONLY_OPTIMAL)
		desc_write_image(b, b.clip_dummy_set, 1, .COMBINED_IMAGE_SAMPLER, b.dummy_img.view, smp, .SHADER_READ_ONLY_OPTIMAL)
		desc_write_image(b, b.comp_set, 0, .COMBINED_IMAGE_SAMPLER, b.dummy_img.view, smp, .SHADER_READ_ONLY_OPTIMAL)
	}
	b.desc_dirty = true
	refresh_descriptors(b)
	return .None
}

// upload_image_bytes stages raw texel bytes into an image (level 0
// region = whole image). Synchronous (temp command buffer).
upload_image_bytes :: proc(b: ^Backend, im: ^Vk_Image, data: []byte, w, h, pitch_bytes, _bpp: i32) {
	_ = pitch_bytes
	_ = _bpp
	if len(data) == 0 { return }
	staging_acquire_external(b)
	off := stage_bytes(b, data)
	if off < 0 { return }
	region := vk.BufferImageCopy{
		bufferOffset = vk.DeviceSize(off),
		imageSubresource = {aspectMask = {.COLOR}, mipLevel = 0, baseArrayLayer = 0, layerCount = 1},
		imageOffset = {},
		imageExtent = {u32(w), u32(h), 1},
	}
	append(&b.staging_pending, Pending_Copy{kind = .Image_Mip, src_off = off, image = im.img, region = region})
	flush_staging_pending(b)
}

layout_binding :: proc(binding: u32, ty: vk.DescriptorType, stage: vk.ShaderStageFlags, count: u32 = 1) -> vk.DescriptorSetLayoutBinding {
	return vk.DescriptorSetLayoutBinding{binding = binding, descriptorType = ty, descriptorCount = count, stageFlags = stage}
}

layout_create :: proc(b: ^Backend, bindings: []vk.DescriptorSetLayoutBinding) -> vk.DescriptorSetLayout {
	ci := vk.DescriptorSetLayoutCreateInfo{sType = .DESCRIPTOR_SET_LAYOUT_CREATE_INFO, bindingCount = u32(len(bindings)), pBindings = raw_data(bindings)}
	l: vk.DescriptorSetLayout
	b.disp.CreateDescriptorSetLayout(b.device, &ci, nil, &l)
	return l
}

FRAG :: vk.ShaderStageFlags{.FRAGMENT}
VERT :: vk.ShaderStageFlags{.VERTEX}

layout_rect :: proc(b: ^Backend) -> vk.DescriptorSetLayout {
	bs := [1]vk.DescriptorSetLayoutBinding{
		layout_binding(0, .COMBINED_IMAGE_SAMPLER, FRAG),
	}
	return layout_create(b, bs[:])
}
layout_text :: proc(b: ^Backend) -> vk.DescriptorSetLayout {
	bs := [3]vk.DescriptorSetLayoutBinding{
		layout_binding(0, .COMBINED_IMAGE_SAMPLER, FRAG),
		layout_binding(1, .COMBINED_IMAGE_SAMPLER, FRAG),
		layout_binding(2, .COMBINED_IMAGE_SAMPLER, FRAG),
	}
	return layout_create(b, bs[:])
}
layout_image :: proc(b: ^Backend) -> vk.DescriptorSetLayout {
	// Variable descriptor count must be the highest binding number in the
	// set (VUID-VkDescriptorSetLayoutBindingFlagsCreateInfo-pBindingFlags-03004).
	smp_b := vk.DescriptorSetLayoutBinding{
		binding = 1, descriptorType = .SAMPLER, descriptorCount = 6,
		stageFlags = FRAG,
	}
	tex_b := vk.DescriptorSetLayoutBinding{
		binding = 2, descriptorType = .SAMPLED_IMAGE, descriptorCount = b.tex_limit,
		stageFlags = FRAG,
	}
	bs := [3]vk.DescriptorSetLayoutBinding{
		layout_binding(0, .COMBINED_IMAGE_SAMPLER, FRAG),
		smp_b,
		tex_b,
	}
	ci := vk.DescriptorSetLayoutCreateInfo{
		sType = .DESCRIPTOR_SET_LAYOUT_CREATE_INFO,
		bindingCount = 3,
		pBindings = &bs[0],
	}
	flags := [3]vk.DescriptorBindingFlags{}
	flags[2] = {.PARTIALLY_BOUND}
	if b.has_update_after_bind {
		ci.flags = {.UPDATE_AFTER_BIND_POOL}
		flags[2] += {.UPDATE_AFTER_BIND}
	}
	if texture_variable_count_enabled(b) {
		flags[2] += {.VARIABLE_DESCRIPTOR_COUNT}
	}
	bflag := vk.DescriptorSetLayoutBindingFlagsCreateInfo{
		sType = .DESCRIPTOR_SET_LAYOUT_BINDING_FLAGS_CREATE_INFO,
		bindingCount = 3,
		pBindingFlags = &flags[0],
	}
	ci.pNext = &bflag
	l: vk.DescriptorSetLayout
	b.disp.CreateDescriptorSetLayout(b.device, &ci, nil, &l)
	return l
}
layout_path :: proc(b: ^Backend) -> vk.DescriptorSetLayout {
	bs := [1]vk.DescriptorSetLayoutBinding{
		layout_binding(1, .COMBINED_IMAGE_SAMPLER, FRAG),
	}
	return layout_create(b, bs[:])
}
layout_comp :: proc(b: ^Backend) -> vk.DescriptorSetLayout {
	bs := [1]vk.DescriptorSetLayoutBinding{
		layout_binding(0, .COMBINED_IMAGE_SAMPLER, FRAG),
	}
	return layout_create(b, bs[:])
}


mark_effect_sets_dirty :: proc(b: ^Backend) {
	for slot in 0..<MAX_IN_FLIGHT { b.effect_sets_dirty[slot] = true }
}

// alloc_desc_set allocates one descriptor set from the growable pool list,
// appending a new pool if all existing pools are exhausted.
alloc_desc_set :: proc(b: ^Backend, layout: vk.DescriptorSetLayout) -> (vk.DescriptorSet, vk.DescriptorPool, Error) {
	lay := layout
	for i := len(b.desc_pools) - 1; i >= 0; i -= 1 {
		pool := b.desc_pools[i]
		ds: vk.DescriptorSet
		ai := vk.DescriptorSetAllocateInfo{
			sType = .DESCRIPTOR_SET_ALLOCATE_INFO,
			descriptorPool = pool,
			descriptorSetCount = 1,
			pSetLayouts = &lay,
		}
		res := b.disp.AllocateDescriptorSets(b.device, &ai, &ds)
		if res == .SUCCESS { return ds, pool, .None }
		if res != .ERROR_OUT_OF_POOL_MEMORY && res != .ERROR_FRAGMENTED_POOL { return 0, 0, .Out_Of_Memory }
	}
	sizes := [4]vk.DescriptorPoolSize{
		{type = .COMBINED_IMAGE_SAMPLER, descriptorCount = 128},
		{type = .UNIFORM_BUFFER_DYNAMIC, descriptorCount = 256},
		{type = .SAMPLED_IMAGE, descriptorCount = 64},
		{type = .SAMPLER, descriptorCount = 32},
	}
	pci := vk.DescriptorPoolCreateInfo{
		sType = .DESCRIPTOR_POOL_CREATE_INFO,
		maxSets = 64,
		poolSizeCount = 4,
		pPoolSizes = &sizes[0],
		flags = {.FREE_DESCRIPTOR_SET},
	}
	if b.has_update_after_bind { pci.flags += {.UPDATE_AFTER_BIND} }
	new_pool: vk.DescriptorPool
	if b.disp.CreateDescriptorPool(b.device, &pci, nil, &new_pool) != .SUCCESS { return 0, 0, .Out_Of_Memory }
	append(&b.desc_pools, new_pool)
	ds: vk.DescriptorSet
	ai := vk.DescriptorSetAllocateInfo{
		sType = .DESCRIPTOR_SET_ALLOCATE_INFO,
		descriptorPool = new_pool,
		descriptorSetCount = 1,
		pSetLayouts = &lay,
	}
	if b.disp.AllocateDescriptorSets(b.device, &ai, &ds) != .SUCCESS { return 0, 0, .Out_Of_Memory }
	return ds, new_pool, .None
}


// free_effect_scratch releases the shared full-resolution backdrop
// snapshot and blur scratch targets (recreated lazily on demand).
free_effect_scratch :: proc(b: ^Backend) {
	if b == nil || b.device == nil { return }
	if b.blur_tmp_fb != 0 {
		b.disp.DestroyFramebuffer(b.device, b.blur_tmp_fb, nil)
		b.blur_tmp_fb = 0
	}
	image_free(b, &b.snapshot)
	image_free(b, &b.blur_tmp)
	b.snapshot_inited = false
	mark_effect_sets_dirty(b)
}

// ensure_effect_scratch lazily allocates the shared RGBA16F snapshot
// and blur scratch targets at (w, h) when a frame actually uses
// Backdrop_Blur or a backdrop-reading custom shader.
ensure_effect_scratch :: proc(b: ^Backend, w, h: i32) -> bool {
	if b == nil || b.device == nil || w <= 0 || h <= 0 { return false }
	if b.snapshot.img != 0 && b.blur_tmp.img != 0 && b.blur_tmp_fb != 0 &&
		b.snapshot.w == w && b.snapshot.h == h {
		return true
	}
	wait_all_fences(b)
	free_effect_scratch(b)
	snap, serr := tex_image_create(b, w, h, b.scene_fmt, {.TRANSFER_DST, .SAMPLED}, 1)
	if serr == .None {
		snap.view = image_view(b, &snap, {.COLOR}, 1)
		if snap.view != 0 { b.snapshot = snap } else { image_free(b, &snap) }
	}
	bt, berr := tex_image_create(b, w, h, b.scene_fmt, {.COLOR_ATTACHMENT, .SAMPLED}, 1)
	if berr == .None {
		bt.view = image_view(b, &bt, {.COLOR}, 1)
		if bt.view != 0 { b.blur_tmp = bt } else { image_free(b, &bt) }
	}
	if b.snapshot.view != 0 && b.blur_tmp.view != 0 && b.blur_pass != 0 {
		fci := vk.FramebufferCreateInfo{
			sType = .FRAMEBUFFER_CREATE_INFO,
			renderPass = b.blur_pass,
			attachmentCount = 1,
			pAttachments = &b.blur_tmp.view,
			width = u32(w), height = u32(h), layers = 1,
		}
		if b.disp.CreateFramebuffer(b.device, &fci, nil, &b.blur_tmp_fb) != .SUCCESS { b.errors += 1 }
		if b.blur_tmp_fb != 0 {
			cb := begin_temp_cmd(b)
			img_barrier(b, cb, b.blur_tmp.img, .UNDEFINED, .SHADER_READ_ONLY_OPTIMAL, {.COLOR}, 1,
				{.TOP_OF_PIPE}, {.FRAGMENT_SHADER}, {}, {.SHADER_READ})
			end_temp_cmd(b, cb)
		} else {
			b.errors += 1
		}
	} else {
		b.errors += 1
	}
	mark_effect_sets_dirty(b)
	return b.blur_tmp_fb != 0
}

scene_recreate :: proc(b: ^Backend, w, h: i32) {
	if b.scene_w == w && b.scene_h == h && b.scene.img != 0 { return }
	// Shared scene/snapshot/blur targets may still be read by the other
	// in-flight frame slot; drain both before replacing them.
	wait_all_fences(b)
	if b.scene_fb != 0 { b.disp.DestroyFramebuffer(b.device, b.scene_fb, nil); b.scene_fb = 0 }
	free_effect_scratch(b)
	for i in 0..<len(b.blit_sets) { if b.blit_sets[i] != 0 { b.disp.FreeDescriptorSets(b.device, b.desc_pool, 1, &b.blit_sets[i]) } }
	clear(&b.blit_sets)
	for fb in b.layer_fbs { b.disp.DestroyFramebuffer(b.device, fb, nil) }
	clear(&b.layer_fbs)
	image_free(b, &b.scene)
	for &li in b.layers { image_free(b, &li) }
	clear(&b.layers)
	clear(&b.layer_views)
	im, err := tex_image_create(b, w, h, b.scene_fmt, {.COLOR_ATTACHMENT, .SAMPLED, .TRANSFER_SRC}, 1)
	if err != .None { b.errors += 1; return }
	b.scene = im
	b.scene.view = image_view(b, &im, {.COLOR}, 1)
	b.scene_w = w
	b.scene_h = h
	mark_effect_sets_dirty(b)
	b.desc_dirty = true
}

