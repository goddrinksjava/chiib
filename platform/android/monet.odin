package androidhost

// Pure Android Monet system color mapping. `material3` consumes the resulting
// scheme through a Scheme_Source in monet_jni.odin (Android only); this file
// keeps the resource names and role mapping unit-testable on desktop.

import ui "chiib:ui"
import m3 "chiib:widgets/material3"

MONET_LIGHT_RESOURCES := [49]string{
	"system_primary_light",
	"system_on_primary_light",
	"system_primary_container_light",
	"system_on_primary_container_light",
	"system_secondary_light",
	"system_on_secondary_light",
	"system_secondary_container_light",
	"system_on_secondary_container_light",
	"system_tertiary_light",
	"system_on_tertiary_light",
	"system_tertiary_container_light",
	"system_on_tertiary_container_light",
	"system_error_light",
	"system_on_error_light",
	"system_error_container_light",
	"system_on_error_container_light",
	"system_background_light",
	"system_on_background_light",
	"system_surface_light",
	"system_on_surface_light",
	"system_surface_variant_light",
	"system_on_surface_variant_light",
	"system_outline_light",
	"system_outline_variant_light",
	"system_shadow_light",
	"system_scrim_light",
	"system_inverse_surface_light",
	"system_inverse_on_surface_light",
	"system_inverse_primary_light",
	"system_surface_tint_light",
	"system_primary_fixed",
	"system_on_primary_fixed",
	"system_primary_fixed_dim",
	"system_on_primary_fixed_variant",
	"system_secondary_fixed",
	"system_on_secondary_fixed",
	"system_secondary_fixed_dim",
	"system_on_secondary_fixed_variant",
	"system_tertiary_fixed",
	"system_on_tertiary_fixed",
	"system_tertiary_fixed_dim",
	"system_on_tertiary_fixed_variant",
	"system_surface_dim_light",
	"system_surface_bright_light",
	"system_surface_container_lowest_light",
	"system_surface_container_low_light",
	"system_surface_container_light",
	"system_surface_container_high_light",
	"system_surface_container_highest_light",
}

MONET_DARK_RESOURCES := [49]string{
	"system_primary_dark",
	"system_on_primary_dark",
	"system_primary_container_dark",
	"system_on_primary_container_dark",
	"system_secondary_dark",
	"system_on_secondary_dark",
	"system_secondary_container_dark",
	"system_on_secondary_container_dark",
	"system_tertiary_dark",
	"system_on_tertiary_dark",
	"system_tertiary_container_dark",
	"system_on_tertiary_container_dark",
	"system_error_dark",
	"system_on_error_dark",
	"system_error_container_dark",
	"system_on_error_container_dark",
	"system_background_dark",
	"system_on_background_dark",
	"system_surface_dark",
	"system_on_surface_dark",
	"system_surface_variant_dark",
	"system_on_surface_variant_dark",
	"system_outline_dark",
	"system_outline_variant_dark",
	"system_shadow_dark",
	"system_scrim_dark",
	"system_inverse_surface_dark",
	"system_inverse_on_surface_dark",
	"system_inverse_primary_dark",
	"system_surface_tint_dark",
	"system_primary_fixed",
	"system_on_primary_fixed",
	"system_primary_fixed_dim",
	"system_on_primary_fixed_variant",
	"system_secondary_fixed",
	"system_on_secondary_fixed",
	"system_secondary_fixed_dim",
	"system_on_secondary_fixed_variant",
	"system_tertiary_fixed",
	"system_on_tertiary_fixed",
	"system_tertiary_fixed_dim",
	"system_on_tertiary_fixed_variant",
	"system_surface_dim_dark",
	"system_surface_bright_dark",
	"system_surface_container_lowest_dark",
	"system_surface_container_low_dark",
	"system_surface_container_dark",
	"system_surface_container_high_dark",
	"system_surface_container_highest_dark",
}

// monet_scheme maps an ordered array of Android system_* color resources
// (MONET_LIGHT_RESOURCES or MONET_DARK_RESOURCES) into a Material 3 scheme.
monet_scheme :: proc(colors: [49]ui.Packed_Color) -> m3.Color_Scheme {
	s := m3.Color_Scheme{}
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
