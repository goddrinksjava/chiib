package main

// input_studio — interactive demo exercising:
// - widgets.number_input (fixed-point i64, magnetic latch detents, Alt bypass,
//   opt-in pointer lock, custom format_proc, custom left/right slots)
// - Wayland pointer lock + relative pointer (infinite 3D camera rotation)
// - Wayland zwp_tablet_manager_v2 + shell on_raw_pointer hook (low-latency
//   pressure/tilt sketchpad)
// - Runtime Vulkan present-mode switching (FIFO / Mailbox / Immediate)

import "core:fmt"
import "core:log"
import "core:math"
import "core:os"
import ui "chiib:ui"
import r "chiib:render"
import wdg "chiib:widgets"
import sh "chiib:shell"
import vk_backend "chiib:backends/vulkan"
import plat "chiib:platform"

Stroke_Point :: struct {
	x, y:     f32, // canvas-local physical Px
	pressure: f32,
	new_seg:  bool,
}

State :: struct {
	shell:          ^sh.Shell,
	tab:            i32, // 0 = 3D Viewport, 1 = Sketchpad
	present_mode:   vk_backend.Present_Mode_Preference,

	// 3D viewport camera
	yaw:            f32,
	pitch:          f32,
	cam_dist:       f32,
	orbiting:       bool,
	last_mouse:     ui.Vec2,

	// Fixed-point inspector parameters
	fov_fp:         i64, // decimals=1 (600 -> 60.0 deg)
	scale_fp:       i64, // decimals=2 (100 -> 1.00x)
	brush_fp:       i64, // decimals=1 (80  -> 8.0 px)
	latch_res_dp:   int, // 4..32 dp
	fov_st:         wdg.Number_Input_State,
	scale_st:       wdg.Number_Input_State,
	brush_st:       wdg.Number_Input_State,
	latch_st:       wdg.Number_Input_State,

	// Sketchpad + raw pointer telemetry
	canvas_rect:    ui.Rect,
	drawing:        bool,
	strokes:        [dynamic]Stroke_Point,
	raw_samples:    u64,
	last_kind:      plat.Pointer_Kind,
	last_pressure:  f32,
	last_tilt_x:    f32,
	last_tilt_y:    f32,
	last_pos:       ui.Vec2,
	inited:         bool,
}

state_init :: proc(st: ^State) {
	if st.inited { return }
	st.inited = true
	st.yaw = 0.65
	st.pitch = 0.42
	st.cam_dist = 4.2
	st.fov_fp = 600   // 60.0 deg
	st.scale_fp = 100 // 1.00x
	st.brush_fp = 80  // 8.0 px
	st.latch_res_dp = 12
	st.last_pressure = 0.5
}

state_destroy :: proc(st: ^State) {
	wdg.number_input_state_destroy(&st.fov_st)
	wdg.number_input_state_destroy(&st.scale_st)
	wdg.number_input_state_destroy(&st.brush_st)
	wdg.number_input_state_destroy(&st.latch_st)
	delete(st.strokes)
}

// Pre-UI synchronous raw pointer hook: ingests mouse and tablet-v2 pen
// samples straight from wayland.pump() before ui.begin_frame.
on_raw_pointer :: proc(s: ^sh.Shell, ev: sh.Raw_Pointer_Event, user: rawptr) -> bool {
	st := cast(^State)user
	if st == nil { return false }
	st.raw_samples += 1
	st.last_kind = ev.pointer_kind
	if ev.pointer_kind == .Pen {
		st.last_pressure = ev.pressure
		st.last_tilt_x = ev.tilt_x
		st.last_tilt_y = ev.tilt_y
	}
	if ev.kind != .Relative_Move {
		st.last_pos = ev.pos
	}
	if st.tab != 1 { return false }

	rc := st.canvas_rect
	in_canvas := ev.pos.x >= rc.x && ev.pos.x <= rc.x + rc.w &&
		ev.pos.y >= rc.y && ev.pos.y <= rc.y + rc.h
	p_eff := ev.pointer_kind == .Pen ? max(ev.pressure, 0.08) : f32(0.65)

	switch ev.kind {
	case .Down:
		if ev.button == .Left && in_canvas {
			st.drawing = true
			append(&st.strokes, Stroke_Point{
				x        = f32(ev.pos.x - rc.x),
				y        = f32(ev.pos.y - rc.y),
				pressure = p_eff,
				new_seg  = true,
			})
			sh.shell_mark_all_dirty(s)
		}
	case .Up:
		if ev.button == .Left && st.drawing {
			st.drawing = false
			sh.shell_mark_all_dirty(s)
		}
	case .Move:
		if st.drawing && in_canvas {
			append(&st.strokes, Stroke_Point{
				x        = f32(ev.pos.x - rc.x),
				y        = f32(ev.pos.y - rc.y),
				pressure = p_eff,
				new_seg  = false,
			})
			sh.shell_mark_all_dirty(s)
		}
	case .Relative_Move:
	}
	return false
}

