package main

// telemetry — interactive Glaze-inspired Telemetry Dashboard exercising
// chiib:widgets (Waves 1–3 + charts: sparkline, line_plot,
// bar_chart, donut_chart, ring_gauge, radar_chart), theme presets,
// frosted-glass command palette with inline rebind, and toast notifications.

import "core:fmt"
import "core:math"
import "core:os"
import ui "chiib:ui"
import wdg "chiib:widgets"
import sh "chiib:shell"

THEME_NAMES := [7]string{
	"Catppuccin Mocha",
	"Catppuccin Latte",
	"One Dark",
	"One Light",
	"Gruvbox Dark",
	"Gruvbox Light",
	"Ayu Dark",
}

NAV_ITEMS := [5]string{"Overview", "Scale Lab", "Clusters", "Logs", "Hierarchy"}
RADAR_LABELS := [8]string{"CPU", "GPU", "Mem", "IO", "Net", "VRAM", "Cache", "Sync"}

State :: struct {
	nav_idx:        i32,
	theme_idx:      i32,
	radar_axes:     f32,
	smooth_curves:  bool,
	show_grid:      bool,
	show_legend:    bool,
	stacked_bars:   bool,
	check_alerts:   bool,
	reduced_motion: bool,
	live_stream:    bool,
	sample_rate:    f32,
	search_st:      wdg.Text_Input_State,
	table_st:       wdg.Table_State,
	log_st:         wdg.Log_View_State,
	tree_scroll:    ui.Scroll_State,
	tree_open:      [4]bool,
	tree_sel:       u64,
	toast_q:        wdg.Toast_Queue,
	palette_open:   bool,
	palette_st:     wdg.Palette_State,
	shortcut_buf:   [32]u8,
	shortcut_len:   int,
	collapsible_ok: bool,
	phase:          f64,
	fps_hist:       [64]f32,
	gpu_hist:       [64]f32,
	cpu_hist:       [64]f32,
	mem_hist:       [32]f32,
	scale_scenario: i32, // 0 = Boundary Hover (69..71), 1 = Spike & Decay, 2 = Step Shift
	scale_hist:     [64]f32,
	inited:         bool,
}

sample_telemetry :: proc(st: ^State) {
	for i in 0..<len(st.fps_hist) {
		t := st.phase + f64(i) * 0.16
		st.fps_hist[i] = f32(60.5 + math.sin(t) * 4.5 + math.cos(t * 0.43) * 2.5 + math.sin(t * 1.9) * 0.8)
		st.gpu_hist[i] = f32(58.0 + math.sin(t * 0.72 + 0.6) * 16.0 + math.cos(t * 1.3) * 4.0)
		st.cpu_hist[i] = f32(36.0 + math.cos(t * 0.55) * 12.0 + math.sin(t * 1.1) * 3.0)
	}
	for i in 0..<len(st.mem_hist) {
		t := st.phase * 0.5 + f64(i) * 0.24
		st.mem_hist[i] = f32(50.0 + math.sin(t) * 11.0 + math.cos(t * 0.6) * 3.5)
	}
	for i in 0..<len(st.scale_hist) {
		t := st.phase + f64(i) * 0.14
		switch st.scale_scenario {
		case 0:
			// Constantly crosses the 70 tick boundary (64..71.5) to stress scale bounce.
			st.scale_hist[i] = f32(67.5 + math.sin(t * 1.1) * 3.8 + math.cos(t * 0.37) * 1.2)
		case 1:
			// Calm baseline (~32) with periodic sharp spikes up to ~175.
			cyc := math.mod(t, 14.0)
			spike := math.exp(-math.pow(cyc - 7.0, 2.0) / 0.9) * 142.0
			st.scale_hist[i] = f32(32.0 + math.sin(t * 1.3) * 4.5 + spike)
		case:
			// Regime step shifts: 25 -> 130 -> 15.
			cyc := math.mod(t, 18.0)
			base: f64 = 28.0
			if cyc >= 6.0 && cyc < 12.0 {
				base = 128.0
			} else if cyc >= 12.0 {
				base = 16.0
			}
			st.scale_hist[i] = f32(base + math.sin(t * 1.5) * 6.0)
		}
	}
}

state_init :: proc(st: ^State) {
	if st.inited { return }
	st.inited = true
	st.radar_axes = 6
	st.smooth_curves = true
	st.show_grid = true
	st.show_legend = true
	st.check_alerts = true
	st.live_stream = false
	st.sample_rate = 1.0
	st.collapsible_ok = true
	st.tree_open = {true, true, true, false}
	st.tree_sel = 1
	copy(st.shortcut_buf[:], "Ctrl+K")
	st.shortcut_len = 6
	wdg.table_state_init(&st.table_st)
	wdg.log_view_state_init(&st.log_st)
	sample_telemetry(st)
}

