package vk_backend

// Vulkan memory allocation, staging ring, buffer/image lifecycle, barriers,
// temporary command submission, and deferred retirement queue.

import "core:mem"
import "core:sync"
import vk "vendor:vulkan"
import r "chiib:render"

// --- memory helpers --------------------------------------------------------

find_mem_type :: proc(b: ^Backend, type_bits: u32, props: vk.MemoryPropertyFlags) -> u32 {
	if !b.mem_props_cached {
		b.disp.GetPhysicalDeviceMemoryProperties(b.physical, &b.mem_props)
		b.mem_props_cached = true
	}
	for i in 0..<b.mem_props.memoryTypeCount {
		if type_bits & (1 << u32(i)) != 0 && b.mem_props.memoryTypes[i].propertyFlags & props == props {
			return i
		}
	}
	return 0xFFFFFFFF
}

@(private = "file")
buffer_alloc_mem :: proc(b: ^Backend, size: int, usage: vk.BufferUsageFlags, props: vk.MemoryPropertyFlags) -> (Vk_Buffer, Error) {
	bi := vk.BufferCreateInfo{sType = .BUFFER_CREATE_INFO, size = vk.DeviceSize(size), usage = usage, sharingMode = .EXCLUSIVE}
	buf: vk.Buffer
	if b.disp.CreateBuffer(b.device, &bi, nil, &buf) != .SUCCESS { return {}, .Out_Of_Memory }
	req: vk.MemoryRequirements
	b.disp.GetBufferMemoryRequirements(b.device, buf, &req)
	mt := find_mem_type(b, req.memoryTypeBits, props)
	if mt == 0xFFFFFFFF {
		b.disp.DestroyBuffer(b.device, buf, nil)
		return {}, .Out_Of_Memory
	}
	ai := vk.MemoryAllocateInfo{sType = .MEMORY_ALLOCATE_INFO, allocationSize = req.size, memoryTypeIndex = mt}
	memh: vk.DeviceMemory
	if b.disp.AllocateMemory(b.device, &ai, nil, &memh) != .SUCCESS {
		b.disp.DestroyBuffer(b.device, buf, nil)
		return {}, .Out_Of_Memory
	}
	if b.disp.BindBufferMemory(b.device, buf, memh, 0) != .SUCCESS {
		b.disp.FreeMemory(b.device, memh, nil)
		b.disp.DestroyBuffer(b.device, buf, nil)
		return {}, .Out_Of_Memory
	}
	return Vk_Buffer{buf = buf, mem = memh, cap = size}, .None
}

buffer_alloc :: proc(b: ^Backend, size: int, usage: vk.BufferUsageFlags) -> (Vk_Buffer, Error) {
	return buffer_alloc_mem(b, size, usage, {.DEVICE_LOCAL})
}

buffer_free :: proc(b: ^Backend, vb: ^Vk_Buffer) {
	if vb.buf != 0 { b.disp.DestroyBuffer(b.device, vb.buf, nil) }
	if vb.mem != 0 { b.disp.FreeMemory(b.device, vb.mem, nil) }
	vb.buf = 0
	vb.mem = 0
	vb.cap = 0
}

host_buffer_alloc :: proc(b: ^Backend, size: int, usage: vk.BufferUsageFlags = {.TRANSFER_DST}) -> Vk_Buffer {
	vb, _ := buffer_alloc_mem(b, size, usage, {.HOST_VISIBLE, .HOST_COHERENT})
	return vb
}

align4 :: proc(v: int) -> int { return (v + 15) & ~int(15) }

staging_ring_cap :: proc() -> int {
	return 8 * 1024 * 1024 * MAX_IN_FLIGHT
}

staging_ring_init :: proc(b: ^Backend) -> Error {
	cap := staging_ring_cap()
	vb := host_buffer_alloc(b, cap, {.TRANSFER_SRC})
	if vb.buf == 0 { return .Out_Of_Memory }
	ptr: rawptr
	if b.disp.MapMemory(b.device, vb.mem, 0, vk.DeviceSize(cap), {}, &ptr) != .SUCCESS {
		buffer_free(b, &vb)
		return .Out_Of_Memory
	}
	b.staging = vb
	b.staging_ptr = ptr
	b.staging_slot = 0
	b.staging_used = 0
	b.staging_pending.allocator = b.allocator
	return .None
}

