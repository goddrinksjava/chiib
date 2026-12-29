package vk_backend

// Effects: dynamic UBO ABI, snapshot/pass-break discipline,
// dedicated gradient/blur pipelines and host-side record validation.
// Malformed payloads skip + count in b.errors (never crash the host);
// no SSBOs are used (UNIFORM_BUFFER_DYNAMIC only).

import "core:math"
import vk "vendor:vulkan"
import r "chiib:render"

EFFECT_HEAD_STRIDE :: 256
GRAD_STRIDE :: 512
CUSTOM_UBO_INITIAL :: 4096
CUSTOM_SNAPSHOT_MARGIN :: i32(8)
VK_MAX_BLUR_RADIUS :: f32(64.0)

// Effect_Head_UBO mirrors the GLSL std140 Effect_Head block (192 bytes,
// padded to the 256-byte dynamic-offset stride).
Effect_Head_UBO :: struct #align(16) {
	rect:    V4,
	radii:   V4,
	clip0:   V4,
	clip1:   V4,
	xf0:     V4,
	xf1:     V4,
	xinv0:   V4,
	xinv1:   V4,
	ctype:   u32,
	_p0:     u32,
	_p1:     u32,
	_p2:     u32,
	params0: V4,
	params1: V4,
	tint:    V4,
	_pad:    [64]u8,
}

// Grad_UBO mirrors the GLSL std140 Grad_UBO block (416 bytes, padded to
// the 512-byte dynamic-offset stride).
Grad_UBO :: struct #align(16) {
	stops:   [16]V4,
	offsets: [4]V4,
	corners: [4]V4,
	p0p1:    V4,
	meta:    [4]u32,
	_pad:    [96]u8,
}

Effect_Run_Kind :: enum u8 { Gradient, Blur, Custom }

// Effect_Run carries one baked effect/custom record's resource indices
// and pass-break bounds (referenced by Draw_Run.aux).
Effect_Run :: struct {
	kind:          Effect_Run_Kind,
	head_idx:      i32, // main head (gradient / blur pass 2 / custom)
	blur_head_idx: i32, // blur pass 1 head (-1 otherwise)
	grad_idx:      i32, // gradient slot (-1 otherwise)
	shader_id:     u32,
	user_off:      i32, // custom uniform byte offset in custom_ubo_buf
	reads_backdrop: bool,
	copy_bounds:   [4]i32, // snapshot copy rect (x, y, w, h); 0 area = skip
}

PIPE_KEY_GRAD :: u8(210)
PIPE_KEY_BLUR1 :: u8(211)
PIPE_KEY_BLUR2 :: u8(212)
PIPE_KEY_CUSTOM :: u8(213)

vk_fin4 :: proc(v: [4]f32) -> bool {
	for x in v { if x != x || x > 1e30 || x < -1e30 { return false } }
	return true
}

vk_clamp_blur_radius :: proc(radius: f32) -> f32 {
	if !(radius > 0) { return 0 }
	return min(radius, VK_MAX_BLUR_RADIUS)
}

desc_write_ubo_dynamic :: proc(b: ^Backend, set: vk.DescriptorSet, binding: u32, buf: vk.Buffer, size: vk.DeviceSize) {
	bi := vk.DescriptorBufferInfo{buffer = buf, offset = 0, range = size}
	w := vk.WriteDescriptorSet{
		sType = .WRITE_DESCRIPTOR_SET,
		dstSet = set, dstBinding = binding, dstArrayElement = 0,
		descriptorCount = 1, descriptorType = .UNIFORM_BUFFER_DYNAMIC,
		pBufferInfo = &bi,
	}
	b.disp.UpdateDescriptorSets(b.device, 1, &w, 0, nil)
}

layout_effect :: proc(b: ^Backend) -> vk.DescriptorSetLayout {
	bs := [4]vk.DescriptorSetLayoutBinding{
		layout_binding(0, .COMBINED_IMAGE_SAMPLER, FRAG),
		layout_binding(1, .COMBINED_IMAGE_SAMPLER, FRAG),
		layout_binding(2, .UNIFORM_BUFFER_DYNAMIC, {.VERTEX, .FRAGMENT}),
		layout_binding(3, .UNIFORM_BUFFER_DYNAMIC, FRAG),
	}
	return layout_create(b, bs[:])
}

