package text

import "core:c"
import "core:strings"
import "core:unicode"

// OS system-font resolver seam. Desktop Linux resolves through Fontconfig
// (fontconfig_linux.odin); Android enumerates NDK ASystemFontIterator faces
// (fonts_android.odin). Unit tests set Cache.disable_system_fonts and never
// reach either implementation.

// codepoint_needs_raster_probe excludes codepoints whose glyphs may
// legitimately have no coverage (whitespace, controls, zero-width/format
// marks, variation selectors) from the color-face capability probe.
@(private)
codepoint_needs_raster_probe :: proc(cp: rune) -> bool {
	if cp <= 0 || cp < 0x20 || (cp >= 0x7F && cp <= 0x9F) { return false }
	if unicode.is_white_space(cp) { return false }
	if cp == 0x200B || cp == 0x200C || cp == 0x200D || cp == 0x2060 || cp == 0xFEFF { return false }
	if cp >= 0xFE00 && cp <= 0xFE0F { return false }
	if cp >= 0xE0100 && cp <= 0xE01EF { return false }
	return true
}

// sys_face_supports_codepoint verifies that a candidate face both maps
// `cp` and can actually rasterize it. For color faces on visible
// codepoints this probes FreeType's load/render path; faces that produce a
// 0x0 glyph (e.g. COLR-v1-only emoji without an outline/bitmap strike) are
// rejected so fallback continues to the next candidate instead of caching
// a silent blank advance.
sys_face_supports_codepoint :: proc(cache: ^Cache, path: string, face_index: i32, cp: rune) -> bool {
	if cache == nil || cache.ft_library == nil || len(path) == 0 || cp <= 0 { return false }
	c_path := strings.clone_to_cstring(path, cache.arena)
	defer delete(c_path, cache.arena)
	face: FT_Face
	if FT_New_Face(cache.ft_library, c_path, i64(face_index), &face) != 0 { return false }
	defer FT_Done_Face(face)
	glyph_id := FT_Get_Char_Index(face, c.ulong(cp))
	if glyph_id == 0 { return false }
	rec := cast(^FT_FaceRec)(rawptr(face))
	if rec != nil && (rec.face_flags & FT_FACE_FLAG_COLOR) != 0 && codepoint_needs_raster_probe(cp) {
		return face_glyph_rasterizable(face, glyph_id)
	}
	return true
}

sys_font_match_role :: proc(cache: ^Cache, family: string, weight: u16, slant: Font_Slant) -> (path: string, face_index: i32, ok: bool) {
	when ODIN_PLATFORM_SUBTARGET == .Android {
		return android_font_match_role(cache, family, weight, slant)
	} else {
		return fc_find_family(cache, family, weight, slant)
	}
}

sys_font_fallback_codepoint :: proc(cache: ^Cache, cp: rune, family: string, weight: u16, slant: Font_Slant) -> (path: string, face_index: i32, ok: bool) {
	when ODIN_PLATFORM_SUBTARGET == .Android {
		return android_font_find_codepoint(cache, cp, family, weight, slant)
	} else {
		return fc_find_codepoint(cache, family, weight, slant, cp)
	}
}

sys_font_deinit :: proc(cache: ^Cache) {
	when ODIN_PLATFORM_SUBTARGET == .Android {
		android_font_deinit(cache)
	} else {
		fc_deinit(cache)
	}
}