// --- Custom formatters & slots for widgets.number_input --------------------

fmt_deg :: proc(buf: []u8, raw: i64, dec: u8, user: rawptr) -> string {
	_ = user
	tmp: [48]u8
	s := wdg.fixed_format(tmp[:], raw, dec)
	return fmt.bprintf(buf, "%s°", s)
}

fmt_mult :: proc(buf: []u8, raw: i64, dec: u8, user: rawptr) -> string {
	_ = user
	tmp: [48]u8
	s := wdg.fixed_format(tmp[:], raw, dec)
	return fmt.bprintf(buf, "%sx", s)
}

fmt_px :: proc(buf: []u8, raw: i64, dec: u8, user: rawptr) -> string {
	_ = user
	tmp: [48]u8
	s := wdg.fixed_format(tmp[:], raw, dec)
	return fmt.bprintf(buf, "%s px", s)
}

fmt_dp :: proc(buf: []u8, raw: i64, dec: u8, user: rawptr) -> string {
	_ = user
	tmp: [48]u8
	s := wdg.fixed_format(tmp[:], raw, dec)
	return fmt.bprintf(buf, "%s dp", s)
}

Slot_Ctx :: struct {
	theme: ^wdg.Theme,
	label: string,
	key:   u64,
	val:   ^i64,
	reset: i64,
}

slot_left_label :: proc(ctx: ^ui.Context, user: rawptr) {
	sc := cast(^Slot_Ctx)user
	if sc == nil { return }
	ui.label(ctx, sc.label, ui.Options{
		font_size  = ui.dp(ctx, sc.theme.text.caption),
		text_color = sc.theme.colors.on_surface_dim,
		wrap       = .None,
		hit        = .Ignore,
	})
}

slot_right_reset :: proc(ctx: ^ui.Context, user: rawptr) {
	sc := cast(^Slot_Ctx)user
	if sc == nil || sc.val == nil || sc.val^ == sc.reset { return }
	rkey := ui.key_from(sc.key, "reset")
	sig := ui.signal(ctx, rkey)
	if sig.left_clicked {
		sc.val^ = sc.reset
	}
	if ui.row_scope(ctx, ui.Options{
		key       = rkey,
		width     = ui.sizing_fixed(ui.dp(ctx, 20)),
		height    = ui.sizing_fixed(ui.dp(ctx, 20)),
		bg        = sig.hovering ? sc.theme.colors.surface_hover : 0,
		radius    = ui.dp(ctx, 4),
		justify   = .Center,
		cross     = .Center,
		clickable = true,
	}) {
		ui.label(ctx, "↺", ui.Options{
			font_size  = ui.dp(ctx, 12),
			text_color = sc.theme.colors.accent,
			wrap       = .None,
			hit        = .Ignore,
		})
	}
}

// --- 3D wireframe viewport rendering ---------------------------------------

Viewport_Draw :: struct {
	yaw:      f32,
	pitch:    f32,
	dist:     f32,
	fov_deg:  f32,
	scale:    f32,
	grid_col: r.Color,
	cube_col: r.Color,
	oct_col:  r.Color,
	ax_x:     r.Color,
	ax_y:     r.Color,
	ax_z:     r.Color,
}

project_3d :: proc(d: ^Viewport_Draw, p: [3]f32, w, h: f32) -> (ui.Vec2, bool) {
	cy, sy := math.cos(d.yaw), math.sin(d.yaw)
	cp, sp := math.cos(d.pitch), math.sin(d.pitch)
	// Rotate around Y (yaw), then X (pitch).
	x1 := p.x * cy - p.z * sy
	z1 := p.x * sy + p.z * cy
	y2 := p.y * cp - z1 * sp
	z2 := p.y * sp + z1 * cp + d.dist
	if z2 < 0.15 { return {}, false }
	f := (h * 0.5) / math.tan(d.fov_deg * math.PI / 360.0)
	sx := w * 0.5 + (x1 / z2) * f
	sy_px := h * 0.5 - (y2 / z2) * f
	return {ui.Px(sx), ui.Px(sy_px)}, true
}

