package vk_backend

// CmdList welding (backend execution): records -> SSBO
// instance runs grouped stably by (tag, blend, coverage, clip, layer)
// with global paint order preserved (merge only consecutive compatible
// records, never reorder). Pipelines cached per (tag, blend, aliased).
// Instance layouts mirror the GLSL std430 structs exactly (16B vec4
// alignment made explicit with Odin padding fields).

import "core:mem"
import "core:sync"
import vk "vendor:vulkan"
import r "chiib:render"
import t "chiib:text"

V4 :: [4]f32

// Comp_Push is the composite shader push-constant payload: scene-linear
// exposure/limit, premultiply flag, and pre-transform rotation index.
Comp_Push :: struct {
	lw:      f32,
	premult: f32,
	pre_rot: u32,
	_pad:    u32,
}

Inst_Head :: struct {
	rect:      V4,
	clip0:     V4,
	clip1:     V4,
	clip_type: u32,
	_pad:      u32,
	_pad2:     [2]u32, // std430: next vec4 at offset 64
	xf0:       V4, // paint transform row0: (a, b, tx, has)
	xf1:       V4, // paint transform row1: (c, d, ty, 0)
}

Rect_Inst :: struct {
	head:       Inst_Head,
	fill:       V4,
	radii:      V4,
	border_col: V4,
	misc:       V4, // x border_w, y shadow blur (shadow inst only)
	shadow_col: V4,
}

Text_Inst :: struct {
	head:      Inst_Head,
	quad:      V4, // atlas px rect (origin, size)
	color:     V4,
	use_color: u32,
	_p0:       u32,
	_p1:       u32,
	_p2:       u32,
}

Image_Inst :: struct {
	head: Inst_Head,
	src:  V4,
	tint: V4,
	meta: [4]u32, // x tex slot, y sampler variant, z max_lod float bits, w unused
}


shader_pair :: proc(b: ^Backend, tag: r.Cmd_Tag) -> (vk.ShaderModule, vk.ShaderModule) {
	switch tag {
	case .Rect: return b.shaders[0], b.shaders[1]
	case .Text: return b.shaders[2], b.shaders[3]
	case .Image: return b.shaders[4], b.shaders[5]
	case .Path: return b.path_vert, b.path_frag
	case .Effect, .Custom: return 0, 0
	}
	return 0, 0
}

tag_index :: proc(tag: r.Cmd_Tag) -> int {
	#partial switch tag {
	case .Rect: return 0
	case .Text: return 1
	case .Image: return 2
	case .Path: return 3
	case: return -1
	}
}

blend_config :: proc(mode: r.Blend_Mode, dual_src: bool) -> (vk.BlendFactor, vk.BlendFactor, vk.BlendFactor, vk.BlendFactor) {
	// returns srcRGB, dstRGB, srcA, dstA (formulations per rect.frag header)
	switch mode {
	case .Over: return .SRC_ALPHA, .ONE_MINUS_SRC_ALPHA, .ONE, .ONE_MINUS_SRC_ALPHA
	case .Premult_Over: return .ONE, .ONE_MINUS_SRC_ALPHA, .ONE, .ONE_MINUS_SRC_ALPHA
	case .Additive: return .ONE, .ONE, .ONE, .ONE
	case .Copy:
		if dual_src { return .ONE, .ONE_MINUS_SRC1_ALPHA, .ONE, .ONE_MINUS_SRC1_ALPHA }
		return .ONE, .ONE_MINUS_SRC_ALPHA, .ONE, .ONE_MINUS_SRC_ALPHA
	case .Erase: return .ZERO, .ONE_MINUS_SRC_ALPHA, .ZERO, .ONE_MINUS_SRC_ALPHA
	}
	return .ONE, .ZERO, .ONE, .ZERO
}

// vertex_input_for fills caller-owned description arrays for a tag.
// Attribute locations/offsets mirror the .vert shaders and the Odin
// instance structs (Inst_Head 64B: rect@0, clip0@16, clip1@32,
// meta2@48; payloads at 64+). Path uses two bindings: binding 0
// (VERTEX rate) holds Path_Vert (12 B), binding 1 (INSTANCE rate)
// holds Path_Batch (64 B). SSBO instancing is avoided: this
// environment's Mesa drivers crash compiling SSBO shaders — attributes
// are the robust path.
vertex_input_for :: proc(tag: r.Cmd_Tag, bindings: ^[2]vk.VertexInputBindingDescription, attrs: ^[10]vk.VertexInputAttributeDescription) -> vk.PipelineVertexInputStateCreateInfo {
	F4 := vk.Format.R32G32B32A32_SFLOAT
	U4 := vk.Format.R32G32B32A32_UINT
	U2 := vk.Format.R32G32_UINT
	nattr := 0
	add :: proc(attrs: ^[10]vk.VertexInputAttributeDescription, n: ^int, binding: u32, loc, off: u32, fmt: vk.Format) {
		attrs[n^] = vk.VertexInputAttributeDescription{location = loc, binding = binding, format = fmt, offset = off}
		n^ += 1
	}
	stride: u32 = 0
	binding_count: u32 = 1
	#partial switch tag {
	case .Rect:
		stride = u32(size_of(Rect_Inst))
		add(attrs, &nattr, 0, 0, 0, F4); add(attrs, &nattr, 0, 1, 16, F4); add(attrs, &nattr, 0, 2, 32, F4)
		add(attrs, &nattr, 0, 3, 48, U2); add(attrs, &nattr, 0, 4, 96, F4); add(attrs, &nattr, 0, 5, 112, F4)
		add(attrs, &nattr, 0, 6, 128, F4); add(attrs, &nattr, 0, 7, 144, F4)
		add(attrs, &nattr, 0, 8, 64, F4); add(attrs, &nattr, 0, 9, 80, F4)
	case .Text:
		stride = u32(size_of(Text_Inst))
		add(attrs, &nattr, 0, 0, 0, F4); add(attrs, &nattr, 0, 1, 16, F4); add(attrs, &nattr, 0, 2, 32, F4)
		add(attrs, &nattr, 0, 3, 48, U2); add(attrs, &nattr, 0, 4, 96, F4); add(attrs, &nattr, 0, 5, 112, F4)
		add(attrs, &nattr, 0, 6, 128, U4)
		add(attrs, &nattr, 0, 7, 64, F4); add(attrs, &nattr, 0, 8, 80, F4)
	case .Image:
		stride = u32(size_of(Image_Inst))
		add(attrs, &nattr, 0, 0, 0, F4); add(attrs, &nattr, 0, 1, 16, F4); add(attrs, &nattr, 0, 2, 32, F4)
		add(attrs, &nattr, 0, 3, 48, U2); add(attrs, &nattr, 0, 4, 96, F4); add(attrs, &nattr, 0, 5, 112, F4)
		add(attrs, &nattr, 0, 6, 128, U4)
		add(attrs, &nattr, 0, 7, 64, F4); add(attrs, &nattr, 0, 8, 80, F4)
	case .Path:
		binding_count = 2
		bindings[0] = vk.VertexInputBindingDescription{binding = 0, stride = u32(size_of(Path_Vert)), inputRate = .VERTEX}
		bindings[1] = vk.VertexInputBindingDescription{binding = 1, stride = u32(size_of(Path_Batch)), inputRate = .INSTANCE}
		add(attrs, &nattr, 0, 0, 0, vk.Format.R32G32_SFLOAT)
		add(attrs, &nattr, 0, 1, 8, vk.Format.R32_SFLOAT)
		add(attrs, &nattr, 1, 2, 0, F4)
		add(attrs, &nattr, 1, 3, 16, F4)
		add(attrs, &nattr, 1, 4, 32, F4)
		add(attrs, &nattr, 1, 5, 48, vk.Format.R32_UINT)
		add(attrs, &nattr, 1, 6, 52, vk.Format.R32G32_SFLOAT)
	case:
	}
	if tag != .Path {
		bindings[0] = vk.VertexInputBindingDescription{binding = 0, stride = stride, inputRate = vk.VertexInputRate.INSTANCE}
	}
	return vk.PipelineVertexInputStateCreateInfo{
		sType = .PIPELINE_VERTEX_INPUT_STATE_CREATE_INFO,
		vertexBindingDescriptionCount = binding_count,
		pVertexBindingDescriptions = &bindings[0],
		vertexAttributeDescriptionCount = u32(nattr),
		pVertexAttributeDescriptions = &attrs[0],
	}
}

// create_graphics_pipeline builds a standard 2D graphics pipeline with
// dynamic viewport/scissor, no depth/cull, and the supplied stages/input/blend.
create_graphics_pipeline :: proc(
	b: ^Backend,
	vert, frag: vk.ShaderModule,
	spec_info: ^vk.SpecializationInfo,
	vi: ^vk.PipelineVertexInputStateCreateInfo,
	ba: vk.PipelineColorBlendAttachmentState,
	layout: vk.PipelineLayout,
	render_pass: vk.RenderPass,
) -> vk.Pipeline {
	stages := [2]vk.PipelineShaderStageCreateInfo{
		{sType = .PIPELINE_SHADER_STAGE_CREATE_INFO, stage = {.VERTEX}, module = vert, pName = "main"},
		{sType = .PIPELINE_SHADER_STAGE_CREATE_INFO, stage = {.FRAGMENT}, module = frag, pName = "main", pSpecializationInfo = spec_info},
	}
	ia := vk.PipelineInputAssemblyStateCreateInfo{sType = .PIPELINE_INPUT_ASSEMBLY_STATE_CREATE_INFO, topology = .TRIANGLE_LIST}
	vp := vk.PipelineViewportStateCreateInfo{sType = .PIPELINE_VIEWPORT_STATE_CREATE_INFO, viewportCount = 1, scissorCount = 1}
	rs := vk.PipelineRasterizationStateCreateInfo{sType = .PIPELINE_RASTERIZATION_STATE_CREATE_INFO, polygonMode = .FILL, cullMode = {}, frontFace = .COUNTER_CLOCKWISE, lineWidth = 1.0}
	ms := vk.PipelineMultisampleStateCreateInfo{sType = .PIPELINE_MULTISAMPLE_STATE_CREATE_INFO, rasterizationSamples = {._1}}
	ba_local := ba
	cb := vk.PipelineColorBlendStateCreateInfo{sType = .PIPELINE_COLOR_BLEND_STATE_CREATE_INFO, attachmentCount = 1, pAttachments = &ba_local}
	ds := vk.PipelineDepthStencilStateCreateInfo{sType = .PIPELINE_DEPTH_STENCIL_STATE_CREATE_INFO}
	dyn := [2]vk.DynamicState{.VIEWPORT, .SCISSOR}
	dci := vk.PipelineDynamicStateCreateInfo{sType = .PIPELINE_DYNAMIC_STATE_CREATE_INFO, dynamicStateCount = 2, pDynamicStates = &dyn[0]}
	ci := vk.GraphicsPipelineCreateInfo{
		sType = .GRAPHICS_PIPELINE_CREATE_INFO,
		stageCount = 2, pStages = &stages[0],
		pVertexInputState = vi, pInputAssemblyState = &ia, pViewportState = &vp,
		pRasterizationState = &rs, pMultisampleState = &ms, pDepthStencilState = &ds,
		pColorBlendState = &cb, pDynamicState = &dci,
		layout = layout, renderPass = render_pass, subpass = 0,
	}
	pipe: vk.Pipeline
	if b.disp.CreateGraphicsPipelines(b.device, 0, 1, &ci, nil, &pipe) != .SUCCESS {
		b.errors += 1
		return 0
	}
	return pipe
}

