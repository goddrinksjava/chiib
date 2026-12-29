package widgets

// Shared chart styling, Heckbert nice-tick generation, Catmull-Rom curve
// subdivision (with monotonic clamping), and frosted-glass legend overlays.

import "core:math"
import "core:mem"
import ui "chiib:ui"
import r "chiib:render"
import t "chiib:text"

// Chart_Style configures colors, typography, and overlay blur for all charts.
// Lengths are physical Px.
Chart_Style :: struct {
	bg:            ui.Packed_Color,
	grid:          ui.Packed_Color,
	axis_text:     ui.Packed_Color,
	title_text:    ui.Packed_Color,
	crosshair:     ui.Packed_Color,
	border:        ui.Packed_Color,
	legend_bg:     ui.Packed_Color,
	legend_border: ui.Packed_Color,
	legend_blur:   ui.Px,
	legend_noise:  f32,
	palette:       [8]ui.Packed_Color,
	font:          t.Font_Id,
	font_size:     ui.Px,
	title_size:    ui.Px,
	radius:        ui.Px,
	border_w:      ui.Px,
}

// Legend_Entry describes one swatch and label in a chart legend.
Legend_Entry :: struct {
	label: string,
	color: ui.Packed_Color,
}

// chart_style_themed derives a Chart_Style from `theme`, scaled for `ctx`.
chart_style_themed :: proc(ctx: ^ui.Context, theme: ^Theme) -> Chart_Style {
	c := theme.colors
	legend_bg, legend_blur := overlay_surface_style(ctx, theme, c.surface_raised)
	return Chart_Style{
		bg            = c.surface,
		grid          = with_alpha(c.border, 140),
		axis_text     = c.on_surface_faint,
		title_text    = c.on_surface,
		crosshair     = with_alpha(c.on_surface_dim, 160),
		border        = c.border,
		legend_bg     = legend_bg,
		legend_border = c.border_raised,
		legend_blur   = legend_blur,
		legend_noise  = overlay_surface_noise(theme),
		palette       = c.chart_palette,
		font          = theme.fonts.mono != t.FONT_NONE ? theme.fonts.mono : theme.fonts.body,
		font_size     = ui.dp(ctx, theme.text.caption),
		title_size    = ui.dp(ctx, theme.text.body),
		radius        = ui.dp(ctx, theme.shapes.radius_l),
		border_w      = ui.dp(ctx, theme.shapes.border_w),
	}
}

// chart_style_default resolves a Chart_Style from the active theme scope.
chart_style_default :: proc(ctx: ^ui.Context) -> Chart_Style {
	theme := current_theme_ptr(ctx)
	return chart_style_themed(ctx, theme)
}

@(private = "package")
resolve_chart_style :: proc(ctx: ^ui.Context, style: Chart_Style) -> Chart_Style {
	return merge_style(style, chart_style_default(ctx))
}

@(private = "package")
palette_color :: proc(sty: ^Chart_Style, idx: int) -> ui.Packed_Color {
	return sty.palette[idx % len(sty.palette)]
}

@(private = "package")
color_with_alpha :: proc(c: r.Color, a: f32) -> r.Color {
	out := c
	out.a = clamp(a, 0, 1)
	return out
}

// nice_num rounds `x` to a "nice" number (1, 2, 5 × 10^n). When `round` is
// true, picks the closest nice value; otherwise picks the ceiling.
@(private = "package")
nice_num :: proc(x: f64, do_round: bool) -> f64 {
	if !(x > 0) { return 1 }
	exp := math.floor(math.log10(x))
	frac := x / math.pow(10.0, exp)
	nice: f64
	if do_round {
		if frac < 1.5 {
			nice = 1
		} else if frac < 3.0 {
			nice = 2
		} else if frac < 7.0 {
			nice = 5
		} else {
			nice = 10
		}
	} else {
		if frac <= 1.0 {
			nice = 1
		} else if frac <= 2.0 {
			nice = 2
		} else if frac <= 5.0 {
			nice = 5
		} else {
			nice = 10
		}
	}
	return nice * math.pow(10.0, exp)
}

