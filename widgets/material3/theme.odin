package material3

import "chiib:ui"
import t "chiib:text"

// Color_Scheme is the Material 3 system color role set. Lengths are not part
// of the scheme; all values are packed sRGB8.
Color_Scheme :: struct {
	primary: ui.Packed_Color,
	surface_tint: ui.Packed_Color,
	on_primary: ui.Packed_Color,
	primary_container: ui.Packed_Color,
	on_primary_container: ui.Packed_Color,
	secondary: ui.Packed_Color,
	on_secondary: ui.Packed_Color,
	secondary_container: ui.Packed_Color,
	on_secondary_container: ui.Packed_Color,
	tertiary: ui.Packed_Color,
	on_tertiary: ui.Packed_Color,
	tertiary_container: ui.Packed_Color,
	on_tertiary_container: ui.Packed_Color,
	error: ui.Packed_Color,
	on_error: ui.Packed_Color,
	error_container: ui.Packed_Color,
	on_error_container: ui.Packed_Color,
	background: ui.Packed_Color,
	on_background: ui.Packed_Color,
	surface: ui.Packed_Color,
	on_surface: ui.Packed_Color,
	surface_variant: ui.Packed_Color,
	on_surface_variant: ui.Packed_Color,
	outline: ui.Packed_Color,
	outline_variant: ui.Packed_Color,
	shadow: ui.Packed_Color,
	scrim: ui.Packed_Color,
	inverse_surface: ui.Packed_Color,
	inverse_on_surface: ui.Packed_Color,
	inverse_primary: ui.Packed_Color,
	primary_fixed: ui.Packed_Color,
	on_primary_fixed: ui.Packed_Color,
	primary_fixed_dim: ui.Packed_Color,
	on_primary_fixed_variant: ui.Packed_Color,
	secondary_fixed: ui.Packed_Color,
	on_secondary_fixed: ui.Packed_Color,
	secondary_fixed_dim: ui.Packed_Color,
	on_secondary_fixed_variant: ui.Packed_Color,
	tertiary_fixed: ui.Packed_Color,
	on_tertiary_fixed: ui.Packed_Color,
	tertiary_fixed_dim: ui.Packed_Color,
	on_tertiary_fixed_variant: ui.Packed_Color,
	surface_dim: ui.Packed_Color,
	surface_bright: ui.Packed_Color,
	surface_container_lowest: ui.Packed_Color,
	surface_container_low: ui.Packed_Color,
	surface_container: ui.Packed_Color,
	surface_container_high: ui.Packed_Color,
	surface_container_highest: ui.Packed_Color,}

// Contrast selects the Material 3 contrast level for a scheme.
Contrast :: enum u8 {
	Standard,
	Medium,
	High,
}

// Color_Schemes holds the six static schemes produced by Material Theme
// Builder: light/dark at standard, medium, and high contrast.
Color_Schemes :: struct {
	light:                   Color_Scheme,
	dark:                    Color_Scheme,
	light_medium_contrast:   Color_Scheme,
	light_high_contrast:     Color_Scheme,
	dark_medium_contrast:    Color_Scheme,
	dark_high_contrast:     Color_Scheme,
}

// Theme carries Material 3 color data. Typography and shapes are shared M3
// defaults and are not overridden by generated theme files.
Theme :: struct {
	schemes: Color_Schemes,
	seed:    ui.Packed_Color,
}

// Type_Role names the 15 Material 3 typography roles.
Type_Role :: enum u8 {
	Display_Large,
	Display_Medium,
	Display_Small,
	Headline_Large,
	Headline_Medium,
	Headline_Small,
	Title_Large,
	Title_Medium,
	Title_Small,
	Body_Large,
	Body_Medium,
	Body_Small,
	Label_Large,
	Label_Medium,
	Label_Small,
}

// Type_Style is one Material 3 type scale entry. Sizes and leading are logical
// dp; letter spacing is logical dp; font is 0 for the ambient text font.
Type_Style :: struct {
	font:           t.Font_Id,
	font_size:      f32,
	line_height:    f32,
	letter_spacing: f32,
	weight:         u16,
}