blend_attachment_for :: proc(blend: r.Blend_Mode, dual_src: bool) -> vk.PipelineColorBlendAttachmentState {
	sr, dr, sa, da := blend_config(blend, dual_src)
	return vk.PipelineColorBlendAttachmentState{
		blendEnable = true,
		srcColorBlendFactor = sr, dstColorBlendFactor = dr, colorBlendOp = .ADD,
		srcAlphaBlendFactor = sa, dstAlphaBlendFactor = da, alphaBlendOp = .ADD,
		colorWriteMask = {.R, .G, .B, .A},
	}
}

pipeline_get :: proc(b: ^Backend, tag: r.Cmd_Tag, blend: r.Blend_Mode, aliased: bool, render_pass: vk.RenderPass) -> vk.Pipeline {
	fmt := b.scene_fmt
	if render_pass == b.clip_pass { fmt = .R8_UNORM }
	key := Pipe_Key{tag = u8(tag), blend = u8(blend), aliased = aliased, rp = render_pass, fmt = fmt}
	for p in b.pipes {
		if p.key == key { return p.pipe }
	}
	vert, frag := shader_pair(b, tag)
	if vert == 0 || frag == 0 { return 0 }
	spec_vals := [2]u32{u32(blend), aliased ? 1 : 0}
	spec_map := [2]vk.SpecializationMapEntry{{constantID = 0, offset = 0, size = 4}, {constantID = 1, offset = 4, size = 4}}
	spec_info := vk.SpecializationInfo{mapEntryCount = 2, pMapEntries = &spec_map[0], dataSize = 8, pData = &spec_vals[0]}
	vbinds: [2]vk.VertexInputBindingDescription
	vattrs: [10]vk.VertexInputAttributeDescription
	vi := vertex_input_for(tag, &vbinds, &vattrs)
	pcr := vk.PushConstantRange{stageFlags = {.VERTEX, .FRAGMENT}, offset = 0, size = 16}
	ti := int(tag_index(tag))
	pipe_layout := b.pipe_layouts[ti]
	if pipe_layout == 0 {
		lci := vk.PipelineLayoutCreateInfo{
			sType = .PIPELINE_LAYOUT_CREATE_INFO,
			setLayoutCount = 1, pSetLayouts = &b.desc_layouts[ti],
			pushConstantRangeCount = 1, pPushConstantRanges = &pcr,
		}
		if b.disp.CreatePipelineLayout(b.device, &lci, nil, &pipe_layout) != .SUCCESS { return 0 }
		b.pipe_layouts[ti] = pipe_layout
	}
	pipe := create_graphics_pipeline(b, vert, frag, &spec_info, &vi, blend_attachment_for(blend, b.has_dual_src_blend), pipe_layout, render_pass)
	if pipe == 0 { return 0 }
	append(&b.pipes, Pipe_Entry{key = key, pipe = pipe})
	return pipe
}

// comp_pipeline: final composite (SPACE spec) or layer blit (SPACE=4).
comp_pipeline_get :: proc(b: ^Backend, space: u32, target_is_swap: bool, swap_rp: vk.RenderPass = 0) -> vk.Pipeline {
	rp := target_is_swap ? swap_rp : b.scene_pass
	key := Pipe_Key{tag = 200 + u8(space), blend = u8(r.Blend_Mode.Over), aliased = target_is_swap, rp = rp}
	for p in b.pipes {
		if p.key == key { return p.pipe }
	}
	spec_vals := [1]u32{space}
	spec_map := [1]vk.SpecializationMapEntry{{constantID = 0, offset = 0, size = 4}}
	spec_info := vk.SpecializationInfo{mapEntryCount = 1, pMapEntries = &spec_map[0], dataSize = 4, pData = &spec_vals[0]}
	vi := vk.PipelineVertexInputStateCreateInfo{sType = .PIPELINE_VERTEX_INPUT_STATE_CREATE_INFO}
	ba := vk.PipelineColorBlendAttachmentState{
		blendEnable = b32(space == 4), // layer blit composites Over; final composite replaces
		srcColorBlendFactor = .ONE, dstColorBlendFactor = .ONE_MINUS_SRC_ALPHA, colorBlendOp = .ADD,
		srcAlphaBlendFactor = .ONE, dstAlphaBlendFactor = .ONE_MINUS_SRC_ALPHA, alphaBlendOp = .ADD,
		colorWriteMask = {.R, .G, .B, .A},
	}
	pipe_layout := b.comp_pipe_layout
	if pipe_layout == 0 {
		pcr := vk.PushConstantRange{stageFlags = {.FRAGMENT}, offset = 0, size = 16}
		lci := vk.PipelineLayoutCreateInfo{
			sType = .PIPELINE_LAYOUT_CREATE_INFO,
			setLayoutCount = 1, pSetLayouts = &b.comp_layout,
			pushConstantRangeCount = 1, pPushConstantRanges = &pcr,
		}
		if b.disp.CreatePipelineLayout(b.device, &lci, nil, &pipe_layout) != .SUCCESS { return 0 }
		b.comp_pipe_layout = pipe_layout
	}
	pipe := create_graphics_pipeline(b, b.comp_vert, b.comp_frag, &spec_info, &vi, ba, pipe_layout, rp)
	if pipe == 0 { return 0 }
	append(&b.pipes, Pipe_Entry{key = key, pipe = pipe})
	return pipe
}

// --- render passes -----------------------------------------------------------

make_render_pass :: proc(b: ^Backend, fmt: vk.Format, load_op: vk.AttachmentLoadOp, initial_layout, final_layout: vk.ImageLayout) -> vk.RenderPass {
	att := vk.AttachmentDescription{
		format = fmt,
		samples = {._1},
		loadOp = load_op,
		storeOp = .STORE,
		initialLayout = initial_layout,
		finalLayout = final_layout,
	}
	ref := vk.AttachmentReference{attachment = 0, layout = .COLOR_ATTACHMENT_OPTIMAL}
	sub := vk.SubpassDescription{pipelineBindPoint = .GRAPHICS, colorAttachmentCount = 1, pColorAttachments = &ref}
	dep := vk.SubpassDependency{
		srcSubpass = vk.SUBPASS_EXTERNAL,
		dstSubpass = 0,
		srcStageMask = {.COLOR_ATTACHMENT_OUTPUT, .EARLY_FRAGMENT_TESTS, .FRAGMENT_SHADER, .TRANSFER},
		dstStageMask = {.COLOR_ATTACHMENT_OUTPUT},
		srcAccessMask = {.COLOR_ATTACHMENT_WRITE, .SHADER_READ, .TRANSFER_READ},
		dstAccessMask = {.COLOR_ATTACHMENT_READ, .COLOR_ATTACHMENT_WRITE},
		dependencyFlags = {.BY_REGION},
	}
	ci := vk.RenderPassCreateInfo{
		sType = .RENDER_PASS_CREATE_INFO,
		attachmentCount = 1, pAttachments = &att,
		subpassCount = 1, pSubpasses = &sub,
		dependencyCount = 1, pDependencies = &dep,
	}
	rp: vk.RenderPass
	if b.disp.CreateRenderPass(b.device, &ci, nil, &rp) != .SUCCESS { b.errors += 1; return 0 }
	return rp
}

// --- descriptor writes (on dirty: SSBO regrow / registry / atlas changes) ---

desc_write_image :: proc(b: ^Backend, set: vk.DescriptorSet, binding: u32, ty: vk.DescriptorType, view: vk.ImageView, sampler: vk.Sampler, layout: vk.ImageLayout = .SHADER_READ_ONLY_OPTIMAL) {
	ii := vk.DescriptorImageInfo{imageView = view, sampler = sampler, imageLayout = layout}
	w := vk.WriteDescriptorSet{
		sType = .WRITE_DESCRIPTOR_SET,
		dstSet = set, dstBinding = binding, dstArrayElement = 0,
		descriptorCount = 1, descriptorType = ty,
		pImageInfo = &ii,
	}
	b.disp.UpdateDescriptorSets(b.device, 1, &w, 0, nil)
}

