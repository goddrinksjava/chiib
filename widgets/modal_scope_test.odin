package widgets

import "core:testing"
import ui "chiib:ui"

MODAL_SCOPE_KEY :: u64(0xA11CE100)

modal_scope_early :: proc(ctx: ^ui.Context, st: ^Modal_State, style: Modal_Style, outcome: ^Modal_Outcome) {
	if modal_scope(ctx, MODAL_SCOPE_KEY, st, outcome, style) {
		ui.label(ctx, "inside", {})
		return
	}
}

@(test)
test_modal_scope_closes_on_early_return :: proc(t: ^testing.T) {
	ctx := wctx()
	defer ui.destroy_context(&ctx)
	st := Modal_State{open = true}
	style := modal_style_default(&ctx)
	outcome: Modal_Outcome
	ui.begin_frame(&ctx, {400, 300}, 1, 0)
	if ui.row_scope(&ctx, {key = ANCHOR, width = ui.fill(), height = ui.fill()}) {
		modal_scope_early(&ctx, &st, style, &outcome)
		testing.expect(t, len(ctx.open) == 1, "modal scope closed card on early return")
		testing.expect(t, find_node_index(&ctx, MODAL_SCOPE_KEY) >= 0, "modal card was declared")
	}
	testing.expect(t, len(ctx.open) == 0, "host row scope closed")
	testing.expect(t, outcome == .Open, "modal outcome written on close")
	testing.expect(t, ui.end_frame(&ctx) == .None, "modal scope frame balanced")
}
