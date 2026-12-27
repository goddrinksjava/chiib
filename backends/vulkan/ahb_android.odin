#+build linux:android

package vk_backend

// Zero-copy Android AHardwareBuffer -> Vulkan external-memory YCbCr
// import. Queries vkGetAndroidHardwareBufferPropertiesANDROID, caches one
// VkSamplerYcbcrConversion + immutable combined VkSampler + descriptor set
// layout + pipeline layout/pipelines per external-format signature, and
// imports the AHB into a VkImage + dedicated VkDeviceMemory via
// VkImportAndroidHardwareBufferInfoANDROID.

import "core:sys/android"
import vk "vendor:vulkan"
import img "chiib:images"

// VK_QUEUE_FAMILY_FOREIGN_EXT (~2U). The Odin vendor binding currently
// defines the constant as 2 instead of 0xFFFFFFFD, so spell it out here.
@(private = "file")
QUEUE_FAMILY_FOREIGN :: u32(0xFFFFFFFD)

// AImageReader PRIVATE pools at most 8 buffers; cache one imported VkImage
// per recycled AHardwareBuffer handle to avoid per-frame import churn.
AHB_CACHE_MAX :: 8

AHB_Import_Result :: struct {
	props: vk.AndroidHardwareBufferPropertiesANDROID,
	fmt:   vk.AndroidHardwareBufferFormatPropertiesANDROID,
	w, h:  i32,
}


@(private = "file")
query_ahb :: proc(b: ^Backend, ahb: rawptr) -> (out: AHB_Import_Result, ok: bool) {
	if b == nil || b.disp.GetAndroidHardwareBufferPropertiesANDROID == nil || ahb == nil { return out, false }
	out.fmt = vk.AndroidHardwareBufferFormatPropertiesANDROID{
		sType = .ANDROID_HARDWARE_BUFFER_FORMAT_PROPERTIES_ANDROID,
	}
	out.props = vk.AndroidHardwareBufferPropertiesANDROID{
		sType = .ANDROID_HARDWARE_BUFFER_PROPERTIES_ANDROID,
		pNext = &out.fmt,
	}
	res := b.disp.GetAndroidHardwareBufferPropertiesANDROID(b.device, cast(^vk.AHardwareBuffer)ahb, &out.props)
	if res != .SUCCESS { return out, false }
	desc: android.AHardwareBuffer_Desc
	android.AHardwareBuffer_describe(cast(^android.AHardwareBuffer)ahb, &desc)
	out.w = i32(desc.width)
	out.h = i32(desc.height)
	if out.w <= 0 || out.h <= 0 { return out, false }
	if out.fmt.externalFormat == 0 { return out, false }
	if !(.SAMPLED_IMAGE in out.fmt.formatFeatures) { return out, false }
	return out, true
}

@(private = "file")
sig_matches :: proc(sig: ^Ycbcr_Sig, fp: ^vk.AndroidHardwareBufferFormatPropertiesANDROID) -> bool {
	return sig.external_format == fp.externalFormat &&
		sig.format == fp.format &&
		sig.ycbcr_model == fp.suggestedYcbcrModel &&
		sig.ycbcr_range == fp.suggestedYcbcrRange &&
		sig.x_chroma == fp.suggestedXChromaOffset &&
		sig.y_chroma == fp.suggestedYChromaOffset &&
		sig.components == fp.samplerYcbcrConversionComponents
}