// Shapes is the Material 3 corner-radius scale in logical dp.
Shapes :: struct {
	extra_small: f32,
	small:       f32,
	medium:      f32,
	large:       f32,
	extra_large: f32,
}

DEFAULT_SHAPES :: Shapes{
	extra_small = 4,
	small       = 8,
	medium      = 12,
	large       = 16,
	extra_large = 28,
}

// DEFAULT_TYPOGRAPHY is the standard Material 3 type scale.
DEFAULT_TYPOGRAPHY :: [Type_Role]Type_Style{
	.Display_Large   = {font_size = 57, line_height = 64, letter_spacing = -0.25, weight = 400},
	.Display_Medium  = {font_size = 45, line_height = 52, letter_spacing = 0, weight = 400},
	.Display_Small   = {font_size = 36, line_height = 44, letter_spacing = 0, weight = 400},
	.Headline_Large  = {font_size = 32, line_height = 40, letter_spacing = 0, weight = 400},
	.Headline_Medium = {font_size = 28, line_height = 36, letter_spacing = 0, weight = 400},
	.Headline_Small  = {font_size = 24, line_height = 32, letter_spacing = 0, weight = 400},
	.Title_Large     = {font_size = 22, line_height = 28, letter_spacing = 0, weight = 400},
	.Title_Medium    = {font_size = 16, line_height = 24, letter_spacing = 0.15, weight = 500},
	.Title_Small     = {font_size = 14, line_height = 20, letter_spacing = 0.1, weight = 500},
	.Body_Large      = {font_size = 16, line_height = 24, letter_spacing = 0.5, weight = 400},
	.Body_Medium     = {font_size = 14, line_height = 20, letter_spacing = 0.25, weight = 400},
	.Body_Small      = {font_size = 12, line_height = 16, letter_spacing = 0.4, weight = 400},
	.Label_Large     = {font_size = 14, line_height = 20, letter_spacing = 0.1, weight = 500},
	.Label_Medium    = {font_size = 12, line_height = 16, letter_spacing = 0.5, weight = 500},
	.Label_Small     = {font_size = 11, line_height = 16, letter_spacing = 0.5, weight = 500},
}

// default_typography returns the standard Material 3 type scale.
default_typography :: proc() -> [Type_Role]Type_Style {
	return DEFAULT_TYPOGRAPHY
}

DEFAULT_LIGHT :: Color_Scheme{
	primary = ui.Packed_Color(0xFF8F5565),
	on_primary = ui.Packed_Color(0xFFFFFFFF),
	primary_container = ui.Packed_Color(0xFFFFDDE9),
	on_primary_container = ui.Packed_Color(0xFF753D4D),
	secondary = ui.Packed_Color(0xFF715B62),
	on_secondary = ui.Packed_Color(0xFFFFFFFF),
	secondary_container = ui.Packed_Color(0xFFF8DEE8),
	on_secondary_container = ui.Packed_Color(0xFF58444A),
	tertiary = ui.Packed_Color(0xFF60527E),
	on_tertiary = ui.Packed_Color(0xFFFFFFFF),
	tertiary_container = ui.Packed_Color(0xFFE3D9FF),
	on_tertiary_container = ui.Packed_Color(0xFF483B63),
	error = ui.Packed_Color(0xFF1A1ABA),
	on_error = ui.Packed_Color(0xFFFFFFFF),
	error_container = ui.Packed_Color(0xFFD6DAFF),
	on_error_container = ui.Packed_Color(0xFF0A0093),
	background = ui.Packed_Color(0xFFFFF7FD),
	on_background = ui.Packed_Color(0xFF201B1D),
	surface = ui.Packed_Color(0xFFFFF7FD),
	on_surface = ui.Packed_Color(0xFF201B1D),
	surface_variant = ui.Packed_Color(0xFFEBE0E7),
	on_surface_variant = ui.Packed_Color(0xFF4E4549),
	outline = ui.Packed_Color(0xFF7F757A),
	outline_variant = ui.Packed_Color(0xFFCFC4CA),
	shadow = ui.Packed_Color(0xFF000000),
	scrim = ui.Packed_Color(0xFF000000),
	inverse_surface = ui.Packed_Color(0xFF352F32),
	inverse_on_surface = ui.Packed_Color(0xFFF7EFF5),
	inverse_primary = ui.Packed_Color(0xFFFEBDCF),
	surface_tint = ui.Packed_Color(0xFF8F5565),
	primary_fixed = ui.Packed_Color(0xFFFFDDE9),
	on_primary_fixed = ui.Packed_Color(0xFF471020),
	primary_fixed_dim = ui.Packed_Color(0xFFFEBDCF),
	on_primary_fixed_variant = ui.Packed_Color(0xFF753D4D),
	secondary_fixed = ui.Packed_Color(0xFFF8DEE8),
	on_secondary_fixed = ui.Packed_Color(0xFF2B191E),
	secondary_fixed_dim = ui.Packed_Color(0xFFDBC2CB),
	on_secondary_fixed_variant = ui.Packed_Color(0xFF58444A),
	tertiary_fixed = ui.Packed_Color(0xFFE3D9FF),
	on_tertiary_fixed = ui.Packed_Color(0xFF1D1031),
	tertiary_fixed_dim = ui.Packed_Color(0xFFC8B8EF),
	on_tertiary_fixed_variant = ui.Packed_Color(0xFF483B63),
	surface_dim = ui.Packed_Color(0xFFE0D8DE),
	surface_bright = ui.Packed_Color(0xFFFFF7FD),
	surface_container_lowest = ui.Packed_Color(0xFFFFFFFF),
	surface_container_low = ui.Packed_Color(0xFFFAF2F8),
	surface_container = ui.Packed_Color(0xFFF4ECF2),
	surface_container_high = ui.Packed_Color(0xFFEEE6EC),
	surface_container_highest = ui.Packed_Color(0xFFE9E0E6),
}

