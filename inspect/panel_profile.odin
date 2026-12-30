package inspect

// Profiling flame graph, pass timings, live frame preview, input monitor,
// and capture timeline scrubber.

import "core:fmt"
import "core:mem"
import "core:path/filepath"
import "core:strings"
import ui "chiib:ui"
import r "chiib:render"
import t "chiib:text"
import wdg "chiib:widgets"

// --- Pass breakdown bar (Profile tab) ---------------------------------------

@(private = "file")
Pass_Bar_Draw :: struct {
	vals:   [5]f32, // build, measure, solve, emit, render (ms)
	colors: [5]ui.Packed_Color,
	bg:     ui.Packed_Color,
	border: ui.Packed_Color,
}

@(private = "file")
pass_bar_draw :: proc(dl: ^ui.Draw_List, vp: ui.Rect, user: rawptr) {
	d := cast(^Pass_Bar_Draw)user
	rad := [4]f32{4, 4, 4, 4}
	ui.dl_rect(dl, {0, 0, vp.w, vp.h}, ui.linear(d.bg), rad, ui.linear(d.border), 1)
	tot: f32 = 0
	for v in d.vals { tot += max(v, 0) }
	if tot <= 0 { return }
	x := ui.Px(2)
	inner_w := max(vp.w - 4, 1)
	h := max(vp.h - 4, 1)
	for v, i in d.vals {
		if v <= 0 { continue }
		w := max(inner_w * ui.Px(v / tot), 2)
		if x + w > vp.w - 2 { w = max(vp.w - 2 - x, 1) }
		ui.dl_rect(dl, {x, 2, w, h}, ui.linear(d.colors[i]), {2, 2, 2, 2})
		x += w + 1
		if x >= vp.w - 2 { break }
	}
}

// --- Live vector thumbnail preview (Capture tab) ----------------------------

@(private = "package")
Frame_Preview_Data :: struct {
	has_tex:     bool,
	tex:         ui.Texture_Id,
	tex_w, tex_h: i32,
	cmds:        ^r.CmdList,
	src_w:       f32,
	src_h:       f32,
	has_ptr:     bool,
	ptr:         ui.Vec2,
	ptr_pressed: bool,
	badge_left:  string,
	badge_right: string,
	bg:          ui.Packed_Color,
	border:      ui.Packed_Color,
	accent:      ui.Packed_Color,
	font:        t.Font_Id,
	font_sz:     ui.Px,
	empty_text:  string,
}

@(private = "package")
frame_preview_draw :: proc(dl: ^ui.Draw_List, vp: ui.Rect, user: rawptr) {
	d := cast(^Frame_Preview_Data)user
	rad := [4]f32{6, 6, 6, 6}
	ui.dl_rect(dl, {0, 0, vp.w, vp.h}, ui.linear(d.bg), rad, ui.linear(d.border), 1)

	if (!d.has_tex && (d.cmds == nil || len(d.cmds.cmds) == 0)) || d.src_w <= 0 || d.src_h <= 0 {
		msg := len(d.empty_text) > 0 ? d.empty_text : "No captured frame — interact with the app while recording"
		tw := ui.Px(f32(len(msg)) * f32(d.font_sz) * 0.58)
		ui.dl_text(dl, {max((vp.w - tw) * 0.5, 8), vp.h * 0.5 - 6}, msg, d.font, f32(d.font_sz), ui.linear(ui.pack_srgb8(140, 150, 170, 200)))
		return
	}

	pad := ui.Px(2)
	avail_w := max(f32(vp.w - 2 * pad), 1)
	avail_h := max(f32(vp.h - 2 * pad), 1)
	sc := min(avail_w / d.src_w, avail_h / d.src_h)
	dw := d.src_w * sc
	dh := d.src_h * sc
	ox := f32(pad) + (avail_w - dw) * 0.5
	oy := f32(pad) + (avail_h - dh) * 0.5
	dst_rc := ui.Rect{ui.Px(ox), ui.Px(oy), ui.Px(dw), ui.Px(dh)}

	if d.has_tex && d.tex_w > 0 && d.tex_h > 0 {
		ui.dl_texture(dl, d.tex, dst_rc, {0, 0, ui.Px(d.tex_w), ui.Px(d.tex_h)}, {1, 1, 1, 1}, .Linear)
		ui.dl_rect_stroke(dl, dst_rc, ui.linear(ui.pack_srgb8(70, 82, 104, 150)), 1, {3, 3, 3, 3})
	} else if d.cmds != nil {
		// Headless fallback when no GPU/software backend is attached.
		ui.dl_rect(dl, dst_rc, ui.linear(ui.pack_srgb8(14, 17, 23, 255)), {3, 3, 3, 3}, ui.linear(ui.pack_srgb8(60, 70, 90, 120)), 1)
		limit := min(len(d.cmds.cmds), 320)
		for i in 0 ..< limit {
			c := d.cmds.cmds[i]
			rx := ox + c.rect[0] * sc
			ry := oy + c.rect[1] * sc
			rw := c.rect[2] * sc
			rh := c.rect[3] * sc
			if rw < 0.75 || rh < 0.75 { continue }
			if rx + rw < ox || ry + rh < oy || rx > ox + dw || ry > oy + dh { continue }
			m_rc := ui.Rect{ui.Px(rx), ui.Px(ry), ui.Px(rw), ui.Px(rh)}
			if c.tag == .Rect && c.payload >= 0 && int(c.payload) < len(d.cmds.rects) {
				rp := d.cmds.rects[c.payload]
				if rp.fill.a > 0.02 || rp.border.a > 0.02 {
					mr := clamp(rp.radius_tl * sc, 0, min(rw, rh) * 0.5)
					bw := rp.border_w > 0 ? max(rp.border_w * sc, 0.75) : 0
					ui.dl_rect(dl, m_rc, rp.fill, {mr, mr, mr, mr}, rp.border, bw)
				}
			}
		}
	}

	if d.has_ptr {
		px := ui.Px(ox + f32(d.ptr.x) * sc)
		py := ui.Px(oy + f32(d.ptr.y) * sc)
		pcol := d.ptr_pressed ? ui.linear(ui.pack_srgb8(248, 113, 113, 255)) : ui.linear(ui.pack_srgb8(56, 189, 248, 255))
		ui.dl_circle_stroke(dl, {px, py}, 5, pcol, 1.4)
		ui.dl_circle(dl, {px, py}, 2.2, pcol)
	}

	if len(d.badge_left) > 0 {
		tw := ui.Px(f32(len(d.badge_left)) * f32(d.font_sz) * 0.60 + 12)
		th := d.font_sz + 6
		ui.dl_rect(dl, {8, 8, tw, th}, ui.linear(ui.pack_srgb8(16, 20, 28, 224)), {3, 3, 3, 3}, ui.linear(d.accent), 1)
		ui.dl_text(dl, {14, 10}, d.badge_left, d.font, f32(d.font_sz), ui.linear(ui.pack_srgb8(240, 244, 250, 255)))
	}
	if len(d.badge_right) > 0 {
		tw := ui.Px(f32(len(d.badge_right)) * f32(d.font_sz) * 0.60 + 12)
		th := d.font_sz + 6
		rx := max(vp.w - tw - 8, ui.Px(8))
		ui.dl_rect(dl, {rx, 8, tw, th}, ui.linear(ui.pack_srgb8(16, 20, 28, 224)), {3, 3, 3, 3}, ui.linear(ui.pack_srgb8(90, 100, 120, 180)), 1)
		ui.dl_text(dl, {rx + 6, 10}, d.badge_right, d.font, f32(d.font_sz), ui.linear(ui.pack_srgb8(220, 226, 236, 255)))
	}
}


