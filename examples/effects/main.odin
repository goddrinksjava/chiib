package main

// effects — visual effects showcase: live moving UI and text underneath a
// draggable frosted-glass backdrop-blur card, multi-stop and 4-corner
// gradient swatches, and a draggable custom SPIR-V refraction lens shader.

import "core:fmt"
import "core:math"
import "core:os"
import ui "chiib:ui"
import r "chiib:render"
import sh "chiib:shell"
import vk_backend "chiib:backends/vulkan"

LENS_FRAG :: #load("shaders/lens.frag.spv", []u8)

State :: struct {
	lens_id:       u32,
	blur_pos:      ui.Vec2,
	blur_start:    ui.Vec2,
	blur_anchor:   ui.Vec2,
	blur_dragging: bool,
	lens_pos:      ui.Vec2,
	lens_start:    ui.Vec2,
	lens_anchor:   ui.Vec2,
	lens_dragging: bool,
	lens_data:     [4]f32, // strength, phase, 0, 0
}

bytes_f32x4 :: proc(v: ^[4]f32) -> []u8 {
	return (cast([^]u8)v)[:size_of([4]f32)]
}

strip_texts := [?]string{
	"LAN-to-LAN provisioning",
	"Frosted glass backdrop blur",
	"Multi-stop linear gradients",
	"Radial colour fields",
	"Four-corner gradient swatches",
	"Tier-3 custom shader records",
}

build :: proc(ctx: ^ui.Context, state_raw: rawptr) {
	st := cast(^State)state_raw
	root := ui.key_from(0, "effects")
	swatch_key := ui.key_from(root, "swatches")
	strip_key := ui.key_from(root, "strip")
	blur_key := ui.key_from(root, "blur-card")
	lens_key := ui.key_from(root, "lens-card")

	// Draggable cards track pointer deltas from the previous-frame signal.
	blur_sig := ui.signal(ctx, blur_key)
	if blur_sig.dragging {
		ui.drag_consume(ctx, blur_key)
		if !st.blur_dragging {
			st.blur_dragging = true
			st.blur_start = st.blur_pos
			st.blur_anchor = ctx.mouse
		}
		st.blur_pos = {
			st.blur_start.x + (ctx.mouse.x - st.blur_anchor.x),
			st.blur_start.y + (ctx.mouse.y - st.blur_anchor.y),
		}
	} else {
		st.blur_dragging = false
	}
	lens_sig := ui.signal(ctx, lens_key)
	if lens_sig.dragging {
		ui.drag_consume(ctx, lens_key)
		if !st.lens_dragging {
			st.lens_dragging = true
			st.lens_start = st.lens_pos
			st.lens_anchor = ctx.mouse
		}
		st.lens_pos = {
			st.lens_start.x + (ctx.mouse.x - st.lens_anchor.x),
			st.lens_start.y + (ctx.mouse.y - st.lens_anchor.y),
		}
	} else {
		st.lens_dragging = false
	}

	st.lens_data[0] = 0.035
	st.lens_data[1] = f32(ctx.now_ms) * 0.0018

	if ui.overlay_scope(ctx, ui.Options{key = root, width = ui.fill(), height = ui.fill(), bg = ui.rgb(14, 16, 22)}) {
		if ui.absolute_scope(ctx, ui.Options{key = ui.key_from(root, "abs"), width = ui.fill(), height = ui.fill()}) {

			// Live moving text strip (painted first; the blur card blurs it).
			phase := f32(ctx.now_ms) * 0.0013
			strip_x := ui.Px(70.0 + 90.0 * f32(math.sin(f64(phase))))
			if ui.column_scope(ctx, ui.Options{
				key = strip_key,
				width = ui.fixed(ui.dp(ctx, 520)),
				height = ui.fit(),
				fixed_pos = {strip_x, ui.Px(310)},
				gap = ui.dp(ctx, 10),
				z = 1,
			}) {
				row_h := ui.dp(ctx, 46)
				strip_colors := [?]ui.Packed_Color{
					ui.rgb(180, 62, 70),
					ui.rgb(54, 112, 168),
					ui.rgb(60, 140, 108),
					ui.rgb(150, 96, 172),
					ui.rgb(188, 132, 54),
					ui.rgb(72, 118, 162),
				}
				for i in 0..<len(strip_texts) {
					if ui.row_scope(ctx, ui.Options{
						key = ui.key_from_i(root, "strip-row", u64(i)),
						width = ui.fixed(ui.dp(ctx, 520)),
						height = ui.fixed(row_h),
						bg = strip_colors[i],
						radius = ui.dp(ctx, 10),
						pad = ui.dp_inset(ctx, 14, 8, 14, 8),
						cross = .Center,
					}) {
						ui.label(ctx, strip_texts[i], ui.Options{
							font_size = ui.dp(ctx, 20),
							text_color = ui.rgb(245, 247, 250),
						})
					} // row
				}
			} // strip column

			// Gradient swatches: multi-stop linear, radial, and 4-corner.
			if ui.row_scope(ctx, ui.Options{
				key = swatch_key,
				width = ui.fit(),
				height = ui.fit(),
				fixed_pos = {ui.dp(ctx, 24), ui.dp(ctx, 24)},
				gap = ui.dp(ctx, 12),
				z = 5,
			}) {
				linear_stops := []ui.Gradient_Stop{
					{0.0, {1.0, 0.15, 0.20, 1.0}},
					{0.5, {1.0, 0.78, 0.18, 1.0}},
					{1.0, {0.12, 0.45, 0.95, 1.0}},
				}
				radial_stops := []ui.Gradient_Stop{
					{0.0, {0.95, 0.95, 0.98, 1.0}},
					{0.55, {0.35, 0.62, 0.95, 1.0}},
					{1.0, {0.12, 0.15, 0.30, 1.0}},
				}
				ui.gradient(ctx, ui.Options{
					key = ui.key_from(root, "grad-linear"),
					width = ui.fixed(ui.dp(ctx, 150)),
					height = ui.fixed(ui.dp(ctx, 92)),
					radius = ui.dp(ctx, 14),
					z = 5,
				}, ui.gradient_linear({0, 0.5}, {1, 0.5}, linear_stops))
				ui.gradient(ctx, ui.Options{
					key = ui.key_from(root, "grad-radial"),
					width = ui.fixed(ui.dp(ctx, 150)),
					height = ui.fixed(ui.dp(ctx, 92)),
					radius = ui.dp(ctx, 14),
					z = 5,
				}, ui.gradient_radial({0.5, 0.5}, 0.58, radial_stops))
				ui.gradient(ctx, ui.Options{
					key = ui.key_from(root, "grad-corners"),
					width = ui.fixed(ui.dp(ctx, 150)),
					height = ui.fixed(ui.dp(ctx, 92)),
					radius = ui.dp(ctx, 14),
					z = 5,
				}, ui.gradient_corners(
					r.Color{0.95, 0.20, 0.25, 1.0},
					r.Color{0.20, 0.85, 0.45, 1.0},
					r.Color{0.15, 0.35, 0.95, 1.0},
					r.Color{0.95, 0.80, 0.20, 1.0},
				))
			} // swatches row

			// Draggable frosted-glass backdrop blur card.
			ui.effect(ctx, ui.Options{
				key = blur_key,
				width = ui.fixed(ui.dp(ctx, 300)),
				height = ui.fixed(ui.dp(ctx, 190)),
				fixed_pos = st.blur_pos,
				radius = ui.dp(ctx, 26),
				clickable = true,
				z = 10,
			}, ui.effect_blur(ui.dp(ctx, 10), r.Color{0.82, 0.88, 0.98, 0.30}))

			// Draggable custom-shader lens card (Tier-3 Cmd_Tag.Custom).
			ui.custom_shader(ctx, ui.Options{
				key = lens_key,
				width = ui.fixed(ui.dp(ctx, 190)),
				height = ui.fixed(ui.dp(ctx, 150)),
				fixed_pos = st.lens_pos,
				clickable = true,
				z = 20,
			}, st.lens_id, bytes_f32x4(&st.lens_data))

		} // absolute
	} // root
	ui.wake_next_frame(ctx)
}