@(private = "file")
sig_get_or_create :: proc(b: ^Backend, fp: ^vk.AndroidHardwareBufferFormatPropertiesANDROID) -> (idx: int, ok: bool) {
	for &sig, i in b.ycbcr_sigs {
		if sig_matches(&sig, fp) { return i, true }
	}
	if b.disp.CreateSamplerYcbcrConversion == nil { return -1, false }
	conv: vk.SamplerYcbcrConversion
	// External formats (externalFormat != 0) require format
	// VK_FORMAT_UNDEFINED and VkExternalFormatANDROID in the pNext chain;
	// using the equivalent props.format here yields an invalid conversion
	// (black sampling on Adreno).
	ext_fmt := vk.ExternalFormatANDROID{
		sType = .EXTERNAL_FORMAT_ANDROID,
		externalFormat = fp.externalFormat,
	}
	use_external := fp.externalFormat != 0
	ci := vk.SamplerYcbcrConversionCreateInfo{
		sType = .SAMPLER_YCBCR_CONVERSION_CREATE_INFO,
		pNext = use_external ? &ext_fmt : nil,
		format = use_external ? .UNDEFINED : fp.format,
		ycbcrModel = fp.suggestedYcbcrModel,
		ycbcrRange = fp.suggestedYcbcrRange,
		components = fp.samplerYcbcrConversionComponents,
		xChromaOffset = fp.suggestedXChromaOffset,
		yChromaOffset = fp.suggestedYChromaOffset,
		chromaFilter = .SAMPLED_IMAGE_YCBCR_CONVERSION_LINEAR_FILTER in fp.formatFeatures ? .LINEAR : .NEAREST,
		forceExplicitReconstruction = false,
	}
	if b.disp.CreateSamplerYcbcrConversion(b.device, &ci, nil, &conv) != .SUCCESS { return -1, false }
	conv_info := vk.SamplerYcbcrConversionInfo{
		sType = .SAMPLER_YCBCR_CONVERSION_INFO,
		conversion = conv,
	}
	sci := vk.SamplerCreateInfo{
		sType = .SAMPLER_CREATE_INFO,
		pNext = &conv_info,
		magFilter = .LINEAR,
		minFilter = .LINEAR,
		mipmapMode = .LINEAR,
		addressModeU = .CLAMP_TO_EDGE,
		addressModeV = .CLAMP_TO_EDGE,
		addressModeW = .CLAMP_TO_EDGE,
		maxLod = 0,
	}
	sampler: vk.Sampler
	if b.disp.CreateSampler(b.device, &sci, nil, &sampler) != .SUCCESS {
		b.disp.DestroySamplerYcbcrConversion(b.device, conv, nil)
		return -1, false
	}
	desc_layout := ycbcr_layout_create(b, sampler)
	if desc_layout == 0 {
		b.disp.DestroySampler(b.device, sampler, nil)
		b.disp.DestroySamplerYcbcrConversion(b.device, conv, nil)
		return -1, false
	}
	pcr := vk.PushConstantRange{stageFlags = {.VERTEX, .FRAGMENT}, offset = 0, size = 16}
	lci := vk.PipelineLayoutCreateInfo{
		sType = .PIPELINE_LAYOUT_CREATE_INFO,
		setLayoutCount = 1,
		pSetLayouts = &desc_layout,
		pushConstantRangeCount = 1,
		pPushConstantRanges = &pcr,
	}
	layout: vk.PipelineLayout
	if b.disp.CreatePipelineLayout(b.device, &lci, nil, &layout) != .SUCCESS {
		b.disp.DestroyDescriptorSetLayout(b.device, desc_layout, nil)
		b.disp.DestroySampler(b.device, sampler, nil)
		b.disp.DestroySamplerYcbcrConversion(b.device, conv, nil)
		return -1, false
	}
	next := Ycbcr_Sig{
		external_format = fp.externalFormat,
		format = fp.format,
		ycbcr_model = fp.suggestedYcbcrModel,
		ycbcr_range = fp.suggestedYcbcrRange,
		x_chroma = fp.suggestedXChromaOffset,
		y_chroma = fp.suggestedYChromaOffset,
		components = fp.samplerYcbcrConversionComponents,
		conversion = conv,
		sampler = sampler,
		desc_layout = desc_layout,
		pipe_layout = layout,
	}
	next.pipes.allocator = b.allocator
	append(&b.ycbcr_sigs, next)
	return len(b.ycbcr_sigs) - 1, true
}

