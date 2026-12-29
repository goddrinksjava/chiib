package material3

// Material Theme Builder JSON import and Odin theme source emitter. The JSON
// carries color schemes and palettes only; typography and shapes always use
// the built-in Material 3 defaults.

import "core:encoding/json"
import "core:fmt"
import "core:strings"
import "chiib:ui"

@(private = "file")
MTB_Scheme :: struct {
	primary: string `json:"primary"`,
	surface_tint: string `json:"surfaceTint"`,
	on_primary: string `json:"onPrimary"`,
	primary_container: string `json:"primaryContainer"`,
	on_primary_container: string `json:"onPrimaryContainer"`,
	secondary: string `json:"secondary"`,
	on_secondary: string `json:"onSecondary"`,
	secondary_container: string `json:"secondaryContainer"`,
	on_secondary_container: string `json:"onSecondaryContainer"`,
	tertiary: string `json:"tertiary"`,
	on_tertiary: string `json:"onTertiary"`,
	tertiary_container: string `json:"tertiaryContainer"`,
	on_tertiary_container: string `json:"onTertiaryContainer"`,
	error: string `json:"error"`,
	on_error: string `json:"onError"`,
	error_container: string `json:"errorContainer"`,
	on_error_container: string `json:"onErrorContainer"`,
	background: string `json:"background"`,
	on_background: string `json:"onBackground"`,
	surface: string `json:"surface"`,
	on_surface: string `json:"onSurface"`,
	surface_variant: string `json:"surfaceVariant"`,
	on_surface_variant: string `json:"onSurfaceVariant"`,
	outline: string `json:"outline"`,
	outline_variant: string `json:"outlineVariant"`,
	shadow: string `json:"shadow"`,
	scrim: string `json:"scrim"`,
	inverse_surface: string `json:"inverseSurface"`,
	inverse_on_surface: string `json:"inverseOnSurface"`,
	inverse_primary: string `json:"inversePrimary"`,
	primary_fixed: string `json:"primaryFixed"`,
	on_primary_fixed: string `json:"onPrimaryFixed"`,
	primary_fixed_dim: string `json:"primaryFixedDim"`,
	on_primary_fixed_variant: string `json:"onPrimaryFixedVariant"`,
	secondary_fixed: string `json:"secondaryFixed"`,
	on_secondary_fixed: string `json:"onSecondaryFixed"`,
	secondary_fixed_dim: string `json:"secondaryFixedDim"`,
	on_secondary_fixed_variant: string `json:"onSecondaryFixedVariant"`,
	tertiary_fixed: string `json:"tertiaryFixed"`,
	on_tertiary_fixed: string `json:"onTertiaryFixed"`,
	tertiary_fixed_dim: string `json:"tertiaryFixedDim"`,
	on_tertiary_fixed_variant: string `json:"onTertiaryFixedVariant"`,
	surface_dim: string `json:"surfaceDim"`,
	surface_bright: string `json:"surfaceBright"`,
	surface_container_lowest: string `json:"surfaceContainerLowest"`,
	surface_container_low: string `json:"surfaceContainerLow"`,
	surface_container: string `json:"surfaceContainer"`,
	surface_container_high: string `json:"surfaceContainerHigh"`,
	surface_container_highest: string `json:"surfaceContainerHighest"`,
}

@(private = "file")
MTB_File :: struct {
	seed:    string,
	schemes: map[string]MTB_Scheme,
}

@(private = "file")
hex_digit :: proc(c: u8) -> (u32, bool) {
	switch c {
	case '0'..='9': return u32(c - '0'), true
	case 'a'..='f': return u32(c - 'a' + 10), true
	case 'A'..='F': return u32(c - 'A' + 10), true
	}
	return 0, false
}

// parse_hex_color parses a Material Theme Builder "#RRGGBB" color into packed
// sRGB8 with opaque alpha.
parse_hex_color :: proc(text: string) -> (ui.Packed_Color, bool) {
	s := strings.trim_space(text)
	if len(s) == 0 || s[0] != '#' { return 0, false }
	s = s[1:]
	if len(s) != 6 { return 0, false }
	v: u32
	for i in 0 ..< 6 {
		d, ok := hex_digit(s[i])
		if !ok { return 0, false }
		v = (v << 4) | d
	}
	return ui.Packed_Color((u32(0xFF) << 24) | ((v & 0xFF) << 16) | (v & 0xFF00) | ((v >> 16) & 0xFF)), true
}

