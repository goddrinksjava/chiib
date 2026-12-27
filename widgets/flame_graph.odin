package widgets

// Interactive hierarchical flame graph widget consuming ui.Frame_Tree.profile_spans
// (docs/design/plan-diagnostics-inspector.md §4.4.2).
//
// Design:
// - Continuous f64 microsecond viewport [dom_lo, dom_hi] for 1:1 sub-pixel pan & zoom.
// - Interactive top overview minimap when zoomed in (0px-slop drag pan, click-to-jump,
//   and draggable left/right zoom-window handles).
// - Adaptive human-readable time ruler (µs / ms nice intervals).
// - Clipped bar viewport with sticky-left labels, duration suffixes, 1px sibling
//   separation, pass-color inheritance with depth shading, and filter highlighting.
// - Proportional mouse-wheel & trackpad (wheel_pixels) zoom anchored at cursor,
//   Shift+wheel / horizontal-wheel pan, Alt+wheel vertical scroll, 2D drag-pan,
//   click-to-zoom, double-click/Esc reset, and zero steady-state heap allocations.

import "core:fmt"
import "core:math"
import ui "chiib:ui"
import t "chiib:text"

// Flame_Graph_Drag_Mode tracks the active pointer gesture on a flame graph.
Flame_Graph_Drag_Mode :: enum u8 {
	None,
	Pan,           // 2D canvas drag-pan (X time when zoomed, Y depth when overflowing)
	Minimap_Pan,   // dragging the viewport thumb in the top overview minimap
	Minimap_Left,  // dragging the left handle of the minimap viewport window
	Minimap_Right, // dragging the right handle of the minimap viewport window
}

// Flame_Graph_State holds persistent zoom, scroll, and drag state.
// Reset (`st^ = {}`) when switching to a different captured frame.
Flame_Graph_State :: struct {
	zoom_span:      Maybe(i32), // nil = full frame or custom zoom; otherwise zoomed span index
	zoom_lo_us:     f64,        // manual/wheel/pan zoom domain lo (valid when custom_zoom)
	zoom_hi_us:     f64,        // manual/wheel/pan zoom domain hi
	custom_zoom:    bool,
	scroll_y:       ui.Px,
	drag_mode:      Flame_Graph_Drag_Mode,
	pan_anchor_x:   ui.Px,
	pan_anchor_y:   ui.Px,
	pan_anchor_lo:  f64,
	pan_anchor_hi:  f64,
	pan_anchor_sy:  ui.Px,
	last_click_ms:  i64,
	has_last_click: bool,
}

// Flame_Graph_Opts configures domain, filtering, zoom, and hover tooltip behavior.
Flame_Graph_Opts :: struct {
	total_us:      f64,    // 0 = auto from max(span.start_us + span.dur_us)
	filter:        string, // case-insensitive substring highlight; empty = none
	zoomable:      bool,
	hover_tooltip: bool,   // default true; false = caller draws hover UI from hover_span/hover_rect
	empty_text:    string,
	height:        ui.Px,  // 0 = fill parent
}

// Flame_Graph_Outcome reports hover, selection, and zoom edges for one frame.
Flame_Graph_Outcome :: struct {
	hover_span:        i32,     // span under pointer, -1 = none
	hover_rect:        ui.Rect, // screen rect of hovered bar when hover_span >= 0
	selected_span:     i32,     // -1 = none
	selection_changed: bool,
	zoom_changed:      bool,
	zoom_span:         i32,     // -1 = full frame
	zoom_lo_us:        f64,
	zoom_hi_us:        f64,
}

// Flame_Graph_Style configures colors, typography, and geometry. Lengths are physical Px.
Flame_Graph_Style :: struct {
	bg:               ui.Packed_Color,
	border:           ui.Packed_Color,
	empty_bg:         ui.Packed_Color,
	label_text:       ui.Packed_Color,
	dim_text:         ui.Packed_Color,
	hover_overlay:    ui.Packed_Color,
	hover_outline:    ui.Packed_Color,
	selected_outline: ui.Packed_Color,
	focus_ring:       ui.Packed_Color,
	tooltip_bg:       ui.Packed_Color,
	tooltip_border:   ui.Packed_Color,
	tooltip_text:     ui.Packed_Color,
	palette:          [8]ui.Packed_Color,
	font:             t.Font_Id,
	font_size:        ui.Px,
	border_w:         ui.Px,
	radius:           ui.Px,
	row_h:            ui.Px,
	row_gap:          ui.Px,
	pad:              ui.Px,
	min_label_w:      ui.Px,
	dim_alpha:        f32,
}

// flame_graph_style_themed derives a Flame_Graph_Style from `theme`, scaled for `ctx`.
flame_graph_style_themed :: proc(ctx: ^ui.Context, theme: ^Theme) -> Flame_Graph_Style {
	c := theme.colors
	mono := theme.fonts.mono != t.FONT_NONE ? theme.fonts.mono : theme.fonts.body
	return Flame_Graph_Style{
		bg               = c.field,
		border           = c.border,
		empty_bg         = c.surface,
		label_text       = c.on_accent,
		dim_text         = c.on_surface_dim,
		hover_overlay    = with_alpha(c.on_accent, 38),
		hover_outline    = c.on_surface,
		selected_outline = c.accent,
		focus_ring       = c.accent,
		tooltip_bg       = with_alpha(c.surface_raised, 244),
		tooltip_border   = c.border_raised,
		tooltip_text     = c.on_surface,
		palette          = c.chart_palette,
		font             = mono,
		font_size        = ui.dp(ctx, theme.text.caption),
		border_w         = max(ui.dp(ctx, theme.shapes.border_w), 1),
		radius           = ui.dp(ctx, theme.shapes.radius_s),
		row_h            = ui.dp(ctx, 22),
		row_gap          = ui.dp(ctx, 3),
		pad              = ui.dp(ctx, 6),
		min_label_w      = ui.dp(ctx, 28),
		dim_alpha        = 0.25,
	}
}

// flame_graph_style_default resolves a Flame_Graph_Style from active theme/scopes.
flame_graph_style_default :: proc(ctx: ^ui.Context) -> Flame_Graph_Style {
	theme := current_theme_ptr(ctx)
	return flame_graph_style_themed(ctx, theme)
}