// profile_panel renders pass timing summary, breakdown bar, span filter,
// depth-fitted interactive flame graph, selected-span card, and clickable
// Top Spans breakdown (zero empty dead space).
profile_panel :: proc(ctrl: ^Controller, ctx: ^ui.Context, key: u64, tr: ^ui.Frame_Tree, timings: ui.Pass_Timings_Us) {
	al := ui.frame_allocator(ctx)
	theme := wdg.current_theme(ctx)
	pal := theme.colors.chart_palette
	mono := theme.fonts.mono != t.FONT_NONE ? theme.fonts.mono : theme.fonts.body

	b_ms := f32(timings.build_us) / 1000.0
	m_ms := f32(timings.measure_us) / 1000.0
	s_ms := f32(timings.solve_us) / 1000.0
	e_ms := f32(timings.emit_us) / 1000.0
	r_ms := f32(timings.render_us + timings.present_us) / 1000.0
	tot_ms := b_ms + m_ms + s_ms + e_ms + r_ms

	pass_color :: proc(p: ui.Profile_Pass, pal: [8]ui.Packed_Color) -> ui.Packed_Color {
		switch p {
		case .Build:   return pal[0]
		case .Measure: return pal[1]
		case .Solve:   return pal[2]
		case .Emit:    return pal[3]
		case .Render:  return pal[4]
		case .Present: return pal[5]
		case .User:    return pal[6]
		}
		return pal[6]
	}

	if ui.column_scope(ctx, ui.Options{width = ui.sizing_fill(1), height = ui.sizing_fill(1), gap = ui.dp(ctx, 6)}) {
		// Summary header.
		if ui.row_scope(ctx, ui.Options{width = ui.sizing_fill(1), height = ui.sizing_fit(), gap = ui.dp(ctx, 6), cross = .Center}) {
			wdg.text(ctx, fmt.aprintf("Frame %.2f ms", tot_ms, allocator = al), .Body)
			ui.box(ctx, ui.Options{width = ui.sizing_fill(1), height = ui.sizing_fixed(1)})
			budget_col := tot_ms > 16.67 ? theme.colors.error : (tot_ms > 8.33 ? theme.colors.warn : theme.colors.ok)
			status_chip(ctx, tot_ms > 16.67 ? "OVER 16.7ms" : "60fps OK", budget_col)
		}

		// Stacked pass breakdown bar.
		pbd := new(Pass_Bar_Draw, al)
		pbd.vals = {b_ms, m_ms, s_ms, e_ms, r_ms}
		pbd.colors = {pal[0], pal[1], pal[2], pal[3], pal[4]}
		pbd.bg = theme.colors.field
		pbd.border = theme.colors.border
		_ = ui.custom_draw(ctx, ui.Options{
			width  = ui.sizing_fill(1),
			height = ui.sizing_fixed(ui.dp(ctx, 10)),
			hit    = .Ignore,
		}, pass_bar_draw, pbd)

		// Clean dot-legend row.
		if ui.row_scope(ctx, ui.Options{width = ui.sizing_fill(1), height = ui.sizing_fit(), gap = ui.dp(ctx, 8), cross = .Center, clip = .Local}) {
			names := [5]string{"Build", "Meas", "Solve", "Emit", "Render"}
			vals := [5]f32{b_ms, m_ms, s_ms, e_ms, r_ms}
			for i in 0 ..< 5 {
				if ui.row_scope(ctx, ui.Options{width = ui.sizing_fit(), height = ui.sizing_fit(), gap = ui.dp(ctx, 3), cross = .Center}) {
					_ = ui.box(ctx, ui.Options{
						width  = ui.sizing_fixed(ui.dp(ctx, 6)),
						height = ui.sizing_fixed(ui.dp(ctx, 6)),
						bg     = pal[i],
						radius = ui.dp(ctx, 3),
					})
					_ = ui.label(ctx, fmt.aprintf("%s %.2f", names[i], vals[i], allocator = al), ui.Options{
						font       = mono,
						font_size  = ui.dp(ctx, 10),
						text_color = theme.colors.on_surface_dim,
						wrap       = .None,
						no_select  = true,
					})
				}
			}
		}

		// Span filter + reset-zoom button.
		is_zoomed := ctrl.flame_state.zoom_span != nil || ctrl.flame_state.custom_zoom
		if ui.row_scope(ctx, ui.Options{width = ui.sizing_fill(1), height = ui.sizing_fit(), gap = ui.dp(ctx, 4), cross = .Center}) {
			f_opts := wdg.text_input_default()
			f_opts.placeholder = "Filter spans… (wheel zoom · drag pan · dbl-click reset)"
			_ = wdg.text_input(ctx, ui.key_from(key, "flt"), ui.Options{
				width  = ui.sizing_fill(1),
				height = ui.sizing_fixed(ui.dp(ctx, 24)),
			}, f_opts, &ctrl.flame_filter)
			if is_zoomed {
				if icon_button(ctx, ui.key_from(key, "rz"), .Reset_Zoom, "Reset flame graph zoom (Esc)", true, theme.colors.accent, false, 24, ctrl) {
					ctrl.flame_state.zoom_span = nil
					ctrl.flame_state.custom_zoom = false
				}
			}
		}

		// Depth-fitted interactive flame graph (no giant empty void below spans!).
		fg_ideal := wdg.flame_graph_ideal_height(ctx, tr, &ctrl.flame_state)
		fg_h := clamp(fg_ideal, ui.dp(ctx, 88), ui.dp(ctx, 260))
		fg_out := wdg.flame_graph(ctx, ui.key_from(key, "fg"), &ctrl.flame_state, tr, &ctrl.selected_span, wdg.Flame_Graph_Opts{
			filter        = string(ctrl.flame_filter.text[:]),
			zoomable      = true,
			hover_tooltip = true,
			height        = fg_h,
		})

		// Compute total frame span duration for percentages.
		frame_tot_us: f64 = 0
		if tr != nil {
			for &sp in tr.profile_spans {
				end_us := f64(sp.start_us) + f64(sp.dur_us)
				if end_us > frame_tot_us { frame_tot_us = end_us }
			}
		}
		if frame_tot_us <= 0 { frame_tot_us = max(f64(tot_ms) * 1000.0, 1.0) }

		// Selected span detail card (selectable).
		if tr != nil && ctrl.selected_span >= 0 && int(ctrl.selected_span) < len(tr.profile_spans) {
			sp := &tr.profile_spans[ctrl.selected_span]
			nm := ui.profile_span_name(tr, sp)
			child_sum: u64 = 0
			for i in 0 ..< len(tr.profile_spans) {
				if tr.profile_spans[i].parent == ctrl.selected_span {
					child_sum += u64(tr.profile_spans[i].dur_us)
				}
			}
			self_us := u64(sp.dur_us) > child_sum ? u32(u64(sp.dur_us) - child_sum) : 0
			pct := (f64(sp.dur_us) / frame_tot_us) * 100.0
			if ui.selection_area_scope(ctx, ui.Options{
				key            = ui.key_from(key, "sp_sel"),
				width          = ui.sizing_fill(1),
				height         = ui.sizing_fit(),
				bg             = theme.colors.surface,
				border         = wdg.with_alpha(theme.colors.accent, 120),
				border_w       = 1,
				radius         = ui.dp(ctx, 5),
				pad            = ui.dp_inset(ctx, 8, 6, 8, 6),
				sel_color      = theme.colors.selection,
				sel_text_color = theme.colors.on_selection,
			}) {
				if ui.column_scope(ctx, ui.Options{width = ui.sizing_fill(1), height = ui.sizing_fit(), gap = ui.dp(ctx, 3)}) {
					if ui.row_scope(ctx, ui.Options{width = ui.sizing_fill(1), height = ui.sizing_fit(), gap = ui.dp(ctx, 6), cross = .Center}) {
						_ = ui.box(ctx, ui.Options{
							width  = ui.sizing_fixed(ui.dp(ctx, 7)),
							height = ui.sizing_fixed(ui.dp(ctx, 7)),
							bg     = pass_color(sp.pass, pal),
							radius = ui.dp(ctx, 3.5),
						})
						_ = ui.label(ctx, nm, ui.Options{
							key            = ui.key_from(key, "sp_nm"),
							width          = ui.sizing_fill(1),
							font           = mono,
							font_size      = ui.dp(ctx, 11),
							text_color     = theme.colors.on_surface,
							sel_color      = theme.colors.selection,
							sel_text_color = theme.colors.on_selection,
							wrap           = .None,
							ellipsize      = true,
							max_lines      = 1,
						})
						status_chip(ctx, fmt.aprintf("%.1f%%", pct, allocator = al), pass_color(sp.pass, pal))
					}
					prop_row(ctx, "Total / Self", fmt.aprintf("%.3f ms  /  %.3f ms  (%d µs)",
						f64(sp.dur_us) / 1000.0, f64(self_us) / 1000.0, sp.dur_us, allocator = al), ui.key_from(key, "sp_ts"))
					prop_row(ctx, "Window", fmt.aprintf("%.2f → %.2f ms  (pass=%v)",
						f64(sp.start_us) / 1000.0, f64(sp.start_us + sp.dur_us) / 1000.0, sp.pass, allocator = al), ui.key_from(key, "sp_win"))
					if sp.loc.line > 0 && len(sp.loc.file_path) > 0 {
						prop_row(ctx, "Source", fmt.aprintf("%s:%d", filepath.base(sp.loc.file_path), sp.loc.line, allocator = al), ui.key_from(key, "sp_src"))
					}
				}
			}
		}

		// Top Spans breakdown (fills remaining vertical space cleanly; click selects, dbl-click zooms).
		if tr != nil && len(tr.profile_spans) > 0 {
			flt_str := string(ctrl.flame_filter.text[:])
			flt_low := len(flt_str) > 0 ? strings.to_lower(flt_str, al) : ""
			MAX_TOP :: 24
			top_idx: [MAX_TOP]i32
			top_cnt := 0
			for i in 0 ..< len(tr.profile_spans) {
				sp := &tr.profile_spans[i]
				if sp.dur_us == 0 { continue }
				if len(flt_low) > 0 {
					nm_low := strings.to_lower(ui.profile_span_name(tr, sp), al)
					if !strings.contains(nm_low, flt_low) { continue }
				}
				// Insertion sort into top-MAX_TOP by descending dur_us (zero heap alloc).
				pos := top_cnt
				for pos > 0 && tr.profile_spans[top_idx[pos - 1]].dur_us < sp.dur_us {
					if pos < MAX_TOP { top_idx[pos] = top_idx[pos - 1] }
					pos -= 1
				}
				if pos < MAX_TOP {
					top_idx[pos] = i32(i)
					if top_cnt < MAX_TOP { top_cnt += 1 }
				}
			}

			if ui.row_scope(ctx, ui.Options{width = ui.sizing_fill(1), height = ui.sizing_fit(), gap = ui.dp(ctx, 6), cross = .Center}) {
				_ = ui.label(ctx, "TOP SPANS", ui.Options{
					font       = mono,
					font_size  = ui.dp(ctx, 10),
					text_color = theme.colors.on_surface_faint,
					wrap       = .None,
					no_select  = true,
				})
				ui.box(ctx, ui.Options{width = ui.sizing_fill(1), height = ui.sizing_fixed(1)})
				if is_zoomed {
					_ = ui.label(ctx, fmt.aprintf("View %.2f–%.2f ms", fg_out.zoom_lo_us / 1000.0, fg_out.zoom_hi_us / 1000.0, allocator = al), ui.Options{
						font       = mono,
						font_size  = ui.dp(ctx, 10),
						text_color = theme.colors.accent,
						wrap       = .None,
						no_select  = true,
					})
				} else {
					_ = ui.label(ctx, fmt.aprintf("%d spans", len(tr.profile_spans), allocator = al), ui.Options{
						font       = mono,
						font_size  = ui.dp(ctx, 10),
						text_color = theme.colors.on_surface_faint,
						wrap       = .None,
						no_select  = true,
					})
				}
			}

			sopts := ui.Scroll_Opts{
				key    = ui.key_from(key, "top_scr"),
				width  = ui.sizing_fill(1),
				height = ui.sizing_fill(1),
				axes   = {.Y},
			}
			sp_pnl := ui.scroll_begin(ctx, sopts, &ctrl.profile_scroll)
			if ui.column_scope(ctx, ui.Options{width = ui.sizing_fill(1), height = ui.sizing_fit(), gap = ui.dp(ctx, 2)}) {
				for ti in 0 ..< top_cnt {
					idx := top_idx[ti]
					sp := &tr.profile_spans[idx]
					nm := ui.profile_span_name(tr, sp)
					rk := ui.key_from_i(key, "ts", u64(idx))
					rsig := ui.signal(ctx, rk)
					is_sel := ctrl.selected_span == idx
					if rsig.hovering { ui.cursor_request(ctx, .Hand) }
					if rsig.double_clicked {
						ctrl.selected_span = idx
						ctrl.flame_state.zoom_span = idx
						ctrl.flame_state.custom_zoom = false
					} else if rsig.left_clicked {
						ctrl.selected_span = idx
					}
					row_bg := is_sel ? wdg.with_alpha(theme.colors.accent, 34) : (rsig.hovering ? wdg.with_alpha(theme.colors.on_surface, 16) : 0)
					pct := (f64(sp.dur_us) / frame_tot_us) * 100.0
					if ui.row_scope(ctx, ui.Options{
						key       = rk,
						width     = ui.sizing_fill(1),
						height    = ui.sizing_fixed(ui.dp(ctx, 22)),
						pad       = ui.dp_inset(ctx, 6, 0, 6, 0),
						gap       = ui.dp(ctx, 6),
						bg        = row_bg,
						radius    = ui.dp(ctx, 4),
						clickable = true,
						cross     = .Center,
					}) {
						_ = ui.box(ctx, ui.Options{
							width  = ui.sizing_fixed(ui.dp(ctx, 6)),
							height = ui.sizing_fixed(ui.dp(ctx, 6)),
							bg     = pass_color(sp.pass, pal),
							radius = ui.dp(ctx, 3),
							hit    = .Ignore,
						})
						_ = ui.label(ctx, nm, ui.Options{
							width      = ui.sizing_fill(1),
							font       = mono,
							font_size  = ui.dp(ctx, 11),
							text_color = is_sel ? theme.colors.on_surface : theme.colors.on_surface_dim,
							wrap       = .None,
							ellipsize  = true,
							max_lines  = 1,
							no_select  = true,
							hit        = .Ignore,
						})
						dur_lbl := sp.dur_us >= 1000 ? fmt.aprintf("%.2fms", f64(sp.dur_us) / 1000.0, allocator = al) : fmt.aprintf("%dµs", sp.dur_us, allocator = al)
						_ = ui.label(ctx, dur_lbl, ui.Options{
							width      = ui.sizing_fixed(ui.dp(ctx, 54)),
							font       = mono,
							font_size  = ui.dp(ctx, 10),
							text_color = theme.colors.on_surface,
							wrap       = .None,
							no_select  = true,
							hit        = .Ignore,
						})
						_ = ui.label(ctx, fmt.aprintf("%4.1f%%", pct, allocator = al), ui.Options{
							width      = ui.sizing_fixed(ui.dp(ctx, 38)),
							font       = mono,
							font_size  = ui.dp(ctx, 10),
							text_color = theme.colors.on_surface_faint,
							wrap       = .None,
							no_select  = true,
							hit        = .Ignore,
						})
					}
				}
			}
			ui.scrollbar_thumb(ctx, sopts, &ctrl.profile_scroll, true)
			ui.scroll_end(ctx, sopts, &ctrl.profile_scroll, sp_pnl)
		}
	}
}

