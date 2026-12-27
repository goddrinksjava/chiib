package inspect

// Interactive timeline scrubber & capture transport bar rendering directly from
// uncompressed Capture_Slot_Meta (docs/design/plan-diagnostics-inspector.md §5.3).
//
// Design:
// - Continuous f64 sample-space viewport [view_lo_f, view_hi_f] in [0..n] for
//   buttery 1:1 sub-pixel pan and cursor-anchored zoom (zero integer stair-stepping).
// - Top ruler & playhead rail: always immediately scrubbable (0px deadzone), even
//   while zoomed in.
// - Clipped stacked frame-time bars + sub-strips (dt, events, keyframes) that
//   glide smoothly across viewport boundaries.
// - Interactive bottom overview minimap when zoomed in (0px-slop drag pan,
//   click-to-jump, and draggable left/right zoom handles).
// - Proportional mouse-wheel & trackpad (wheel_pixels) zoom/pan draining all
//   queued wheel events per frame; zero steady-state heap allocations.

import "core:fmt"
import "core:math"
import ui "chiib:ui"
import wdg "chiib:widgets"
import t "chiib:text"

Timeline_Event :: enum u8 { Press, Key, Wheel, Text }

Timeline_Sample :: struct {
	now_ms:        i64,
	frame_dt_ms:   f32,
	events:        bit_set[Timeline_Event; u8],
	has_thumbnail: bool,
	thumbnail:     ui.Texture_Id,
}

Timeline_Track :: struct {
	label:  string,
	color:  ui.Packed_Color, // 0 = style.palette[i % 8]
	values: []f32,           // one per sample, in caller's value_unit
}

Timeline_Opts :: struct {
	value_unit:       string, // default "ms"
	budget:           f32,    // <= 0 = no budget line
	idle_gap_ms:      f32,    // default 250
	height:           ui.Px,  // 0 = style.height
	show_dt:          bool,
	show_events:      bool,
	show_axis:        bool,
	show_hover_label: bool,
	enable_range:     bool,
	zoomable:         bool,
	show_thumbnails:  bool,
	preview_on_hover: bool,
}

Timeline_Drag_Mode :: enum u8 {
	None,
	Scrub,         // dragging playhead (top ruler, playhead line, or unzoomed body)
	Pan,           // dragging timeline body to pan viewport when zoomed (or middle/right drag)
	Range,         // Shift+drag range selection
	Minimap_Pan,   // dragging bottom minimap viewport thumb (0px deadzone)
	Minimap_Left,  // dragging left edge handle of minimap viewport
	Minimap_Right, // dragging right edge handle of minimap viewport
}

Timeline_State :: struct {
	view_lo:        i32, // derived visible first sample index
	view_hi:        i32, // derived visible last sample index
	view_lo_f:      f64, // continuous viewport start in [0.0 .. f64(n)]
	view_hi_f:      f64, // continuous viewport end   in [0.0 .. f64(n)]
	has_view:       bool,
	last_n:         i32,
	range_lo:       i32, // -1 = none
	range_hi:       i32,
	drag_mode:      Timeline_Drag_Mode,
	scrubbing:      bool,
	range_anchor:   i32,
	pan_anchor_x:   ui.Px,
	pan_anchor_lo:  f64,
	pan_anchor_hi:  f64,
	last_click_ms:  i64,
	has_last_click: bool,
}

Timeline_Outcome :: struct {
	index:         i32, // playhead after input, -1 when empty
	hover_index:   i32, // sample under pointer, -1 none
	changed:       bool,
	scrub_started: bool,
	scrubbing:     bool,
	scrub_ended:   bool,
	range_changed: bool,
	range_lo:      i32,
	range_hi:      i32,
	activated:     bool, // Enter/Space while focused
}

// Timeline_Style configures colors, typography, and geometry (plain struct + _themed/_default).
Timeline_Style :: struct {
	bg:              ui.Packed_Color,
	border:          ui.Packed_Color,
	track_bg:        ui.Packed_Color,
	grid:            ui.Packed_Color,
	budget_line:     ui.Packed_Color,
	over_budget:     ui.Packed_Color,
	idle_gap:        ui.Packed_Color,
	playhead:        ui.Packed_Color,
	handle_bg:       ui.Packed_Color,
	handle_border:   ui.Packed_Color,
	focus_ring:      ui.Packed_Color,
	hover_col:       ui.Packed_Color,
	range_sel:       ui.Packed_Color,
	event_press:     ui.Packed_Color,
	event_key:       ui.Packed_Color,
	event_wheel:     ui.Packed_Color,
	event_text:      ui.Packed_Color,
	axis_text:       ui.Packed_Color,
	tooltip_bg:      ui.Packed_Color,
	tooltip_border:  ui.Packed_Color,
	tooltip_text:    ui.Packed_Color,
	thumb_bg:        ui.Packed_Color,
	thumb_border:    ui.Packed_Color,
	palette:         [8]ui.Packed_Color,
	font:            t.Font_Id,
	font_size:       ui.Px,
	border_w:        ui.Px,
	radius:          ui.Px,
	height:          ui.Px,
	dt_h:            ui.Px,
	event_strip_h:   ui.Px,
	thumb_h:         ui.Px,
	thumb_min_w:     ui.Px,
	axis_h:          ui.Px,
	pad:             ui.Px,
	playhead_w:      ui.Px,
}

timeline_style_themed :: proc(ctx: ^ui.Context, theme: ^wdg.Theme) -> Timeline_Style {
	c := theme.colors
	mono := theme.fonts.mono != t.FONT_NONE ? theme.fonts.mono : theme.fonts.body
	return Timeline_Style{
		bg             = c.surface,
		border         = c.border,
		track_bg       = c.field,
		grid           = wdg.with_alpha(c.border, 120),
		budget_line    = wdg.with_alpha(c.warn, 190),
		over_budget    = c.error,
		idle_gap       = wdg.with_alpha(c.warn, 140),
		playhead       = c.accent,
		handle_bg      = c.surface_raised,
		handle_border  = c.accent,
		focus_ring     = c.accent,
		hover_col      = wdg.with_alpha(c.on_surface, 26),
		range_sel      = wdg.with_alpha(c.accent, 48),
		event_press    = c.error,
		event_key      = c.info,
		event_wheel    = c.ok,
		event_text     = c.warn,
		axis_text      = c.on_surface_faint,
		tooltip_bg     = wdg.with_alpha(c.surface_raised, 244),
		tooltip_border = c.border_raised,
		tooltip_text   = c.on_surface,
		thumb_bg       = c.surface_raised,
		thumb_border   = c.border_raised,
		palette        = c.chart_palette,
		font           = mono,
		font_size      = ui.dp(ctx, theme.text.caption),
		border_w       = max(ui.dp(ctx, theme.shapes.border_w), 1),
		radius         = ui.dp(ctx, theme.shapes.radius_s),
		height         = ui.dp(ctx, 150),
		dt_h           = ui.dp(ctx, 10),
		event_strip_h  = ui.dp(ctx, 9),
		thumb_h        = ui.dp(ctx, 14),
		thumb_min_w    = ui.dp(ctx, 32),
		axis_h         = ui.dp(ctx, 16),
		pad            = ui.dp(ctx, 6),
		playhead_w     = ui.dp(ctx, 2),
	}
}

