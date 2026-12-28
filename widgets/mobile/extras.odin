package mobile

import "core:fmt"
import "core:mem"
import "core:strings"
import ui "chiib:ui"
import wdg "chiib:widgets"

// Snackbar_State holds one active transient bottom notification banner.
Snackbar_State :: struct {
	allocator:    mem.Allocator,
	active:       bool,
	message:      string,
	action_label: string,
	expires_ms:   i64,
}

// snackbar_destroy frees owned strings in `st`.
snackbar_destroy :: proc(st: ^Snackbar_State) {
	if st == nil { return }
	al := st.allocator.procedure != nil ? st.allocator : context.allocator
	delete(st.message, al)
	delete(st.action_label, al)
	st^ = {}
}

// snackbar_show displays `message` (with optional `action_label`) for `ttl_ms`.
snackbar_show :: proc(
	st: ^Snackbar_State,
	now_ms: i64,
	message: string,
	action_label := "",
	ttl_ms: i64 = 3500,
	allocator := context.allocator,
) {
	if st == nil { return }
	snackbar_destroy(st)
	st.allocator = allocator
	st.active = true
	st.message = strings.clone(message, allocator)
	if len(action_label) > 0 { st.action_label = strings.clone(action_label, allocator) }
	st.expires_ms = now_ms + (ttl_ms > 0 ? ttl_ms : 3500)
}

// snackbar declares a Material 3 bottom snackbar on `.Toast` layer, respecting
// bottom safe area and scheduling `ui.wake` only until expiry (0 Hz when idle).
// Returns true when the optional action button is tapped.
snackbar :: proc(ctx: ^ui.Context, key: u64, st: ^Snackbar_State, bottom_offset_dp: f32 = 16) -> (action_clicked: bool) {
	if st == nil || !st.active { return false }
	if ctx.now_ms >= st.expires_ms {
		st.active = false
		return false
	}
	ui.wake(ctx, st.expires_ms)

	th := wdg.current_theme(ctx)
	ins := ui.safe_insets(ctx)
	act_key := ui.key_from(key, "act")

	if ui.column_scope(ctx, ui.Options{
		width   = ui.fixed(ctx.avail.x),
		height  = ui.fixed(ctx.avail.y),
		layer   = .Toast,
		justify = .End,
		cross   = .Center,
		pad     = {
			l = max(ui.dp(ctx, 16), ui.Px(ins.left)),
			r = max(ui.dp(ctx, 16), ui.Px(ins.right)),
			b = ui.dp(ctx, bottom_offset_dp) + ui.Px(ins.bottom),
		},
	}) {
		if ui.row_scope(ctx, ui.Options{
			key       = key,
			width     = ui.fill(),
			height    = ui.fixed(ui.dp(ctx, 48)),
			bg        = th.colors.surface_raised,
			border    = th.colors.border_raised,
			border_w  = ui.dp(ctx, 1),
			radius    = ui.dp(ctx, 10),
			pad       = ui.dp_pad_xy(ctx, 16, 0),
			gap       = ui.dp(ctx, 12),
			cross     = .Center,
			clickable = true,
		}) {
			ui.label(ctx, st.message, ui.Options{
				width      = ui.grow(),
				font_size  = ui.dp(ctx, 14),
				text_color = th.colors.on_surface,
			})
			if len(st.action_label) > 0 {
				if ui.signal(ctx, act_key).left_clicked {
					action_clicked = true
					st.active = false
				}
				if ui.row_scope(ctx, ui.Options{
					key       = act_key,
					width     = ui.fit(),
					height    = ui.fixed(ui.dp(ctx, 36)),
					pad       = ui.dp_pad_xy(ctx, 8, 0),
					justify   = .Center,
					cross     = .Center,
					clickable = true,
				}) {
					ui.label(ctx, st.action_label, ui.Options{
						font_size  = ui.dp(ctx, 14),
						text_color = th.colors.accent,
					})
				}
			}
		}
	}
	return action_clicked
}

// Dialog_Result reports the user action on `alert_dialog`.
Dialog_Result :: enum u8 {
	None,
	Confirmed,
	Cancelled,
}

