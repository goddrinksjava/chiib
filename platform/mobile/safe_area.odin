package mobile

import ui "chiib:ui"

// Safe_Edge selects which OS safe-area edges safe_area_scope pads.
Safe_Edge :: enum u8 {
	Left,
	Top,
	Right,
	Bottom,
}

Safe_Edges :: bit_set[Safe_Edge; u8]

SAFE_ALL :: Safe_Edges{.Left, .Top, .Right, .Bottom}

// safe_area_scope opens a fill/fill column padded by ui.safe_insets(ctx) on the
// selected edges. Deferred close ends the container.
@(deferred_in = safe_area_scope_end)
safe_area_scope :: proc(ctx: ^ui.Context, edges: Safe_Edges = SAFE_ALL, key: u64 = 0, bg: ui.Packed_Color = 0) -> bool {
	ins := ui.safe_insets(ctx)
	pad := ui.Inset{
		l = .Left in edges ? ui.Px(ins.left) : 0,
		t = .Top in edges ? ui.Px(ins.top) : 0,
		r = .Right in edges ? ui.Px(ins.right) : 0,
		b = .Bottom in edges ? ui.Px(ins.bottom) : 0,
	}
	ui.column(ctx, ui.Options{
		key    = key,
		width  = ui.fill(),
		height = ui.fill(),
		bg     = bg,
		pad    = pad,
	})
	return true
}

safe_area_scope_end :: proc(ctx: ^ui.Context, _: Safe_Edges, _: u64, _: ui.Packed_Color) {
	ui.end(ctx)
}
