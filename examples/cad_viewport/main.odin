package main

// cad_viewport — custom 3D viewport example: a depth-tested spinning cube
// rendered by an app-owned Vulkan pipeline into a library Gpu_Canvas,
// composited as a ui.texture under a compact UI overlay. Demonstrates
// resize-bucket reallocation, zero re-recording while paused/idle, and
// both Vulkan 1.3 dynamic rendering and the 1.2 render-pass fallback.

import "core:fmt"
import "core:math"
import "core:os"
import ui "chiib:ui"
import wdg "chiib:widgets"
import sh "chiib:shell"
import vk_backend "chiib:backends/vulkan"
import vk "vendor:vulkan"

SPEED_MAX :: f32(3.0)

Mat4 :: [4][4]f32 // column-major: m[col][row]

SHADER_CUBE_VERT :: #load("shaders/cube.vert.spv", []u8)
SHADER_CUBE_FRAG :: #load("shaders/cube.frag.spv", []u8)

State :: struct {
	shell:              ^sh.Shell,
	canvas:             vk_backend.Tex_Handle,
	device:             vk.Device,
	vertical_shader:    vk.ShaderModule,
	fragment_shader:    vk.ShaderModule,
	pipe_layout:        vk.PipelineLayout,
	pipe:               vk.Pipeline,
	rp:                 vk.RenderPass,
	fb:                 vk.Framebuffer,
	fb_generation:      u64,
	built:              bool,
	seen_generation:    u64,
	have_seen_generation: bool,
	angle:              f32,
	speed:              f32,
	paused:             bool,
	api_line:           [96]byte,
	view_line:          [96]byte,
	gen_line:           [128]byte,
	speed_line:         [64]byte,
}

mat4_mul :: proc(a, b: Mat4) -> Mat4 {
	out: Mat4
	for c in 0..<4 {
		for r in 0..<4 {
			out[c][r] = a[0][r] * b[c][0] + a[1][r] * b[c][1] + a[2][r] * b[c][2] + a[3][r] * b[c][3]
		}
	}
	return out
}

cube_mvp :: proc(angle: f32, aspect: f32) -> Mat4 {
	cy, sy := f32(math.cos(angle)), f32(math.sin(angle))
	tilt := f32(0.35)
	cx, sx := f32(math.cos(tilt)), f32(math.sin(tilt))
	ry := Mat4{
		{cy, 0, -sy, 0},
		{0, 1, 0, 0},
		{sy, 0, cy, 0},
		{0, 0, 0, 1},
	}
	rx := Mat4{
		{1, 0, 0, 0},
		{0, cx, sx, 0},
		{0, -sx, cx, 0},
		{0, 0, 0, 1},
	}
	view := Mat4{
		{1, 0, 0, 0},
		{0, 1, 0, 0},
		{0, 0, 1, 0},
		{0, 0, -3, 1},
	}
	near := f32(0.1)
	far := f32(10.0)
	f := f32(1.0 / math.tan(0.8))
	a := -far / (far - near)
	b := -far * near / (far - near)
	proj := Mat4{
		{f / aspect, 0, 0, 0},
		{0, -f, 0, 0},
		{0, 0, a, -1},
		{0, 0, b, 0},
	}
	return mat4_mul(proj, mat4_mul(view, mat4_mul(ry, rx)))
}