// nice_ticks computes Heckbert "nice numbers" (1, 2, 5 × 10^n) tick values
// spanning `[min_v, max_v]` into `out` and returns the number of ticks written.
nice_ticks :: proc(min_v, max_v: f64, target_count: int, out: []f64) -> int {
	if len(out) == 0 { return 0 }
	lo := min_v
	hi := max_v
	if math.is_nan(lo) || math.is_inf(lo, 0) { lo = 0 }
	if math.is_nan(hi) || math.is_inf(hi, 0) { hi = 1 }
	if hi < lo { lo, hi = hi, lo }
	if hi - lo < 1e-12 {
		out[0] = lo
		return 1
	}
	tc := max(target_count, 2)
	rng := nice_num(hi - lo, false)
	step := nice_num(rng / f64(tc - 1), true)
	if !(step > 0) {
		out[0] = lo
		return 1
	}
	nice_min := math.floor(lo / step) * step
	nice_max := math.ceil(hi / step) * step
	n := 0
	for v := nice_min; v <= nice_max + 0.5 * step && n < len(out); v += step {
		if math.abs(v) < step * 1e-9 { v = 0 }
		out[n] = v
		n += 1
	}
	return n
}

@(private = "file")
catmull_rom_core :: proc(
	pts: []ui.Vec2,
	tension: f32,
	fixed_steps: int,
	max_px_step: f32,
	max_steps: int,
	al: mem.Allocator,
	monotonic: bool,
) -> []ui.Vec2 {
	limit := fixed_steps > 0 ? fixed_steps : max_steps
	if len(pts) <= 2 || limit <= 1 {
		out := make([]ui.Vec2, len(pts), al)
		copy(out, pts)
		return out
	}
	seg_count := len(pts) - 1
	step_px := max(max_px_step, 1.0)
	est := fixed_steps > 0 ? fixed_steps : min(max_steps, 4)
	out := make([dynamic]ui.Vec2, 0, seg_count * est + 1, al)
	tau := clamp(tension, 0, 1) * 0.5
	for i in 0 ..< seg_count {
		p0 := pts[max(i - 1, 0)]
		p1 := pts[i]
		p2 := pts[i + 1]
		p3 := pts[min(i + 2, len(pts) - 1)]
		steps := fixed_steps
		if steps <= 0 {
			dx := f32(p2.x) - f32(p1.x)
			dy := f32(p2.y) - f32(p1.y)
			steps = clamp(int(math.ceil(math.sqrt(dx * dx + dy * dy) / step_px)), 1, max_steps)
		}
		append(&out, p1)
		if steps <= 1 { continue }
		y_lo := min(f32(p1.y), f32(p2.y))
		y_hi := max(f32(p1.y), f32(p2.y))
		m1x := (f32(p2.x) - f32(p0.x)) * tau
		m1y := (f32(p2.y) - f32(p0.y)) * tau
		m2x := (f32(p3.x) - f32(p1.x)) * tau
		m2y := (f32(p3.y) - f32(p1.y)) * tau
		for s in 1 ..< steps {
			tt := f32(s) / f32(steps)
			t2 := tt * tt
			t3 := t2 * tt
			h1 := 2 * t3 - 3 * t2 + 1
			h2 := -2 * t3 + 3 * t2
			h3 := t3 - 2 * t2 + tt
			h4 := t3 - t2
			x := h1 * f32(p1.x) + h2 * f32(p2.x) + h3 * m1x + h4 * m2x
			y := h1 * f32(p1.y) + h2 * f32(p2.y) + h3 * m1y + h4 * m2y
			if monotonic { y = clamp(y, y_lo, y_hi) }
			append(&out, ui.Vec2{ui.Px(x), ui.Px(y)})
		}
	}
	append(&out, pts[len(pts) - 1])
	return out[:]
}

// catmull_rom_subdivide generates a smooth polyline passing through `pts`.
// When `monotonic` is true, y coordinates along each span are clamped to the
// endpoints' [min, max] range so flat plateaus and sharp steps never overshoot.
catmull_rom_subdivide :: proc(
	pts: []ui.Vec2,
	tension: f32,
	steps: int,
	al: mem.Allocator,
	monotonic := true,
) -> []ui.Vec2 {
	return catmull_rom_core(pts, tension, steps, 0, steps, al, monotonic)
}

// catmull_rom_adaptive subdivides each segment according to its pixel length
// (targeting ~1 vertex per `max_px_step` px, clamped to [1, max_steps]),
// avoiding over-tessellation on dense charts while keeping sparse curves smooth.
catmull_rom_adaptive :: proc(
	pts: []ui.Vec2,
	tension: f32,
	max_px_step: f32,
	max_steps: int,
	al: mem.Allocator,
	monotonic := true,
) -> []ui.Vec2 {
	return catmull_rom_core(pts, tension, 0, max_px_step, max_steps, al, monotonic)
}