state_destroy :: proc(st: ^State) {
	delete(st.search_st.text)
	wdg.table_state_destroy(&st.table_st)
	wdg.log_view_state_destroy(&st.log_st)
	wdg.toast_queue_destroy(&st.toast_q)
	wdg.palette_state_destroy(&st.palette_st)
}

pick_theme :: proc(idx: i32) -> wdg.Theme {
	switch idx {
	case 0: return wdg.theme_catppuccin_mocha()
	case 1: return wdg.theme_catppuccin_latte()
	case 2: return wdg.theme_one_dark()
	case 3: return wdg.theme_one_light()
	case 4: return wdg.theme_gruvbox_dark()
	case 5: return wdg.theme_gruvbox_light()
	case 6: return wdg.theme_ayu_dark()
	}
	return wdg.theme_catppuccin_mocha()
}

pod_row_id :: proc(i: i32, user: rawptr) -> u64 {
	return u64(i) + 1
}

Search_Slot_Ctx :: struct {
	st:         ^wdg.Text_Input_State,
	clear_key:  u64,
	icon_color: ui.Packed_Color,
	hover_bg:   ui.Packed_Color,
	font_size:  ui.Px,
}

draw_search_icon :: proc(ctx: ^ui.Context, user: rawptr) {
	sc := cast(^Search_Slot_Ctx)user
	sz := ui.dp(ctx, 14)
	ui.custom_draw_val(ctx, ui.Options{
		width = ui.fixed(sz),
		height = ui.fixed(sz),
		hit = .Ignore,
	}, proc(dl: ^ui.Draw_List, rect: ui.Rect, u: rawptr) {
		col := ui.linear((^ui.Packed_Color)(u)^)
		w := f32(rect.w)
		h := f32(rect.h)
		r := min(w, h) * 0.30
		cx := w * 0.42
		cy := h * 0.42
		ui.dl_circle_stroke(dl, {ui.Px(cx), ui.Px(cy)}, ui.Px(r), col, 1.4)
		d := r * math.SQRT_TWO * 0.5
		ui.dl_line(dl, {ui.Px(cx + d), ui.Px(cy + d)}, {ui.Px(w * 0.88), ui.Px(h * 0.88)}, col, 1.5)
	}, sc.icon_color)
}

draw_search_clear :: proc(ctx: ^ui.Context, user: rawptr) {
	sc := cast(^Search_Slot_Ctx)user
	if len(sc.st.text) == 0 { return }
	sig := ui.signal(ctx, sc.clear_key)
	if sig.hovering { ui.cursor_request(ctx, .Hand) }
	if sig.left_clicked {
		clear(&sc.st.text)
		sc.st.anchor = 0
		sc.st.head = 0
		sc.st.scroll_x = 0
	}
	csz := ui.dp(ctx, 18)
	ui.row(ctx, ui.Options{
		key = sc.clear_key,
		width = ui.fixed(csz),
		height = ui.fixed(csz),
		bg = sig.hovering ? sc.hover_bg : 0,
		radius = csz * 0.5,
		justify = .Center,
		cross = .Center,
		clickable = true,
		sem = ui.Sem_Opts{role = .Button, label = "Clear filter"},
	})
	ui.label(ctx, "×", ui.Options{
		font_size = sc.font_size,
		text_color = sc.icon_color,
		wrap = .None,
		no_select = true,
		hit = .Ignore,
	})
	ui.end(ctx)
}