cube_build :: proc(gpu: ^vk_backend.Gpu_Canvas, st: ^State) {
	device := gpu.device
	st.device = device
	if gpu.get_instance_proc_addr != nil {
		vk.load_proc_addresses_global(rawptr(gpu.get_instance_proc_addr))
	}
	if gpu.instance != nil {
		vk.load_proc_addresses_instance(gpu.instance)
	}
	vk.load_proc_addresses_device(device)

	make_module :: proc(device: vk.Device, spv: []u8) -> vk.ShaderModule {
		ci := vk.ShaderModuleCreateInfo{
			sType = .SHADER_MODULE_CREATE_INFO,
			codeSize = len(spv),
			pCode = transmute([^]u32)raw_data(spv),
		}
		m: vk.ShaderModule
		if vk.CreateShaderModule(device, &ci, nil, &m) != .SUCCESS { return 0 }
		return m
	}
	st.vertical_shader = make_module(device, SHADER_CUBE_VERT)
	st.fragment_shader = make_module(device, SHADER_CUBE_FRAG)
	if st.vertical_shader == 0 || st.fragment_shader == 0 { return }

	pcr := vk.PushConstantRange{stageFlags = {.VERTEX}, offset = 0, size = 64}
	lci := vk.PipelineLayoutCreateInfo{
		sType = .PIPELINE_LAYOUT_CREATE_INFO,
		pushConstantRangeCount = 1,
		pPushConstantRanges = &pcr,
	}
	if vk.CreatePipelineLayout(device, &lci, nil, &st.pipe_layout) != .SUCCESS { return }

	render_pass := vk.RenderPass(0)
	if !gpu.has_dynamic_rendering {
		// Vulkan 1.2 fallback: app-owned render pass + framebuffer. The
		// library enters produce with both attachments already in their
		// attachment layouts and holds them there across calls.
		color_att := vk.AttachmentDescription{
			format = gpu.format,
			samples = {._1},
			loadOp = .CLEAR,
			storeOp = .STORE,
			initialLayout = .COLOR_ATTACHMENT_OPTIMAL,
			finalLayout = .COLOR_ATTACHMENT_OPTIMAL,
		}
		depth_att := vk.AttachmentDescription{
			format = gpu.depth_format,
			samples = {._1},
			loadOp = .CLEAR,
			storeOp = .STORE,
			initialLayout = .DEPTH_STENCIL_ATTACHMENT_OPTIMAL,
			finalLayout = .DEPTH_STENCIL_ATTACHMENT_OPTIMAL,
		}
		atts := [2]vk.AttachmentDescription{color_att, depth_att}
		cref := vk.AttachmentReference{attachment = 0, layout = .COLOR_ATTACHMENT_OPTIMAL}
		dref := vk.AttachmentReference{attachment = 1, layout = .DEPTH_STENCIL_ATTACHMENT_OPTIMAL}
		sub := vk.SubpassDescription{
			pipelineBindPoint = .GRAPHICS,
			colorAttachmentCount = 1,
			pColorAttachments = &cref,
			pDepthStencilAttachment = &dref,
		}
		dep := vk.SubpassDependency{
			srcSubpass = vk.SUBPASS_EXTERNAL,
			dstSubpass = 0,
			srcStageMask = {.COLOR_ATTACHMENT_OUTPUT, .EARLY_FRAGMENT_TESTS},
			dstStageMask = {.COLOR_ATTACHMENT_OUTPUT, .EARLY_FRAGMENT_TESTS},
			srcAccessMask = {},
			dstAccessMask = {.COLOR_ATTACHMENT_WRITE, .DEPTH_STENCIL_ATTACHMENT_WRITE},
			dependencyFlags = {.BY_REGION},
		}
		rpci := vk.RenderPassCreateInfo{
			sType = .RENDER_PASS_CREATE_INFO,
			attachmentCount = 2,
			pAttachments = &atts[0],
			subpassCount = 1,
			pSubpasses = &sub,
			dependencyCount = 1,
			pDependencies = &dep,
		}
		if vk.CreateRenderPass(device, &rpci, nil, &st.rp) != .SUCCESS { return }
		render_pass = st.rp
	}

	stages := [2]vk.PipelineShaderStageCreateInfo{
		{sType = .PIPELINE_SHADER_STAGE_CREATE_INFO, stage = {.VERTEX}, module = st.vertical_shader, pName = "main"},
		{sType = .PIPELINE_SHADER_STAGE_CREATE_INFO, stage = {.FRAGMENT}, module = st.fragment_shader, pName = "main"},
	}
	vi := vk.PipelineVertexInputStateCreateInfo{sType = .PIPELINE_VERTEX_INPUT_STATE_CREATE_INFO}
	ia := vk.PipelineInputAssemblyStateCreateInfo{sType = .PIPELINE_INPUT_ASSEMBLY_STATE_CREATE_INFO, topology = .TRIANGLE_LIST}
	vp := vk.PipelineViewportStateCreateInfo{sType = .PIPELINE_VIEWPORT_STATE_CREATE_INFO, viewportCount = 1, scissorCount = 1}
	rs := vk.PipelineRasterizationStateCreateInfo{
		sType = .PIPELINE_RASTERIZATION_STATE_CREATE_INFO,
		polygonMode = .FILL,
		cullMode = {},
		frontFace = .COUNTER_CLOCKWISE,
		lineWidth = 1.0,
	}
	ms := vk.PipelineMultisampleStateCreateInfo{
		sType = .PIPELINE_MULTISAMPLE_STATE_CREATE_INFO,
		rasterizationSamples = {._1},
	}
	ds := vk.PipelineDepthStencilStateCreateInfo{
		sType = .PIPELINE_DEPTH_STENCIL_STATE_CREATE_INFO,
		depthTestEnable = true,
		depthWriteEnable = true,
		depthCompareOp = .LESS,
	}
	ba := vk.PipelineColorBlendAttachmentState{blendEnable = false, colorWriteMask = {.R, .G, .B, .A}}
	cb := vk.PipelineColorBlendStateCreateInfo{
		sType = .PIPELINE_COLOR_BLEND_STATE_CREATE_INFO,
		attachmentCount = 1,
		pAttachments = &ba,
	}
	dyn := [2]vk.DynamicState{.VIEWPORT, .SCISSOR}
	dci := vk.PipelineDynamicStateCreateInfo{
		sType = .PIPELINE_DYNAMIC_STATE_CREATE_INFO,
		dynamicStateCount = 2,
		pDynamicStates = &dyn[0],
	}
	prc := vk.PipelineRenderingCreateInfo{
		sType = .PIPELINE_RENDERING_CREATE_INFO,
		colorAttachmentCount = 1,
		pColorAttachmentFormats = &gpu.format,
		depthAttachmentFormat = gpu.depth_format,
	}
	ci := vk.GraphicsPipelineCreateInfo{
		sType = .GRAPHICS_PIPELINE_CREATE_INFO,
		stageCount = 2,
		pStages = &stages[0],
		pVertexInputState = &vi,
		pInputAssemblyState = &ia,
		pViewportState = &vp,
		pRasterizationState = &rs,
		pMultisampleState = &ms,
		pDepthStencilState = &ds,
		pColorBlendState = &cb,
		pDynamicState = &dci,
		layout = st.pipe_layout,
		renderPass = render_pass,
	}
	if gpu.has_dynamic_rendering { ci.pNext = &prc }
	if vk.CreateGraphicsPipelines(device, 0, 1, &ci, nil, &st.pipe) != .SUCCESS { return }
	st.built = true
}