effect_pipe_layout_create :: proc(b: ^Backend) -> vk.PipelineLayout {
	pcr := vk.PushConstantRange{stageFlags = {.VERTEX, .FRAGMENT}, offset = 0, size = 16}
	lci := vk.PipelineLayoutCreateInfo{
		sType = .PIPELINE_LAYOUT_CREATE_INFO,
		setLayoutCount = 1,
		pSetLayouts = &b.effect_layout,
		pushConstantRangeCount = 1,
		pPushConstantRanges = &pcr,
	}
	l: vk.PipelineLayout
	if b.disp.CreatePipelineLayout(b.device, &lci, nil, &l) != .SUCCESS { return 0 }
	return l
}

effect_init_sets :: proc(b: ^Backend) -> Error {
	usage := vk.BufferUsageFlags{.UNIFORM_BUFFER, .TRANSFER_DST}
	for slot in 0..<MAX_IN_FLIGHT {
		sets := [3]^vk.DescriptorSet{&b.grad_sets[slot], &b.blur1_sets[slot], &b.blur2_sets[slot]}
		for s in sets {
			ds, _, err := alloc_desc_set(b, b.effect_layout)
			if err != .None { return err }
			s^ = ds
		}
		head, e0 := buffer_alloc(b, EFFECT_HEAD_STRIDE * 16, usage)
		if e0 != .None { return e0 }
		b.effect_ubo_buf[slot] = head
		grad, e1 := buffer_alloc(b, GRAD_STRIDE * 16, usage)
		if e1 != .None { return e1 }
		b.grad_ubo_buf[slot] = grad
		custom, e2 := buffer_alloc(b, CUSTOM_UBO_INITIAL, usage)
		if e2 != .None { return e2 }
		b.custom_ubo_buf[slot] = custom
		b.effect_sets_dirty[slot] = true
	}
	return .None
}

effect_refresh_sets :: proc(b: ^Backend, slot: int) {
	if b.effect_layout == 0 { return }
	clip_view := b.dummy_img.view
	clip_layout: vk.ImageLayout = .SHADER_READ_ONLY_OPTIMAL
	if b.clip_atlas_img.view != 0 {
		clip_view = b.clip_atlas_img.view
		clip_layout = .GENERAL
	}
	backdrop_view := b.snapshot.view
	if backdrop_view == 0 { backdrop_view = b.dummy_img.view }
	blur_view := b.blur_tmp.view
	if blur_view == 0 { blur_view = b.dummy_img.view }
	write_set :: proc(b: ^Backend, slot: int, set: vk.DescriptorSet, clip_view: vk.ImageView, clip_layout: vk.ImageLayout, backdrop_view: vk.ImageView, ubo3: vk.Buffer, ubo3_range: vk.DeviceSize) {
		smp := sampler_variant(b, .Clamp_To_Edge, false)
		desc_write_image(b, set, 0, .COMBINED_IMAGE_SAMPLER, clip_view, smp, clip_layout)
		desc_write_image(b, set, 1, .COMBINED_IMAGE_SAMPLER, backdrop_view, smp, .SHADER_READ_ONLY_OPTIMAL)
		desc_write_ubo_dynamic(b, set, 2, b.effect_ubo_buf[slot].buf, EFFECT_HEAD_STRIDE)
		desc_write_ubo_dynamic(b, set, 3, ubo3, ubo3_range)
	}
	if b.grad_sets[slot] != 0 {
		write_set(b, slot, b.grad_sets[slot], clip_view, clip_layout, b.dummy_img.view, b.grad_ubo_buf[slot].buf, GRAD_STRIDE)
	}
	if b.blur1_sets[slot] != 0 {
		write_set(b, slot, b.blur1_sets[slot], clip_view, clip_layout, backdrop_view, b.grad_ubo_buf[slot].buf, GRAD_STRIDE)
	}
	if b.blur2_sets[slot] != 0 {
		write_set(b, slot, b.blur2_sets[slot], clip_view, clip_layout, blur_view, b.grad_ubo_buf[slot].buf, GRAD_STRIDE)
	}
	for &e in b.custom_shaders {
		if !e.alive || e.sets[slot] == 0 { continue }
		view := b.dummy_img.view
		if e.desc.reads_backdrop { view = backdrop_view }
		write_set(b, slot, e.sets[slot], clip_view, clip_layout, view, b.custom_ubo_buf[slot].buf, vk.DeviceSize(e.set_range))
	}
}