DEFAULT_DARK :: Color_Scheme{
	primary = ui.Packed_Color(0xFFFEBDCF),
	on_primary = ui.Packed_Color(0xFF5D2736),
	primary_container = ui.Packed_Color(0xFF753D4D),
	on_primary_container = ui.Packed_Color(0xFFFFDDE9),
	secondary = ui.Packed_Color(0xFFDBC2CB),
	on_secondary = ui.Packed_Color(0xFF412D33),
	secondary_container = ui.Packed_Color(0xFF58444A),
	on_secondary_container = ui.Packed_Color(0xFFF8DEE8),
	tertiary = ui.Packed_Color(0xFFC8B8EF),
	on_tertiary = ui.Packed_Color(0xFF32254A),
	tertiary_container = ui.Packed_Color(0xFF483B63),
	on_tertiary_container = ui.Packed_Color(0xFFE3D9FF),
	error = ui.Packed_Color(0xFFABB4FF),
	on_error = ui.Packed_Color(0xFF050069),
	error_container = ui.Packed_Color(0xFF0A0093),
	on_error_container = ui.Packed_Color(0xFFD6DAFF),
	background = ui.Packed_Color(0xFF181214),
	on_background = ui.Packed_Color(0xFFE9E0E6),
	surface = ui.Packed_Color(0xFF181214),
	on_surface = ui.Packed_Color(0xFFE9E0E6),
	surface_variant = ui.Packed_Color(0xFF4E4549),
	on_surface_variant = ui.Packed_Color(0xFFCFC4CA),
	outline = ui.Packed_Color(0xFF998F94),
	outline_variant = ui.Packed_Color(0xFF4E4549),
	shadow = ui.Packed_Color(0xFF000000),
	scrim = ui.Packed_Color(0xFF000000),
	inverse_surface = ui.Packed_Color(0xFFE9E0E6),
	inverse_on_surface = ui.Packed_Color(0xFF352F32),
	inverse_primary = ui.Packed_Color(0xFF8F5565),
	surface_tint = ui.Packed_Color(0xFFFEBDCF),
	primary_fixed = ui.Packed_Color(0xFFFFDDE9),
	on_primary_fixed = ui.Packed_Color(0xFF471020),
	primary_fixed_dim = ui.Packed_Color(0xFFFEBDCF),
	on_primary_fixed_variant = ui.Packed_Color(0xFF753D4D),
	secondary_fixed = ui.Packed_Color(0xFFF8DEE8),
	on_secondary_fixed = ui.Packed_Color(0xFF2B191E),
	secondary_fixed_dim = ui.Packed_Color(0xFFDBC2CB),
	on_secondary_fixed_variant = ui.Packed_Color(0xFF58444A),
	tertiary_fixed = ui.Packed_Color(0xFFE3D9FF),
	on_tertiary_fixed = ui.Packed_Color(0xFF1D1031),
	tertiary_fixed_dim = ui.Packed_Color(0xFFC8B8EF),
	on_tertiary_fixed_variant = ui.Packed_Color(0xFF483B63),
	surface_dim = ui.Packed_Color(0xFF181214),
	surface_bright = ui.Packed_Color(0xFF3E383B),
	surface_container_lowest = ui.Packed_Color(0xFF130D0F),
	surface_container_low = ui.Packed_Color(0xFF201B1D),
	surface_container = ui.Packed_Color(0xFF241F21),
	surface_container_high = ui.Packed_Color(0xFF2F292B),
	surface_container_highest = ui.Packed_Color(0xFF3A3436),
}