@(private = "file")
create_ahb_image :: proc(b: ^Backend, ahb: rawptr, q: ^AHB_Import_Result, sig_idx: int) -> (Vk_Image, Error) {
	sig := &b.ycbcr_sigs[sig_idx]
	ext_mem := vk.ExternalMemoryImageCreateInfo{
		sType = .EXTERNAL_MEMORY_IMAGE_CREATE_INFO,
		handleTypes = {.ANDROID_HARDWARE_BUFFER_ANDROID},
	}
	ext_fmt := vk.ExternalFormatANDROID{
		sType = .EXTERNAL_FORMAT_ANDROID,
		externalFormat = q.fmt.externalFormat,
	}
	use_external := q.fmt.externalFormat != 0
	ext_mem.pNext = use_external ? &ext_fmt : nil
	img_format := use_external ? vk.Format.UNDEFINED : q.fmt.format
	ii := vk.ImageCreateInfo{
		sType = .IMAGE_CREATE_INFO,
		pNext = &ext_mem,
		imageType = .D2,
		format = img_format,
		extent = {u32(q.w), u32(q.h), 1},
		mipLevels = 1,
		arrayLayers = 1,
		samples = {._1},
		tiling = .OPTIMAL,
		usage = {.SAMPLED},
		sharingMode = .EXCLUSIVE,
		initialLayout = .UNDEFINED,
	}
	image: vk.Image
	if b.disp.CreateImage(b.device, &ii, nil, &image) != .SUCCESS { return {}, .Out_Of_Memory }
	bits := q.props.memoryTypeBits
	mt: u32 = 0xFFFFFFFF
	for i in u32(0)..<u32(32) {
		if bits & (u32(1) << i) != 0 { mt = i; break }
	}
	if mt == 0xFFFFFFFF {
		b.disp.DestroyImage(b.device, image, nil)
		return {}, .Out_Of_Memory
	}
	import_info := vk.ImportAndroidHardwareBufferInfoANDROID{
		sType = .IMPORT_ANDROID_HARDWARE_BUFFER_INFO_ANDROID,
		buffer = cast(^vk.AHardwareBuffer)ahb,
	}
	dedicated := vk.MemoryDedicatedAllocateInfo{
		sType = .MEMORY_DEDICATED_ALLOCATE_INFO,
		image = image,
	}
	import_info.pNext = &dedicated
	ai := vk.MemoryAllocateInfo{
		sType = .MEMORY_ALLOCATE_INFO,
		pNext = &import_info,
		allocationSize = q.props.allocationSize,
		memoryTypeIndex = mt,
	}
	memh: vk.DeviceMemory
	if b.disp.AllocateMemory(b.device, &ai, nil, &memh) != .SUCCESS {
		b.disp.DestroyImage(b.device, image, nil)
		return {}, .Out_Of_Memory
	}
	if b.disp.BindImageMemory(b.device, image, memh, 0) != .SUCCESS {
		b.disp.FreeMemory(b.device, memh, nil)
		b.disp.DestroyImage(b.device, image, nil)
		return {}, .Out_Of_Memory
	}
	conv_info := vk.SamplerYcbcrConversionInfo{
		sType = .SAMPLER_YCBCR_CONVERSION_INFO,
		conversion = sig.conversion,
	}
	vci := vk.ImageViewCreateInfo{
		sType = .IMAGE_VIEW_CREATE_INFO,
		pNext = &conv_info,
		image = image,
		viewType = .D2,
		format = img_format,
		subresourceRange = {aspectMask = {.COLOR}, baseMipLevel = 0, levelCount = 1, baseArrayLayer = 0, layerCount = 1},
	}
	view: vk.ImageView
	if b.disp.CreateImageView(b.device, &vci, nil, &view) != .SUCCESS {
		b.disp.FreeMemory(b.device, memh, nil)
		b.disp.DestroyImage(b.device, image, nil)
		return {}, .Out_Of_Memory
	}
	cb := begin_temp_cmd(b)
	src_q: u32 = vk.QUEUE_FAMILY_IGNORED
	dst_q: u32 = vk.QUEUE_FAMILY_IGNORED
	if b.has_queue_family_foreign {
		src_q = QUEUE_FAMILY_FOREIGN
		dst_q = b.qfamily
	}
	bar := vk.ImageMemoryBarrier{
		sType = .IMAGE_MEMORY_BARRIER,
		dstAccessMask = {.SHADER_READ},
		oldLayout = .UNDEFINED,
		newLayout = .SHADER_READ_ONLY_OPTIMAL,
		srcQueueFamilyIndex = src_q,
		dstQueueFamilyIndex = dst_q,
		image = image,
		subresourceRange = {aspectMask = {.COLOR}, baseMipLevel = 0, levelCount = 1, baseArrayLayer = 0, layerCount = 1},
	}
	b.disp.CmdPipelineBarrier(cb, {.TOP_OF_PIPE}, {.FRAGMENT_SHADER}, {}, 0, nil, 0, nil, 1, &bar)
	end_temp_cmd(b, cb)
	return Vk_Image{img = image, mem = memh, view = view, w = q.w, h = q.h, format = img_format}, .None
}

