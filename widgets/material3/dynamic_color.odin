package material3

import "core:sync"
import ui "chiib:ui"

// Scheme_Variant selects the Material 3 dynamic color scheme family.
Scheme_Variant :: enum u8 {
	Tonal_Spot,
	Vibrant,
	Expressive,
	Content,
	Neutral,
	Monochrome,
	Fidelity,
	Rainbow,
	Fruit_Salad,
}

// Scheme_Options describes one runtime-generated Material 3 color scheme.
Scheme_Options :: struct {
	seed:     ui.Packed_Color,
	dark:     bool,
	variant:  Scheme_Variant,
	contrast: Contrast,
}

// Scheme_Source_Proc resolves a platform-provided scheme (for example Android
// Monet). Return false to fall back to seed generation.
Scheme_Source_Proc :: #type proc(user: rawptr, opts: Scheme_Options) -> (Color_Scheme, bool)

// Scheme_Source is an app-owned dynamic scheme provider; it is not a widget or
// context object. Call resolve_scheme from app state/theme code when inputs change.
Scheme_Source :: struct {
	user:    rawptr,
	resolve: Scheme_Source_Proc,
}

// resolve_scheme tries `source` first, then generates from `opts.seed`.
resolve_scheme :: proc(source: Scheme_Source, opts: Scheme_Options) -> Color_Scheme {
	if source.resolve != nil {
		if scheme, ok := source.resolve(source.user, opts); ok { return scheme }
	}
	return scheme_from_options(opts)
}

// scheme_from_options generates a Color_Scheme from structured options.
scheme_from_options :: proc(opts: Scheme_Options) -> Color_Scheme {
	return scheme_from_seed(opts.seed, opts.dark, opts.contrast, opts.variant)
}

VIBRANT_HUES := [9]f64{0, 41, 61, 101, 131, 181, 251, 301, 360}
VIBRANT_SECONDARY_ROTATIONS := [9]f64{18, 15, 10, 12, 15, 18, 15, 12, 12}
VIBRANT_TERTIARY_ROTATIONS := [9]f64{35, 30, 20, 25, 30, 35, 30, 25, 25}
EXPRESSIVE_HUES := [9]f64{0, 21, 51, 121, 151, 191, 271, 321, 360}
EXPRESSIVE_SECONDARY_ROTATIONS := [9]f64{45, 95, 45, 20, 45, 90, 45, 45, 45}
EXPRESSIVE_TERTIARY_ROTATIONS := [9]f64{120, 120, 20, 45, 20, 15, 20, 120, 120}

