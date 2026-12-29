#+build linux:android
package text

// Android system-font resolver via NDK AFontMatcher (primary: complex
// scripts and OEM font packs) with ASystemFontIterator candidates as a
// capability-probe fallback. Both use the cache arena and the NDK bindings
// in core:sys/android; disable_system_fonts bypasses every call.

import "core:mem"
import "core:strings"
import android "core:sys/android"

Android_Font_Candidate :: struct {
	path:       string,
	face_index: i32,
	weight:     u16,
	italic:     bool,
	locale:     string,
	is_emoji:   bool,
	is_cjk:     bool,
	is_mono:    bool,
	is_serif:   bool,
}

Android_Font_State :: struct {
	faces:   [dynamic]Android_Font_Candidate,
	matcher: ^android.AFontMatcher,
}

@(private = "file")
ascii_lower :: proc(b: u8) -> u8 {
	if b >= 'A' && b <= 'Z' { return b + ('a' - 'A') }
	return b
}

@(private = "file")
contains_ci :: proc(haystack, needle: string) -> bool {
	if len(needle) == 0 { return true }
	if len(needle) > len(haystack) { return false }
	for i in 0..<len(haystack) - len(needle) + 1 {
		ok := true
		for j in 0..<len(needle) {
			if ascii_lower(haystack[i+j]) != ascii_lower(needle[j]) { ok = false; break }
		}
		if ok { return true }
	}
	return false
}

@(private = "file")
starts_with_ci :: proc(haystack, prefix: string) -> bool {
	if len(prefix) > len(haystack) { return false }
	for i in 0..<len(prefix) {
		if ascii_lower(haystack[i]) != ascii_lower(prefix[i]) { return false }
	}
	return true
}

@(private = "file")
basename :: proc(path: string) -> string {
	for i := len(path) - 1; i >= 0; i -= 1 {
		if path[i] == '/' || path[i] == '\\' { return path[i+1:] }
	}
	return path
}

@(private = "file")
normalize_family :: proc(src: string, buf: []u8) -> string {
	n := 0
	for i in 0..<len(src) {
		b := src[i]
		if b == '-' || b == '_' || b == ' ' || b == '.' { continue }
		if n >= len(buf) { break }
		buf[n] = ascii_lower(b)
		n += 1
	}
	return string(buf[:n])
}

@(private = "file")
is_emoji_codepoint :: proc(cp: rune) -> bool {
	return (cp >= 0x1F000 && cp <= 0x1FAFF) || (cp >= 0x2600 && cp <= 0x27BF) ||
		(cp >= 0x1F1E6 && cp <= 0x1F1FF) || (cp >= 0xFE00 && cp <= 0xFE0F)
}

@(private = "file")
is_cjk_codepoint :: proc(cp: rune) -> bool {
	return (cp >= 0x2E80 && cp <= 0x9FFF) || (cp >= 0xF900 && cp <= 0xFAFF) ||
		(cp >= 0x20000 && cp <= 0x2FA1F) || (cp >= 0xAC00 && cp <= 0xD7AF) ||
		(cp >= 0x3040 && cp <= 0x30FF) || (cp >= 0x31F0 && cp <= 0x31FF) ||
		(cp >= 0xFF00 && cp <= 0xFFEF)
}