// refresh_descriptors rewrites persistent sets when the texture
// registry / atlases changed (desc_dirty) or the points buffer was
// reallocated (texel view identity). Instance data rides vertex
// buffers now — no SSBO writes remain (Mesa SSBO-compile crash).
refresh_descriptors :: proc(b: ^Backend) {
	slot := b.frame_slot % MAX_IN_FLIGHT
	if !b.effect_sets_dirty[slot] && !b.desc_dirty { return }
	// Shared descriptor sets (inst_sets / comp_set) require draining the
	// other slot before rewriting; per-slot effect sets only need our own
	// slot's fence (already waited at render_frame_to entry).
	if b.desc_dirty {
		wait_all_fences(b)
	}
	if b.effect_sets_dirty[slot] {
		b.effect_sets_dirty[slot] = false
		effect_refresh_sets(b, slot)
	}
	if !b.desc_dirty { return }
	b.desc_dirty = false

	if b.clip_atlas_img.view != 0 {
		clip_smp := sampler_variant(b, .Clamp_To_Edge, false)
		desc_write_image(b, b.inst_sets[0], 0, .COMBINED_IMAGE_SAMPLER, b.clip_atlas_img.view, clip_smp, .GENERAL)
		desc_write_image(b, b.inst_sets[1], 0, .COMBINED_IMAGE_SAMPLER, b.clip_atlas_img.view, clip_smp, .GENERAL)
		desc_write_image(b, b.inst_sets[3], 1, .COMBINED_IMAGE_SAMPLER, b.clip_atlas_img.view, clip_smp, .GENERAL)
	}
	if b.glyph_alpha_img.view != 0 {
		desc_write_image(b, b.inst_sets[1], 1, .COMBINED_IMAGE_SAMPLER, b.glyph_alpha_img.view, sampler_variant(b, .Clamp_To_Edge, false), .GENERAL)
	}
	if b.glyph_color_img.view != 0 {
		desc_write_image(b, b.inst_sets[1], 2, .COMBINED_IMAGE_SAMPLER, b.glyph_color_img.view, sampler_variant(b, .Clamp_To_Edge, false), .GENERAL)
	}
	if b.scene.view != 0 {
		desc_write_image(b, b.comp_set, 0, .COMBINED_IMAGE_SAMPLER, b.scene.view,
			sampler_variant(b, .Clamp_To_Edge, false), .SHADER_READ_ONLY_OPTIMAL)
	}

	// texs[] array + sampler variants on the growable image set
	texture_descriptor_write_bindings(b, b.inst_sets[2])
}

VK_WHOLE_SIZE :: vk.DeviceSize(0xFFFFFFFFFFFFFFFF)


pipe_layouts_for :: proc(b: ^Backend, tag: r.Cmd_Tag) -> vk.PipelineLayout {
	ti := tag_index(tag)
	if ti < 0 { return 0 }
	return b.pipe_layouts[ti]
}

// --- frame bake + submit -------------------------------------------------------

Draw_Run :: struct {
	tag:        r.Cmd_Tag,
	blend:      r.Blend_Mode,
	aliased:    bool,
	first:      i32, // instance offset in tag buffer
	count:      i32,
	layer:      i32,
	aux:        i32, // Effect_Run index for Effect/Custom records
	external:   bool, // external-YCbCr image texture run
	tex_idx:    u32,
	tex_gen:    u32,
	bounds:     [4]f32, // conservative union AABB [x0, y0, x1, y1] in scene px
	has_bounds: bool,
}

Frame_Ops :: struct {
	runs:      [dynamic]Draw_Run,
	layer_events: [dynamic]i32, // interleaved markers are encoded in runs' layer field instead
}

bake_clear :: proc(b: ^Backend) {
	clear(&b.bake_rects)
	clear(&b.bake_texts)
	clear(&b.bake_images)
	clear(&b.bake_path_verts)
	clear(&b.bake_path_batches)
	clear(&b.path_batch_ranges)
	clear(&b.bake_effect_heads)
	clear(&b.bake_grads)
	clear(&b.effect_runs)
	clear(&b.draw_runs)
}

// render_frame welds + submits one CmdList into the scene (and
// presents when a surface is attached). cache may be nil (no text).
// Returns Err_Swapchain_Out_Of_Date when the surface must resize —
// typed; the shell recreates and retries (recovery contract).
Frame_Result :: enum { Ok, Out_Of_Date, Device_Lost, Skipped }

// Bounded image acquire: a hidden/occluded window never hangs the loop.
ACQUIRE_TIMEOUT_NS :: u64(100_000_000)

acquire_frame_result :: proc(res: vk.Result) -> Frame_Result {
	if res == .ERROR_OUT_OF_DATE_KHR { return .Out_Of_Date }
	if res == .SUBOPTIMAL_KHR {
		when ODIN_PLATFORM_SUBTARGET == .Android { return .Out_Of_Date }
	}
	if res == .TIMEOUT || res == .NOT_READY { return .Skipped }
	if res != .SUCCESS && res != .SUBOPTIMAL_KHR { return .Device_Lost }
	return .Ok
}

present_frame_result :: proc(res: vk.Result) -> Frame_Result {
	if res == .ERROR_OUT_OF_DATE_KHR { return .Out_Of_Date }
	if res == .SUBOPTIMAL_KHR {
		when ODIN_PLATFORM_SUBTARGET == .Android { return .Out_Of_Date }
	}
	if res != .SUCCESS && res != .SUBOPTIMAL_KHR { return .Device_Lost }
	return .Ok
}

vk_resolve_tex_epoch :: proc(tex_idx, tex_gen: u32, user: rawptr) -> u64 {
	b := (^Backend)(user)
	if b == nil || int(tex_idx) >= len(b.texs) {
		return 0
	}
	e := &b.texs[tex_idx]
	if !e.alive || e.gen != tex_gen {
		return 0
	}
	return e.content_epoch
}

frame_needs_effect_scratch :: proc(b: ^Backend) -> bool {
	for &er in b.effect_runs {
		if er.kind == .Blur || (er.kind == .Custom && er.reads_backdrop) {
			return true
		}
	}
	return false
}

has_dirty_canvases :: proc(b: ^Backend) -> bool {
	for &c in b.canvases {
		if c.alive && c.dirty {
			return true
		}
	}
	return false
}

render_frame_to :: proc(b: ^Backend, th: Target_Handle, cl: ^r.CmdList, cache: ^t.Cache) -> Frame_Result {
	slot := b.frame_slot % MAX_IN_FLIGHT
	if !wait_slot_fence(b, slot) { return .Device_Lost }
	b.slot_done_serials[slot] = b.slot_serials[slot]
	retire_flush(b)
	target := target_at(b, th)
	have_surface := target != nil && target.surface != 0 && target.swapchain != 0
	w := b.scene_w
	h := b.scene_h
	if have_surface {
		w = target.logical_w
		h = target.logical_h
		if w <= 0 || h <= 0 { w = i32(target.swap_extent.width); h = i32(target.swap_extent.height) }
		if w > 0 && h > 0 {
			need_target_recreate := target.scene_w != w || target.scene_h != h || target.scene.img == 0 || target.scene_fb == 0
			need_global_recreate := w > b.scene_w || h > b.scene_h
			if (need_target_recreate || need_global_recreate) && target.last_slot >= 0 && target.last_slot != slot {
				wait_slot_fence(b, target.last_slot)
				b.slot_done_serials[target.last_slot] = b.slot_serials[target.last_slot]
				retire_flush(b)
			}
			if need_target_recreate {
				target_scene_recreate(b, target, w, h)
			}
			if need_global_recreate {
				scene_recreate(b, max(b.scene_w, w), max(b.scene_h, h))
			}
		}
	}
	staging_select(b, slot)
	b.frame_serial += 1
	b.clip_cursor_x = 0
	b.clip_cursor_y = 0
	b.clip_row_h = 0
	clear(&b.clip_bakes) // bake table rebuilt this frame (validity via frame_serial too)
	clear(&b.pending_path_clips)
	clear(&b.bake_clip_verts)
	clear(&b.bake_clip_batches)

	canvases_prepare(b)
	if cache != nil {
		upload_glyphs(b, cache)
	}
	upload_streaming_textures(b)
	// External AHB textures use per-slot descriptor sets: update the
	// active slot's set after its fence completed so no in-flight frame
	// descriptor is rewritten and no per-frame device wait is needed.
	refresh_external_descriptors_slot(b, slot)

	// Evaluate spatial hash grid for windowed targets BEFORE bake/acquire
	// so identical frames return .Skipped with zero GPU submission.
	outcome := r.Dirty_Outcome.Full
	dirty_rects: [r.DIRTY_MAX_RECTS]r.Dirty_Rect
	dirty_cnt := 0
	if have_surface && w > 0 && h > 0 {
		clear_col := r.Color{0, 0, 0, target.opaque_clear ? 1 : 0}
		outcome, dirty_rects, dirty_cnt = r.dirty_grid_evaluate(
			&target.dirty, cl, w, h, r.color_hash(clear_col),
			b.glyph_atlas_epoch, vk_resolve_tex_epoch, b,
		)
		if !target.scene_initialized {
			outcome = .Full
			dirty_rects[0] = {0, 0, w, h}
			dirty_cnt = 1
		}
		if outcome == .Skip && !b.hash_skip_disabled && len(b.staging_pending) == 0 && !has_dirty_canvases(b) {
			b.frames_skipped += 1
			return .Skipped
		}
		if outcome == .Skip || (outcome == .Partial && b.partial_redraw_disabled) {
			outcome = .Full
			dirty_rects[0] = {0, 0, w, h}
			dirty_cnt = 1
		}
	}

	bake_dirty: []r.Dirty_Rect
	if outcome == .Partial && dirty_cnt > 0 {
		bake_dirty = dirty_rects[:dirty_cnt]
	}
	bake_frame(b, cl, bake_dirty)
	if frame_needs_effect_scratch(b) {
		ensure_effect_scratch(b, max(b.scene_w, w), max(b.scene_h, h))
	}
	upload_baked(b, cl, slot)
	refresh_descriptors(b)

	res := submit_frame_ex(b, th, cl, outcome, dirty_rects[:dirty_cnt])
	clear(&b.staging_pending)
	b.staging_used = 0
	if res != .Ok {
		b.glyph_up_y = 0
		b.glyph_alpha_row_y = 0
		b.glyph_color_up_y = 0
		b.glyph_color_row_y = 0
		b.glyph_uploaded_count = 0
	}
	return res
}