cube_produce :: proc(gpu: ^vk_backend.Gpu_Canvas, user: rawptr) {
	st := cast(^State)user
	if !st.built {
		cube_build(gpu, st)
		if !st.built { return }
	}
	if st.have_seen_generation {
		if st.seen_generation != gpu.generation {
			fmt.printf("cad_viewport: canvas generation %d -> %d (extent %dx%d)\n",
				st.seen_generation, gpu.generation, gpu.extent.width, gpu.extent.height)
			st.seen_generation = gpu.generation
		}
	} else {
		st.seen_generation = gpu.generation
		st.have_seen_generation = true
	}

	if !gpu.has_dynamic_rendering {
		if st.fb == 0 || st.fb_generation != gpu.generation {
			if st.fb != 0 { vk.DestroyFramebuffer(st.device, st.fb, nil); st.fb = 0 }
			views := [2]vk.ImageView{gpu.view, gpu.depth}
			fci := vk.FramebufferCreateInfo{
				sType = .FRAMEBUFFER_CREATE_INFO,
				renderPass = st.rp,
				attachmentCount = 2,
				pAttachments = &views[0],
				width = gpu.extent.width,
				height = gpu.extent.height,
				layers = 1,
			}
			if vk.CreateFramebuffer(st.device, &fci, nil, &st.fb) != .SUCCESS { return }
			st.fb_generation = gpu.generation
		}
	}

	aspect := f32(gpu.extent.width) / max(f32(gpu.extent.height), 1.0)
	mvp := cube_mvp(st.angle, aspect)
	clear_color := [4]f32{0.035, 0.045, 0.06, 1.0}
	depth_clear := vk.ClearDepthStencilValue{depth = 1.0}

	if gpu.has_dynamic_rendering {
		cv := vk.ClearValue{color = vk.ClearColorValue{float32 = clear_color}}
		dv := vk.ClearValue{depthStencil = depth_clear}
		catt := vk.RenderingAttachmentInfo{
			sType = .RENDERING_ATTACHMENT_INFO,
			imageView = gpu.view,
			imageLayout = .COLOR_ATTACHMENT_OPTIMAL,
			loadOp = .CLEAR,
			storeOp = .STORE,
			clearValue = cv,
		}
		datt := vk.RenderingAttachmentInfo{
			sType = .RENDERING_ATTACHMENT_INFO,
			imageView = gpu.depth,
			imageLayout = .DEPTH_STENCIL_ATTACHMENT_OPTIMAL,
			loadOp = .CLEAR,
			storeOp = .STORE,
			clearValue = dv,
		}
		ri := vk.RenderingInfo{
			sType = .RENDERING_INFO,
			renderArea = {extent = gpu.extent},
			layerCount = 1,
			colorAttachmentCount = 1,
			pColorAttachments = &catt,
			pDepthAttachment = &datt,
		}
		vk.CmdBeginRendering(gpu.cmd, &ri)
	} else {
		cvs := [2]vk.ClearValue{
			{color = vk.ClearColorValue{float32 = clear_color}},
			{depthStencil = depth_clear},
		}
		rpbi := vk.RenderPassBeginInfo{
			sType = .RENDER_PASS_BEGIN_INFO,
			renderPass = st.rp,
			framebuffer = st.fb,
			renderArea = {extent = gpu.extent},
			clearValueCount = 2,
			pClearValues = &cvs[0],
		}
		vk.CmdBeginRenderPass(gpu.cmd, &rpbi, .INLINE)
	}

	vp := vk.Viewport{
		x = 0, y = 0,
		width = f32(gpu.extent.width),
		height = f32(gpu.extent.height),
		minDepth = 0, maxDepth = 1,
	}
	sc := vk.Rect2D{extent = gpu.extent}
	vk.CmdSetViewport(gpu.cmd, 0, 1, &vp)
	vk.CmdSetScissor(gpu.cmd, 0, 1, &sc)
	vk.CmdBindPipeline(gpu.cmd, .GRAPHICS, st.pipe)
	vk.CmdPushConstants(gpu.cmd, st.pipe_layout, {.VERTEX}, 0, u32(size_of(Mat4)), &mvp)
	vk.CmdDraw(gpu.cmd, 36, 1, 0, 0)

	if gpu.has_dynamic_rendering {
		vk.CmdEndRendering(gpu.cmd)
	} else {
		vk.CmdEndRenderPass(gpu.cmd)
	}
}