// default_theme returns the baseline Material 3 color theme (standard
// contrast light/dark; medium/high fall back to standard until generated).
default_theme :: proc() -> Theme {
	return Theme{seed = ui.hex(0x6750A4), schemes = Color_Schemes{light = DEFAULT_LIGHT, dark = DEFAULT_DARK}}
}

// scheme_for chooses a scheme for dark/light and contrast, falling back to the
// standard scheme when contrast variants were not supplied.
scheme_for :: proc(schemes: ^Color_Schemes, dark: bool, contrast: Contrast = .Standard) -> Color_Scheme {
	s := schemes.dark if dark else schemes.light
	#partial switch contrast {
	case .Medium:
		if dark && schemes.dark_medium_contrast.primary != 0 { s = schemes.dark_medium_contrast }
		if !dark && schemes.light_medium_contrast.primary != 0 { s = schemes.light_medium_contrast }
	case .High:
		if dark && schemes.dark_high_contrast.primary != 0 { s = schemes.dark_high_contrast }
		if !dark && schemes.light_high_contrast.primary != 0 { s = schemes.light_high_contrast }
	}
	return s
}

// Color_Overrides is a sparse set of color-role replacements for a nested
// color_scope. Unset roles inherit from the enclosing scheme.
Color_Overrides :: struct {
	primary: Maybe(ui.Packed_Color),
	surface_tint: Maybe(ui.Packed_Color),
	on_primary: Maybe(ui.Packed_Color),
	primary_container: Maybe(ui.Packed_Color),
	on_primary_container: Maybe(ui.Packed_Color),
	secondary: Maybe(ui.Packed_Color),
	on_secondary: Maybe(ui.Packed_Color),
	secondary_container: Maybe(ui.Packed_Color),
	on_secondary_container: Maybe(ui.Packed_Color),
	tertiary: Maybe(ui.Packed_Color),
	on_tertiary: Maybe(ui.Packed_Color),
	tertiary_container: Maybe(ui.Packed_Color),
	on_tertiary_container: Maybe(ui.Packed_Color),
	error: Maybe(ui.Packed_Color),
	on_error: Maybe(ui.Packed_Color),
	error_container: Maybe(ui.Packed_Color),
	on_error_container: Maybe(ui.Packed_Color),
	background: Maybe(ui.Packed_Color),
	on_background: Maybe(ui.Packed_Color),
	surface: Maybe(ui.Packed_Color),
	on_surface: Maybe(ui.Packed_Color),
	surface_variant: Maybe(ui.Packed_Color),
	on_surface_variant: Maybe(ui.Packed_Color),
	outline: Maybe(ui.Packed_Color),
	outline_variant: Maybe(ui.Packed_Color),
	shadow: Maybe(ui.Packed_Color),
	scrim: Maybe(ui.Packed_Color),
	inverse_surface: Maybe(ui.Packed_Color),
	inverse_on_surface: Maybe(ui.Packed_Color),
	inverse_primary: Maybe(ui.Packed_Color),
	primary_fixed: Maybe(ui.Packed_Color),
	on_primary_fixed: Maybe(ui.Packed_Color),
	primary_fixed_dim: Maybe(ui.Packed_Color),
	on_primary_fixed_variant: Maybe(ui.Packed_Color),
	secondary_fixed: Maybe(ui.Packed_Color),
	on_secondary_fixed: Maybe(ui.Packed_Color),
	secondary_fixed_dim: Maybe(ui.Packed_Color),
	on_secondary_fixed_variant: Maybe(ui.Packed_Color),
	tertiary_fixed: Maybe(ui.Packed_Color),
	on_tertiary_fixed: Maybe(ui.Packed_Color),
	tertiary_fixed_dim: Maybe(ui.Packed_Color),
	on_tertiary_fixed_variant: Maybe(ui.Packed_Color),
	surface_dim: Maybe(ui.Packed_Color),
	surface_bright: Maybe(ui.Packed_Color),
	surface_container_lowest: Maybe(ui.Packed_Color),
	surface_container_low: Maybe(ui.Packed_Color),
	surface_container: Maybe(ui.Packed_Color),
	surface_container_high: Maybe(ui.Packed_Color),
	surface_container_highest: Maybe(ui.Packed_Color),}