// input_monitor renders structured cards for wake, pointer, modifiers, focus, and claimant.
input_monitor :: proc(ctx: ^ui.Context, input: Panel_Input, wake: ui.Wake_Reason) {
	al := ui.frame_allocator(ctx)
	theme := wdg.current_theme(ctx)
	IN_KEY :: u64(0x1A59EC75)
	if ui.column_scope(ctx, ui.Options{width = ui.sizing_fill(1), height = ui.sizing_fit(), gap = ui.dp(ctx, 8)}) {
		if ui.row_scope(ctx, ui.Options{width = ui.sizing_fill(1), height = ui.sizing_fit(), gap = ui.dp(ctx, 4), cross = .Center}) {
			status_chip(ctx, "CTRL", theme.colors.accent, (input.mods & ui.Mods_Ctrl) != 0)
			status_chip(ctx, "SHIFT", theme.colors.accent, (input.mods & ui.Mods_Shift) != 0)
			status_chip(ctx, "ALT", theme.colors.accent, (input.mods & ui.Mods_Alt) != 0)
			status_chip(ctx, "SUPER", theme.colors.accent, (input.mods & ui.Mods_Super) != 0)
			ui.box(ctx, ui.Options{width = ui.sizing_fill(1), height = ui.sizing_fixed(1)})
			if input.grab_active { status_chip(ctx, "GRAB", theme.colors.warn) }
			if input.pointer_locked { status_chip(ctx, "LOCKED", theme.colors.error) }
		}

		if ui.selection_area_scope(ctx, ui.Options{
			key            = ui.key_from(IN_KEY, "sel"),
			width          = ui.sizing_fill(1),
			height         = ui.sizing_fit(),
			bg             = theme.colors.surface,
			border         = theme.colors.border,
			border_w       = 1,
			radius         = ui.dp(ctx, 5),
			pad            = ui.dp_inset(ctx, 8, 6, 8, 6),
			sel_color      = theme.colors.selection,
			sel_text_color = theme.colors.on_selection,
		}) {
			if ui.column_scope(ctx, ui.Options{width = ui.sizing_fill(1), height = ui.sizing_fit(), gap = ui.dp(ctx, 5)}) {
				prop_row(ctx, "Wake", fmt.aprintf("%v", wake, allocator = al), ui.key_from(IN_KEY, "wake"))
				prop_row(ctx, "Pointer", fmt.aprintf("(%.1f, %.1f)  cursor=%v", f32(input.mouse.x), f32(input.mouse.y), input.cursor_shape, allocator = al), ui.key_from(IN_KEY, "ptr"))
				prop_row(ctx, "Focus", fmt.aprintf("0x%X  (prev 0x%X)", input.focus_id, input.focus_id_prev, allocator = al), ui.key_from(IN_KEY, "foc"))
				prop_row(ctx, "Claimant", fmt.aprintf("0x%X  seq=%d", input.claimant_key, input.claimant_seq, allocator = al), ui.key_from(IN_KEY, "clm"))
			}
		}
	}
}