timeline_style_default :: proc(ctx: ^ui.Context) -> Timeline_Style {
	theme := wdg.current_theme(ctx)
	return timeline_style_themed(ctx, &theme)
}

// timeline_is_zoomed reports whether `st` is currently zoomed into a sub-range of `n` samples.
timeline_is_zoomed :: proc(st: ^Timeline_State, n: int) -> bool {
	if st == nil || n <= 1 || !st.has_view { return false }
	return (st.view_hi_f - st.view_lo_f) < f64(n) - 0.05
}

// timeline_is_panning reports whether the user is actively panning or resizing the viewport.
timeline_is_panning :: proc(st: ^Timeline_State) -> bool {
	if st == nil { return false }
	return st.drag_mode == .Pan || st.drag_mode == .Minimap_Pan || st.drag_mode == .Minimap_Left || st.drag_mode == .Minimap_Right
}

// timeline_reset_zoom resets `st` to fit all `n` samples.
timeline_reset_zoom :: proc(st: ^Timeline_State, n: int) {
	if st == nil { return }
	if n <= 0 {
		st.view_lo = 0
		st.view_hi = 0
		st.view_lo_f = 0
		st.view_hi_f = 0
		st.has_view = false
		return
	}
	st.view_lo = 0
	st.view_hi = i32(n - 1)
	st.view_lo_f = 0
	st.view_hi_f = f64(n)
	st.has_view = true
}

@(private = "file")
Timeline_Draw_Data :: struct {
	style:              Timeline_Style,
	opts:               Timeline_Opts,
	samples:            []Timeline_Sample,
	tracks:             []Timeline_Track,
	view_lo_f:          f64,
	view_hi_f:          f64,
	current:            i32,
	hover_idx:          i32,
	range_lo, range_hi: i32,
	focused:            bool,
	hover_label:        string,
	ruler_h:            ui.Px,
	minimap_h:          ui.Px,
	dragging_mini:      bool,
}

@(private = "file")
sample_total :: proc(tracks: []Timeline_Track, idx: int) -> f32 {
	sum: f32 = 0
	for tr in tracks {
		if idx < len(tr.values) && tr.values[idx] > 0 {
			sum += tr.values[idx]
		}
	}
	return sum
}

@(private = "file")
tl_nice_frame_step :: proc(vis_span: f64, target_ticks: f64) -> int {
	if vis_span <= 0 || target_ticks <= 0 { return 1 }
	raw := vis_span / target_ticks
	if raw <= 1.0 { return 1 }
	exp := math.floor(math.log10(raw))
	base := math.pow(10.0, exp)
	norm := raw / base
	step: f64
	if norm <= 1.5 { step = 1.0 * base } else if norm <= 3.5 { step = 2.0 * base } else if norm <= 7.5 { step = 5.0 * base } else { step = 10.0 * base }
	return max(int(math.round(step)), 1)
}

@(private = "file")
minimap_window_x :: proc(x, w: ui.Px, view_lo, view_hi, total: f64) -> (wx0, ww: ui.Px) {
	f0 := clamp(f32(view_lo / total), 0, 1)
	f1 := clamp(f32(view_hi / total), f0, 1)
	wx0 = x + w * ui.Px(f0)
	wx1 := x + w * ui.Px(f1)
	ww = max(wx1 - wx0, ui.Px(12))
	if wx0 + ww > x + w { wx0 = max(x + w - ww, x) }
	return wx0, ww
}