draw_3d_line :: proc(dl: ^ui.Draw_List, d: ^Viewport_Draw, a, b: [3]f32, w, h: f32, col: r.Color, thick: f32) {
	pa, oka := project_3d(d, a, w, h)
	pb, okb := project_3d(d, b, w, h)
	if oka && okb {
		ui.dl_line(dl, pa, pb, col, thick)
	}
}

draw_viewport :: proc(dl: ^ui.Draw_List, rect: ui.Rect, user: rawptr) {
	d := cast(^Viewport_Draw)user
	w, h := f32(rect.w), f32(rect.h)
	s := d.scale

	// Ground grid at y = -1.
	for i := -4; i <= 4; i += 1 {
		t := f32(i) * 0.5 * s
		ext := 2.0 * s
		draw_3d_line(dl, d, {t, -1, -ext}, {t, -1, ext}, w, h, d.grid_col, 1.0)
		draw_3d_line(dl, d, {-ext, -1, t}, {ext, -1, t}, w, h, d.grid_col, 1.0)
	}

	// Axis triad.
	draw_3d_line(dl, d, {0, 0, 0}, {1.2 * s, 0, 0}, w, h, d.ax_x, 2.0)
	draw_3d_line(dl, d, {0, 0, 0}, {0, 1.2 * s, 0}, w, h, d.ax_y, 2.0)
	draw_3d_line(dl, d, {0, 0, 0}, {0, 0, 1.2 * s}, w, h, d.ax_z, 2.0)

	// Wireframe cube.
	c := 0.85 * s
	verts := [8][3]f32{
		{-c, -c, -c}, {c, -c, -c}, {c, c, -c}, {-c, c, -c},
		{-c, -c,  c}, {c, -c,  c}, {c, c,  c}, {-c, c,  c},
	}
	edges := [12][2]int{
		{0, 1}, {1, 2}, {2, 3}, {3, 0},
		{4, 5}, {5, 6}, {6, 7}, {7, 4},
		{0, 4}, {1, 5}, {2, 6}, {3, 7},
	}
	for e in edges {
		draw_3d_line(dl, d, verts[e[0]], verts[e[1]], w, h, d.cube_col, 2.0)
	}

	// Inner octahedron.
	r := 0.55 * s
	oct := [6][3]f32{{r, 0, 0}, {-r, 0, 0}, {0, r, 0}, {0, -r, 0}, {0, 0, r}, {0, 0, -r}}
	oedges := [12][2]int{
		{2, 0}, {2, 1}, {2, 4}, {2, 5},
		{3, 0}, {3, 1}, {3, 4}, {3, 5},
		{0, 4}, {4, 1}, {1, 5}, {5, 0},
	}
	for e in oedges {
		draw_3d_line(dl, d, oct[e[0]], oct[e[1]], w, h, d.oct_col, 1.6)
	}
}

// --- Sketchpad rendering ---------------------------------------------------

Sketch_Draw :: struct {
	strokes:    []Stroke_Point,
	brush_px:   f32,
	ink_col:    r.Color,
	cursor_col: r.Color,
	cursor_pos: ui.Vec2,
	pressure:   f32,
	show_cur:   bool,
}

draw_sketchpad :: proc(dl: ^ui.Draw_List, rect: ui.Rect, user: rawptr) {
	_ = rect
	d := cast(^Sketch_Draw)user
	for i in 0..<len(d.strokes) {
		p := d.strokes[i]
		w := max(d.brush_px * p.pressure, 1.5)
		if p.new_seg || i == 0 {
			ui.dl_circle(dl, {ui.Px(p.x), ui.Px(p.y)}, ui.Px(w * 0.5), d.ink_col)
		} else {
			prev := d.strokes[i - 1]
			ui.dl_line(dl, {ui.Px(prev.x), ui.Px(prev.y)}, {ui.Px(p.x), ui.Px(p.y)}, d.ink_col, w)
		}
	}
	if d.show_cur {
		r := max(d.brush_px * max(d.pressure, 0.25) * 0.5, 3.0)
		ui.dl_circle(dl, d.cursor_pos, ui.Px(r), {}, ui.Stroke{color = d.cursor_col, width = ui.Px(1.5)})
	}
}

// --- Main UI build ---------------------------------------------------------