effect_make_head :: proc(rect: V4, radii: V4, clip: Clip_Bake, fwd: r.Xform, has_xf: bool, params0, params1, tint: V4) -> Effect_Head_UBO {
	h := Effect_Head_UBO{
		rect = rect,
		radii = radii,
		clip0 = clip.rect,
		clip1 = clip.v1,
		ctype = clip.ctype,
		xinv0 = {1, 0, 0, 0},
		xinv1 = {0, 1, 0, 0},
		params0 = params0,
		params1 = params1,
		tint = tint,
	}
	if has_xf {
		h.xf0 = {fwd.a, fwd.b, fwd.tx, 1}
		h.xf1 = {fwd.c, fwd.d, fwd.ty, 0}
		det := fwd.a * fwd.d - fwd.b * fwd.c
		ia := fwd.d / det
		ib := -fwd.b / det
		ic := -fwd.c / det
		id := fwd.a / det
		h.xinv0 = {ia, ib, -(ia * fwd.tx + ib * fwd.ty), 1}
		h.xinv1 = {ic, id, -(ic * fwd.tx + id * fwd.ty), 0}
	} else {
		h.xf0 = {1, 0, 0, 0}
		h.xf1 = {0, 1, 0, 0}
	}
	return h
}

effect_make_grad :: proc(p: ^r.Effect_Payload, stops: []r.Gradient_Stop) -> Grad_UBO {
	g := Grad_UBO{}
	cnt := min(len(stops), 16)
	for i in 0..<cnt {
		s := stops[i]
		g.stops[i] = {s.color.r, s.color.g, s.color.b, s.color.a}
		g.offsets[i / 4][i % 4] = s.offset
	}
	for i in 0..<4 {
		g.corners[i] = {p.corners[i].r, p.corners[i].g, p.corners[i].b, p.corners[i].a}
	}
	g.p0p1 = {p.p0[0], p.p0[1], p.p1[0], p.p1[1]}
	g.meta = {u32(p.grad_kind), u32(cnt), 0, 0}
	return g
}

effect_screen_aabb :: proc(rect: [4]f32, fwd: r.Xform, has_xf: bool) -> (minx, miny, maxx, maxy: f32) {
	x0, y0, w, h := rect[0], rect[1], rect[2], rect[3]
	if !has_xf {
		return x0, y0, x0 + w, y0 + h
	}
	p0x, p0y := r.xform_apply(fwd, x0, y0)
	p1x, p1y := r.xform_apply(fwd, x0 + w, y0)
	p2x, p2y := r.xform_apply(fwd, x0, y0 + h)
	p3x, p3y := r.xform_apply(fwd, x0 + w, y0 + h)
	minx = min(min(p0x, p1x), min(p2x, p3x))
	miny = min(min(p0y, p1y), min(p2y, p3y))
	maxx = max(max(p0x, p1x), max(p2x, p3x))
	maxy = max(max(p0y, p1y), max(p2y, p3y))
	return
}

@(private = "file")
clamp_bounds_i :: proc(minx, miny, maxx, maxy: f32, expand: i32, w, h: i32) -> [4]i32 {
	sx0 := max(i32(math.floor_f32(minx)) - expand, 0)
	sy0 := max(i32(math.floor_f32(miny)) - expand, 0)
	sx1 := min(i32(math.ceil_f32(maxx)) + expand, w)
	sy1 := min(i32(math.ceil_f32(maxy)) + expand, h)
	if sx1 <= sx0 || sy1 <= sy0 { return {} }
	return {sx0, sy0, sx1 - sx0, sy1 - sy0}
}

