package material3

import "core:fmt"
import ui "chiib:ui"

// Top_Bar_Action describes one trailing action button in `top_bar`.
Top_Bar_Action :: struct {
	icon:      string,            // fallback glyph text when draw_icon is nil
	draw_icon: Icon_Draw_Proc, // optional vector icon draw proc
	icon_user: rawptr,
}

// Top_Bar_Scroll_Behavior selects how `top_bar` reacts to an attached `Scroll_State`.
Top_Bar_Scroll_Behavior :: enum u8 {
	None,                 // static bar (default)
	Pinned,               // stays visible; lifts tonal color when scrolled
	Enter_Always,         // slides out on scroll down, returns immediately on scroll up
	Exit_Until_Collapsed, // collapses from large 112 dp height to compact 56 dp height
}

// Top_Bar_Scroll_State holds cross-frame collapse state for `Enter_Always` /
// `Exit_Until_Collapsed` top app bars.
Top_Bar_Scroll_State :: struct {
	collapse_px:   f32,
	prev_scroll_y: f32,
	initialized:   bool,
}

// Top_Bar_Opts configures a safe-area-aware mobile top app bar.
Top_Bar_Opts :: struct {
	subtitle:        string,
	show_back:       bool,
	back_text:       string, // default "<"
	back_icon:       Icon_Draw_Proc,
	back_user:       rawptr,
	actions:         []Top_Bar_Action,
	out_action:      ^i32, // set to clicked action index (>= 0) or -1
	bg:              ui.Packed_Color,
	scroll:          ^ui.Scroll_State,
	scroll_behavior: Top_Bar_Scroll_Behavior,
	scroll_state:    ^Top_Bar_Scroll_State,
}