// current_scheme returns the active Material 3 color scheme. When no scope is
// active it returns the default light scheme.
current_scheme :: proc(ctx: ^ui.Context) -> Color_Scheme {
	n := current_scheme_node(ctx)
	if n != nil { return n.scheme }
	return DEFAULT_LIGHT
}

@(private = "file")
SCHEME_EXT :: u64(0x4D335F534348454D)

@(private = "file")
Scheme_Node :: struct {
	parent: ^Scheme_Node,
	scheme: Color_Scheme,
}

@(private = "file")
current_scheme_node :: proc(ctx: ^ui.Context) -> ^Scheme_Node {
	return cast(^Scheme_Node)ui.context_ext_get(ctx, SCHEME_EXT)
}

// scheme_push makes `scheme` the active Material 3 scheme until scheme_pop.
scheme_push :: proc(ctx: ^ui.Context, scheme: Color_Scheme) {
	node := new(Scheme_Node, ui.frame_allocator(ctx))
	node^ = Scheme_Node{parent = current_scheme_node(ctx), scheme = scheme}
	ui.context_ext_set(ctx, SCHEME_EXT, rawptr(node))
}

// scheme_pop restores the enclosing Material 3 scheme.
scheme_pop :: proc(ctx: ^ui.Context) {
	cur := current_scheme_node(ctx)
	if cur != nil { ui.context_ext_set(ctx, SCHEME_EXT, rawptr(cur.parent)) }
}

// theme_scope applies a complete Material 3 color scheme to the callback scope.
// The scheme is copied into frame storage, so nested scopes restore structurally.
@(deferred_in = theme_scope_end)
theme_scope :: proc(ctx: ^ui.Context, scheme: Color_Scheme) -> bool {
	scheme_push(ctx, scheme)
	return true
}

theme_scope_end :: proc(ctx: ^ui.Context, _: Color_Scheme) {
	scheme_pop(ctx)
}

// color_scope applies sparse color-role overrides to the current scheme for
// the callback scope; unspecified roles inherit from the enclosing scheme.
@(deferred_in = color_scope_end)
color_scope :: proc(ctx: ^ui.Context, overrides: Color_Overrides) -> bool {
	s := current_scheme(ctx)
	apply_color_overrides(&s, overrides)
	scheme_push(ctx, s)
	return true
}

color_scope_end :: proc(ctx: ^ui.Context, _: Color_Overrides) {
	scheme_pop(ctx)
}

// seed_scope derives a scheme from dynamic-color options (memoized) and applies
// it to the callback scope.
@(deferred_in = seed_scope_end)
seed_scope :: proc(ctx: ^ui.Context, opts: Scheme_Options) -> bool {
	scheme_push(ctx, scheme_from_options_cached(opts))
	return true
}

seed_scope_end :: proc(ctx: ^ui.Context, _: Scheme_Options) {
	scheme_pop(ctx)
}

