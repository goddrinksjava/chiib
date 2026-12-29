package widgets

// Reusable, customizable floating diagnostics overlay for both normal and
// hot-reloaded apps. Renders an optional status/error banner, live frame
// stats with a frame-time sparkline, an optional scrollable log view, and
// stays open via diagnostics_begin/diagnostics_end so callers can compose
// arbitrary custom widgets or charts inside the same panel.

import "core:fmt"
import ui "chiib:ui"
import t "chiib:text"

// Diagnostics_Anchor selects which viewport corner the diagnostics panel floats in.
Diagnostics_Anchor :: enum u8 {
	Top_Right,
	Top_Left,
	Bottom_Right,
	Bottom_Left,
}

// Diagnostics_Stats supplies optional frame/backend metrics rendered by the panel.
Diagnostics_Stats :: struct {
	show:           bool,
	fps:            f32,
	frame_ms:       f32,
	frame_history:  []f32, // optional frame-time history for the built-in sparkline
	frames_partial: u64,
	frames_full:    u64,
	frames_skipped: u64,
	tess_hits:      u64,
	tess_misses:    u64,
	backend_errors: u64,
}

// Diagnostics_Banner displays an optional status or error callout inside the panel
// (e.g. hot-reload generation/timing or compiler/init error stderr).
Diagnostics_Banner :: struct {
	text:     string,
	is_error: bool,
}

// Diagnostics_Opts configures the diagnostics overlay. Zero values select sensible defaults.
Diagnostics_Opts :: struct {
	title:       string, // defaults to "Diagnostics"
	anchor:      Diagnostics_Anchor,
	anchor_host: u64, // 0 = anchor directly to the viewport
	width:       ui.Px, // 0 = style default
	margin:      ui.Px, // 0 = style default
	layer:       ui.Layer, // .Base defaults to .Overlay
	z:           u8,       // optional local sub-order within layer
	stats:       Diagnostics_Stats,
	banner:      Diagnostics_Banner,
	logs:        []Log_Line,
	log_state:   ^Log_View_State,
	log_height:  ui.Px, // 0 = style default
	collapsed:   ^bool, // optional collapse toggle state
}

// Diagnostics_Style configures colors, typography, and backdrop blur. Lengths are physical Px.
Diagnostics_Style :: struct {
	bg:            ui.Packed_Color,
	border:        ui.Packed_Color,
	border_w:      ui.Px,
	radius:        ui.Px,
	width:         ui.Px,
	margin:        ui.Px,
	pad:           ui.Inset,
	gap:           ui.Px,
	title_text:    ui.Packed_Color,
	dim_text:      ui.Packed_Color,
	value_text:    ui.Packed_Color,
	accent:        ui.Packed_Color,
	ok_bg:         ui.Packed_Color,
	ok_border:     ui.Packed_Color,
	ok_text:       ui.Packed_Color,
	err_bg:        ui.Packed_Color,
	err_border:    ui.Packed_Color,
	err_text:      ui.Packed_Color,
	font:          t.Font_Id,
	mono_font:     t.Font_Id,
	title_size:    ui.Px,
	body_size:     ui.Px,
	spark_h:       ui.Px,
	log_h:         ui.Px,
	shadow:        ui.Packed_Color,
	shadow_blur:   ui.Px,
	shadow_dy:     ui.Px,
	backdrop_blur: ui.Px,
	backdrop_noise: f32,
}

// diagnostics_style_themed derives a Diagnostics_Style from `theme`, scaled for `ctx`.
diagnostics_style_themed :: proc(ctx: ^ui.Context, theme: ^Theme) -> Diagnostics_Style {
	c := theme.colors
	sh_col, sh_blur, sh_dy := popup_shadow(ctx, theme)
	bg, blur_px := overlay_surface_style(ctx, theme, c.surface_raised)
	mono := theme.fonts.mono != t.FONT_NONE ? theme.fonts.mono : theme.fonts.body
	return Diagnostics_Style{
		bg            = bg,
		border        = c.border_raised,
		border_w      = max(ui.dp(ctx, theme.shapes.border_w), 1),
		radius        = ui.dp(ctx, theme.shapes.radius_l),
		width         = ui.dp(ctx, 320),
		margin        = ui.dp(ctx, 12),
		pad           = ui.dp_inset(ctx, 10, 10, 10, 10),
		gap           = ui.dp(ctx, 8),
		title_text    = c.on_surface,
		dim_text      = c.on_surface_dim,
		value_text    = c.on_surface,
		accent        = c.accent,
		ok_bg         = with_alpha(c.ok, 36),
		ok_border     = with_alpha(c.ok, 140),
		ok_text       = c.ok,
		err_bg        = with_alpha(c.error, 44),
		err_border    = with_alpha(c.error, 180),
		err_text      = c.error,
		font          = theme.fonts.body,
		mono_font     = mono,
		title_size    = ui.dp(ctx, theme.text.body),
		body_size     = ui.dp(ctx, theme.text.caption),
		spark_h       = ui.dp(ctx, 44),
		log_h         = ui.dp(ctx, 130),
		shadow        = sh_col,
		shadow_blur   = sh_blur,
		shadow_dy     = sh_dy,
		backdrop_blur = blur_px,
		backdrop_noise = overlay_surface_noise(theme),
	}
}