@(private)
Mobile_Icon_Draw :: struct {
	fn:    Icon_Draw_Proc,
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
	fn: Icon_Draw_Proc,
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
// top_bar_scope opens a composable Material 3 Top App Bar whose body holds
// custom trailing action widgets (e.g. `icon_button`, `badge`, `filter_chip`).
// Pass `back_clicked` to observe back-button taps.
@(deferred_in = top_bar_scope_end)
top_bar_scope :: proc(
	ctx: ^ui.Context,
	key: u64,
	title: string,
	opts: Top_Bar_Opts = {},
	back_clicked: ^bool = nil,
) -> bool {
	th := current_scheme(ctx)
	ins := ui.safe_insets(ctx)
	if back_clicked != nil { back_clicked^ = false }

	compact_h := f32(ui.dp(ctx, 56))
	extra_h := f32(ui.dp(ctx, 56))
	scrolled := opts.scroll != nil && opts.scroll.scroll_y > 0

	collapse: f32 = 0
	row_h := compact_h
	slide_y: f32 = 0

	if opts.scroll != nil {
		cur_y := f32(opts.scroll.scroll_y)
		switch opts.scroll_behavior {
		case .None:
		case .Pinned:
		case .Enter_Always:
			if opts.scroll_state != nil {
				st := opts.scroll_state
				if !st.initialized {
					st.prev_scroll_y = cur_y
					st.initialized = true
				}
				dy := cur_y - st.prev_scroll_y
				st.prev_scroll_y = cur_y
				if cur_y <= 0 {
					st.collapse_px = 0
				} else {
					st.collapse_px = clamp(st.collapse_px + dy, 0, compact_h)
				}
				collapse = st.collapse_px
			} else {
				collapse = clamp(cur_y, 0, compact_h)
			}
			row_h = max(compact_h - collapse, 0)
			slide_y = -collapse
		case .Exit_Until_Collapsed:
			if opts.scroll_state != nil {
				st := opts.scroll_state
				st.collapse_px = clamp(cur_y, 0, extra_h)
				st.prev_scroll_y = cur_y
				st.initialized = true
				collapse = st.collapse_px
			} else {
				collapse = clamp(cur_y, 0, extra_h)
			}
			row_h = compact_h + (extra_h - collapse)
		}
	}

	bg := opts.bg
	if bg == 0 {
		lifted := opts.scroll_behavior != .None && scrolled
		bg = lifted ? th.surface_container : th.surface
	}

	ui.column(ctx, ui.Options{
		key    = key,
		width  = ui.fill(),
		height = ui.fit(),
		bg     = bg,
		clip   = opts.scroll_behavior == .Enter_Always ? .Local : .None,
		pad    = {t = ui.Px(ins.top), l = ui.Px(ins.left), r = ui.Px(ins.right)},
	})
	ui.row(ctx, ui.Options{
		width        = ui.fill(),
		height       = ui.fixed(ui.Px(row_h)),
		pad          = ui.dp_pad_xy(ctx, 8, 0),
		gap          = ui.dp(ctx, 8),
		cross        = .Center,
		paint_offset = {0, ui.Px(slide_y)},
	})
	if opts.show_back {
		bkey := ui.key_from(key, "back")
		lbl := len(opts.back_text) > 0 ? opts.back_text : "<"
		if icon_button(ctx, bkey, .Standard, {icon = lbl, draw_icon = opts.back_icon, icon_user = opts.back_user, label = "Back", size_dp = 48}) {
			if back_clicked != nil { back_clicked^ = true }
		}
	}
	if ui.column_scope(ctx, ui.Options{width = ui.grow(), height = ui.fit(), gap = ui.dp(ctx, 2)}) {
		text(ctx, title, .Title_Large)
		if len(opts.subtitle) > 0 {
			text(ctx, opts.subtitle, .Body_Small)
		}
	}
	return true
}

top_bar_scope_end :: proc(ctx: ^ui.Context, _: u64, _: string, _: Top_Bar_Opts, _: ^bool) {
	ui.end(ctx) // row
	divider(ctx)
	ui.end(ctx) // column
}

// top_bar declares a Material 3 Top App Bar (thin wrapper over `top_bar_scope`)
// with optional back button and trailing icon actions.
top_bar :: proc(ctx: ^ui.Context, key: u64, title: string, opts: Top_Bar_Opts = {}) -> (back_clicked: bool) {
	if opts.out_action != nil { opts.out_action^ = -1 }
	if top_bar_scope(ctx, key, title, opts, &back_clicked) {
		for act, i in opts.actions {
			akey := ui.key_from_i(key, "act", u64(i))
			if icon_button(ctx, akey, .Standard, {icon = act.icon, draw_icon = act.draw_icon, icon_user = act.icon_user, size_dp = 44}) {
				if opts.out_action != nil { opts.out_action^ = i32(i) }
			}
		}
	}
	return back_clicked
}

// Bottom_Nav_Item describes one tab destination in `bottom_bar` or `nav_rail`.
Bottom_Nav_Item :: struct {
	label:     string,
	icon:      string,            // optional short glyph/symbol text
	draw_icon: Icon_Draw_Proc, // optional vector icon draw proc
	icon_user: rawptr,
	badge:     int, // > 0 displays a compact count pill
}

// bottom_bar declares a Material 3 Navigation Bar (64 dp content height +
// bottom safe area inset) with active pill indicator and >=48 dp touch targets.
// Returns true when `active^` changes.
bottom_bar :: proc(ctx: ^ui.Context, key: u64, items: []Bottom_Nav_Item, active: ^i32) -> (changed: bool) {
	if len(items) == 0 || active == nil { return false }
	th := current_scheme(ctx)
	ins := ui.safe_insets(ctx)

	if ui.column_scope(ctx, ui.Options{
		key    = key,
		width  = ui.fill(),
		height = ui.fit(),
		bg     = th.surface,
		pad    = {b = ui.Px(ins.bottom), l = ui.Px(ins.left), r = ui.Px(ins.right)},
	}) {
		divider(ctx)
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
					pill_bg := is_sel ? th.secondary_container : ui.Packed_Color(0)
					ink := is_sel ? th.primary : th.on_surface_variant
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
								text_color = th.error,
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
	draw_icon: Icon_Draw_Proc, // optional vector icon
	icon_user: rawptr,
	label:     string,            // non-empty renders an Extended FAB pill
	bg:        ui.Packed_Color,
	fg:        ui.Packed_Color,
}

// fab declares a Material 3 Floating Action Button (56 dp touch target,
// `.Raised` stacking layer). Returns true when tapped.
fab :: proc(ctx: ^ui.Context, key: u64, opts: Fab_Opts = {icon = "+"}) -> bool {
	th := current_scheme(ctx)
	sig := ui.signal(ctx, key)
	bg := opts.bg != 0 ? opts.bg : th.primary_container
	fg := opts.fg != 0 ? opts.fg : th.on_primary_container
	bg = state_layer_bg(ctx, key, bg, fg, sig)
	sh := elevation_shadow(ctx, th, sig.hovering ? .Level4 : .Level3)
	extended := len(opts.label) > 0

	node := ui.row(ctx, ui.Options{
		key         = key,
		width       = extended ? ui.fit() : ui.fixed(ui.dp(ctx, 56)),
		height      = ui.fixed(ui.dp(ctx, 56)),
		bg          = bg,
		radius      = ui.dp(ctx, 16),
		shadow      = sh.color,
		shadow_blur = sh.blur,
		shadow_dy   = sh.dy,
		pad         = extended ? ui.dp_pad_xy(ctx, 20, 0) : ui.Inset{},
		gap         = ui.dp(ctx, 8),
		justify     = .Center,
		cross       = .Center,
		layer       = .Raised,
		clickable   = true,
		focusable   = true,
	})
	ripple_attach(ctx, node, key, fg, sig)
	draw_icon_or_glyph(ctx, opts.draw_icon, opts.icon_user, opts.icon, 20, fg)
	if extended {
		ui.label(ctx, opts.label, ui.Options{font_size = ui.dp(ctx, 14), text_color = fg})
	}
	ui.end(ctx)
	return sig.left_clicked
}
