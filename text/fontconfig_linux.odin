#+build linux:default
package text

// Linux system font lookup via Fontconfig (libfontconfig.so.1).
//
// INVARIANT (contained unsafe): all Fontconfig foreign declarations live
// in this file only. Every handle is an opaque pointer (no C struct
// mirrors). Used for role resolution (family + weight + slant) and cold
// per-codepoint fallback (FC_CHARSET + FcFontMatch). Completely bypassed
// when Cache.disable_system_fonts is true (unit tests never touch system
// fonts).

import "core:c"
import "core:strings"

FcConfig :: distinct rawptr
FcPattern :: distinct rawptr
FcCharSet :: distinct rawptr

FC_RESULT_MATCH :: c.int(0)
FC_MATCH_PATTERN :: c.int(0)

FC_SLANT_ROMAN :: c.int(0)
FC_SLANT_ITALIC :: c.int(100)
FC_SLANT_OBLIQUE :: c.int(110)

foreign import fc_lib "libfontconfig.so.1"

@(default_calling_convention = "c")
foreign fc_lib {
	FcInitLoadConfigAndFonts :: proc() -> FcConfig ---
	FcConfigDestroy :: proc(cfg: FcConfig) ---
	FcPatternCreate :: proc() -> FcPattern ---
	FcPatternDestroy :: proc(pat: FcPattern) ---
	FcPatternAddString :: proc(pat: FcPattern, object: cstring, s: cstring) -> c.int ---
	FcPatternAddInteger :: proc(pat: FcPattern, object: cstring, i: c.int) -> c.int ---
	FcPatternAddCharSet :: proc(pat: FcPattern, object: cstring, cs: FcCharSet) -> c.int ---
	FcPatternGetString :: proc(pat: FcPattern, object: cstring, n: c.int, s: ^cstring) -> c.int ---
	FcPatternGetInteger :: proc(pat: FcPattern, object: cstring, n: c.int, i: ^c.int) -> c.int ---
	FcCharSetCreate :: proc() -> FcCharSet ---
	FcCharSetDestroy :: proc(cs: FcCharSet) ---
	FcCharSetAddChar :: proc(cs: FcCharSet, ucs4: u32) -> c.int ---
	FcConfigSubstitute :: proc(cfg: FcConfig, pat: FcPattern, kind: c.int) -> c.int ---
	FcDefaultSubstitute :: proc(pat: FcPattern) ---
	FcFontMatch :: proc(cfg: FcConfig, pat: FcPattern, result: ^c.int) -> FcPattern ---
}

// fc_weight maps CSS OpenType weight (100..900) onto Fontconfig's scale
// (FcWeightFromOpenType piecewise-linear table).
fc_weight :: proc(css: u16) -> c.int {
	points := [11][2]i32{
		{100, 0},
		{200, 40},
		{300, 50},
		{350, 55},
		{380, 76},
		{400, 80},
		{500, 100},
		{600, 180},
		{700, 200},
		{800, 205},
		{900, 210},
	}
	w := i32(css)
	if w == 0 { w = 400 }
	if w <= 100 { return 0 }
	if w >= 900 { return 210 }
	for i in 0..<len(points) - 1 {
		x0, y0 := points[i][0], points[i][1]
		x1, y1 := points[i + 1][0], points[i + 1][1]
		if w <= x1 {
			return c.int(y0 + (y1 - y0) * (w - x0) / (x1 - x0))
		}
	}
	return 210
}

fc_slant :: proc(s: Font_Slant) -> c.int {
	switch s {
	case .Upright: return FC_SLANT_ROMAN
	case .Italic: return FC_SLANT_ITALIC
	case .Oblique: return FC_SLANT_OBLIQUE
	}
	return FC_SLANT_ROMAN
}

fc_is_generic :: proc(family: string) -> bool {
	switch family {
	case "sans-serif", "sans serif", "serif", "monospace", "cursive", "fantasy", "emoji", "system-ui":
		return true
	}
	return false
}

@(private = "file")
ascii_eq_ignore_case :: proc(a, b: string) -> bool {
	if len(a) != len(b) { return false }
	for i in 0..<len(a) {
		ca := a[i]
		cb := b[i]
		if ca >= 'A' && ca <= 'Z' { ca += 'a' - 'A' }
		if cb >= 'A' && cb <= 'Z' { cb += 'a' - 'A' }
		if ca != cb { return false }
	}
	return true
}

fc_ensure_config :: proc(cache: ^Cache) -> FcConfig {
	if cache == nil || cache.disable_system_fonts { return nil }
	if cache.resolver_state != nil { return transmute(FcConfig)cache.resolver_state }
	if cache.resolver_init_tried { return nil }
	cache.resolver_init_tried = true
	cfg := FcInitLoadConfigAndFonts()
	cache.resolver_state = rawptr(cfg)
	return cfg
}