build :: proc(ctx: ^ui.Context, raw: rawptr) {
	st := cast(^State)raw
	state_init(st)
	ui.set_motion_scale(ctx, st.reduced_motion ? 0.0 : 1.0)

	// Only wake and advance when live_stream is explicitly enabled (smooth
	// continuous phase integration every frame, zero 80ms step choppiness).
	if st.live_stream {
		dt := f64(ctx.dt_ms) * 0.001
		if dt > 0 {
			st.phase += dt * 1.4 * f64(max(st.sample_rate, 0.2))
			sample_telemetry(st)
		}
		ui.wake_next_frame(ctx)
	}

	theme := pick_theme(st.theme_idx)
	_ = wdg.theme_scope(ctx, &theme)
	c := theme.colors

	root := ui.key_from(0, "telemetry_root")
	pal_key := ui.key_from(root, "palette")

	if ui.inert_scope(ctx, st.palette_open) {
		if ui.chord(ctx, ui.Chord_Spec{base = 'k', mods = ui.Mods_Ctrl}) {
			wdg.palette_state_destroy(&st.palette_st)
			st.palette_st = {}
			st.palette_open = true
		}

		if ui.column_scope(ctx, ui.Options{
			key = root,
			width = ui.fill(),
			height = ui.fill(),
			bg = c.background,
			clip = .Bound,
			font = theme.fonts.body,
			font_size = ui.dp(ctx, theme.text.body),
			text_color = c.on_surface,
		}) {
			// --- Top Toolbar ---
			wdg.toolbar_begin(ctx, ui.key_from(root, "toolbar"))
			ui.label(ctx, "Telemetry", ui.Options{
				font_size = ui.dp(ctx, theme.text.title),
				text_color = c.on_surface,
				wrap = .None,
				no_select = true,
			})
			wdg.badge(ctx, st.live_stream ? "LIVE" : "SNAPSHOT", st.live_stream ? .Ok : .Info)
			ui.box(ctx, ui.Options{width = ui.grow(1), height = ui.fixed(1), hit = .Ignore})
			if wdg.button(ctx, ui.key_from(root, "toast_btn"), "Notify", .Secondary) {
				wdg.toast_push(&st.toast_q, ctx.now_ms, "Snapshot saved", "Captured 64 telemetry frames", .Ok, 3500)
			}
			if wdg.button(ctx, ui.key_from(root, "cmd_btn"), "Commands", .Primary) {
				wdg.palette_state_destroy(&st.palette_st)
				st.palette_st = {}
				st.palette_open = true
			}
			wdg.toolbar_end(ctx)

			// --- Main 3-column Body ---
			if ui.row_scope(ctx, ui.Options{width = ui.fill(1), height = ui.fill(1)}) {
				// Left Sidebar
				if ui.column_scope(ctx, ui.Options{
					width = ui.fixed(ui.dp(ctx, 210)),
					height = ui.fill(1),
					bg = c.surface,
					pad = ui.dp_inset(ctx, 10, 10, 10, 10),
					gap = ui.dp(ctx, 8),
				}) {
					// Single-bordered text_input with leading icon & trailing clear slot.
					sctx := Search_Slot_Ctx{
						st = &st.search_st,
						clear_key = ui.key_from(root, "nav_search_clear"),
						icon_color = c.on_surface_faint,
						hover_bg = c.surface_hover,
						font_size = ui.dp(ctx, theme.text.field),
					}
					sopts := wdg.text_input_default()
					sopts.placeholder = "Filter views…"
					sopts.leading = draw_search_icon
					sopts.leading_user = &sctx
					sopts.trailing = draw_search_clear
					sopts.trailing_user = &sctx
					_ = wdg.text_input(ctx, ui.key_from(root, "nav_search"), ui.Options{
						width = ui.fill(1),
						height = ui.fixed(ui.dp(ctx, 30)),
					}, sopts, &st.search_st)

					counts := [5]string{"12", "3", "64", "200", "9"}
					for name, i in NAV_ITEMS {
						rk := ui.key_from_i(root, "nav", u64(i))
						sig := wdg.list_row_begin(ctx, rk, st.nav_idx == i32(i), false, {}, name)
						if sig.left_clicked { st.nav_idx = i32(i) }
						ui.label(ctx, name, ui.Options{
							font_size = ui.dp(ctx, theme.text.body),
							text_color = st.nav_idx == i32(i) ? c.on_surface : c.on_surface_dim,
							wrap = .None,
							width = ui.fill(1),
							no_select = true,
							hit = .Ignore,
						})
						wdg.badge(ctx, counts[i], st.nav_idx == i32(i) ? .Accent : .Neutral)
						wdg.list_row_end(ctx)
					}
					ui.box(ctx, ui.Options{width = ui.fixed(1), height = ui.grow(1), hit = .Ignore})
					wdg.divider(ctx)
					wdg.progress(ctx, ui.key_from(root, "uptime_bar"), 0.84)
					ui.label(ctx, "Batch efficiency 84%", ui.Options{
						font_size = ui.dp(ctx, theme.text.caption),
						text_color = c.on_surface_dim,
						wrap = .None,
					})
				}
				wdg.divider(ctx, true)

				// Center Content Area
				if ui.column_scope(ctx, ui.Options{
					width = ui.fill(1),
					height = ui.fill(1),
					pad = ui.dp_inset(ctx, 14, 12, 14, 12),
					gap = ui.dp(ctx, 12),
					clip = .Local,
				}) {
					switch st.nav_idx {
					case 0:
						build_overview(ctx, root, st, &theme)
					case 1:
						build_scale_lab(ctx, root, st, &theme)
					case 2:
						build_table_view(ctx, root, st, &theme)
					case 3:
						build_logs_view(ctx, root, st, &theme)
					case 4:
						build_tree_view(ctx, root, st, &theme)
					}
				}
				wdg.divider(ctx, true)

				// Right Control Panel
				if ui.column_scope(ctx, ui.Options{
					width = ui.fixed(ui.dp(ctx, 240)),
					height = ui.fill(1),
					bg = c.surface,
					pad = ui.dp_inset(ctx, 12, 12, 12, 12),
					gap = ui.dp(ctx, 10),
				}) {
					ui.label(ctx, "Controls", ui.Options{
						font_size = ui.dp(ctx, theme.text.body),
						text_color = c.on_surface,
						wrap = .None,
					})
					_ = wdg.toggle(ctx, ui.key_from(root, "tog_live"), "Live stream", &st.live_stream)
					_ = wdg.toggle(ctx, ui.key_from(root, "tog_smooth"), "Smooth curves", &st.smooth_curves)
					_ = wdg.toggle(ctx, ui.key_from(root, "tog_grid"), "Show grid", &st.show_grid)
					_ = wdg.toggle(ctx, ui.key_from(root, "tog_stack"), "Stack bars", &st.stacked_bars)
					_ = wdg.checkbox(ctx, ui.key_from(root, "chk_alerts"), "Threshold alerts", &st.check_alerts)
					_ = wdg.checkbox(ctx, ui.key_from(root, "chk_reduced"), "Reduced motion", &st.reduced_motion)

					wdg.divider(ctx)
					ui.label(ctx, "Radar axes", ui.Options{
						font_size = ui.dp(ctx, theme.text.caption),
						text_color = c.on_surface_dim,
						wrap = .None,
					})
					_ = wdg.slider(ctx, ui.key_from(root, "sld_axes"), &st.radar_axes, wdg.Slider_Opts{
						min = 3, max = 8, step = 1, show_value = true,
					})
					ui.label(ctx, "Stream speed", ui.Options{
						font_size = ui.dp(ctx, theme.text.caption),
						text_color = c.on_surface_dim,
						wrap = .None,
					})
					_ = wdg.slider(ctx, ui.key_from(root, "sld_rate"), &st.sample_rate, wdg.Slider_Opts{
						min = 0.25, max = 3.0, step = 0.25, show_value = true, value_suffix = "x",
					})

					wdg.divider(ctx)
					if wdg.collapsible_begin(ctx, ui.key_from(root, "col_theme"), "Theme preset", &st.collapsible_ok) {
						wdg.radio_group_begin(ctx, ui.key_from(root, "rad_theme"), &st.theme_idx, i32(len(THEME_NAMES)))
						for tname, ti in THEME_NAMES {
							if wdg.radio(ctx, ui.key_from_i(root, "th", u64(ti)), tname, st.theme_idx == i32(ti)) {
								st.theme_idx = i32(ti)
							}
						}
						wdg.radio_group_end(ctx)
						wdg.collapsible_end(ctx)
					}
				}
			}

			// --- Bottom Status Bar ---
			wdg.status_bar_begin(ctx, ui.key_from(root, "status"))
			wdg.kbd(ctx, string(st.shortcut_buf[:st.shortcut_len]))
			ui.label(ctx, "Palette", ui.Options{
				font_size = ui.dp(ctx, theme.text.caption),
				text_color = c.on_surface_dim,
				wrap = .None,
			})
			wdg.divider(ctx, true)
			wdg.kbd(ctx, "Tab")
			ui.label(ctx, "Focus", ui.Options{
				font_size = ui.dp(ctx, theme.text.caption),
				text_color = c.on_surface_dim,
				wrap = .None,
			})
			ui.box(ctx, ui.Options{width = ui.grow(1), height = ui.fixed(1), hit = .Ignore})
			fps_buf: [32]u8
			ui.label(ctx, fmt.bprintf(fps_buf[:], "%.1f FPS", st.fps_hist[len(st.fps_hist) - 1]), ui.Options{
				font = theme.fonts.mono,
				font_size = ui.dp(ctx, theme.text.caption),
				text_color = c.ok,
				wrap = .None,
			})
			wdg.status_bar_end(ctx)

			_ = wdg.toasts(ctx, ui.key_from(root, "toasts"), &st.toast_q, root)
		}
	}

	if st.palette_open {
		entries := [3]wdg.Palette_Entry{
			{title = "Toggle live stream", hint = "Space", has_toggle = true, on = st.live_stream},
			{title = "Open command palette", hint = string(st.shortcut_buf[:st.shortcut_len]), rebindable = true},
			{title = "Cycle theme preset", hint = ""},
		}
		out := wdg.palette(ctx, pal_key, entries[:], {}, &st.palette_st)
		switch out.kind {
		case .Open, .Submitted:
		case .Dismissed:
			st.palette_open = false
		case .Chosen:
			st.palette_open = false
			if out.index == 0 { st.live_stream = !st.live_stream }
			if out.index == 2 { st.theme_idx = (st.theme_idx + 1) % i32(len(THEME_NAMES)) }
		case .Rebind:
			if out.cleared {
				st.shortcut_len = 0
			} else {
				s := wdg.format_chord(st.shortcut_buf[:], out.chord)
				st.shortcut_len = len(s)
			}
			st.palette_open = false
		}
	}
}

