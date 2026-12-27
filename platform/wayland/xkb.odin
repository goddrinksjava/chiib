package wayland

// Real keyboard layouts from the compositor keymap via dynamically loaded
// libxkbcommon.so.0. The library, context, keymap
// and state are owned by Display; a missing library or keymap degrades to
// the built-in evdev ASCII table.
//
// INVARIANT (contained unsafe): core:dynlib symbol loading and the C ABI
// mirrors live only here; all bridged handles are validated against nil
// before use and released in xkb_disconnect.

import "core:dynlib"
import "core:os"
import "core:strings"
import "core:sys/linux"
import ui "chiib:ui"

xkb_context :: distinct struct{}
xkb_keymap :: distinct struct{}
xkb_state :: distinct struct{}
xkb_compose_table :: distinct struct{}
xkb_compose_state :: distinct struct{}

Xkb_Context_New_Proc :: proc "c" (flags: i32) -> ^xkb_context
Xkb_Context_Unref_Proc :: proc "c" (ctx: ^xkb_context)
Xkb_Keymap_New_From_String_Proc :: proc "c" (ctx: ^xkb_context, text: cstring, format: i32, flags: i32) -> ^xkb_keymap
Xkb_Keymap_Unref_Proc :: proc "c" (km: ^xkb_keymap)
Xkb_Keymap_Key_Repeats_Proc :: proc "c" (km: ^xkb_keymap, key: u32) -> i32
Xkb_Keymap_Key_Get_Syms_By_Level_Proc :: proc "c" (km: ^xkb_keymap, key: u32, layout: u32, level: u32, syms_out: ^[^]u32) -> i32
Xkb_State_New_Proc :: proc "c" (km: ^xkb_keymap) -> ^xkb_state
Xkb_State_Unref_Proc :: proc "c" (state: ^xkb_state)
Xkb_State_Update_Mask_Proc :: proc "c" (state: ^xkb_state, depressed: u32, latched: u32, locked: u32, dep_layout: u32, lat_layout: u32, lock_layout: u32) -> u32
Xkb_State_Key_Get_Utf8_Proc :: proc "c" (state: ^xkb_state, key: u32, buffer: [^]u8, size: uint) -> i32
Xkb_State_Key_Get_One_Sym_Proc :: proc "c" (state: ^xkb_state, key: u32) -> u32
Xkb_Keysym_To_Utf32_Proc :: proc "c" (sym: u32) -> u32
Xkb_State_Mod_Name_Is_Active_Proc :: proc "c" (state: ^xkb_state, name: cstring, component: u32) -> i32
Xkb_Compose_Table_New_From_Locale_Proc :: proc "c" (ctx: ^xkb_context, locale: cstring, flags: i32) -> ^xkb_compose_table
Xkb_Compose_Table_Unref_Proc :: proc "c" (table: ^xkb_compose_table)
Xkb_Compose_State_New_Proc :: proc "c" (table: ^xkb_compose_table, flags: i32) -> ^xkb_compose_state
Xkb_Compose_State_Unref_Proc :: proc "c" (state: ^xkb_compose_state)
Xkb_Compose_State_Feed_Proc :: proc "c" (state: ^xkb_compose_state, sym: u32) -> i32
Xkb_Compose_State_Get_Status_Proc :: proc "c" (state: ^xkb_compose_state) -> i32
Xkb_Compose_State_Get_Utf8_Proc :: proc "c" (state: ^xkb_compose_state, buffer: [^]u8, size: uint) -> i32
Xkb_Compose_State_Reset_Proc :: proc "c" (state: ^xkb_compose_state)