fc_deinit :: proc(cache: ^Cache) {
	if cache == nil { return }
	if cache.resolver_state != nil {
		FcConfigDestroy(transmute(FcConfig)cache.resolver_state)
		cache.resolver_state = nil
	}
	cache.resolver_init_tried = false
}

// fc_find_family resolves a family name (or generic like "sans-serif" /
// "monospace") at CSS weight/slant to an installed font file + face
// index. Named families are rejected if Fontconfig substituted a
// different family; generics accept Fontconfig's configured rule.
// Caller frees `path` from cache.arena when ok == true.
fc_find_family :: proc(cache: ^Cache, family: string, weight: u16, slant: Font_Slant) -> (path: string, face_index: i32, ok: bool) {
	cfg := fc_ensure_config(cache)
	if cfg == nil || len(family) == 0 { return "", 0, false }
	asked := family == "sans serif" ? "sans-serif" : family
	pat := FcPatternCreate()
	if pat == nil { return "", 0, false }
	defer FcPatternDestroy(pat)

	c_fam := strings.clone_to_cstring(asked, cache.arena)
	defer delete(c_fam, cache.arena)
	_ = FcPatternAddString(pat, "family", c_fam)
	_ = FcPatternAddInteger(pat, "weight", fc_weight(weight))
	_ = FcPatternAddInteger(pat, "slant", fc_slant(slant))
	_ = FcConfigSubstitute(cfg, pat, FC_MATCH_PATTERN)
	FcDefaultSubstitute(pat)

	res: c.int
	matched := FcFontMatch(cfg, pat, &res)
	if matched == nil { return "", 0, false }
	defer FcPatternDestroy(matched)

	if !fc_is_generic(family) {
		got_fam: cstring
		if FcPatternGetString(matched, "family", 0, &got_fam) != FC_RESULT_MATCH || got_fam == nil {
			return "", 0, false
		}
		if !ascii_eq_ignore_case(family, string(got_fam)) {
			return "", 0, false
		}
	}

	got_file: cstring
	if FcPatternGetString(matched, "file", 0, &got_file) != FC_RESULT_MATCH || got_file == nil {
		return "", 0, false
	}
	got_idx: c.int = 0
	if FcPatternGetInteger(matched, "index", 0, &got_idx) != FC_RESULT_MATCH || got_idx < 0 {
		got_idx = 0
	}
	return strings.clone(string(got_file), cache.arena), i32(got_idx), true
}

// fc_find_codepoint asks Fontconfig for the best installed font covering
// `cp`, biased by the role's family_hint / weight / slant. Caller frees
// `path` from cache.arena when ok == true.
fc_find_codepoint :: proc(cache: ^Cache, family_hint: string, weight: u16, slant: Font_Slant, cp: rune) -> (path: string, face_index: i32, ok: bool) {
	cfg := fc_ensure_config(cache)
	if cfg == nil || cp <= 0 { return "", 0, false }
	pat := FcPatternCreate()
	if pat == nil { return "", 0, false }
	defer FcPatternDestroy(pat)

	cs := FcCharSetCreate()
	if cs == nil { return "", 0, false }
	defer FcCharSetDestroy(cs)
	_ = FcCharSetAddChar(cs, u32(cp))

	if len(family_hint) > 0 {
		asked := family_hint == "sans serif" ? "sans-serif" : family_hint
		c_fam := strings.clone_to_cstring(asked, cache.arena)
		defer delete(c_fam, cache.arena)
		_ = FcPatternAddString(pat, "family", c_fam)
	}
	_ = FcPatternAddInteger(pat, "weight", fc_weight(weight))
	_ = FcPatternAddInteger(pat, "slant", fc_slant(slant))
	_ = FcPatternAddCharSet(pat, "charset", cs)
	_ = FcConfigSubstitute(cfg, pat, FC_MATCH_PATTERN)
	FcDefaultSubstitute(pat)

	res: c.int
	matched := FcFontMatch(cfg, pat, &res)
	if matched == nil { return "", 0, false }
	defer FcPatternDestroy(matched)

	got_file: cstring
	if FcPatternGetString(matched, "file", 0, &got_file) != FC_RESULT_MATCH || got_file == nil {
		return "", 0, false
	}
	got_idx: c.int = 0
	if FcPatternGetInteger(matched, "index", 0, &got_idx) != FC_RESULT_MATCH || got_idx < 0 {
		got_idx = 0
	}
	if !sys_face_supports_codepoint(cache, string(got_file), i32(got_idx), cp) {
		return "", 0, false
	}
	return strings.clone(string(got_file), cache.arena), i32(got_idx), true
}