// staging_select starts a fresh staging region for `slot`. Callers must
// have waited on the slot's frame fence first so the previous GPU copy
// has finished reading this half.
staging_select :: proc(b: ^Backend, slot: int) {
	b.staging_slot = slot
	b.staging_used = 0
	clear(&b.staging_pending)
}

staging_half_cap :: proc(b: ^Backend) -> int {
	return b.staging.cap / MAX_IN_FLIGHT
}

// wait_slot_fence blocks until the frame last submitted on `slot`
// finished on the GPU (fences are created SIGNALED, so an unused slot
// returns immediately).
wait_slot_fence :: proc(b: ^Backend, slot: int) -> bool {
	if b.device == nil || b.fences[slot] == 0 { return true }
	return b.disp.WaitForFences(b.device, 1, &b.fences[slot], true, max(u64)) == .SUCCESS
}

wait_all_fences :: proc(b: ^Backend) {
	for slot in 0..<MAX_IN_FLIGHT {
		wait_slot_fence(b, slot)
	}
}

// staging_acquire_external prepares the current writer half for an
// upload issued outside render_frame_to (texture registration etc.):
// wait its fence, then reset the region.
staging_acquire_external :: proc(b: ^Backend) {
	slot := b.frame_slot % MAX_IN_FLIGHT
	wait_slot_fence(b, slot)
	staging_select(b, slot)
}

record_pending_copies :: proc(b: ^Backend, cb: vk.CommandBuffer) {
	if len(b.staging_pending) == 0 { return }
	hmb := vk.MemoryBarrier{
		sType = .MEMORY_BARRIER,
		srcAccessMask = {.HOST_WRITE},
		dstAccessMask = {.TRANSFER_WRITE},
	}
	b.disp.CmdPipelineBarrier(cb, {.HOST}, {.TRANSFER}, {}, 1, &hmb, 0, nil, 0, nil)
	has_buf := false
	for p in b.staging_pending {
		reg := p.region
		reg.bufferOffset = vk.DeviceSize(p.src_off)
		switch p.kind {
		case .Buffer:
			has_buf = true
			bc := vk.BufferCopy{
				srcOffset = vk.DeviceSize(p.src_off),
				dstOffset = vk.DeviceSize(p.dst_off),
				size = vk.DeviceSize(p.dst_size),
			}
			b.disp.CmdCopyBuffer(cb, b.staging.buf, p.dst_buffer, 1, &bc)
		case .Image_GENERAL:
			b.disp.CmdCopyBufferToImage(cb, b.staging.buf, p.image, .GENERAL, 1, &reg)
			img_barrier_mip(b, cb, p.image, .GENERAL, .GENERAL, {.COLOR}, reg.imageSubresource.mipLevel, 1, {.TRANSFER}, {.FRAGMENT_SHADER}, {.TRANSFER_WRITE}, {.SHADER_READ})
		case .Image_Mip:
			mip := reg.imageSubresource.mipLevel
			img_barrier_mip(b, cb, p.image, .UNDEFINED, .TRANSFER_DST_OPTIMAL, {.COLOR}, mip, 1, {.TOP_OF_PIPE}, {.TRANSFER}, {}, {.TRANSFER_WRITE})
			b.disp.CmdCopyBufferToImage(cb, b.staging.buf, p.image, .TRANSFER_DST_OPTIMAL, 1, &reg)
			img_barrier_mip(b, cb, p.image, .TRANSFER_DST_OPTIMAL, .SHADER_READ_ONLY_OPTIMAL, {.COLOR}, mip, 1, {.TRANSFER}, {.FRAGMENT_SHADER}, {.TRANSFER_WRITE}, {.SHADER_READ})
		case .Image_Streaming:
			img_barrier_mip(b, cb, p.image, .SHADER_READ_ONLY_OPTIMAL, .TRANSFER_DST_OPTIMAL, {.COLOR}, 0, 1, {.FRAGMENT_SHADER}, {.TRANSFER}, {.SHADER_READ}, {.TRANSFER_WRITE})
			b.disp.CmdCopyBufferToImage(cb, b.staging.buf, p.image, .TRANSFER_DST_OPTIMAL, 1, &reg)
			img_barrier_mip(b, cb, p.image, .TRANSFER_DST_OPTIMAL, .SHADER_READ_ONLY_OPTIMAL, {.COLOR}, 0, 1, {.TRANSFER}, {.FRAGMENT_SHADER}, {.TRANSFER_WRITE}, {.SHADER_READ})
		}
	}
	if has_buf {
		mb := vk.MemoryBarrier{
			sType = .MEMORY_BARRIER,
			srcAccessMask = {.TRANSFER_WRITE},
			dstAccessMask = {.VERTEX_ATTRIBUTE_READ, .UNIFORM_READ, .SHADER_READ},
		}
		b.disp.CmdPipelineBarrier(cb, {.TRANSFER}, {.VERTEX_INPUT, .VERTEX_SHADER, .FRAGMENT_SHADER}, {}, 1, &mb, 0, nil, 0, nil)
	}
}