@(private = "file")
timeline_draw :: proc(dl: ^ui.Draw_List, rect: ui.Rect, user: rawptr) {
	d := cast(^Timeline_Draw_Data)user
	sty := d.style
	local_rc := ui.Rect{0, 0, rect.w, rect.h}
	rad := [4]f32{f32(sty.radius), f32(sty.radius), f32(sty.radius), f32(sty.radius)}
	bdr := d.focused ? sty.focus_ring : sty.border
	ui.dl_rect(dl, local_rc, ui.linear(sty.bg), rad, ui.linear(bdr), f32(sty.border_w))

	n := len(d.samples)
	vis_span := d.view_hi_f - d.view_lo_f
	if n == 0 || vis_span <= 0 {
		msg := "No captured frames yet — interact with the app while recording"
		tw := ui.Px(f32(len(msg)) * f32(sty.font_size) * 0.56)
		ui.dl_text(dl, {max((rect.w - tw) * 0.5, sty.pad), max((rect.h - sty.font_size) * 0.5, sty.pad)}, msg, sty.font, f32(sty.font_size), ui.linear(sty.axis_text))
		return
	}

	inner_x := sty.pad
	inner_w := max(rect.w - 2 * sty.pad, 1)
	inv_span := 1.0 / vis_span
	vis_i0 := clamp(int(math.floor(d.view_lo_f)), 0, n - 1)
	vis_i1 := clamp(int(math.ceil(d.view_hi_f)) - 1, vis_i0, n - 1)

	// Vertical layout: [Top Ruler] -> [Plot] -> [dt] -> [events] -> [keyframes] -> [Minimap if zoomed]
	ruler_y: ui.Px = 1
	ruler_h := d.ruler_h
	cur_y := ruler_y + ruler_h + 1

	bottom_reserved: ui.Px = sty.pad
	if d.minimap_h > 0 { bottom_reserved += d.minimap_h + 4 }
	if d.opts.show_dt { bottom_reserved += sty.dt_h + 3 }
	if d.opts.show_events { bottom_reserved += sty.event_strip_h + 3 }
	if d.opts.show_thumbnails { bottom_reserved += sty.thumb_h + 3 }
	plot_h := max(rect.h - cur_y - bottom_reserved, ui.Px(28))
	plot_rc := ui.Rect{inner_x, cur_y, inner_w, plot_h}

	// 1. Top Ruler & Scrub Rail.
	if ruler_h > 0 {
		ui.dl_rect(dl, {1, ruler_y, max(rect.w - 2, 1), ruler_h}, ui.linear(wdg.with_alpha(sty.track_bg, 225)), {f32(sty.radius), f32(sty.radius), 0, 0})
		ui.dl_rect(dl, {1, ruler_y + ruler_h, max(rect.w - 2, 1), 1}, ui.linear(wdg.with_alpha(sty.border, 150)), {})

		if d.opts.show_axis {
			target_ticks := clamp(f64(inner_w) / 72.0, 2.0, 8.0)
			step := tl_nice_frame_step(vis_span, target_ticks)
			first_i := (vis_i0 / step) * step
			lbl_col := ui.linear(sty.axis_text)
			tick_col := ui.linear(wdg.with_alpha(sty.border, 175))
			last_r: ui.Px = -1000
			for fi := first_i; fi <= vis_i1 + 1; fi += step {
				if fi < 0 || fi >= n { continue }
				fx := plot_rc.x + ui.Px(f32((f64(fi) + 0.5 - d.view_lo_f) * inv_span * f64(plot_rc.w)))
				if fx < plot_rc.x - 1 || fx > plot_rc.x + plot_rc.w + 1 { continue }
				ui.dl_rect(dl, {fx, ruler_y + ruler_h - 4, 1, 4}, tick_col, {})
				tbuf: [16]u8
				tstr := fmt.bprintf(tbuf[:], "#%d", fi + 1)
				est_w := ui.Px(f32(len(tstr)) * f32(sty.font_size) * 0.54)
				lx := fx + 3
				if lx + est_w > plot_rc.x + plot_rc.w { lx = max(fx - est_w - 3, plot_rc.x) }
				if lx >= last_r + 6 {
					ui.dl_text(dl, {lx, ruler_y + 2}, tstr, sty.font, f32(sty.font_size) * 0.84, lbl_col)
					last_r = lx + est_w
				}
			}
		}
	}

	// 2. Main Stacked Frame-Time Plot (clipped horizontally so bars glide smoothly).
	ui.dl_rect(dl, plot_rc, ui.linear(sty.track_bg), {3, 3, 3, 3})

	peak_y: f32 = 0
	for i := vis_i0; i <= vis_i1; i += 1 {
		tot := sample_total(d.tracks, i)
		if tot > peak_y { peak_y = tot }
	}
	max_y := max(peak_y * 1.25, f32(1.0))
	if d.opts.budget > 0 && peak_y >= d.opts.budget * 0.75 {
		max_y = max(max_y, d.opts.budget * 1.15)
	}

	// Horizontal reference gridlines (25%, 50%, 75%).
	grid_col := ui.linear(wdg.with_alpha(sty.grid, 56))
	for frac in ([3]f32{0.25, 0.50, 0.75}) {
		gy := plot_rc.y + plot_rc.h * ui.Px(frac)
		ui.dl_rect(dl, {plot_rc.x, gy, plot_rc.w, 1}, grid_col, {})
	}

	// Push horizontal clip for plot bars, range selection, hover highlight, and playhead.
	ui.dl_push_clip(dl, ui.Clip_Rect{rect = plot_rc})

	// Range selection tint.
	if d.range_lo >= 0 && d.range_hi >= d.range_lo {
		rx0 := plot_rc.x + ui.Px(f32((f64(d.range_lo) - d.view_lo_f) * inv_span * f64(plot_rc.w)))
		rx1 := plot_rc.x + ui.Px(f32((f64(d.range_hi + 1) - d.view_lo_f) * inv_span * f64(plot_rc.w)))
		ui.dl_rect(dl, {rx0, plot_rc.y, max(rx1 - rx0, 1), plot_rc.h}, ui.linear(sty.range_sel), {})
	}

	// Stacked bars: exact sub-pixel bars when <= 1 sample per px; spike-preserving buckets when dense.
	px_per_sample := f64(plot_rc.w) * inv_span
	if px_per_sample >= 1.0 {
		gap: ui.Px = px_per_sample > 4.0 ? 1.0 : 0.0
		for i := vis_i0; i <= vis_i1; i += 1 {
			x0 := plot_rc.x + ui.Px(f32((f64(i) - d.view_lo_f) * inv_span * f64(plot_rc.w)))
			x1 := plot_rc.x + ui.Px(f32((f64(i + 1) - d.view_lo_f) * inv_span * f64(plot_rc.w)))
			bw := max(x1 - x0 - gap, 1.0)
			y_base := plot_rc.y + plot_rc.h
			for tr, ti in d.tracks {
				if i >= len(tr.values) || tr.values[i] <= 0 { continue }
				seg_h := ui.Px(tr.values[i] / max_y) * plot_rc.h
				if seg_h < 0.5 { continue }
				col := tr.color != 0 ? tr.color : sty.palette[ti % len(sty.palette)]
				ui.dl_rect(dl, {x0, y_base - seg_h, bw, seg_h}, ui.linear(col), {})
				y_base -= seg_h
			}
		}
	} else {
		cols := max(int(f32(plot_rc.w)), 1)
		col_w := plot_rc.w / ui.Px(f32(cols))
		for c in 0 ..< cols {
			f0 := d.view_lo_f + (f64(c) / f64(cols)) * vis_span
			f1 := d.view_lo_f + (f64(c + 1) / f64(cols)) * vis_span
			s0 := clamp(int(math.floor(f0)), 0, n - 1)
			s1 := clamp(int(math.ceil(f1)), s0 + 1, n)
			best_i := s0
			best_tot := sample_total(d.tracks, s0)
			for si := s0 + 1; si < s1; si += 1 {
				t_v := sample_total(d.tracks, si)
				if t_v > best_tot {
					best_tot = t_v
					best_i = si
				}
			}
			bx := plot_rc.x + ui.Px(f32(c)) * col_w
			y_base := plot_rc.y + plot_rc.h
			for tr, ti in d.tracks {
				if best_i >= len(tr.values) || tr.values[best_i] <= 0 { continue }
				seg_h := ui.Px(tr.values[best_i] / max_y) * plot_rc.h
				if seg_h < 0.5 { continue }
				col := tr.color != 0 ? tr.color : sty.palette[ti % len(sty.palette)]
				ui.dl_rect(dl, {bx, y_base - seg_h, max(col_w, 1), seg_h}, ui.linear(col), {})
				y_base -= seg_h
			}
		}
	}

	// Hover column highlight.
	if d.hover_idx >= 0 && int(d.hover_idx) < n {
		hx := plot_rc.x + ui.Px(f32((f64(d.hover_idx) - d.view_lo_f) * inv_span * f64(plot_rc.w)))
		hw := max(ui.Px(f32(px_per_sample)), 2)
		ui.dl_rect(dl, {hx, plot_rc.y, hw, plot_rc.h}, ui.linear(sty.hover_col), {})
	}

	ui.dl_pop_clip(dl)

	// Scale ceiling micro-label at top-right of plot.
	{
		sbuf: [16]u8
		unit := len(d.opts.value_unit) > 0 ? d.opts.value_unit : "ms"
		slbl := fmt.bprintf(sbuf[:], "%.1f %s", max_y, unit)
		slw := ui.Px(f32(len(slbl)) * f32(sty.font_size) * 0.56 + 4)
		ui.dl_text(dl, {plot_rc.x + plot_rc.w - slw, plot_rc.y + 2}, slbl, sty.font, f32(sty.font_size) * 0.84, ui.linear(sty.axis_text))
	}

	// Budget line + right-aligned micro label.
	if d.opts.budget > 0 && d.opts.budget <= max_y {
		by := plot_rc.y + plot_rc.h - ui.Px(d.opts.budget / max_y) * plot_rc.h
		ui.dl_rect(dl, {plot_rc.x, by, plot_rc.w, 1}, ui.linear(sty.budget_line), {})
		bbuf: [16]u8
		blbl := fmt.bprintf(bbuf[:], "%.1fms", d.opts.budget)
		blw := ui.Px(f32(len(blbl)) * f32(sty.font_size) * 0.56 + 4)
		ui.dl_text(dl, {plot_rc.x + plot_rc.w - blw, max(by - sty.font_size - 1, plot_rc.y + 1)}, blbl, sty.font, f32(sty.font_size) * 0.84, ui.linear(sty.budget_line))
	}

	// 3. Optional Sub-Strips (all clipped to plot_rc.x .. plot_rc.x + plot_rc.w).
	cur_y = plot_rc.y + plot_rc.h + 3
	sub_start_y := cur_y
	sub_end_y := cur_y
	if d.opts.show_dt { sub_end_y += sty.dt_h + 3 }
	if d.opts.show_events { sub_end_y += sty.event_strip_h + 3 }
	if d.opts.show_thumbnails { sub_end_y += sty.thumb_h + 3 }

	if sub_end_y > sub_start_y {
		ui.dl_push_clip(dl, ui.Clip_Rect{rect = {
			plot_rc.x,
			sub_start_y,
			plot_rc.w,
			sub_end_y - sub_start_y,
		}})

		if d.opts.show_dt {
			idle_ms := d.opts.idle_gap_ms > 0 ? d.opts.idle_gap_ms : f32(250)
			if px_per_sample >= 1.0 {
				for i := vis_i0; i <= vis_i1; i += 1 {
					dt := d.samples[i].frame_dt_ms
					frac := clamp(dt / idle_ms, 0, 1)
					col := dt > idle_ms ? sty.idle_gap : sty.grid
					h := max(ui.Px(frac) * sty.dt_h, 1)
					x0 := plot_rc.x + ui.Px(f32((f64(i) - d.view_lo_f) * inv_span * f64(plot_rc.w)))
					bw := max(ui.Px(f32(px_per_sample)) - (px_per_sample > 4.0 ? ui.Px(1) : 0), 1)
					ui.dl_rect(dl, {x0, cur_y + sty.dt_h - h, bw, h}, ui.linear(col), {})
				}
			} else {
				cols := max(int(f32(plot_rc.w)), 1)
				col_w := plot_rc.w / ui.Px(f32(cols))
				for c in 0 ..< cols {
					si := clamp(int(math.floor(d.view_lo_f + (f64(c) / f64(cols)) * vis_span)), 0, n - 1)
					dt := d.samples[si].frame_dt_ms
					frac := clamp(dt / idle_ms, 0, 1)
					col := dt > idle_ms ? sty.idle_gap : sty.grid
					h := max(ui.Px(frac) * sty.dt_h, 1)
					bx := plot_rc.x + ui.Px(f32(c)) * col_w
					ui.dl_rect(dl, {bx, cur_y + sty.dt_h - h, max(col_w, 1), h}, ui.linear(col), {})
				}
			}
			cur_y += sty.dt_h + 3
		}

		if d.opts.show_events {
			for i := vis_i0; i <= vis_i1; i += 1 {
				evs := d.samples[i].events
				if evs == {} { continue }
				ex := plot_rc.x + ui.Px(f32((f64(i) + 0.5 - d.view_lo_f) * inv_span * f64(plot_rc.w)))
				col := sty.event_key
				if .Press in evs { col = sty.event_press } else if .Wheel in evs { col = sty.event_wheel } else if .Text in evs { col = sty.event_text }
				ui.dl_rect(dl, {ex - 1, cur_y, 2, sty.event_strip_h}, ui.linear(col), {})
			}
			cur_y += sty.event_strip_h + 3
		}

		if d.opts.show_thumbnails {
			ui.dl_rect(dl, {plot_rc.x, cur_y, plot_rc.w, sty.thumb_h}, ui.linear(wdg.with_alpha(sty.track_bg, 190)), {2, 2, 2, 2})
			for i := vis_i0; i <= vis_i1; i += 1 {
				sm := d.samples[i]
				if !sm.has_thumbnail { continue }
				tx := plot_rc.x + ui.Px(f32((f64(i) + 0.5 - d.view_lo_f) * inv_span * f64(plot_rc.w)))
				if f32(px_per_sample) >= f32(sty.thumb_min_w) && sm.thumbnail.idx != 0 {
					ui.dl_texture(dl, sm.thumbnail, {tx - sty.thumb_h * 0.8, cur_y + 1, min(ui.Px(f32(px_per_sample)) - 2, sty.thumb_h * 1.6), sty.thumb_h - 2}, {}, {1, 1, 1, 1})
				} else {
					ui.dl_rect(dl, {tx - 1.5, cur_y + 2, 3, max(sty.thumb_h - 4, 2)}, ui.linear(wdg.with_alpha(sty.playhead, 190)), {1, 1, 1, 1})
				}
			}
			cur_y += sty.thumb_h + 3
		}

		ui.dl_pop_clip(dl)
	}

	// 4. Playhead line + crisp top scrub handle (spanning ruler through sub-strips).
	if d.current >= 0 && int(d.current) < n {
		px := plot_rc.x + ui.Px(f32((f64(d.current) + 0.5 - d.view_lo_f) * inv_span * f64(plot_rc.w)))
		if px >= plot_rc.x - 1 && px <= plot_rc.x + plot_rc.w + 1 {
			tot := sample_total(d.tracks, int(d.current))
			ph_col := (d.opts.budget > 0 && tot > d.opts.budget) ? sty.over_budget : sty.playhead
			ph_lin := ui.linear(ph_col)
			line_bot := max(sub_end_y - 2, plot_rc.y + plot_rc.h)
			ui.dl_rect(dl, {px - sty.playhead_w * 0.5, ruler_y + ruler_h - 2, sty.playhead_w, line_bot - (ruler_y + ruler_h - 2)}, ph_lin, {})
			// Crisp playhead handle cap sitting inside the top ruler.
			cap_y := ruler_y + 2
			cap_h := max(ruler_h - 5, ui.Px(8))
			ui.dl_rect(dl, {px - 5, cap_y, 10, cap_h * 0.6}, ph_lin, {2, 2, 0, 0})
			ui.dl_triangle(dl, {px - 5, cap_y + cap_h * 0.6}, {px + 5, cap_y + cap_h * 0.6}, {px, ruler_y + ruler_h + 2}, ph_lin)
		}
	}

	// 5. Interactive Bottom Overview Minimap (shown when zoomed in).
	if d.minimap_h > 0 && n > 1 {
		mm_y := rect.h - sty.pad - d.minimap_h
		mm_rc := ui.Rect{plot_rc.x, mm_y, plot_rc.w, d.minimap_h}
		ui.dl_rect(dl, mm_rc, ui.linear(sty.track_bg), {3, 3, 3, 3}, ui.linear(wdg.with_alpha(sty.border, 120)), 1)

		// Miniature full-capture waveform silhouette.
		full_peak: f32 = 1.0
		for i in 0 ..< n {
			t_v := sample_total(d.tracks, i)
			if t_v > full_peak { full_peak = t_v }
		}
		mm_cols := min(n, max(int(f32(mm_rc.w) / 2.0), 1))
		mm_cw := mm_rc.w / ui.Px(f32(mm_cols))
		wave_col := ui.linear(wdg.with_alpha(sty.palette[0], 125))
		for c in 0 ..< mm_cols {
			s0 := (c * n) / mm_cols
			s1 := max(((c + 1) * n) / mm_cols, s0 + 1)
			pk: f32 = 0
			for si := s0; si < s1 && si < n; si += 1 {
				t_v := sample_total(d.tracks, si)
				if t_v > pk { pk = t_v }
			}
			bh := max(ui.Px(pk / full_peak) * (mm_rc.h - 4), 1.5)
			ui.dl_rect(dl, {mm_rc.x + ui.Px(f32(c)) * mm_cw, mm_rc.y + mm_rc.h - 2 - bh, max(mm_cw - 0.5, 1), bh}, wave_col, {})
		}

		// Viewport window [wx0..wx1] + out-of-view veils + left/right resize grips.
		wx0, ww := minimap_window_x(mm_rc.x, mm_rc.w, d.view_lo_f, d.view_hi_f, f64(n))
		veil := ui.linear(ui.pack_srgb8(8, 10, 16, 115))
		if wx0 > mm_rc.x + 1 {
			ui.dl_rect(dl, {mm_rc.x + 1, mm_rc.y + 1, wx0 - mm_rc.x - 1, mm_rc.h - 2}, veil, {})
		}
		if wx0 + ww < mm_rc.x + mm_rc.w - 1 {
			ui.dl_rect(dl, {wx0 + ww, mm_rc.y + 1, (mm_rc.x + mm_rc.w - 1) - (wx0 + ww), mm_rc.h - 2}, veil, {})
		}
		wbdr := d.dragging_mini ? sty.tooltip_text : sty.playhead
		ui.dl_rect(dl, {wx0, mm_rc.y + 1, ww, mm_rc.h - 2}, ui.linear(wdg.with_alpha(sty.playhead, 36)), {2, 2, 2, 2}, ui.linear(wbdr), 1.2)
		ui.dl_rect(dl, {wx0, mm_rc.y + 3, 2, max(mm_rc.h - 6, 2)}, ui.linear(wbdr), {})
		ui.dl_rect(dl, {wx0 + ww - 2, mm_rc.y + 3, 2, max(mm_rc.h - 6, 2)}, ui.linear(wbdr), {})
	}

	// 6. Floating Hover Readout Pill (suppressed while panning).
	if d.opts.show_hover_label && len(d.hover_label) > 0 && d.hover_idx >= 0 && int(d.hover_idx) < n {
		tw := ui.Px(f32(len(d.hover_label)) * f32(sty.font_size) * 0.60 + 12)
		th := sty.font_size + 8
		hx := plot_rc.x + ui.Px(f32((f64(d.hover_idx) + 0.5 - d.view_lo_f) * inv_span * f64(plot_rc.w)))
		tx := clamp(hx - tw * 0.5, plot_rc.x + 2, max(plot_rc.x + plot_rc.w - tw - 2, plot_rc.x + 2))
		tr := ui.Rect{tx, plot_rc.y + 3, tw, th}
		ui.dl_rect(dl, tr, ui.linear(sty.tooltip_bg), rad, ui.linear(sty.tooltip_border), f32(sty.border_w))
		ui.dl_text(dl, {tr.x + 6, tr.y + 4}, d.hover_label, sty.font, f32(sty.font_size), ui.linear(sty.tooltip_text))
	}
}