build :: proc(ctx: ^ui.Context, raw: rawptr) {
	st := cast(^State)raw
	state_init(st)
	theme := wdg.theme_catppuccin_mocha()
	_ = wdg.theme_scope(ctx, &theme)
	c := theme.colors

	if ui.column_scope(ctx, ui.Options{
		width  = ui.sizing_fill(),
		height = ui.sizing_fill(),
		bg     = c.background,
	}) {
		// Top toolbar
		if ui.row_scope(ctx, ui.Options{
			width    = ui.sizing_fill(),
			height   = ui.sizing_fixed(ui.dp(ctx, 48)),
			bg       = c.surface,
			border   = c.border,
			border_w = ui.dp(ctx, 1),
			pad      = ui.pad_xy(ui.dp(ctx, 14), ui.dp(ctx, 8)),
			gap      = ui.dp(ctx, 12),
			cross    = .Center,
		}) {
			ui.label(ctx, "Input Studio", ui.Options{
				font_size  = ui.dp(ctx, theme.text.title),
				text_color = c.on_surface,
				wrap       = .None,
			})

			tabs := [?]wdg.Tab_Item{{label = "3D Viewport"}, {label = "Sketchpad"}}
			_ = wdg.tabs(ctx, ui.key(ctx, "mode_tabs"), tabs[:], &st.tab)

			ui.box(ctx, ui.Options{width = ui.sizing_grow()})

			ui.label(ctx, "Present:", ui.Options{
				font_size  = ui.dp(ctx, theme.text.small),
				text_color = c.on_surface_dim,
				wrap       = .None,
			})
			pmodes := [3]struct {
				label: string,
				pref:  vk_backend.Present_Mode_Preference,
			}{
				{"FIFO", .Fifo},
				{"Mailbox", .Mailbox},
				{"Immediate", .Immediate},
			}
			for pm, idx in pmodes {
				kind: wdg.Button_Variant = st.present_mode == pm.pref ? .Primary : .Secondary
				if wdg.button(ctx, ui.key_i(ctx, "pm", u64(idx)), pm.label, kind) {
					st.present_mode = pm.pref
					sh.shell_set_present_mode(st.shell, pm.pref)
				}
			}
		}

		// Main body: canvas + right inspector
		if ui.row_scope(ctx, ui.Options{
			width  = ui.sizing_fill(),
			height = ui.sizing_grow(),
			pad    = ui.pad_all(ui.dp(ctx, 12)),
			gap    = ui.dp(ctx, 12),
		}) {
			// Left: interactive viewport or sketchpad
			if st.tab == 0 {
				vp_key := ui.key(ctx, "vp3d")
				sig := ui.signal(ctx, vp_key)
				if sig.drag_started {
					st.orbiting = true
					st.last_mouse = ctx.mouse
				}
				if sig.dragging && st.orbiting {
					ui.pointer_lock_request(ctx)
					delta: ui.Vec2
					if ui.is_pointer_locked(ctx) {
						delta = ui.pointer_relative_delta(ctx)
					} else {
						delta = {ctx.mouse.x - st.last_mouse.x, ctx.mouse.y - st.last_mouse.y}
						st.last_mouse = ctx.mouse
					}
					st.yaw += f32(delta.x) * 0.008
					st.pitch = clamp(st.pitch + f32(delta.y) * 0.008, -1.45, 1.45)
				} else {
					st.orbiting = false
				}
				if sig.right_pressed {
					st.yaw = 0.65
					st.pitch = 0.42
					st.cam_dist = 4.2
				}
				if sig.hovering {
					ws := ui.wheel_take(ctx, vp_key, 0, 0)
					if ws.claimed && ws.dy != 0 {
						st.cam_dist = clamp(st.cam_dist + f32(ws.dy) * 0.35, 1.8, 12.0)
					}
				}

				vd := Viewport_Draw{
					yaw      = st.yaw,
					pitch    = st.pitch,
					dist     = st.cam_dist,
					fov_deg  = f32(wdg.fixed_to_f64(st.fov_fp, 1)),
					scale    = f32(wdg.fixed_to_f64(st.scale_fp, 2)),
					grid_col = ui.linear(c.border),
					cube_col = ui.linear(c.accent),
					oct_col  = ui.linear(c.ok),
					ax_x     = ui.linear(c.error),
					ax_y     = ui.linear(c.ok),
					ax_z     = ui.linear(c.info),
				}
				ui.custom_draw_val(ctx, ui.Options{
					key       = vp_key,
					width     = ui.sizing_grow(),
					height    = ui.sizing_fill(),
					bg        = c.surface,
					border    = st.orbiting ? c.accent : c.border,
					border_w  = ui.dp(ctx, 1),
					radius    = ui.dp(ctx, theme.shapes.radius_m),
					clip      = .Local,
					clickable = true,
					focusable = true,
				}, draw_viewport, vd)
			} else {
				sk_key := ui.key(ctx, "sketch")
				if rc, ok := ui.last_rect(ctx, sk_key); ok {
					st.canvas_rect = rc
				}
				rc := st.canvas_rect
				in_c := st.last_pos.x >= rc.x && st.last_pos.x <= rc.x + rc.w &&
					st.last_pos.y >= rc.y && st.last_pos.y <= rc.y + rc.h
				sd := Sketch_Draw{
					strokes    = st.strokes[:],
					brush_px   = f32(wdg.fixed_to_f64(st.brush_fp, 1)) * ctx.scale,
					ink_col    = ui.linear(c.accent),
					cursor_col = ui.linear(c.on_surface),
					cursor_pos = {st.last_pos.x - rc.x, st.last_pos.y - rc.y},
					pressure   = st.last_pressure,
					show_cur   = in_c,
				}
				ui.custom_draw_val(ctx, ui.Options{
					key       = sk_key,
					width     = ui.sizing_grow(),
					height    = ui.sizing_fill(),
					bg        = c.surface,
					border    = st.drawing ? c.accent : c.border,
					border_w  = ui.dp(ctx, 1),
					radius    = ui.dp(ctx, theme.shapes.radius_m),
					clip      = .Local,
					clickable = true,
				}, draw_sketchpad, sd)
			}

			// Right: Inspector
			if ui.column_scope(ctx, ui.Options{
				width    = ui.sizing_fixed(ui.dp(ctx, 290)),
				height   = ui.sizing_fill(),
				bg       = c.surface,
				border   = c.border,
				border_w = ui.dp(ctx, 1),
				radius   = ui.dp(ctx, theme.shapes.radius_m),
				pad      = ui.pad_all(ui.dp(ctx, 14)),
				gap      = ui.dp(ctx, 10),
			}) {
				ui.label(ctx, "Inspector (Fixed-Point + Latch)", ui.Options{
					font_size  = ui.dp(ctx, theme.text.body),
					text_color = c.on_surface,
				})

				fov_key := ui.key(ctx, "ni_fov")
				fov_slot := Slot_Ctx{theme = &theme, label = "FOV", key = fov_key, val = &st.fov_fp, reset = 600}
				_ = wdg.number_input_fixed(ctx, fov_key, &st.fov_fp, &st.fov_st, wdg.Number_Input_Opts{
					decimals            = 1,
					has_min             = true,
					min_val             = 300,
					has_max             = true,
					max_val             = 1200,
					step                = 50,
					speed               = 1.5,
					pointer_lock        = true,
					latch_step          = 150, // latch every 15.0 deg
					latch_resistance_dp = f32(st.latch_res_dp),
					show_fill           = true,
					left_slot           = slot_left_label,
					right_slot          = slot_right_reset,
					format_proc         = fmt_deg,
					user                = &fov_slot,
				})

				scale_key := ui.key(ctx, "ni_scale")
				scale_slot := Slot_Ctx{theme = &theme, label = "Scale", key = scale_key, val = &st.scale_fp, reset = 100}
				_ = wdg.number_input_fixed(ctx, scale_key, &st.scale_fp, &st.scale_st, wdg.Number_Input_Opts{
					decimals            = 2,
					has_min             = true,
					min_val             = 25,
					has_max             = true,
					max_val             = 400,
					step                = 25,
					speed               = 1.0,
					pointer_lock        = true,
					latch_step          = 100, // latch at 1.00, 2.00, 3.00
					latch_resistance_dp = f32(st.latch_res_dp),
					show_fill           = true,
					left_slot           = slot_left_label,
					right_slot          = slot_right_reset,
					format_proc         = fmt_mult,
					user                = &scale_slot,
				})

				brush_key := ui.key(ctx, "ni_brush")
				brush_slot := Slot_Ctx{theme = &theme, label = "Brush", key = brush_key, val = &st.brush_fp, reset = 80}
				_ = wdg.number_input_fixed(ctx, brush_key, &st.brush_fp, &st.brush_st, wdg.Number_Input_Opts{
					decimals            = 1,
					has_min             = true,
					min_val             = 10,
					has_max             = true,
					max_val             = 480,
					step                = 10,
					speed               = 1.0,
					pointer_lock        = false, // opt-in off: normal pointer drag
					latch_step          = 50,    // latch every 5.0 px
					latch_resistance_dp = f32(st.latch_res_dp),
					show_fill           = true,
					left_slot           = slot_left_label,
					right_slot          = slot_right_reset,
					format_proc         = fmt_px,
					user                = &brush_slot,
				})

				latch_key := ui.key(ctx, "ni_latch")
				latch_slot := Slot_Ctx{theme = &theme, label = "Latch", key = latch_key}
				_ = wdg.number_input_int(ctx, latch_key, &st.latch_res_dp, &st.latch_st, wdg.Number_Input_Opts{
					has_min     = true,
					min_val     = 4,
					has_max     = true,
					max_val     = 32,
					step        = 2,
					speed       = 0.25,
					left_slot   = slot_left_label,
					format_proc = fmt_dp,
					user        = &latch_slot,
				})

				if st.tab == 1 {
					if wdg.button(ctx, ui.key(ctx, "clear_sketch"), "Clear Canvas", .Secondary) {
						clear(&st.strokes)
					}
				}

				ui.label(ctx, "Hold Alt while scrubbing to bypass latches. Click a field to type.", ui.Options{
					font_size  = ui.dp(ctx, theme.text.caption),
					text_color = c.on_surface_dim,
				})

				// Live input telemetry
				if ui.column_scope(ctx, ui.Options{
					width    = ui.sizing_fill(),
					bg       = c.surface_raised,
					border   = c.border,
					border_w = ui.dp(ctx, 1),
					radius   = ui.dp(ctx, theme.shapes.radius_s),
					pad      = ui.pad_all(ui.dp(ctx, 10)),
					gap      = ui.dp(ctx, 4),
				}) {
					tbuf: [128]u8
					ui.label(ctx, fmt.bprintf(tbuf[:], "Pointer lock: %s", ui.is_pointer_locked(ctx) ? "ACTIVE" : "unlocked"), ui.Options{
						font_size  = ui.dp(ctx, theme.text.caption),
						text_color = ui.is_pointer_locked(ctx) ? c.ok : c.on_surface_dim,
					})
					ui.label(ctx, fmt.bprintf(tbuf[:], "Raw samples: %d (%v)", st.raw_samples, st.last_kind), ui.Options{
						font_size  = ui.dp(ctx, theme.text.caption),
						text_color = c.on_surface,
					})
					ui.label(ctx, fmt.bprintf(tbuf[:], "Pen: P=%.2f  Tilt=%.1f°, %.1f°", st.last_pressure, st.last_tilt_x, st.last_tilt_y), ui.Options{
						font_size  = ui.dp(ctx, theme.text.caption),
						text_color = c.on_surface_dim,
					})
					ui.label(ctx, fmt.bprintf(tbuf[:], "Stroke pts: %d", len(st.strokes)), ui.Options{
						font_size  = ui.dp(ctx, theme.text.caption),
						text_color = c.on_surface_dim,
					})
				}
			}
		}
	}
}