@(private)
draw_area_gradient :: proc(
	dl: ^ui.Draw_List,
	clip_rect: ui.Rect,
	pts: []ui.Vec2,
	base_y: ui.Px,
	grad_rect: ui.Rect,
	lin: r.Color,
	top_alpha: f32,
	al: mem.Allocator,
) {
	poly := make([dynamic]ui.Vec2, 0, len(pts) + 2, al)
	for p in pts { append(&poly, p) }
	append(&poly, ui.Vec2{pts[len(pts) - 1].x, base_y})
	append(&poly, ui.Vec2{pts[0].x, base_y})
	ui.dl_push_clip(dl, ui.Clip_Path{rect = clip_rect, pts = poly[:]})
	stops := [2]ui.Gradient_Stop{
		{offset = 0, color = color_with_alpha(lin, top_alpha)},
		{offset = 1, color = color_with_alpha(lin, 0)},
	}
	ui.dl_gradient(dl, grad_rect, ui.gradient_linear({0, 0}, {0, 1}, stops[:]))
	ui.dl_pop_clip(dl)
}

@(private)
chart_card_emit :: proc(
	ctx: ^ui.Context,
	key: u64,
	debug_name: string,
	title: string,
	canvas_key: u64,
	canvas_hit: ui.Hit_Mode,
	sty: Chart_Style,
	legend: []Legend_Entry,
	show_legend: bool,
	draw_proc: proc(dl: ^ui.Draw_List, rect: ui.Rect, user: rawptr),
	draw_data: $T,
	loc := #caller_location,
) {
	ui.column(ctx, ui.Options{
		key = key,
		width = ui.sizing_fill(1),
		height = ui.sizing_fill(1),
		bg = sty.bg,
		border = sty.border,
		border_w = sty.border_w,
		radius = sty.radius,
		pad = ui.dp_inset(ctx, 12, 10, 12, 10),
		gap = ui.dp(ctx, 6),
		clip = .Local,
	})
	ui.debug_name_static(ctx, debug_name, loc = loc)
	if title != "" {
		ui.label(ctx, title, ui.Options{
			font = sty.font,
			font_size = sty.title_size,
			text_color = sty.title_text,
			wrap = .None,
			no_select = true,
			hit = .Ignore,
		})
	}
	ui.custom_draw_val(ctx, ui.Options{
		key = canvas_key,
		width = ui.sizing_fill(1),
		height = ui.sizing_fill(1),
		hit = canvas_hit,
	}, draw_proc, draw_data)
	if show_legend && len(legend) > 0 {
		chart_legend(ctx, ui.key_from(key, "legend"), legend, sty, canvas_key)
	}
	ui.end(ctx)
}

// chart_legend renders a frosted-glass legend pill box using Theme.overlay
// backdrop blur. Zero steady-state allocations.
chart_legend :: proc(
	ctx: ^ui.Context,
	key: u64,
	entries: []Legend_Entry,
	style: Chart_Style = {},
	anchor_key: u64 = 0,
) {
	if len(entries) == 0 { return }
	sty := resolve_chart_style(ctx, style)
	opts := ui.Options{
		key = key,
		width = ui.sizing_fit(),
		height = ui.sizing_fit(),
		bg = overlay_blur_active(sty.legend_bg, sty.legend_blur) ? 0 : sty.legend_bg,
		border = sty.legend_border,
		border_w = sty.border_w,
		radius = ui.dp(ctx, 6),
		pad = ui.dp_inset(ctx, 8, 4, 8, 4),
		gap = ui.dp(ctx, 10),
		cross = .Center,
		hit = .Ignore,
	}
	if anchor_key != 0 {
		opts.z = 1
		opts.float = ui.Float_Spec{
			anchor = anchor_key,
			at = .TopRight,
			dx = ui.dp(ctx, 10),
			dy = ui.dp(ctx, 10),
			keep_inside = true,
		}
	}
	node := ui.row(ctx, opts)
	apply_overlay_backdrop(ctx, node, sty.legend_bg, sty.legend_blur, sty.legend_noise)
	dot_sz := ui.dp(ctx, 8)
	for e in entries {
		ui.row(ctx, ui.Options{
			width = ui.sizing_fit(),
			height = ui.sizing_fit(),
			gap = ui.dp(ctx, 5),
			cross = .Center,
			hit = .Ignore,
		})
		ui.box(ctx, ui.Options{
			width = ui.sizing_fixed(dot_sz),
			height = ui.sizing_fixed(dot_sz),
			bg = e.color,
			radius = dot_sz * 0.5,
			hit = .Ignore,
		})
		ui.label(ctx, e.label, ui.Options{
			font = sty.font,
			font_size = sty.font_size,
			text_color = sty.title_text,
			wrap = .None,
			no_select = true,
			hit = .Ignore,
		})
		ui.end(ctx)
	}
	ui.end(ctx)
}