build_overview :: proc(ctx: ^ui.Context, root: u64, st: ^State, theme: ^wdg.Theme) {
	c := theme.colors
	last_f := len(st.fps_hist) - 1
	last_m := len(st.mem_hist) - 1
	// Top KPI Row with sparklines.
	if ui.row_scope(ctx, ui.Options{width = ui.fill(1), height = ui.fixed(ui.dp(ctx, 88)), gap = ui.dp(ctx, 10)}) {
		b0, b1, b2, b3: [16]u8
		kpi_card(ctx, ui.key_from(root, "kpi_fps"), "Frame Rate", fmt.bprintf(b0[:], "%.1f", st.fps_hist[last_f]), "FPS", st.fps_hist[:], c.chart_palette[0], theme)
		kpi_card(ctx, ui.key_from(root, "kpi_gpu"), "GPU Util", fmt.bprintf(b1[:], "%.0f", st.gpu_hist[last_f]), "%", st.gpu_hist[:], c.chart_palette[1], theme)
		kpi_card(ctx, ui.key_from(root, "kpi_cpu"), "CPU Util", fmt.bprintf(b2[:], "%.0f", st.cpu_hist[last_f]), "%", st.cpu_hist[:], c.chart_palette[2], theme)
		kpi_card(ctx, ui.key_from(root, "kpi_mem"), "Memory", fmt.bprintf(b3[:], "%.0f", st.mem_hist[last_m]), "%", st.mem_hist[:], c.chart_palette[4], theme)
	}

	// Main Line Plot
	if ui.row_scope(ctx, ui.Options{width = ui.fill(1), height = ui.fill(1)}) {
		refs := [1]wdg.Ref_Line{
			{value = 60, label = "60 FPS target", color = c.warn, dashed = true},
		}
		series := [2]wdg.Line_Series{
			{label = "FPS", ys = st.fps_hist[:], color = c.chart_palette[0], fill_area = true, smooth = st.smooth_curves},
			{label = "GPU %", ys = st.gpu_hist[:], color = c.chart_palette[1], fill_area = true, smooth = st.smooth_curves},
		}
		wdg.line_plot(ctx, ui.key_from(root, "line_main"), series[:], wdg.Line_Plot_Opts{
			title = "Frame Time & GPU Load (Fixed 0–100)",
			y_min = 0,
			y_max = 100,
			auto_y = false,
			show_grid = st.show_grid,
			show_legend = st.show_legend,
			show_crosshair = true,
			ref_lines = refs[:],
		})
	}

	// Bottom 2x2 Chart Grid (spacious so bar labels and gauges never crowd).
	if ui.row_scope(ctx, ui.Options{width = ui.fill(1), height = ui.fixed(ui.dp(ctx, 180)), gap = ui.dp(ctx, 10)}) {
		cats := [4]string{"Shadow", "Opaque", "UI", "Post"}
		@(static) gpu_vals := [4]f32{2.4, 5.1, 1.3, 1.8}
		@(static) cpu_vals := [4]f32{0.9, 2.2, 0.7, 0.4}
		bars := [2]wdg.Bar_Series{
			{label = "GPU", values = gpu_vals[:], color = c.chart_palette[0]},
			{label = "CPU", values = cpu_vals[:], color = c.chart_palette[2]},
		}
		wdg.bar_chart(ctx, ui.key_from(root, "bar_main"), cats[:], bars[:], st.stacked_bars ? .Stacked : .Grouped, false, {}, "Pass Budget (ms)", st.show_legend)

		arcs := [2]wdg.Ring_Arc{
			{fraction = 0.94, color = c.chart_palette[1]},
			{fraction = 0.76, color = c.chart_palette[0]},
		}
		wdg.ring_gauge(ctx, ui.key_from(root, "ring_main"), arcs[:], "94%", "Batched")
	}

	if ui.row_scope(ctx, ui.Options{width = ui.fill(1), height = ui.fixed(ui.dp(ctx, 180)), gap = ui.dp(ctx, 10)}) {
		slices := [4]wdg.Donut_Slice{
			{label = "Mesh", value = 44, color = c.chart_palette[0]},
			{label = "Tex", value = 28, color = c.chart_palette[4]},
			{label = "UI", value = 16, color = c.chart_palette[5]},
			{label = "Buf", value = 12, color = c.chart_palette[2]},
		}
		wdg.donut_chart(ctx, ui.key_from(root, "donut_main"), slices[:], 0.62, 0, st.show_legend, {}, "VRAM Share")

		n_axes := clamp(int(math.round(st.radar_axes)), 3, 8)
		@(static) rv1 := [8]f32{0.82, 0.68, 0.90, 0.55, 0.72, 0.85, 0.64, 0.77}
		@(static) rv2 := [8]f32{0.58, 0.79, 0.62, 0.84, 0.49, 0.61, 0.75, 0.52}
		rser := [2]wdg.Radar_Series{
			{label = "Now", values = rv1[:n_axes], color = c.chart_palette[0]},
			{label = "Base", values = rv2[:n_axes], color = c.chart_palette[3]},
		}
		wdg.radar_chart(ctx, ui.key_from(root, "radar_main"), RADAR_LABELS[:n_axes], rser[:], 4, {}, "Balance", st.show_legend)
	}
}