// flame_graph_ideal_height returns the natural content height (in physical Px)
// needed to display `tree.profile_spans` without trailing dead space.
flame_graph_ideal_height :: proc(
	ctx: ^ui.Context,
	tree: ^ui.Frame_Tree,
	st: ^Flame_Graph_State = nil,
	style: Flame_Graph_Style = {},
) -> ui.Px {
	sty := merge_style(style, flame_graph_style_default(ctx))
	ruler_h := ui.dp(ctx, 18)
	minimap_h: ui.Px = 0
	if st != nil && (st.zoom_span != nil || st.custom_zoom) {
		minimap_h = ui.dp(ctx, 18)
	}
	if tree == nil || len(tree.profile_spans) == 0 {
		return ruler_h + sty.row_h + 2 * sty.pad
	}
	max_depth: i32 = 0
	for &sp in tree.profile_spans {
		if i32(sp.depth) > max_depth { max_depth = i32(sp.depth) }
	}
	rows := max(max_depth + 1, 1)
	row_step := sty.row_h + sty.row_gap
	return minimap_h + ruler_h + 2 * sty.pad + ui.Px(f32(rows)) * row_step + ui.dp(ctx, 4)
}

@(private = "file")
fg_pass_slot :: proc(p: ui.Profile_Pass) -> int {
	switch p {
	case .Build:   return 0
	case .Measure: return 1
	case .Solve:   return 2
	case .Emit:    return 3
	case .Render:  return 4
	case .Present: return 5
	case .User:    return 6
	}
	return 6
}

@(private = "file")
fg_span_color :: proc(spans: []ui.Profile_Span, idx: int, palette: [8]ui.Packed_Color) -> ui.Packed_Color {
	cur := idx
	pass := spans[cur].pass
	for pass == .User && spans[cur].parent >= 0 && int(spans[cur].parent) < len(spans) {
		cur = int(spans[cur].parent)
		pass = spans[cur].pass
	}
	base := palette[fg_pass_slot(pass) % len(palette)]
	depth := int(spans[idx].depth)
	if depth == 0 { return base }
	shade := clamp(f32(1.0) - f32(depth % 5) * 0.06, 0.72, 1.0)
	r := u8(clamp(f32(u32(base) & 0xFF) * shade, 0, 255))
	g := u8(clamp(f32((u32(base) >> 8) & 0xFF) * shade, 0, 255))
	b := u8(clamp(f32((u32(base) >> 16) & 0xFF) * shade, 0, 255))
	a := u8((u32(base) >> 24) & 0xFF)
	return ui.pack_srgb8(r, g, b, a)
}

@(private = "file")
fg_self_us :: proc(spans: []ui.Profile_Span, idx: int) -> u32 {
	child_sum: u64 = 0
	for i in 0 ..< len(spans) {
		if spans[i].parent == i32(idx) {
			child_sum += u64(spans[i].dur_us)
		}
	}
	dur := u64(spans[idx].dur_us)
	return dur > child_sum ? u32(dur - child_sum) : 0
}

@(private = "file")
fg_format_us :: proc(buf: []u8, us: f64) -> string {
	if us >= 10_000.0 {
		return fmt.bprintf(buf, "%.1fms", us / 1000.0)
	}
	if us >= 1_000.0 {
		return fmt.bprintf(buf, "%.2fms", us / 1000.0)
	}
	if us >= 100.0 {
		return fmt.bprintf(buf, "%.0fµs", us)
	}
	return fmt.bprintf(buf, "%.1fµs", us)
}

// fg_nice_step returns a human-readable tick interval (1, 2, 5 * 10^k) in µs.
@(private = "file")
fg_nice_step :: proc(span_us: f64, target_ticks: f64) -> f64 {
	if span_us <= 0 || target_ticks <= 0 { return 1.0 }
	return nice_num(span_us / target_ticks, true)
}

@(private = "file")
Flame_Bar_Draw :: struct {
	rect:     ui.Rect,
	vis_x:    ui.Px, // clamped left edge for sticky label
	vis_w:    ui.Px, // clamped visible width
	color:    ui.Packed_Color,
	name:     string,
	dur_us:   u32,
	selected: bool,
	hovered:  bool,
	dimmed:   bool,
}

@(private = "file")
Flame_Mini_Bar :: struct {
	x:     ui.Px,
	y:     ui.Px,
	w:     ui.Px,
	h:     ui.Px,
	color: ui.Packed_Color,
}

@(private = "file")
Flame_Draw_Payload :: struct {
	bars:           []Flame_Bar_Draw,
	mini_bars:      []Flame_Mini_Bar,
	style:          Flame_Graph_Style,
	focused:        bool,
	empty_text:     string,
	tooltip_text:   string,
	tooltip_anchor: ui.Rect,
	show_tooltip:   bool,
	minimap_h:      ui.Px,
	ruler_h:        ui.Px,
	bars_clip:      ui.Rect, // local clip rect for bars + gridlines
	content_h:      ui.Px,
	scroll_y:       ui.Px,
	max_scroll_y:   ui.Px,
	dom_lo_us:      f64,
	dom_hi_us:      f64,
	total_us:       f64,
	is_zoomed:      bool,
	dragging_mini:  bool,
}

