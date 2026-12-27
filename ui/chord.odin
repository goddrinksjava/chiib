package ui

import "core:strings"
import "core:unicode/utf8"

@(private = "file")
MODS_ALL :: Mods_Shift | Mods_Ctrl | Mods_Alt | Mods_Super

// chord_valid reports whether `spec` names a valid shortcut: exactly one of
// `code` (named key) or `base` (printable rune) is set, and `mods` contains
// only defined modifier bits.
chord_valid :: proc(spec: Chord_Spec) -> bool {
	if (spec.mods & ~MODS_ALL) != 0 { return false }
	has_code := spec.code != .Unknown
	has_base := spec.base != 0
	if has_code == has_base { return false }
	if has_base && (spec.base < 0x21 || spec.base == 0x7f) { return false }
	return true
}

@(private = "file")
chord_parse_named_key :: proc(tok: string) -> (Key_Code, bool) {
	// ASCII case-insensitive comparison without allocating.
	switch {
	case strings.equal_fold(tok, "tab"):                       return .Tab, true
	case strings.equal_fold(tok, "backtab"):                   return .Backtab, true
	case strings.equal_fold(tok, "esc"), strings.equal_fold(tok, "escape"): return .Escape, true
	case strings.equal_fold(tok, "enter"), strings.equal_fold(tok, "return"): return .Enter, true
	case strings.equal_fold(tok, "space"):                     return .Space, true
	case strings.equal_fold(tok, "backspace"), strings.equal_fold(tok, "bs"): return .Backspace, true
	case strings.equal_fold(tok, "delete"), strings.equal_fold(tok, "del"):   return .Delete, true
	case strings.equal_fold(tok, "insert"), strings.equal_fold(tok, "ins"):   return .Insert, true
	case strings.equal_fold(tok, "menu"):                      return .Menu, true
	case strings.equal_fold(tok, "home"):                      return .Home, true
	case strings.equal_fold(tok, "end"):                       return .End, true
	case strings.equal_fold(tok, "pageup"), strings.equal_fold(tok, "page_up"), strings.equal_fold(tok, "pgup"):       return .Page_Up, true
	case strings.equal_fold(tok, "pagedown"), strings.equal_fold(tok, "page_down"), strings.equal_fold(tok, "pgdn"):   return .Page_Down, true
	case strings.equal_fold(tok, "left"):                      return .Left, true
	case strings.equal_fold(tok, "right"):                     return .Right, true
	case strings.equal_fold(tok, "up"):                        return .Up, true
	case strings.equal_fold(tok, "down"):                      return .Down, true
	case strings.equal_fold(tok, "printscreen"), strings.equal_fold(tok, "print_screen"), strings.equal_fold(tok, "prtsc"): return .Print_Screen, true
	case strings.equal_fold(tok, "pause"), strings.equal_fold(tok, "break"): return .Pause, true
	case strings.equal_fold(tok, "scrolllock"), strings.equal_fold(tok, "scroll_lock"): return .Scroll_Lock, true
	case strings.equal_fold(tok, "numlock"), strings.equal_fold(tok, "num_lock"):       return .Num_Lock, true
	case strings.equal_fold(tok, "capslock"), strings.equal_fold(tok, "caps_lock"):     return .Caps_Lock, true
	}
	// Function keys F1..F24.
	if len(tok) >= 2 && len(tok) <= 3 && (tok[0] == 'f' || tok[0] == 'F') {
		n := 0
		ok := true
		for i in 1 ..< len(tok) {
			c := tok[i]
			if c < '0' || c > '9' { ok = false; break }
			n = n * 10 + int(c - '0')
		}
		if ok && n >= 1 && n <= 24 {
			return Key_Code(u32(Key_Code.F1) + u32(n - 1)), true
		}
	}
	return .Unknown, false
}

// chord_parse parses a human-readable shortcut string such as
// "Ctrl+Shift+K", "Alt+F4", "Super+Enter", "Ctrl+Plus", or "Escape" into a
// validated `Chord_Spec`. Zero heap allocations. Returns ({}, false) on
// empty input, unknown tokens, duplicate modifiers, or missing/multiple keys.
chord_parse :: proc(text: string, exact_mods: bool = false) -> (Chord_Spec, bool) {
	s := strings.trim_space(text)
	if len(s) == 0 { return {}, false }

	spec := Chord_Spec{exact_mods = exact_mods}
	has_key := false

	i := 0
	for i < len(s) {
		// Find next '+' separator; allow a trailing '+' to mean the literal '+' key
		// (e.g. "Ctrl++").
		start := i
		for i < len(s) && s[i] != '+' { i += 1 }
		tok := strings.trim_space(s[start:i])
		if i < len(s) && s[i] == '+' {
			i += 1
			// "Ctrl++" or "+" -> literal '+' token if empty and at end.
			if len(tok) == 0 && i == len(s) {
				tok = "+"
			} else if len(tok) == 0 {
				return {}, false
			}
		}
		if len(tok) == 0 { return {}, false }

		// Check modifiers first.
		mod: u32 = 0
		switch {
		case strings.equal_fold(tok, "ctrl"), strings.equal_fold(tok, "control"):
			mod = Mods_Ctrl
		case strings.equal_fold(tok, "shift"):
			mod = Mods_Shift
		case strings.equal_fold(tok, "alt"):
			mod = Mods_Alt
		case strings.equal_fold(tok, "super"), strings.equal_fold(tok, "meta"),
		     strings.equal_fold(tok, "cmd"), strings.equal_fold(tok, "win"):
			mod = Mods_Super
		}
		if mod != 0 {
			if (spec.mods & mod) != 0 { return {}, false } // duplicate modifier
			spec.mods |= mod
			continue
		}

		// Must be the key (only one allowed).
		if has_key { return {}, false }
		if strings.equal_fold(tok, "plus") {
			spec.base = '+'
			has_key = true
			continue
		}
		if strings.equal_fold(tok, "minus") {
			spec.base = '-'
			has_key = true
			continue
		}
		if code, ok := chord_parse_named_key(tok); ok {
			spec.code = code
			has_key = true
			continue
		}
		// Single printable UTF-8 rune (ASCII letters lowercased to match event.base).
		r, rlen := utf8.decode_rune_in_string(tok)
		if rlen == len(tok) && r >= 0x21 && r != 0x7f {
			if r >= 'A' && r <= 'Z' { r += 'a' - 'A' }
			spec.base = r
			has_key = true
			continue
		}
		return {}, false
	}

	if !has_key || !chord_valid(spec) { return {}, false }
	return spec, true
}
