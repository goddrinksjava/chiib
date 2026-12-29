package material3

import "core:strings"
import "core:testing"
import ui "chiib:ui"

@(test)
test_material_theme_builder_json_parse_and_emit :: proc(t: ^testing.T) {
	json_text := `
{
  "seed": "#112233",
  "schemes": {
    "light": {
      "primary": "#112233",
      "onPrimary": "#FFFFFF",
      "surface": "#FAFAFA",
      "onSurface": "#111111",
      "outlineVariant": "#CCCCCC"
    },
    "dark": {
      "primary": "#AABBCC",
      "onPrimary": "#000000",
      "surface": "#101010",
      "onSurface": "#EEEEEE",
      "outlineVariant": "#333333"
    }
  }
}`
	theme, ok := parse_theme_builder_json(transmute([]u8)json_text)
	testing.expect(t, ok)
	testing.expect_value(t, theme.seed, ui.hex(0x112233))
	testing.expect_value(t, theme.schemes.light.primary, ui.hex(0x112233))
	testing.expect_value(t, theme.schemes.light.on_surface, ui.hex(0x111111))
	testing.expect_value(t, theme.schemes.dark.primary, ui.hex(0xAABBCC))
	// Missing roles inherit the standard M3 baseline.
	testing.expect_value(t, theme.schemes.light.secondary, DEFAULT_LIGHT.secondary)
	// Missing contrast schemes fall back to standard schemes.
	testing.expect_value(t, theme.schemes.light_high_contrast.primary, theme.schemes.light.primary)

	src := emit_theme_odin(&theme, "mytheme", "brand")
	defer delete(src)
	testing.expect(t, strings.contains(src, "package mytheme"))
	testing.expect(t, strings.contains(src, "brand :: m3.Theme{"))
	testing.expect(t, strings.contains(src, "primary = ui.Packed_Color(0xFF332211)"))
	testing.expect(t, strings.contains(src, "surface = ui.Packed_Color(0xFF101010)"))

	bad_text := "{not json"
	bad, bad_ok := parse_theme_builder_json(transmute([]u8)bad_text)
	_ = bad
	testing.expect(t, !bad_ok)
}

@(test)
test_material3_scopes_and_owned_widgets :: proc(t: ^testing.T) {
	ctx: ui.Context
	ui.keymap_init(&ctx)
	defer ui.destroy_context(&ctx)
	ui.begin_frame(&ctx, {400, 300}, 1, 0)

	testing.expect_value(t, current_scheme(&ctx).primary, DEFAULT_LIGHT.primary)
	if theme_scope(&ctx, DEFAULT_DARK) {
		testing.expect_value(t, current_scheme(&ctx).surface, DEFAULT_DARK.surface)
		if color_scope(&ctx, Color_Overrides{primary = ui.hex(0x7C3AED), on_primary = ui.hex(0xFFFFFF)}) {
			s := current_scheme(&ctx)
			testing.expect_value(t, s.primary, ui.hex(0x7C3AED))
			testing.expect_value(t, s.on_primary, ui.hex(0xFFFFFF))
			testing.expect_value(t, s.surface, DEFAULT_DARK.surface)

			text(&ctx, "Material 3", .Title_Large)
			divider(&ctx)
			badge(&ctx, "3")
			_ = button(&ctx, ui.key(&ctx, "ok"), "OK", .Filled)
		}
		testing.expect_value(t, current_scheme(&ctx).primary, DEFAULT_DARK.primary)
	}
	testing.expect_value(t, current_scheme(&ctx).primary, DEFAULT_LIGHT.primary)
	_ = ui.end_frame(&ctx)
}

@(test)
test_dynamic_color_seed_source_and_scope :: proc(t: ^testing.T) {
	opts := Scheme_Options{seed = ui.hex(0x6750A4), dark = false, variant = .Tonal_Spot, contrast = .Standard}
	light := scheme_from_options(opts)
	dark := scheme_from_options(Scheme_Options{seed = opts.seed, dark = true, variant = .Tonal_Spot, contrast = .Standard})
	testing.expect(t, light.primary != dark.primary, "dark scheme differs")
	testing.expect(t, light.surface != dark.surface, "dark surface differs")
	testing.expect(t, light.primary == scheme_from_options(opts).primary, "generation is deterministic")
	testing.expect(t, scheme_from_options_cached(opts).primary == light.primary, "cached scheme matches")

	high := scheme_from_options(Scheme_Options{seed = opts.seed, dark = false, variant = .Tonal_Spot, contrast = .High})
	testing.expect(t, high.surface != light.surface || high.primary != light.primary, "high contrast differs")
	vibrant := scheme_from_options(Scheme_Options{seed = opts.seed, dark = false, variant = .Vibrant, contrast = .Standard})
	testing.expect(t, vibrant.primary != light.primary || vibrant.secondary != light.secondary, "variant differs")

	// A platform/dynamic source is tried before seed generation.
	source := Scheme_Source{
		resolve = proc(_: rawptr, _: Scheme_Options) -> (Color_Scheme, bool) {
			return DEFAULT_DARK, true
		},
	}
	testing.expect_value(t, resolve_scheme(source, opts).primary, DEFAULT_DARK.primary)
	testing.expect_value(t, resolve_scheme({}, opts).primary, light.primary)

	ctx: ui.Context
	ui.keymap_init(&ctx)
	defer ui.destroy_context(&ctx)
	ui.begin_frame(&ctx, {400, 300}, 1, 0)
	if seed_scope(&ctx, opts) {
		testing.expect_value(t, current_scheme(&ctx).primary, light.primary)
	}
	testing.expect_value(t, current_scheme(&ctx).primary, DEFAULT_LIGHT.primary)
	_ = ui.end_frame(&ctx)
}