kpi_card :: proc(ctx: ^ui.Context, key: u64, title, val, unit: string, data: []f32, col: ui.Packed_Color, theme: ^wdg.Theme) {
	c := theme.colors
	ui.column(ctx, ui.Options{
		key = key,
		width = ui.fill(1),
		height = ui.fill(1),
		bg = c.surface,
		border = c.border,
		border_w = ui.dp(ctx, theme.shapes.border_w),
		radius = ui.dp(ctx, theme.shapes.radius_l),
		pad = ui.dp_inset(ctx, 12, 8, 12, 8),
		gap = ui.dp(ctx, 4),
	})
	ui.row(ctx, ui.Options{width = ui.fill(1), height = ui.fit(), cross = .Center, gap = ui.dp(ctx, 6)})
	ui.label(ctx, title, ui.Options{font_size = ui.dp(ctx, theme.text.caption), text_color = c.on_surface_dim, wrap = .None, width = ui.grow(1)})
	ui.label(ctx, val, ui.Options{font = theme.fonts.mono, font_size = ui.dp(ctx, theme.text.title), text_color = c.on_surface, wrap = .None})
	ui.label(ctx, unit, ui.Options{font_size = ui.dp(ctx, theme.text.caption), text_color = c.on_surface_faint, wrap = .None})
	ui.end(ctx)
	wdg.sparkline(ctx, ui.key_from(key, "sp"), data, wdg.Sparkline_Opts{color = col, fill_alpha = 0.28, stroke_w = 1.6, smooth = true, auto_range = true})
	ui.end(ctx)
}

