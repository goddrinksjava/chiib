package widgets

// Widget-layer text: semantic typography roles resolved from explicit options,
// widget property scopes, the active theme scope, or theme_dark().

import t "chiib:text"
import ui "chiib:ui"

// Text_Role selects a theme typography role.
Text_Role :: enum u8 { Title, Body, Small, Caption, Field }

// Text_Opts configures one text widget. Zero style fields inherit from
// widget property scopes, the active theme role, or the default theme.
// Layout/selection/semantic fields forward to ui.label.
Text_Opts :: struct {
	key: u64,
	width: ui.Sizing,
	height: ui.Sizing,
	wrap: ui.Wrap_Mode,
	max_lines: int,
	ellipsize: bool,
	text_align: ui.Align2,
	underline: bool,
	spans: []ui.Text_Span,
	no_select: bool,
	hit: ui.Hit_Mode,
	sem: ui.Sem_Opts,
	font:                 t.Font_Id,
	font_size:            ui.Px,
	text_color:           ui.Packed_Color,
	weight:               u16,
	slant:                Maybe(t.Font_Slant),
	letter_spacing:       Maybe(f32),
	line_height:          ui.Px,
	hinting:              Maybe(ui.Hinting_Mode),
	selection_color:      ui.Packed_Color,
	selection_text_color: ui.Packed_Color,
}

@(private = "file")
text_role_size_logical :: proc(theme: ^Theme, role: Text_Role) -> f32 {
	switch role {
	case .Title: return theme.text.title
	case .Body: return theme.text.body
	case .Small: return theme.text.small
	case .Caption: return theme.text.caption
	case .Field: return theme.text.field
	}
	return theme.text.body
}

@(private = "file")
text_role_color :: proc(theme: ^Theme, role: Text_Role) -> ui.Packed_Color {
	switch role {
	case .Caption: return theme.colors.on_surface_dim
	case .Title, .Body, .Small, .Field: return theme.colors.on_surface
	}
	return theme.colors.on_surface
}

// text declares a text label with semantic role typography. Explicit Text_Opts
// style fields win over property scopes, which win over the active theme, then
// theme_dark(). Returns the ui.label node index.
text :: proc(ctx: ^ui.Context, content: string, role: Text_Role = .Body, opts: Text_Opts = {}, loc := #caller_location) -> i32 {
	th := current_theme_ptr(ctx)
	ov, has_ov := active_style_overrides(ctx)

	font := opts.font != t.FONT_NONE ? opts.font : th.fonts.body
	if opts.font == t.FONT_NONE && has_ov { if v, ok := ov.font.?; ok { font = v } }

	size := opts.font_size != 0 ? opts.font_size : ui.dp(ctx, text_role_size_logical(th, role))
	if opts.font_size == 0 && has_ov { if v, ok := ov.font_size.?; ok { size = v } }

	color := opts.text_color != 0 ? opts.text_color : text_role_color(th, role)
	if opts.text_color == 0 && has_ov { if v, ok := ov.text_color.?; ok { color = v } }

	weight: Maybe(u16) = nil
	if opts.weight != 0 {
		weight = opts.weight
	} else if has_ov {
		if v, ok := ov.weight.?; ok { weight = v }
	}

	slant := opts.slant
	if slant == nil && has_ov { slant = ov.slant }

	spacing: f32 = 0
	if v, ok := opts.letter_spacing.?; ok {
		spacing = v
	} else if has_ov {
		if v, ok := ov.letter_spacing.?; ok { spacing = v }
	}

	line_height := opts.line_height
	if line_height == 0 && has_ov { if v, ok := ov.line_height.?; ok { line_height = v } }

	hinting := ui.Hinting_Mode.Default
	if v, ok := opts.hinting.?; ok {
		hinting = v
	} else if has_ov {
		if v, ok := ov.hinting.?; ok { hinting = v }
	}

	sel_color := opts.selection_color != 0 ? opts.selection_color : resolve_selection_color(ctx, 0, th)
	sel_text_color := opts.selection_text_color != 0 ? opts.selection_text_color : resolve_selection_text_color(ctx, 0, th)
	node := ui.label(ctx, content, ui.Options{
		key = opts.key,
		width = opts.width,
		height = opts.height,
		wrap = opts.wrap,
		max_lines = opts.max_lines,
		ellipsize = opts.ellipsize,
		text_align = opts.text_align,
		underline = opts.underline,
		spans = opts.spans,
		no_select = opts.no_select,
		hit = opts.hit,
		sem = opts.sem,
		font = font,
		font_size = size,
		text_color = color,
		weight = weight,
		slant = slant,
		letter_spacing = spacing,
		line_height = line_height,
		hinting = hinting,
		sel_color = sel_color,
		sel_text_color = sel_text_color,
	})
	ui.debug_name_last_static(ctx, "text", loc)
	return node
}

// text_title declares a title-role text widget.
text_title :: proc(ctx: ^ui.Context, content: string, opts: Text_Opts = {}, loc := #caller_location) -> i32 {
	return text(ctx, content, .Title, opts, loc)
}

// text_body declares a body-role text widget.
text_body :: proc(ctx: ^ui.Context, content: string, opts: Text_Opts = {}, loc := #caller_location) -> i32 {
	return text(ctx, content, .Body, opts, loc)
}

// text_small declares a small-role text widget.
text_small :: proc(ctx: ^ui.Context, content: string, opts: Text_Opts = {}, loc := #caller_location) -> i32 {
	return text(ctx, content, .Small, opts, loc)
}

// text_caption declares a caption-role text widget.
text_caption :: proc(ctx: ^ui.Context, content: string, opts: Text_Opts = {}, loc := #caller_location) -> i32 {
	return text(ctx, content, .Caption, opts, loc)
}

// text_field declares a field-role text widget.
text_field :: proc(ctx: ^ui.Context, content: string, opts: Text_Opts = {}, loc := #caller_location) -> i32 {
	return text(ctx, content, .Field, opts, loc)
}
