package widgets

// Sibling detail pane for widgets.log_view: displays the selected Log_Line's
// multi-line detail payload (HTTP headers/body, stack trace, JSON) without
// breaking log_view's fixed-height ui.vlist rows
// (docs/design/plan-diagnostics-inspector.md §4.3).

import "core:fmt"
import "core:log"
import ui "chiib:ui"
import t "chiib:text"

// Log_Detail_Opts configures action buttons on log_detail_pane.
Log_Detail_Opts :: struct {
	show_close: bool,
	show_copy:  bool,
	height:     ui.Px, // 0 = style default
}

// Log_Detail_Outcome reports one-frame button edges from log_detail_pane.
Log_Detail_Outcome :: struct {
	closed:   bool,
	copied:   bool,
	jumped:   bool,
	jump_ref: Log_Ref,
}

// Log_Detail_Pane_Style configures colors, typography, and dimensions. Lengths are physical Px.
Log_Detail_Pane_Style :: struct {
	bg:           ui.Packed_Color,
	header_bg:    ui.Packed_Color,
	border:       ui.Packed_Color,
	border_w:     ui.Px,
	text:         ui.Packed_Color,
	dim_text:     ui.Packed_Color,
	sel_color:    ui.Packed_Color,
	sel_text:     ui.Packed_Color,
	badge_bg:     ui.Packed_Color,
	pad:          ui.Inset,
	height:       ui.Px,
	font:         t.Font_Id,
	mono_font:    t.Font_Id,
	header_size:  ui.Px,
	body_size:    ui.Px,
}

// log_detail_pane_style_themed derives a Log_Detail_Pane_Style from `theme`, scaled for `ctx`.
log_detail_pane_style_themed :: proc(ctx: ^ui.Context, theme: ^Theme) -> Log_Detail_Pane_Style {
	c := theme.colors
	mono := theme.fonts.mono != t.FONT_NONE ? theme.fonts.mono : theme.fonts.body
	return Log_Detail_Pane_Style{
		bg          = c.field,
		header_bg   = c.surface,
		border      = c.border,
		border_w    = max(ui.dp(ctx, theme.shapes.border_w), 1),
		text        = c.on_surface,
		dim_text    = c.on_surface_dim,
		sel_color   = c.selection,
		sel_text    = c.on_selection,
		badge_bg    = c.surface_raised,
		pad         = ui.dp_inset(ctx, 8, 6, 8, 6),
		height      = ui.dp(ctx, 140),
		font        = theme.fonts.body,
		mono_font   = mono,
		header_size = ui.dp(ctx, theme.text.caption),
		body_size   = ui.dp(ctx, theme.text.small),
	}
}

// log_detail_pane_style_default resolves a Log_Detail_Pane_Style from active theme/scopes.
log_detail_pane_style_default :: proc(ctx: ^ui.Context) -> Log_Detail_Pane_Style {
	theme := current_theme_ptr(ctx)
	return log_detail_pane_style_themed(ctx, theme)
}

// log_detail_visible reports whether log_detail_pane has a valid open detail payload or extension link to show.
log_detail_visible :: proc(st: ^Log_View_State, filter: ^Log_Filter_State, lines: []Log_Line) -> bool {
	if st == nil || filter == nil || !filter.detail_open { return false }
	if st.selected < 0 || int(st.selected) >= len(lines) { return false }
	ln := lines[st.selected]
	return len(ln.detail) > 0 || ln.ref.ext_id != 0
}

@(private = "file")
log_level_label :: proc(lvl: log.Level) -> string {
	switch lvl {
	case .Debug:   return "DEBUG"
	case .Info:    return "INFO"
	case .Warning: return "WARN"
	case .Error:   return "ERROR"
	case .Fatal:   return "FATAL"
	}
	return ""
}