@(private = "file")
nearest_thumb_keyframe :: proc(slots: []Capture_Slot_Meta, target: i32, every_ms: i64) -> i32 {
	n := i32(len(slots))
	if n == 0 || target < 0 || target >= n { return -1 }
	step_ms := every_ms > 0 ? every_ms : 5_000
	t_target := slots[target].now_ms
	best_i: i32 = 0
	best_dt := abs(t_target - slots[0].now_ms)
	last_kf_t := slots[0].now_ms
	for i := i32(1); i < n; i += 1 {
		if slots[i].now_ms - last_kf_t < step_ms { continue }
		last_kf_t = slots[i].now_ms
		dt := abs(t_target - slots[i].now_ms)
		if dt < best_dt {
			best_dt = dt
			best_i = i
		}
	}
	return best_i
}

// capture_scrubber renders a responsive, scrollable Capture panel with a true
// rendered-image thumbnail preview (aspect-matched to panel width/height with
// zero wasted side letterboxing), transport/record bar, scrollable timeline,
// and bottom frame telemetry card.
capture_scrubber :: proc(
	ctrl: ^Controller,
	ctx: ^ui.Context,
	key: u64,
	actions: Panel_Actions = {},
	fallback_w: f32 = 0,
	fallback_h: f32 = 0,
	avail_w: ui.Px = 0,
	avail_h: ui.Px = 0,
) {
	al := ui.frame_allocator(ctx)
	n := len(ctrl.capture.slots)
	theme := wdg.current_theme(ctx)

	inner_w := avail_w > 0 ? avail_w : ui.dp(ctx, 420)
	inner_h := avail_h > 0 ? avail_h : ui.dp(ctx, 420)

	// Build timeline samples & tracks.
	samples := make([]Timeline_Sample, n, al)
	b_vals := make([]f32, n, al)
	l_vals := make([]f32, n, al)
	r_vals := make([]f32, n, al)
	// Mark 5s keyframe ticks on the timeline filmstrip.
	kf_step_ms := ctrl.capture.cfg.thumbs.every_ms > 0 ? ctrl.capture.cfg.thumbs.every_ms : 5_000
	last_kf_ms: i64 = n > 0 ? ctrl.capture.slots[0].now_ms : 0
	for sl, i in ctrl.capture.slots {
		evs: bit_set[Timeline_Event; u8]
		if .Has_Press in sl.event_flags { evs |= {.Press} }
		if .Has_Key in sl.event_flags { evs |= {.Key} }
		if .Has_Wheel in sl.event_flags { evs |= {.Wheel} }
		if .Has_Text in sl.event_flags { evs |= {.Text} }
		is_kf := (i == 0) || (sl.now_ms - last_kf_ms >= kf_step_ms)
		if is_kf { last_kf_ms = sl.now_ms }
		samples[i] = Timeline_Sample{
			now_ms        = sl.now_ms,
			frame_dt_ms   = sl.frame_dt_ms,
			events        = evs,
			has_thumbnail = sl.has_thumb || is_kf,
		}
		b_vals[i] = f32(sl.timings.build_us) / 1000.0
		l_vals[i] = f32(sl.timings.measure_us + sl.timings.solve_us + sl.timings.emit_us) / 1000.0
		r_vals[i] = f32(sl.timings.render_us + sl.timings.present_us) / 1000.0
	}
	tracks := [?]Timeline_Track{
		{label = "Build", values = b_vals},
		{label = "Layout/Emit", values = l_vals},
		{label = "Render", values = r_vals},
	}

	// Resolve which slot to inspect (hovered on timeline when not panning, scrubbed, or newest).
	preview_slot := ctrl.scrub_index >= 0 ? ctrl.scrub_index : i32(n - 1)
	is_panning_tl := timeline_is_panning(&ctrl.timeline_state)
	is_hover_preview := !is_panning_tl && ctrl.hover_timeline_slot >= 0 && int(ctrl.hover_timeline_slot) < n
	disp_slot := is_hover_preview ? ctrl.hover_timeline_slot : preview_slot

	preview_cmds: ^r.CmdList = nil
	preview_seq: u64 = 0
	preview_w: f32 = fallback_w > 0 ? fallback_w : 800
	preview_h: f32 = fallback_h > 0 ? fallback_h : 600
	preview_has_ptr := false
	preview_ptr := ui.Vec2{}
	preview_pressed := false
	badge_l := ""
	badge_r := ""

	// Snap thumbnail rasterization to the nearest 5s keyframe so sweeping across
	// hundreds of frames stays 0ms (cached GPU texture) while telemetry shows exact disp_slot.
	thumb_slot := nearest_thumb_keyframe(ctrl.capture.slots[:], disp_slot, kf_step_ms)

	if n > 0 && disp_slot >= 0 && int(disp_slot) < n {
		src_slot := thumb_slot >= 0 ? thumb_slot : disp_slot
		dec_ptr: ^Decoded_Frame = nil
		if actions.capture_preview_slot != nil {
			// Remote capture mirror has metadata only; target renders preview
			// frames through the capture_preview_slot hook.
		} else if src_slot == ctrl.decoded_slot {
			dec_ptr = &ctrl.decoded
		} else {
			if ctrl.hover_decoded_slot != src_slot {
				if capture_decode_slot(&ctrl.capture, int(src_slot), &ctrl.hover_decoded) {
					ctrl.hover_decoded_slot = src_slot
				}
			}
			if ctrl.hover_decoded_slot == src_slot {
				dec_ptr = &ctrl.hover_decoded
			}
		}
		if dec_ptr != nil {
			preview_cmds = &dec_ptr.cmds
			preview_seq = dec_ptr.frame_seq
			if dec_ptr.avail.x > 0 && dec_ptr.avail.y > 0 {
				preview_w = f32(dec_ptr.avail.x)
				preview_h = f32(dec_ptr.avail.y)
			}
			for ev in dec_ptr.events {
				#partial switch ev.kind {
				case .Move, .Press, .Release, .Wheel:
					preview_has_ptr = true
					preview_ptr = ev.pos
					if ev.kind == .Press { preview_pressed = true }
				}
			}
		}
		sl := ctrl.capture.slots[disp_slot]
		tot_ms := f64(sl.timings.build_us + sl.timings.measure_us + sl.timings.solve_us + sl.timings.emit_us + sl.timings.render_us + sl.timings.present_us) / 1000.0
		if src_slot != disp_slot {
			badge_l = fmt.aprintf("#%d / %d (kf #%d)", disp_slot + 1, n, src_slot + 1, allocator = al)
		} else {
			badge_l = is_hover_preview ? fmt.aprintf("HOVER #%d / %d", disp_slot + 1, n, allocator = al) : fmt.aprintf("FRAME #%d / %d", disp_slot + 1, n, allocator = al)
		}
		badge_r = fmt.aprintf("%.2f ms · %v", tot_ms, sl.wake, allocator = al)
	}

	// Rasterize thumbnail at panel-matched resolution (capped at 720px instead of 1920px
	// to avoid 50-200ms CPU software rasterization stalls on the UI thread during scrub/hover).
	tex_id: ui.Texture_Id
	tex_w, tex_h: i32
	has_tex := false
	remote_preview := actions.capture_preview_slot != nil
	if remote_preview {
		if n > 0 && disp_slot >= 0 && int(disp_slot) < n {
			tex_id, tex_w, tex_h, has_tex = actions.capture_preview_slot(actions.user, disp_slot)
		}
	} else if n > 0 && preview_cmds != nil {
		if is_panning_tl && ctrl.thumb_preview.tex_valid {
			tex_id = ui.Texture_Id{idx = ctrl.thumb_preview.tex.idx, gen = ctrl.thumb_preview.tex.gen}
			tex_w = ctrl.thumb_preview.tex_w
			tex_h = ctrl.thumb_preview.tex_h
			has_tex = true
		} else {
			thumb_max_side := clamp(i32(max(f32(inner_w), 320.0) * 1.25), 320, 720)
			tex_id, tex_w, tex_h, has_tex = thumb_preview_ensure(
				&ctrl.thumb_preview, ctrl.shell, preview_cmds, preview_seq, preview_w, preview_h, thumb_max_side,
			)
		}
	}

	aspect := clamp(preview_h / max(preview_w, 1), f32(0.35), f32(1.8))
	// Wide & short (e.g. Bottom dock): 2-column split (thumbnail left, timeline right).
	wide_split := inner_w >= ui.dp(ctx, 640) && inner_h < ui.dp(ctx, 440)

	pd := new(Frame_Preview_Data, al)
	pd.has_tex = has_tex
	pd.tex = tex_id
	pd.tex_w = tex_w
	pd.tex_h = tex_h
	pd.cmds = preview_cmds
	pd.src_w = preview_w
	pd.src_h = preview_h
	pd.has_ptr = preview_has_ptr
	pd.ptr = preview_ptr
	pd.ptr_pressed = preview_pressed
	pd.badge_left = badge_l
	pd.badge_right = badge_r
	pd.bg = theme.colors.field
	pd.border = is_hover_preview ? theme.colors.info : theme.colors.border_raised
	pd.accent = is_hover_preview ? theme.colors.info : theme.colors.accent
	pd.font = theme.fonts.mono != t.FONT_NONE ? theme.fonts.mono : theme.fonts.body
	pd.font_sz = ui.dp(ctx, 10)
	if remote_preview { pd.empty_text = "Loading captured frame preview…" }

	// Helper closure-less section renderer for transport + timeline + telemetry.
	render_controls :: proc(
		ctrl: ^Controller, ctx: ^ui.Context, key: u64, al: mem.Allocator,
		theme: ^wdg.Theme, n: int, disp_slot: i32,
		samples: []Timeline_Sample, tracks: []Timeline_Track, tl_h: ui.Px,
		actions: Panel_Actions,
	) {
		// Record & Transport bar.
		if ui.row_scope(ctx, ui.Options{width = ui.sizing_fill(1), height = ui.sizing_fit(), gap = ui.dp(ctx, 3), cross = .Center}) {
			if icon_button(ctx, ui.key_from(key, "rec"), .Record, ctrl.capture.enabled ? "Recording frames — click to pause" : "Start recording frames", ctrl.capture.enabled, theme.colors.error, false, 24, ctrl) {
				panel_action_capture_enabled(ctrl, !ctrl.capture.enabled, actions)
			}
			v_divider(ctx, 14)
			if icon_button(ctx, ui.key_from(key, "play"), ctrl.playing ? .Freeze : .Play, ctrl.playing ? "Pause replay (Space)" : "Play captured frames (Space)", ctrl.playing, 0, n == 0, 24, ctrl) && n > 0 {
				ctrl.playing = !ctrl.playing
				if ctrl.playing {
					ctrl.frozen = true
					if ctrl.scrub_index < 0 || ctrl.scrub_index >= i32(n - 1) {
						ctrl.scrub_index = 0
					}
					ctrl.last_step_ms = ctx.now_ms
					ctrl.play_accum_ms = 0
				}
			}
			if icon_button(ctx, ui.key_from(key, "pevt"), .Prev_Event, "Previous input event (Shift+←)", false, 0, n == 0, 24, ctrl) && n > 0 {
				cur := ctrl.scrub_index < 0 ? i32(n - 1) : ctrl.scrub_index
				for i := cur - 1; i >= 0; i -= 1 {
					if ctrl.capture.slots[i].event_flags != {} {
						ctrl.scrub_index = i
						ctrl.frozen = true
						ctrl.playing = false
						break
					}
				}
			}
			if icon_button(ctx, ui.key_from(key, "prev"), .Step_Prev, "Previous frame (←)", false, 0, n == 0, 24, ctrl) && n > 0 {
				cur := ctrl.scrub_index < 0 ? i32(n - 1) : ctrl.scrub_index
				ctrl.scrub_index = max(cur - 1, 0)
				ctrl.frozen = true
				ctrl.playing = false
			}
			if icon_button(ctx, ui.key_from(key, "next"), .Step_Next, "Next frame (→)", false, 0, n == 0, 24, ctrl) && n > 0 {
				cur := ctrl.scrub_index < 0 ? i32(n - 1) : ctrl.scrub_index
				ctrl.scrub_index = min(cur + 1, i32(n - 1))
				ctrl.frozen = true
				ctrl.playing = false
			}
			if icon_button(ctx, ui.key_from(key, "nevt"), .Next_Event, "Next input event (Shift+→)", false, 0, n == 0, 24, ctrl) && n > 0 {
				cur := ctrl.scrub_index < 0 ? i32(0) : ctrl.scrub_index
				for i := cur + 1; i < i32(n); i += 1 {
					if ctrl.capture.slots[i].event_flags != {} {
						ctrl.scrub_index = i
						ctrl.frozen = true
						ctrl.playing = false
						break
					}
				}
			}
			spd_key := ui.key_from(key, "spd")
			spd_lbl := "1×"
			if ctrl.play_speed < 0.4 { spd_lbl = "¼×" } else if ctrl.play_speed < 0.8 { spd_lbl = "½×" }
			spd_sig := ui.signal(ctx, spd_key)
			if spd_sig.hovering { controller_tip_hover(ctrl, spd_key, "Cycle playback speed (1× / ½× / ¼×)", .Below) }
			if seg_pill(ctx, spd_key, spd_lbl, ctrl.play_speed < 0.9) {
				if ctrl.play_speed >= 0.9 { ctrl.play_speed = 0.25 } else if ctrl.play_speed < 0.4 { ctrl.play_speed = 0.5 } else { ctrl.play_speed = 1.0 }
			}
			ui.box(ctx, ui.Options{width = ui.sizing_fill(1), height = ui.sizing_fixed(1)})
			if timeline_is_zoomed(&ctrl.timeline_state, n) {
				if icon_button(ctx, ui.key_from(key, "rz"), .Reset_Zoom, "Reset timeline zoom (Esc / dbl-click)", true, theme.colors.accent, false, 24, ctrl) {
					timeline_reset_zoom(&ctrl.timeline_state, n)
				}
			}
			if icon_button(ctx, ui.key_from(key, "clr"), .Clear, "Clear capture ring", false, 0, n == 0, 24, ctrl) {
				panel_action_capture_clear(ctrl, actions)
			}
		}

		// Interactive Scrollable/Zoomable Timeline Scrubber.
		cur_idx := ctrl.scrub_index < 0 ? i32(max(n - 1, 0)) : ctrl.scrub_index
		out := timeline_scrubber(ctx, ui.key_from(key, "tl"), &ctrl.timeline_state, &cur_idx, samples, tracks, Timeline_Opts{
			value_unit       = "ms",
			budget           = 16.67,
			idle_gap_ms      = 250,
			height           = tl_h,
			show_dt          = true,
			show_events      = true,
			show_axis        = true,
			show_hover_label = true,
			enable_range     = true,
			zoomable         = true,
			show_thumbnails  = true,
			preview_on_hover = true,
		})
		ctrl.hover_timeline_slot = (out.hover_index >= 0 && int(out.hover_index) < n) ? out.hover_index : -1
		if out.scrub_started {
			ctrl.was_playing = ctrl.playing
			ctrl.playing = false
		}
		if (out.changed || out.scrub_started) && n > 0 {
			ctrl.scrub_index = cur_idx
			ctrl.frozen = true
		}
		if out.scrub_ended && ctrl.was_playing {
			ctrl.playing = true
			ctrl.last_step_ms = ctx.now_ms
			ctrl.play_accum_ms = 0
		}
		if out.activated && n > 0 {
			ctrl.playing = !ctrl.playing
			if ctrl.playing {
				ctrl.frozen = true
				if ctrl.scrub_index < 0 || ctrl.scrub_index >= i32(n - 1) { ctrl.scrub_index = 0 }
				ctrl.last_step_ms = ctx.now_ms
				ctrl.play_accum_ms = 0
			}
		}

		// Bottom Frame Telemetry & Input Events Card.
		if n > 0 && disp_slot >= 0 && int(disp_slot) < n {
			sl := ctrl.capture.slots[disp_slot]
			if ui.column_scope(ctx, ui.Options{
				width    = ui.sizing_fill(1),
				height   = ui.sizing_fit(),
				bg       = theme.colors.surface,
				border   = theme.colors.border,
				border_w = 1,
				radius   = ui.dp(ctx, 5),
				pad      = ui.dp_inset(ctx, 8, 6, 8, 6),
				gap      = ui.dp(ctx, 4),
			}) {
				if ui.row_scope(ctx, ui.Options{width = ui.sizing_fill(1), height = ui.sizing_fit(), gap = ui.dp(ctx, 4), cross = .Center}) {
					if .Has_Press in sl.event_flags { status_chip(ctx, "PRESS", theme.colors.error) }
					if .Has_Key in sl.event_flags   { status_chip(ctx, "KEY", theme.colors.info) }
					if .Has_Wheel in sl.event_flags { status_chip(ctx, "WHEEL", theme.colors.ok) }
					if .Has_Text in sl.event_flags  { status_chip(ctx, "TEXT", theme.colors.warn) }
					if sl.event_flags == {}         { status_chip(ctx, "NO INPUT", theme.colors.on_surface_faint, false) }
					ui.box(ctx, ui.Options{width = ui.sizing_fill(1), height = ui.sizing_fixed(1)})
					wdg.text(ctx, fmt.aprintf("Ring %.1f / %.0f MB",
						f64(ctrl.capture.ring.used) / (1024.0 * 1024.0),
						f64(ctrl.capture.cfg.max_bytes) / (1024.0 * 1024.0),
						allocator = al), .Caption)
				}
				if ui.selection_area_scope(ctx, ui.Options{
					key            = ui.key_from(key, "tel_sel"),
					width          = ui.sizing_fill(1),
					height         = ui.sizing_fit(),
					sel_color      = theme.colors.selection,
					sel_text_color = theme.colors.on_selection,
				}) {
					if ui.column_scope(ctx, ui.Options{width = ui.sizing_fill(1), height = ui.sizing_fit(), gap = ui.dp(ctx, 4)}) {
						prop_row(ctx, "Timings", fmt.aprintf("B %.2f · L %.2f · R %.2f ms  (dt %.1f ms)",
							f64(sl.timings.build_us) / 1000.0,
							f64(sl.timings.measure_us + sl.timings.solve_us + sl.timings.emit_us) / 1000.0,
							f64(sl.timings.render_us + sl.timings.present_us) / 1000.0,
							sl.frame_dt_ms, allocator = al), ui.key_from(key, "tel_t"))
						prop_row(ctx, "Storage", fmt.aprintf("%.1f KB compressed (%.1f KB raw) · wake=%v",
							f64(sl.blob_len) / 1024.0, f64(sl.raw_len) / 1024.0, sl.wake, allocator = al), ui.key_from(key, "tel_s"))
					}
				}
			}
		}
	}

	// Scrollable container so short windows never clip Capture content.
	sopts := ui.Scroll_Opts{
		key    = ui.key_from(key, "scroll"),
		width  = ui.sizing_fill(1),
		height = ui.sizing_fill(1),
		axes   = {.Y},
	}
	spanel := ui.scroll_begin(ctx, sopts, &ctrl.capture_scroll)

	if wide_split {
		// Wide/short (Bottom dock): left = aspect-fitted true-image thumbnail, right = controls + timeline.
		thumb_h := clamp(inner_h - ui.dp(ctx, 14), ui.dp(ctx, 130), ui.dp(ctx, 300))
		thumb_w := clamp(thumb_h / ui.Px(aspect), ui.dp(ctx, 160), inner_w * 0.44)
		// Recompute exact aspect-matched height so there are zero side borders.
		thumb_h = clamp(thumb_w * ui.Px(aspect), ui.dp(ctx, 110), thumb_h)
		if ui.row_scope(ctx, ui.Options{width = ui.sizing_fill(1), height = ui.sizing_fit(), gap = ui.dp(ctx, 10), cross = .Start}) {
			_ = ui.custom_draw(ctx, ui.Options{
				width  = ui.sizing_fixed(thumb_w),
				height = ui.sizing_fixed(thumb_h),
				hit    = .Ignore,
			}, frame_preview_draw, pd)
			if ui.column_scope(ctx, ui.Options{width = ui.sizing_fill(1), height = ui.sizing_fit(), gap = ui.dp(ctx, 6)}) {
				render_controls(ctrl, ctx, key, al, &theme, n, disp_slot, samples, tracks[:], ui.dp(ctx, 145), actions)
			}
		}
	} else {
		// Side-dock / tall window: dedicated full-width thumbnail whose height matches
		// the frame's exact aspect ratio (zero wasted side borders; scrolls on short windows).
		thumb_h := clamp(inner_w * ui.Px(aspect), ui.dp(ctx, 110), max(inner_h * 0.52, ui.dp(ctx, 200)))
		if ui.column_scope(ctx, ui.Options{width = ui.sizing_fill(1), height = ui.sizing_fit(), gap = ui.dp(ctx, 8)}) {
			_ = ui.custom_draw(ctx, ui.Options{
				width  = ui.sizing_fill(1),
				height = ui.sizing_fixed(thumb_h),
				hit    = .Ignore,
			}, frame_preview_draw, pd)
			render_controls(ctrl, ctx, key, al, &theme, n, disp_slot, samples, tracks[:], ui.dp(ctx, 160), actions)
		}
	}

	ui.scrollbar_thumb(ctx, sopts, &ctrl.capture_scroll, true)
	ui.scroll_end(ctx, sopts, &ctrl.capture_scroll, spanel)
}