// alert_dialog declares a Material 3 modal dialog with title, body message,
// cancel/confirm buttons, and automatic `ui.back_take` cancellation.
alert_dialog :: proc(
	ctx: ^ui.Context,
	key: u64,
	open: ^bool,
	title, message: string,
	confirm_label := "OK",
	cancel_label := "Cancel",
	destructive := false,
) -> Dialog_Result {
	if open == nil || !open^ { return .None }
	th := wdg.current_theme(ctx)
	scrim_key := ui.key_from(key, "scrim")
	cancel_key := ui.key_from(key, "cancel")
	confirm_key := ui.key_from(key, "confirm")

	if ui.back_take(ctx) || ui.key_take(ctx, .Escape, 0, 0) || ui.signal(ctx, scrim_key).left_clicked {
		open^ = false
		return .Cancelled
	}

	res := Dialog_Result.None
	if ui.column_scope(ctx, ui.Options{
		key       = scrim_key,
		width     = ui.fixed(ctx.avail.x),
		height    = ui.fixed(ctx.avail.y),
		bg        = ui.rgba(0, 0, 0, 150),
		layer     = .Modal,
		justify   = .Center,
		cross     = .Center,
		pad       = ui.dp_pad(ctx, 24),
		clickable = true,
	}) {
		card_w := min(f32(ctx.avail.x) - f32(ui.dp(ctx, 48)), f32(ui.dp(ctx, 340)))
		if ui.column_scope(ctx, ui.Options{
			key       = key,
			width     = ui.fixed(ui.Px(card_w)),
			height    = ui.fit(),
			bg        = th.colors.surface_raised,
			radius    = ui.dp(ctx, 24),
			pad       = ui.dp_pad(ctx, 24),
			gap       = ui.dp(ctx, 16),
			clickable = true,
		}) {
			wdg.text(ctx, title, .Title)
			if len(message) > 0 { wdg.text(ctx, message) }
			if ui.row_scope(ctx, ui.Options{width = ui.fill(), height = ui.fit(), justify = .End, gap = ui.dp(ctx, 8)}) {
				if len(cancel_label) > 0 && wdg.button(ctx, cancel_key, cancel_label, .Ghost) {
					open^ = false
					res = .Cancelled
				}
				v := destructive ? wdg.Button_Variant.Danger : wdg.Button_Variant.Primary
				if wdg.button(ctx, confirm_key, confirm_label, v) {
					open^ = false
					res = .Confirmed
				}
			}
		}
	}
	return res
}

// List_Tile_Opts configures a touch-friendly Material 3 list tile (56–72 dp).
List_Tile_Opts :: struct {
	title:         string,
	subtitle:      string,
	leading_badge: string, // optional circular avatar/icon text
	trailing_text: string,
	selected:      bool,
	show_divider:  bool,
}

// list_tile declares a 56–72 dp touch-friendly mobile list row. Returns true
// when tapped.
list_tile :: proc(ctx: ^ui.Context, key: u64, opts: List_Tile_Opts) -> bool {
	th := wdg.current_theme(ctx)
	sig := ui.signal(ctx, key)
	bg := opts.selected ? th.colors.surface_selected : (ui.hovered(ctx, key) ? th.colors.surface_hover : ui.Packed_Color(0))
	h := len(opts.subtitle) > 0 ? ui.dp(ctx, 68) : ui.dp(ctx, 56)

	if ui.column_scope(ctx, ui.Options{width = ui.fill(), height = ui.fit()}) {
		if ui.row_scope(ctx, ui.Options{
			key       = key,
			width     = ui.fill(),
			height    = ui.fixed(h),
			bg        = bg,
			pad       = ui.dp_pad_xy(ctx, 16, 8),
			gap       = ui.dp(ctx, 14),
			cross     = .Center,
			clickable = true,
			focusable = true,
		}) {
			if len(opts.leading_badge) > 0 {
				if ui.row_scope(ctx, ui.Options{
					width   = ui.fixed(ui.dp(ctx, 40)),
					height  = ui.fixed(ui.dp(ctx, 40)),
					bg      = th.colors.surface_selected,
					radius  = ui.dp(ctx, 20),
					justify = .Center,
					cross   = .Center,
				}) {
					ui.label(ctx, opts.leading_badge, ui.Options{
						font_size  = ui.dp(ctx, 14),
						text_color = th.colors.accent,
					})
				}
			}
			if ui.column_scope(ctx, ui.Options{width = ui.grow(), height = ui.fit(), gap = ui.dp(ctx, 2)}) {
				wdg.text(ctx, opts.title)
				if len(opts.subtitle) > 0 { wdg.text(ctx, opts.subtitle, .Caption) }
			}
			if len(opts.trailing_text) > 0 {
				wdg.text(ctx, opts.trailing_text, .Caption)
			}
		}
		if opts.show_divider { wdg.divider(ctx) }
	}
	return sig.left_clicked
}