// render_frame_headless_cached renders into headless `b.scene` using an
// explicit Dirty_Grid + initialized flag so unit tests can exercise
// `scene_pass_partial_clear` and verify pixel-exact parity with full redraws.
render_frame_headless_cached :: proc(
	b: ^Backend,
	cl: ^r.CmdList,
	cache: ^t.Cache,
	dirty: ^r.Dirty_Grid,
	scene_initialized: ^bool,
) -> (Frame_Result, r.Dirty_Outcome) {
	slot := b.frame_slot % MAX_IN_FLIGHT
	if !wait_slot_fence(b, slot) { return .Device_Lost, .Full }
	b.slot_done_serials[slot] = b.slot_serials[slot]
	retire_flush(b)

	staging_select(b, slot)
	b.frame_serial += 1
	b.clip_cursor_x = 0
	b.clip_cursor_y = 0
	b.clip_row_h = 0
	clear(&b.clip_bakes)
	clear(&b.pending_path_clips)
	clear(&b.bake_clip_verts)
	clear(&b.bake_clip_batches)

	canvases_prepare(b)
	if cache != nil { upload_glyphs(b, cache) }
	upload_streaming_textures(b)
	refresh_external_descriptors_slot(b, slot)

	clear_col := r.Color{0, 0, 0, 0}
	outcome, dirty_rects, dirty_cnt := r.dirty_grid_evaluate(
		dirty, cl, b.scene_w, b.scene_h, r.color_hash(clear_col),
		b.glyph_atlas_epoch, vk_resolve_tex_epoch, b,
	)
	if !scene_initialized^ {
		outcome = .Full
		dirty_rects[0] = {0, 0, b.scene_w, b.scene_h}
		dirty_cnt = 1
	}
	if outcome == .Skip && !b.hash_skip_disabled && len(b.staging_pending) == 0 && !has_dirty_canvases(b) {
		b.frames_skipped += 1
		return .Skipped, .Skip
	}
	if outcome == .Skip || (outcome == .Partial && b.partial_redraw_disabled) {
		outcome = .Full
		dirty_rects[0] = {0, 0, b.scene_w, b.scene_h}
		dirty_cnt = 1
	}

	bake_dirty: []r.Dirty_Rect
	if outcome == .Partial && dirty_cnt > 0 {
		bake_dirty = dirty_rects[:dirty_cnt]
	}
	bake_frame(b, cl, bake_dirty)
	if frame_needs_effect_scratch(b) {
		ensure_effect_scratch(b, b.scene_w, b.scene_h)
	}
	upload_baked(b, cl, slot)
	refresh_descriptors(b)

	res := submit_frame_ex(b, INVALID_TARGET, cl, outcome, dirty_rects[:dirty_cnt])
	clear(&b.staging_pending)
	b.staging_used = 0
	if res == .Ok {
		scene_initialized^ = true
		r.dirty_grid_commit(dirty, outcome, dirty_rects[:dirty_cnt])
	}
	return res, outcome
}

render_frame :: proc(b: ^Backend, cl: ^r.CmdList, cache: ^t.Cache) -> Frame_Result {
	return render_frame_to(b, b.default_target, cl, cache)
}

bake_frame :: proc(b: ^Backend, cl: ^r.CmdList, dirty_rects: []r.Dirty_Rect = nil) {
	bake_clear(b)
	cull_partial := len(dirty_rects) > 0
	cur_layer: i32 = 0
	// pending run state
	run_tag := r.Cmd_Tag.Rect
	run_blend := r.Blend_Mode.Over
	run_aliased := false
	run_first: i32 = 0
	run_layer: i32 = 0
	run_bounds: [4]f32
	run_has_bounds := false
	have_run := false

	emit_run :: proc(b: ^Backend, tag: r.Cmd_Tag, blend: r.Blend_Mode, aliased: bool, first, count, layer: i32, bounds: [4]f32, has_bounds: bool) {
		if count <= 0 { return }
		append(&b.draw_runs, Draw_Run{
			tag = tag, blend = blend, aliased = aliased,
			first = first, count = count, layer = layer,
			bounds = bounds, has_bounds = has_bounds,
		})
	}

	tag_count :: proc(b: ^Backend, tag: r.Cmd_Tag) -> i32 {
		#partial switch tag {
		case .Rect: return i32(len(b.bake_rects))
		case .Text: return i32(len(b.bake_texts))
		case .Image: return i32(len(b.bake_images))
		case .Path: return i32(len(b.bake_path_batches))
		case: return 0
		}
	}

	// NOTE: layer events are encoded by runs' layer field; submit
	// reconstructs pass boundaries from layer transitions.
	for ci in 0..<len(cl.cmds) {
		c := &cl.cmds[ci]
		if cull_partial {
			if aabb, ok := r.cmd_bounds(cl, c, b.scene_w, b.scene_h); ok {
				hits := false
				for dr in dirty_rects {
					if r.cmd_intersects_rect(aabb, dr) {
						hits = true
						break
					}
				}
				if !hits { continue }
			}
		}
		if c.tag == .Effect || c.tag == .Custom {
			if have_run {
				emit_run(b, run_tag, run_blend, run_aliased, run_first, tag_count(b, run_tag) - run_first, run_layer, run_bounds, run_has_bounds)
				have_run = false
			}
			bake_one(b, cl, c)
			continue
		}
		// External-YCbCr textures flush into their own dedicated draw run
		// (immutable conversion sampler + image_ycbcr.frag).
		if c.tag == .Image && c.payload >= 0 && int(c.payload) < len(cl.images) {
			ip := &cl.images[c.payload]
			ie := texture_resolve(b, Tex_Handle{ip.tex_idx, ip.tex_gen})
			if ie != nil && ie.is_external {
				if have_run {
					emit_run(b, run_tag, run_blend, run_aliased, run_first, tag_count(b, run_tag) - run_first, run_layer, run_bounds, run_has_bounds)
					have_run = false
				}
				first := i32(len(b.bake_images))
				bake_one(b, cl, c)
				if i32(len(b.bake_images)) > first {
					aabb, has_b := r.cmd_bounds(cl, c, b.scene_w, b.scene_h)
					append(&b.draw_runs, Draw_Run{
						tag = .Image, blend = c.blend,
						aliased = c.coverage == .Aliased,
						first = first, count = 1, layer = i32(c.layer),
						external = true, tex_idx = ip.tex_idx, tex_gen = ip.tex_gen,
						bounds = aabb, has_bounds = has_b,
					})
				}
				continue
			}
		}
		aliased := c.coverage == .Aliased
		layer_changed := i32(c.layer) != run_layer
		key_changed := !have_run || c.tag != run_tag || c.blend != run_blend || aliased != run_aliased || layer_changed
		if key_changed && have_run {
			emit_run(b, run_tag, run_blend, run_aliased, run_first, tag_count(b, run_tag) - run_first, run_layer, run_bounds, run_has_bounds)
			have_run = false
		}
		if i32(c.layer) != cur_layer {
			cur_layer = i32(c.layer)
		}
		if !have_run {
			run_tag = c.tag
			run_blend = c.blend
			run_aliased = aliased
			run_layer = i32(c.layer)
			run_first = tag_count(b, c.tag)
			run_has_bounds = false
			have_run = true
		}
		if aabb, ok := r.cmd_bounds(cl, c, b.scene_w, b.scene_h); ok {
			if !run_has_bounds {
				run_bounds = aabb
				run_has_bounds = true
			} else {
				if aabb[0] < run_bounds[0] { run_bounds[0] = aabb[0] }
				if aabb[1] < run_bounds[1] { run_bounds[1] = aabb[1] }
				if aabb[2] > run_bounds[2] { run_bounds[2] = aabb[2] }
				if aabb[3] > run_bounds[3] { run_bounds[3] = aabb[3] }
			}
		}
		bake_one(b, cl, c)
	}
	if have_run {
		emit_run(b, run_tag, run_blend, run_aliased, run_first, tag_count(b, run_tag) - run_first, run_layer, run_bounds, run_has_bounds)
	}
}

