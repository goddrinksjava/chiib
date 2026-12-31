package widgets

// Key-value property row (`kv_row`) with wrapping non-overlapping columns and
// native multi-row selection support, plus a title+subtitle `settings_row_label`
// helper for settings/preferences cards.

import ui "chiib:ui"
import t "chiib:text"

// KV_Row_Opts configures layout and selection for `kv_row`.
KV_Row_Opts :: struct {
	key_width:  ui.Px, // 0 = 112dp (ignored when `fit_key` is true)
	fit_key:    bool,  // size the key column to its text instead of fixed `key_width`
	no_wrap:    bool,  // disable word wrapping on key and value labels
	font_size:  ui.Px, // 0 = 10.5dp
	divider:    bool,  // subtle hairline bottom rule
	mono_key:   bool,
	mono_value: bool,
	selectable: bool,  // when true and key != 0, participates in enclosing ui.selection_area
}

// kv_row declares a two-column wrapping key/value row. Both key and value wrap
// and clip locally so long keys never overlap values. Inside an enclosing
// `ui.selection_area_scope`, passing a non-zero `key` makes both columns
// selectable with `": "` inserted between key and value on copy.
kv_row :: proc(
	ctx: ^ui.Context,
	key: u64,
	k, v: string,
	opts: KV_Row_Opts = {divider = true, mono_key = true, mono_value = true, selectable = true},
	loc := #caller_location,
) {
	theme := current_theme_ptr(ctx)
	mono := theme.fonts.mono != t.FONT_NONE ? theme.fonts.mono : theme.fonts.body
	kf := opts.mono_key ? mono : theme.fonts.body
	vf := opts.mono_value ? mono : theme.fonts.body
	fs := opts.font_size > 0 ? opts.font_size : ui.dp(ctx, 10.5)
	kw := opts.key_width > 0 ? opts.key_width : ui.dp(ctx, 112)
	can_sel := opts.selectable && key != 0
	wrap_mode: ui.Wrap_Mode = opts.no_wrap ? .None : .Word

	if ui.column_scope(ctx, ui.Options{width = ui.sizing_fill(1), height = ui.sizing_fit(), gap = ui.dp(ctx, 2)}, loc) {
		if ui.row_scope(ctx, ui.Options{
			width  = ui.sizing_fill(1),
			height = ui.sizing_fit(),
			gap    = ui.dp(ctx, 8),
			cross  = .Start,
			pad    = opts.divider ? ui.dp_inset(ctx, 0, 2, 0, 2) : {},
		}) {
			if ui.row_scope(ctx, ui.Options{
				width  = opts.fit_key ? ui.sizing_fit() : ui.sizing_fixed(kw),
				height = ui.sizing_fit(),
				clip   = .Local,
			}) {
				_ = ui.label(ctx, k, ui.Options{
					key            = can_sel ? ui.key_from(key, "k") : 0,
					width          = opts.fit_key ? ui.sizing_fit() : ui.sizing_fill(1),
					font           = kf,
					font_size      = fs,
					text_color     = theme.colors.on_surface_faint,
					sel_color      = theme.colors.selection,
					sel_text_color = theme.colors.on_selection,
					wrap           = wrap_mode,
					text_sep       = ": ",
					has_text_sep   = true,
					no_select      = !can_sel,
				})
			}
			if ui.row_scope(ctx, ui.Options{
				width  = opts.no_wrap ? ui.sizing_fit() : ui.sizing_fill(1),
				height = ui.sizing_fit(),
				clip   = .Local,
			}) {
				_ = ui.label(ctx, v, ui.Options{
					key            = can_sel ? ui.key_from(key, "v") : 0,
					width          = opts.no_wrap ? ui.sizing_fit() : ui.sizing_fill(1),
					font           = vf,
					font_size      = fs,
					text_color     = theme.colors.on_surface,
					sel_color      = theme.colors.selection,
					sel_text_color = theme.colors.on_selection,
					wrap           = wrap_mode,
					no_select      = !can_sel,
				})
			}
		}
		if opts.divider {
			_ = ui.box(ctx, ui.Options{
				width  = ui.sizing_fill(1),
				height = ui.sizing_fixed(1),
				bg     = with_alpha(theme.colors.border, 70),
				hit    = .Ignore,
			})
		}
	}
}

// settings_row_label renders a filling title + optional muted wrapping subtitle
// column for settings/preferences rows (pair with a right-aligned control).
settings_row_label :: proc(ctx: ^ui.Context, title: string, subtitle: string = "", loc := #caller_location) {
	theme := current_theme_ptr(ctx)
	if ui.column_scope(ctx, ui.Options{width = ui.sizing_fill(1), height = ui.sizing_fit(), gap = ui.dp(ctx, 1)}, loc) {
		_ = ui.label(ctx, title, ui.Options{
			font       = theme.fonts.body,
			font_size  = ui.dp(ctx, 11),
			text_color = theme.colors.on_surface,
			wrap       = .None,
			no_select  = true,
		})
		if len(subtitle) > 0 {
			_ = ui.label(ctx, subtitle, ui.Options{
				width      = ui.sizing_fill(1),
				font       = theme.fonts.body,
				font_size  = ui.dp(ctx, 10),
				text_color = theme.colors.on_surface_faint,
				wrap       = .Word,
				no_select  = true,
			})
		}
	}
}
