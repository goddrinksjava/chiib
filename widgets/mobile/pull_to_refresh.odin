package mobile

import "core:fmt"
import ui "chiib:ui"
import wdg "chiib:widgets"

// Pull_Refresh_State tracks overscroll pull-to-refresh state.
Pull_Refresh_State :: struct {
	refreshing:   bool,
	pull_px:      f32,
	dragging:     bool,
	drag_start_y: f32,
}

// pull_to_refresh declares a pull-to-refresh header indicator above a scroll
// list. Returns true on the edge when the user releases past `threshold_dp`
// (default 64 dp) and transitions `st.refreshing = true`. Caller clears
// `st.refreshing = false` when the refresh finishes.
pull_to_refresh :: proc(
	ctx: ^ui.Context,
	key: u64,
	st: ^Pull_Refresh_State,
	scroll_st: ^ui.Scroll_State = nil,
	threshold_dp: f32 = 64,
) -> (triggered: bool) {
	if st == nil { return false }
	th := wdg.current_theme(ctx)
	thresh := f32(ui.dp(ctx, threshold_dp > 0 ? threshold_dp : 64))
	at_top := scroll_st == nil || scroll_st.scroll_y <= 0.5

	sig := ui.signal(ctx, key)
	if !st.refreshing && at_top && sig.pressed {
		if !st.dragging {
			st.dragging = true
			st.drag_start_y = f32(ctx.mouse.y)
		}
		st.pull_px = max(f32(ctx.mouse.y) - st.drag_start_y, 0)
	} else if st.dragging {
		st.dragging = false
		if st.pull_px >= thresh {
			st.refreshing = true
			triggered = true
		}
		st.pull_px = 0
	}

	if st.refreshing || st.pull_px > 2 {
		h := st.refreshing ? f32(ui.dp(ctx, 40)) : min(st.pull_px * 0.6, f32(ui.dp(ctx, 56)))
		if ui.row_scope(ctx, ui.Options{
			key     = key,
			width   = ui.fill(),
			height  = ui.fixed(ui.Px(h)),
			justify = .Center,
			cross   = .Center,
			gap     = ui.dp(ctx, 8),
		}) {
			if st.refreshing {
				wdg.badge(ctx, "Refreshing...", .Accent)
			} else {
				pct := min(int((st.pull_px / thresh) * 100), 100)
				lbl := pct >= 100 ? "Release to refresh" : fmt.tprintf("Pull to refresh (%d%%)", pct)
				ui.label(ctx, lbl, ui.Options{font_size = ui.dp(ctx, 12), text_color = th.colors.on_surface_dim})
			}
		}
	}
	return triggered
}
