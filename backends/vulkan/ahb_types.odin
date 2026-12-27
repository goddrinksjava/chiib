package vk_backend

// External-YCbCr texture support shared by all platforms (types/caches/
// pipelines); Android AHardwareBuffer import lives in ahb_android.odin.
// Each external format signature owns an immutable VkSamplerYcbcrConversion,
// immutable combined VkSampler, pipeline layout, and lazily-created pipelines
// for (blend, aliased) variants. External texture entries draw through their
// own image_ycbcr.frag shader and per-slot dedicated descriptor sets.

import vk "vendor:vulkan"
import r "chiib:render"

Ycbcr_Pipe :: struct {
	blend:   r.Blend_Mode,
	aliased: bool,
	pipe:    vk.Pipeline,
}

Ycbcr_Sig :: struct {
	external_format: u64,
	format:          vk.Format,
	ycbcr_model:     vk.SamplerYcbcrModelConversion,
	ycbcr_range:     vk.SamplerYcbcrRange,
	x_chroma:        vk.ChromaLocation,
	y_chroma:        vk.ChromaLocation,
	components:      vk.ComponentMapping,
	conversion:      vk.SamplerYcbcrConversion,
	sampler:         vk.Sampler,
	desc_layout:     vk.DescriptorSetLayout,
	pipe_layout:     vk.PipelineLayout,
	pipes:           [dynamic]Ycbcr_Pipe,
}

// ycbcr_layout_create builds the two-binding descriptor set layout used by
// image_ycbcr.frag: binding 0 = clip mask combined sampler, binding 1 =
// external-YCbCr combined sampler whose conversion sampler is immutable in
// the layout (Vulkan forbids binding a VkSamplerYcbcrConversion sampler
// dynamically; drivers bake the conversion from the immutable sampler).
ycbcr_layout_create :: proc(b: ^Backend, sampler: vk.Sampler) -> vk.DescriptorSetLayout {
	clip := layout_binding(0, .COMBINED_IMAGE_SAMPLER, FRAG)
	ext := layout_binding(1, .COMBINED_IMAGE_SAMPLER, FRAG)
	immutable := sampler
	ext.pImmutableSamplers = &immutable
	bs := [2]vk.DescriptorSetLayoutBinding{clip, ext}
	return layout_create(b, bs[:])
}

// ycbcr_pipeline_get returns (creating lazily) the dedicated external-YCbCr
// pipeline for signature `sig` and the given blend/aliased specialization.
ycbcr_pipeline_get :: proc(b: ^Backend, sig_idx: int, blend: r.Blend_Mode, aliased: bool, render_pass: vk.RenderPass) -> vk.Pipeline {
	if b == nil || sig_idx < 0 || sig_idx >= len(b.ycbcr_sigs) { return 0 }
	if b.ycbcr_frag == 0 || b.shaders[4] == 0 { return 0 }
	sig := &b.ycbcr_sigs[sig_idx]
	for p in sig.pipes {
		if p.blend == blend && p.aliased == aliased { return p.pipe }
	}
	spec_vals := [2]u32{u32(blend), aliased ? 1 : 0}
	spec_map := [2]vk.SpecializationMapEntry{{constantID = 0, offset = 0, size = 4}, {constantID = 1, offset = 4, size = 4}}
	spec_info := vk.SpecializationInfo{mapEntryCount = 2, pMapEntries = &spec_map[0], dataSize = 8, pData = &spec_vals[0]}
	vbinds: [2]vk.VertexInputBindingDescription
	vattrs: [10]vk.VertexInputAttributeDescription
	vi := vertex_input_for(.Image, &vbinds, &vattrs)
	pipe := create_graphics_pipeline(b, b.shaders[4], b.ycbcr_frag, &spec_info, &vi, blend_attachment_for(blend, b.has_dual_src_blend), sig.pipe_layout, render_pass)
	if pipe == 0 { return 0 }
	append(&sig.pipes, Ycbcr_Pipe{blend = blend, aliased = aliased, pipe = pipe})
	return pipe
}