bake_one :: proc(b: ^Backend, cl: ^r.CmdList, c: ^r.Cmd) {
	bake := clip_bake_for(b, cl, c.clip_idx)
	// paint transform → head vectors (identity = has 0; invalid
	// index/singular = skip + count, the software twin's rule)
	xf_idx := r.cmd_xform_idx(c)
	has_xf := xf_idx >= 0
	fwd_xf := r.xform_identity()
	if has_xf {
		if int(xf_idx) >= len(cl.xforms) { b.errors += 1; return }
		fwd_xf = cl.xforms[xf_idx]
		det := fwd_xf.a * fwd_xf.d - fwd_xf.b * fwd_xf.c
		if det < 1e-9 && det > -1e-9 { b.errors += 1; return }
	}
	head := Inst_Head{
		rect = c.rect,
		clip0 = bake.rect,
		clip1 = bake.v1,
		clip_type = bake.ctype,
		xf0 = {fwd_xf.a, fwd_xf.b, fwd_xf.tx, has_xf ? 1 : 0},
		xf1 = {fwd_xf.c, fwd_xf.d, fwd_xf.ty, 0},
	}
	#partial switch c.tag {
	case .Rect:
		if c.payload < 0 || int(c.payload) >= len(cl.rects) { b.errors += 1; return }
		p := &cl.rects[c.payload]
		// shadow first (own instance, blur in misc.y)
		if p.shadow.a > 0 && p.shadow_blur > 0 {
			append(&b.bake_rects, Rect_Inst{
				head = Inst_Head{
					rect = {c.rect[0] + p.shadow_dx, c.rect[1] + p.shadow_dy, c.rect[2], c.rect[3]},
					clip0 = bake.rect, clip1 = bake.v1, clip_type = bake.ctype,
					xf0 = head.xf0, xf1 = head.xf1,
				},
				fill = {p.shadow.r, p.shadow.g, p.shadow.b, p.shadow.a},
				radii = {p.radius_tl, p.radius_tr, p.radius_br, p.radius_bl},
				misc = {0, p.shadow_blur, 0, 0},
			})
		}
		append(&b.bake_rects, Rect_Inst{
			head = head,
			fill = {p.fill.r, p.fill.g, p.fill.b, p.fill.a},
			radii = {p.radius_tl, p.radius_tr, p.radius_br, p.radius_bl},
			border_col = {p.border.r, p.border.g, p.border.b, p.border.a},
			misc = {p.border_w, 0, 0, 0},
		})
	case .Text:
		if c.payload < 0 || int(c.payload) >= len(cl.runs) { b.errors += 1; return }
		run := &cl.runs[c.payload]
		if run.inst_off < 0 || run.inst_cnt < 0 || int(run.inst_off) + int(run.inst_cnt) > len(cl.glyphs) {
			b.errors += 1
			return
		}
		for ii in 0..<int(run.inst_cnt) {
			inst := &cl.glyphs[int(run.inst_off) + ii]
			append(&b.bake_texts, Text_Inst{
				head = Inst_Head{
					rect = {inst.offset[0], inst.offset[1], f32(inst.atlas[2]), f32(inst.atlas[3])},
					clip0 = bake.rect, clip1 = bake.v1, clip_type = bake.ctype,
					xf0 = head.xf0, xf1 = head.xf1,
				},
				quad = {f32(inst.atlas[0]), f32(inst.atlas[1]), f32(inst.atlas[2]), f32(inst.atlas[3])},
				color = {run.color.r, run.color.g, run.color.b, run.color.a},
				use_color = inst.is_color ? 1 : 0,
			})
		}
	case .Image:
		if c.payload < 0 || int(c.payload) >= len(cl.images) { b.errors += 1; return }
		p := &cl.images[c.payload]
		entry := texture_resolve(b, Tex_Handle{p.tex_idx, p.tex_gen})
		tex_slot: u32 = dummy_tex_slot(b) // dummy slot
		smp_var: u32 = 0
		max_lod := f32(0)
		src := p.src
		if entry == nil {
			b.tex_miss += 1
			return
		} else {
			if p.tex_idx >= max_user_textures(b) { b.tex_miss += 1; return }
			tex_slot = p.tex_idx
			nearest := p.filter == .Nearest
			smp_var = u32(p.address) * 2 + (nearest ? 1 : 0)
			max_lod = nearest ? 0 : f32(max(entry.chain.levels - 1, 0))
			// A canvas backing image may be larger than its logical extent
			// (64 px allocation buckets); clamp linear source bounds so
			// bilinear taps at the right/bottom edge stay in rendered texels.
			if entry.is_canvas && p.filter == .Linear && entry.canvas_idx >= 0 && int(entry.canvas_idx) < len(b.canvases) {
				canv := &b.canvases[entry.canvas_idx]
				if canv.extent_w < canv.alloc_w {
					lim := f32(canv.extent_w) - 0.5
					if src[2] > lim { src[2] = lim }
				}
				if canv.extent_h < canv.alloc_h {
					lim := f32(canv.extent_h) - 0.5
					if src[3] > lim { src[3] = lim }
				}
			}
		}
		meta: [4]u32
		if entry != nil && entry.is_external {
			// ycbcr shader reads packed (w,h) from meta.x and (trc, primaries)
			// from meta.y/meta.z; meta.w unused here (clip_type rides meta2).
			dims := (u32(max(entry.chain.w, 1)) << 16) | (u32(max(entry.chain.h, 1)) & 0xFFFF)
			meta = {dims, u32(entry.ext_trc), u32(entry.ext_primaries), 0}
		} else {
			meta = {tex_slot, smp_var, transmute(u32)max_lod, 0}
		}
		append(&b.bake_images, Image_Inst{
			head = head,
			src = src,
			tint = {p.tint.r, p.tint.g, p.tint.b, p.tint.a},
			meta = meta,
		})
	case .Path:
		if c.payload < 0 || int(c.payload) >= len(cl.paths) { b.errors += 1; return }
		p := &cl.paths[c.payload]
		if p.pts_off < 0 || p.pts_cnt < 0 || int(p.pts_off) + int(p.pts_cnt) > len(cl.path_pts) {
			b.errors += 1
			return
		}
		raw_pts: []r.Vec2_Like
		batch_offset: [2]f32
		if has_xf {
			clear(&b.tess_scratch.tpts)
			for i in 0..<int(p.pts_cnt) {
				src_pt := cl.path_pts[int(p.pts_off) + i]
				lx := src_pt.x + c.rect[0]
				ly := src_pt.y + c.rect[1]
				lx, ly = r.xform_apply(fwd_xf, lx, ly)
				append(&b.tess_scratch.tpts, r.Vec2_Like{lx, ly})
			}
			raw_pts = b.tess_scratch.tpts[:]
			batch_offset = {0, 0}
		} else {
			raw_pts = cl.path_pts[int(p.pts_off):int(p.pts_off) + int(p.pts_cnt)]
			batch_offset = {c.rect[0], c.rect[1]}
		}
		sw := p.stroke_width
		if has_xf {
			det := fwd_xf.a * fwd_xf.d - fwd_xf.b * fwd_xf.c
			sw = p.stroke_width * sqrt_abs_weld(det)
		}
		aliased := c.coverage == .Aliased
		if p.fill.a > 0 && p.closed {
			first, count := tess_cache_lookup_or_fill(&b.tess_cache, &b.tess_scratch, raw_pts,
				p.rule, aliased, b.frame_serial, &b.bake_path_verts)
			append(&b.bake_path_batches, Path_Batch{
				color = {p.fill.r, p.fill.g, p.fill.b, p.fill.a},
				clip0 = bake.rect,
				clip1 = bake.v1,
				ctype = bake.ctype,
				offset = batch_offset,
			})
			append(&b.path_batch_ranges, Path_Draw_Range{vert_first = first, vert_count = count})
		}
		if p.stroke.a > 0 && sw > 0 {
			eff_col := p.stroke
			if !aliased && sw < 1.0 { eff_col.a *= sw }
			first, count := tess_cache_lookup_or_stroke(&b.tess_cache, &b.tess_scratch, raw_pts,
				p.closed, sw, p.cap, p.join, aliased, b.frame_serial, &b.bake_path_verts)
			append(&b.bake_path_batches, Path_Batch{
				color = {eff_col.r, eff_col.g, eff_col.b, eff_col.a},
				clip0 = bake.rect,
				clip1 = bake.v1,
				ctype = bake.ctype,
				offset = batch_offset,
			})
			append(&b.path_batch_ranges, Path_Draw_Range{vert_first = first, vert_count = count})
		}
	case .Effect:
		bake_effect(b, cl, c, bake, fwd_xf, has_xf)
	case .Custom:
		bake_custom(b, cl, c, bake, fwd_xf, has_xf)
	}
}

sqrt_abs_weld :: proc(v: f32) -> f32 {
	a := v
	if a < 0 { a = -a }
	if a == 0 { return 0 }
	bits := transmute(u32)a
	x := transmute(f32)((bits >> 1) + 0x1F800000)
	for i in 0..<5 { x = 0.5 * (x + a / x) }
	return x
}

// bytes_of reinterprets a typed slice as bytes with correct length
// (transmute([]u8) keeps the element COUNT — a silent 1-byte upload
// bug class, probe-verified; always go through here for GPU buffers)
bytes_of :: proc(slice: []$E) -> []u8 {
	if len(slice) == 0 { return nil }
	return (cast([^]u8)raw_data(slice))[:len(slice) * size_of(E)]
}

upload_baked :: proc(b: ^Backend, cl: ^r.CmdList, slot: int) {
	upload_buffer(b, &b.inst_bufs[slot][0], bytes_of(b.bake_rects[:]), {.VERTEX_BUFFER, .TRANSFER_DST})
	upload_buffer(b, &b.inst_bufs[slot][1], bytes_of(b.bake_texts[:]), {.VERTEX_BUFFER, .TRANSFER_DST})
	upload_buffer(b, &b.inst_bufs[slot][2], bytes_of(b.bake_images[:]), {.VERTEX_BUFFER, .TRANSFER_DST})
	upload_buffer(b, &b.inst_bufs[slot][3], bytes_of(b.bake_path_verts[:]), {.VERTEX_BUFFER, .TRANSFER_DST})
	upload_buffer(b, &b.path_batch_buf[slot], bytes_of(b.bake_path_batches[:]), {.VERTEX_BUFFER, .TRANSFER_DST})
	upload_clip_buffers(b, slot)
	upload_effect_buffers(b, cl, slot)
}

MAX_LAYERS :: i32(16)

// submit_frame records + submits the baked runs (full-frame wrapper).
submit_frame :: proc(b: ^Backend, th: Target_Handle, cl: ^r.CmdList) -> Frame_Result {
	return submit_frame_ex(b, th, cl, .Full, nil)
}

