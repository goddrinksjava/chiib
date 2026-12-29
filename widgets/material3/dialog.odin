package material3

import ui "chiib:ui"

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
	th := current_scheme(ctx)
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
			bg        = th.surface_container_high,
			radius    = ui.dp(ctx, 24),
			pad       = ui.dp_pad(ctx, 24),
			gap       = ui.dp(ctx, 16),
			clickable = true,
		}) {
			text(ctx, title, .Title_Large)
			if len(message) > 0 { text(ctx, message) }
			if ui.row_scope(ctx, ui.Options{width = ui.fill(), height = ui.fit(), justify = .End, gap = ui.dp(ctx, 8)}) {
				if len(cancel_label) > 0 && button(ctx, cancel_key, cancel_label, .Text) {
					open^ = false
					res = .Cancelled
				}
				v := destructive ? Button_Variant.Danger : Button_Variant.Filled
				if button(ctx, confirm_key, confirm_label, v) {
					open^ = false
					res = .Confirmed
				}
			}
		}
	}
	return res
}

// dialog_scope opens a Material 3 custom-body dialog on `.Modal` layer with
// scrim and Back-key dismissal. Caller declares arbitrary body content inside
// the `if dialog_scope(...)` block.
@(deferred_in_out = dialog_scope_end)
dialog_scope :: proc(ctx: ^ui.Context, key: u64, open: ^bool, title: string, width_dp: f32 = 320) -> bool {
	if open == nil || !open^ { return false }
	th := current_scheme(ctx)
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
		bg        = th.surface_container_high,
		border    = th.outline,
		border_w  = ui.dp(ctx, 1),
		radius    = ui.dp(ctx, 20),
		pad       = ui.dp_pad(ctx, 20),
		gap       = ui.dp(ctx, 12),
		clickable = true,
	})
	if len(title) > 0 {
		text(ctx, title, .Title_Large)
	}
	return true
}

dialog_scope_end :: proc(ctx: ^ui.Context, key: u64, open: ^bool, title: string, width_dp: f32, entered: bool) {
	if !entered { return }
	ui.end(ctx) // card
	ui.end(ctx) // scrim
}