flush_staging_pending :: proc(b: ^Backend) {
	if len(b.staging_pending) == 0 {
		b.staging_used = 0
		return
	}
	cb := begin_temp_cmd(b)
	record_pending_copies(b, cb)
	end_temp_cmd(b, cb)
	clear(&b.staging_pending)
	b.staging_used = 0
}

stage_bytes :: proc(b: ^Backend, data: []byte) -> int {
	need := align4(len(data))
	if need == 0 { return 0 }
	if need > staging_half_cap(b) {
		if len(b.staging_pending) > 0 { flush_staging_pending(b) } else { b.staging_used = 0 }
		wait_all_fences(b)
		newcap := need * MAX_IN_FLIGHT
		nb := host_buffer_alloc(b, newcap, {.TRANSFER_SRC})
		if nb.buf == 0 { b.errors += 1; return -1 }
		ptr: rawptr
		if b.disp.MapMemory(b.device, nb.mem, 0, vk.DeviceSize(newcap), {}, &ptr) != .SUCCESS {
			buffer_free(b, &nb)
			b.errors += 1
			return -1
		}
		if b.staging_ptr != nil { b.disp.UnmapMemory(b.device, b.staging.mem) }
		buffer_free(b, &b.staging)
		b.staging = nb
		b.staging_ptr = ptr
		b.staging_used = 0
	}
	if b.staging_used + need > staging_half_cap(b) {
		if len(b.staging_pending) > 0 { flush_staging_pending(b) } else { b.staging_used = 0 }
	}
	if b.staging_used + need > staging_half_cap(b) {
		b.errors += 1
		return -1
	}
	slot := b.staging_slot % MAX_IN_FLIGHT
	base := slot * staging_half_cap(b)
	off := base + b.staging_used
	dst := cast([^]u8)b.staging_ptr
	copy(dst[off:off+len(data)], data)
	b.staging_used += need
	return off
}

upload_buffer :: proc(b: ^Backend, vb: ^Vk_Buffer, data: []byte, usage: vk.BufferUsageFlags) {
	if len(data) == 0 { return }
	ensure_inst_capacity_raw(b, vb, len(data), usage)
	off := stage_bytes(b, data)
	if off < 0 { return }
	append(&b.staging_pending, Pending_Copy{
		kind = .Buffer, src_off = off, dst_buffer = vb.buf, dst_off = 0, dst_size = len(data),
	})
}

tex_image_create :: proc(b: ^Backend, w, h: i32, fmt: vk.Format, usage: vk.ImageUsageFlags, mip_levels: u32) -> (Vk_Image, Error) {
	ii := vk.ImageCreateInfo{
		sType = .IMAGE_CREATE_INFO,
		imageType = .D2,
		format = fmt,
		extent = {u32(max(w, 1)), u32(max(h, 1)), 1},
		mipLevels = mip_levels,
		arrayLayers = 1,
		samples = {._1},
		tiling = .OPTIMAL,
		usage = usage,
		sharingMode = .EXCLUSIVE,
		initialLayout = .UNDEFINED,
	}
	img: vk.Image
	if b.disp.CreateImage(b.device, &ii, nil, &img) != .SUCCESS { return {}, .Out_Of_Memory }
	req: vk.MemoryRequirements
	b.disp.GetImageMemoryRequirements(b.device, img, &req)
	mt := find_mem_type(b, req.memoryTypeBits, {.DEVICE_LOCAL})
	if mt == 0xFFFFFFFF {
		b.disp.DestroyImage(b.device, img, nil)
		return {}, .Out_Of_Memory
	}
	ai := vk.MemoryAllocateInfo{sType = .MEMORY_ALLOCATE_INFO, allocationSize = req.size, memoryTypeIndex = mt}
	memh: vk.DeviceMemory
	if b.disp.AllocateMemory(b.device, &ai, nil, &memh) != .SUCCESS {
		b.disp.DestroyImage(b.device, img, nil)
		return {}, .Out_Of_Memory
	}
	if b.disp.BindImageMemory(b.device, img, memh, 0) != .SUCCESS {
		b.disp.FreeMemory(b.device, memh, nil)
		b.disp.DestroyImage(b.device, img, nil)
		return {}, .Out_Of_Memory
	}
	return Vk_Image{img = img, mem = memh, w = w, h = h, format = fmt}, .None
}