@(private = "file")
flame_graph_draw :: proc(dl: ^ui.Draw_List, rect: ui.Rect, user: rawptr) {
	p := cast(^Flame_Draw_Payload)user
	sty := p.style
	local_rc := ui.Rect{0, 0, rect.w, rect.h}
	bg := len(p.bars) == 0 && !p.is_zoomed ? sty.empty_bg : sty.bg
	bdr := p.focused && sty.focus_ring != 0 ? sty.focus_ring : sty.border
	rad := [4]f32{f32(sty.radius), f32(sty.radius), f32(sty.radius), f32(sty.radius)}
	ui.dl_rect(dl, local_rc, ui.linear(bg), rad, bdr != 0 ? ui.linear(bdr) : {}, f32(sty.border_w))

	if len(p.bars) == 0 && !p.is_zoomed {
		if len(p.empty_text) > 0 {
			tw := ui.Px(f32(len(p.empty_text)) * f32(sty.font_size) * 0.56)
			tx := max((rect.w - tw) * 0.5, sty.pad)
			ty := max((rect.h - sty.font_size) * 0.5, sty.pad)
			ui.dl_text(dl, {tx, ty}, p.empty_text, sty.font, f32(sty.font_size), ui.linear(sty.dim_text))
		}
		return
	}

	inner_x := sty.pad
	inner_w := max(rect.w - 2 * sty.pad, 1)
	cur_y: ui.Px = 1

	// 1. Interactive Overview Minimap (shown when zoomed in).
	if p.minimap_h > 0 && p.total_us > 0 {
		mm_rc := ui.Rect{1, cur_y, max(rect.w - 2, 1), p.minimap_h}
		ui.dl_rect(dl, mm_rc, ui.linear(with_alpha(sty.empty_bg, 235)), {f32(sty.radius), f32(sty.radius), 0, 0})

		// Miniature span silhouette.
		for mb in p.mini_bars {
			ui.dl_rect(dl, {mb.x, cur_y + mb.y, mb.w, mb.h}, ui.linear(with_alpha(mb.color, 135)), {})
		}

		// Viewport window [wx0..wx1] + shaded outside veils.
		f0 := clamp(f32(p.dom_lo_us / p.total_us), 0, 1)
		f1 := clamp(f32(p.dom_hi_us / p.total_us), f0, 1)
		wx0 := inner_x + inner_w * ui.Px(f0)
		wx1 := inner_x + inner_w * ui.Px(f1)
		ww := max(wx1 - wx0, ui.Px(10))
		if wx0 + ww > inner_x + inner_w {
			wx0 = max(inner_x + inner_w - ww, inner_x)
		}
		veil := ui.linear(ui.pack_srgb8(8, 10, 16, 125))
		if wx0 > inner_x {
			ui.dl_rect(dl, {inner_x, cur_y + 1, wx0 - inner_x, p.minimap_h - 2}, veil, {})
		}
		if wx0 + ww < inner_x + inner_w {
			ui.dl_rect(dl, {wx0 + ww, cur_y + 1, (inner_x + inner_w) - (wx0 + ww), p.minimap_h - 2}, veil, {})
		}
		win_bdr := p.dragging_mini ? sty.hover_outline : sty.selected_outline
		ui.dl_rect(dl, {wx0, cur_y + 1, ww, p.minimap_h - 2}, ui.linear(with_alpha(sty.selected_outline, 34)), {2, 2, 2, 2}, ui.linear(win_bdr), 1.2)
		// Crisp left/right grip ticks.
		ui.dl_rect(dl, {wx0, cur_y + 3, 2, max(p.minimap_h - 6, 2)}, ui.linear(win_bdr), {})
		ui.dl_rect(dl, {wx0 + ww - 2, cur_y + 3, 2, max(p.minimap_h - 6, 2)}, ui.linear(win_bdr), {})

		cur_y += p.minimap_h
		ui.dl_rect(dl, {1, cur_y, max(rect.w - 2, 1), 1}, ui.linear(with_alpha(sty.border, 150)), {})
		cur_y += 1
	}

	// 2. Adaptive Time Ruler.
	ruler_y := cur_y
	if p.ruler_h > 0 && p.dom_hi_us > p.dom_lo_us {
		r_rad := p.minimap_h > 0 ? [4]f32{} : [4]f32{f32(sty.radius), f32(sty.radius), 0, 0}
		ui.dl_rect(dl, {1, ruler_y, max(rect.w - 2, 1), p.ruler_h}, ui.linear(with_alpha(sty.empty_bg, 215)), r_rad)
		ui.dl_rect(dl, {1, ruler_y + p.ruler_h, max(rect.w - 2, 1), 1}, ui.linear(with_alpha(sty.border, 150)), {})

		span_us := p.dom_hi_us - p.dom_lo_us
		target_ticks := clamp(f64(inner_w) / 86.0, 2.0, 7.0)
		step_us := fg_nice_step(span_us, target_ticks)
		first_tick := math.ceil(p.dom_lo_us / step_us) * step_us
		lbl_col := ui.linear(sty.dim_text)
		tick_col := ui.linear(with_alpha(sty.border, 170))
		grid_col := ui.linear(with_alpha(sty.border, 46))
		grid_h := max(min(p.content_h + sty.pad, p.bars_clip.h), ui.Px(0))

		last_lbl_right: ui.Px = -1000
		for t_us := first_tick; t_us <= p.dom_hi_us + step_us * 0.001; t_us += step_us {
			frac := (t_us - p.dom_lo_us) / span_us
			if frac < -0.001 || frac > 1.001 { continue }
			tx := inner_x + inner_w * ui.Px(f32(frac))
			ui.dl_rect(dl, {tx, ruler_y + p.ruler_h - 4, 1, 4}, tick_col, {})
			if grid_h > 2 && tx > inner_x + 1 && tx < inner_x + inner_w - 1 {
				ui.dl_rect(dl, {tx, p.bars_clip.y, 1, grid_h}, grid_col, {})
			}
			tbuf: [24]u8
			tstr := fg_format_us(tbuf[:], max(t_us, 0))
			est_w := ui.Px(f32(len(tstr)) * f32(sty.font_size) * 0.52)
			lx := tx + 3
			if lx + est_w > inner_x + inner_w {
				lx = max(tx - est_w - 3, inner_x)
			}
			if lx >= last_lbl_right + 6 {
				ui.dl_text(dl, {lx, ruler_y + 3}, tstr, sty.font, f32(sty.font_size) * 0.84, lbl_col)
				last_lbl_right = lx + est_w
			}
		}
	}

	// 3. Clipped Flame Bars Viewport.
	if p.bars_clip.w > 1 && p.bars_clip.h > 1 {
		ui.dl_push_clip(dl, ui.Clip_Rect{rect = p.bars_clip})
		bar_r := f32(min(sty.radius, 3))
		bar_rad := [4]f32{bar_r, bar_r, bar_r, bar_r}
		for bar in p.bars {
			col := bar.color
			if bar.dimmed {
				a := u8(clamp(f32((u32(col) >> 24) & 0xFF) * sty.dim_alpha, 0, 255))
				col = with_alpha(col, a)
			}
			outline: ui.Packed_Color = 0
			ow: ui.Px = 0
			if bar.selected {
				outline = sty.selected_outline
				ow = max(sty.border_w, 1.5)
			} else if bar.hovered {
				outline = sty.hover_outline
				ow = max(sty.border_w, 1)
			}
			ui.dl_rect(dl, bar.rect, ui.linear(col), bar_rad, outline != 0 ? ui.linear(outline) : {}, f32(ow))
			// Subtle top bevel highlight for visual crispness.
			if bar.rect.w >= 4 && !bar.dimmed {
				ui.dl_rect(dl, {bar.rect.x + 1, bar.rect.y, max(bar.rect.w - 2, 1), 1}, ui.linear(ui.pack_srgb8(255, 255, 255, 34)), {})
			}
			if bar.hovered && sty.hover_overlay != 0 {
				ui.dl_rect(dl, bar.rect, ui.linear(sty.hover_overlay), bar_rad)
			}
			if bar.vis_w >= sty.min_label_w && len(bar.name) > 0 {
				tcol := sty.label_text
				if bar.dimmed {
					a := u8(clamp(f32((u32(tcol) >> 24) & 0xFF) * max(sty.dim_alpha, 0.35), 0, 255))
					tcol = with_alpha(tcol, a)
				}
				char_w := max(f32(sty.font_size) * 0.58, 4.0)
				max_chars := max(int(f32(bar.vis_w - 8) / char_w), 1)
				ty := bar.rect.y + max((bar.rect.h - sty.font_size) * 0.5, 1)

				// Include compact duration suffix when the bar is wide enough.
				dbuf: [20]u8
				dstr := fg_format_us(dbuf[:], f64(bar.dur_us))
				need_both := len(bar.name) + 2 + len(dstr)
				if max_chars >= need_both {
					lbuf: [96]u8
					full := fmt.bprintf(lbuf[:], "%s  %s", bar.name, dstr)
					ui.dl_text(dl, {bar.vis_x + 4, ty}, full, sty.font, f32(sty.font_size), ui.linear(tcol))
				} else {
					lbl := len(bar.name) > max_chars ? bar.name[:max_chars] : bar.name
					ui.dl_text(dl, {bar.vis_x + 4, ty}, lbl, sty.font, f32(sty.font_size), ui.linear(tcol))
				}
			}
		}

		// Subtle vertical scrollbar pill when depth overflows.
		if p.max_scroll_y > 0 && p.content_h > 0 {
			track_h := p.bars_clip.h - 4
			thumb_h := max(track_h * (p.bars_clip.h / p.content_h), ui.Px(16))
			frac := clamp(f32(p.scroll_y / p.max_scroll_y), 0, 1)
			thumb_y := p.bars_clip.y + 2 + (track_h - thumb_h) * ui.Px(frac)
			ui.dl_rect(dl, {rect.w - 5, thumb_y, 3, thumb_h}, ui.linear(with_alpha(sty.dim_text, 120)), {1.5, 1.5, 1.5, 1.5})
		}

		ui.dl_pop_clip(dl)
	}

	// 4. Floating Hover Tooltip (unclipped by bar viewport, suppressed during drag).
	if p.show_tooltip && len(p.tooltip_text) > 0 {
		tw := ui.Px(f32(len(p.tooltip_text)) * f32(sty.font_size) * 0.59 + 14)
		th := sty.font_size + 10
		tx := clamp(p.tooltip_anchor.x, ui.Px(4), max(rect.w - tw - 4, ui.Px(4)))
		ty := p.tooltip_anchor.y - th - 4
		if ty < 4 { ty = p.tooltip_anchor.y + p.tooltip_anchor.h + 4 }
		if ty + th > rect.h - 2 { ty = max(rect.h - th - 2, ui.Px(4)) }
		tr := ui.Rect{tx, ty, tw, th}
		ui.dl_rect(dl, tr, ui.linear(sty.tooltip_bg), rad, ui.linear(sty.tooltip_border), f32(sty.border_w))
		ui.dl_text(dl, {tr.x + 7, tr.y + 5}, p.tooltip_text, sty.font, f32(sty.font_size), ui.linear(sty.tooltip_text))
	}
}