bake_effect :: proc(b: ^Backend, cl: ^r.CmdList, c: ^r.Cmd, bake: Clip_Bake, fwd: r.Xform, has_xf: bool) {
	if c.payload < 0 || int(c.payload) >= len(cl.effects) { b.errors += 1; return }
	p := &cl.effects[c.payload]
	if !vk_fin4(c.rect) || !vk_fin4(p.radii) { b.errors += 1; return }
	half := min(c.rect[2], c.rect[3]) * 0.5
	radii := V4{
		clamp(p.radii[0], 0, half), clamp(p.radii[1], 0, half),
		clamp(p.radii[2], 0, half), clamp(p.radii[3], 0, half),
	}
	switch p.kind {
	case .Gradient:
		if p.grad_kind != .Linear && p.grad_kind != .Radial && p.grad_kind != .Four_Corner { b.errors += 1; return }
		for v in p.p0 { if v != v || v > 1e30 || v < -1e30 { b.errors += 1; return } }
		for v in p.p1 { if v != v || v > 1e30 || v < -1e30 { b.errors += 1; return } }
		if p.radius != p.radius { b.errors += 1; return }
		for i in 0..<4 {
			cc := p.corners[i]
			if !vk_fin4([4]f32{cc.r, cc.g, cc.b, cc.a}) { b.errors += 1; return }
		}
		cnt := int(p.stop_cnt)
		if cnt < 0 || p.stop_off < 0 { b.errors += 1; return }
		if cnt > 16 { cnt = 16 }
		if int(p.stop_off) + cnt > len(cl.grad_stops) { b.errors += 1; return }
		stops := cl.grad_stops[int(p.stop_off):int(p.stop_off) + cnt] if cnt > 0 else nil
		for s in stops {
			if s.offset != s.offset || !vk_fin4([4]f32{s.color.r, s.color.g, s.color.b, s.color.a}) {
				b.errors += 1
				return
			}
		}
		grad := effect_make_grad(p, stops)
		gidx := i32(len(b.bake_grads))
		append(&b.bake_grads, grad)
		noise_p := V4{clamp(p.noise_amount, 0, 1), max(p.noise_scale, 0), p.noise_phase, 0}
		if !vk_fin4(noise_p) { noise_p = {0, 0, 0, 0} }
		head := effect_make_head(c.rect, radii, bake, fwd, has_xf, {0, 0, 0, 0}, noise_p, {0, 0, 0, 0})
		hidx := i32(len(b.bake_effect_heads))
		append(&b.bake_effect_heads, head)
		ridx := i32(len(b.effect_runs))
		append(&b.effect_runs, Effect_Run{kind = .Gradient, head_idx = hidx, blur_head_idx = -1, grad_idx = gidx})
		aabb, has_b := r.cmd_bounds(cl, c, b.scene_w, b.scene_h)
		append(&b.draw_runs, Draw_Run{
			tag = .Effect, blend = c.blend, aliased = c.coverage == .Aliased,
			first = 0, count = 1, layer = i32(c.layer), aux = ridx,
			bounds = aabb, has_bounds = has_b,
		})
	case .Backdrop_Blur:
		if !(p.radius >= 0) || p.radius > 1e30 { b.errors += 1; return }
		if !vk_fin4([4]f32{p.tint.r, p.tint.g, p.tint.b, p.tint.a}) { b.errors += 1; return }
		radius := vk_clamp_blur_radius(p.radius)
		sigma := max(radius * 0.5, 0.5)
		halo := i32(math.ceil_f32(radius * 2.5))
		minx, miny, maxx, maxy := effect_screen_aabb(c.rect, fwd, has_xf)
		if !(minx == minx) || minx > 1e30 || maxx < -1e30 { b.errors += 1; return }
		cb := clamp_bounds_i(minx, miny, maxx, maxy, halo, b.scene_w, b.scene_h)
		if cb[2] <= 0 || cb[3] <= 0 { return }
		exp_rect := V4{f32(cb[0]), f32(cb[1]), f32(cb[2]), f32(cb[3])}
		head1 := effect_make_head(exp_rect, {0, 0, 0, 0}, Clip_Bake{}, r.xform_identity(), false,
			{1, 0, radius, sigma}, {0, 0, 0, 0}, {0, 0, 0, 0})
		h1 := i32(len(b.bake_effect_heads))
		append(&b.bake_effect_heads, head1)
		noise_p := V4{clamp(p.noise_amount, 0, 1), max(p.noise_scale, 0), p.noise_phase, 0}
		if !vk_fin4(noise_p) { noise_p = {0, 0, 0, 0} }
		head2 := effect_make_head(c.rect, radii, bake, fwd, has_xf,
			{0, 1, radius, sigma}, noise_p, {p.tint.r, p.tint.g, p.tint.b, p.tint.a})
		h2 := i32(len(b.bake_effect_heads))
		append(&b.bake_effect_heads, head2)
		ridx := i32(len(b.effect_runs))
		append(&b.effect_runs, Effect_Run{
			kind = .Blur, head_idx = h2, blur_head_idx = h1, grad_idx = -1, copy_bounds = cb,
		})
		aabb, has_b := r.cmd_bounds(cl, c, b.scene_w, b.scene_h)
		append(&b.draw_runs, Draw_Run{
			tag = .Effect, blend = c.blend, aliased = c.coverage == .Aliased,
			first = 0, count = 1, layer = i32(c.layer), aux = ridx,
			bounds = aabb, has_bounds = has_b,
		})
	}
}