@(private = "file")
scheme_from_entry :: proc(entry: MTB_Scheme, fallback: Color_Scheme) -> (scheme: Color_Scheme, ok: bool) {
	s := fallback
	if len(entry.primary) > 0 {
		c, cok := parse_hex_color(entry.primary)
		if !cok { return {}, false }
		s.primary = c
	}
	if len(entry.surface_tint) > 0 {
		c, cok := parse_hex_color(entry.surface_tint)
		if !cok { return {}, false }
		s.surface_tint = c
	}
	if len(entry.on_primary) > 0 {
		c, cok := parse_hex_color(entry.on_primary)
		if !cok { return {}, false }
		s.on_primary = c
	}
	if len(entry.primary_container) > 0 {
		c, cok := parse_hex_color(entry.primary_container)
		if !cok { return {}, false }
		s.primary_container = c
	}
	if len(entry.on_primary_container) > 0 {
		c, cok := parse_hex_color(entry.on_primary_container)
		if !cok { return {}, false }
		s.on_primary_container = c
	}
	if len(entry.secondary) > 0 {
		c, cok := parse_hex_color(entry.secondary)
		if !cok { return {}, false }
		s.secondary = c
	}
	if len(entry.on_secondary) > 0 {
		c, cok := parse_hex_color(entry.on_secondary)
		if !cok { return {}, false }
		s.on_secondary = c
	}
	if len(entry.secondary_container) > 0 {
		c, cok := parse_hex_color(entry.secondary_container)
		if !cok { return {}, false }
		s.secondary_container = c
	}
	if len(entry.on_secondary_container) > 0 {
		c, cok := parse_hex_color(entry.on_secondary_container)
		if !cok { return {}, false }
		s.on_secondary_container = c
	}
	if len(entry.tertiary) > 0 {
		c, cok := parse_hex_color(entry.tertiary)
		if !cok { return {}, false }
		s.tertiary = c
	}
	if len(entry.on_tertiary) > 0 {
		c, cok := parse_hex_color(entry.on_tertiary)
		if !cok { return {}, false }
		s.on_tertiary = c
	}
	if len(entry.tertiary_container) > 0 {
		c, cok := parse_hex_color(entry.tertiary_container)
		if !cok { return {}, false }
		s.tertiary_container = c
	}
	if len(entry.on_tertiary_container) > 0 {
		c, cok := parse_hex_color(entry.on_tertiary_container)
		if !cok { return {}, false }
		s.on_tertiary_container = c
	}
	if len(entry.error) > 0 {
		c, cok := parse_hex_color(entry.error)
		if !cok { return {}, false }
		s.error = c
	}
	if len(entry.on_error) > 0 {
		c, cok := parse_hex_color(entry.on_error)
		if !cok { return {}, false }
		s.on_error = c
	}
	if len(entry.error_container) > 0 {
		c, cok := parse_hex_color(entry.error_container)
		if !cok { return {}, false }
		s.error_container = c
	}
	if len(entry.on_error_container) > 0 {
		c, cok := parse_hex_color(entry.on_error_container)
		if !cok { return {}, false }
		s.on_error_container = c
	}
	if len(entry.background) > 0 {
		c, cok := parse_hex_color(entry.background)
		if !cok { return {}, false }
		s.background = c
	}
	if len(entry.on_background) > 0 {
		c, cok := parse_hex_color(entry.on_background)
		if !cok { return {}, false }
		s.on_background = c
	}
	if len(entry.surface) > 0 {
		c, cok := parse_hex_color(entry.surface)
		if !cok { return {}, false }
		s.surface = c
	}
	if len(entry.on_surface) > 0 {
		c, cok := parse_hex_color(entry.on_surface)
		if !cok { return {}, false }
		s.on_surface = c
	}
	if len(entry.surface_variant) > 0 {
		c, cok := parse_hex_color(entry.surface_variant)
		if !cok { return {}, false }
		s.surface_variant = c
	}
	if len(entry.on_surface_variant) > 0 {
		c, cok := parse_hex_color(entry.on_surface_variant)
		if !cok { return {}, false }
		s.on_surface_variant = c
	}
	if len(entry.outline) > 0 {
		c, cok := parse_hex_color(entry.outline)
		if !cok { return {}, false }
		s.outline = c
	}
	if len(entry.outline_variant) > 0 {
		c, cok := parse_hex_color(entry.outline_variant)
		if !cok { return {}, false }
		s.outline_variant = c
	}
	if len(entry.shadow) > 0 {
		c, cok := parse_hex_color(entry.shadow)
		if !cok { return {}, false }
		s.shadow = c
	}
	if len(entry.scrim) > 0 {
		c, cok := parse_hex_color(entry.scrim)
		if !cok { return {}, false }
		s.scrim = c
	}
	if len(entry.inverse_surface) > 0 {
		c, cok := parse_hex_color(entry.inverse_surface)
		if !cok { return {}, false }
		s.inverse_surface = c
	}
	if len(entry.inverse_on_surface) > 0 {
		c, cok := parse_hex_color(entry.inverse_on_surface)
		if !cok { return {}, false }
		s.inverse_on_surface = c
	}
	if len(entry.inverse_primary) > 0 {
		c, cok := parse_hex_color(entry.inverse_primary)
		if !cok { return {}, false }
		s.inverse_primary = c
	}
	if len(entry.primary_fixed) > 0 {
		c, cok := parse_hex_color(entry.primary_fixed)
		if !cok { return {}, false }
		s.primary_fixed = c
	}
	if len(entry.on_primary_fixed) > 0 {
		c, cok := parse_hex_color(entry.on_primary_fixed)
		if !cok { return {}, false }
		s.on_primary_fixed = c
	}
	if len(entry.primary_fixed_dim) > 0 {
		c, cok := parse_hex_color(entry.primary_fixed_dim)
		if !cok { return {}, false }
		s.primary_fixed_dim = c
	}
	if len(entry.on_primary_fixed_variant) > 0 {
		c, cok := parse_hex_color(entry.on_primary_fixed_variant)
		if !cok { return {}, false }
		s.on_primary_fixed_variant = c
	}
	if len(entry.secondary_fixed) > 0 {
		c, cok := parse_hex_color(entry.secondary_fixed)
		if !cok { return {}, false }
		s.secondary_fixed = c
	}
	if len(entry.on_secondary_fixed) > 0 {
		c, cok := parse_hex_color(entry.on_secondary_fixed)
		if !cok { return {}, false }
		s.on_secondary_fixed = c
	}
	if len(entry.secondary_fixed_dim) > 0 {
		c, cok := parse_hex_color(entry.secondary_fixed_dim)
		if !cok { return {}, false }
		s.secondary_fixed_dim = c
	}
	if len(entry.on_secondary_fixed_variant) > 0 {
		c, cok := parse_hex_color(entry.on_secondary_fixed_variant)
		if !cok { return {}, false }
		s.on_secondary_fixed_variant = c
	}
	if len(entry.tertiary_fixed) > 0 {
		c, cok := parse_hex_color(entry.tertiary_fixed)
		if !cok { return {}, false }
		s.tertiary_fixed = c
	}
	if len(entry.on_tertiary_fixed) > 0 {
		c, cok := parse_hex_color(entry.on_tertiary_fixed)
		if !cok { return {}, false }
		s.on_tertiary_fixed = c
	}
	if len(entry.tertiary_fixed_dim) > 0 {
		c, cok := parse_hex_color(entry.tertiary_fixed_dim)
		if !cok { return {}, false }
		s.tertiary_fixed_dim = c
	}
	if len(entry.on_tertiary_fixed_variant) > 0 {
		c, cok := parse_hex_color(entry.on_tertiary_fixed_variant)
		if !cok { return {}, false }
		s.on_tertiary_fixed_variant = c
	}
	if len(entry.surface_dim) > 0 {
		c, cok := parse_hex_color(entry.surface_dim)
		if !cok { return {}, false }
		s.surface_dim = c
	}
	if len(entry.surface_bright) > 0 {
		c, cok := parse_hex_color(entry.surface_bright)
		if !cok { return {}, false }
		s.surface_bright = c
	}
	if len(entry.surface_container_lowest) > 0 {
		c, cok := parse_hex_color(entry.surface_container_lowest)
		if !cok { return {}, false }
		s.surface_container_lowest = c
	}
	if len(entry.surface_container_low) > 0 {
		c, cok := parse_hex_color(entry.surface_container_low)
		if !cok { return {}, false }
		s.surface_container_low = c
	}
	if len(entry.surface_container) > 0 {
		c, cok := parse_hex_color(entry.surface_container)
		if !cok { return {}, false }
		s.surface_container = c
	}
	if len(entry.surface_container_high) > 0 {
		c, cok := parse_hex_color(entry.surface_container_high)
		if !cok { return {}, false }
		s.surface_container_high = c
	}
	if len(entry.surface_container_highest) > 0 {
		c, cok := parse_hex_color(entry.surface_container_highest)
		if !cok { return {}, false }
		s.surface_container_highest = c
	}
	return s, true
}

// parse_theme_builder_json parses a Material Theme Builder JSON export. Missing
// medium/high contrast schemes fall back to the standard light/dark schemes.
parse_theme_builder_json :: proc(data: []u8) -> (theme: Theme, ok: bool) {
	file: MTB_File
	if jerr := json.unmarshal(data, &file, allocator = context.temp_allocator); jerr != nil {
		return {}, false
	}
	light_entry, has_light := file.schemes["light"]
	dark_entry, has_dark := file.schemes["dark"]
	if !has_light || !has_dark { return {}, false }
	light, lok := scheme_from_entry(light_entry, DEFAULT_LIGHT)
	dark, dok := scheme_from_entry(dark_entry, DEFAULT_DARK)
	if !lok || !dok { return {}, false }

	resolve :: proc(file: ^MTB_File, name: string, fallback: Color_Scheme) -> Color_Scheme {
		entry, exists := file.schemes[name]
		if !exists { return fallback }
		s, sok := scheme_from_entry(entry, fallback)
		if !sok { return fallback }
		return s
	}

	seed, seed_ok := parse_hex_color(file.seed)
	if !seed_ok { seed = light.primary }
	theme = Theme{
		seed = seed,
		schemes = Color_Schemes{
			light = light,
			dark = dark,
			light_medium_contrast = resolve(&file, "light-medium-contrast", light),
			light_high_contrast = resolve(&file, "light-high-contrast", light),
			dark_medium_contrast = resolve(&file, "dark-medium-contrast", dark),
			dark_high_contrast = resolve(&file, "dark-high-contrast", dark),
		},
	}
	return theme, true
}