@(private = "file")
android_font_state :: proc(cache: ^Cache) -> ^Android_Font_State {
	if cache == nil || cache.disable_system_fonts { return nil }
	if cache.resolver_state != nil { return cast(^Android_Font_State)cache.resolver_state }
	if cache.resolver_init_tried { return nil }
	cache.resolver_init_tried = true
	st := new(Android_Font_State, cache.arena)
	st.faces.allocator = cache.arena
	st.matcher = android.AFontMatcher_create()
	it := android.ASystemFontIterator_open()
	if it != nil {
		for {
			f := android.ASystemFontIterator_next(it)
			if f == nil { break }
			path_c := android.AFont_getFontFilePath(f)
			if path_c != nil {
				path_s := string(path_c)
				if len(path_s) > 0 {
					path := strings.clone(path_s, cache.arena)
					fname := basename(path_s)
					locale := ""
					loc_c := android.AFont_getLocale(f)
					if loc_c != nil { locale = strings.clone(string(loc_c), cache.arena) }
					is_emoji := contains_ci(fname, "emoji") || contains_ci(fname, "color")
					is_cjk := contains_ci(fname, "cjk") || contains_ci(fname, "han") ||
						starts_with_ci(locale, "zh") || starts_with_ci(locale, "ja") || starts_with_ci(locale, "ko")
					is_mono := contains_ci(fname, "mono") || contains_ci(fname, "courier") ||
						contains_ci(fname, "fixed")
					is_serif := (contains_ci(fname, "serif") && !contains_ci(fname, "sans")) ||
						contains_ci(fname, "times") || contains_ci(fname, "georgia")
					append(&st.faces, Android_Font_Candidate{
						path = path,
						face_index = i32(android.AFont_getCollectionIndex(f)),
						weight = u16(android.AFont_getWeight(f)),
						italic = bool(android.AFont_isItalic(f)),
						locale = locale,
						is_emoji = is_emoji,
						is_cjk = is_cjk,
						is_mono = is_mono,
						is_serif = is_serif,
					})
				}
			}
			android.AFont_close(f)
		}
		android.ASystemFontIterator_close(it)
	}
	cache.resolver_state = rawptr(st)
	return st
}

@(private = "file")
Role_Class :: enum { Sans, Serif, Mono, Emoji, Named }

@(private = "file")
role_class_of :: proc(family: string) -> Role_Class {
	if family == "serif" { return .Serif }
	if family == "monospace" || family == "mono" { return .Mono }
	if family == "emoji" { return .Emoji }
	if family == "sans-serif" || family == "sans serif" || family == "system-ui" ||
	   family == "cursive" || family == "fantasy" || family == "" {
		return .Sans
	}
	return .Named
}

@(private = "file")
android_role_score :: proc(cand: ^Android_Font_Candidate, role: Role_Class, family: string, weight: u16, italic: bool) -> (score: i32, ok: bool) {
	ok = true
	if role == .Named {
		fb: [128]u8
		cb: [128]u8
		want := normalize_family(family, fb[:])
		have := normalize_family(basename(cand.path), cb[:])
		if len(want) == 0 || !strings.contains(have, want) {
			ok = false
			return
		}
	}
	w := weight == 0 ? u16(400) : weight
	score = abs(i32(cand.weight) - i32(w)) * 2
	if cand.italic != italic { score += 600 }
	switch role {
	case .Mono:
		if !cand.is_mono { score += 1200 }
		if cand.is_emoji || cand.is_cjk { score += 3000 }
	case .Serif:
		if cand.is_serif { score -= 100 } else if cand.is_mono || cand.is_emoji || cand.is_cjk { score += 2200 } else { score += 500 }
	case .Emoji:
		if !cand.is_emoji { score += 5000 }
	case .Sans:
		if cand.is_mono || cand.is_emoji || cand.is_cjk { score += 2200 }
		if cand.is_serif { score += 400 }
	case .Named:
	}
	return
}

@(private = "file")
android_family_for_role :: proc(role: Role_Class, family: string) -> string {
	switch role {
	case .Serif: return "serif"
	case .Mono: return "monospace"
	case .Emoji: return "emoji"
	case .Named: return len(family) > 0 ? family : "sans-serif"
	case .Sans: return "sans-serif"
	}
	return "sans-serif"
}

@(private = "file")
android_match_with_matcher :: proc(
	st: ^Android_Font_State,
	family: string,
	weight: u16,
	italic: bool,
	text: []u16,
	allocator: mem.Allocator,
) -> (path: string, face_index: i32, ok: bool) {
	if st == nil || st.matcher == nil || len(text) == 0 { return "", 0, false }
	fam_buf: [128]u8
	fam_len := min(len(family), len(fam_buf) - 1)
	for i in 0..<fam_len { fam_buf[i] = family[i] }
	fam_buf[fam_len] = 0
	w := weight == 0 ? u16(400) : weight
	android.AFontMatcher_setStyle(st.matcher, w, italic)
	run_len: u32
	font := android.AFontMatcher_match(
		st.matcher,
		cstring(raw_data(fam_buf[:])),
		&text[0],
		u32(len(text)),
		&run_len,
	)
	if font == nil { return "", 0, false }
	defer android.AFont_close(font)
	path_c := android.AFont_getFontFilePath(font)
	if path_c == nil { return "", 0, false }
	path_s := string(path_c)
	if len(path_s) == 0 { return "", 0, false }
	return strings.clone(path_s, allocator), i32(android.AFont_getCollectionIndex(font)), true
}