bake_custom :: proc(b: ^Backend, cl: ^r.CmdList, c: ^r.Cmd, bake: Clip_Bake, fwd: r.Xform, has_xf: bool) {
	if c.payload < 0 || int(c.payload) >= len(cl.customs) { b.errors += 1; return }
	p := &cl.customs[c.payload]
	entry := custom_shader_resolve(b, p.shader_id)
	if entry == nil { b.errors += 1; return }
	if p.data_off < 0 || p.data_off % 256 != 0 || p.data_len < 0 { b.errors += 1; return }
	if int(p.data_off) + int(p.data_len) > len(cl.custom_data) { b.errors += 1; return }
	if u32(p.data_len) != entry.desc.data_size { b.errors += 1; return }
	if !vk_fin4(c.rect) { b.errors += 1; return }
	head := effect_make_head(c.rect, {0, 0, 0, 0}, bake, fwd, has_xf, {0, 0, 0, 0}, {1, 0, 0, 0}, {0, 0, 0, 0})
	hidx := i32(len(b.bake_effect_heads))
	append(&b.bake_effect_heads, head)
	run := Effect_Run{
		kind = .Custom, head_idx = hidx, blur_head_idx = -1, grad_idx = -1,
		shader_id = entry.id, user_off = p.data_off,
		reads_backdrop = entry.desc.reads_backdrop,
	}
	if entry.desc.reads_backdrop {
		minx, miny, maxx, maxy := effect_screen_aabb(c.rect, fwd, has_xf)
		cb := clamp_bounds_i(minx, miny, maxx, maxy, CUSTOM_SNAPSHOT_MARGIN, b.scene_w, b.scene_h)
		if cb[2] <= 0 || cb[3] <= 0 { return }
		run.copy_bounds = cb
	}
	ridx := i32(len(b.effect_runs))
	append(&b.effect_runs, run)
	aabb, has_b := r.cmd_bounds(cl, c, b.scene_w, b.scene_h)
	append(&b.draw_runs, Draw_Run{
		tag = .Custom, blend = c.blend, aliased = c.coverage == .Aliased,
		first = 0, count = 1, layer = i32(c.layer), aux = ridx,
		bounds = aabb, has_bounds = has_b,
	})
}

upload_effect_buffers :: proc(b: ^Backend, cl: ^r.CmdList, slot: int) {
	usage := vk.BufferUsageFlags{.UNIFORM_BUFFER, .TRANSFER_DST}
	old := b.effect_ubo_buf[slot].buf
	upload_buffer(b, &b.effect_ubo_buf[slot], bytes_of(b.bake_effect_heads[:]), usage)
	if b.effect_ubo_buf[slot].buf != old { b.effect_sets_dirty[slot] = true }
	old = b.grad_ubo_buf[slot].buf
	upload_buffer(b, &b.grad_ubo_buf[slot], bytes_of(b.bake_grads[:]), usage)
	if b.grad_ubo_buf[slot].buf != old { b.effect_sets_dirty[slot] = true }

	max_range: u32 = 16
	for e in b.custom_shaders {
		if e.alive && e.set_range > max_range { max_range = e.set_range }
	}
	need := len(cl.custom_data) + int(max_range)
	if need > b.custom_ubo_buf[slot].cap {
		new_cap := max(need, b.custom_ubo_buf[slot].cap * 2)
		nb, err := buffer_alloc(b, new_cap, usage)
		if err != .None {
			b.errors += 1
		} else {
			retire_buffer(b, b.custom_ubo_buf[slot])
			b.custom_ubo_buf[slot] = nb
			b.effect_sets_dirty[slot] = true
		}
	}
	if len(cl.custom_data) > 0 {
		old = b.custom_ubo_buf[slot].buf
		upload_buffer(b, &b.custom_ubo_buf[slot], cl.custom_data[:], usage)
		if b.custom_ubo_buf[slot].buf != old { b.effect_sets_dirty[slot] = true }
	}
}