Xkb_Api :: struct {
	context_new:             Xkb_Context_New_Proc,
	context_unref:           Xkb_Context_Unref_Proc,
	keymap_new_from_string:  Xkb_Keymap_New_From_String_Proc,
	keymap_unref:            Xkb_Keymap_Unref_Proc,
	keymap_key_repeats:      Xkb_Keymap_Key_Repeats_Proc,
	keymap_key_get_syms:     Xkb_Keymap_Key_Get_Syms_By_Level_Proc,
	state_new:               Xkb_State_New_Proc,
	state_unref:             Xkb_State_Unref_Proc,
	state_update_mask:       Xkb_State_Update_Mask_Proc,
	state_key_get_utf8:      Xkb_State_Key_Get_Utf8_Proc,
	state_key_get_one_sym:   Xkb_State_Key_Get_One_Sym_Proc,
	keysym_to_utf32:         Xkb_Keysym_To_Utf32_Proc,
	state_mod_name_is_active: Xkb_State_Mod_Name_Is_Active_Proc,
	compose_table_new:       Xkb_Compose_Table_New_From_Locale_Proc,
	compose_table_unref:     Xkb_Compose_Table_Unref_Proc,
	compose_state_new:       Xkb_Compose_State_New_Proc,
	compose_state_unref:     Xkb_Compose_State_Unref_Proc,
	compose_state_feed:      Xkb_Compose_State_Feed_Proc,
	compose_state_status:    Xkb_Compose_State_Get_Status_Proc,
	compose_state_utf8:      Xkb_Compose_State_Get_Utf8_Proc,
	compose_state_reset:     Xkb_Compose_State_Reset_Proc,
}

XKB_STATE_MODS_EFFECTIVE :: u32(1 << 3)
XKB_KEYMAP_FORMAT_TEXT_V1 :: i32(1)
XKB_KEYCODE_OFFSET :: u32(8)
XKB_COMPOSE_FEED_ACCEPTED :: i32(1)
XKB_COMPOSE_COMPOSING :: i32(1)
XKB_COMPOSE_COMPOSED :: i32(2)
XKB_COMPOSE_CANCELLED :: i32(3)

@(private = "file")
xkb_api: Xkb_Api
@(private = "file")
xkb_library: dynlib.Library
@(private = "file")
xkb_api_tried: bool
@(private = "file")
xkb_api_ok: bool
@(private = "file")
xkb_compose_ok: bool

@(private = "file")
xkb_resolve :: proc(lib: dynlib.Library, name: string) -> rawptr {
	p, found := dynlib.symbol_address(lib, name)
	if !found { return nil }
	return p
}