// log_detail_pane renders a header + scrollable selectable detail body for the
// currently selected log line. Emits zero height when not visible.
log_detail_pane :: proc(
	ctx: ^ui.Context,
	key: u64,
	st: ^Log_View_State,
	filter: ^Log_Filter_State,
	lines: []Log_Line,
	opts: Log_Detail_Opts = {show_close = true, show_copy = true},
	style: Log_Detail_Pane_Style = {},
	loc := #caller_location,
) -> (out: Log_Detail_Outcome) {
	if !log_detail_visible(st, filter, lines) { return {} }
	assert(key != 0, "log_detail_pane requires a key")
	sty := merge_style(style, log_detail_pane_style_default(ctx))
	h := opts.height > 0 ? opts.height : sty.height
	ln := lines[st.selected]
	al := ui.frame_allocator(ctx)

	ui.column(ctx, ui.Options{
		key      = key,
		width    = ui.sizing_fill(1),
		height   = ui.sizing_fixed(h),
		bg       = sty.bg,
		border   = sty.border,
		border_w = sty.border_w,
		clip     = .Local,
	})
	ui.debug_name_static(ctx, "log_detail_pane", loc = loc)

	// Header strip: #line, severity, tag, Copy, Close.
	if ui.row_scope(ctx, ui.Options{
		width  = ui.sizing_fill(1),
		height = ui.sizing_fit(),
		bg     = sty.header_bg,
		pad    = ui.dp_inset(ctx, 8, 4, 8, 4),
		gap    = ui.dp(ctx, 6),
		cross  = .Center,
	}) {
		num_str := fmt.aprintf("#%d", st.selected + 1, allocator = al)
		ui.label(ctx, num_str, ui.Options{
			font       = sty.mono_font,
			font_size  = sty.header_size,
			text_color = sty.dim_text,
			wrap       = .None,
			no_select  = true,
		})
		if ln.has_level {
			ui.label(ctx, log_level_label(ln.level), ui.Options{
				font       = sty.mono_font,
				font_size  = sty.header_size,
				text_color = sty.text,
				wrap       = .None,
				no_select  = true,
			})
		}
		if len(ln.tag) > 0 {
			ui.label(ctx, ln.tag, ui.Options{
				font       = sty.mono_font,
				font_size  = sty.header_size,
				text_color = sty.dim_text,
				wrap       = .None,
				no_select  = true,
			})
		}
		ui.box(ctx, ui.Options{width = ui.sizing_fill(1), height = ui.sizing_fixed(1)})
		if ln.ref.ext_id != 0 {
			if button(ctx, ui.key_from(key, "jump"), "Inspect →", .Ghost) {
				out.jumped = true
				out.jump_ref = ln.ref
			}
		}
		if opts.show_copy && len(ln.detail) > 0 {
			if button(ctx, ui.key_from(key, "copy"), "Copy", .Ghost) {
				ui.clipboard_set(ctx, ln.detail)
				out.copied = true
			}
		}
		if opts.show_close {
			if button(ctx, ui.key_from(key, "close"), "×", .Ghost) {
				filter.detail_open = false
				out.closed = true
			}
		}
	}

	// Scrollable, selectable monospace body.
	sopts := ui.Scroll_Opts{
		key    = ui.key_from(key, "scroll"),
		width  = ui.sizing_fill(1),
		height = ui.sizing_fill(1),
		axes   = {.Y},
	}
	panel := ui.scroll_begin(ctx, sopts, &filter.detail_scroll)
	ui.selection_area_begin(ctx, ui.Options{
		key            = ui.key_from(key, "sel"),
		width          = ui.sizing_fill(1),
		height         = ui.sizing_fit(),
		pad            = sty.pad,
		sel_color      = sty.sel_color,
		sel_text_color = sty.sel_text,
	})
	ui.label(ctx, len(ln.detail) > 0 ? ln.detail : ln.text, ui.Options{
		key            = ui.key_from(key, "body"),
		width          = ui.sizing_fill(1),
		font           = sty.mono_font,
		font_size      = sty.body_size,
		text_color     = sty.text,
		sel_color      = sty.sel_color,
		sel_text_color = sty.sel_text,
		wrap           = .Word,
	})
	ui.selection_area_end(ctx)
	ui.scrollbar_thumb(ctx, sopts, &filter.detail_scroll, true)
	ui.scroll_end(ctx, sopts, &filter.detail_scroll, panel)

	ui.end(ctx)
	return out
}