image_view :: proc(b: ^Backend, im: ^Vk_Image, aspect: vk.ImageAspectFlags, levels: u32) -> vk.ImageView {
	sub := vk.ImageSubresourceRange{aspectMask = aspect, baseMipLevel = 0, levelCount = levels, baseArrayLayer = 0, layerCount = 1}
	ci := vk.ImageViewCreateInfo{
		sType = .IMAGE_VIEW_CREATE_INFO,
		image = im.img,
		viewType = .D2,
		format = im.format,
		subresourceRange = sub,
	}
	v: vk.ImageView
	if b.disp.CreateImageView(b.device, &ci, nil, &v) != .SUCCESS { b.errors += 1; return 0 }
	return v
}

image_free :: proc(b: ^Backend, im: ^Vk_Image) {
	if im.view != 0 { b.disp.DestroyImageView(b.device, im.view, nil) }
	if im.img != 0 { b.disp.DestroyImage(b.device, im.img, nil) }
	if im.mem != 0 { b.disp.FreeMemory(b.device, im.mem, nil) }
	im.img = 0
	im.mem = 0
	im.view = 0
}

// sampler with the registry-variant encoding: idx = addr*2+filter
make_sampler :: proc(b: ^Backend, address: r.Address_Mode, nearest: bool) -> vk.Sampler {
	mode := vk.SamplerAddressMode.CLAMP_TO_EDGE
	switch address {
	case .Clamp_To_Edge: mode = .CLAMP_TO_EDGE
	case .Repeat: mode = .REPEAT
	case .Mirrored_Repeat: mode = .MIRRORED_REPEAT
	}
	ci := vk.SamplerCreateInfo{
		sType = .SAMPLER_CREATE_INFO,
		magFilter = nearest ? .NEAREST : .LINEAR,
		minFilter = nearest ? .NEAREST : .LINEAR,
		mipmapMode = nearest ? .NEAREST : .LINEAR,
		addressModeU = mode,
		addressModeV = mode,
		addressModeW = mode,
		maxAnisotropy = b.has_anisotropy ? 8.0 : 1.0,
		anisotropyEnable = b32(b.has_anisotropy && !nearest),
		maxLod = 16.0,
	}
	s: vk.Sampler
	if b.disp.CreateSampler(b.device, &ci, nil, &s) != .SUCCESS { b.errors += 1; return 0 }
	return s
}

// --- command helpers --------------------------------------------------------

begin_temp_cmd :: proc(b: ^Backend) -> vk.CommandBuffer {
	if b.disp.ResetCommandPool(b.device, b.temp_pool, {}) != .SUCCESS { b.errors += 1 }
	cb := b.temp_buf
	bi := vk.CommandBufferBeginInfo{sType = .COMMAND_BUFFER_BEGIN_INFO, flags = {.ONE_TIME_SUBMIT}}
	if b.disp.BeginCommandBuffer(cb, &bi) != .SUCCESS { b.errors += 1 }
	return cb
}

end_temp_cmd :: proc(b: ^Backend, cb: vk.CommandBuffer) {
	if b.disp.EndCommandBuffer(cb) != .SUCCESS { b.errors += 1; return }
	cbb := cb
	si := vk.SubmitInfo{sType = .SUBMIT_INFO, commandBufferCount = 1, pCommandBuffers = &cbb}
	if b.sub_queue_shared { sync.mutex_lock(&b.queue_mutex) }
	sub_res := b.disp.QueueSubmit(b.queue, 1, &si, 0)
	if b.sub_queue_shared { sync.mutex_unlock(&b.queue_mutex) }
	if sub_res != .SUCCESS { b.errors += 1; return }
	if b.sub_queue_shared { sync.mutex_lock(&b.queue_mutex) }
	wait_res := b.disp.QueueWaitIdle(b.queue)
	if b.sub_queue_shared { sync.mutex_unlock(&b.queue_mutex) }
	if wait_res != .SUCCESS { b.errors += 1 }
}