android_font_match_role :: proc(cache: ^Cache, family: string, weight: u16, slant: Font_Slant) -> (path: string, face_index: i32, ok: bool) {
	st := android_font_state(cache)
	if st == nil { return "", 0, false }
	role := role_class_of(family)
	italic := slant != .Upright
	// Emoji matching needs an emoji cluster to select the color font; other
	// roles use a single Latin sample to exercise style/family matching.
	if role == .Emoji {
		emoji: [2]u16 = {0xD83D, 0xDE00}
		if p, idx, found := android_match_with_matcher(st, android_family_for_role(role, family), weight, italic, emoji[:], cache.arena); found {
			return p, idx, true
		}
	} else {
		sample: [1]u16 = {'A'}
		if p, idx, found := android_match_with_matcher(st, android_family_for_role(role, family), weight, italic, sample[:], cache.arena); found {
			return p, idx, true
		}
	}
	if len(st.faces) == 0 { return "", 0, false }
	best := -1
	best_score: i32 = max(i32)
	for i in 0..<len(st.faces) {
		score, ok := android_role_score(&st.faces[i], role, family, weight, italic)
		if !ok { continue }
		if score < best_score {
			best_score = score
			best = i
		}
	}
	if best < 0 { return "", 0, false }
	chosen := &st.faces[best]
	return strings.clone(chosen.path, cache.arena), chosen.face_index, true
}

@(private = "file")
android_face_has_codepoint :: proc(cache: ^Cache, path: string, face_index: i32, cp: rune) -> bool {
	if cache.ft_library == nil { return false }
	// Capability probe rejects color faces our rasterizer cannot draw
	// (e.g. COLR-v1-only emoji glyphs with empty glyf entries), so the
	// candidate loop continues to the next covering face.
	return sys_face_supports_codepoint(cache, path, face_index, cp)
}

@(private = "file")
android_fallback_class_ok :: proc(cand: ^Android_Font_Candidate, cp: rune) -> bool {
	if is_emoji_codepoint(cp) { return cand.is_emoji }
	if is_cjk_codepoint(cp) { return cand.is_cjk }
	return !cand.is_emoji && !cand.is_cjk
}

android_font_find_codepoint :: proc(cache: ^Cache, cp: rune, family: string, weight: u16, slant: Font_Slant) -> (path: string, face_index: i32, ok: bool) {
	st := android_font_state(cache)
	if st == nil || cp <= 0 { return "", 0, false }
	italic := slant != .Upright
	role := role_class_of(family)
	fam := android_family_for_role(role, family)
	units: [2]u16
	n := 0
	if cp <= 0xFFFF {
		units[0] = u16(cp)
		n = 1
	} else {
		v := u32(cp) - 0x10000
		units[0] = u16(0xD800 + (v >> 10))
		units[1] = u16(0xDC00 + (v & 0x3FF))
		n = 2
	}
	if p, idx, found := android_match_with_matcher(st, fam, weight, italic, units[:n], cache.arena); found {
		if android_face_has_codepoint(cache, p, idx, cp) {
			return p, idx, true
		}
		delete(transmute([]u8)p, cache.arena)
	}
	if len(st.faces) == 0 { return "", 0, false }
	for pass in 0..<2 {
		for i in 0..<len(st.faces) {
			cand := &st.faces[i]
			preferred := android_fallback_class_ok(cand, cp)
			if (pass == 0) != preferred { continue }
			if android_face_has_codepoint(cache, cand.path, cand.face_index, cp) {
				return strings.clone(cand.path, cache.arena), cand.face_index, true
			}
		}
	}
	return "", 0, false
}

android_font_deinit :: proc(cache: ^Cache) {
	if cache == nil || cache.resolver_state == nil { return }
	st := cast(^Android_Font_State)cache.resolver_state
	for &cand in st.faces {
		if cand.path != "" { delete(transmute([]u8)cand.path, cache.arena) }
		if cand.locale != "" { delete(transmute([]u8)cand.locale, cache.arena) }
	}
	delete(st.faces)
	if st.matcher != nil { android.AFontMatcher_destroy(st.matcher) }
	free(st, cache.arena)
	cache.resolver_state = nil
	cache.resolver_init_tried = false
}