// diagnostics_style_default resolves Diagnostics_Style from the active theme scope.
diagnostics_style_default :: proc(ctx: ^ui.Context) -> Diagnostics_Style {
	theme := current_theme_ptr(ctx)
	return diagnostics_style_themed(ctx, theme)
}

@(private = "file")
diagnostics_anchor_at :: proc(a: Diagnostics_Anchor) -> ui.Anchor_At {
	switch a {
	case .Top_Right:    return .TopRight
	case .Top_Left:     return .TopLeft
	case .Bottom_Right: return .BottomRight
	case .Bottom_Left:  return .BottomLeft
	}
	return .TopRight
}

// diagnostics_begin opens a floating diagnostics panel and renders its built-in
// header, optional banner, optional stats/sparkline, and optional log view.
// Returns true when expanded; when true, declare any custom child widgets or
// charts and finish with diagnostics_end(ctx). When collapsed, the panel closes
// itself automatically and returns false.
diagnostics_begin :: proc(
	ctx: ^ui.Context,
	key: u64,
	opts: Diagnostics_Opts = {},
	style: Diagnostics_Style = {},
	loc := #caller_location,
) -> bool {
	assert(key != 0, "diagnostics_begin requires a key")
	sty := merge_style(style, diagnostics_style_default(ctx))
	fa := ui.frame_allocator(ctx)

	title := len(opts.title) > 0 ? opts.title : "Diagnostics"
	w := opts.width > 0 ? opts.width : sty.width
	margin := opts.margin > 0 ? opts.margin : sty.margin
	layer := opts.layer != .Base ? opts.layer : ui.Layer.Overlay
	is_collapsed := opts.collapsed != nil && opts.collapsed^
	blur_active := overlay_blur_active(sty.bg, sty.backdrop_blur)

	panel_node := ui.column(ctx, ui.Options{
		key         = key,
		width       = is_collapsed ? ui.sizing_fit() : ui.sizing_fixed(w),
		height      = ui.sizing_fit(),
		pad         = sty.pad,
		gap         = sty.gap,
		bg          = blur_active ? 0 : sty.bg,
		radius      = sty.radius,
		border      = sty.border,
		border_w    = sty.border_w,
		shadow      = sty.shadow,
		shadow_blur = sty.shadow_blur,
		shadow_dy   = sty.shadow_dy,
		layer       = layer,
		z           = opts.z,
		float       = ui.Float_Spec{
			anchor      = opts.anchor_host,
			at          = diagnostics_anchor_at(opts.anchor),
			dx          = margin,
			dy          = margin,
			keep_inside = true,
			viewport    = opts.anchor_host == 0,
		},
	})
	apply_overlay_backdrop(ctx, panel_node, sty.bg, sty.backdrop_blur, sty.backdrop_noise)
	ui.debug_name_static(ctx, "diagnostics", panel_node, loc)

	// Header row: title (+ brief FPS when collapsed) + optional collapse toggle.
	if ui.row_scope(ctx, ui.Options{
		width  = is_collapsed ? ui.sizing_fit() : ui.sizing_fill(),
		height = ui.sizing_fit(),
		gap    = ui.dp(ctx, 8),
		align  = .Center,
	}) {
		hdr_text := title
		if is_collapsed && opts.stats.show {
			hdr_text = fmt.aprintf("%s · %.0f fps", title, opts.stats.fps, allocator = fa)
		}
		text(ctx, hdr_text, .Body, Text_Opts{
			font       = sty.font,
			font_size  = sty.title_size,
			text_color = opts.banner.is_error ? sty.err_text : sty.title_text,
		})
		if !is_collapsed {
			ui.box(ctx, ui.Options{width = ui.sizing_fill(), height = ui.sizing_fixed(1)})
		}
		if opts.collapsed != nil {
			tog_k := ui.key_from(key, "collapse")
			tog_lbl := is_collapsed ? "+" : "−"
			if button(ctx, tog_k, tog_lbl, .Ghost) {
				opts.collapsed^ = !opts.collapsed^
			}
		}
	}

	if is_collapsed {
		ui.end(ctx)
		return false
	}

	// Optional status / error banner.
	if len(opts.banner.text) > 0 {
		b_bg := opts.banner.is_error ? sty.err_bg : sty.ok_bg
		b_bd := opts.banner.is_error ? sty.err_border : sty.ok_border
		b_tx := opts.banner.is_error ? sty.err_text : sty.ok_text
		if ui.column_scope(ctx, ui.Options{
			width    = ui.sizing_fill(),
			height   = ui.sizing_fit(),
			pad      = ui.dp_inset(ctx, 6, 8, 6, 8),
			bg       = b_bg,
			border   = b_bd,
			border_w = 1,
			radius   = ui.dp(ctx, 4),
		}) {
			text(ctx, opts.banner.text, .Caption, Text_Opts{
				width      = ui.sizing_fill(),
				font       = sty.mono_font,
				font_size  = sty.body_size,
				text_color = b_tx,
				wrap       = .Word,
			})
		}
	}

	// Optional frame/backend stats + built-in frame-time sparkline.
	if opts.stats.show {
		if ui.row_scope(ctx, ui.Options{
			width  = ui.sizing_fill(),
			height = ui.sizing_fit(),
			gap    = ui.dp(ctx, 10),
			align  = .Center,
		}) {
			s_fps := fmt.aprintf("%.1f FPS", opts.stats.fps, allocator = fa)
			s_ms := fmt.aprintf("%.2f ms", opts.stats.frame_ms, allocator = fa)
			text(ctx, s_fps, .Caption, Text_Opts{font = sty.mono_font, font_size = sty.body_size, text_color = sty.accent})
			text(ctx, s_ms, .Caption, Text_Opts{font = sty.mono_font, font_size = sty.body_size, text_color = sty.value_text})
			ui.box(ctx, ui.Options{width = ui.sizing_fill(), height = ui.sizing_fixed(1)})
			if opts.stats.backend_errors > 0 {
				s_err := fmt.aprintf("err:%d", opts.stats.backend_errors, allocator = fa)
				text(ctx, s_err, .Caption, Text_Opts{font = sty.mono_font, font_size = sty.body_size, text_color = sty.err_text})
			}
		}
		counts := fmt.aprintf(
			"partial:%d  full:%d  skip:%d  tess:%d/%d",
			opts.stats.frames_partial,
			opts.stats.frames_full,
			opts.stats.frames_skipped,
			opts.stats.tess_hits,
			opts.stats.tess_hits + opts.stats.tess_misses,
			allocator = fa,
		)
		text(ctx, counts, .Caption, Text_Opts{
			font       = sty.mono_font,
			font_size  = sty.body_size,
			text_color = sty.dim_text,
		})
		if len(opts.stats.frame_history) >= 2 {
			if ui.column_scope(ctx, ui.Options{
				width  = ui.sizing_fill(),
				height = ui.sizing_fixed(sty.spark_h),
			}) {
				sparkline(ctx, ui.key_from(key, "frame_spark"), opts.stats.frame_history, Sparkline_Opts{
					color      = sty.accent,
					fill_alpha = 0.25,
					stroke_w   = 1.5,
					smooth     = true,
					auto_range = true,
				})
			}
		}
	}

	// Optional scrollable log view.
	if len(opts.logs) > 0 && opts.log_state != nil {
		lh := opts.log_height > 0 ? opts.log_height : sty.log_h
		if ui.column_scope(ctx, ui.Options{
			width  = ui.sizing_fill(),
			height = ui.sizing_fixed(lh),
		}) {
			log_view(ctx, ui.key_from(key, "logs"), opts.log_state, opts.logs)
		}
	}

	return true
}

// diagnostics_end closes an expanded panel opened by diagnostics_begin.
diagnostics_end :: proc(ctx: ^ui.Context) {
	ui.end(ctx)
}

// diagnostics_panel renders a self-contained diagnostics overlay with no extra
// custom children.
diagnostics_panel :: proc(
	ctx: ^ui.Context,
	key: u64,
	opts: Diagnostics_Opts = {},
	style: Diagnostics_Style = {},
) {
	if diagnostics_begin(ctx, key, opts, style) {
		diagnostics_end(ctx)
	}
}