build_scale_lab :: proc(ctx: ^ui.Context, root: u64, st: ^State, theme: ^wdg.Theme) {
	c := theme.colors
	if ui.row_scope(ctx, ui.Options{width = ui.fill(1), height = ui.fit(), gap = ui.dp(ctx, 8), cross = .Center}) {
		scenarios := [3]wdg.Tab_Item{
			{label = "Boundary Hover (64–72)"},
			{label = "Spike & Decay (32→175)"},
			{label = "Step Shift (28→128→16)"},
		}
		if wdg.tabs(ctx, ui.key_from(root, "scale_tabs"), scenarios[:], &st.scale_scenario, .Segmented) {
			sample_telemetry(st)
		}
		ui.box(ctx, ui.Options{width = ui.grow(1), height = ui.fixed(1), hit = .Ignore})
		if !st.live_stream {
			if wdg.button(ctx, ui.key_from(root, "start_live_btn"), "Start Live Stream", .Primary) {
				st.live_stream = true
			}
		}
	}

	series := [1]wdg.Line_Series{
		{label = "Latency (ms)", ys = st.scale_hist[:], color = c.chart_palette[0], fill_area = true, smooth = st.smooth_curves},
	}
	series_raw := [1]wdg.Line_Series{
		{label = "Latency (ms)", ys = st.scale_hist[:], color = c.chart_palette[3], fill_area = true, smooth = st.smooth_curves},
	}

	if ui.row_scope(ctx, ui.Options{width = ui.fill(1), height = ui.fill(1)}) {
		wdg.line_plot(ctx, ui.key_from(root, "lab_smooth"), series[:], wdg.Line_Plot_Opts{
			title = "Animated Y Bounds + Hysteresis (smooth_y = true)",
			auto_y = true,
			smooth_y = true,
			show_grid = st.show_grid,
			show_legend = st.show_legend,
			show_crosshair = true,
		})
	}
	if ui.row_scope(ctx, ui.Options{width = ui.fill(1), height = ui.fill(1)}) {
		wdg.line_plot(ctx, ui.key_from(root, "lab_raw"), series_raw[:], wdg.Line_Plot_Opts{
			title = "Raw Instant Auto-Y (smooth_y = false — snaps at boundaries)",
			auto_y = true,
			smooth_y = false,
			show_grid = st.show_grid,
			show_legend = st.show_legend,
			show_crosshair = true,
		})
	}
}