cube_teardown :: proc(user: rawptr) {
	st := cast(^State)user
	if st.device == nil { return }
	if st.fb != 0 { vk.DestroyFramebuffer(st.device, st.fb, nil) }
	if st.rp != 0 { vk.DestroyRenderPass(st.device, st.rp, nil) }
	if st.pipe != 0 { vk.DestroyPipeline(st.device, st.pipe, nil) }
	if st.pipe_layout != 0 { vk.DestroyPipelineLayout(st.device, st.pipe_layout, nil) }
	if st.vertical_shader != 0 { vk.DestroyShaderModule(st.device, st.vertical_shader, nil) }
	if st.fragment_shader != 0 { vk.DestroyShaderModule(st.device, st.fragment_shader, nil) }
	st.fb = 0
	st.rp = 0
	st.pipe = 0
	st.pipe_layout = 0
	st.vertical_shader = 0
	st.fragment_shader = 0
	st.built = false
}

build :: proc(ctx: ^ui.Context, state_raw: rawptr) {
	st := cast(^State)state_raw
	theme := wdg.theme_dark()

	root := ui.key_from(0, "cad_viewport")
	viewport_key := ui.key_from(root, "viewport")
	card_key := ui.key_from(root, "card")
	pause_key := ui.key_from(root, "pause")
	speed_key := ui.key_from(root, "speed")

	vp_w := i32(ctx.avail.x)
	vp_h := i32(ctx.avail.y)
	if vp_w > 0 && vp_h > 0 {
		_ = vk_backend.canvas_resize(&st.shell.backend, st.canvas, vp_w, vp_h)
	}

	if ui.overlay_scope(ctx, ui.Options{
		key = root,
		width = ui.fill(),
		height = ui.fill(),
		bg = ui.rgb(10, 12, 16),
	}) {
		tp := ui.Texture_Params{
			tint = {1, 1, 1, 1},
			fit = .Stretch,
			filter = .Linear,
			address = .Clamp_To_Edge,
		}
		ui.texture(ctx, ui.Options{
			key = viewport_key,
			width = ui.fill(),
			height = ui.fill(),
			hit = .Pass,
		}, st.canvas.idx, st.canvas.gen, ui.Px(vp_w), ui.Px(vp_h), tp)

		if ui.absolute_scope(ctx, ui.Options{
			width = ui.fill(),
			height = ui.fill(),
			pad = ui.dp_inset(ctx, 12, 12, 12, 12),
		}) {
			if ui.column_scope(ctx, ui.Options{
				key = card_key,
				width = ui.fixed(ui.dp(ctx, 230)),
				height = ui.fit(),
				bg = ui.rgba(22, 25, 32, 220),
				border = theme.colors.border_raised,
				border_w = ui.dp(ctx, theme.shapes.border_w),
				radius = ui.dp(ctx, theme.shapes.radius_m),
				pad = ui.dp_inset(ctx, 12, 10, 12, 12),
				gap = ui.dp(ctx, 8),
				font = theme.fonts.body,
				font_size = ui.dp(ctx, theme.text.small),
				text_color = theme.colors.on_surface,
			}) {

				ui.label(ctx, "CAD Viewport", ui.Options{
					font_size = ui.dp(ctx, theme.text.title),
					text_color = theme.colors.on_surface,
				})

				chip_style := wdg.chip_style_themed(ctx, &theme)
				if wdg.chip(ctx, pause_key, st.paused ? "Resume" : "Pause", st.paused, chip_style) {
					st.paused = !st.paused
				}

				spd_label := fmt.bprintf(st.speed_line[:], "Spin speed: %.2f rad/s", st.speed)
				ui.label(ctx, spd_label, ui.Options{text_color = theme.colors.on_surface_dim})
				if ui.row_scope(ctx, ui.Options{
					key = speed_key,
					width = ui.fill(),
					height = ui.fixed(ui.dp(ctx, 18)),
					clickable = true,
					bg = theme.colors.field,
					border = theme.colors.border,
					border_w = ui.dp(ctx, theme.shapes.border_w),
					radius = ui.dp(ctx, 4),
				}) {
					frac := clamp(st.speed / SPEED_MAX, 0, 1)
					ui.box(ctx, ui.Options{
						width = ui.sizing_pct(frac),
						height = ui.fill(),
						bg = theme.colors.accent,
						radius = ui.dp(ctx, 4),
						hit = .Ignore,
					})
				}
				sig := ui.signal(ctx, speed_key)
				if sig.dragging {
					ui.drag_consume(ctx, speed_key)
				}
				if sig.dragging || sig.left_clicked {
					if r, ok := ui.last_rect(ctx, speed_key); ok && r.w > 0 {
						f := clamp((ctx.mouse.x - r.x) / r.w, 0, 1)
						st.speed = f32(f) * SPEED_MAX
					}
				}

				api_major := vk.API_VERSION_MAJOR(st.shell.backend.api_version)
				api_minor := vk.API_VERSION_MINOR(st.shell.backend.api_version)
				mode := st.shell.backend.has_dynamic_rendering ? "dynamic rendering" : "render pass"
				api_line := fmt.bprintf(st.api_line[:], "Vulkan %d.%d (%s)", api_major, api_minor, mode)
				ui.label(ctx, api_line, ui.Options{text_color = theme.colors.on_surface_dim})

				view_line := fmt.bprintf(st.view_line[:], "Viewport: %d x %d", vp_w, vp_h)
				ui.label(ctx, view_line, ui.Options{text_color = theme.colors.on_surface_dim})

				gen := vk_backend.canvas_generation(&st.shell.backend, st.canvas)
				rec := vk_backend.canvas_record_count(&st.shell.backend, st.canvas)
				gen_line := fmt.bprintf(st.gen_line[:], "generation: %d   records: %d", gen, rec)
				ui.label(ctx, gen_line, ui.Options{text_color = theme.colors.on_surface_dim})

			} // card
		} // absolute layer
	} // root

	if !st.paused {
		st.angle += f32(ctx.dt_ms) * 0.001 * st.speed
		vk_backend.canvas_invalidate(&st.shell.backend, st.canvas)
		ui.wake_next_frame(ctx)
	}
}

