package mobile

import ui "chiib:ui"
import wdg "chiib:widgets"

// Safe_Edge selects which OS safe-area edges `safe_area_scope` pads.
Safe_Edge :: enum u8 {
	Left,
	Top,
	Right,
	Bottom,
}

Safe_Edges :: bit_set[Safe_Edge; u8]

SAFE_ALL :: Safe_Edges{.Left, .Top, .Right, .Bottom}

// safe_area_scope opens a fill/fill column padded by `ui.safe_insets(ctx)` on
// the selected `edges`. Deferred close ends the container.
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

// theme_material3_dark returns a Material 3 dark theme preset with generous
// touch sizing. When `accent != 0`, overrides the primary accent seed (e.g.
// from Android dynamic Monet color).
theme_material3_dark :: proc(accent: ui.Packed_Color = 0) -> wdg.Theme {
	th := wdg.theme_dark()
	th.colors.background       = ui.hex(0x111318)
	th.colors.surface          = ui.hex(0x1D2026)
	th.colors.surface_raised   = ui.hex(0x272B33)
	th.colors.surface_hover    = ui.hex(0x2F343E)
	th.colors.surface_selected = ui.hex(0x363E4F)
	th.colors.field            = ui.hex(0x232730)
	th.colors.on_surface       = ui.hex(0xE2E2E9)
	th.colors.on_surface_dim   = ui.hex(0xC4C6D0)
	th.colors.on_surface_faint = ui.hex(0x8E9099)
	th.colors.accent           = accent != 0 ? accent : ui.hex(0xAAC7FF)
	th.colors.on_accent        = ui.hex(0x0A305F)
	th.colors.border           = ui.hex(0x44474F)
	th.colors.border_raised    = ui.hex(0x555963)
	return th
}

// theme_material3_light returns a Material 3 light theme preset. When
// `accent != 0`, overrides the primary accent seed.
theme_material3_light :: proc(accent: ui.Packed_Color = 0) -> wdg.Theme {
	th := wdg.theme_light()
	th.colors.background       = ui.hex(0xF9F9FF)
	th.colors.surface          = ui.hex(0xEDEDF4)
	th.colors.surface_raised   = ui.hex(0xE7E8EE)
	th.colors.surface_hover    = ui.hex(0xE1E2E8)
	th.colors.surface_selected = ui.hex(0xD6E3FF)
	th.colors.field            = ui.hex(0xE7E8EE)
	th.colors.on_surface       = ui.hex(0x191C20)
	th.colors.on_surface_dim   = ui.hex(0x44474E)
	th.colors.on_surface_faint = ui.hex(0x74777F)
	th.colors.accent           = accent != 0 ? accent : ui.hex(0x415F91)
	th.colors.on_accent        = ui.hex(0xFFFFFF)
	th.colors.border           = ui.hex(0xC4C6D0)
	th.colors.border_raised    = ui.hex(0xA9ACB6)
	return th
}