// transition_barrier records a simple layout transition.
img_barrier_mip :: proc(b: ^Backend, cb: vk.CommandBuffer, im: vk.Image, old_layout, new_layout: vk.ImageLayout, aspect: vk.ImageAspectFlags, base_mip, levels: u32, src_stage, dst_stage: vk.PipelineStageFlags, src_access: vk.AccessFlags = {}, dst_access: vk.AccessFlags = {}) {
	bar := vk.ImageMemoryBarrier{
		sType = .IMAGE_MEMORY_BARRIER,
		srcAccessMask = src_access,
		dstAccessMask = dst_access,
		oldLayout = old_layout,
		newLayout = new_layout,
		image = im,
		subresourceRange = {aspectMask = aspect, baseMipLevel = base_mip, levelCount = levels, baseArrayLayer = 0, layerCount = 1},
	}
	b.disp.CmdPipelineBarrier(cb, src_stage, dst_stage, {}, 0, nil, 0, nil, 1, &bar)
}

img_barrier :: proc(b: ^Backend, cb: vk.CommandBuffer, im: vk.Image, old_layout, new_layout: vk.ImageLayout, aspect: vk.ImageAspectFlags, levels: u32, src_stage, dst_stage: vk.PipelineStageFlags, src_access: vk.AccessFlags = {}, dst_access: vk.AccessFlags = {}) {
	img_barrier_mip(b, cb, im, old_layout, new_layout, aspect, 0, levels, src_stage, dst_stage, src_access, dst_access)
}


retire_buffer :: proc(b: ^Backend, buf: Vk_Buffer) {
	if buf.buf == 0 && buf.mem == 0 { return }
	append(&b.retire_queue, Retire_Entry{serial = b.frame_serial, kind = .Buffer, buf = buf})
}

retire_image :: proc(b: ^Backend, im: Vk_Image) {
	if im.img == 0 && im.mem == 0 && im.view == 0 { return }
	append(&b.retire_queue, Retire_Entry{serial = b.frame_serial, kind = .Image, img = im})
}

// retire_release queues a caller-owned resource release for when the GPU
// completes all frames submitted up to the current serial.
retire_release :: proc(b: ^Backend, user: rawptr, release_proc: Retire_Release_Proc) {
	if release_proc == nil { return }
	append(&b.retire_queue, Retire_Entry{
		serial = b.frame_serial, kind = .User,
		release_user = user, release_proc = release_proc,
	})
}

retire_tex_slot :: proc(b: ^Backend, slot: u32) {
	append(&b.retire_queue, Retire_Entry{serial = b.frame_serial, kind = .Tex_Slot, tex_slot = slot})
}

retire_entry_destroy :: proc(b: ^Backend, e: ^Retire_Entry) {
	switch e.kind {
	case .Buffer:
		buffer_free(b, &e.buf)
	case .Image:
		image_free(b, &e.img)
		if e.release_proc != nil {
			e.release_proc(e.release_user)
			e.release_proc = nil
			e.release_user = nil
		}
	case .Framebuffer:
		if e.fb != 0 && b.device != nil { b.disp.DestroyFramebuffer(b.device, e.fb, nil) }
	case .Tex_Slot:
		append(&b.free_list, e.tex_slot)
	case .User:
		if e.release_proc != nil {
			e.release_proc(e.release_user)
			e.release_proc = nil
			e.release_user = nil
		}
	}
}

// retire_flush frees retired resources whose retirement serial has been
// passed by all in-flight slots.
retire_flush :: proc(b: ^Backend) {
	if len(b.retire_queue) == 0 { return }
	min_done := b.slot_done_serials[0]
	for s in 1..<MAX_IN_FLIGHT {
		if b.slot_done_serials[s] < min_done { min_done = b.slot_done_serials[s] }
	}
	dst := 0
	for i in 0..<len(b.retire_queue) {
		e := b.retire_queue[i]
		if e.serial <= min_done {
			retire_entry_destroy(b, &e)
		} else {
			b.retire_queue[dst] = e
			dst += 1
		}
	}
	resize(&b.retire_queue, dst)
}

retire_flush_all :: proc(b: ^Backend) {
	for i in 0..<len(b.retire_queue) {
		e := b.retire_queue[i]
		if e.kind != .Tex_Slot { retire_entry_destroy(b, &e) }
	}
	clear(&b.retire_queue)
}
