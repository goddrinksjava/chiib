package mobile

import "core:fmt"
import ui "chiib:ui"
import wdg "chiib:widgets"

// Top_Bar_Action describes one trailing action button in `top_bar`.
Top_Bar_Action :: struct {
	icon:      string,            // fallback glyph text when draw_icon is nil
	draw_icon: wdg.Icon_Draw_Proc, // optional vector icon draw proc
	icon_user: rawptr,
}

// Top_Bar_Opts configures a safe-area-aware mobile top app bar.
Top_Bar_Opts :: struct {
	subtitle:   string,
	show_back:  bool,
	back_text:  string, // default "<"
	back_icon:  wdg.Icon_Draw_Proc,
	back_user:  rawptr,
	actions:    []Top_Bar_Action,
	out_action: ^i32, // set to clicked action index (>= 0) or -1
	bg:         ui.Packed_Color,
}

@(private)
Mobile_Icon_Draw :: struct {
	fn:    wdg.Icon_Draw_Proc,
	user:  rawptr,
	color: ui.Packed_Color,
}

@(private)
mobile_icon_draw_cb :: proc(dl: ^ui.Draw_List, box: ui.Rect, user: rawptr) {
	d := cast(^Mobile_Icon_Draw)user
	if d == nil || d.fn == nil { return }
	d.fn(dl, box, ui.linear(d.color), d.user)
}

@(private)
draw_icon_or_glyph :: proc(
	ctx: ^ui.Context,
	fn: wdg.Icon_Draw_Proc,
	user: rawptr,
	glyph: string,
	size_dp: f32,
	col: ui.Packed_Color,
) {
	if fn != nil {
		sz := ui.dp(ctx, size_dp)
		ui.custom_draw_val(ctx, ui.Options{
			width  = ui.fixed(sz),
			height = ui.fixed(sz),
		}, mobile_icon_draw_cb, Mobile_Icon_Draw{fn = fn, user = user, color = col})
	} else if len(glyph) > 0 {
		ui.label(ctx, glyph, ui.Options{font_size = ui.dp(ctx, size_dp), text_color = col})
	}
}

// top_bar declares a Material 3 Top App Bar (56 dp content height + top safe
// area inset). Returns true when the back button is tapped.
top_bar :: proc(ctx: ^ui.Context, key: u64, title: string, opts: Top_Bar_Opts = {}) -> (back_clicked: bool) {
	th := wdg.current_theme(ctx)
	ins := ui.safe_insets(ctx)
	bg := opts.bg != 0 ? opts.bg : th.colors.surface
	if opts.out_action != nil { opts.out_action^ = -1 }

	if ui.column_scope(ctx, ui.Options{
		key    = key,
		width  = ui.fill(),
		height = ui.fit(),
		bg     = bg,
		pad    = {t = ui.Px(ins.top), l = ui.Px(ins.left), r = ui.Px(ins.right)},
	}) {
		if ui.row_scope(ctx, ui.Options{
			width  = ui.fill(),
			height = ui.fixed(ui.dp(ctx, 56)),
			pad    = ui.dp_pad_xy(ctx, 8, 0),
			gap    = ui.dp(ctx, 8),
			cross  = .Center,
		}) {
			if opts.show_back {
				bkey := ui.key_from(key, "back")
				lbl := len(opts.back_text) > 0 ? opts.back_text : "<"
				sig := ui.signal(ctx, bkey)
				if sig.left_clicked { back_clicked = true }
				hover_bg := ui.hovered(ctx, bkey) ? th.colors.surface_hover : ui.Packed_Color(0)
				if ui.row_scope(ctx, ui.Options{
					key       = bkey,
					width     = ui.fixed(ui.dp(ctx, 48)),
					height    = ui.fixed(ui.dp(ctx, 48)),
					bg        = hover_bg,
					radius    = ui.dp(ctx, 24),
					justify   = .Center,
					cross     = .Center,
					clickable = true,
					focusable = true,
				}) {
					draw_icon_or_glyph(ctx, opts.back_icon, opts.back_user, lbl, 18, th.colors.on_surface)
				}
			}
			if ui.column_scope(ctx, ui.Options{width = ui.grow(), height = ui.fit(), gap = ui.dp(ctx, 2)}) {
				wdg.text(ctx, title, .Title)
				if len(opts.subtitle) > 0 {
					wdg.text(ctx, opts.subtitle, .Caption)
				}
			}
			for act, i in opts.actions {
				akey := ui.key_from_i(key, "act", u64(i))
				if ui.signal(ctx, akey).left_clicked && opts.out_action != nil {
					opts.out_action^ = i32(i)
				}
				hover_bg := ui.hovered(ctx, akey) ? th.colors.surface_hover : ui.Packed_Color(0)
				if ui.row_scope(ctx, ui.Options{
					key       = akey,
					width     = ui.fixed(ui.dp(ctx, 44)),
					height    = ui.fixed(ui.dp(ctx, 44)),
					bg        = hover_bg,
					radius    = ui.dp(ctx, 22),
					justify   = .Center,
					cross     = .Center,
					clickable = true,
					focusable = true,
				}) {
					draw_icon_or_glyph(ctx, act.draw_icon, act.icon_user, act.icon, 18, th.colors.on_surface)
				}
			}
		}
		wdg.divider(ctx)
	}
	return back_clicked
}