main :: proc() {
	logger := log.create_console_logger(.Info)
	defer log.destroy_console_logger(logger)
	context.logger = logger

	font_path := ""
	if env := os.get_env_alloc("CHIIB_FONT", context.allocator); env != "" {
		font_path = env
	}
	pref, ok_pref := sh.backend_from_args(os.args)
	if !ok_pref {
		fmt.eprintln("input_studio: invalid --backend (expected auto|vulkan|software)")
		os.exit(1)
	}

	s: sh.Shell
	if err := sh.shell_init_with_config(&s, context.allocator, font_path, sh.Shell_Config{backend = pref}); err != .None {
		fmt.eprintf("input_studio: shell init failed (%v)\n", err)
		os.exit(1)
	}
	defer sh.shell_deinit(&s)

	st: State
	st.shell = &s
	defer state_destroy(&st)
	sh.shell_set_raw_pointer_hook(&s, on_raw_pointer, &st)

	if err := sh.open_window(&s, "chiib Input Studio", "chiib-input-studio", 1180, 720); err != .None {
		fmt.eprintf("input_studio: window failed (%v)\n", err)
		os.exit(1)
	}
	if err := sh.run(&s, build, &st); err != .None {
		fmt.eprintf("input_studio: run failed (%v)\n", err)
		os.exit(1)
	}
}
