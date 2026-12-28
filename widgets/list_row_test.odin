package widgets

import "core:testing"
import ui "chiib:ui"

@(test)
test_list_row_and_collapsible :: proc(t: ^testing.T) {
	ctx := wctx()
	defer ui.destroy_context(&ctx)
	ROW_K :: u64(0x115701)
	COL_K :: u64(0xC01101)
	open := false

	frame :: proc(ctx: ^ui.Context, open: ^bool, now: i64) -> (row_clicked: bool, body_open: bool) {
		ui.begin_frame(ctx, {400, 300}, 1, now)
		ui.column(ctx, ui.Options{width = ui.sizing_fixed(400), height = ui.sizing_fixed(300), gap = 6})
		rsig := list_row(ctx, ROW_K, List_Row_Opts{title = "Overview", subtitle = "Live stats", trailing_text = "12", selected = true})
		row_clicked = rsig.left_clicked
		body_open = collapsible_begin(ctx, COL_K, "Details", open)
		if body_open {
			ui.label(ctx, "Hidden content", ui.Options{wrap = .None})
			collapsible_end(ctx)
		}
		ui.end(ctx)
		_ = ui.end_frame(ctx)
		return row_clicked, body_open
	}

	_, b0 := frame(&ctx, &open, 0)
	testing.expect(t, !b0, "collapsible starts closed")

	// Click list row.
	rp := widget_center(&ctx, ROW_K)
	ui.push_event(&ctx, ui.Event{kind = .Press, pos = rp, button = .Left})
	_, _ = frame(&ctx, &open, 16)
	ui.push_event(&ctx, ui.Event{kind = .Release, pos = rp, button = .Left})
	rc, _ := frame(&ctx, &open, 32)
	testing.expect(t, rc, "list_row reports click")

	// Click collapsible header to open.
	hp := widget_center(&ctx, ui.key_from(COL_K, "hdr"))
	ui.push_event(&ctx, ui.Event{kind = .Press, pos = hp, button = .Left})
	_, _ = frame(&ctx, &open, 48)
	ui.push_event(&ctx, ui.Event{kind = .Release, pos = hp, button = .Left})
	_, b1 := frame(&ctx, &open, 64)
	testing.expect(t, open && b1, "collapsible opens on header click")
}