build_table_view :: proc(ctx: ^ui.Context, root: u64, st: ^State, theme: ^wdg.Theme) {
	cols := [4]wdg.Table_Column{
		{title = "Node", width = 180, min_w = 90, sortable = true, resizable = true},
		{title = "Status", width = 120, min_w = 80, sortable = true, resizable = true},
		{title = "CPU", width = 100, min_w = 60, sortable = true, resizable = true, align = .End},
		{title = "Memory", width = 120, min_w = 60, sortable = true, align = .End},
	}
	first, last, _, _ := wdg.table_begin(ctx, ui.key_from(root, "tbl"), &st.table_st, cols[:], 64, pod_row_id, 1)
	for i := first; i < last; i += 1 {
		_ = wdg.table_row_begin(ctx, &st.table_st, i, pod_row_id(i, nil))
		wdg.table_cell_begin(ctx, &st.table_st, 0)
		nbuf: [32]u8
		ui.label(ctx, fmt.bprintf(nbuf[:], "worker-%02d", i + 1), ui.Options{wrap = .None, hit = .Ignore})
		wdg.table_cell_end(ctx)
		wdg.table_cell_begin(ctx, &st.table_st, 1)
		wdg.badge(ctx, (i % 7 == 0) ? "Degraded" : "Running", (i % 7 == 0) ? .Warn : .Ok)
		wdg.table_cell_end(ctx)
		wdg.table_cell_begin(ctx, &st.table_st, 2)
		cbuf: [16]u8
		ui.label(ctx, fmt.bprintf(cbuf[:], "%d%%", 12 + (i * 13) % 78), ui.Options{wrap = .None, hit = .Ignore})
		wdg.table_cell_end(ctx)
		wdg.table_cell_begin(ctx, &st.table_st, 3)
		mbuf: [24]u8
		ui.label(ctx, fmt.bprintf(mbuf[:], "%.1f GiB", 1.2 + f32((i * 7) % 12) * 0.4), ui.Options{wrap = .None, hit = .Ignore})
		wdg.table_cell_end(ctx)
		wdg.table_row_end(ctx)
	}
	wdg.table_end(ctx, &st.table_st)
}

build_logs_view :: proc(ctx: ^ui.Context, root: u64, st: ^State, theme: ^wdg.Theme) {
	c := theme.colors
	al := ui.frame_allocator(ctx)
	lines := make([]wdg.Log_Line, 200, al)
	for i in 0..<200 {
		buf := make([]u8, 96, al)
		sec := i % 60
		min := (i / 60) % 60
		if i % 11 == 0 {
			lines[i] = wdg.Log_Line{
				text = fmt.bprintf(buf, "22:%02d:%02d WARN frame=%04d dur=21.4ms msg=\"frame budget exceeded\"", min, sec, i),
				level_color = c.warn,
			}
		} else if i % 29 == 0 {
			lines[i] = wdg.Log_Line{
				text = fmt.bprintf(buf, "22:%02d:%02d ERR  frame=%04d retry=3 msg=\"transient swapchain acquire\"", min, sec, i),
				level_color = c.error,
			}
		} else {
			lines[i] = wdg.Log_Line{
				text = fmt.bprintf(buf, "22:%02d:%02d INFO frame=%04d present=16.2ms batches=14 status=\"ok\"", min, sec, i),
			}
		}
	}
	_ = wdg.log_view(ctx, ui.key_from(root, "logs"), &st.log_st, lines)
}

// Example custom tree leading element: animated rotating chevron driven by
// `open_k` (0 = closed, 1 = open). Lives in the example, not in widgets.
draw_tree_chevron :: proc(ctx: ^ui.Context, open_k: f32, _: bool, _: bool, user: rawptr) {
	col := (^ui.Packed_Color)(user)^
	Draw_Chev :: struct {
		angle: f32,
		color: ui.Packed_Color,
	}
	dc := Draw_Chev{angle = open_k * (math.PI * 0.5), color = col}
	draw_fn := proc(dl: ^ui.Draw_List, rect: ui.Rect, u: rawptr) {
		d := (^Draw_Chev)(u)
		cx := f32(rect.w) * 0.5
		cy := f32(rect.h) * 0.5
		r := min(cx, cy) * 0.48
		cs := math.cos(d.angle)
		sn := math.sin(d.angle)
		rot :: proc(x, y, cx, cy, cs, sn: f32) -> ui.Vec2 {
			return {ui.Px(cx + x * cs - y * sn), ui.Px(cy + x * sn + y * cs)}
		}
		pts := [3]ui.Vec2{
			rot(-r * 0.45, -r * 0.85, cx, cy, cs, sn),
			rot(r * 0.55, 0, cx, cy, cs, sn),
			rot(-r * 0.45, r * 0.85, cx, cy, cs, sn),
		}
		ui.dl_polyline(dl, pts[:], ui.linear(d.color), 1.5, .Round, .Round, false)
	}
	sz := ui.dp(ctx, 16)
	ui.custom_draw_val(ctx, ui.Options{
		width = ui.fixed(sz),
		height = ui.fixed(sz),
		hit = .Ignore,
	}, draw_fn, dc)
}