// apply_clip_scissor narrows the dynamic scissor to the baked clip bounds
// for a custom-shader draw; returns true when the caller must restore the
// full-viewport scissor afterward. The full Clip_Bake also rides the
// bound Effect_Head_UBO (binding 2) and the path mask rides clip_atlas_img
// (binding 0), so custom shaders can apply rounded-rect SDF/path coverage.
apply_clip_scissor :: proc(b: ^Backend, cb: vk.CommandBuffer, head: ^Effect_Head_UBO) -> bool {
	if head.ctype == 0 { return false }
	x0 := max(i32(math.floor_f32(head.clip0[0])), 0)
	y0 := max(i32(math.floor_f32(head.clip0[1])), 0)
	x1 := min(i32(math.ceil_f32(head.clip0[0] + head.clip0[2])), b.scene_w)
	y1 := min(i32(math.ceil_f32(head.clip0[1] + head.clip0[3])), b.scene_h)
	w := max(x1 - x0, 0)
	h := max(y1 - y0, 0)
	sc := vk.Rect2D{offset = {x0, y0}, extent = {u32(w), u32(h)}}
	b.disp.CmdSetScissor(cb, 0, 1, &sc)
	return true
}

reset_full_scissor :: proc(b: ^Backend, cb: vk.CommandBuffer) {
	sc := vk.Rect2D{offset = {}, extent = {u32(b.scene_w), u32(b.scene_h)}}
	b.disp.CmdSetScissor(cb, 0, 1, &sc)
}

// snapshot_copy copies a clamped target region into the shared snapshot
// image and leaves both images ready for sampling/resuming the target
// render pass (target in COLOR_ATTACHMENT_OPTIMAL).
snapshot_copy :: proc(b: ^Backend, cb: vk.CommandBuffer, target: vk.Image, bounds: [4]i32) -> bool {
	if target == 0 || b.snapshot.img == 0 { return false }
	x0 := max(bounds[0], 0)
	y0 := max(bounds[1], 0)
	x1 := min(bounds[0] + bounds[2], b.scene_w)
	y1 := min(bounds[1] + bounds[3], b.scene_h)
	if x1 <= x0 || y1 <= y0 { return false }
	img_barrier(b, cb, target, .SHADER_READ_ONLY_OPTIMAL, .TRANSFER_SRC_OPTIMAL, {.COLOR}, 1,
		{.COLOR_ATTACHMENT_OUTPUT, .FRAGMENT_SHADER}, {.TRANSFER},
		{.COLOR_ATTACHMENT_WRITE, .SHADER_READ}, {.TRANSFER_READ})
	snap_old: vk.ImageLayout = .SHADER_READ_ONLY_OPTIMAL
	snap_src_stage: vk.PipelineStageFlags = {.FRAGMENT_SHADER}
	snap_src_access: vk.AccessFlags = {.SHADER_READ}
	if !b.snapshot_inited {
		snap_old = .UNDEFINED
		snap_src_stage = {.TOP_OF_PIPE}
		snap_src_access = {}
	}
	img_barrier(b, cb, b.snapshot.img, snap_old, .TRANSFER_DST_OPTIMAL, {.COLOR}, 1,
		snap_src_stage, {.TRANSFER}, snap_src_access, {.TRANSFER_WRITE})
	sub := vk.ImageSubresourceLayers{aspectMask = {.COLOR}, mipLevel = 0, baseArrayLayer = 0, layerCount = 1}
	cp := vk.ImageCopy{
		srcSubresource = sub,
		srcOffset = {x0, y0, 0},
		dstSubresource = sub,
		dstOffset = {x0, y0, 0},
		extent = {u32(x1 - x0), u32(y1 - y0), 1},
	}
	b.disp.CmdCopyImage(cb, target, .TRANSFER_SRC_OPTIMAL, b.snapshot.img, .TRANSFER_DST_OPTIMAL, 1, &cp)
	img_barrier(b, cb, b.snapshot.img, .TRANSFER_DST_OPTIMAL, .SHADER_READ_ONLY_OPTIMAL, {.COLOR}, 1,
		{.TRANSFER}, {.FRAGMENT_SHADER}, {.TRANSFER_WRITE}, {.SHADER_READ})
	img_barrier(b, cb, target, .TRANSFER_SRC_OPTIMAL, .COLOR_ATTACHMENT_OPTIMAL, {.COLOR}, 1,
		{.TRANSFER}, {.COLOR_ATTACHMENT_OUTPUT}, {.TRANSFER_READ}, {.COLOR_ATTACHMENT_READ, .COLOR_ATTACHMENT_WRITE})
	b.snapshot_inited = true
	return true
}