// Bottom_Nav_Item describes one tab destination in `bottom_bar` or `nav_rail`.
Bottom_Nav_Item :: struct {
	label:     string,
	icon:      string,            // optional short glyph/symbol text
	draw_icon: wdg.Icon_Draw_Proc, // optional vector icon draw proc
	icon_user: rawptr,
	badge:     int, // > 0 displays a compact count pill
}

// bottom_bar declares a Material 3 Navigation Bar (64 dp content height +
// bottom safe area inset) with active pill indicator and >=48 dp touch targets.
// Returns true when `active^` changes.
bottom_bar :: proc(ctx: ^ui.Context, key: u64, items: []Bottom_Nav_Item, active: ^i32) -> (changed: bool) {
	if len(items) == 0 || active == nil { return false }
	th := wdg.current_theme(ctx)
	ins := ui.safe_insets(ctx)

	if ui.column_scope(ctx, ui.Options{
		key    = key,
		width  = ui.fill(),
		height = ui.fit(),
		bg     = th.colors.surface,
		pad    = {b = ui.Px(ins.bottom), l = ui.Px(ins.left), r = ui.Px(ins.right)},
	}) {
		wdg.divider(ctx)
		if ui.row_scope(ctx, ui.Options{
			width   = ui.fill(),
			height  = ui.fixed(ui.dp(ctx, 64)),
			pad     = ui.dp_pad_xy(ctx, 8, 6),
			gap     = ui.dp(ctx, 4),
			justify = .Evenly,
			cross   = .Center,
		}) {
			for item, i in items {
				ikey := ui.key_from_i(key, "nav", u64(i))
				is_sel := active^ == i32(i)
				sig := ui.signal(ctx, ikey)
				if sig.left_clicked && !is_sel {
					active^ = i32(i)
					changed = true
					is_sel = true
				}
				if ui.column_scope(ctx, ui.Options{
					key       = ikey,
					width     = ui.grow(),
					height    = ui.fixed(ui.dp(ctx, 52)),
					justify   = .Center,
					cross     = .Center,
					gap       = ui.dp(ctx, 4),
					clickable = true,
					focusable = true,
				}) {
					pill_bg := is_sel ? th.colors.surface_selected : ui.Packed_Color(0)
					ink := is_sel ? th.colors.accent : th.colors.on_surface_dim
					if ui.row_scope(ctx, ui.Options{
						width   = ui.fixed(ui.dp(ctx, 64)),
						height  = ui.fixed(ui.dp(ctx, 28)),
						bg      = pill_bg,
						radius  = ui.dp(ctx, 14),
						justify = .Center,
						cross   = .Center,
						gap     = ui.dp(ctx, 4),
					}) {
						glyph := len(item.icon) > 0 ? item.icon : (len(item.label) > 0 ? item.label[:1] : "")
						draw_icon_or_glyph(ctx, item.draw_icon, item.icon_user, glyph, 16, ink)
						if item.badge > 0 {
							ui.label(ctx, fmt.tprintf("%d", item.badge), ui.Options{
								font_size  = ui.dp(ctx, 10),
								text_color = th.colors.error,
							})
						}
					}
					ui.label(ctx, item.label, ui.Options{
						font_size  = ui.dp(ctx, 11),
						text_color = ink,
					})
				}
			}
		}
	}
	return changed
}

// Fab_Opts configures a Floating Action Button.
Fab_Opts :: struct {
	icon:      string,            // e.g. "+"
	draw_icon: wdg.Icon_Draw_Proc, // optional vector icon
	icon_user: rawptr,
	label:     string,            // non-empty renders an Extended FAB pill
	bg:        ui.Packed_Color,
	fg:        ui.Packed_Color,
}

// fab declares a Material 3 Floating Action Button (56 dp touch target,
// `.Raised` stacking layer). Returns true when tapped.
fab :: proc(ctx: ^ui.Context, key: u64, opts: Fab_Opts = {icon = "+"}) -> bool {
	th := wdg.current_theme(ctx)
	sig := ui.signal(ctx, key)
	bg := opts.bg != 0 ? opts.bg : th.colors.accent
	fg := opts.fg != 0 ? opts.fg : th.colors.on_accent
	extended := len(opts.label) > 0

	if ui.row_scope(ctx, ui.Options{
		key       = key,
		width     = extended ? ui.fit() : ui.fixed(ui.dp(ctx, 56)),
		height    = ui.fixed(ui.dp(ctx, 56)),
		bg        = bg,
		radius    = ui.dp(ctx, 16),
		pad       = extended ? ui.dp_pad_xy(ctx, 20, 0) : ui.Inset{},
		gap       = ui.dp(ctx, 8),
		justify   = .Center,
		cross     = .Center,
		layer     = .Raised,
		clickable = true,
		focusable = true,
	}) {
		draw_icon_or_glyph(ctx, opts.draw_icon, opts.icon_user, opts.icon, 20, fg)
		if extended {
			ui.label(ctx, opts.label, ui.Options{font_size = ui.dp(ctx, 14), text_color = fg})
		}
	}
	return sig.left_clicked
}