@(private = "file")
xkb_api_ready :: proc() -> bool {
	if xkb_api_tried { return xkb_api_ok }
	xkb_api_tried = true
	lib, loaded := dynlib.load_library("libxkbcommon.so.0")
	if !loaded { return false }
	xkb_library = lib
	xkb_api.context_new = cast(Xkb_Context_New_Proc)xkb_resolve(lib, "xkb_context_new")
	xkb_api.context_unref = cast(Xkb_Context_Unref_Proc)xkb_resolve(lib, "xkb_context_unref")
	xkb_api.keymap_new_from_string = cast(Xkb_Keymap_New_From_String_Proc)xkb_resolve(lib, "xkb_keymap_new_from_string")
	xkb_api.keymap_unref = cast(Xkb_Keymap_Unref_Proc)xkb_resolve(lib, "xkb_keymap_unref")
	xkb_api.keymap_key_repeats = cast(Xkb_Keymap_Key_Repeats_Proc)xkb_resolve(lib, "xkb_keymap_key_repeats")
	xkb_api.keymap_key_get_syms = cast(Xkb_Keymap_Key_Get_Syms_By_Level_Proc)xkb_resolve(lib, "xkb_keymap_key_get_syms_by_level")
	xkb_api.state_new = cast(Xkb_State_New_Proc)xkb_resolve(lib, "xkb_state_new")
	xkb_api.state_unref = cast(Xkb_State_Unref_Proc)xkb_resolve(lib, "xkb_state_unref")
	xkb_api.state_update_mask = cast(Xkb_State_Update_Mask_Proc)xkb_resolve(lib, "xkb_state_update_mask")
	xkb_api.state_key_get_utf8 = cast(Xkb_State_Key_Get_Utf8_Proc)xkb_resolve(lib, "xkb_state_key_get_utf8")
	xkb_api.state_key_get_one_sym = cast(Xkb_State_Key_Get_One_Sym_Proc)xkb_resolve(lib, "xkb_state_key_get_one_sym")
	xkb_api.keysym_to_utf32 = cast(Xkb_Keysym_To_Utf32_Proc)xkb_resolve(lib, "xkb_keysym_to_utf32")
	xkb_api.state_mod_name_is_active = cast(Xkb_State_Mod_Name_Is_Active_Proc)xkb_resolve(lib, "xkb_state_mod_name_is_active")
	xkb_api.compose_table_new = cast(Xkb_Compose_Table_New_From_Locale_Proc)xkb_resolve(lib, "xkb_compose_table_new_from_locale")
	xkb_api.compose_table_unref = cast(Xkb_Compose_Table_Unref_Proc)xkb_resolve(lib, "xkb_compose_table_unref")
	xkb_api.compose_state_new = cast(Xkb_Compose_State_New_Proc)xkb_resolve(lib, "xkb_compose_state_new")
	xkb_api.compose_state_unref = cast(Xkb_Compose_State_Unref_Proc)xkb_resolve(lib, "xkb_compose_state_unref")
	xkb_api.compose_state_feed = cast(Xkb_Compose_State_Feed_Proc)xkb_resolve(lib, "xkb_compose_state_feed")
	xkb_api.compose_state_status = cast(Xkb_Compose_State_Get_Status_Proc)xkb_resolve(lib, "xkb_compose_state_get_status")
	xkb_api.compose_state_utf8 = cast(Xkb_Compose_State_Get_Utf8_Proc)xkb_resolve(lib, "xkb_compose_state_get_utf8")
	xkb_api.compose_state_reset = cast(Xkb_Compose_State_Reset_Proc)xkb_resolve(lib, "xkb_compose_state_reset")
	xkb_compose_ok = xkb_api.compose_table_new != nil &&
		xkb_api.compose_table_unref != nil &&
		xkb_api.compose_state_new != nil &&
		xkb_api.compose_state_unref != nil &&
		xkb_api.compose_state_feed != nil &&
		xkb_api.compose_state_status != nil &&
		xkb_api.compose_state_utf8 != nil &&
		xkb_api.compose_state_reset != nil
	ok := xkb_api.context_new != nil &&
		xkb_api.context_unref != nil &&
		xkb_api.keymap_new_from_string != nil &&
		xkb_api.keymap_unref != nil &&
		xkb_api.keymap_key_repeats != nil &&
		xkb_api.keymap_key_get_syms != nil &&
		xkb_api.state_new != nil &&
		xkb_api.state_unref != nil &&
		xkb_api.state_update_mask != nil &&
		xkb_api.state_key_get_utf8 != nil &&
		xkb_api.state_key_get_one_sym != nil &&
		xkb_api.keysym_to_utf32 != nil &&
		xkb_api.state_mod_name_is_active != nil
	xkb_api_ok = ok
	return ok
}

@(private = "file")
xkb_init_compose :: proc(disp: ^Display) {
	if disp == nil || !xkb_compose_ok || disp.xkb_ctx == nil || disp.xkb_compose_table != nil { return }
	locale := os.get_env_alloc("LC_ALL", context.temp_allocator)
	if locale == "" { locale = os.get_env_alloc("LC_CTYPE", context.temp_allocator) }
	if locale == "" { locale = os.get_env_alloc("LANG", context.temp_allocator) }
	candidates := [2]string{locale, "C.UTF-8"}
	for cand in candidates {
		if cand == "" { continue }
		cstr, cerr := strings.clone_to_cstring(cand, context.temp_allocator)
		if cerr != nil { continue }
		tbl := xkb_api.compose_table_new(disp.xkb_ctx, cstr, 0)
		if tbl != nil {
			disp.xkb_compose_table = tbl
			break
		}
	}
	if disp.xkb_compose_table != nil && disp.xkb_compose_state == nil {
		disp.xkb_compose_state = xkb_api.compose_state_new(disp.xkb_compose_table, 0)
	}
}