// submit_frame_ex records + submits the baked runs with optional
// partial dirty-rect scene updates, partial swapchain composite, and
// VK_KHR_incremental_present.
submit_frame_ex :: proc(
	b: ^Backend,
	th: Target_Handle,
	cl: ^r.CmdList,
	outcome: r.Dirty_Outcome,
	dirty_rects: []r.Dirty_Rect,
) -> Frame_Result {
	_ = cl
	slot := b.frame_slot % MAX_IN_FLIGHT
	target := target_at(b, th)
	have_surface := target != nil && target.surface != 0
	if have_surface && target.swapchain == 0 { return .Out_Of_Date }
	swap_idx: u32 = 0
	if have_surface {
		res := b.disp.AcquireNextImageKHR(b.device, target.swapchain, ACQUIRE_TIMEOUT_NS, target.sem_image_avail[slot], 0, &swap_idx)
		if fr := acquire_frame_result(res); fr != .Ok { return fr }
	}
	cb := b.cmd_bufs[slot]
	if b.disp.ResetCommandPool(b.device, b.cmd_pools[slot], {}) != .SUCCESS { return .Device_Lost }
	bi := vk.CommandBufferBeginInfo{sType = .COMMAND_BUFFER_BEGIN_INFO}
	if b.disp.BeginCommandBuffer(cb, &bi) != .SUCCESS { return .Device_Lost }

	// Select per-target scene (or headless b.scene when no surface).
	saved_scene := b.scene
	saved_fb := b.scene_fb
	saved_w := b.scene_w
	saved_h := b.scene_h
	saved_comp_set := b.comp_set
	use_target_scene := have_surface && target.scene.img != 0 && target.scene_fb != 0
	if use_target_scene {
		b.scene = target.scene
		b.scene_fb = target.scene_fb
		b.scene_w = target.scene_w
		b.scene_h = target.scene_h
		b.comp_set = target.comp_set
	}
	defer if use_target_scene {
		b.scene = saved_scene
		b.scene_fb = saved_fb
		b.scene_w = saved_w
		b.scene_h = saved_h
		b.comp_set = saved_comp_set
	}

	record_pending_copies(b, cb)
	record_pending_path_clips(b, cb, slot)
	canvases_record_dirty(b, cb)
	if !use_target_scene { ensure_scene_fb(b) }

	clear(&b.submit_cleared)
	append(&b.submit_cleared, false) // layer 0 cleared on first draw pass (merged clear+draw)

	use_partial_scene := outcome == .Partial && !b.partial_redraw_disabled &&
		len(dirty_rects) > 0 && b.scene_pass_partial_clear != 0 && b.scene.img != 0
	eff_outcome := outcome
	if !use_partial_scene && outcome == .Partial {
		eff_outcome = .Full
	}

	begin_clear_pass_area :: proc(b: ^Backend, cb: vk.CommandBuffer, layer: i32, ra: vk.Rect2D, opaque_clear: bool, partial: bool) -> bool {
		fb := layer == 0 ? b.scene_fb : layer_fb(b, layer)
		if fb == 0 { return false }
		rp := (partial && layer == 0) ? b.scene_pass_partial_clear : b.scene_pass_clear
		rpbi := vk.RenderPassBeginInfo{
			sType = .RENDER_PASS_BEGIN_INFO,
			renderPass = rp,
			framebuffer = fb,
			renderArea = ra,
			clearValueCount = 1,
		}
		clear_rgba: [4]f32 = {0, 0, 0, 0}
		if layer == 0 && opaque_clear {
			clear_rgba = {0, 0, 0, 1}
		}
		cv := vk.ClearValue{color = vk.ClearColorValue{float32 = clear_rgba}}
		rpbi.pClearValues = &cv
		b.disp.CmdBeginRenderPass(cb, &rpbi, .INLINE)
		vp := vk.Viewport{width = f32(b.scene_w), height = f32(b.scene_h), maxDepth = 1}
		sc := ra
		b.disp.CmdSetViewport(cb, 0, 1, &vp)
		b.disp.CmdSetScissor(cb, 0, 1, &sc)
		return true
	}

	clear_layer_empty :: proc(b: ^Backend, cb: vk.CommandBuffer, layer: i32, ra: vk.Rect2D, opaque_clear: bool) {
		if begin_clear_pass_area(b, cb, layer, ra, opaque_clear, false) {
			b.disp.CmdEndRenderPass(cb)
		}
	}

	barrier_to_attachment :: proc(b: ^Backend, cb: vk.CommandBuffer, layer: i32) {
		im := layer == 0 ? b.scene.img : b.layers[layer-1].img
		img_barrier(b, cb, im, .SHADER_READ_ONLY_OPTIMAL, .COLOR_ATTACHMENT_OPTIMAL, {.COLOR}, 1,
			{.COLOR_ATTACHMENT_OUTPUT, .FRAGMENT_SHADER}, {.COLOR_ATTACHMENT_OUTPUT},
			{.SHADER_READ, .COLOR_ATTACHMENT_WRITE}, {.COLOR_ATTACHMENT_WRITE, .COLOR_ATTACHMENT_READ})
	}

	begin_load_pass_area :: proc(b: ^Backend, cb: vk.CommandBuffer, layer: i32, ra: vk.Rect2D) -> bool {
		fb := layer == 0 ? b.scene_fb : layer_fb(b, layer)
		if fb == 0 { return false }
		rpbi := vk.RenderPassBeginInfo{
			sType = .RENDER_PASS_BEGIN_INFO,
			renderPass = b.scene_pass,
			framebuffer = fb,
			renderArea = ra,
			clearValueCount = 0,
		}
		b.disp.CmdBeginRenderPass(cb, &rpbi, .INLINE)
		vp := vk.Viewport{width = f32(b.scene_w), height = f32(b.scene_h), maxDepth = 1}
		sc := ra
		b.disp.CmdSetViewport(cb, 0, 1, &vp)
		b.disp.CmdSetScissor(cb, 0, 1, &sc)
		return true
	}

	bind_effect_draw :: proc(b: ^Backend, cb: vk.CommandBuffer, pipe: vk.Pipeline, set: vk.DescriptorSet, offs_in: [2]u32, pc_in: [4]f32) {
		offs := offs_in
		pc := pc_in
		ds := set
		b.disp.CmdBindPipeline(cb, .GRAPHICS, pipe)
		b.disp.CmdBindDescriptorSets(cb, .GRAPHICS, b.effect_pipe_layout, 0, 1, &ds, 2, &offs[0])
		b.disp.CmdPushConstants(cb, b.effect_pipe_layout, {.VERTEX, .FRAGMENT}, 0, 16, &pc[0])
		b.disp.CmdDraw(cb, 6, 1, 0, 0)
	}

	record_run :: proc(
		b: ^Backend,
		cb: vk.CommandBuffer,
		slot: int,
		run: ^Draw_Run,
		cur_layer: i32,
		in_pass: ^bool,
		ra: vk.Rect2D,
	) {
		if run.tag == .Effect || run.tag == .Custom {
			if run.aux < 0 || int(run.aux) >= len(b.effect_runs) { return }
			er := &b.effect_runs[run.aux]
			epc := [4]f32{f32(b.scene_w), f32(b.scene_h), f32(b.glyph_atlas_w), f32(b.glyph_atlas_h)}
			switch er.kind {
			case .Gradient:
				pipe := grad_pipeline_get(b, run.blend, run.aliased)
				if pipe != 0 && b.grad_sets[slot] != 0 {
					offs := [2]u32{u32(er.head_idx) * EFFECT_HEAD_STRIDE, u32(er.grad_idx) * GRAD_STRIDE}
					bind_effect_draw(b, cb, pipe, b.grad_sets[slot], offs, epc)
				}
			case .Blur:
				if in_pass^ { b.disp.CmdEndRenderPass(cb); in_pass^ = false }
				target_img := cur_layer == 0 ? b.scene.img : b.layers[cur_layer-1].img
				if snapshot_copy(b, cb, target_img, er.copy_bounds) {
					blur_ra := vk.Rect2D{
						offset = {er.copy_bounds[0], er.copy_bounds[1]},
						extent = {u32(er.copy_bounds[2]), u32(er.copy_bounds[3])},
					}
					rpbi := vk.RenderPassBeginInfo{
						sType = .RENDER_PASS_BEGIN_INFO,
						renderPass = b.blur_pass,
						framebuffer = b.blur_tmp_fb,
						renderArea = blur_ra,
						clearValueCount = 0,
					}
					if b.blur_tmp_fb != 0 {
						b.disp.CmdBeginRenderPass(cb, &rpbi, .INLINE)
						vp := vk.Viewport{width = f32(b.scene_w), height = f32(b.scene_h), maxDepth = 1}
						sc := blur_ra
						b.disp.CmdSetViewport(cb, 0, 1, &vp)
						b.disp.CmdSetScissor(cb, 0, 1, &sc)
						pipe1 := blur1_pipeline_get(b)
						if pipe1 != 0 && b.blur1_sets[slot] != 0 {
							offs := [2]u32{u32(er.blur_head_idx) * EFFECT_HEAD_STRIDE, 0}
							bind_effect_draw(b, cb, pipe1, b.blur1_sets[slot], offs, epc)
						}
						b.disp.CmdEndRenderPass(cb)
					}
					if begin_load_pass_area(b, cb, cur_layer, ra) {
						in_pass^ = true
						pipe2 := blur2_pipeline_get(b, run.blend, run.aliased)
						if pipe2 != 0 && b.blur2_sets[slot] != 0 {
							offs := [2]u32{u32(er.head_idx) * EFFECT_HEAD_STRIDE, 0}
							bind_effect_draw(b, cb, pipe2, b.blur2_sets[slot], offs, epc)
						}
					}
				}
			case .Custom:
				entry := custom_shader_resolve(b, er.shader_id)
				if entry != nil {
					if er.reads_backdrop {
						if in_pass^ { b.disp.CmdEndRenderPass(cb); in_pass^ = false }
						target_img := cur_layer == 0 ? b.scene.img : b.layers[cur_layer-1].img
						if snapshot_copy(b, cb, target_img, er.copy_bounds) {
							if begin_load_pass_area(b, cb, cur_layer, ra) { in_pass^ = true }
						}
					}
					if in_pass^ {
						pipe := custom_pipeline_get(b, entry, run.blend, run.aliased)
						if pipe != 0 && entry.sets[slot] != 0 {
							head := &b.bake_effect_heads[er.head_idx]
							clipped := apply_clip_scissor(b, cb, head)
							offs := [2]u32{u32(er.head_idx) * EFFECT_HEAD_STRIDE, u32(er.user_off)}
							bind_effect_draw(b, cb, pipe, entry.sets[slot], offs, epc)
							if clipped {
								sc := ra
								b.disp.CmdSetScissor(cb, 0, 1, &sc)
							}
						}
					}
				}
			}
			return
		}
		if run.external {
			e := texture_resolve(b, Tex_Handle{run.tex_idx, run.tex_gen})
			if e == nil || !e.is_external || e.ext_sig < 0 || int(e.ext_sig) >= len(b.ycbcr_sigs) || e.ext_desc[slot] == 0 { return }
			sig := &b.ycbcr_sigs[int(e.ext_sig)]
			pipe := ycbcr_pipeline_get(b, int(e.ext_sig), run.blend, run.aliased, b.scene_pass)
			if pipe == 0 { return }
			pc := [4]f32{f32(b.scene_w), f32(b.scene_h), f32(b.glyph_atlas_w), f32(b.glyph_atlas_h)}
			b.disp.CmdBindPipeline(cb, .GRAPHICS, pipe)
			ds := e.ext_desc[slot]
			b.disp.CmdBindDescriptorSets(cb, .GRAPHICS, sig.pipe_layout, 0, 1, &ds, 0, nil)
			voff: vk.DeviceSize = 0
			b.disp.CmdBindVertexBuffers(cb, 0, 1, &b.inst_bufs[slot][2].buf, &voff)
			b.disp.CmdPushConstants(cb, sig.pipe_layout, {.VERTEX, .FRAGMENT}, 0, 16, &pc[0])
			b.disp.CmdDraw(cb, 6, 1, 0, u32(run.first))
			return
		}
		ti := tag_index(run.tag)
		pipe := pipeline_get(b, run.tag, run.blend, run.aliased, b.scene_pass)
		if pipe == 0 { return }
		pc := [4]f32{f32(b.scene_w), f32(b.scene_h), f32(b.glyph_atlas_w), f32(b.glyph_atlas_h)}
		b.disp.CmdBindPipeline(cb, .GRAPHICS, pipe)
		b.disp.CmdBindDescriptorSets(cb, .GRAPHICS, pipe_layouts_for(b, run.tag), 0, 1, &b.inst_sets[ti], 0, nil)
		if run.tag == .Path {
			bufs := [2]vk.Buffer{b.inst_bufs[slot][3].buf, b.path_batch_buf[slot].buf}
			offs := [2]vk.DeviceSize{0, 0}
			b.disp.CmdBindVertexBuffers(cb, 0, 2, &bufs[0], &offs[0])
		} else {
			voff: vk.DeviceSize = 0
			b.disp.CmdBindVertexBuffers(cb, 0, 1, &b.inst_bufs[slot][ti].buf, &voff)
		}
		b.disp.CmdPushConstants(cb, pipe_layouts_for(b, run.tag), {.VERTEX, .FRAGMENT}, 0, 16, &pc[0])
		if run.tag == .Path {
			for bi in run.first ..< run.first + run.count {
				if int(bi) < 0 || int(bi) >= len(b.path_batch_ranges) { continue }
				rng := b.path_batch_ranges[int(bi)]
				if rng.vert_count == 0 { continue }
				b.disp.CmdDraw(cb, rng.vert_count, 1, rng.vert_first, u32(bi))
			}
		} else {
			b.disp.CmdDraw(cb, 6, u32(run.count), 0, u32(run.first))
		}
	}

	record_scene_area := proc(
		b: ^Backend, cb: vk.CommandBuffer, slot: int,
		ra: vk.Rect2D, has_dr: bool, dr: r.Dirty_Rect,
		opaque_clear, partial: bool,
		record_run: proc(b: ^Backend, cb: vk.CommandBuffer, slot: int, run: ^Draw_Run, cur_layer: i32, in_pass: ^bool, ra: vk.Rect2D),
	) {
		clear(&b.submit_cleared)
		append(&b.submit_cleared, false)
		cur_layer: i32 = 0
		in_pass := false
		for ri in 0 ..< len(b.draw_runs) {
			run := &b.draw_runs[ri]
			if has_dr && run.has_bounds && !r.cmd_intersects_rect(run.bounds, dr) {
				continue
			}
			need_target := run.layer
			if need_target > MAX_LAYERS {
				b.errors += 1
				need_target = MAX_LAYERS
			}
			if need_target > 0 {
				for len(b.submit_cleared) <= int(need_target) { append(&b.submit_cleared, false) }
				for l in 1 ..= int(need_target) {
					layer_target(b, i32(l))
					layer_fb(b, i32(l))
				}
			}
			if !in_pass || cur_layer != need_target {
				if in_pass { b.disp.CmdEndRenderPass(cb); in_pass = false }
				if need_target > cur_layer {
					if !b.submit_cleared[cur_layer] && (cur_layer > 0 || b.scene.img != 0) {
						if begin_clear_pass_area(b, cb, cur_layer, ra, cur_layer == 0 && opaque_clear, partial && cur_layer == 0) {
							b.disp.CmdEndRenderPass(cb)
						}
						b.submit_cleared[cur_layer] = true
					}
					for l in cur_layer + 1 ..< need_target {
						if !b.submit_cleared[l] {
							if begin_clear_pass_area(b, cb, l, ra, false, false) {
								b.disp.CmdEndRenderPass(cb)
							}
							b.submit_cleared[l] = true
						}
					}
				} else if need_target < cur_layer {
					for cur_layer > need_target {
						if partial { blit_layer_area(b, cb, cur_layer, ra) } else { blit_layer(b, cb, cur_layer) }
						b.submit_cleared[cur_layer] = false
						cur_layer -= 1
					}
				}
				cur_layer = need_target
				if !b.submit_cleared[cur_layer] {
					in_pass = begin_clear_pass_area(b, cb, cur_layer, ra, cur_layer == 0 && opaque_clear, partial && cur_layer == 0)
					b.submit_cleared[cur_layer] = true
				} else {
					barrier_to_attachment(b, cb, cur_layer)
					in_pass = begin_load_pass_area(b, cb, cur_layer, ra)
				}
			}
			if in_pass {
				record_run(b, cb, slot, run, cur_layer, &in_pass, ra)
			}
		}
		if in_pass { b.disp.CmdEndRenderPass(cb) }
		for cur_layer > 0 {
			if partial { blit_layer_area(b, cb, cur_layer, ra) } else { blit_layer(b, cb, cur_layer) }
			cur_layer -= 1
		}
		if !b.submit_cleared[0] && b.scene.img != 0 {
			if begin_clear_pass_area(b, cb, 0, ra, opaque_clear, partial) {
				b.disp.CmdEndRenderPass(cb)
			}
		}
	}

	opaque_clear := use_target_scene && target != nil && target.opaque_clear

	if use_partial_scene {
		b.frames_partial += 1
		for dr in dirty_rects {
			if dr.w <= 0 || dr.h <= 0 { continue }
			ra := vk.Rect2D{offset = {dr.x, dr.y}, extent = {u32(dr.w), u32(dr.h)}}
			record_scene_area(b, cb, slot, ra, true, dr, opaque_clear, true, record_run)
		}
	} else {
		b.frames_full += 1
		full_ra := vk.Rect2D{extent = {u32(b.scene_w), u32(b.scene_h)}}
		record_scene_area(b, cb, slot, full_ra, false, {}, opaque_clear, false, record_run)
	}

	comp_full := true
	comp_rects: [r.DIRTY_MAX_RECTS]r.Dirty_Rect
	comp_cnt := 0
	if have_surface && b.scene.view != 0 && int(swap_idx) < len(target.swap_fbs) {
		if !b.partial_redraw_disabled && eff_outcome == .Partial && target.scene_initialized &&
			target.comp_pass_partial != 0 && int(swap_idx) < len(target.swap_last_seq) {
			comp_full, comp_rects, comp_cnt = r.dirty_grid_union_since(
				&target.dirty, target.swap_last_seq[swap_idx], eff_outcome, dirty_rects,
			)
		}

		space: u32 = target.swap_is_srgb_fmt ? 3 : 0
		pc := Comp_Push{
			lw = 10000.0,
			premult = target.transparent ? 1.0 : 0.0,
			pre_rot = pre_rot_index(target.pre_transform),
		}
		vp := vk.Viewport{width = f32(target.swap_extent.width), height = f32(target.swap_extent.height), maxDepth = 1}

		if comp_full || comp_cnt == 0 {
			comp_full = true
			cv := vk.ClearValue{color = vk.ClearColorValue{float32 = {0, 0, 0, 0}}}
			rpbi := vk.RenderPassBeginInfo{
				sType = .RENDER_PASS_BEGIN_INFO,
				renderPass = target.comp_pass,
				framebuffer = target.swap_fbs[swap_idx],
				renderArea = {extent = target.swap_extent},
				clearValueCount = 0,
				pClearValues = &cv,
			}
			b.disp.CmdBeginRenderPass(cb, &rpbi, .INLINE)
			sc := vk.Rect2D{extent = target.swap_extent}
			b.disp.CmdSetViewport(cb, 0, 1, &vp)
			b.disp.CmdSetScissor(cb, 0, 1, &sc)
			pipe := comp_pipeline_get(b, space, true, target.comp_pass)
			if pipe != 0 {
				b.disp.CmdBindPipeline(cb, .GRAPHICS, pipe)
				b.disp.CmdBindDescriptorSets(cb, .GRAPHICS, b.comp_pipe_layout, 0, 1, &b.comp_set, 0, nil)
				b.disp.CmdPushConstants(cb, b.comp_pipe_layout, {.FRAGMENT}, 0, 16, &pc)
				b.disp.CmdDraw(cb, 3, 1, 0, 0)
			}
			b.disp.CmdEndRenderPass(cb)
		} else {
			pipe := comp_pipeline_get(b, space, true, target.comp_pass_partial)
			for ci in 0 ..< comp_cnt {
				swap_rect := pre_rotate_rect(comp_rects[ci], b.scene_w, b.scene_h, target.pre_transform)
				if swap_rect.extent.width == 0 || swap_rect.extent.height == 0 { continue }
				rpbi := vk.RenderPassBeginInfo{
					sType = .RENDER_PASS_BEGIN_INFO,
					renderPass = target.comp_pass_partial,
					framebuffer = target.swap_fbs[swap_idx],
					renderArea = swap_rect,
					clearValueCount = 0,
				}
				b.disp.CmdBeginRenderPass(cb, &rpbi, .INLINE)
				b.disp.CmdSetViewport(cb, 0, 1, &vp)
				b.disp.CmdSetScissor(cb, 0, 1, &swap_rect)
				if pipe != 0 {
					b.disp.CmdBindPipeline(cb, .GRAPHICS, pipe)
					b.disp.CmdBindDescriptorSets(cb, .GRAPHICS, b.comp_pipe_layout, 0, 1, &b.comp_set, 0, nil)
					b.disp.CmdPushConstants(cb, b.comp_pipe_layout, {.FRAGMENT}, 0, 16, &pc)
					b.disp.CmdDraw(cb, 3, 1, 0, 0)
				}
				b.disp.CmdEndRenderPass(cb)
			}
		}
	}

	if b.disp.EndCommandBuffer(cb) != .SUCCESS { return .Device_Lost }
	if b.disp.ResetFences(b.device, 1, &b.fences[slot]) != .SUCCESS { return .Device_Lost }
	wait_stage := vk.PipelineStageFlags{.COLOR_ATTACHMENT_OUTPUT}
	has_done_sem := have_surface && int(swap_idx) < len(target.sem_render_done)
	si := vk.SubmitInfo{
		sType = .SUBMIT_INFO,
		waitSemaphoreCount = have_surface ? 1 : 0,
		pWaitSemaphores = have_surface ? &target.sem_image_avail[slot] : nil,
		pWaitDstStageMask = have_surface ? &wait_stage : nil,
		commandBufferCount = 1,
		signalSemaphoreCount = has_done_sem ? 1 : 0,
		pSignalSemaphores = has_done_sem ? &target.sem_render_done[swap_idx] : nil,
	}
	cbb := cb
	si.pCommandBuffers = &cbb
	if b.sub_queue_shared { sync.mutex_lock(&b.queue_mutex) }
	sub_res := b.disp.QueueSubmit(b.queue, 1, &si, b.fences[slot])
	if b.sub_queue_shared { sync.mutex_unlock(&b.queue_mutex) }
	if sub_res != .SUCCESS { return .Device_Lost }
	b.slot_serials[slot] = b.frame_serial
	if target != nil { target.last_slot = slot }
	b.frame_slot = (b.frame_slot + 1) % MAX_IN_FLIGHT

	if have_surface && has_done_sem {
		pres := vk.PresentInfoKHR{
			sType = .PRESENT_INFO_KHR,
			waitSemaphoreCount = 1,
			pWaitSemaphores = &target.sem_render_done[swap_idx],
			swapchainCount = 1,
			pSwapchains = &target.swapchain,
			pImageIndices = &swap_idx,
		}
		vk_rects: [r.DIRTY_MAX_RECTS]vk.RectLayerKHR
		region: vk.PresentRegionKHR
		regions: vk.PresentRegionsKHR
		if b.has_incremental_present && !comp_full && comp_cnt > 0 {
			n_vk := 0
			for ci in 0 ..< comp_cnt {
				sr := pre_rotate_rect(comp_rects[ci], b.scene_w, b.scene_h, target.pre_transform)
				if sr.extent.width == 0 || sr.extent.height == 0 { continue }
				vk_rects[n_vk] = vk.RectLayerKHR{offset = sr.offset, extent = sr.extent, layer = 0}
				n_vk += 1
			}
			if n_vk > 0 {
				region = vk.PresentRegionKHR{rectangleCount = u32(n_vk), pRectangles = &vk_rects[0]}
				regions = vk.PresentRegionsKHR{
					sType = .PRESENT_REGIONS_KHR,
					swapchainCount = 1,
					pRegions = &region,
				}
				pres.pNext = &regions
			}
		}
		if b.sub_queue_shared { sync.mutex_lock(&b.queue_mutex) }
		pres_res := b.disp.QueuePresentKHR(b.queue, &pres)
		if b.sub_queue_shared { sync.mutex_unlock(&b.queue_mutex) }
		if fr := present_frame_result(pres_res); fr != .Ok { return fr }

		target.scene_initialized = true
		r.dirty_grid_commit(&target.dirty, eff_outcome, dirty_rects)
		if int(swap_idx) < len(target.swap_last_seq) {
			target.swap_last_seq[swap_idx] = target.dirty.frame_seq
		}
	}
	return .Ok
}