main :: proc() {
	font_path := ""
	if env := os.get_env_alloc("CHIIB_FONT", context.allocator); env != "" {
		font_path = env
	}
	pref, ok_pref := sh.backend_from_args(os.args)
	if !ok_pref {
		fmt.eprintln("effects: invalid --backend (expected auto|vulkan|software)")
		os.exit(1)
	}
	s: sh.Shell
	if err := sh.shell_init_with_config(&s, context.allocator, font_path, sh.Shell_Config{backend = pref}); err != .None {
		fmt.eprintf("effects: shell init failed (%v)\n", err)
		os.exit(1)
	}
	defer sh.shell_deinit(&s)

	lens_id: u32 = 0
	if sh.shell_active_backend(&s) == .Vulkan {
		lerr: vk_backend.Error
		lens_id, lerr = vk_backend.custom_shader_register(&s.backend, vk_backend.Custom_Shader_Desc{
			frag_spv = LENS_FRAG,
			data_size = 16,
			reads_backdrop = true,
			name = "effects-lens",
		})
		if lerr != .None || lens_id == 0 {
			fmt.eprintf("effects: lens shader register failed (%v)\n", lerr)
			os.exit(1)
		}
	}
	defer if lens_id != 0 { vk_backend.custom_shader_unregister(&s.backend, lens_id) }

	if err := sh.open_window(&s, "chiib effects", "chiib-effects", 960, 640); err != .None {
		fmt.eprintf("effects: window failed (%v)\n", err)
		os.exit(1)
	}

	st: State
	st.lens_id = lens_id
	st.blur_pos = {ui.Px(300), ui.Px(220)}
	st.lens_pos = {ui.Px(650), ui.Px(310)}
	if err := sh.run(&s, build, &st); err != .None {
		fmt.eprintf("effects: run failed (%v)\n", err)
		os.exit(1)
	}
}