@(private = "file")
scheme_state_init :: proc(seed: ui.Packed_Color, dark: bool, contrast: Contrast, variant: Scheme_Variant) -> Scheme_State {
	argb := argb_from_packed(seed)
	source := hct_from_int(argb)
	s: Scheme_State
	s.variant = variant
	s.is_dark = dark
	s.source = source
	switch contrast {
	case .Standard: s.contrast_level = 0.0
	case .Medium:   s.contrast_level = 0.5
	case .High:     s.contrast_level = 1.0
	}
	hue := source.hue
	chroma := source.chroma
	switch variant {
	case .Tonal_Spot:
		s.pal_p = tonal_palette(hue, 36.0)
		s.pal_s = tonal_palette(hue, 16.0)
		s.pal_t = tonal_palette(sanitize_degrees_double(hue + 60.0), 24.0)
		s.pal_n = tonal_palette(hue, 6.0)
		s.pal_nv = tonal_palette(hue, 8.0)
	case .Vibrant:
		s.pal_p = tonal_palette(hue, 200.0)
		s.pal_s = tonal_palette(get_rotated_hue(hue, VIBRANT_HUES[:], VIBRANT_SECONDARY_ROTATIONS[:]), 24.0)
		s.pal_t = tonal_palette(get_rotated_hue(hue, VIBRANT_HUES[:], VIBRANT_TERTIARY_ROTATIONS[:]), 32.0)
		s.pal_n = tonal_palette(hue, 10.0)
		s.pal_nv = tonal_palette(hue, 12.0)
	case .Expressive:
		s.pal_p = tonal_palette(sanitize_degrees_double(hue + 240.0), 40.0)
		s.pal_s = tonal_palette(get_rotated_hue(hue, EXPRESSIVE_HUES[:], EXPRESSIVE_SECONDARY_ROTATIONS[:]), 24.0)
		s.pal_t = tonal_palette(get_rotated_hue(hue, EXPRESSIVE_HUES[:], EXPRESSIVE_TERTIARY_ROTATIONS[:]), 32.0)
		s.pal_n = tonal_palette(hue + 15.0, 8.0)
		s.pal_nv = tonal_palette(hue + 15.0, 12.0)
	case .Content, .Fidelity:
		s.pal_p = tonal_palette(hue, chroma)
		s.pal_s = tonal_palette(hue, max(chroma - 32.0, chroma * 0.5))
		tc := Temperature_Cache{input = source}
		t_hct: Hct
		if variant == .Content {
			answers: [4]Hct
			_ = temp_cache_analogous(&tc, 3, 6, answers[:])
			t_hct = fix_if_disliked_hct(answers[2])
		} else {
			t_hct = fix_if_disliked_hct(temp_cache_complement(&tc))
		}
		s.pal_t = tonal_palette(t_hct.hue, t_hct.chroma)
		s.pal_n = tonal_palette(hue, chroma / 8.0)
		s.pal_nv = tonal_palette(hue, chroma / 8.0 + 4.0)
	case .Neutral:
		s.pal_p = tonal_palette(hue, 12.0)
		s.pal_s = tonal_palette(hue, 8.0)
		s.pal_t = tonal_palette(hue, 16.0)
		s.pal_n = tonal_palette(hue, 2.0)
		s.pal_nv = tonal_palette(hue, 2.0)
	case .Monochrome:
		s.pal_p = tonal_palette(hue, 0.0)
		s.pal_s = tonal_palette(hue, 0.0)
		s.pal_t = tonal_palette(hue, 0.0)
		s.pal_n = tonal_palette(hue, 0.0)
		s.pal_nv = tonal_palette(hue, 0.0)
	case .Rainbow:
		s.pal_p = tonal_palette(hue, 48.0)
		s.pal_s = tonal_palette(hue, 16.0)
		s.pal_t = tonal_palette(sanitize_degrees_double(hue + 60.0), 24.0)
		s.pal_n = tonal_palette(hue, 0.0)
		s.pal_nv = tonal_palette(hue, 0.0)
	case .Fruit_Salad:
		s.pal_p = tonal_palette(sanitize_degrees_double(hue - 50.0), 48.0)
		s.pal_s = tonal_palette(sanitize_degrees_double(hue - 50.0), 36.0)
		s.pal_t = tonal_palette(hue, 36.0)
		s.pal_n = tonal_palette(hue, 10.0)
		s.pal_nv = tonal_palette(hue, 16.0)
	}
	s.pal_e = tonal_palette(25.0, 84.0)
	return s
}

