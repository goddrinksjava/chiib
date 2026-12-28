package mobile

import ui "chiib:ui"
import wdg "chiib:widgets"

// Action_Item is one option in a mobile `action_sheet`.
Action_Item :: struct {
	label:       string,
	destructive: bool,
}

// action_sheet declares a bottom action menu with >=52 dp touch targets and a
// Cancel button. Dismisses on scrim tap, Cancel tap, or `ui.back_take`.
// Returns `(chosen_index, true)` when an item is tapped, or `(-1, false)`.
action_sheet :: proc(
	ctx: ^ui.Context,
	key: u64,
	open: ^bool,
	title: string,
	items: []Action_Item,
) -> (chosen: i32, picked: bool) {
	if open == nil || !open^ { return -1, false }
	th := wdg.current_theme(ctx)
	ins := ui.safe_insets(ctx)
	scrim_key := ui.key_from(key, "scrim")
	cancel_key := ui.key_from(key, "cancel")

	if ui.back_take(ctx) || ui.key_take(ctx, .Escape, 0, 0) ||
	   ui.signal(ctx, scrim_key).left_clicked || ui.signal(ctx, cancel_key).left_clicked {
		open^ = false
		return -1, false
	}

	if ui.column_scope(ctx, ui.Options{
		key       = scrim_key,
		width     = ui.fixed(ctx.avail.x),
		height    = ui.fixed(ctx.avail.y),
		bg        = ui.rgba(0, 0, 0, 140),
		layer     = .Modal,
		justify   = .End,
		pad       = {l = max(ui.dp(ctx, 12), ui.Px(ins.left)), r = max(ui.dp(ctx, 12), ui.Px(ins.right)), b = max(ui.dp(ctx, 12), ui.Px(ins.bottom))},
		gap       = ui.dp(ctx, 8),
		clickable = true,
	}) {
		if ui.column_scope(ctx, ui.Options{
			key       = key,
			width     = ui.fill(),
			height    = ui.fit(),
			bg        = th.colors.surface_raised,
			radius    = ui.dp(ctx, 16),
			clickable = true,
		}) {
			if len(title) > 0 {
				if ui.row_scope(ctx, ui.Options{width = ui.fill(), height = ui.fixed(ui.dp(ctx, 40)), justify = .Center, cross = .Center}) {
					wdg.text(ctx, title, .Caption)
				}
				wdg.divider(ctx)
			}
			for item, i in items {
				ikey := ui.key_from_i(key, "act", u64(i))
				if ui.signal(ctx, ikey).left_clicked {
					open^ = false
					chosen = i32(i)
					picked = true
				}
				if i > 0 { wdg.divider(ctx) }
				ink := item.destructive ? th.colors.error : th.colors.on_surface
				if ui.row_scope(ctx, ui.Options{
					key       = ikey,
					width     = ui.fill(),
					height    = ui.fixed(ui.dp(ctx, 52)),
					justify   = .Center,
					cross     = .Center,
					clickable = true,
				}) {
					ui.label(ctx, item.label, ui.Options{font_size = ui.dp(ctx, 15), text_color = ink})
				}
			}
		}
		if ui.row_scope(ctx, ui.Options{
			key       = cancel_key,
			width     = ui.fill(),
			height    = ui.fixed(ui.dp(ctx, 52)),
			bg        = th.colors.surface_raised,
			radius    = ui.dp(ctx, 16),
			justify   = .Center,
			cross     = .Center,
			clickable = true,
		}) {
			ui.label(ctx, "Cancel", ui.Options{font_size = ui.dp(ctx, 15), text_color = th.colors.accent})
		}
	}
	return chosen, picked
}
