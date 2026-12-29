package material3

// Material 3 elevation levels (0..5): tonal surface role + drop-shadow tokens.

import ui "chiib:ui"

// Elevation_Level names the six Material 3 elevation tiers (0, 1, 3, 6, 8, 12 dp).
Elevation_Level :: enum u8 {
	Level0, // 0 dp  — flat
	Level1, // 1 dp  — elevated button, elevated card, banner
	Level2, // 3 dp  — menu, autocomplete, navigation bar/rail
	Level3, // 6 dp  — FAB, dialog, search bar, bottom sheet
	Level4, // 8 dp  — hovered FAB
	Level5, // 12 dp — floating modal / high-emphasis overlay
}

// Elevation_Shadow holds resolved physical shadow parameters for `ui.Options`.
Elevation_Shadow :: struct {
	color: ui.Packed_Color,
	blur:  ui.Px,
	dy:    ui.Px,
}

// elevation_surface returns the Material 3 tonal surface color for `level`.
elevation_surface :: proc(scheme: Color_Scheme, level: Elevation_Level) -> ui.Packed_Color {
	switch level {
	case .Level0: return scheme.surface
	case .Level1: return scheme.surface_container_low
	case .Level2: return scheme.surface_container
	case .Level3: return scheme.surface_container_high
	case .Level4: return scheme.surface_container_high
	case .Level5: return scheme.surface_container_highest
	}
	return scheme.surface
}

// elevation_shadow returns the Material 3 drop-shadow color, blur radius, and
// vertical offset in physical pixels for `level`.
elevation_shadow :: proc(ctx: ^ui.Context, scheme: Color_Scheme, level: Elevation_Level) -> Elevation_Shadow {
	base := scheme.shadow
	if base == 0 { base = ui.rgb(0, 0, 0) }
	r := u8(base >> 24)
	g := u8(base >> 16)
	b := u8(base >> 8)
	switch level {
	case .Level0:
		return {}
	case .Level1:
		return {color = ui.rgba(r, g, b, 38), blur = ui.dp(ctx, 3), dy = ui.dp(ctx, 1)}
	case .Level2:
		return {color = ui.rgba(r, g, b, 46), blur = ui.dp(ctx, 6), dy = ui.dp(ctx, 2)}
	case .Level3:
		return {color = ui.rgba(r, g, b, 54), blur = ui.dp(ctx, 10), dy = ui.dp(ctx, 4)}
	case .Level4:
		return {color = ui.rgba(r, g, b, 60), blur = ui.dp(ctx, 14), dy = ui.dp(ctx, 6)}
	case .Level5:
		return {color = ui.rgba(r, g, b, 68), blur = ui.dp(ctx, 18), dy = ui.dp(ctx, 8)}
	}
	return {}
}