apply_color_overrides :: proc(scheme: ^Color_Scheme, o: Color_Overrides) {
	if v, ok := o.primary.?; ok { scheme.primary = v }
	if v, ok := o.surface_tint.?; ok { scheme.surface_tint = v }
	if v, ok := o.on_primary.?; ok { scheme.on_primary = v }
	if v, ok := o.primary_container.?; ok { scheme.primary_container = v }
	if v, ok := o.on_primary_container.?; ok { scheme.on_primary_container = v }
	if v, ok := o.secondary.?; ok { scheme.secondary = v }
	if v, ok := o.on_secondary.?; ok { scheme.on_secondary = v }
	if v, ok := o.secondary_container.?; ok { scheme.secondary_container = v }
	if v, ok := o.on_secondary_container.?; ok { scheme.on_secondary_container = v }
	if v, ok := o.tertiary.?; ok { scheme.tertiary = v }
	if v, ok := o.on_tertiary.?; ok { scheme.on_tertiary = v }
	if v, ok := o.tertiary_container.?; ok { scheme.tertiary_container = v }
	if v, ok := o.on_tertiary_container.?; ok { scheme.on_tertiary_container = v }
	if v, ok := o.error.?; ok { scheme.error = v }
	if v, ok := o.on_error.?; ok { scheme.on_error = v }
	if v, ok := o.error_container.?; ok { scheme.error_container = v }
	if v, ok := o.on_error_container.?; ok { scheme.on_error_container = v }
	if v, ok := o.background.?; ok { scheme.background = v }
	if v, ok := o.on_background.?; ok { scheme.on_background = v }
	if v, ok := o.surface.?; ok { scheme.surface = v }
	if v, ok := o.on_surface.?; ok { scheme.on_surface = v }
	if v, ok := o.surface_variant.?; ok { scheme.surface_variant = v }
	if v, ok := o.on_surface_variant.?; ok { scheme.on_surface_variant = v }
	if v, ok := o.outline.?; ok { scheme.outline = v }
	if v, ok := o.outline_variant.?; ok { scheme.outline_variant = v }
	if v, ok := o.shadow.?; ok { scheme.shadow = v }
	if v, ok := o.scrim.?; ok { scheme.scrim = v }
	if v, ok := o.inverse_surface.?; ok { scheme.inverse_surface = v }
	if v, ok := o.inverse_on_surface.?; ok { scheme.inverse_on_surface = v }
	if v, ok := o.inverse_primary.?; ok { scheme.inverse_primary = v }
	if v, ok := o.primary_fixed.?; ok { scheme.primary_fixed = v }
	if v, ok := o.on_primary_fixed.?; ok { scheme.on_primary_fixed = v }
	if v, ok := o.primary_fixed_dim.?; ok { scheme.primary_fixed_dim = v }
	if v, ok := o.on_primary_fixed_variant.?; ok { scheme.on_primary_fixed_variant = v }
	if v, ok := o.secondary_fixed.?; ok { scheme.secondary_fixed = v }
	if v, ok := o.on_secondary_fixed.?; ok { scheme.on_secondary_fixed = v }
	if v, ok := o.secondary_fixed_dim.?; ok { scheme.secondary_fixed_dim = v }
	if v, ok := o.on_secondary_fixed_variant.?; ok { scheme.on_secondary_fixed_variant = v }
	if v, ok := o.tertiary_fixed.?; ok { scheme.tertiary_fixed = v }
	if v, ok := o.on_tertiary_fixed.?; ok { scheme.on_tertiary_fixed = v }
	if v, ok := o.tertiary_fixed_dim.?; ok { scheme.tertiary_fixed_dim = v }
	if v, ok := o.on_tertiary_fixed_variant.?; ok { scheme.on_tertiary_fixed_variant = v }
	if v, ok := o.surface_dim.?; ok { scheme.surface_dim = v }
	if v, ok := o.surface_bright.?; ok { scheme.surface_bright = v }
	if v, ok := o.surface_container_lowest.?; ok { scheme.surface_container_lowest = v }
	if v, ok := o.surface_container_low.?; ok { scheme.surface_container_low = v }
	if v, ok := o.surface_container.?; ok { scheme.surface_container = v }
	if v, ok := o.surface_container_high.?; ok { scheme.surface_container_high = v }
	if v, ok := o.surface_container_highest.?; ok { scheme.surface_container_highest = v }
}
