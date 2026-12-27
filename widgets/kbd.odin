package widgets

// Kbd renders a keyboard shortcut ("Ctrl+Shift+K" or a typed ui.Chord_Spec)
// as compact themed keycap pills. Zero heap allocations.

import "core:strings"
import "core:unicode/utf8"
import ui "chiib:ui"
import t "chiib:text"

// Kbd_Style configures the appearance of keycap pills. Lengths are physical Px.
Kbd_Style :: struct {
	bg:        ui.Packed_Color,
	border:    ui.Packed_Color,
	border_w:  ui.Px,
	radius:    ui.Px,
	text:      ui.Packed_Color,
	font:      t.Font_Id,
	font_size: ui.Px,
	pad:       ui.Inset,
	gap:       ui.Px,
}

// kbd_style_themed derives Kbd_Style from `theme` scaled for `ctx`.
kbd_style_themed :: proc(ctx: ^ui.Context, theme: ^Theme) -> Kbd_Style {
	c := theme.colors
	font := theme.fonts.mono != t.FONT_NONE ? theme.fonts.mono : theme.fonts.body
	return Kbd_Style{
		bg        = c.surface,
		border    = c.border_raised,
		border_w  = ui.dp(ctx, theme.shapes.border_w),
		radius    = ui.dp(ctx, theme.shapes.radius_s),
		text      = c.on_surface_dim,
		font      = font,
		font_size = ui.dp(ctx, theme.text.caption),
		pad       = ui.dp_inset(ctx, 5, 1.5, 5, 1.5),
		gap       = ui.dp(ctx, 3),
	}
}

// kbd_style_default returns Kbd_Style from the active theme/style scopes.
kbd_style_default :: proc(ctx: ^ui.Context) -> Kbd_Style {
	theme := current_theme_ptr(ctx)
	st := kbd_style_themed(ctx, theme)
	apply_scope_overrides(ctx, text_color = &st.text, bg = &st.bg, border = &st.border, border_w = &st.border_w, radius = &st.radius)
	return st
}

// kbd renders `shortcut` (e.g. "Ctrl+Shift+K", "Alt+F4", "Ctrl++", "Esc") as
// compact themed keycap pills. No-op when `shortcut` is empty.
kbd :: proc(ctx: ^ui.Context, shortcut: string, style: Kbd_Style = {}, loc := #caller_location) {
	s := strings.trim_space(shortcut)
	if len(s) == 0 { return }
	sty := merge_style(style, kbd_style_default(ctx))

	ui.row(ctx, ui.Options{
		width = ui.sizing_fit(),
		height = ui.sizing_fit(),
		gap = sty.gap,
		cross = .Center,
		hit = .Pass,
	})
	ui.debug_name_static(ctx, "kbd", loc = loc)
	i := 0
	for i < len(s) {
		j := i
		for j < len(s) && s[j] != '+' { j += 1 }
		tok := strings.trim_space(s[i:j])
		if len(tok) == 0 && j < len(s) && s[j] == '+' {
			// Literal '+' token (e.g. "Ctrl++").
			tok = "+"
			i = j + 1
		} else {
			i = j + 1
		}
		if len(tok) == 0 { continue }
		kbd_cap(ctx, tok, sty)
	}
	ui.end(ctx)
}

@(private = "file")
kbd_cap :: proc(ctx: ^ui.Context, text: string, sty: Kbd_Style) {
	ui.row(ctx, ui.Options{
		width = ui.sizing_fit(),
		height = ui.sizing_fit(),
		bg = sty.bg,
		border = sty.border,
		border_w = sty.border_w,
		radius = sty.radius,
		pad = sty.pad,
		cross = .Center,
		hit = .Pass,
	})
	ui.label(ctx, text, ui.Options{
		font = sty.font,
		font_size = sty.font_size,
		text_color = sty.text,
		wrap = .None,
		no_select = true,
		hit = .Ignore,
	})
	ui.end(ctx)
}

// kbd_chord formats `chord` into the frame arena and renders it with `kbd`.
kbd_chord :: proc(ctx: ^ui.Context, chord: ui.Chord_Spec, style: Kbd_Style = {}) {
	buf := make([]u8, 64, ui.frame_allocator(ctx))
	s := format_chord(buf, chord)
	if len(s) == 0 { return }
	kbd(ctx, s, style)
}

// format_chord writes a human-readable shortcut string (e.g. "Ctrl+Shift+K")
// into `buf` without allocating. Returns "" for an invalid/empty chord.
format_chord :: proc(buf: []u8, chord: ui.Chord_Spec) -> string {
	if !ui.chord_valid(chord) || len(buf) == 0 { return "" }
	n := 0
	append_tok :: proc(buf: []u8, n: ^int, tok: string) {
		if n^ > 0 && n^ < len(buf) {
			buf[n^] = '+'
			n^ += 1
		}
		avail := len(buf) - n^
		if avail <= 0 { return }
		copy_n := min(len(tok), avail)
		copy(buf[n^:n^ + copy_n], tok[:copy_n])
		n^ += copy_n
	}

	if (chord.mods & ui.Mods_Ctrl) != 0  { append_tok(buf, &n, "Ctrl") }
	if (chord.mods & ui.Mods_Alt) != 0   { append_tok(buf, &n, "Alt") }
	if (chord.mods & ui.Mods_Shift) != 0 { append_tok(buf, &n, "Shift") }
	if (chord.mods & ui.Mods_Super) != 0 { append_tok(buf, &n, "Super") }

	if chord.code != .Unknown {
		append_tok(buf, &n, key_code_label(chord.code))
	} else if chord.base != 0 {
		r := chord.base
		if r >= 'a' && r <= 'z' { r = r - 'a' + 'A' }
		rb, rlen := utf8.encode_rune(r)
		append_tok(buf, &n, string(rb[:rlen]))
	}
	return string(buf[:n])
}

@(private = "file")
key_code_label :: proc(code: ui.Key_Code) -> string {
	switch code {
	case .Unknown:      return ""
	case .Tab:          return "Tab"
	case .Backtab:      return "Backtab"
	case .Escape:       return "Esc"
	case .Enter:        return "Enter"
	case .Space:        return "Space"
	case .Backspace:    return "Backspace"
	case .Delete:       return "Del"
	case .Home:         return "Home"
	case .End:          return "End"
	case .Page_Up:      return "PgUp"
	case .Page_Down:    return "PgDn"
	case .Left:         return "Left"
	case .Right:        return "Right"
	case .Up:           return "Up"
	case .Down:         return "Down"
	case .F1:           return "F1"
	case .F2:           return "F2"
	case .F3:           return "F3"
	case .F4:           return "F4"
	case .F5:           return "F5"
	case .F6:           return "F6"
	case .F7:           return "F7"
	case .F8:           return "F8"
	case .F9:           return "F9"
	case .F10:          return "F10"
	case .F11:          return "F11"
	case .F12:          return "F12"
	case .F13:          return "F13"
	case .F14:          return "F14"
	case .F15:          return "F15"
	case .F16:          return "F16"
	case .F17:          return "F17"
	case .F18:          return "F18"
	case .F19:          return "F19"
	case .F20:          return "F20"
	case .F21:          return "F21"
	case .F22:          return "F22"
	case .F23:          return "F23"
	case .F24:          return "F24"
	case .Insert:       return "Ins"
	case .Menu:         return "Menu"
	case .Print_Screen: return "PrtSc"
	case .Pause:        return "Pause"
	case .Scroll_Lock:  return "ScrollLock"
	case .Num_Lock:     return "NumLock"
	case .Caps_Lock:    return "CapsLock"
	}
	return ""
}