// external_descriptor_write_slot updates one per-slot external descriptor
// set: binding 0 clip-mask atlas, binding 1 external image (the YCbCr
// conversion sampler is immutable in the set layout, so its sampler field
// must be VK_NULL_HANDLE). Caller ensures this slot's fence has completed.
external_descriptor_write_slot :: proc(b: ^Backend, e: ^Tex_Entry, slot: int) {
	if b == nil || e == nil || slot < 0 || slot >= MAX_IN_FLIGHT { return }
	ds := e.ext_desc[slot]
	if ds == 0 || e.image.view == 0 { return }
	if b.clip_atlas_img.view != 0 {
		desc_write_image(b, ds, 0, .COMBINED_IMAGE_SAMPLER, b.clip_atlas_img.view,
			sampler_variant(b, .Clamp_To_Edge, false), .GENERAL)
	} else {
		desc_write_image(b, ds, 0, .COMBINED_IMAGE_SAMPLER, b.dummy_img.view,
			sampler_variant(b, .Clamp_To_Edge, false), .SHADER_READ_ONLY_OPTIMAL)
	}
	desc_write_image(b, ds, 1, .COMBINED_IMAGE_SAMPLER, e.image.view, 0, .SHADER_READ_ONLY_OPTIMAL)
}

// refresh_external_descriptors_slot rewrites the active frame slot's
// external descriptor sets before the frame is baked. The slot's previous
// fence has completed, so the host descriptor update is not racing a
// pending command buffer.
refresh_external_descriptors_slot :: proc(b: ^Backend, slot: int) {
	if b == nil || slot < 0 || slot >= MAX_IN_FLIGHT { return }
	for i in 0..<len(b.texs) {
		e := &b.texs[i]
		if e.alive && e.is_external && e.ext_desc[slot] != 0 && e.image.view != 0 {
			external_descriptor_write_slot(b, e, slot)
		}
	}
}

// free_external_descriptors releases all per-slot descriptor sets of an
// external texture entry and zeroes the arrays. Safe on all platforms.
free_external_descriptors :: proc(b: ^Backend, descs: ^[MAX_IN_FLIGHT]vk.DescriptorSet, pools: ^[MAX_IN_FLIGHT]vk.DescriptorPool) {
	if b == nil || descs == nil || pools == nil { return }
	for s in 0..<MAX_IN_FLIGHT {
		if descs[s] != 0 && pools[s] != 0 {
			ds := descs[s]
			b.disp.FreeDescriptorSets(b.device, pools[s], 1, &ds)
		}
		descs[s] = 0
		pools[s] = 0
	}
}

// external_cache_retire queues every cached imported VkImage of an external
// entry for deferred retirement and clears the cache/current image copy.
// Caller must later drain and flush the retire queue before releasing any
// AImage that backed those buffers.
external_cache_retire :: proc(b: ^Backend, e: ^Tex_Entry) {
	if b == nil || e == nil { return }
	for &ce in e.ext_cache {
		if ce.image.img != 0 || ce.image.mem != 0 || ce.image.view != 0 {
			retire_image(b, ce.image)
		}
	}
	delete(e.ext_cache)
	e.ext_cache = {}
	e.image = {}
}

// external_cache_free frees every cached external VkImage immediately; used
// at backend teardown after device idle.
external_cache_free :: proc(b: ^Backend, e: ^Tex_Entry) {
	if b == nil || e == nil { return }
	for &ce in e.ext_cache {
		image_free(b, &ce.image)
	}
	delete(e.ext_cache)
	e.ext_cache = {}
	e.image = {}
}

// ahb_import_supported reports whether this device can import external
// YCbCr AHardwareBuffers into ui.texture() (Android AHB extension +
// samplerYcbcrConversion enabled).
ahb_import_supported :: proc(b: ^Backend) -> bool {
	return b != nil && b.has_ahb_import && b.has_ycbcr && b.ycbcr_frag != 0
}

// ahb_ycbcr_deinit destroys cached signature conversions, samplers,
// descriptor layouts, pipeline layouts and pipelines. Safe on all
// platforms (no-op when no signatures were created). Caller has already
// destroyed ordinary pipelines and waited device idle.
ahb_ycbcr_deinit :: proc(b: ^Backend) {
	if b == nil || b.device == nil { return }
	for &sig in b.ycbcr_sigs {
		for p in sig.pipes {
			if p.pipe != 0 { b.disp.DestroyPipeline(b.device, p.pipe, nil) }
		}
		delete(sig.pipes)
		if sig.pipe_layout != 0 { b.disp.DestroyPipelineLayout(b.device, sig.pipe_layout, nil) }
		if sig.desc_layout != 0 { b.disp.DestroyDescriptorSetLayout(b.device, sig.desc_layout, nil) }
		if sig.sampler != 0 { b.disp.DestroySampler(b.device, sig.sampler, nil) }
		if sig.conversion != 0 && b.disp.DestroySamplerYcbcrConversion != nil {
			b.disp.DestroySamplerYcbcrConversion(b.device, sig.conversion, nil)
		}
	}
	delete(b.ycbcr_sigs)
	b.ycbcr_sigs = {}
}