main :: proc() {
	font_path := ""
	if env := os.get_env_alloc("CHIIB_FONT", context.allocator); env != "" {
		font_path = env
	}
	s: sh.Shell
	if err := sh.shell_init_with_config(&s, context.allocator, font_path, sh.Shell_Config{backend = .Vulkan}); err != .None {
		fmt.eprintf("cad_viewport: shell init failed (%v)\n", err)
		os.exit(1)
	}
	defer sh.shell_deinit(&s)
	if err := sh.open_window(&s, "chiib cad_viewport", "chiib-cad-viewport", 960, 640); err != .None {
		fmt.eprintf("cad_viewport: window failed (%v)\n", err)
		os.exit(1)
	}

	st: State
	st.shell = &s
	st.speed = 0.8

	init_w, init_h: i32 = 64, 64
	bw, bh := sh.shell_buffer_size(&s)
	if bw > 1 && bh > 1 {
		init_w = bw
		init_h = bh
	}
	h, cerr := vk_backend.canvas_register(&s.backend, vk_backend.Canvas_Desc{
		produce = cube_produce,
		teardown = cube_teardown,
		user = &st,
		w = init_w,
		h = init_h,
		depth = true,
		format = .Rgba16_Float,
		primaries = .Bt709,
		trc = .Linear,
	})
	if cerr != .None {
		fmt.eprintf("cad_viewport: canvas register failed (%v)\n", cerr)
		os.exit(1)
	}
	st.canvas = h
	defer vk_backend.canvas_unregister(&s.backend, st.canvas)

	fmt.printf("cad_viewport: Vulkan %d.%d (dynamicRendering=%v)\n",
		vk.API_VERSION_MAJOR(s.backend.api_version),
		vk.API_VERSION_MINOR(s.backend.api_version),
		s.backend.has_dynamic_rendering)

	if err := sh.run(&s, build, &st); err != .None {
		fmt.eprintf("cad_viewport: run failed (%v)\n", err)
		os.exit(1)
	}
}