// emit_theme_odin renders a generated Odin source file containing `theme` with
// the Material Theme Builder color schemes. Typography and shapes are implicit
// Material 3 defaults.
emit_theme_odin :: proc(
	theme: ^Theme,
	package_name: string,
	symbol_name: string = "theme",
	allocator := context.allocator,
) -> string {
	sb: strings.Builder
	strings.builder_init(&sb, allocator)
	pkg := len(package_name) > 0 ? package_name : "theme"
	symbol := len(symbol_name) > 0 ? symbol_name : "theme"
	fmt.sbprintf(&sb, "// Code generated by `chiib theme generate material3`; DO NOT EDIT.\n")
	fmt.sbprintf(&sb, "package %s\n\n", pkg)
	fmt.sbprintf(&sb, "import ui \"chiib:ui\"\n")
	fmt.sbprintf(&sb, "import m3 \"chiib:widgets/material3\"\n\n")
	fmt.sbprintf(&sb, "%s :: m3.Theme{{\n", symbol)
	fmt.sbprintf(&sb, "\tseed = ui.Packed_Color(0x%08X),\n", u32(theme.seed))
	fmt.sbprintf(&sb, "\tschemes = m3.Color_Schemes{{\n")
	schemes := &theme.schemes
	fmt.sbprintf(&sb, "\t\tlight = m3.Color_Scheme{{\n")
	fmt.sbprintf(&sb, "\t\t\tprimary = ui.Packed_Color(0x%08X),\n", u32(schemes.light.primary))
	fmt.sbprintf(&sb, "\t\t\tsurface_tint = ui.Packed_Color(0x%08X),\n", u32(schemes.light.surface_tint))
	fmt.sbprintf(&sb, "\t\t\ton_primary = ui.Packed_Color(0x%08X),\n", u32(schemes.light.on_primary))
	fmt.sbprintf(&sb, "\t\t\tprimary_container = ui.Packed_Color(0x%08X),\n", u32(schemes.light.primary_container))
	fmt.sbprintf(&sb, "\t\t\ton_primary_container = ui.Packed_Color(0x%08X),\n", u32(schemes.light.on_primary_container))
	fmt.sbprintf(&sb, "\t\t\tsecondary = ui.Packed_Color(0x%08X),\n", u32(schemes.light.secondary))
	fmt.sbprintf(&sb, "\t\t\ton_secondary = ui.Packed_Color(0x%08X),\n", u32(schemes.light.on_secondary))
	fmt.sbprintf(&sb, "\t\t\tsecondary_container = ui.Packed_Color(0x%08X),\n", u32(schemes.light.secondary_container))
	fmt.sbprintf(&sb, "\t\t\ton_secondary_container = ui.Packed_Color(0x%08X),\n", u32(schemes.light.on_secondary_container))
	fmt.sbprintf(&sb, "\t\t\ttertiary = ui.Packed_Color(0x%08X),\n", u32(schemes.light.tertiary))
	fmt.sbprintf(&sb, "\t\t\ton_tertiary = ui.Packed_Color(0x%08X),\n", u32(schemes.light.on_tertiary))
	fmt.sbprintf(&sb, "\t\t\ttertiary_container = ui.Packed_Color(0x%08X),\n", u32(schemes.light.tertiary_container))
	fmt.sbprintf(&sb, "\t\t\ton_tertiary_container = ui.Packed_Color(0x%08X),\n", u32(schemes.light.on_tertiary_container))
	fmt.sbprintf(&sb, "\t\t\terror = ui.Packed_Color(0x%08X),\n", u32(schemes.light.error))
	fmt.sbprintf(&sb, "\t\t\ton_error = ui.Packed_Color(0x%08X),\n", u32(schemes.light.on_error))
	fmt.sbprintf(&sb, "\t\t\terror_container = ui.Packed_Color(0x%08X),\n", u32(schemes.light.error_container))
	fmt.sbprintf(&sb, "\t\t\ton_error_container = ui.Packed_Color(0x%08X),\n", u32(schemes.light.on_error_container))
	fmt.sbprintf(&sb, "\t\t\tbackground = ui.Packed_Color(0x%08X),\n", u32(schemes.light.background))
	fmt.sbprintf(&sb, "\t\t\ton_background = ui.Packed_Color(0x%08X),\n", u32(schemes.light.on_background))
	fmt.sbprintf(&sb, "\t\t\tsurface = ui.Packed_Color(0x%08X),\n", u32(schemes.light.surface))
	fmt.sbprintf(&sb, "\t\t\ton_surface = ui.Packed_Color(0x%08X),\n", u32(schemes.light.on_surface))
	fmt.sbprintf(&sb, "\t\t\tsurface_variant = ui.Packed_Color(0x%08X),\n", u32(schemes.light.surface_variant))
	fmt.sbprintf(&sb, "\t\t\ton_surface_variant = ui.Packed_Color(0x%08X),\n", u32(schemes.light.on_surface_variant))
	fmt.sbprintf(&sb, "\t\t\toutline = ui.Packed_Color(0x%08X),\n", u32(schemes.light.outline))
	fmt.sbprintf(&sb, "\t\t\toutline_variant = ui.Packed_Color(0x%08X),\n", u32(schemes.light.outline_variant))
	fmt.sbprintf(&sb, "\t\t\tshadow = ui.Packed_Color(0x%08X),\n", u32(schemes.light.shadow))
	fmt.sbprintf(&sb, "\t\t\tscrim = ui.Packed_Color(0x%08X),\n", u32(schemes.light.scrim))
	fmt.sbprintf(&sb, "\t\t\tinverse_surface = ui.Packed_Color(0x%08X),\n", u32(schemes.light.inverse_surface))
	fmt.sbprintf(&sb, "\t\t\tinverse_on_surface = ui.Packed_Color(0x%08X),\n", u32(schemes.light.inverse_on_surface))
	fmt.sbprintf(&sb, "\t\t\tinverse_primary = ui.Packed_Color(0x%08X),\n", u32(schemes.light.inverse_primary))
	fmt.sbprintf(&sb, "\t\t\tprimary_fixed = ui.Packed_Color(0x%08X),\n", u32(schemes.light.primary_fixed))
	fmt.sbprintf(&sb, "\t\t\ton_primary_fixed = ui.Packed_Color(0x%08X),\n", u32(schemes.light.on_primary_fixed))
	fmt.sbprintf(&sb, "\t\t\tprimary_fixed_dim = ui.Packed_Color(0x%08X),\n", u32(schemes.light.primary_fixed_dim))
	fmt.sbprintf(&sb, "\t\t\ton_primary_fixed_variant = ui.Packed_Color(0x%08X),\n", u32(schemes.light.on_primary_fixed_variant))
	fmt.sbprintf(&sb, "\t\t\tsecondary_fixed = ui.Packed_Color(0x%08X),\n", u32(schemes.light.secondary_fixed))
	fmt.sbprintf(&sb, "\t\t\ton_secondary_fixed = ui.Packed_Color(0x%08X),\n", u32(schemes.light.on_secondary_fixed))
	fmt.sbprintf(&sb, "\t\t\tsecondary_fixed_dim = ui.Packed_Color(0x%08X),\n", u32(schemes.light.secondary_fixed_dim))
	fmt.sbprintf(&sb, "\t\t\ton_secondary_fixed_variant = ui.Packed_Color(0x%08X),\n", u32(schemes.light.on_secondary_fixed_variant))
	fmt.sbprintf(&sb, "\t\t\ttertiary_fixed = ui.Packed_Color(0x%08X),\n", u32(schemes.light.tertiary_fixed))
	fmt.sbprintf(&sb, "\t\t\ton_tertiary_fixed = ui.Packed_Color(0x%08X),\n", u32(schemes.light.on_tertiary_fixed))
	fmt.sbprintf(&sb, "\t\t\ttertiary_fixed_dim = ui.Packed_Color(0x%08X),\n", u32(schemes.light.tertiary_fixed_dim))
	fmt.sbprintf(&sb, "\t\t\ton_tertiary_fixed_variant = ui.Packed_Color(0x%08X),\n", u32(schemes.light.on_tertiary_fixed_variant))
	fmt.sbprintf(&sb, "\t\t\tsurface_dim = ui.Packed_Color(0x%08X),\n", u32(schemes.light.surface_dim))
	fmt.sbprintf(&sb, "\t\t\tsurface_bright = ui.Packed_Color(0x%08X),\n", u32(schemes.light.surface_bright))
	fmt.sbprintf(&sb, "\t\t\tsurface_container_lowest = ui.Packed_Color(0x%08X),\n", u32(schemes.light.surface_container_lowest))
	fmt.sbprintf(&sb, "\t\t\tsurface_container_low = ui.Packed_Color(0x%08X),\n", u32(schemes.light.surface_container_low))
	fmt.sbprintf(&sb, "\t\t\tsurface_container = ui.Packed_Color(0x%08X),\n", u32(schemes.light.surface_container))
	fmt.sbprintf(&sb, "\t\t\tsurface_container_high = ui.Packed_Color(0x%08X),\n", u32(schemes.light.surface_container_high))
	fmt.sbprintf(&sb, "\t\t\tsurface_container_highest = ui.Packed_Color(0x%08X),\n", u32(schemes.light.surface_container_highest))
	fmt.sbprintf(&sb, "\t\t}},\n")
	fmt.sbprintf(&sb, "\t\tdark = m3.Color_Scheme{{\n")
	fmt.sbprintf(&sb, "\t\t\tprimary = ui.Packed_Color(0x%08X),\n", u32(schemes.dark.primary))
	fmt.sbprintf(&sb, "\t\t\tsurface_tint = ui.Packed_Color(0x%08X),\n", u32(schemes.dark.surface_tint))
	fmt.sbprintf(&sb, "\t\t\ton_primary = ui.Packed_Color(0x%08X),\n", u32(schemes.dark.on_primary))
	fmt.sbprintf(&sb, "\t\t\tprimary_container = ui.Packed_Color(0x%08X),\n", u32(schemes.dark.primary_container))
	fmt.sbprintf(&sb, "\t\t\ton_primary_container = ui.Packed_Color(0x%08X),\n", u32(schemes.dark.on_primary_container))
	fmt.sbprintf(&sb, "\t\t\tsecondary = ui.Packed_Color(0x%08X),\n", u32(schemes.dark.secondary))
	fmt.sbprintf(&sb, "\t\t\ton_secondary = ui.Packed_Color(0x%08X),\n", u32(schemes.dark.on_secondary))
	fmt.sbprintf(&sb, "\t\t\tsecondary_container = ui.Packed_Color(0x%08X),\n", u32(schemes.dark.secondary_container))
	fmt.sbprintf(&sb, "\t\t\ton_secondary_container = ui.Packed_Color(0x%08X),\n", u32(schemes.dark.on_secondary_container))
	fmt.sbprintf(&sb, "\t\t\ttertiary = ui.Packed_Color(0x%08X),\n", u32(schemes.dark.tertiary))
	fmt.sbprintf(&sb, "\t\t\ton_tertiary = ui.Packed_Color(0x%08X),\n", u32(schemes.dark.on_tertiary))
	fmt.sbprintf(&sb, "\t\t\ttertiary_container = ui.Packed_Color(0x%08X),\n", u32(schemes.dark.tertiary_container))
	fmt.sbprintf(&sb, "\t\t\ton_tertiary_container = ui.Packed_Color(0x%08X),\n", u32(schemes.dark.on_tertiary_container))
	fmt.sbprintf(&sb, "\t\t\terror = ui.Packed_Color(0x%08X),\n", u32(schemes.dark.error))
	fmt.sbprintf(&sb, "\t\t\ton_error = ui.Packed_Color(0x%08X),\n", u32(schemes.dark.on_error))
	fmt.sbprintf(&sb, "\t\t\terror_container = ui.Packed_Color(0x%08X),\n", u32(schemes.dark.error_container))
	fmt.sbprintf(&sb, "\t\t\ton_error_container = ui.Packed_Color(0x%08X),\n", u32(schemes.dark.on_error_container))
	fmt.sbprintf(&sb, "\t\t\tbackground = ui.Packed_Color(0x%08X),\n", u32(schemes.dark.background))
	fmt.sbprintf(&sb, "\t\t\ton_background = ui.Packed_Color(0x%08X),\n", u32(schemes.dark.on_background))
	fmt.sbprintf(&sb, "\t\t\tsurface = ui.Packed_Color(0x%08X),\n", u32(schemes.dark.surface))
	fmt.sbprintf(&sb, "\t\t\ton_surface = ui.Packed_Color(0x%08X),\n", u32(schemes.dark.on_surface))
	fmt.sbprintf(&sb, "\t\t\tsurface_variant = ui.Packed_Color(0x%08X),\n", u32(schemes.dark.surface_variant))
	fmt.sbprintf(&sb, "\t\t\ton_surface_variant = ui.Packed_Color(0x%08X),\n", u32(schemes.dark.on_surface_variant))
	fmt.sbprintf(&sb, "\t\t\toutline = ui.Packed_Color(0x%08X),\n", u32(schemes.dark.outline))
	fmt.sbprintf(&sb, "\t\t\toutline_variant = ui.Packed_Color(0x%08X),\n", u32(schemes.dark.outline_variant))
	fmt.sbprintf(&sb, "\t\t\tshadow = ui.Packed_Color(0x%08X),\n", u32(schemes.dark.shadow))
	fmt.sbprintf(&sb, "\t\t\tscrim = ui.Packed_Color(0x%08X),\n", u32(schemes.dark.scrim))
	fmt.sbprintf(&sb, "\t\t\tinverse_surface = ui.Packed_Color(0x%08X),\n", u32(schemes.dark.inverse_surface))
	fmt.sbprintf(&sb, "\t\t\tinverse_on_surface = ui.Packed_Color(0x%08X),\n", u32(schemes.dark.inverse_on_surface))
	fmt.sbprintf(&sb, "\t\t\tinverse_primary = ui.Packed_Color(0x%08X),\n", u32(schemes.dark.inverse_primary))
	fmt.sbprintf(&sb, "\t\t\tprimary_fixed = ui.Packed_Color(0x%08X),\n", u32(schemes.dark.primary_fixed))
	fmt.sbprintf(&sb, "\t\t\ton_primary_fixed = ui.Packed_Color(0x%08X),\n", u32(schemes.dark.on_primary_fixed))
	fmt.sbprintf(&sb, "\t\t\tprimary_fixed_dim = ui.Packed_Color(0x%08X),\n", u32(schemes.dark.primary_fixed_dim))
	fmt.sbprintf(&sb, "\t\t\ton_primary_fixed_variant = ui.Packed_Color(0x%08X),\n", u32(schemes.dark.on_primary_fixed_variant))
	fmt.sbprintf(&sb, "\t\t\tsecondary_fixed = ui.Packed_Color(0x%08X),\n", u32(schemes.dark.secondary_fixed))
	fmt.sbprintf(&sb, "\t\t\ton_secondary_fixed = ui.Packed_Color(0x%08X),\n", u32(schemes.dark.on_secondary_fixed))
	fmt.sbprintf(&sb, "\t\t\tsecondary_fixed_dim = ui.Packed_Color(0x%08X),\n", u32(schemes.dark.secondary_fixed_dim))
	fmt.sbprintf(&sb, "\t\t\ton_secondary_fixed_variant = ui.Packed_Color(0x%08X),\n", u32(schemes.dark.on_secondary_fixed_variant))
	fmt.sbprintf(&sb, "\t\t\ttertiary_fixed = ui.Packed_Color(0x%08X),\n", u32(schemes.dark.tertiary_fixed))
	fmt.sbprintf(&sb, "\t\t\ton_tertiary_fixed = ui.Packed_Color(0x%08X),\n", u32(schemes.dark.on_tertiary_fixed))
	fmt.sbprintf(&sb, "\t\t\ttertiary_fixed_dim = ui.Packed_Color(0x%08X),\n", u32(schemes.dark.tertiary_fixed_dim))
	fmt.sbprintf(&sb, "\t\t\ton_tertiary_fixed_variant = ui.Packed_Color(0x%08X),\n", u32(schemes.dark.on_tertiary_fixed_variant))
	fmt.sbprintf(&sb, "\t\t\tsurface_dim = ui.Packed_Color(0x%08X),\n", u32(schemes.dark.surface_dim))
	fmt.sbprintf(&sb, "\t\t\tsurface_bright = ui.Packed_Color(0x%08X),\n", u32(schemes.dark.surface_bright))
	fmt.sbprintf(&sb, "\t\t\tsurface_container_lowest = ui.Packed_Color(0x%08X),\n", u32(schemes.dark.surface_container_lowest))
	fmt.sbprintf(&sb, "\t\t\tsurface_container_low = ui.Packed_Color(0x%08X),\n", u32(schemes.dark.surface_container_low))
	fmt.sbprintf(&sb, "\t\t\tsurface_container = ui.Packed_Color(0x%08X),\n", u32(schemes.dark.surface_container))
	fmt.sbprintf(&sb, "\t\t\tsurface_container_high = ui.Packed_Color(0x%08X),\n", u32(schemes.dark.surface_container_high))
	fmt.sbprintf(&sb, "\t\t\tsurface_container_highest = ui.Packed_Color(0x%08X),\n", u32(schemes.dark.surface_container_highest))
	fmt.sbprintf(&sb, "\t\t}},\n")
	fmt.sbprintf(&sb, "\t\tlight_medium_contrast = m3.Color_Scheme{{\n")
	fmt.sbprintf(&sb, "\t\t\tprimary = ui.Packed_Color(0x%08X),\n", u32(schemes.light_medium_contrast.primary))
	fmt.sbprintf(&sb, "\t\t\tsurface_tint = ui.Packed_Color(0x%08X),\n", u32(schemes.light_medium_contrast.surface_tint))
	fmt.sbprintf(&sb, "\t\t\ton_primary = ui.Packed_Color(0x%08X),\n", u32(schemes.light_medium_contrast.on_primary))
	fmt.sbprintf(&sb, "\t\t\tprimary_container = ui.Packed_Color(0x%08X),\n", u32(schemes.light_medium_contrast.primary_container))
	fmt.sbprintf(&sb, "\t\t\ton_primary_container = ui.Packed_Color(0x%08X),\n", u32(schemes.light_medium_contrast.on_primary_container))
	fmt.sbprintf(&sb, "\t\t\tsecondary = ui.Packed_Color(0x%08X),\n", u32(schemes.light_medium_contrast.secondary))
	fmt.sbprintf(&sb, "\t\t\ton_secondary = ui.Packed_Color(0x%08X),\n", u32(schemes.light_medium_contrast.on_secondary))
	fmt.sbprintf(&sb, "\t\t\tsecondary_container = ui.Packed_Color(0x%08X),\n", u32(schemes.light_medium_contrast.secondary_container))
	fmt.sbprintf(&sb, "\t\t\ton_secondary_container = ui.Packed_Color(0x%08X),\n", u32(schemes.light_medium_contrast.on_secondary_container))
	fmt.sbprintf(&sb, "\t\t\ttertiary = ui.Packed_Color(0x%08X),\n", u32(schemes.light_medium_contrast.tertiary))
	fmt.sbprintf(&sb, "\t\t\ton_tertiary = ui.Packed_Color(0x%08X),\n", u32(schemes.light_medium_contrast.on_tertiary))
	fmt.sbprintf(&sb, "\t\t\ttertiary_container = ui.Packed_Color(0x%08X),\n", u32(schemes.light_medium_contrast.tertiary_container))
	fmt.sbprintf(&sb, "\t\t\ton_tertiary_container = ui.Packed_Color(0x%08X),\n", u32(schemes.light_medium_contrast.on_tertiary_container))
	fmt.sbprintf(&sb, "\t\t\terror = ui.Packed_Color(0x%08X),\n", u32(schemes.light_medium_contrast.error))
	fmt.sbprintf(&sb, "\t\t\ton_error = ui.Packed_Color(0x%08X),\n", u32(schemes.light_medium_contrast.on_error))
	fmt.sbprintf(&sb, "\t\t\terror_container = ui.Packed_Color(0x%08X),\n", u32(schemes.light_medium_contrast.error_container))
	fmt.sbprintf(&sb, "\t\t\ton_error_container = ui.Packed_Color(0x%08X),\n", u32(schemes.light_medium_contrast.on_error_container))
	fmt.sbprintf(&sb, "\t\t\tbackground = ui.Packed_Color(0x%08X),\n", u32(schemes.light_medium_contrast.background))
	fmt.sbprintf(&sb, "\t\t\ton_background = ui.Packed_Color(0x%08X),\n", u32(schemes.light_medium_contrast.on_background))
	fmt.sbprintf(&sb, "\t\t\tsurface = ui.Packed_Color(0x%08X),\n", u32(schemes.light_medium_contrast.surface))
	fmt.sbprintf(&sb, "\t\t\ton_surface = ui.Packed_Color(0x%08X),\n", u32(schemes.light_medium_contrast.on_surface))
	fmt.sbprintf(&sb, "\t\t\tsurface_variant = ui.Packed_Color(0x%08X),\n", u32(schemes.light_medium_contrast.surface_variant))
	fmt.sbprintf(&sb, "\t\t\ton_surface_variant = ui.Packed_Color(0x%08X),\n", u32(schemes.light_medium_contrast.on_surface_variant))
	fmt.sbprintf(&sb, "\t\t\toutline = ui.Packed_Color(0x%08X),\n", u32(schemes.light_medium_contrast.outline))
	fmt.sbprintf(&sb, "\t\t\toutline_variant = ui.Packed_Color(0x%08X),\n", u32(schemes.light_medium_contrast.outline_variant))
	fmt.sbprintf(&sb, "\t\t\tshadow = ui.Packed_Color(0x%08X),\n", u32(schemes.light_medium_contrast.shadow))
	fmt.sbprintf(&sb, "\t\t\tscrim = ui.Packed_Color(0x%08X),\n", u32(schemes.light_medium_contrast.scrim))
	fmt.sbprintf(&sb, "\t\t\tinverse_surface = ui.Packed_Color(0x%08X),\n", u32(schemes.light_medium_contrast.inverse_surface))
	fmt.sbprintf(&sb, "\t\t\tinverse_on_surface = ui.Packed_Color(0x%08X),\n", u32(schemes.light_medium_contrast.inverse_on_surface))
	fmt.sbprintf(&sb, "\t\t\tinverse_primary = ui.Packed_Color(0x%08X),\n", u32(schemes.light_medium_contrast.inverse_primary))
	fmt.sbprintf(&sb, "\t\t\tprimary_fixed = ui.Packed_Color(0x%08X),\n", u32(schemes.light_medium_contrast.primary_fixed))
	fmt.sbprintf(&sb, "\t\t\ton_primary_fixed = ui.Packed_Color(0x%08X),\n", u32(schemes.light_medium_contrast.on_primary_fixed))
	fmt.sbprintf(&sb, "\t\t\tprimary_fixed_dim = ui.Packed_Color(0x%08X),\n", u32(schemes.light_medium_contrast.primary_fixed_dim))
	fmt.sbprintf(&sb, "\t\t\ton_primary_fixed_variant = ui.Packed_Color(0x%08X),\n", u32(schemes.light_medium_contrast.on_primary_fixed_variant))
	fmt.sbprintf(&sb, "\t\t\tsecondary_fixed = ui.Packed_Color(0x%08X),\n", u32(schemes.light_medium_contrast.secondary_fixed))
	fmt.sbprintf(&sb, "\t\t\ton_secondary_fixed = ui.Packed_Color(0x%08X),\n", u32(schemes.light_medium_contrast.on_secondary_fixed))
	fmt.sbprintf(&sb, "\t\t\tsecondary_fixed_dim = ui.Packed_Color(0x%08X),\n", u32(schemes.light_medium_contrast.secondary_fixed_dim))
	fmt.sbprintf(&sb, "\t\t\ton_secondary_fixed_variant = ui.Packed_Color(0x%08X),\n", u32(schemes.light_medium_contrast.on_secondary_fixed_variant))
	fmt.sbprintf(&sb, "\t\t\ttertiary_fixed = ui.Packed_Color(0x%08X),\n", u32(schemes.light_medium_contrast.tertiary_fixed))
	fmt.sbprintf(&sb, "\t\t\ton_tertiary_fixed = ui.Packed_Color(0x%08X),\n", u32(schemes.light_medium_contrast.on_tertiary_fixed))
	fmt.sbprintf(&sb, "\t\t\ttertiary_fixed_dim = ui.Packed_Color(0x%08X),\n", u32(schemes.light_medium_contrast.tertiary_fixed_dim))
	fmt.sbprintf(&sb, "\t\t\ton_tertiary_fixed_variant = ui.Packed_Color(0x%08X),\n", u32(schemes.light_medium_contrast.on_tertiary_fixed_variant))
	fmt.sbprintf(&sb, "\t\t\tsurface_dim = ui.Packed_Color(0x%08X),\n", u32(schemes.light_medium_contrast.surface_dim))
	fmt.sbprintf(&sb, "\t\t\tsurface_bright = ui.Packed_Color(0x%08X),\n", u32(schemes.light_medium_contrast.surface_bright))
	fmt.sbprintf(&sb, "\t\t\tsurface_container_lowest = ui.Packed_Color(0x%08X),\n", u32(schemes.light_medium_contrast.surface_container_lowest))
	fmt.sbprintf(&sb, "\t\t\tsurface_container_low = ui.Packed_Color(0x%08X),\n", u32(schemes.light_medium_contrast.surface_container_low))
	fmt.sbprintf(&sb, "\t\t\tsurface_container = ui.Packed_Color(0x%08X),\n", u32(schemes.light_medium_contrast.surface_container))
	fmt.sbprintf(&sb, "\t\t\tsurface_container_high = ui.Packed_Color(0x%08X),\n", u32(schemes.light_medium_contrast.surface_container_high))
	fmt.sbprintf(&sb, "\t\t\tsurface_container_highest = ui.Packed_Color(0x%08X),\n", u32(schemes.light_medium_contrast.surface_container_highest))
	fmt.sbprintf(&sb, "\t\t}},\n")
	fmt.sbprintf(&sb, "\t\tlight_high_contrast = m3.Color_Scheme{{\n")
	fmt.sbprintf(&sb, "\t\t\tprimary = ui.Packed_Color(0x%08X),\n", u32(schemes.light_high_contrast.primary))
	fmt.sbprintf(&sb, "\t\t\tsurface_tint = ui.Packed_Color(0x%08X),\n", u32(schemes.light_high_contrast.surface_tint))
	fmt.sbprintf(&sb, "\t\t\ton_primary = ui.Packed_Color(0x%08X),\n", u32(schemes.light_high_contrast.on_primary))
	fmt.sbprintf(&sb, "\t\t\tprimary_container = ui.Packed_Color(0x%08X),\n", u32(schemes.light_high_contrast.primary_container))
	fmt.sbprintf(&sb, "\t\t\ton_primary_container = ui.Packed_Color(0x%08X),\n", u32(schemes.light_high_contrast.on_primary_container))
	fmt.sbprintf(&sb, "\t\t\tsecondary = ui.Packed_Color(0x%08X),\n", u32(schemes.light_high_contrast.secondary))
	fmt.sbprintf(&sb, "\t\t\ton_secondary = ui.Packed_Color(0x%08X),\n", u32(schemes.light_high_contrast.on_secondary))
	fmt.sbprintf(&sb, "\t\t\tsecondary_container = ui.Packed_Color(0x%08X),\n", u32(schemes.light_high_contrast.secondary_container))
	fmt.sbprintf(&sb, "\t\t\ton_secondary_container = ui.Packed_Color(0x%08X),\n", u32(schemes.light_high_contrast.on_secondary_container))
	fmt.sbprintf(&sb, "\t\t\ttertiary = ui.Packed_Color(0x%08X),\n", u32(schemes.light_high_contrast.tertiary))
	fmt.sbprintf(&sb, "\t\t\ton_tertiary = ui.Packed_Color(0x%08X),\n", u32(schemes.light_high_contrast.on_tertiary))
	fmt.sbprintf(&sb, "\t\t\ttertiary_container = ui.Packed_Color(0x%08X),\n", u32(schemes.light_high_contrast.tertiary_container))
	fmt.sbprintf(&sb, "\t\t\ton_tertiary_container = ui.Packed_Color(0x%08X),\n", u32(schemes.light_high_contrast.on_tertiary_container))
	fmt.sbprintf(&sb, "\t\t\terror = ui.Packed_Color(0x%08X),\n", u32(schemes.light_high_contrast.error))
	fmt.sbprintf(&sb, "\t\t\ton_error = ui.Packed_Color(0x%08X),\n", u32(schemes.light_high_contrast.on_error))
	fmt.sbprintf(&sb, "\t\t\terror_container = ui.Packed_Color(0x%08X),\n", u32(schemes.light_high_contrast.error_container))
	fmt.sbprintf(&sb, "\t\t\ton_error_container = ui.Packed_Color(0x%08X),\n", u32(schemes.light_high_contrast.on_error_container))
	fmt.sbprintf(&sb, "\t\t\tbackground = ui.Packed_Color(0x%08X),\n", u32(schemes.light_high_contrast.background))
	fmt.sbprintf(&sb, "\t\t\ton_background = ui.Packed_Color(0x%08X),\n", u32(schemes.light_high_contrast.on_background))
	fmt.sbprintf(&sb, "\t\t\tsurface = ui.Packed_Color(0x%08X),\n", u32(schemes.light_high_contrast.surface))
	fmt.sbprintf(&sb, "\t\t\ton_surface = ui.Packed_Color(0x%08X),\n", u32(schemes.light_high_contrast.on_surface))
	fmt.sbprintf(&sb, "\t\t\tsurface_variant = ui.Packed_Color(0x%08X),\n", u32(schemes.light_high_contrast.surface_variant))
	fmt.sbprintf(&sb, "\t\t\ton_surface_variant = ui.Packed_Color(0x%08X),\n", u32(schemes.light_high_contrast.on_surface_variant))
	fmt.sbprintf(&sb, "\t\t\toutline = ui.Packed_Color(0x%08X),\n", u32(schemes.light_high_contrast.outline))
	fmt.sbprintf(&sb, "\t\t\toutline_variant = ui.Packed_Color(0x%08X),\n", u32(schemes.light_high_contrast.outline_variant))
	fmt.sbprintf(&sb, "\t\t\tshadow = ui.Packed_Color(0x%08X),\n", u32(schemes.light_high_contrast.shadow))
	fmt.sbprintf(&sb, "\t\t\tscrim = ui.Packed_Color(0x%08X),\n", u32(schemes.light_high_contrast.scrim))
	fmt.sbprintf(&sb, "\t\t\tinverse_surface = ui.Packed_Color(0x%08X),\n", u32(schemes.light_high_contrast.inverse_surface))
	fmt.sbprintf(&sb, "\t\t\tinverse_on_surface = ui.Packed_Color(0x%08X),\n", u32(schemes.light_high_contrast.inverse_on_surface))
	fmt.sbprintf(&sb, "\t\t\tinverse_primary = ui.Packed_Color(0x%08X),\n", u32(schemes.light_high_contrast.inverse_primary))
	fmt.sbprintf(&sb, "\t\t\tprimary_fixed = ui.Packed_Color(0x%08X),\n", u32(schemes.light_high_contrast.primary_fixed))
	fmt.sbprintf(&sb, "\t\t\ton_primary_fixed = ui.Packed_Color(0x%08X),\n", u32(schemes.light_high_contrast.on_primary_fixed))
	fmt.sbprintf(&sb, "\t\t\tprimary_fixed_dim = ui.Packed_Color(0x%08X),\n", u32(schemes.light_high_contrast.primary_fixed_dim))
	fmt.sbprintf(&sb, "\t\t\ton_primary_fixed_variant = ui.Packed_Color(0x%08X),\n", u32(schemes.light_high_contrast.on_primary_fixed_variant))
	fmt.sbprintf(&sb, "\t\t\tsecondary_fixed = ui.Packed_Color(0x%08X),\n", u32(schemes.light_high_contrast.secondary_fixed))
	fmt.sbprintf(&sb, "\t\t\ton_secondary_fixed = ui.Packed_Color(0x%08X),\n", u32(schemes.light_high_contrast.on_secondary_fixed))
	fmt.sbprintf(&sb, "\t\t\tsecondary_fixed_dim = ui.Packed_Color(0x%08X),\n", u32(schemes.light_high_contrast.secondary_fixed_dim))
	fmt.sbprintf(&sb, "\t\t\ton_secondary_fixed_variant = ui.Packed_Color(0x%08X),\n", u32(schemes.light_high_contrast.on_secondary_fixed_variant))
	fmt.sbprintf(&sb, "\t\t\ttertiary_fixed = ui.Packed_Color(0x%08X),\n", u32(schemes.light_high_contrast.tertiary_fixed))
	fmt.sbprintf(&sb, "\t\t\ton_tertiary_fixed = ui.Packed_Color(0x%08X),\n", u32(schemes.light_high_contrast.on_tertiary_fixed))
	fmt.sbprintf(&sb, "\t\t\ttertiary_fixed_dim = ui.Packed_Color(0x%08X),\n", u32(schemes.light_high_contrast.tertiary_fixed_dim))
	fmt.sbprintf(&sb, "\t\t\ton_tertiary_fixed_variant = ui.Packed_Color(0x%08X),\n", u32(schemes.light_high_contrast.on_tertiary_fixed_variant))
	fmt.sbprintf(&sb, "\t\t\tsurface_dim = ui.Packed_Color(0x%08X),\n", u32(schemes.light_high_contrast.surface_dim))
	fmt.sbprintf(&sb, "\t\t\tsurface_bright = ui.Packed_Color(0x%08X),\n", u32(schemes.light_high_contrast.surface_bright))
	fmt.sbprintf(&sb, "\t\t\tsurface_container_lowest = ui.Packed_Color(0x%08X),\n", u32(schemes.light_high_contrast.surface_container_lowest))
	fmt.sbprintf(&sb, "\t\t\tsurface_container_low = ui.Packed_Color(0x%08X),\n", u32(schemes.light_high_contrast.surface_container_low))
	fmt.sbprintf(&sb, "\t\t\tsurface_container = ui.Packed_Color(0x%08X),\n", u32(schemes.light_high_contrast.surface_container))
	fmt.sbprintf(&sb, "\t\t\tsurface_container_high = ui.Packed_Color(0x%08X),\n", u32(schemes.light_high_contrast.surface_container_high))
	fmt.sbprintf(&sb, "\t\t\tsurface_container_highest = ui.Packed_Color(0x%08X),\n", u32(schemes.light_high_contrast.surface_container_highest))
	fmt.sbprintf(&sb, "\t\t}},\n")
	fmt.sbprintf(&sb, "\t\tdark_medium_contrast = m3.Color_Scheme{{\n")
	fmt.sbprintf(&sb, "\t\t\tprimary = ui.Packed_Color(0x%08X),\n", u32(schemes.dark_medium_contrast.primary))
	fmt.sbprintf(&sb, "\t\t\tsurface_tint = ui.Packed_Color(0x%08X),\n", u32(schemes.dark_medium_contrast.surface_tint))
	fmt.sbprintf(&sb, "\t\t\ton_primary = ui.Packed_Color(0x%08X),\n", u32(schemes.dark_medium_contrast.on_primary))
	fmt.sbprintf(&sb, "\t\t\tprimary_container = ui.Packed_Color(0x%08X),\n", u32(schemes.dark_medium_contrast.primary_container))
	fmt.sbprintf(&sb, "\t\t\ton_primary_container = ui.Packed_Color(0x%08X),\n", u32(schemes.dark_medium_contrast.on_primary_container))
	fmt.sbprintf(&sb, "\t\t\tsecondary = ui.Packed_Color(0x%08X),\n", u32(schemes.dark_medium_contrast.secondary))
	fmt.sbprintf(&sb, "\t\t\ton_secondary = ui.Packed_Color(0x%08X),\n", u32(schemes.dark_medium_contrast.on_secondary))
	fmt.sbprintf(&sb, "\t\t\tsecondary_container = ui.Packed_Color(0x%08X),\n", u32(schemes.dark_medium_contrast.secondary_container))
	fmt.sbprintf(&sb, "\t\t\ton_secondary_container = ui.Packed_Color(0x%08X),\n", u32(schemes.dark_medium_contrast.on_secondary_container))
	fmt.sbprintf(&sb, "\t\t\ttertiary = ui.Packed_Color(0x%08X),\n", u32(schemes.dark_medium_contrast.tertiary))
	fmt.sbprintf(&sb, "\t\t\ton_tertiary = ui.Packed_Color(0x%08X),\n", u32(schemes.dark_medium_contrast.on_tertiary))
	fmt.sbprintf(&sb, "\t\t\ttertiary_container = ui.Packed_Color(0x%08X),\n", u32(schemes.dark_medium_contrast.tertiary_container))
	fmt.sbprintf(&sb, "\t\t\ton_tertiary_container = ui.Packed_Color(0x%08X),\n", u32(schemes.dark_medium_contrast.on_tertiary_container))
	fmt.sbprintf(&sb, "\t\t\terror = ui.Packed_Color(0x%08X),\n", u32(schemes.dark_medium_contrast.error))
	fmt.sbprintf(&sb, "\t\t\ton_error = ui.Packed_Color(0x%08X),\n", u32(schemes.dark_medium_contrast.on_error))
	fmt.sbprintf(&sb, "\t\t\terror_container = ui.Packed_Color(0x%08X),\n", u32(schemes.dark_medium_contrast.error_container))
	fmt.sbprintf(&sb, "\t\t\ton_error_container = ui.Packed_Color(0x%08X),\n", u32(schemes.dark_medium_contrast.on_error_container))
	fmt.sbprintf(&sb, "\t\t\tbackground = ui.Packed_Color(0x%08X),\n", u32(schemes.dark_medium_contrast.background))
	fmt.sbprintf(&sb, "\t\t\ton_background = ui.Packed_Color(0x%08X),\n", u32(schemes.dark_medium_contrast.on_background))
	fmt.sbprintf(&sb, "\t\t\tsurface = ui.Packed_Color(0x%08X),\n", u32(schemes.dark_medium_contrast.surface))
	fmt.sbprintf(&sb, "\t\t\ton_surface = ui.Packed_Color(0x%08X),\n", u32(schemes.dark_medium_contrast.on_surface))
	fmt.sbprintf(&sb, "\t\t\tsurface_variant = ui.Packed_Color(0x%08X),\n", u32(schemes.dark_medium_contrast.surface_variant))
	fmt.sbprintf(&sb, "\t\t\ton_surface_variant = ui.Packed_Color(0x%08X),\n", u32(schemes.dark_medium_contrast.on_surface_variant))
	fmt.sbprintf(&sb, "\t\t\toutline = ui.Packed_Color(0x%08X),\n", u32(schemes.dark_medium_contrast.outline))
	fmt.sbprintf(&sb, "\t\t\toutline_variant = ui.Packed_Color(0x%08X),\n", u32(schemes.dark_medium_contrast.outline_variant))
	fmt.sbprintf(&sb, "\t\t\tshadow = ui.Packed_Color(0x%08X),\n", u32(schemes.dark_medium_contrast.shadow))
	fmt.sbprintf(&sb, "\t\t\tscrim = ui.Packed_Color(0x%08X),\n", u32(schemes.dark_medium_contrast.scrim))
	fmt.sbprintf(&sb, "\t\t\tinverse_surface = ui.Packed_Color(0x%08X),\n", u32(schemes.dark_medium_contrast.inverse_surface))
	fmt.sbprintf(&sb, "\t\t\tinverse_on_surface = ui.Packed_Color(0x%08X),\n", u32(schemes.dark_medium_contrast.inverse_on_surface))
	fmt.sbprintf(&sb, "\t\t\tinverse_primary = ui.Packed_Color(0x%08X),\n", u32(schemes.dark_medium_contrast.inverse_primary))
	fmt.sbprintf(&sb, "\t\t\tprimary_fixed = ui.Packed_Color(0x%08X),\n", u32(schemes.dark_medium_contrast.primary_fixed))
	fmt.sbprintf(&sb, "\t\t\ton_primary_fixed = ui.Packed_Color(0x%08X),\n", u32(schemes.dark_medium_contrast.on_primary_fixed))
	fmt.sbprintf(&sb, "\t\t\tprimary_fixed_dim = ui.Packed_Color(0x%08X),\n", u32(schemes.dark_medium_contrast.primary_fixed_dim))
	fmt.sbprintf(&sb, "\t\t\ton_primary_fixed_variant = ui.Packed_Color(0x%08X),\n", u32(schemes.dark_medium_contrast.on_primary_fixed_variant))
	fmt.sbprintf(&sb, "\t\t\tsecondary_fixed = ui.Packed_Color(0x%08X),\n", u32(schemes.dark_medium_contrast.secondary_fixed))
	fmt.sbprintf(&sb, "\t\t\ton_secondary_fixed = ui.Packed_Color(0x%08X),\n", u32(schemes.dark_medium_contrast.on_secondary_fixed))
	fmt.sbprintf(&sb, "\t\t\tsecondary_fixed_dim = ui.Packed_Color(0x%08X),\n", u32(schemes.dark_medium_contrast.secondary_fixed_dim))
	fmt.sbprintf(&sb, "\t\t\ton_secondary_fixed_variant = ui.Packed_Color(0x%08X),\n", u32(schemes.dark_medium_contrast.on_secondary_fixed_variant))
	fmt.sbprintf(&sb, "\t\t\ttertiary_fixed = ui.Packed_Color(0x%08X),\n", u32(schemes.dark_medium_contrast.tertiary_fixed))
	fmt.sbprintf(&sb, "\t\t\ton_tertiary_fixed = ui.Packed_Color(0x%08X),\n", u32(schemes.dark_medium_contrast.on_tertiary_fixed))
	fmt.sbprintf(&sb, "\t\t\ttertiary_fixed_dim = ui.Packed_Color(0x%08X),\n", u32(schemes.dark_medium_contrast.tertiary_fixed_dim))
	fmt.sbprintf(&sb, "\t\t\ton_tertiary_fixed_variant = ui.Packed_Color(0x%08X),\n", u32(schemes.dark_medium_contrast.on_tertiary_fixed_variant))
	fmt.sbprintf(&sb, "\t\t\tsurface_dim = ui.Packed_Color(0x%08X),\n", u32(schemes.dark_medium_contrast.surface_dim))
	fmt.sbprintf(&sb, "\t\t\tsurface_bright = ui.Packed_Color(0x%08X),\n", u32(schemes.dark_medium_contrast.surface_bright))
	fmt.sbprintf(&sb, "\t\t\tsurface_container_lowest = ui.Packed_Color(0x%08X),\n", u32(schemes.dark_medium_contrast.surface_container_lowest))
	fmt.sbprintf(&sb, "\t\t\tsurface_container_low = ui.Packed_Color(0x%08X),\n", u32(schemes.dark_medium_contrast.surface_container_low))
	fmt.sbprintf(&sb, "\t\t\tsurface_container = ui.Packed_Color(0x%08X),\n", u32(schemes.dark_medium_contrast.surface_container))
	fmt.sbprintf(&sb, "\t\t\tsurface_container_high = ui.Packed_Color(0x%08X),\n", u32(schemes.dark_medium_contrast.surface_container_high))
	fmt.sbprintf(&sb, "\t\t\tsurface_container_highest = ui.Packed_Color(0x%08X),\n", u32(schemes.dark_medium_contrast.surface_container_highest))
	fmt.sbprintf(&sb, "\t\t}},\n")
	fmt.sbprintf(&sb, "\t\tdark_high_contrast = m3.Color_Scheme{{\n")
	fmt.sbprintf(&sb, "\t\t\tprimary = ui.Packed_Color(0x%08X),\n", u32(schemes.dark_high_contrast.primary))
	fmt.sbprintf(&sb, "\t\t\tsurface_tint = ui.Packed_Color(0x%08X),\n", u32(schemes.dark_high_contrast.surface_tint))
	fmt.sbprintf(&sb, "\t\t\ton_primary = ui.Packed_Color(0x%08X),\n", u32(schemes.dark_high_contrast.on_primary))
	fmt.sbprintf(&sb, "\t\t\tprimary_container = ui.Packed_Color(0x%08X),\n", u32(schemes.dark_high_contrast.primary_container))
	fmt.sbprintf(&sb, "\t\t\ton_primary_container = ui.Packed_Color(0x%08X),\n", u32(schemes.dark_high_contrast.on_primary_container))
	fmt.sbprintf(&sb, "\t\t\tsecondary = ui.Packed_Color(0x%08X),\n", u32(schemes.dark_high_contrast.secondary))
	fmt.sbprintf(&sb, "\t\t\ton_secondary = ui.Packed_Color(0x%08X),\n", u32(schemes.dark_high_contrast.on_secondary))
	fmt.sbprintf(&sb, "\t\t\tsecondary_container = ui.Packed_Color(0x%08X),\n", u32(schemes.dark_high_contrast.secondary_container))
	fmt.sbprintf(&sb, "\t\t\ton_secondary_container = ui.Packed_Color(0x%08X),\n", u32(schemes.dark_high_contrast.on_secondary_container))
	fmt.sbprintf(&sb, "\t\t\ttertiary = ui.Packed_Color(0x%08X),\n", u32(schemes.dark_high_contrast.tertiary))
	fmt.sbprintf(&sb, "\t\t\ton_tertiary = ui.Packed_Color(0x%08X),\n", u32(schemes.dark_high_contrast.on_tertiary))
	fmt.sbprintf(&sb, "\t\t\ttertiary_container = ui.Packed_Color(0x%08X),\n", u32(schemes.dark_high_contrast.tertiary_container))
	fmt.sbprintf(&sb, "\t\t\ton_tertiary_container = ui.Packed_Color(0x%08X),\n", u32(schemes.dark_high_contrast.on_tertiary_container))
	fmt.sbprintf(&sb, "\t\t\terror = ui.Packed_Color(0x%08X),\n", u32(schemes.dark_high_contrast.error))
	fmt.sbprintf(&sb, "\t\t\ton_error = ui.Packed_Color(0x%08X),\n", u32(schemes.dark_high_contrast.on_error))
	fmt.sbprintf(&sb, "\t\t\terror_container = ui.Packed_Color(0x%08X),\n", u32(schemes.dark_high_contrast.error_container))
	fmt.sbprintf(&sb, "\t\t\ton_error_container = ui.Packed_Color(0x%08X),\n", u32(schemes.dark_high_contrast.on_error_container))
	fmt.sbprintf(&sb, "\t\t\tbackground = ui.Packed_Color(0x%08X),\n", u32(schemes.dark_high_contrast.background))
	fmt.sbprintf(&sb, "\t\t\ton_background = ui.Packed_Color(0x%08X),\n", u32(schemes.dark_high_contrast.on_background))
	fmt.sbprintf(&sb, "\t\t\tsurface = ui.Packed_Color(0x%08X),\n", u32(schemes.dark_high_contrast.surface))
	fmt.sbprintf(&sb, "\t\t\ton_surface = ui.Packed_Color(0x%08X),\n", u32(schemes.dark_high_contrast.on_surface))
	fmt.sbprintf(&sb, "\t\t\tsurface_variant = ui.Packed_Color(0x%08X),\n", u32(schemes.dark_high_contrast.surface_variant))
	fmt.sbprintf(&sb, "\t\t\ton_surface_variant = ui.Packed_Color(0x%08X),\n", u32(schemes.dark_high_contrast.on_surface_variant))
	fmt.sbprintf(&sb, "\t\t\toutline = ui.Packed_Color(0x%08X),\n", u32(schemes.dark_high_contrast.outline))
	fmt.sbprintf(&sb, "\t\t\toutline_variant = ui.Packed_Color(0x%08X),\n", u32(schemes.dark_high_contrast.outline_variant))
	fmt.sbprintf(&sb, "\t\t\tshadow = ui.Packed_Color(0x%08X),\n", u32(schemes.dark_high_contrast.shadow))
	fmt.sbprintf(&sb, "\t\t\tscrim = ui.Packed_Color(0x%08X),\n", u32(schemes.dark_high_contrast.scrim))
	fmt.sbprintf(&sb, "\t\t\tinverse_surface = ui.Packed_Color(0x%08X),\n", u32(schemes.dark_high_contrast.inverse_surface))
	fmt.sbprintf(&sb, "\t\t\tinverse_on_surface = ui.Packed_Color(0x%08X),\n", u32(schemes.dark_high_contrast.inverse_on_surface))
	fmt.sbprintf(&sb, "\t\t\tinverse_primary = ui.Packed_Color(0x%08X),\n", u32(schemes.dark_high_contrast.inverse_primary))
	fmt.sbprintf(&sb, "\t\t\tprimary_fixed = ui.Packed_Color(0x%08X),\n", u32(schemes.dark_high_contrast.primary_fixed))
	fmt.sbprintf(&sb, "\t\t\ton_primary_fixed = ui.Packed_Color(0x%08X),\n", u32(schemes.dark_high_contrast.on_primary_fixed))
	fmt.sbprintf(&sb, "\t\t\tprimary_fixed_dim = ui.Packed_Color(0x%08X),\n", u32(schemes.dark_high_contrast.primary_fixed_dim))
	fmt.sbprintf(&sb, "\t\t\ton_primary_fixed_variant = ui.Packed_Color(0x%08X),\n", u32(schemes.dark_high_contrast.on_primary_fixed_variant))
	fmt.sbprintf(&sb, "\t\t\tsecondary_fixed = ui.Packed_Color(0x%08X),\n", u32(schemes.dark_high_contrast.secondary_fixed))
	fmt.sbprintf(&sb, "\t\t\ton_secondary_fixed = ui.Packed_Color(0x%08X),\n", u32(schemes.dark_high_contrast.on_secondary_fixed))
	fmt.sbprintf(&sb, "\t\t\tsecondary_fixed_dim = ui.Packed_Color(0x%08X),\n", u32(schemes.dark_high_contrast.secondary_fixed_dim))
	fmt.sbprintf(&sb, "\t\t\ton_secondary_fixed_variant = ui.Packed_Color(0x%08X),\n", u32(schemes.dark_high_contrast.on_secondary_fixed_variant))
	fmt.sbprintf(&sb, "\t\t\ttertiary_fixed = ui.Packed_Color(0x%08X),\n", u32(schemes.dark_high_contrast.tertiary_fixed))
	fmt.sbprintf(&sb, "\t\t\ton_tertiary_fixed = ui.Packed_Color(0x%08X),\n", u32(schemes.dark_high_contrast.on_tertiary_fixed))
	fmt.sbprintf(&sb, "\t\t\ttertiary_fixed_dim = ui.Packed_Color(0x%08X),\n", u32(schemes.dark_high_contrast.tertiary_fixed_dim))
	fmt.sbprintf(&sb, "\t\t\ton_tertiary_fixed_variant = ui.Packed_Color(0x%08X),\n", u32(schemes.dark_high_contrast.on_tertiary_fixed_variant))
	fmt.sbprintf(&sb, "\t\t\tsurface_dim = ui.Packed_Color(0x%08X),\n", u32(schemes.dark_high_contrast.surface_dim))
	fmt.sbprintf(&sb, "\t\t\tsurface_bright = ui.Packed_Color(0x%08X),\n", u32(schemes.dark_high_contrast.surface_bright))
	fmt.sbprintf(&sb, "\t\t\tsurface_container_lowest = ui.Packed_Color(0x%08X),\n", u32(schemes.dark_high_contrast.surface_container_lowest))
	fmt.sbprintf(&sb, "\t\t\tsurface_container_low = ui.Packed_Color(0x%08X),\n", u32(schemes.dark_high_contrast.surface_container_low))
	fmt.sbprintf(&sb, "\t\t\tsurface_container = ui.Packed_Color(0x%08X),\n", u32(schemes.dark_high_contrast.surface_container))
	fmt.sbprintf(&sb, "\t\t\tsurface_container_high = ui.Packed_Color(0x%08X),\n", u32(schemes.dark_high_contrast.surface_container_high))
	fmt.sbprintf(&sb, "\t\t\tsurface_container_highest = ui.Packed_Color(0x%08X),\n", u32(schemes.dark_high_contrast.surface_container_highest))
	fmt.sbprintf(&sb, "\t\t}},\n")
	fmt.sbprintf(&sb, "\t}},\n")
	fmt.sbprintf(&sb, "}}\n")
	return strings.to_string(sb)
}
