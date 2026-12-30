package material3

// Android Monet color mapping (pure desktop-testable role mapper).

import ui "chiib:ui"

// monet_scheme maps an ordered 49-color Android Monet system_* resource array
// (`platform/android.MONET_LIGHT_RESOURCES` or `MONET_DARK_RESOURCES`) into a
// Material 3 `Color_Scheme`.
monet_scheme :: proc(colors: [49]ui.Packed_Color) -> Color_Scheme {
	s := Color_Scheme{}
	s.primary = colors[0]
	s.on_primary = colors[1]
	s.primary_container = colors[2]
	s.on_primary_container = colors[3]
	s.secondary = colors[4]
	s.on_secondary = colors[5]
	s.secondary_container = colors[6]
	s.on_secondary_container = colors[7]
	s.tertiary = colors[8]
	s.on_tertiary = colors[9]
	s.tertiary_container = colors[10]
	s.on_tertiary_container = colors[11]
	s.error = colors[12]
	s.on_error = colors[13]
	s.error_container = colors[14]
	s.on_error_container = colors[15]
	s.background = colors[16]
	s.on_background = colors[17]
	s.surface = colors[18]
	s.on_surface = colors[19]
	s.surface_variant = colors[20]
	s.on_surface_variant = colors[21]
	s.outline = colors[22]
	s.outline_variant = colors[23]
	s.shadow = colors[24]
	s.scrim = colors[25]
	s.inverse_surface = colors[26]
	s.inverse_on_surface = colors[27]
	s.inverse_primary = colors[28]
	s.surface_tint = colors[29]
	s.primary_fixed = colors[30]
	s.on_primary_fixed = colors[31]
	s.primary_fixed_dim = colors[32]
	s.on_primary_fixed_variant = colors[33]
	s.secondary_fixed = colors[34]
	s.on_secondary_fixed = colors[35]
	s.secondary_fixed_dim = colors[36]
	s.on_secondary_fixed_variant = colors[37]
	s.tertiary_fixed = colors[38]
	s.on_tertiary_fixed = colors[39]
	s.tertiary_fixed_dim = colors[40]
	s.on_tertiary_fixed_variant = colors[41]
	s.surface_dim = colors[42]
	s.surface_bright = colors[43]
	s.surface_container_lowest = colors[44]
	s.surface_container_low = colors[45]
	s.surface_container = colors[46]
	s.surface_container_high = colors[47]
	s.surface_container_highest = colors[48]
	return s
}