// xkb_load_keymap builds a keymap and state from the mmapped compositor
// keymap fd (format XKB_V1). Always closes `fd`; failure leaves any
// previous keymap in place.
xkb_load_keymap :: proc(disp: ^Display, fd: i32, size: u32) {
	if disp == nil || size == 0 || !xkb_api_ready() {
		close_fd(fd)
		return
	}
	if disp.xkb_ctx == nil {
		disp.xkb_ctx = xkb_api.context_new(0)
	}
	if disp.xkb_ctx == nil {
		close_fd(fd)
		return
	}
	mapped, merr := linux.mmap(0, uint(size), {.READ}, {.PRIVATE}, linux.Fd(fd))
	if merr != .NONE || mapped == nil {
		close_fd(fd)
		return
	}
	km := xkb_api.keymap_new_from_string(disp.xkb_ctx, cast(cstring)mapped, XKB_KEYMAP_FORMAT_TEXT_V1, 0)
	_ = linux.munmap(mapped, uint(size))
	close_fd(fd)
	if km == nil { return }
	state := xkb_api.state_new(km)
	if state == nil {
		xkb_api.keymap_unref(km)
		return
	}
	if disp.xkb_state != nil { xkb_api.state_unref(disp.xkb_state) }
	if disp.xkb_keymap != nil { xkb_api.keymap_unref(disp.xkb_keymap) }
	disp.xkb_keymap = km
	disp.xkb_state = state
	xkb_init_compose(disp)
}

// xkb_disconnect releases keymap, state and context held by Display.
xkb_disconnect :: proc(disp: ^Display) {
	if disp == nil { return }
	if disp.xkb_compose_state != nil {
		if xkb_api_ready() && xkb_compose_ok { xkb_api.compose_state_unref(disp.xkb_compose_state) }
		disp.xkb_compose_state = nil
	}
	if disp.xkb_compose_table != nil {
		if xkb_api_ready() && xkb_compose_ok { xkb_api.compose_table_unref(disp.xkb_compose_table) }
		disp.xkb_compose_table = nil
	}
	if disp.xkb_state != nil {
		if xkb_api_ready() { xkb_api.state_unref(disp.xkb_state) }
		disp.xkb_state = nil
	}
	if disp.xkb_keymap != nil {
		if xkb_api_ready() { xkb_api.keymap_unref(disp.xkb_keymap) }
		disp.xkb_keymap = nil
	}
	if disp.xkb_ctx != nil {
		if xkb_api_ready() { xkb_api.context_unref(disp.xkb_ctx) }
		disp.xkb_ctx = nil
	}
}

@(private = "file")
xkb_mod_active :: proc(state: ^xkb_state, names: [2]cstring, count: int) -> bool {
	for i in 0..<count {
		if xkb_api.state_mod_name_is_active(state, names[i], XKB_STATE_MODS_EFFECTIVE) > 0 {
			return true
		}
	}
	return false
}

// xkb_update_modifiers applies the wl_keyboard.modifiers masks to the
// XKB state and recomputes Display.mods (ui.Mods_* bits).
xkb_update_modifiers :: proc(disp: ^Display, depressed, latched, locked, group: u32) {
	if disp == nil { return }
	disp.xkb_group = group
	if disp.xkb_state != nil && xkb_api_ready() {
		xkb_api.state_update_mask(disp.xkb_state, depressed, latched, locked, 0, 0, group)
		m: u32 = 0
		if xkb_api.state_mod_name_is_active(disp.xkb_state, "Shift", XKB_STATE_MODS_EFFECTIVE) > 0 {
			m |= ui.Mods_Shift
		}
		if xkb_api.state_mod_name_is_active(disp.xkb_state, "Control", XKB_STATE_MODS_EFFECTIVE) > 0 {
			m |= ui.Mods_Ctrl
		}
		if xkb_mod_active(disp.xkb_state, {"Alt", "Mod1"}, 2) {
			m |= ui.Mods_Alt
		}
		if xkb_mod_active(disp.xkb_state, {"Super", "Mod4"}, 2) {
			m |= ui.Mods_Super
		}
		disp.mods = m
		return
	}
	// Fallback xkb modifier bitmask layout: Shift=1, Control=4, Mod1=8, Mod4=64
	m: u32 = 0
	combined := depressed | latched | locked
	if combined & (1 << 0) != 0 { m |= ui.Mods_Shift }
	if combined & (1 << 2) != 0 { m |= ui.Mods_Ctrl }
	if combined & (1 << 3) != 0 { m |= ui.Mods_Alt }
	if combined & (1 << 6) != 0 { m |= ui.Mods_Super }
	disp.mods = m
}

