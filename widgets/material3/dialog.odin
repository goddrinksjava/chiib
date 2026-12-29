package material3

import ui "chiib:ui"

// Dialog_Result reports the user action on `alert_dialog`.
Dialog_Result :: enum u8 {
	None,
	Confirmed,
	Cancelled,
}

// dialog_scope opens a Material 3 custom-body dialog on `.Modal` layer with
// scrim, Level 3 elevation shadow, spring entrance, and Back/Escape/scrim
// dismissal. Caller declares arbitrary body content inside `if dialog_scope(...)`.
@(deferred_in_out = dialog_scope_end)
dialog_scope :: proc(ctx: ^ui.Context, key: u64, open: ^bool, title: string, width_dp: f32 = 340) -> bool {
	if open == nil || !open^ { return false }
	th := current_scheme(ctx)
	scrim_key := ui.key_from(key, "scrim")
	card_key := ui.key_from(key, "card")

	if ui.signal(ctx, scrim_key).left_clicked || ui.back_take(ctx) || ui.key_take(ctx, .Escape, 0, 0) {
		open^ = false
		return false
	}

	k := clamp(spring_from(ctx, key ~ u64(0x4D335F444C475F4B), 0.0, 1.0, .Spatial_Default, 0.005), 0, 1)
	ui.push_alpha(ctx, k)
	ui.column(ctx, ui.Options{
		key       = scrim_key,
		width     = ui.fixed(ctx.avail.x),
		height    = ui.fixed(ctx.avail.y),
		layer     = .Modal,
		bg        = ui.rgba(0, 0, 0, 150),
		justify   = .Center,
		cross     = .Center,
		pad       = ui.dp_pad(ctx, 24),
		clickable = true,
	})
	sh := elevation_shadow(ctx, th, .Level3)
	card_w := min(ui.dp(ctx, width_dp > 0 ? width_dp : 340), ctx.avail.x - ui.dp(ctx, 48))
	ui.column(ctx, ui.Options{
		key         = card_key,
		width       = ui.fixed(card_w),
		height      = ui.fit(),
		bg          = th.surface_container_high,
		radius      = ui.dp(ctx, current_shapes(ctx).extra_large),
		squish      = 0.05 * (1.0 - k),
		shadow      = sh.color,
		shadow_blur = sh.blur,
		shadow_dy   = sh.dy,
		pad         = ui.dp_pad(ctx, 24),
		gap         = ui.dp(ctx, 16),
		clickable   = true,
	})
	if len(title) > 0 {
		text(ctx, title, .Title_Large)
	}
	return true
}

dialog_scope_end :: proc(ctx: ^ui.Context, _: u64, _: ^bool, _: string, _: f32, entered: bool) {
	if !entered { return }
	ui.end(ctx) // card
	ui.end(ctx) // scrim
	ui.pop_alpha(ctx)
}

// alert_dialog declares a standard Material 3 confirmation dialog (thin
// wrapper over `dialog_scope`) with title, body message, and cancel/confirm
// buttons.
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
	was_open := open^
	res := Dialog_Result.None
	if dialog_scope(ctx, key, open, title) {
		cancel_key := ui.key_from(key, "cancel")
		confirm_key := ui.key_from(key, "confirm")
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
	} else if was_open && !open^ {
		res = .Cancelled
	}
	return res
}