// picker declares a touch-friendly scrollable option picker (48 dp rows) with
// highlighted selection. Returns true when `selected^` changes.
picker :: proc(
	ctx: ^ui.Context,
	key: u64,
	options: []string,
	selected: ^i32,
	scroll_st: ^ui.Scroll_State,
	visible_rows: int = 5,
) -> (changed: bool) {
	if len(options) == 0 || selected == nil || scroll_st == nil { return false }
	th := wdg.current_theme(ctx)
	rows := max(visible_rows, 3)
	row_h := ui.dp(ctx, 48)
	box_h := ui.Px(f32(row_h) * f32(rows))

	if ui.column_scope(ctx, ui.Options{
		key      = key,
		width    = ui.fill(),
		height   = ui.fixed(box_h),
		bg       = th.colors.surface,
		border   = th.colors.border,
		border_w = ui.dp(ctx, 1),
		radius   = ui.dp(ctx, 12),
		clip     = .Local,
	}) {
		if ui.scroll_scope(ctx, {key = ui.key_from(key, "sc"), width = ui.fill(), height = ui.fill(), thumbs = {.Y}}, scroll_st) {
			for opt, i in options {
				ikey := ui.key_from_i(key, "opt", u64(i))
				is_sel := selected^ == i32(i)
				if ui.signal(ctx, ikey).left_clicked && !is_sel {
					selected^ = i32(i)
					changed = true
					is_sel = true
				}
				if ui.row_scope(ctx, ui.Options{
					key       = ikey,
					width     = ui.fill(),
					height    = ui.fixed(row_h),
					bg        = is_sel ? th.colors.surface_selected : ui.Packed_Color(0),
					justify   = .Center,
					cross     = .Center,
					clickable = true,
				}) {
					ui.label(ctx, opt, ui.Options{
						font_size  = ui.dp(ctx, 15),
						text_color = is_sel ? th.colors.accent : th.colors.on_surface,
					})
				}
			}
		}
	}
	return changed
}

// segmented_buttons declares a Material 3 pill-outlined segmented button bar
// (>=44 dp touch height). Returns true when `selected^` changes.
segmented_buttons :: proc(ctx: ^ui.Context, key: u64, labels: []string, selected: ^i32) -> (changed: bool) {
	if len(labels) == 0 || selected == nil { return false }
	th := wdg.current_theme(ctx)
	if ui.row_scope(ctx, ui.Options{
		key      = key,
		width    = ui.fill(),
		height   = ui.fixed(ui.dp(ctx, 44)),
		border   = th.colors.border,
		border_w = ui.dp(ctx, 1),
		radius   = ui.dp(ctx, 22),
		clip     = .Local,
	}) {
		for lbl, i in labels {
			ikey := ui.key_from_i(key, "seg", u64(i))
			is_sel := selected^ == i32(i)
			if ui.signal(ctx, ikey).left_clicked && !is_sel {
				selected^ = i32(i)
				changed = true
				is_sel = true
			}
			if i > 0 { wdg.divider(ctx, true) }
			if ui.row_scope(ctx, ui.Options{
				key       = ikey,
				width     = ui.grow(),
				height    = ui.fill(),
				bg        = is_sel ? th.colors.surface_selected : ui.Packed_Color(0),
				justify   = .Center,
				cross     = .Center,
				clickable = true,
				focusable = true,
			}) {
				txt := is_sel ? fmt.tprintf("✓ %s", lbl) : lbl
				ui.label(ctx, txt, ui.Options{
					font_size  = ui.dp(ctx, 13),
					text_color = is_sel ? th.colors.accent : th.colors.on_surface,
				})
			}
		}
	}
	return changed
}