@(private = "file")
xkb_text_printable :: proc(bytes: []u8) -> bool {
	for b in bytes {
		if b < 0x20 || b == 0x7F { return false }
	}
	return len(bytes) > 0
}

@(private = "file")
xkb_text_for_state :: proc(disp: ^Display, keycode: u32) -> string {
	if disp.xkb_state == nil { return "" }
	buf: [64]u8
	n := xkb_api.state_key_get_utf8(disp.xkb_state, keycode, &buf[0], size_of(buf))
	if n <= 0 { return "" }
	if int(n) <= len(buf) {
		if !xkb_text_printable(buf[:int(n)]) { return "" }
		out := make([]u8, int(n), disp.allocator)
		copy(out, buf[:int(n)])
		return string(out)
	}
	tmp := make([]u8, int(n)+1, disp.allocator)
	defer delete(tmp, disp.allocator)
	written := xkb_api.state_key_get_utf8(disp.xkb_state, keycode, &tmp[0], uint(n)+1)
	if written <= 0 || written > n { return "" }
	if !xkb_text_printable(tmp[:int(written)]) { return "" }
	out := make([]u8, int(written), disp.allocator)
	copy(out, tmp[:int(written)])
	return string(out)
}

@(private = "file")
evdev_key_repeats :: proc(code: u32) -> bool {
	switch code {
	case 29, 42, 54, 56, 58, 69, 70, 97, 99, 100, 119, 125, 126, 127:
		return false
	}
	return true
}

// xkb_base_rune filters a keysym-to-UTF32 codepoint to a printable base
// rune: control characters and named non-printable keys map to 0.
xkb_base_rune :: proc(cp: u32) -> rune {
	if cp == 0 { return 0 }
	if cp < 0x20 || cp == 0x7F || (cp >= 0x80 && cp <= 0x9F) { return 0 }
	return rune(cp)
}

// xkb_key_base returns the unmodified (level 0) rune for evdev `code`,
// falling back to the built-in evdev table. Returns 0 for control runes
// and named non-printable keys.
xkb_key_base :: proc(disp: ^Display, evdev_code: u32) -> rune {
	if disp != nil && disp.xkb_state != nil && disp.xkb_keymap != nil && xkb_api_ready() {
		keycode := evdev_code + XKB_KEYCODE_OFFSET
		syms: [^]u32
		count := xkb_api.keymap_key_get_syms(disp.xkb_keymap, keycode, disp.xkb_group, 0, &syms)
		if count > 0 && syms != nil {
			if syms[0] >= 0xfe00 && syms[0] <= 0xffff { return 0 }
			return xkb_base_rune(xkb_api.keysym_to_utf32(syms[0]))
		}
		return 0
	}
	if ch, ok := evdev_char(evdev_code, false); ok {
		return xkb_base_rune(u32(ch))
	}
	return 0
}

// xkb_key_repeats reports whether the keymap allows `code` to repeat;
// falls back to the standard evdev modifier exclusion.
xkb_key_repeats :: proc(disp: ^Display, evdev_code: u32) -> bool {
	if disp != nil && disp.xkb_keymap != nil && xkb_api_ready() {
		return xkb_api.keymap_key_repeats(disp.xkb_keymap, evdev_code + XKB_KEYCODE_OFFSET) != 0
	}
	return evdev_key_repeats(evdev_code)
}