// flame_graph renders an interactive flame graph over `tree.profile_spans`.
flame_graph :: proc(
	ctx: ^ui.Context,
	key: u64,
	st: ^Flame_Graph_State,
	tree: ^ui.Frame_Tree,
	selected: ^i32,
	opts: Flame_Graph_Opts = {zoomable = true, hover_tooltip = true},
	style: Flame_Graph_Style = {},
	loc := #caller_location,
) -> (out: Flame_Graph_Outcome) {
	assert(key != 0, "flame_graph requires a key")
	assert(st != nil, "flame_graph requires Flame_Graph_State")
	sty := merge_style(style, flame_graph_style_default(ctx))
	out.hover_span = -1
	out.selected_span = selected != nil ? selected^ : -1
	out.zoom_span = -1

	spans: []ui.Profile_Span
	if tree != nil { spans = tree.profile_spans[:] }

	// Compute frame total_us and max depth.
	total_us := opts.total_us
	max_depth: i32 = 0
	for &sp in spans {
		end_us := f64(sp.start_us) + f64(sp.dur_us)
		if end_us > total_us { total_us = end_us }
		if i32(sp.depth) > max_depth { max_depth = i32(sp.depth) }
	}
	if total_us <= 0 { total_us = 1 }
	min_span_us := min(f64(10.0), total_us)

	// Resolve active x-domain [dom_lo, dom_hi].
	dom_lo: f64 = 0
	dom_hi: f64 = total_us
	if zs, has_z := st.zoom_span.?; has_z && zs >= 0 && int(zs) < len(spans) {
		zsp := spans[zs]
		dom_lo = f64(zsp.start_us)
		dom_hi = max(f64(zsp.start_us) + f64(zsp.dur_us), dom_lo + 1.0)
		out.zoom_span = zs
	} else {
		st.zoom_span = nil
	}
	if st.custom_zoom && st.zoom_hi_us > st.zoom_lo_us {
		dom_lo = clamp(st.zoom_lo_us, 0, total_us)
		dom_hi = clamp(st.zoom_hi_us, dom_lo + min_span_us, max(total_us, dom_lo + min_span_us))
		if dom_hi > total_us {
			dom_hi = total_us
			dom_lo = max(dom_hi - min_span_us, 0)
		}
	}

	is_zoomed := opts.zoomable && (dom_hi - dom_lo) < total_us * 0.999

	sig := ui.signal(ctx, key)
	focused := !ui.inert_has(ctx, .Keyboard) && ctx.focus_id_prev == key

	// Previous frame rect & sub-region layout.
	minimap_h := is_zoomed ? ui.dp(ctx, 18) : ui.Px(0)
	ruler_h := ui.dp(ctx, 18)
	header_h := (minimap_h > 0 ? minimap_h + 1 : 0) + ruler_h
	rc, has_rc := ui.last_rect(ctx, key)
	inner := ui.Rect{}
	minimap_rc := ui.Rect{}
	if has_rc {
		inner = ui.Rect{
			x = rc.x + sty.pad,
			y = rc.y + header_h + sty.pad,
			w = max(rc.w - 2 * sty.pad, 1),
			h = max(rc.h - header_h - 2 * sty.pad, 1),
		}
		if minimap_h > 0 {
			minimap_rc = ui.Rect{rc.x + sty.pad, rc.y + 1, inner.w, minimap_h}
		}
	}
	row_step := sty.row_h + sty.row_gap
	content_h := len(spans) > 0 ? ui.Px(f32(max_depth + 1)) * row_step : ui.Px(0)
	max_scroll_y := has_rc ? max(content_h - inner.h, 0) : 0
	st.scroll_y = clamp(st.scroll_y, 0, max_scroll_y)

	// Helper to apply zoom around a normalized pointer fraction t_ptr in [0..1].
	apply_zoom :: proc(
		st: ^Flame_Graph_State, out: ^Flame_Graph_Outcome,
		dom_lo, dom_hi: ^f64, total_us, min_span_us, t_ptr, factor: f64,
	) {
		span_w := max(dom_hi^ - dom_lo^, min_span_us)
		anchor := dom_lo^ + t_ptr * span_w
		new_w := clamp(span_w * factor, min_span_us, total_us)
		if new_w >= total_us * 0.995 {
			st.zoom_span = nil
			st.custom_zoom = false
			dom_lo^, dom_hi^ = 0, total_us
			out.zoom_span = -1
		} else {
			dom_lo^ = clamp(anchor - t_ptr * new_w, 0, max(total_us - new_w, 0))
			dom_hi^ = dom_lo^ + new_w
			st.zoom_lo_us = dom_lo^
			st.zoom_hi_us = dom_hi^
			st.custom_zoom = true
			st.zoom_span = nil
			out.zoom_span = -1
		}
		out.zoom_changed = true
	}

	// Wheel input: drain ALL matching wheel events in the same frame so trackpads
	// and high-Hz mice never queue laggy scroll inertia.
	if has_rc && sig.hovering {
		// Alt+wheel: vertical depth scroll.
		for {
			ws_v := ui.wheel_take(ctx, key, ui.Mods_Alt, ui.Mods_Alt)
			if !ws_v.claimed { break }
			if max_scroll_y > 0 {
				dy_px := ws_v.pixels ? ui.Px(ws_v.dy) : ui.Px(ws_v.dy) * row_step
				st.scroll_y = clamp(st.scroll_y + dy_px, 0, max_scroll_y)
			}
		}
		// Shift+wheel: horizontal pan when zoomed.
		if opts.zoomable && (dom_hi - dom_lo) < total_us * 0.999 {
			for {
				ws_pan := ui.wheel_take(ctx, key, ui.Mods_Shift, ui.Mods_Shift)
				if !ws_pan.claimed { break }
				span_w := dom_hi - dom_lo
				raw := ws_pan.dy != 0 ? ws_pan.dy : ws_pan.dx
				delta := ws_pan.pixels ? (f64(raw) / max(f64(inner.w), 1.0)) * span_w : f64(raw) * span_w * 0.14
				new_lo := clamp(dom_lo + delta, 0, max(total_us - span_w, 0))
				dom_lo = new_lo
				dom_hi = new_lo + span_w
				st.zoom_lo_us = dom_lo
				st.zoom_hi_us = dom_hi
				st.custom_zoom = true
				st.zoom_span = nil
				out.zoom_span = -1
				out.zoom_changed = true
			}
		}
		// Ctrl+wheel: zoom around pointer.
		if opts.zoomable {
			for {
				ws_z := ui.wheel_take(ctx, key, ui.Mods_Ctrl, ui.Mods_Ctrl)
				if !ws_z.claimed { break }
				if ws_z.dy == 0 { continue }
				t_ptr := clamp(f64((ctx.mouse.x - inner.x) / inner.w), 0, 1)
				norm := ws_z.pixels ? f64(ws_z.dy) / 48.0 : f64(ws_z.dy)
				factor := math.pow(1.22, norm)
				apply_zoom(st, &out, &dom_lo, &dom_hi, total_us, min_span_us, t_ptr, factor)
			}
		}
		// Plain wheel: horizontal dx pans; vertical dy zooms (or scrolls vertically when !zoomable).
		for {
			ws_plain := ui.wheel_take(ctx, key, 0, ui.Mods_Ctrl | ui.Mods_Shift | ui.Mods_Alt)
			if !ws_plain.claimed { break }
			if ws_plain.dx != 0 && opts.zoomable && (dom_hi - dom_lo) < total_us * 0.999 {
				span_w := dom_hi - dom_lo
				delta := ws_plain.pixels ? (f64(ws_plain.dx) / max(f64(inner.w), 1.0)) * span_w : f64(ws_plain.dx) * span_w * 0.14
				new_lo := clamp(dom_lo + delta, 0, max(total_us - span_w, 0))
				dom_lo = new_lo
				dom_hi = new_lo + span_w
				st.zoom_lo_us = dom_lo
				st.zoom_hi_us = dom_hi
				st.custom_zoom = true
				st.zoom_span = nil
				out.zoom_span = -1
				out.zoom_changed = true
			}
			if ws_plain.dy != 0 {
				if opts.zoomable {
					t_ptr := clamp(f64((ctx.mouse.x - inner.x) / inner.w), 0, 1)
					norm := ws_plain.pixels ? f64(ws_plain.dy) / 48.0 : f64(ws_plain.dy)
					factor := math.pow(1.22, norm)
					apply_zoom(st, &out, &dom_lo, &dom_hi, total_us, min_span_us, t_ptr, factor)
				} else if max_scroll_y > 0 {
					dy_px := ws_plain.pixels ? ui.Px(ws_plain.dy) : ui.Px(ws_plain.dy) * row_step
					st.scroll_y = clamp(st.scroll_y + dy_px, 0, max_scroll_y)
				}
			}
		}
	}

	is_zoomed = opts.zoomable && (dom_hi - dom_lo) < total_us * 0.999

	// Direct manipulation: minimap (0px deadzone on press) & canvas 2D pan.
	was_minimap_drag := false
	if has_rc {
		in_minimap := minimap_h > 0 && ctx.mouse.y >= minimap_rc.y && ctx.mouse.y <= minimap_rc.y + minimap_rc.h

		// Start minimap gesture immediately on press (0px deadzone).
		if ctx.press_this_frame && ctx.claimant_key == key && ctx.claimant_button == .Left && in_minimap && is_zoomed {
			ui.set_focus(ctx, key)
			f0 := clamp(f32(dom_lo / total_us), 0, 1)
			f1 := clamp(f32(dom_hi / total_us), f0, 1)
			wx0 := inner.x + inner.w * ui.Px(f0)
			wx1 := inner.x + inner.w * ui.Px(f1)
			ww := max(wx1 - wx0, ui.Px(10))
			if wx0 + ww > inner.x + inner.w { wx0 = max(inner.x + inner.w - ww, inner.x) }
			wx1 = wx0 + ww

			edge_grab := ui.dp(ctx, 6)
			if abs(ctx.mouse.x - wx0) <= edge_grab {
				st.drag_mode = .Minimap_Left
			} else if abs(ctx.mouse.x - wx1) <= edge_grab {
				st.drag_mode = .Minimap_Right
			} else {
				st.drag_mode = .Minimap_Pan
				if ctx.mouse.x < wx0 || ctx.mouse.x > wx1 {
					// Click outside thumb: center viewport immediately at pointer!
					span_w := dom_hi - dom_lo
					ptr_us := clamp(f64((ctx.mouse.x - inner.x) / inner.w), 0, 1) * total_us
					dom_lo = clamp(ptr_us - span_w * 0.5, 0, max(total_us - span_w, 0))
					dom_hi = dom_lo + span_w
					st.zoom_lo_us = dom_lo
					st.zoom_hi_us = dom_hi
					st.custom_zoom = true
					st.zoom_span = nil
					out.zoom_span = -1
					out.zoom_changed = true
				}
			}
			st.pan_anchor_x = ctx.mouse.x
			st.pan_anchor_lo = dom_lo
			st.pan_anchor_hi = dom_hi
		}

		// Middle or Right press on canvas: immediate 0px-slop pan.
		if ctx.press_this_frame && ctx.claimant_key == key && (ctx.claimant_button == .Middle || ctx.claimant_button == .Right) && (is_zoomed || max_scroll_y > 0) {
			ui.set_focus(ctx, key)
			st.drag_mode = .Pan
			st.pan_anchor_x = ctx.mouse.x
			st.pan_anchor_y = ctx.mouse.y
			st.pan_anchor_lo = dom_lo
			st.pan_anchor_hi = dom_hi
			st.pan_anchor_sy = st.scroll_y
		}

		// Left-drag on canvas: anchor on drag_started (zero jump, preserves click-to-zoom).
		if st.drag_mode == .None && sig.drag_started && (is_zoomed || max_scroll_y > 0) && !in_minimap {
			st.drag_mode = .Pan
			st.pan_anchor_x = ctx.mouse.x
			st.pan_anchor_y = ctx.mouse.y
			st.pan_anchor_lo = dom_lo
			st.pan_anchor_hi = dom_hi
			st.pan_anchor_sy = st.scroll_y
		}

		// Update active drag gesture every frame while held.
		if st.drag_mode != .None && sig.pressed {
			ui.drag_consume(ctx, key)
			switch st.drag_mode {
			case .None:
			case .Pan:
				ui.cursor_request(ctx, .Grabbing)
				if is_zoomed {
					span_w := st.pan_anchor_hi - st.pan_anchor_lo
					max_lo := max(total_us - span_w, 0)
					dx_us := -f64(ctx.mouse.x - st.pan_anchor_x) / max(f64(inner.w), 1.0) * span_w
					dom_lo = clamp(st.pan_anchor_lo + dx_us, 0, max_lo)
					dom_hi = dom_lo + span_w
					st.zoom_lo_us = dom_lo
					st.zoom_hi_us = dom_hi
					st.custom_zoom = true
					st.zoom_span = nil
					out.zoom_span = -1
					out.zoom_changed = true
				}
				if max_scroll_y > 0 {
					dy := ctx.mouse.y - st.pan_anchor_y
					st.scroll_y = clamp(st.pan_anchor_sy - dy, 0, max_scroll_y)
				}
			case .Minimap_Pan:
				ui.cursor_request(ctx, .Grabbing)
				span_w := st.pan_anchor_hi - st.pan_anchor_lo
				max_lo := max(total_us - span_w, 0)
				dx_us := f64(ctx.mouse.x - st.pan_anchor_x) / max(f64(inner.w), 1.0) * total_us
				dom_lo = clamp(st.pan_anchor_lo + dx_us, 0, max_lo)
				dom_hi = dom_lo + span_w
				st.zoom_lo_us = dom_lo
				st.zoom_hi_us = dom_hi
				st.custom_zoom = true
				st.zoom_span = nil
				out.zoom_span = -1
				out.zoom_changed = true
			case .Minimap_Left:
				ui.cursor_request(ctx, .Resize_EW)
				dx_us := f64(ctx.mouse.x - st.pan_anchor_x) / max(f64(inner.w), 1.0) * total_us
				dom_lo = clamp(st.pan_anchor_lo + dx_us, 0, max(st.pan_anchor_hi - min_span_us, 0))
				dom_hi = st.pan_anchor_hi
				if (dom_hi - dom_lo) >= total_us * 0.995 {
					st.zoom_span = nil; st.custom_zoom = false; dom_lo, dom_hi = 0, total_us
				} else {
					st.zoom_lo_us = dom_lo; st.zoom_hi_us = dom_hi; st.custom_zoom = true; st.zoom_span = nil
				}
				out.zoom_span = -1
				out.zoom_changed = true
			case .Minimap_Right:
				ui.cursor_request(ctx, .Resize_EW)
				dx_us := f64(ctx.mouse.x - st.pan_anchor_x) / max(f64(inner.w), 1.0) * total_us
				dom_lo = st.pan_anchor_lo
				dom_hi = clamp(st.pan_anchor_hi + dx_us, min(st.pan_anchor_lo + min_span_us, total_us), total_us)
				if (dom_hi - dom_lo) >= total_us * 0.995 {
					st.zoom_span = nil; st.custom_zoom = false; dom_lo, dom_hi = 0, total_us
				} else {
					st.zoom_lo_us = dom_lo; st.zoom_hi_us = dom_hi; st.custom_zoom = true; st.zoom_span = nil
				}
				out.zoom_span = -1
				out.zoom_changed = true
			}
		}

		if sig.released || !ctx.grab_active {
			was_minimap_drag = st.drag_mode == .Minimap_Pan || st.drag_mode == .Minimap_Left || st.drag_mode == .Minimap_Right
			st.drag_mode = .None
		}
	} else {
		st.drag_mode = .None
	}

	// Esc while focused: reset zoom first, then clear selection.
	if focused && ui.key_press(ctx, key, .Escape, 0, 0) {
		if st.zoom_span != nil || st.custom_zoom {
			st.zoom_span = nil
			st.custom_zoom = false
			dom_lo, dom_hi = 0, total_us
			out.zoom_span = -1
			out.zoom_changed = true
		} else if selected != nil && selected^ >= 0 {
			selected^ = -1
			out.selected_span = -1
			out.selection_changed = true
		}
	}

	// Hover hit-testing (skipped while dragging so cursor & tooltip never flicker).
	if has_rc && sig.hovering && st.drag_mode == .None {
		in_minimap := minimap_h > 0 && ctx.mouse.y >= minimap_rc.y && ctx.mouse.y <= minimap_rc.y + minimap_rc.h
		if in_minimap && is_zoomed {
			f0 := clamp(f32(dom_lo / total_us), 0, 1)
			f1 := clamp(f32(dom_hi / total_us), f0, 1)
			wx0 := inner.x + inner.w * ui.Px(f0)
			wx1 := inner.x + inner.w * ui.Px(f1)
			ww := max(wx1 - wx0, ui.Px(10))
			if wx0 + ww > inner.x + inner.w { wx0 = max(inner.x + inner.w - ww, inner.x) }
			wx1 = wx0 + ww
			edge_grab := ui.dp(ctx, 6)
			if abs(ctx.mouse.x - wx0) <= edge_grab || abs(ctx.mouse.x - wx1) <= edge_grab {
				ui.cursor_request(ctx, .Resize_EW)
			} else if ctx.mouse.x >= wx0 && ctx.mouse.x <= wx1 {
				ui.cursor_request(ctx, .Grab)
			} else {
				ui.cursor_request(ctx, .Hand)
			}
		} else if len(spans) > 0 && dom_hi > dom_lo && ctx.mouse.y >= inner.y && ctx.mouse.y <= inner.y + inner.h {
			inv_dom := 1.0 / (dom_hi - dom_lo)
			for i in 0 ..< len(spans) {
				sp := &spans[i]
				x0 := inner.x + ui.Px(f32((f64(sp.start_us) - dom_lo) * inv_dom * f64(inner.w)))
				x1 := inner.x + ui.Px(f32((f64(sp.start_us) + f64(sp.dur_us) - dom_lo) * inv_dom * f64(inner.w)))
				bx := max(x0, inner.x)
				bw := min(x1, inner.x + inner.w) - bx
				if bw < 1 { continue }
				by := inner.y + ui.Px(f32(sp.depth)) * row_step - st.scroll_y
				if by + sty.row_h < inner.y || by > inner.y + inner.h { continue }
				if ctx.mouse.x >= bx && ctx.mouse.x <= bx + bw && ctx.mouse.y >= by && ctx.mouse.y <= by + sty.row_h {
					out.hover_span = i32(i)
					out.hover_rect = {bx, by, bw, sty.row_h}
				}
			}
			if out.hover_span >= 0 {
				ui.cursor_request(ctx, .Hand)
			} else if is_zoomed {
				ui.cursor_request(ctx, .Grab)
			}
		}
	}

	// Click handling (only when not clicking inside the minimap).
	if sig.left_clicked && !was_minimap_drag {
		in_minimap := has_rc && minimap_h > 0 && ctx.mouse.y >= minimap_rc.y && ctx.mouse.y <= minimap_rc.y + minimap_rc.h
		if !in_minimap {
			ui.set_focus(ctx, key)
			is_dbl := st.has_last_click && (ctx.now_ms - st.last_click_ms) >= 0 && (ctx.now_ms - st.last_click_ms) <= 350
			st.last_click_ms = ctx.now_ms
			st.has_last_click = true
			if is_dbl && opts.zoomable {
				st.zoom_span = nil
				st.custom_zoom = false
				dom_lo, dom_hi = 0, total_us
				out.zoom_span = -1
				out.zoom_changed = true
			} else if out.hover_span >= 0 {
				if selected != nil && selected^ != out.hover_span {
					selected^ = out.hover_span
					out.selected_span = out.hover_span
					out.selection_changed = true
				}
				if opts.zoomable {
					zsp := spans[out.hover_span]
					st.zoom_span = out.hover_span
					st.custom_zoom = false
					dom_lo = f64(zsp.start_us)
					dom_hi = max(f64(zsp.start_us) + f64(zsp.dur_us), dom_lo + 1.0)
					out.zoom_span = out.hover_span
					out.zoom_changed = true
				}
			} else {
				// Plain click on empty background clears selection without discarding zoom.
				if selected != nil && selected^ >= 0 {
					selected^ = -1
					out.selected_span = -1
					out.selection_changed = true
				}
			}
		}
	}

	out.zoom_lo_us = dom_lo
	out.zoom_hi_us = dom_hi
	is_zoomed = opts.zoomable && (dom_hi - dom_lo) < total_us * 0.999
	minimap_h = is_zoomed ? ui.dp(ctx, 18) : ui.Px(0)
	header_h = (minimap_h > 0 ? minimap_h + 1 : 0) + ruler_h

	// Build frame-arena draw list payload (zero steady-state heap).
	al := ui.frame_allocator(ctx)
	payload := new(Flame_Draw_Payload, al)
	payload.style = sty
	payload.focused = focused
	payload.empty_text = len(opts.empty_text) > 0 ? opts.empty_text : "No profile spans recorded"
	payload.minimap_h = minimap_h
	payload.ruler_h = ruler_h
	payload.content_h = content_h
	payload.scroll_y = st.scroll_y
	payload.max_scroll_y = max_scroll_y
	payload.dom_lo_us = dom_lo
	payload.dom_hi_us = dom_hi
	payload.total_us = total_us
	payload.is_zoomed = is_zoomed
	payload.dragging_mini = st.drag_mode == .Minimap_Pan || st.drag_mode == .Minimap_Left || st.drag_mode == .Minimap_Right

	if has_rc {
		payload.bars_clip = ui.Rect{
			x = sty.pad,
			y = header_h + 2,
			w = max(rc.w - 2 * sty.pad, 1),
			h = max(rc.h - header_h - sty.pad - 2, 1),
		}
	}

	if has_rc && len(spans) > 0 && dom_hi > dom_lo {
		inner_w := max(rc.w - 2 * sty.pad, 1)
		inner_x_loc := sty.pad
		inner_y_loc := header_h + sty.pad
		bars := make([dynamic]Flame_Bar_Draw, 0, min(len(spans), 256), al)
		inv_dom := 1.0 / (dom_hi - dom_lo)
		sel_idx := selected != nil ? selected^ : -1
		for i in 0 ..< len(spans) {
			sp := &spans[i]
			x0 := inner_x_loc + ui.Px(f32((f64(sp.start_us) - dom_lo) * inv_dom * f64(inner_w)))
			x1 := inner_x_loc + ui.Px(f32((f64(sp.start_us) + f64(sp.dur_us) - dom_lo) * inv_dom * f64(inner_w)))
			if x1 <= inner_x_loc || x0 >= inner_x_loc + inner_w { continue }
			raw_w := x1 - x0
			if raw_w < 0.75 { continue }
			// Crisp 1px gap between adjacent sibling spans when wide enough.
			draw_w := raw_w > 2.5 ? raw_w - 1.0 : raw_w
			vis_x := max(x0, inner_x_loc)
			vis_x1 := min(x0 + draw_w, inner_x_loc + inner_w)
			vis_w := max(vis_x1 - vis_x, 0)
			by := inner_y_loc + ui.Px(f32(sp.depth)) * row_step - st.scroll_y
			if by + sty.row_h < payload.bars_clip.y || by > payload.bars_clip.y + payload.bars_clip.h { continue }
			name := ui.profile_span_name(tree, sp)
			dimmed := len(opts.filter) > 0 && !contains_fold_ascii(name, opts.filter)
			append(&bars, Flame_Bar_Draw{
				rect     = {x0, by, draw_w, sty.row_h},
				vis_x    = vis_x,
				vis_w    = vis_w,
				color    = fg_span_color(spans, i, sty.palette),
				name     = name,
				dur_us   = sp.dur_us,
				selected = i32(i) == sel_idx,
				hovered  = i32(i) == out.hover_span,
				dimmed   = dimmed,
			})
		}
		payload.bars = bars[:]

		// Miniature silhouette bars for the top overview minimap when zoomed in.
		if is_zoomed && minimap_h > 4 {
			mini := make([dynamic]Flame_Mini_Bar, 0, min(len(spans), 128), al)
			inv_tot := 1.0 / total_us
			rows_f := f32(max(max_depth + 1, 1))
			mm_inner_h := max(f32(minimap_h - 4), 2.0)
			mh := clamp(mm_inner_h / rows_f, 1.5, 4.0)
			for i in 0 ..< len(spans) {
				sp := &spans[i]
				mx0 := inner_x_loc + ui.Px(f32(f64(sp.start_us) * inv_tot * f64(inner_w)))
				mw := ui.Px(f32(f64(sp.dur_us) * inv_tot * f64(inner_w)))
				if mw < 1.0 { continue }
				my := ui.Px(2.0 + min(f32(sp.depth) * mh, mm_inner_h - mh))
				append(&mini, Flame_Mini_Bar{
					x     = mx0,
					y     = my,
					w     = mw,
					h     = ui.Px(max(mh - 0.5, 1.0)),
					color = fg_span_color(spans, i, sty.palette),
				})
			}
			payload.mini_bars = mini[:]
		}

		if opts.hover_tooltip && out.hover_span >= 0 && st.drag_mode == .None {
			hsp := &spans[out.hover_span]
			hname := ui.profile_span_name(tree, hsp)
			self_us := fg_self_us(spans, int(out.hover_span))
			pct := total_us > 0 ? (f64(hsp.dur_us) / total_us) * 100.0 : 0
			db0, db1: [20]u8
			payload.tooltip_text = fmt.aprintf(
				"%s · %s (self %s · %.1f%%)",
				hname,
				fg_format_us(db0[:], f64(hsp.dur_us)),
				fg_format_us(db1[:], f64(self_us)),
				pct,
				allocator = al,
			)
			payload.tooltip_anchor = {
				out.hover_rect.x - rc.x,
				out.hover_rect.y - rc.y,
				out.hover_rect.w,
				out.hover_rect.h,
			}
			payload.show_tooltip = true
		}
	}

	h_sz := opts.height > 0 ? ui.sizing_fixed(opts.height) : ui.sizing_fill(1)
	node := ui.custom_draw(ctx, ui.Options{
		key       = key,
		width     = ui.sizing_fill(1),
		height    = h_sz,
		clip      = .Local,
		clickable = true,
		focusable = true,
		wheel     = {.Up, .Down, .Left, .Right},
		sem       = ui.Sem_Opts{role = .Tree, label = "Profile graph"},
	}, flame_graph_draw, payload)
	ui.debug_name_static(ctx, "flame_graph", node, loc)
	return out
}