// nav_rail declares an adaptive vertical Navigation Rail (80 dp wide, left
// safe-area aware) for landscape phones and tablets. Returns true when
// `active^` changes.
nav_rail :: proc(ctx: ^ui.Context, key: u64, items: []Bottom_Nav_Item, active: ^i32) -> (changed: bool) {
	if len(items) == 0 || active == nil { return false }
	th := wdg.current_theme(ctx)
	ins := ui.safe_insets(ctx)

	if ui.row_scope(ctx, ui.Options{
		key    = key,
		width  = ui.fit(),
		height = ui.fill(),
		bg     = th.colors.surface,
		pad    = {l = ui.Px(ins.left), t = ui.Px(ins.top), b = ui.Px(ins.bottom)},
	}) {
		if ui.column_scope(ctx, ui.Options{
			width  = ui.fixed(ui.dp(ctx, 80)),
			height = ui.fill(),
			pad    = ui.dp_pad_xy(ctx, 8, 12),
			gap    = ui.dp(ctx, 12),
			cross  = .Center,
		}) {
			for item, i in items {
				ikey := ui.key_from_i(key, "rail", u64(i))
				is_sel := active^ == i32(i)
				if ui.signal(ctx, ikey).left_clicked && !is_sel {
					active^ = i32(i)
					changed = true
					is_sel = true
				}
				if ui.column_scope(ctx, ui.Options{
					key       = ikey,
					width     = ui.fill(),
					height    = ui.fixed(ui.dp(ctx, 56)),
					justify   = .Center,
					cross     = .Center,
					gap       = ui.dp(ctx, 4),
					clickable = true,
					focusable = true,
				}) {
					ink := is_sel ? th.colors.accent : th.colors.on_surface_dim
					if ui.row_scope(ctx, ui.Options{
						width   = ui.fixed(ui.dp(ctx, 56)),
						height  = ui.fixed(ui.dp(ctx, 32)),
						bg      = is_sel ? th.colors.surface_selected : ui.Packed_Color(0),
						radius  = ui.dp(ctx, 16),
						justify = .Center,
						cross   = .Center,
					}) {
						glyph := len(item.icon) > 0 ? item.icon : (len(item.label) > 0 ? item.label[:1] : "")
						draw_icon_or_glyph(ctx, item.draw_icon, item.icon_user, glyph, 16, ink)
					}
					ui.label(ctx, item.label, ui.Options{font_size = ui.dp(ctx, 11), text_color = ink})
				}
			}
		}
		wdg.divider(ctx, true)
	}
	return changed
}

// search_bar declares a Material 3 pill search bar (48 dp height) with an
// optional leading search icon, embedded `wdg.text_input`, and a clear button
// when non-empty. Returns `(changed, submitted)`.
search_bar :: proc(
	ctx: ^ui.Context,
	key: u64,
	placeholder: string,
	st: ^wdg.Text_Input_State,
	search_icon: wdg.Icon_Draw_Proc = nil,
	search_user: rawptr = nil,
	clear_icon: wdg.Icon_Draw_Proc = nil,
	clear_user: rawptr = nil,
) -> (changed, submitted: bool) {
	if st == nil { return false, false }
	th := wdg.current_theme(ctx)
	if ui.row_scope(ctx, ui.Options{
		key      = key,
		width    = ui.fill(),
		height   = ui.fixed(ui.dp(ctx, 48)),
		bg       = th.colors.field,
		border   = th.colors.border,
		border_w = ui.dp(ctx, 1),
		radius   = ui.dp(ctx, 24),
		pad      = ui.dp_pad_xy(ctx, 14, 0),
		gap      = ui.dp(ctx, 8),
		cross    = .Center,
	}) {
		draw_icon_or_glyph(ctx, search_icon, search_user, "Q", 16, th.colors.on_surface_dim)
		res := wdg.text_input(
			ctx, ui.key_from(key, "in"),
			{width = ui.grow(), height = ui.fill()},
			{placeholder = placeholder},
			st,
			wdg.Text_Input_Style{bg = 0, no_border = true},
		)
		changed = res.changed
		submitted = res.committed
		if len(st.text) > 0 {
			ckey := ui.key_from(key, "clr")
			if ui.signal(ctx, ckey).left_clicked {
				clear(&st.text)
				st.head = 0
				st.anchor = 0
				changed = true
			}
			if ui.row_scope(ctx, ui.Options{
				key       = ckey,
				width     = ui.fixed(ui.dp(ctx, 32)),
				height    = ui.fixed(ui.dp(ctx, 32)),
				radius    = ui.dp(ctx, 16),
				justify   = .Center,
				cross     = .Center,
				clickable = true,
			}) {
				draw_icon_or_glyph(ctx, clear_icon, clear_user, "x", 14, th.colors.on_surface_dim)
			}
		}
	}
	return changed, submitted
}