effect_pipeline_make :: proc(b: ^Backend, key: Pipe_Key, vert, frag: vk.ShaderModule, rp: vk.RenderPass, spec: [3]u32, spec_count: u32, blend_enable: bool, blend: r.Blend_Mode, dual_src: bool) -> vk.Pipeline {
	for p in b.pipes {
		if p.key == key { return p.pipe }
	}
	if vert == 0 || frag == 0 { return 0 }
	spec_map: [3]vk.SpecializationMapEntry
	for i in 0..<int(spec_count) {
		spec_map[i] = vk.SpecializationMapEntry{constantID = u32(i), offset = u32(i * 4), size = 4}
	}
	vals := spec
	spec_info := vk.SpecializationInfo{
		mapEntryCount = spec_count, pMapEntries = &spec_map[0],
		dataSize = int(spec_count * 4), pData = &vals[0],
	}
	vi := vk.PipelineVertexInputStateCreateInfo{sType = .PIPELINE_VERTEX_INPUT_STATE_CREATE_INFO}
	ba := blend_enable ? blend_attachment_for(blend, dual_src) : vk.PipelineColorBlendAttachmentState{colorWriteMask = {.R, .G, .B, .A}}
	pipe := create_graphics_pipeline(b, vert, frag, &spec_info, &vi, ba, b.effect_pipe_layout, rp)
	if pipe == 0 { return 0 }
	append(&b.pipes, Pipe_Entry{key = key, pipe = pipe})
	return pipe
}

grad_pipeline_get :: proc(b: ^Backend, blend: r.Blend_Mode, aliased: bool) -> vk.Pipeline {
	key := Pipe_Key{
		tag = PIPE_KEY_GRAD, blend = u8(blend), aliased = aliased,
		rp = b.scene_pass, fmt = b.scene_fmt,
	}
	spec := [3]u32{u32(blend), aliased ? 1 : 0, 0}
	return effect_pipeline_make(b, key, b.effect_vert, b.grad_frag, b.scene_pass, spec, 2, true, blend, b.has_dual_src_blend)
}

blur1_pipeline_get :: proc(b: ^Backend) -> vk.Pipeline {
	key := Pipe_Key{
		tag = PIPE_KEY_BLUR1, blend = u8(r.Blend_Mode.Over), aliased = false,
		rp = b.blur_pass, fmt = b.scene_fmt,
	}
	spec := [3]u32{0, 0, 0}
	return effect_pipeline_make(b, key, b.effect_vert, b.blur_frag, b.blur_pass, spec, 3, false, .Over, false)
}

blur2_pipeline_get :: proc(b: ^Backend, blend: r.Blend_Mode, aliased: bool) -> vk.Pipeline {
	key := Pipe_Key{
		tag = PIPE_KEY_BLUR2, blend = u8(blend), aliased = aliased,
		rp = b.scene_pass, fmt = b.scene_fmt,
	}
	spec := [3]u32{u32(blend), aliased ? 1 : 0, 1}
	return effect_pipeline_make(b, key, b.effect_vert, b.blur_frag, b.scene_pass, spec, 3, true, blend, false)
}

custom_pipeline_get :: proc(b: ^Backend, entry: ^Custom_Shader_Entry, blend: r.Blend_Mode, aliased: bool) -> vk.Pipeline {
	vert := entry.vert_mod != 0 ? entry.vert_mod : b.effect_vert
	key := Pipe_Key{
		tag = PIPE_KEY_CUSTOM, blend = u8(blend), aliased = aliased,
		rp = b.scene_pass, fmt = b.scene_fmt, aux = entry.id,
	}
	spec := [3]u32{u32(blend), aliased ? 1 : 0, 0}
	return effect_pipeline_make(b, key, vert, entry.frag_mod, b.scene_pass, spec, 2, true, blend, false)
}
