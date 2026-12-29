package material3

import "core:mem"
import "core:strings"
import ui "chiib:ui"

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

	th := current_scheme(ctx)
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
		sh := elevation_shadow(ctx, th, .Level3)
		if ui.row_scope(ctx, ui.Options{
			key         = key,
			width       = ui.fill(),
			height      = ui.fixed(ui.dp(ctx, 48)),
			bg          = th.surface_container_high,
			border      = th.outline,
			border_w    = ui.dp(ctx, 1),
			radius      = ui.dp(ctx, 10),
			shadow      = sh.color,
			shadow_blur = sh.blur,
			shadow_dy   = sh.dy,
			pad         = ui.dp_pad_xy(ctx, 16, 0),
			gap       = ui.dp(ctx, 12),
			cross     = .Center,
			clickable = true,
		}) {
			ui.label(ctx, st.message, ui.Options{
				width      = ui.grow(),
				font_size  = ui.dp(ctx, 14),
				text_color = th.on_surface,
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
						text_color = th.primary,
					})
				}
			}
		}
	}
	return action_clicked
}