// filter_chip declares a Material 3 filter chip pill (36 dp height, >=44 dp
// touch width) with tonal selection highlight. Returns true when tapped.
filter_chip :: proc(ctx: ^ui.Context, key: u64, label: string, selected: bool) -> bool {
	th := wdg.current_theme(ctx)
	sig := ui.signal(ctx, key)
	bg := selected ? th.colors.surface_selected : th.colors.surface
	bdr := selected ? th.colors.accent : th.colors.border
	ink := selected ? th.colors.accent : th.colors.on_surface
	if ui.row_scope(ctx, ui.Options{
		key       = key,
		width     = ui.fit(),
		height    = ui.fixed(ui.dp(ctx, 36)),
		bg        = bg,
		border    = bdr,
		border_w  = ui.dp(ctx, 1),
		radius    = ui.dp(ctx, 18),
		pad       = ui.dp_pad_xy(ctx, 14, 0),
		gap       = ui.dp(ctx, 6),
		cross     = .Center,
		clickable = true,
		focusable = true,
	}) {
		if selected {
			ui.label(ctx, "✓", ui.Options{font_size = ui.dp(ctx, 13), text_color = ink})
		}
		ui.label(ctx, label, ui.Options{font_size = ui.dp(ctx, 13), text_color = ink})
	}
	return sig.left_clicked
}

// dialog_scope opens a Material 3 custom-body dialog on `.Modal` layer with
// scrim and Back-key dismissal. Caller declares arbitrary body content inside
// the `if dialog_scope(...)` block.
@(deferred_in_out = dialog_scope_end)
dialog_scope :: proc(ctx: ^ui.Context, key: u64, open: ^bool, title: string, width_dp: f32 = 320) -> bool {
	if open == nil || !open^ { return false }
	th := wdg.current_theme(ctx)
	scrim_key := ui.key_from(key, "scrim")
	card_key := ui.key_from(key, "card")

	if ui.signal(ctx, scrim_key).left_clicked || ui.back_take(ctx) {
		open^ = false
		return false
	}

	ui.column(ctx, ui.Options{
		key       = scrim_key,
		width     = ui.fixed(ctx.avail.x),
		height    = ui.fixed(ctx.avail.y),
		layer     = .Modal,
		bg        = ui.rgba(0, 0, 0, 145),
		justify   = .Center,
		cross     = .Center,
		pad       = ui.dp_pad(ctx, 20),
		clickable = true,
	})
	ui.column(ctx, ui.Options{
		key       = card_key,
		width     = ui.fixed(min(ui.dp(ctx, width_dp), ctx.avail.x - ui.dp(ctx, 32))),
		height    = ui.fit(),
		bg        = th.colors.surface_raised,
		border    = th.colors.border_raised,
		border_w  = ui.dp(ctx, 1),
		radius    = ui.dp(ctx, 20),
		pad       = ui.dp_pad(ctx, 20),
		gap       = ui.dp(ctx, 12),
		clickable = true,
	})
	if len(title) > 0 {
		wdg.text(ctx, title, .Title)
	}
	return true
}

dialog_scope_end :: proc(ctx: ^ui.Context, key: u64, open: ^bool, title: string, width_dp: f32, entered: bool) {
	if !entered { return }
	ui.end(ctx) // card
	ui.end(ctx) // scrim
}