build_tree_view :: proc(ctx: ^ui.Context, root: u64, st: ^State, theme: ^wdg.Theme) {
	c := theme.colors
	chev_col := c.on_surface_dim
	sopts := ui.Scroll_Opts{
		key = ui.key_from(root, "tree_scroll"),
		width = ui.fill(1),
		height = ui.fill(1),
		bg = c.surface,
		radius = ui.dp(ctx, theme.shapes.radius_m),
		axes = {.Y},
	}
	panel := ui.scroll_begin(ctx, sopts, &st.tree_scroll)
	ui.column(ctx, ui.Options{
		width = ui.fill(1),
		height = ui.fit(),
		pad = ui.dp_inset(ctx, 6, 6, 6, 6),
		gap = ui.dp(ctx, 2),
	})
	if show, clicked := wdg.tree_branch_begin(ctx, ui.key_from(root, "tr_root"), "cluster-prod", 0, &st.tree_open[0], st.tree_sel == 1, "9", draw_tree_chevron, &chev_col); show {
		if clicked { st.tree_sel = 1 }
		if show2, c2 := wdg.tree_branch_begin(ctx, ui.key_from(root, "tr_render"), "render-nodes", 1, &st.tree_open[1], st.tree_sel == 2, "3", draw_tree_chevron, &chev_col); show2 {
			if c2 { st.tree_sel = 2 }
			if wdg.tree_leaf(ctx, ui.key_from(root, "tr_r1"), "vulkan-01", 2, st.tree_sel == 10, "60 FPS") { st.tree_sel = 10 }
			if wdg.tree_leaf(ctx, ui.key_from(root, "tr_r2"), "vulkan-02", 2, st.tree_sel == 11, "60 FPS") { st.tree_sel = 11 }
			if wdg.tree_leaf(ctx, ui.key_from(root, "tr_r3"), "software-01", 2, st.tree_sel == 12, "48 FPS") { st.tree_sel = 12 }
			wdg.tree_branch_end(ctx)
		}
		if show3, c3 := wdg.tree_branch_begin(ctx, ui.key_from(root, "tr_ingest"), "ingest-workers", 1, &st.tree_open[2], st.tree_sel == 3, "4", draw_tree_chevron, &chev_col); show3 {
			if c3 { st.tree_sel = 3 }
			if wdg.tree_leaf(ctx, ui.key_from(root, "tr_i1"), "ingest-01", 2, st.tree_sel == 20, "Running") { st.tree_sel = 20 }
			if wdg.tree_leaf(ctx, ui.key_from(root, "tr_i2"), "ingest-02", 2, st.tree_sel == 21, "Running") { st.tree_sel = 21 }
			if show4, c4 := wdg.tree_branch_begin(ctx, ui.key_from(root, "tr_buf"), "ring-buffers", 2, &st.tree_open[3], st.tree_sel == 4, "2", draw_tree_chevron, &chev_col); show4 {
				if c4 { st.tree_sel = 4 }
				if wdg.tree_leaf(ctx, ui.key_from(root, "tr_b1"), "metrics-ring", 3, st.tree_sel == 30, "64 KB") { st.tree_sel = 30 }
				if wdg.tree_leaf(ctx, ui.key_from(root, "tr_b2"), "trace-ring", 3, st.tree_sel == 31, "256 KB") { st.tree_sel = 31 }
				wdg.tree_branch_end(ctx)
			}
			wdg.tree_branch_end(ctx)
		}
		wdg.tree_branch_end(ctx)
	}
	ui.end(ctx)
	ui.scrollbar_thumb(ctx, sopts, &st.tree_scroll, true)
	ui.scroll_end(ctx, sopts, &st.tree_scroll, panel)
}

main :: proc() {
	font_path := ""
	if env := os.get_env_alloc("CHIIB_FONT", context.allocator); env != "" {
		font_path = env
	}
	pref, ok_pref := sh.backend_from_args(os.args)
	if !ok_pref {
		fmt.eprintln("telemetry: invalid --backend (expected auto|vulkan|software)")
		os.exit(1)
	}
	s: sh.Shell
	if err := sh.shell_init_with_config(&s, context.allocator, font_path, sh.Shell_Config{backend = pref}); err != .None {
		fmt.eprintf("telemetry: shell init failed (%v)\n", err)
		os.exit(1)
	}
	defer sh.shell_deinit(&s)
	if err := sh.open_window(&s, "chiib telemetry", "chiib-telemetry", 1280, 820); err != .None {
		fmt.eprintf("telemetry: window failed (%v)\n", err)
		os.exit(1)
	}
	st: State
	defer state_destroy(&st)
	if err := sh.run(&s, build, &st); err != .None {
		fmt.eprintf("telemetry: run failed (%v)\n", err)
		os.exit(1)
	}
}