@(private = "file")
build_scheme :: proc(s: ^Scheme_State) -> Color_Scheme {
	out: Color_Scheme
	out.primary = role_color(s, .Primary)
	out.on_primary = role_color(s, .On_Primary)
	out.primary_container = role_color(s, .Primary_Container)
	out.on_primary_container = role_color(s, .On_Primary_Container)
	out.secondary = role_color(s, .Secondary)
	out.on_secondary = role_color(s, .On_Secondary)
	out.secondary_container = role_color(s, .Secondary_Container)
	out.on_secondary_container = role_color(s, .On_Secondary_Container)
	out.tertiary = role_color(s, .Tertiary)
	out.on_tertiary = role_color(s, .On_Tertiary)
	out.tertiary_container = role_color(s, .Tertiary_Container)
	out.on_tertiary_container = role_color(s, .On_Tertiary_Container)
	out.error = role_color(s, .Error)
	out.on_error = role_color(s, .On_Error)
	out.error_container = role_color(s, .Error_Container)
	out.on_error_container = role_color(s, .On_Error_Container)
	out.background = role_color(s, .Background)
	out.on_background = role_color(s, .On_Background)
	out.surface = role_color(s, .Surface)
	out.on_surface = role_color(s, .On_Surface)
	out.surface_variant = role_color(s, .Surface_Variant)
	out.on_surface_variant = role_color(s, .On_Surface_Variant)
	out.outline = role_color(s, .Outline)
	out.outline_variant = role_color(s, .Outline_Variant)
	out.shadow = role_color(s, .Shadow)
	out.scrim = role_color(s, .Scrim)
	out.inverse_surface = role_color(s, .Inverse_Surface)
	out.inverse_on_surface = role_color(s, .Inverse_On_Surface)
	out.inverse_primary = role_color(s, .Inverse_Primary)
	out.surface_tint = role_color(s, .Surface_Tint)
	out.primary_fixed = role_color(s, .Primary_Fixed)
	out.on_primary_fixed = role_color(s, .On_Primary_Fixed)
	out.primary_fixed_dim = role_color(s, .Primary_Fixed_Dim)
	out.on_primary_fixed_variant = role_color(s, .On_Primary_Fixed_Variant)
	out.secondary_fixed = role_color(s, .Secondary_Fixed)
	out.on_secondary_fixed = role_color(s, .On_Secondary_Fixed)
	out.secondary_fixed_dim = role_color(s, .Secondary_Fixed_Dim)
	out.on_secondary_fixed_variant = role_color(s, .On_Secondary_Fixed_Variant)
	out.tertiary_fixed = role_color(s, .Tertiary_Fixed)
	out.on_tertiary_fixed = role_color(s, .On_Tertiary_Fixed)
	out.tertiary_fixed_dim = role_color(s, .Tertiary_Fixed_Dim)
	out.on_tertiary_fixed_variant = role_color(s, .On_Tertiary_Fixed_Variant)
	out.surface_dim = role_color(s, .Surface_Dim)
	out.surface_bright = role_color(s, .Surface_Bright)
	out.surface_container_lowest = role_color(s, .Surface_Container_Lowest)
	out.surface_container_low = role_color(s, .Surface_Container_Low)
	out.surface_container = role_color(s, .Surface_Container)
	out.surface_container_high = role_color(s, .Surface_Container_High)
	out.surface_container_highest = role_color(s, .Surface_Container_Highest)
	return out
}

// scheme_from_seed generates the exact Material Color Utilities scheme for
// a seed color, dark mode, contrast level, and variant.
scheme_from_seed :: proc(
	seed: ui.Packed_Color,
	dark: bool,
	contrast: Contrast = .Standard,
	variant: Scheme_Variant = .Tonal_Spot,
) -> Color_Scheme {
	s := scheme_state_init(seed, dark, contrast, variant)
	return build_scheme(&s)
}

@(private = "file")
Seed_Cache_Entry :: struct {
	opts:   Scheme_Options,
	scheme: Color_Scheme,
}
@(private = "file")
seed_cache_mutex: sync.Mutex
@(private = "file")
seed_cache: [16]Seed_Cache_Entry
@(private = "file")
seed_cache_len: int
@(private = "file")
seed_cache_next: int

// scheme_from_options_cached memoizes generated schemes for scope/render use.
scheme_from_options_cached :: proc(opts: Scheme_Options) -> Color_Scheme {
	sync.mutex_lock(&seed_cache_mutex)
	defer sync.mutex_unlock(&seed_cache_mutex)
	for i in 0 ..< seed_cache_len {
		if seed_cache[i].opts == opts { return seed_cache[i].scheme }
	}
	scheme := scheme_from_options(opts)
	idx := seed_cache_next
	seed_cache[idx] = {opts = opts, scheme = scheme}
	seed_cache_next = (seed_cache_next + 1) % len(seed_cache)
	if seed_cache_len < len(seed_cache) { seed_cache_len += 1 }
	return scheme
}