ensure_scene_fb :: proc(b: ^Backend) {
	if b.scene.view == 0 { return }
	if b.scene_fb != 0 && b.scene_fb_w == b.scene_w && b.scene_fb_h == b.scene_h { return }
	if b.scene_fb != 0 { b.disp.DestroyFramebuffer(b.device, b.scene_fb, nil) }
	fci := vk.FramebufferCreateInfo{
		sType = .FRAMEBUFFER_CREATE_INFO,
		renderPass = b.scene_pass,
		attachmentCount = 1,
		pAttachments = &b.scene.view,
		width = u32(b.scene_w), height = u32(b.scene_h), layers = 1,
	}
	b.disp.CreateFramebuffer(b.device, &fci, nil, &b.scene_fb)
	b.scene_fb_w = b.scene_w
	b.scene_fb_h = b.scene_h
}

layer_target :: proc(b: ^Backend, layer: i32) -> ^Vk_Image {
	idx := int(layer) - 1
	for idx >= len(b.layers) {
		im, err := tex_image_create(b, b.scene_w, b.scene_h, b.scene_fmt, {.COLOR_ATTACHMENT, .SAMPLED, .TRANSFER_SRC}, 1)
		if err != .None { b.errors += 1; return nil }
		im.view = image_view(b, &im, {.COLOR}, 1)
		if im.view == 0 { image_free(b, &im); b.errors += 1; return nil }
		append(&b.layers, im)
		// descriptor set for blitting this layer into the one below
		ds: vk.DescriptorSet
		ai := vk.DescriptorSetAllocateInfo{sType = .DESCRIPTOR_SET_ALLOCATE_INFO, descriptorPool = b.desc_pool, descriptorSetCount = 1, pSetLayouts = &b.comp_layout}
		if b.disp.AllocateDescriptorSets(b.device, &ai, &ds) != .SUCCESS { b.errors += 1; ds = 0 } else {
			desc_write_image(b, ds, 0, .COMBINED_IMAGE_SAMPLER, im.view, sampler_variant(b, .Clamp_To_Edge, false), .SHADER_READ_ONLY_OPTIMAL)
		}
		append(&b.blit_sets, ds)
	}
	return &b.layers[idx]
}

