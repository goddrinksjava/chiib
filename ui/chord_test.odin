package ui

import "core:testing"

@(test)
test_chord_parse_and_valid :: proc(t: ^testing.T) {
	// Letter + multiple modifiers (case-insensitive, aliases).
	c1, ok1 := chord_parse("Ctrl+Shift+K")
	testing.expect(t, ok1, "Ctrl+Shift+K parses")
	testing.expect_value(t, c1.base, rune('k'))
	testing.expect_value(t, c1.code, Key_Code.Unknown)
	testing.expect_value(t, c1.mods, Mods_Ctrl | Mods_Shift)
	testing.expect(t, chord_valid(c1), "parsed chord valid")

	// Named keys & function keys.
	c2, ok2 := chord_parse("Alt+F4", exact_mods = true)
	testing.expect(t, ok2 && c2.code == .F4 && c2.mods == Mods_Alt && c2.exact_mods, "Alt+F4")

	c3, ok3 := chord_parse("Super+Enter")
	testing.expect(t, ok3 && c3.code == .Enter && c3.mods == Mods_Super, "Super+Enter")

	c4, ok4 := chord_parse("Escape")
	testing.expect(t, ok4 && c4.code == .Escape && c4.mods == 0, "Escape")

	// Literal '+' via "Ctrl++" and "Ctrl+Plus".
	c5, ok5 := chord_parse("Ctrl++")
	testing.expect(t, ok5 && c5.base == '+' && c5.mods == Mods_Ctrl, "Ctrl++")

	c6, ok6 := chord_parse("Control+Plus")
	testing.expect(t, ok6 && c6.base == '+' && c6.mods == Mods_Ctrl, "Control+Plus")

	c7, ok7 := chord_parse("Alt+PrintScreen")
	testing.expect(t, ok7 && c7.code == .Print_Screen && c7.mods == Mods_Alt, "Alt+PrintScreen")
	c8, ok8 := chord_parse("Pause")
	testing.expect(t, ok8 && c8.code == .Pause && c8.mods == 0, "Pause")
	c9, ok9 := chord_parse("ScrollLock")
	testing.expect(t, ok9 && c9.code == .Scroll_Lock, "ScrollLock")
	c10, ok10 := chord_parse("Num_Lock")
	testing.expect(t, ok10 && c10.code == .Num_Lock, "Num_Lock")
	c11, ok11 := chord_parse("CapsLock")
	testing.expect(t, ok11 && c11.code == .Caps_Lock, "CapsLock")

	// Invalid inputs rejected.
	_, bad1 := chord_parse("")
	testing.expect(t, !bad1, "empty rejected")
	_, bad2 := chord_parse("Ctrl+Shift")
	testing.expect(t, !bad2, "modifiers without key rejected")
	_, bad3 := chord_parse("Ctrl+Ctrl+A")
	testing.expect(t, !bad3, "duplicate modifier rejected")
	_, bad4 := chord_parse("Ctrl+A+B")
	testing.expect(t, !bad4, "multiple keys rejected")
	_, bad5 := chord_parse("Ctrl+F25")
	testing.expect(t, !bad5, "F25 rejected")
	_, bad6 := chord_parse("Ctrl+BogusKey")
	testing.expect(t, !bad6, "unknown token rejected")

	// Direct validation rejects both code and base set, or neither, or unknown mod bits.
	testing.expect(t, !chord_valid(Chord_Spec{}), "empty spec invalid")
	testing.expect(t, !chord_valid(Chord_Spec{code = .Enter, base = 'a'}), "both code and base invalid")
	testing.expect(t, !chord_valid(Chord_Spec{base = 'a', mods = 1 << 9}), "unknown mod bits invalid")
}
