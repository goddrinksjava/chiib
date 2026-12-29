package material3

import ui "chiib:ui"
import t "chiib:text"

// Text_Opts configures one Material 3 text widget. Zero style fields inherit
// from the requested type role and the active color scheme.
Text_Opts :: struct {
	key:      u64,
	width:    ui.Sizing,
	height:   ui.Sizing,
	wrap:     ui.Wrap_Mode,
	max_lines: int,
	ellipsize: bool,
	align:    ui.Align2,
	underline: bool,
	spans:    []ui.Text_Span,
	no_select: bool,
	hit:      ui.Hit_Mode,
	sem:      ui.Sem_Opts,
	color:     ui.Packed_Color,
	font:      t.Font_Id,
	font_size: f32, // logical dp; 0 inherits role size
	weight:    u16,
}

// text declares a Material 3 text label using the active typography scale and
// color scheme.
text :: proc(
	ctx: ^ui.Context,
	content: string,
	role: Type_Role = .Body_Large,
	opts: Text_Opts = {},
	loc := #caller_location,
) -> i32 {
	typography := current_typography(ctx)
	style := typography[role]
	scheme := current_scheme(ctx)
	color := opts.color != 0 ? opts.color : scheme.on_surface
	weight := opts.weight != 0 ? opts.weight : style.weight
	font := opts.font
	if font == 0 { font = style.font }
	fsz := opts.font_size > 0 ? opts.font_size : style.font_size
	return ui.label(ctx, content, ui.Options{
		key         = opts.key,
		width       = opts.width,
		height      = opts.height,
		wrap        = opts.wrap,
		max_lines   = opts.max_lines,
		ellipsize   = opts.ellipsize,
		text_align  = opts.align,
		underline   = opts.underline,
		spans       = opts.spans,
		no_select   = opts.no_select,
		hit         = opts.hit,
		sem         = opts.sem,
		font        = font,
		font_size   = ui.dp(ctx, fsz),
		text_color  = color,
		weight      = weight,
		letter_spacing = f32(ui.dp(ctx, style.letter_spacing)),
		line_height = ui.dp(ctx, style.line_height),
	}, loc)
}

// text_style returns the resolved default style for a typography role.
text_style :: proc(role: Type_Role) -> Type_Style {
	typography := DEFAULT_TYPOGRAPHY
	return typography[role]
}

// text_title declares a Material 3 title-large label.
text_title :: proc(ctx: ^ui.Context, content: string, opts: Text_Opts = {}, loc := #caller_location) -> i32 {
	return text(ctx, content, .Title_Large, opts, loc)
}

// text_body declares a Material 3 body-large label.
text_body :: proc(ctx: ^ui.Context, content: string, opts: Text_Opts = {}, loc := #caller_location) -> i32 {
	return text(ctx, content, .Body_Large, opts, loc)
}

// text_label declares a Material 3 label-large label.
text_label :: proc(ctx: ^ui.Context, content: string, opts: Text_Opts = {}, loc := #caller_location) -> i32 {
	return text(ctx, content, .Label_Large, opts, loc)
}