// xkb_key_ui_code maps a named key from the XKB keysym (layout-remapped
// keys, ISO_Left_Tab, Insert, Menu, F13..F24); Unknown lets the shell fall
// back to its evdev table.
xkb_key_ui_code :: proc(disp: ^Display, evdev_code: u32) -> ui.Key_Code {
	if disp == nil || disp.xkb_state == nil || !xkb_api_ready() { return .Unknown }
	keycode := evdev_code + XKB_KEYCODE_OFFSET
	sym := xkb_api.state_key_get_one_sym(disp.xkb_state, keycode)
	switch sym {
	case 0xff1b: return .Escape
	case 0xff08: return .Backspace
	case 0xff09: return .Tab
	case 0xfe20: return .Backtab
	case 0xff0d, 0xff8d: return .Enter
	case 0x20: return .Space
	case 0xffff: return .Delete
	case 0xff63: return .Insert
	case 0xff67: return .Menu
	case 0xff61: return .Print_Screen
	case 0xff13: return .Pause
	case 0xff14: return .Scroll_Lock
	case 0xff7f: return .Num_Lock
	case 0xffe5: return .Caps_Lock
	case 0xff50: return .Home
	case 0xff57: return .End
	case 0xff55: return .Page_Up
	case 0xff56: return .Page_Down
	case 0xff51: return .Left
	case 0xff52: return .Up
	case 0xff53: return .Right
	case 0xff54: return .Down
	}
	if sym >= 0xffbe && sym <= 0xffd5 {
		return ui.Key_Code(u32(ui.Key_Code.F1) + (sym - 0xffbe))
	}
	return .Unknown
}

@(private = "file")
xkb_compose_text :: proc(disp: ^Display, sym: u32) -> (string, bool) {
	if disp == nil || disp.xkb_compose_state == nil || !xkb_compose_ok { return "", false }
	state := disp.xkb_compose_state
	if xkb_api.compose_state_feed(state, sym) != XKB_COMPOSE_FEED_ACCEPTED { return "", false }
	status := xkb_api.compose_state_status(state)
	switch status {
	case XKB_COMPOSE_COMPOSING:
		return "", true
	case XKB_COMPOSE_COMPOSED:
		buf: [64]u8
		n := xkb_api.compose_state_utf8(state, &buf[0], size_of(buf))
		xkb_api.compose_state_reset(state)
		if n <= 0 { return "", true }
		if int(n) > len(buf) { n = i32(len(buf)) }
		if !xkb_text_printable(buf[:int(n)]) { return "", true }
		out := make([]u8, int(n), disp.allocator)
		copy(out, buf[:int(n)])
		return string(out), true
	case XKB_COMPOSE_CANCELLED:
		xkb_api.compose_state_reset(state)
		return "", true
	}
	return "", false
}

// xkb_translate_key maps evdev `evdev_code` to the keyboard state's UTF-8
// text (allocated with Display.allocator, empty when non-printable or
// absent), the unmodified base rune, and whether the key repeats. Falls
// back to evdev_char when libxkbcommon is unavailable.
xkb_translate_key :: proc(disp: ^Display, evdev_code: u32) -> (text: string, base: rune, repeats: bool) {
	shift := false
	if disp != nil { shift = disp.mods & ui.Mods_Shift != 0 }
	if disp != nil && disp.xkb_state != nil && disp.xkb_keymap != nil && xkb_api_ready() {
		keycode := evdev_code + XKB_KEYCODE_OFFSET
		sym := xkb_api.state_key_get_one_sym(disp.xkb_state, keycode)
		if txt, consumed := xkb_compose_text(disp, sym); consumed {
			text = txt
			base = xkb_key_base(disp, evdev_code)
			repeats = xkb_key_repeats(disp, evdev_code)
			return
		}
		text = xkb_text_for_state(disp, keycode)
		base = xkb_key_base(disp, evdev_code)
		repeats = xkb_key_repeats(disp, evdev_code)
		return
	}
	if ch, ok := evdev_char(evdev_code, shift); ok {
		buf := make([]u8, 1, disp != nil ? disp.allocator : context.allocator)
		buf[0] = ch
		text = string(buf)
	}
	if ch, ok := evdev_char(evdev_code, false); ok {
		base = rune(ch)
	}
	repeats = evdev_key_repeats(evdev_code)
	return
}