// timeline_scrubber renders an interactive stacked frame-time timeline scrubber.
timeline_scrubber :: proc(
	ctx: ^ui.Context,
	key: u64,
	st: ^Timeline_State,
	current: ^i32,
	samples: []Timeline_Sample,
	tracks: []Timeline_Track,
	opts: Timeline_Opts = {
		value_unit = "ms",
		budget = 16.67,
		idle_gap_ms = 250,
		show_dt = true,
		show_events = true,
		show_axis = true,
		show_hover_label = true,
		enable_range = true,
		zoomable = true,
		show_thumbnails = true,
		preview_on_hover = true,
	},
	style: Timeline_Style = {},
	loc := #caller_location,
) -> (out: Timeline_Outcome) {
	assert(key != 0, "timeline_scrubber requires a key")
	assert(st != nil, "timeline_scrubber requires Timeline_State")
	sty := style
	if sty == {} { sty = timeline_style_default(ctx) }
	out.index = -1
	out.hover_index = -1
	out.range_lo = st.range_lo
	out.range_hi = st.range_hi

	n := i32(len(samples))
	nf := f64(n)
	min_span := min(f64(4.0), max(nf, 1.0))

	// Reconcile continuous f64 viewport [view_lo_f, view_hi_f] with current sample count.
	if n == 0 {
		st.view_lo = 0
		st.view_hi = 0
		st.view_lo_f = 0
		st.view_hi_f = 0
		st.has_view = false
		st.last_n = 0
		st.range_lo = -1
		st.range_hi = -1
		st.drag_mode = .None
		st.scrubbing = false
	} else {
		was_fit := !st.has_view || (st.last_n > 0 && st.view_lo_f <= 0.01 && st.view_hi_f >= f64(st.last_n) - 0.05)
		if !st.has_view || was_fit || st.view_hi_f <= st.view_lo_f {
			st.view_lo_f = 0
			st.view_hi_f = nf
			st.has_view = true
		} else {
			span := clamp(st.view_hi_f - st.view_lo_f, min_span, nf)
			st.view_lo_f = clamp(st.view_lo_f, 0, max(nf - span, 0))
			st.view_hi_f = st.view_lo_f + span
		}
		st.last_n = n
		if current != nil {
			current^ = clamp(current^, 0, n - 1)
			out.index = current^
		}
	}

	sync_int_view :: proc(st: ^Timeline_State, n: i32) {
		if n <= 0 {
			st.view_lo = 0
			st.view_hi = 0
			return
		}
		st.view_lo = clamp(i32(math.floor(st.view_lo_f)), 0, n - 1)
		st.view_hi = clamp(i32(math.ceil(st.view_hi_f)) - 1, st.view_lo, n - 1)
	}
	sync_int_view(st, n)

	sig := ui.signal(ctx, key)
	focused := !ui.inert_has(ctx, .Keyboard) && ctx.focus_id_prev == key
	rc, has_rc := ui.last_rect(ctx, key)

	is_zoomed := n > 1 && opts.zoomable && (st.view_hi_f - st.view_lo_f) < nf - 0.05
	ruler_h := ui.dp(ctx, 16)
	minimap_h := is_zoomed ? ui.dp(ctx, 14) : ui.Px(0)

	x_to_sample_f :: proc(rc: ui.Rect, pad: ui.Px, view_lo_f, view_hi_f: f64, mx: ui.Px) -> f64 {
		inner_x := rc.x + pad
		inner_w := max(rc.w - 2 * pad, 1)
		frac := clamp(f64((mx - inner_x) / inner_w), 0, 1)
		return view_lo_f + frac * (view_hi_f - view_lo_f)
	}
	x_to_sample :: proc(rc: ui.Rect, pad: ui.Px, view_lo_f, view_hi_f: f64, n: i32, mx: ui.Px) -> i32 {
		sf := x_to_sample_f(rc, pad, view_lo_f, view_hi_f, mx)
		return clamp(i32(math.floor(sf)), 0, max(n - 1, 0))
	}

	// Wheel input: drain ALL matching wheel events per frame for smooth trackpad & mouse feel.
	if has_rc && n > 1 && opts.zoomable && sig.hovering {
		inner_x := rc.x + sty.pad
		inner_w := max(rc.w - 2 * sty.pad, 1)

		apply_tl_zoom :: proc(st: ^Timeline_State, nf, min_span, t_ptr, factor: f64) {
			span := max(st.view_hi_f - st.view_lo_f, min_span)
			anchor := st.view_lo_f + t_ptr * span
			new_span := clamp(span * factor, min_span, nf)
			if new_span >= nf * 0.995 {
				st.view_lo_f = 0
				st.view_hi_f = nf
			} else {
				st.view_lo_f = clamp(anchor - t_ptr * new_span, 0, max(nf - new_span, 0))
				st.view_hi_f = st.view_lo_f + new_span
			}
		}

		// Shift+wheel: horizontal pan when zoomed.
		for {
			ws_pan := ui.wheel_take(ctx, key, ui.Mods_Shift, ui.Mods_Shift)
			if !ws_pan.claimed { break }
			span := st.view_hi_f - st.view_lo_f
			if span < nf - 0.05 {
				raw := ws_pan.dy != 0 ? ws_pan.dy : ws_pan.dx
				delta := ws_pan.pixels ? (f64(raw) / max(f64(inner_w), 1.0)) * span : f64(raw) * span * 0.14
				st.view_lo_f = clamp(st.view_lo_f + delta, 0, max(nf - span, 0))
				st.view_hi_f = st.view_lo_f + span
			}
		}
		// Ctrl+wheel: zoom anchored at cursor.
		for {
			ws_z := ui.wheel_take(ctx, key, ui.Mods_Ctrl, ui.Mods_Ctrl)
			if !ws_z.claimed { break }
			if ws_z.dy == 0 { continue }
			t_ptr := clamp(f64((ctx.mouse.x - inner_x) / inner_w), 0, 1)
			norm := ws_z.pixels ? f64(ws_z.dy) / 48.0 : f64(ws_z.dy)
			apply_tl_zoom(st, nf, min_span, t_ptr, math.pow(1.22, norm))
		}
		// Plain wheel: horizontal dx pans; vertical dy zooms anchored at cursor.
		for {
			ws_plain := ui.wheel_take(ctx, key, 0, ui.Mods_Ctrl | ui.Mods_Shift)
			if !ws_plain.claimed { break }
			if ws_plain.dx != 0 {
				span := st.view_hi_f - st.view_lo_f
				if span < nf - 0.05 {
					delta := ws_plain.pixels ? (f64(ws_plain.dx) / max(f64(inner_w), 1.0)) * span : f64(ws_plain.dx) * span * 0.14
					st.view_lo_f = clamp(st.view_lo_f + delta, 0, max(nf - span, 0))
					st.view_hi_f = st.view_lo_f + span
				}
			}
			if ws_plain.dy != 0 {
				t_ptr := clamp(f64((ctx.mouse.x - inner_x) / inner_w), 0, 1)
				norm := ws_plain.pixels ? f64(ws_plain.dy) / 48.0 : f64(ws_plain.dy)
				apply_tl_zoom(st, nf, min_span, t_ptr, math.pow(1.22, norm))
			}
		}
	}

	is_zoomed = n > 1 && opts.zoomable && (st.view_hi_f - st.view_lo_f) < nf - 0.05
	minimap_h = is_zoomed ? ui.dp(ctx, 14) : ui.Px(0)

	// Pointer gestures: ruler scrub, minimap pan/resize, playhead scrub, body pan, range select.
	was_direct_drag := false
	if has_rc && n > 0 {
		inner_x := rc.x + sty.pad
		inner_w := max(rc.w - 2 * sty.pad, ui.Px(1))
		in_ruler := ctx.mouse.y >= rc.y && ctx.mouse.y <= rc.y + ruler_h + 2
		mm_top := rc.y + rc.h - sty.pad - minimap_h
		in_minimap := minimap_h > 0 && ctx.mouse.y >= mm_top - 2 && ctx.mouse.y <= rc.y + rc.h

		// Playhead screen X for direct playhead grab when zoomed.
		ph_x := ui.Px(-1000)
		if current != nil && current^ >= 0 && current^ < n {
			span := max(st.view_hi_f - st.view_lo_f, 1e-6)
			ph_x = inner_x + ui.Px(f32((f64(current^) + 0.5 - st.view_lo_f) / span * f64(inner_w)))
		}
		near_playhead := abs(ctx.mouse.x - ph_x) <= ui.dp(ctx, 6)

		// Middle / Right press anywhere while zoomed: immediate 0px-slop viewport pan.
		pan_btn_pressed := ctx.press_this_frame && ctx.claimant_key == key && (ctx.claimant_button == .Middle || ctx.claimant_button == .Right)
		if pan_btn_pressed && is_zoomed {
			ui.set_focus(ctx, key)
			st.drag_mode = .Pan
			st.pan_anchor_x = ctx.mouse.x
			st.pan_anchor_lo = st.view_lo_f
			st.pan_anchor_hi = st.view_hi_f
		}

		// Left press dispatch.
		pressed_now := ctx.press_this_frame && ctx.claimant_key == key && ctx.claimant_button == .Left
		if pressed_now {
			ui.set_focus(ctx, key)
			if in_minimap && is_zoomed {
				// 0px-deadzone minimap interaction.
				wx0, ww := minimap_window_x(inner_x, inner_w, st.view_lo_f, st.view_hi_f, nf)
				wx1 := wx0 + ww

				edge_grab := ui.dp(ctx, 6)
				if abs(ctx.mouse.x - wx0) <= edge_grab {
					st.drag_mode = .Minimap_Left
				} else if abs(ctx.mouse.x - wx1) <= edge_grab {
					st.drag_mode = .Minimap_Right
				} else {
					st.drag_mode = .Minimap_Pan
					if ctx.mouse.x < wx0 || ctx.mouse.x > wx1 {
						// Click outside thumb: center viewport immediately at pointer!
						span := st.view_hi_f - st.view_lo_f
						ptr_s := clamp(f64((ctx.mouse.x - inner_x) / inner_w), 0, 1) * nf
						st.view_lo_f = clamp(ptr_s - span * 0.5, 0, max(nf - span, 0))
						st.view_hi_f = st.view_lo_f + span
					}
				}
				st.pan_anchor_x = ctx.mouse.x
				st.pan_anchor_lo = st.view_lo_f
				st.pan_anchor_hi = st.view_hi_f
			} else {
				is_dbl := st.has_last_click && (ctx.now_ms - st.last_click_ms) >= 0 && (ctx.now_ms - st.last_click_ms) <= 350
				st.last_click_ms = ctx.now_ms
				st.has_last_click = true
				if is_dbl && opts.zoomable && !in_ruler {
					st.view_lo_f = 0
					st.view_hi_f = nf
					st.drag_mode = .None
				} else if opts.enable_range && (ctx.mods & ui.Mods_Shift) != 0 {
					idx := x_to_sample(rc, sty.pad, st.view_lo_f, st.view_hi_f, n, ctx.mouse.x)
					st.drag_mode = .Range
					st.range_anchor = idx
					st.range_lo = idx
					st.range_hi = idx
					out.range_changed = true
				} else if in_ruler || !is_zoomed || near_playhead {
					// Immediate 0px-slop playhead scrub!
					if st.range_lo >= 0 && !in_ruler {
						st.range_lo = -1
						st.range_hi = -1
						out.range_changed = true
					}
					idx := x_to_sample(rc, sty.pad, st.view_lo_f, st.view_hi_f, n, ctx.mouse.x)
					st.drag_mode = .Scrub
					st.scrubbing = true
					out.scrub_started = true
					if current != nil && current^ != idx {
						current^ = idx
						out.changed = true
					}
				}
				// Otherwise (zoomed body away from playhead): wait for sig.drag_started -> .Pan,
				// or plain release -> sig.left_clicked jumps playhead.
			}
		}

		// Zoomed body left-drag: anchor on drag_started (zero jump!).
		if st.drag_mode == .None && sig.drag_started && is_zoomed && !in_minimap && !in_ruler {
			st.drag_mode = .Pan
			st.pan_anchor_x = ctx.mouse.x
			st.pan_anchor_lo = st.view_lo_f
			st.pan_anchor_hi = st.view_hi_f
		}

		// Active continuous drag update (runs on sig.pressed -> 0px deadzone!).
		if st.drag_mode != .None && sig.pressed {
			ui.drag_consume(ctx, key)
			switch st.drag_mode {
			case .None:
			case .Scrub:
				idx := x_to_sample(rc, sty.pad, st.view_lo_f, st.view_hi_f, n, ctx.mouse.x)
				if current != nil && current^ != idx {
					current^ = idx
					out.changed = true
				}
			case .Range:
				idx := x_to_sample(rc, sty.pad, st.view_lo_f, st.view_hi_f, n, ctx.mouse.x)
				lo := min(st.range_anchor, idx)
				hi := max(st.range_anchor, idx)
				if st.range_lo != lo || st.range_hi != hi {
					st.range_lo = lo
					st.range_hi = hi
					out.range_changed = true
				}
			case .Pan:
				span := st.pan_anchor_hi - st.pan_anchor_lo
				dx_samples := -f64(ctx.mouse.x - st.pan_anchor_x) / f64(inner_w) * span
				st.view_lo_f = clamp(st.pan_anchor_lo + dx_samples, 0, max(nf - span, 0))
				st.view_hi_f = st.view_lo_f + span
			case .Minimap_Pan:
				span := st.pan_anchor_hi - st.pan_anchor_lo
				dx_samples := f64(ctx.mouse.x - st.pan_anchor_x) / f64(inner_w) * nf
				st.view_lo_f = clamp(st.pan_anchor_lo + dx_samples, 0, max(nf - span, 0))
				st.view_hi_f = st.view_lo_f + span
			case .Minimap_Left:
				dx_samples := f64(ctx.mouse.x - st.pan_anchor_x) / f64(inner_w) * nf
				lo := clamp(st.pan_anchor_lo + dx_samples, 0, max(st.pan_anchor_hi - min_span, 0))
				if (st.pan_anchor_hi - lo) >= nf * 0.995 {
					st.view_lo_f = 0; st.view_hi_f = nf
				} else {
					st.view_lo_f = lo; st.view_hi_f = st.pan_anchor_hi
				}
			case .Minimap_Right:
				dx_samples := f64(ctx.mouse.x - st.pan_anchor_x) / f64(inner_w) * nf
				hi := clamp(st.pan_anchor_hi + dx_samples, min(st.pan_anchor_lo + min_span, nf), nf)
				if (hi - st.pan_anchor_lo) >= nf * 0.995 {
					st.view_lo_f = 0; st.view_hi_f = nf
				} else {
					st.view_lo_f = st.pan_anchor_lo; st.view_hi_f = hi
				}
			}
		}

		// Plain click (no drag) on zoomed body jumps playhead to the clicked frame.
		if sig.left_clicked && is_zoomed && st.drag_mode == .None && !was_direct_drag && !in_minimap {
			idx := x_to_sample(rc, sty.pad, st.view_lo_f, st.view_hi_f, n, ctx.mouse.x)
			out.scrub_started = true
			if current != nil && current^ != idx {
				current^ = idx
				out.changed = true
			}
		}

		if sig.released || !ctx.grab_active {
			was_direct_drag = st.drag_mode != .None
			if st.scrubbing {
				st.scrubbing = false
				out.scrub_ended = true
			}
			st.drag_mode = .None
		}
	}
	out.scrubbing = st.scrubbing

	// Keyboard controls while focused (auto-pans viewport to keep playhead visible when zoomed).
	ensure_playhead_visible :: proc(st: ^Timeline_State, idx: i32, nf: f64) {
		span := st.view_hi_f - st.view_lo_f
		if span >= nf - 0.05 { return }
		fidx := f64(idx)
		if fidx < st.view_lo_f {
			st.view_lo_f = clamp(fidx, 0, max(nf - span, 0))
			st.view_hi_f = st.view_lo_f + span
		} else if fidx + 1.0 > st.view_hi_f {
			st.view_lo_f = clamp(fidx + 1.0 - span, 0, max(nf - span, 0))
			st.view_hi_f = st.view_lo_f + span
		}
	}

	if focused && n > 0 && current != nil {
		if ui.key_press(ctx, key, .Escape, 0, 0) && is_zoomed {
			st.view_lo_f = 0
			st.view_hi_f = nf
		} else if ui.key_press(ctx, key, .Left, 0, ui.Mods_Shift) {
			for i := current^ - 1; i >= 0; i -= 1 {
				if samples[i].events != {} {
					current^ = i
					out.changed = true
					ensure_playhead_visible(st, current^, nf)
					break
				}
			}
		} else if ui.key_press(ctx, key, .Right, 0, ui.Mods_Shift) {
			for i := current^ + 1; i < n; i += 1 {
				if samples[i].events != {} {
					current^ = i
					out.changed = true
					ensure_playhead_visible(st, current^, nf)
					break
				}
			}
		} else if ui.key_press(ctx, key, .Left, 0, 0) && current^ > 0 {
			current^ -= 1
			out.changed = true
			ensure_playhead_visible(st, current^, nf)
		} else if ui.key_press(ctx, key, .Right, 0, 0) && current^ < n - 1 {
			current^ += 1
			out.changed = true
			ensure_playhead_visible(st, current^, nf)
		} else if ui.key_press(ctx, key, .Home, 0, 0) && current^ != 0 {
			current^ = 0
			out.changed = true
			ensure_playhead_visible(st, current^, nf)
		} else if ui.key_press(ctx, key, .End, 0, 0) && current^ != n - 1 {
			current^ = n - 1
			out.changed = true
			ensure_playhead_visible(st, current^, nf)
		} else if ui.key_press(ctx, key, .Enter, 0, 0) || ui.key_press(ctx, key, .Space, 0, 0) {
			out.activated = true
		}
	}

	sync_int_view(st, n)
	is_zoomed = n > 1 && opts.zoomable && (st.view_hi_f - st.view_lo_f) < nf - 0.05
	minimap_h = is_zoomed ? ui.dp(ctx, 14) : ui.Px(0)

	// Hover index & cursor feedback (suppressed during viewport pan/minimap drag).
	if has_rc && n > 0 && (sig.hovering || st.drag_mode != .None) {
		inner_x := rc.x + sty.pad
		inner_w := max(rc.w - 2 * sty.pad, ui.Px(1))
		mm_top := rc.y + rc.h - sty.pad - minimap_h
		in_minimap := minimap_h > 0 && ctx.mouse.y >= mm_top - 2 && ctx.mouse.y <= rc.y + rc.h
		in_ruler := ctx.mouse.y >= rc.y && ctx.mouse.y <= rc.y + ruler_h + 2

		if st.drag_mode == .Minimap_Left || st.drag_mode == .Minimap_Right {
			ui.cursor_request(ctx, .Resize_EW)
		} else if st.drag_mode != .None {
			ui.cursor_request(ctx, .Grabbing)
			if st.drag_mode == .Scrub || st.drag_mode == .Range {
				out.hover_index = x_to_sample(rc, sty.pad, st.view_lo_f, st.view_hi_f, n, ctx.mouse.x)
			}
		} else if in_minimap && is_zoomed {
			wx0, ww := minimap_window_x(inner_x, inner_w, st.view_lo_f, st.view_hi_f, nf)
			wx1 := wx0 + ww
			edge_grab := ui.dp(ctx, 6)
			if abs(ctx.mouse.x - wx0) <= edge_grab || abs(ctx.mouse.x - wx1) <= edge_grab {
				ui.cursor_request(ctx, .Resize_EW)
			} else if ctx.mouse.x >= wx0 && ctx.mouse.x <= wx1 {
				ui.cursor_request(ctx, .Grab)
			} else {
				ui.cursor_request(ctx, .Hand)
			}
		} else {
			out.hover_index = x_to_sample(rc, sty.pad, st.view_lo_f, st.view_hi_f, n, ctx.mouse.x)
			if in_ruler || !is_zoomed {
				ui.cursor_request(ctx, .Hand)
			} else {
				ui.cursor_request(ctx, .Grab)
			}
		}
	}

	if current != nil && n > 0 { out.index = current^ }
	out.range_lo = st.range_lo
	out.range_hi = st.range_hi

	// Copy samples/tracks into frame arena for safe Draw_Proc access (zero steady-state heap).
	al := ui.frame_allocator(ctx)
	dd := new(Timeline_Draw_Data, al)
	dd.style = sty
	dd.opts = opts
	dd.view_lo_f = st.view_lo_f
	dd.view_hi_f = st.view_hi_f
	dd.current = out.index
	dd.hover_idx = out.hover_index
	dd.range_lo = st.range_lo
	dd.range_hi = st.range_hi
	dd.focused = focused
	dd.ruler_h = ruler_h
	dd.minimap_h = minimap_h
	dd.dragging_mini = st.drag_mode == .Minimap_Pan || st.drag_mode == .Minimap_Left || st.drag_mode == .Minimap_Right

	if len(samples) > 0 {
		sc := make([]Timeline_Sample, len(samples), al)
		copy(sc, samples)
		dd.samples = sc
	}
	if len(tracks) > 0 {
		tc := make([]Timeline_Track, len(tracks), al)
		for tr, ti in tracks {
			c := tr
			if len(tr.values) > 0 {
				vc := make([]f32, len(tr.values), al)
				copy(vc, tr.values)
				c.values = vc
			}
			tc[ti] = c
		}
		dd.tracks = tc
	}
	if out.hover_index >= 0 && int(out.hover_index) < len(samples) && !timeline_is_panning(st) {
		unit := len(opts.value_unit) > 0 ? opts.value_unit : "ms"
		tot := sample_total(tracks, int(out.hover_index))
		dd.hover_label = fmt.aprintf("#%d · %.2f %s", out.hover_index + 1, tot, unit, allocator = al)
	}

	h := opts.height > 0 ? opts.height : sty.height
	node := ui.custom_draw(ctx, ui.Options{
		key       = key,
		width     = ui.sizing_fill(1),
		height    = ui.sizing_fixed(h),
		clip      = .Local,
		clickable = true,
		focusable = true,
		wheel     = {.Up, .Down, .Left, .Right},
		sem       = ui.Sem_Opts{role = .Slider, label = "Frame timeline"},
	}, timeline_draw, dd)
	ui.debug_name_static(ctx, "timeline_scrubber", node, loc)
	return out
}