layer_view :: proc(b: ^Backend, layer: i32) -> vk.ImageView {
	if layer == 0 { return b.scene.view }
	idx := int(layer) - 1
	if idx < 0 || idx >= len(b.layers) { return 0 }
	return b.layers[idx].view
}

layer_fb :: proc(b: ^Backend, layer: i32) -> vk.Framebuffer {
	if layer == 0 {
		ensure_scene_fb(b)
		return b.scene_fb
	}
	for len(b.layer_fbs) < int(layer) {
		li := i32(len(b.layer_fbs) + 1)
		t := layer_target(b, li)
		if t == nil { return 0 }
		fci := vk.FramebufferCreateInfo{
			sType = .FRAMEBUFFER_CREATE_INFO,
			renderPass = b.scene_pass,
			attachmentCount = 1,
			pAttachments = &t.view,
			width = u32(b.scene_w), height = u32(b.scene_h), layers = 1,
		}
		fb: vk.Framebuffer
		if b.disp.CreateFramebuffer(b.device, &fci, nil, &fb) != .SUCCESS { b.errors += 1; return 0 }
		append(&b.layer_fbs, fb)
	}
	return b.layer_fbs[layer-1]
}

blit_layer :: proc(b: ^Backend, cb: vk.CommandBuffer, from: i32) {
	blit_layer_area(b, cb, from, vk.Rect2D{extent = {u32(b.scene_w), u32(b.scene_h)}})
}

blit_layer_area :: proc(b: ^Backend, cb: vk.CommandBuffer, from: i32, ra: vk.Rect2D) {
	if from <= 0 { return }
	src_view := layer_view(b, from)
	if src_view == 0 { return }
	dst_fb := layer_fb(b, from - 1)
	if dst_fb == 0 { return }
	// barrier destination image SHADER_READ -> COLOR_ATTACHMENT
	dst_img := from - 1 == 0 ? b.scene.img : b.layers[from-2].img
	img_barrier(b, cb, dst_img, .SHADER_READ_ONLY_OPTIMAL, .COLOR_ATTACHMENT_OPTIMAL, {.COLOR}, 1,
		{.COLOR_ATTACHMENT_OUTPUT, .FRAGMENT_SHADER}, {.COLOR_ATTACHMENT_OUTPUT},
		{.SHADER_READ, .COLOR_ATTACHMENT_WRITE}, {.COLOR_ATTACHMENT_WRITE, .COLOR_ATTACHMENT_READ})
	rpbi := vk.RenderPassBeginInfo{
		sType = .RENDER_PASS_BEGIN_INFO,
		renderPass = b.scene_pass,
		framebuffer = dst_fb,
		renderArea = ra,
	}
	b.disp.CmdBeginRenderPass(cb, &rpbi, .INLINE)
	vp := vk.Viewport{width = f32(b.scene_w), height = f32(b.scene_h), maxDepth = 1}
	sc := ra
	b.disp.CmdSetViewport(cb, 0, 1, &vp)
	b.disp.CmdSetScissor(cb, 0, 1, &sc)
	pipe := comp_pipeline_get(b, 4, false)
	if pipe != 0 && int(from-1) < len(b.blit_sets) {
		pc := Comp_Push{}
		b.disp.CmdBindPipeline(cb, .GRAPHICS, pipe)
		b.disp.CmdBindDescriptorSets(cb, .GRAPHICS, b.comp_pipe_layout, 0, 1, &b.blit_sets[from-1], 0, nil)
		b.disp.CmdPushConstants(cb, b.comp_pipe_layout, {.FRAGMENT}, 0, 16, &pc)
		b.disp.CmdDraw(cb, 3, 1, 0, 0)
	}
	b.disp.CmdEndRenderPass(cb)
}

readback_scene :: proc(b: ^Backend, allocator: mem.Allocator) -> ([]byte, bool) {
	bpp := scene_format_bytes_per_pixel(b.scene_fmt)
	size := int(b.scene_w) * int(b.scene_h) * bpp
	hb := host_buffer_alloc(b, size, {.TRANSFER_DST})
	if hb.buf == 0 { return nil, false }
	defer buffer_free(b, &hb)
	cb := begin_temp_cmd(b)
	img_barrier(b, cb, b.scene.img, .SHADER_READ_ONLY_OPTIMAL, .TRANSFER_SRC_OPTIMAL, {.COLOR}, 1, {.FRAGMENT_SHADER}, {.TRANSFER}, {.SHADER_READ}, {.TRANSFER_READ})
	region := vk.BufferImageCopy{
		imageSubresource = {aspectMask = {.COLOR}, mipLevel = 0, baseArrayLayer = 0, layerCount = 1},
		imageExtent = {u32(b.scene_w), u32(b.scene_h), 1},
	}
	b.disp.CmdCopyImageToBuffer(cb, b.scene.img, .TRANSFER_SRC_OPTIMAL, hb.buf, 1, &region)
	img_barrier(b, cb, b.scene.img, .TRANSFER_SRC_OPTIMAL, .SHADER_READ_ONLY_OPTIMAL, {.COLOR}, 1, {.TRANSFER}, {.FRAGMENT_SHADER}, {.TRANSFER_READ}, {.SHADER_READ})
	end_temp_cmd(b, cb)
	// NOTE: host buffer copy-out done by mapped read in host_buffer_readback (below)
	mapped: rawptr
	if b.disp.MapMemory(b.device, hb.mem, 0, vk.DeviceSize(size), {}, &mapped) != .SUCCESS { return nil, false }
	out := make([]byte, size, allocator)
	copy(out, (cast([^]u8)mapped)[:size])
	b.disp.UnmapMemory(b.device, hb.mem)
	return out, true
}