@(private = "file")
alloc_external_descriptors :: proc(b: ^Backend, layout: vk.DescriptorSetLayout, descs: ^[MAX_IN_FLIGHT]vk.DescriptorSet, pools: ^[MAX_IN_FLIGHT]vk.DescriptorPool) -> bool {
	for s in 0..<MAX_IN_FLIGHT {
		ds, pool, err := alloc_desc_set(b, layout)
		if err != .None {
			free_external_descriptors(b, descs, pools)
			return false
		}
		descs[s] = ds
		pools[s] = pool
	}
	return true
}

// texture_import_ahb registers a new external-YCbCr texture backed by an
// AHardwareBuffer. Returns .Unsupported when the device lacks the AHB
// external-memory/YcbCr facilities or the buffer has no external YCbCr
// format (callers fall back to the CPU YUV_420_888 path).
texture_import_ahb :: proc(b: ^Backend, ahb: rawptr, trc: img.Trc, primaries: img.Primaries) -> (Tex_Handle, img.Tex_Error) {
	if b == nil || !b.has_ahb_import || !b.has_ycbcr { return {}, .Unsupported }
	q, ok := query_ahb(b, ahb)
	if !ok { return {}, .Unsupported }
	sig_idx, sok := sig_get_or_create(b, &q.fmt)
	if !sok { return {}, .Unsupported }
	im, ierr := create_ahb_image(b, ahb, &q, sig_idx)
	if ierr != .None { return {}, .Alloc_Failed }
	idx: u32
	if len(b.free_list) > 0 {
		idx = pop(&b.free_list)
	} else {
		if len(b.texs) >= int(max_user_textures(b)) {
			if room_err := texture_registry_ensure_slot_room(b); room_err != .None {
				image_free(b, &im)
				return {}, room_err
			}
		}
		if len(b.texs) >= int(max_user_textures(b)) {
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
	e.chain = img.Mip_Chain{w = q.w, h = q.h, levels = 1, data = nil}
	e.gpu_bytes = 0
	e.image = im
	e.alive = true
	e.is_canvas = false
	e.is_streaming = false
	e.is_external = true
	e.ext_sig = i32(sig_idx)
	e.ext_trc = trc
	e.ext_primaries = primaries
	e.pending_pixels = nil
	e.upload_dirty = false
	e.content_epoch += 1
	descs: [MAX_IN_FLIGHT]vk.DescriptorSet
	pools: [MAX_IN_FLIGHT]vk.DescriptorPool
	if !alloc_external_descriptors(b, b.ycbcr_sigs[sig_idx].desc_layout, &descs, &pools) {
		e.alive = false
		image_free(b, &e.image)
		append(&b.free_list, idx)
		return {}, .Alloc_Failed
	}
	e.ext_desc = descs
	e.ext_pool = pools
	e.ext_cache.allocator = b.allocator
	append(&e.ext_cache, Ext_Cache_Entry{
		ahb = ahb, sig = i32(sig_idx), image = im, last_used = b.frame_serial,
	})
	b.desc_dirty = true
	return Tex_Handle{idx, gen}, .None
}

// texture_update_ahb selects/imports the AHardwareBuffer for an existing
// external texture entry. Imported VkImages are cached by AHardwareBuffer
// pointer (AImageReader recycles a small pool), so steady-state frames reuse
// the cached image instead of allocating/importing a new one; descriptors
// refresh lazily before the next draw. On success ownership of
// `old_release_user` transfers to the retire queue and `old_release` runs
// once the GPU finishes the last submitted frame using the previous AImage;
// on failure the caller keeps ownership.
texture_update_ahb :: proc(
	b: ^Backend,
	h: Tex_Handle,
	ahb: rawptr,
	old_release_user: rawptr = nil,
	old_release: Retire_Release_Proc = nil,
) -> img.Tex_Error {
	if b == nil || !b.has_ahb_import || !b.has_ycbcr { return .Unsupported }
	e := texture_resolve(b, h)
	if e == nil || !e.is_external { return .Bad_Desc }
	q, ok := query_ahb(b, ahb)
	if !ok { return .Unsupported }
	sig_idx, sok := sig_get_or_create(b, &q.fmt)
	if !sok { return .Unsupported }

	if e.ext_sig != i32(sig_idx) {
		// Format signature changed: descriptor layouts carry the immutable
		// conversion sampler and cached images were created against the old
		// conversion. Build the new resources first, then drain and swap.
		new_descs: [MAX_IN_FLIGHT]vk.DescriptorSet
		new_pools: [MAX_IN_FLIGHT]vk.DescriptorPool
		if !alloc_external_descriptors(b, b.ycbcr_sigs[sig_idx].desc_layout, &new_descs, &new_pools) {
			return .Alloc_Failed
		}
		im_new, ierr := create_ahb_image(b, ahb, &q, sig_idx)
		if ierr != .None {
			free_external_descriptors(b, &new_descs, &new_pools)
			return .Alloc_Failed
		}
		wait_all_fences(b)
		for s in 0..<MAX_IN_FLIGHT { b.slot_done_serials[s] = b.slot_serials[s] }
		retire_flush(b)
		free_external_descriptors(b, &e.ext_desc, &e.ext_pool)
		for &ce in e.ext_cache { image_free(b, &ce.image) }
		clear(&e.ext_cache)
		e.image = {}
		if old_release != nil { old_release(old_release_user) }
		e.ext_desc = new_descs
		e.ext_pool = new_pools
		e.ext_sig = i32(sig_idx)
		e.image = im_new
		e.chain.w = q.w
		e.chain.h = q.h
		e.upload_dirty = false
		e.content_epoch += 1
		append(&e.ext_cache, Ext_Cache_Entry{
			ahb = ahb, sig = i32(sig_idx), image = im_new, last_used = b.frame_serial,
		})
		return .None
	}

	// Steady-state path: reuse a cached import for this AHB handle or
	// create one (evicting the least-recently-used non-current image).
	cache_idx := -1
	for i in 0..<len(e.ext_cache) {
		ce := &e.ext_cache[i]
		if ce.ahb == ahb && ce.sig == i32(sig_idx) {
			cache_idx = i
			break
		}
	}
	im: Vk_Image
	if cache_idx >= 0 {
		im = e.ext_cache[cache_idx].image
	} else {
		im_new, ierr := create_ahb_image(b, ahb, &q, sig_idx)
		if ierr != .None { return .Alloc_Failed }
		if len(e.ext_cache) >= AHB_CACHE_MAX {
			evict := -1
			oldest: u64 = max(u64)
			for i in 0..<len(e.ext_cache) {
				ce := &e.ext_cache[i]
				if ce.image.img == e.image.img { continue }
				if ce.last_used <= oldest {
					oldest = ce.last_used
					evict = i
				}
			}
			if evict < 0 { evict = 0 }
			retire_image(b, e.ext_cache[evict].image)
			ordered_remove(&e.ext_cache, evict)
		}
		append(&e.ext_cache, Ext_Cache_Entry{
			ahb = ahb, sig = i32(sig_idx), image = im_new, last_used = b.frame_serial,
		})
		cache_idx = len(e.ext_cache) - 1
		im = im_new
	}
	e.ext_cache[cache_idx].last_used = b.frame_serial
	old := e.image
	e.image = im
	e.chain.w = q.w
	e.chain.h = q.h
	e.upload_dirty = false
	e.content_epoch += 1
	if old_release != nil {
		if old.img == 0 && old.mem == 0 && old.view == 0 {
			old_release(old_release_user)
		} else {
			retire_release(b, old_release_user, old_release)
		}
	}
	return .None
}

// ahb_has_format reports whether a probe AHB resolves to a supported
// external YCbCr format without creating a texture entry (diagnostics).
ahb_has_format :: proc(b: ^Backend, ahb: rawptr) -> bool {
	if b == nil || !b.has_ahb_import || !b.has_ycbcr { return false }
	q, ok := query_ahb(b, ahb)
	if !ok { return false }
	for &sig in b.ycbcr_sigs {
		if sig_matches(&sig, &q.fmt) { return true }
	}
	return true
}
