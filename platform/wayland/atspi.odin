package wayland

// AT-SPI2 accessibility bridge (slice 9 wave 2). Connects to the
// accessibility bus returned by org.a11y.Bus.GetAddress, embeds the
// application root with the registry, and publishes the per-window
// ui.Sem_Entry snapshots at /org/a11y/atspi/accessible/... serving
// Accessible, Component, Action, Text and Value. Absent a11y bus or registry
// degrades to inactive without touching the frame path.

import "core:fmt"
import ui "chiib:ui"
import dbus "chiib:platform/dbus"

// Atspi_Action is a semantic action queued by a screen reader for the shell
// to forward into the target window's Context before its next build.
Atspi_Action :: struct {
	win_key: u64,
	key:     u64,
	kind:    ui.Sem_Action_Kind,
}

@(private)
Atspi_Entry :: struct {
	key:        u64,
	parent_idx: i32,
	role_id:    u32,
	states:     [2]u32,
	rect:       ui.Rect,
	name_off:   i32,
	name_len:   i32,
	desc_off:   i32,
	desc_len:   i32,
	value_off:  i32,
	value_len:  i32,
	has_action: bool,
	is_text:    bool,
	is_value:   bool,
}

@(private)
Atspi_Window :: struct {
	win_key:   u64,
	title_off: i32,
	title_len: i32,
	entries:   [dynamic]Atspi_Entry,
	strings:   [dynamic]u8,
}

@(private)
Atspi_State :: struct {
	disp:    ^Display,
	conn:    ^dbus.Connection,
	active:  bool,
	tried:   bool,
	windows: [dynamic]Atspi_Window,
}

// --- semantic → AT-SPI2 mapping (schema freeze table) ----------------------

// atspi_role_for maps a semantic role to the AT-SPI2 role number.
atspi_role_for :: proc(role: ui.Sem_Role) -> u32 {
	switch role {
	case .None:        return 0
	case .Window:      return 69 // ATSPI_ROLE_WINDOW
	case .Panel:       return 39 // ATSPI_ROLE_PANEL
	case .Button:       return 43 // ATSPI_ROLE_PUSH_BUTTON
	case .Check_Box:    return 7  // ATSPI_ROLE_CHECK_BOX
	case .Radio:        return 44 // ATSPI_ROLE_RADIO_BUTTON
	case .Text_Input:   return 79 // ATSPI_ROLE_ENTRY
	case .Text_Area:    return 61 // ATSPI_ROLE_TEXT
	case .Label:        return 29 // ATSPI_ROLE_LABEL
	case .List:         return 31 // ATSPI_ROLE_LIST
	case .List_Item:    return 32 // ATSPI_ROLE_LIST_ITEM
	case .Menu:         return 33 // ATSPI_ROLE_MENU
	case .Menu_Item:    return 35 // ATSPI_ROLE_MENU_ITEM
	case .Dialog:       return 16 // ATSPI_ROLE_DIALOG
	case .Slider:       return 51 // ATSPI_ROLE_SLIDER
	case .Progress_Bar: return 42 // ATSPI_ROLE_PROGRESS_BAR
	case .Tab:          return 37 // ATSPI_ROLE_PAGE_TAB
	case .Tab_List:     return 38 // ATSPI_ROLE_PAGE_TAB_LIST
	case .Table:        return 55 // ATSPI_ROLE_TABLE
	case .Tree:         return 64 // ATSPI_ROLE_TREE
	case .Scroll_Area:  return 49 // ATSPI_ROLE_SCROLL_PANE
	case .Link:         return 88 // ATSPI_ROLE_LINK
	}
	return 0
}

// atspi_role_name returns the AT-SPI2 role name for a role number produced
// by atspi_role_for.
atspi_role_name :: proc(role_id: u32) -> string {
	switch role_id {
	case 69: return "window"
	case 39: return "panel"
	case 43: return "push button"
	case 7:  return "check box"
	case 44: return "radio button"
	case 79: return "entry"
	case 61: return "text"
	case 29: return "label"
	case 31: return "list"
	case 32: return "list item"
	case 33: return "menu"
	case 35: return "menu item"
	case 16: return "dialog"
	case 51: return "slider"
	case 42: return "progress bar"
	case 37: return "page tab"
	case 38: return "page tab list"
	case 55: return "table"
	case 64: return "tree"
	case 49: return "scroll pane"
	case 88: return "link"
	case 75: return "application"
	}
	return "invalid"
}

@(private = "file")
atspi_state_set :: proc(bits: ^[2]u32, index: u32) {
	if index < 64 { bits[index / 32] |= 1 << (index % 32) }
}

// atspi_state_bits maps semantic states to the two-word AT-SPI2 state
// bitfield. Disabled clears Enabled/Sensitive; Showing/Visible are always
// set for a live tree.
atspi_state_bits :: proc(states: ui.Sem_State) -> [2]u32 {
	bits: [2]u32
	atspi_state_set(&bits, 25) // SHOWING
	atspi_state_set(&bits, 30) // VISIBLE
	if .Disabled not_in states {
		atspi_state_set(&bits, 8)  // ENABLED
		atspi_state_set(&bits, 24) // SENSITIVE
	}
	if .Focused in states { atspi_state_set(&bits, 12) } // FOCUSED
	if .Checked in states { atspi_state_set(&bits, 4) }  // CHECKED
	if .Expanded in states { atspi_state_set(&bits, 10) } // EXPANDED
	if .Selected in states { atspi_state_set(&bits, 23) } // SELECTED
	if .Modal in states { atspi_state_set(&bits, 16) }    // MODAL
	if .Read_Only in states { atspi_state_set(&bits, 43) } // READ_ONLY
	return bits
}

// atspi_state_bits_for adds the role-derived states (Focusable, Editable,
// Single_Line/Multi_Line).
atspi_state_bits_for :: proc(role: ui.Sem_Role, states: ui.Sem_State) -> [2]u32 {
	bits := atspi_state_bits(states)
	if .Disabled not_in states {
		#partial switch role {
		case .Button, .Check_Box, .Radio, .Text_Input, .Text_Area, .Slider, .Tab, .Menu_Item, .List_Item, .Link:
			atspi_state_set(&bits, 11) // FOCUSABLE
		}
	}
	if role == .Text_Input {
		atspi_state_set(&bits, 26) // SINGLE_LINE
		if .Read_Only not_in states { atspi_state_set(&bits, 7) } // EDITABLE
	} else if role == .Text_Area {
		atspi_state_set(&bits, 17) // MULTI_LINE
		if .Read_Only not_in states { atspi_state_set(&bits, 7) } // EDITABLE
	}
	if role == .Check_Box || role == .Radio { atspi_state_set(&bits, 41) } // CHECKABLE
	return bits
}

// --- snapshot helpers -------------------------------------------------------

@(private = "file")
atspi_append_string :: proc(w: ^Atspi_Window, s: string) -> (off, length: i32) {
	off = i32(len(w.strings))
	length = i32(len(s))
	for i in 0..<len(s) { append(&w.strings, s[i]) }
	return off, length
}

@(private = "file")
atspi_string :: proc(w: ^Atspi_Window, off, length: i32) -> string {
	if length <= 0 { return "" }
	lo := int(off)
	hi := lo + int(length)
	if lo < 0 || hi > len(w.strings) { return "" }
	return string(w.strings[lo:hi])
}

@(private = "file")
atspi_find_window :: proc(st: ^Atspi_State, win_key: u64) -> ^Atspi_Window {
	for i in 0..<len(st.windows) {
		if st.windows[i].win_key == win_key { return &st.windows[i] }
	}
	return nil
}

@(private = "file")
atspi_clear_window :: proc(w: ^Atspi_Window) {
	if w.entries != nil {
		delete(w.entries)
		w.entries = nil
	}
	if w.strings != nil {
		delete(w.strings)
		w.strings = nil
	}
}

@(private = "file")
atspi_window_path :: proc(win_key: u64, buf: []u8) -> string {
	return fmt.bprintf(buf, "/org/a11y/atspi/accessible/w%x", win_key)
}

@(private = "file")
atspi_entry_path :: proc(win_key, key: u64, buf: []u8) -> string {
	return fmt.bprintf(buf, "/org/a11y/atspi/accessible/w%x_k%x", win_key, key)
}

@(private = "file")
atspi_parse_hex :: proc(s: string) -> (u64, bool) {
	if len(s) == 0 { return 0, false }
	v: u64
	for i in 0..<len(s) {
		c := s[i]
		d: u64
		switch c {
		case '0'..='9': d = u64(c - '0')
		case 'a'..='f': d = u64(c - 'a' + 10)
		case 'A'..='F': d = u64(c - 'A' + 10)
		case: return 0, false
		}
		v = v * 16 + d
	}
	return v, true
}

@(private = "file")
atspi_rune_count :: proc(s: string) -> i32 {
	n: i32
	for i in 0..<len(s) {
		if (s[i] & 0xC0) != 0x80 { n += 1 }
	}
	return n
}

@(private = "file")
atspi_text_slice :: proc(s: string, start, end: i32) -> string {
	lo := int(start)
	hi := int(end)
	if lo < 0 { lo = 0 }
	if hi < 0 || hi > len(s) { hi = len(s) }
	if lo > hi || lo > len(s) { return "" }
	return s[lo:hi]
}

// --- embed / connect --------------------------------------------------------

// atspi_sync copies a window's semantic snapshot for the a11y bridge. Strings
// are resolved through ctx and copied into the Display-owned snapshot; calls
// are cheap and capacity-retained. Does nothing when the a11y bus is absent.
atspi_sync :: proc(disp: ^Display, win_key: u64, title: string, entries: []ui.Sem_Entry, ctx: ^ui.Context) {
	if disp == nil || ctx == nil { return }
	st := disp.atspi_state
	if st == nil || !st.active {
		if !atspi_ensure(disp) { return }
		st = disp.atspi_state
		if st == nil || !st.active { return }
	}
	allocator := disp_allocator(disp)
	w := atspi_find_window(st, win_key)
	if w == nil {
		append(&st.windows, Atspi_Window{win_key = win_key})
		w = &st.windows[len(st.windows) - 1]
		w.entries.allocator = allocator
		w.strings.allocator = allocator
	}
	clear(&w.entries)
	clear(&w.strings)
	w.title_off, w.title_len = atspi_append_string(w, title)
	for e in entries {
		role_id := atspi_role_for(e.role)
		entry := Atspi_Entry{
			key = e.key,
			parent_idx = e.parent_idx,
			role_id = role_id,
			states = atspi_state_bits_for(e.role, e.states),
			rect = e.rect,
			has_action = e.role == .Button || e.role == .Check_Box || e.role == .Radio || e.role == .Menu_Item || e.role == .Tab || e.role == .List_Item || e.role == .Link,
			is_text = e.role == .Text_Input || e.role == .Text_Area,
			is_value = e.role == .Slider || e.role == .Progress_Bar,
		}
		entry.name_off, entry.name_len = atspi_append_string(w, ui.sem_label(ctx, e))
		entry.desc_off, entry.desc_len = atspi_append_string(w, ui.sem_description(ctx, e))
		entry.value_off, entry.value_len = atspi_append_string(w, ui.sem_value(ctx, e))
		append(&w.entries, entry)
	}
}

@(private = "file")
atspi_ensure :: proc(disp: ^Display) -> bool {
	if disp == nil { return false }
	st := disp.atspi_state
	if st == nil {
		st = new(Atspi_State, disp_allocator(disp))
		st.disp = disp
		st.windows.allocator = disp_allocator(disp)
		disp.atspi_state = st
	}
	if st.active { return true }
	if st.tried { return false }
	st.tried = true

	session, serr := session_connection(disp)
	if serr != .None { return false }
	msg := dbus.message_new_method_call("org.a11y.Bus", "/org/a11y/bus", "org.a11y.Bus", "GetAddress")
	if msg.raw == nil { return false }
	reply, err := dbus.call(session, msg, 1000)
	dbus.message_unref(msg)
	if err != .None { return false }
	rit, ok := dbus.iter_init(reply)
	if !ok || dbus.iter_arg_type(&rit) != .String {
		dbus.message_unref(reply)
		return false
	}
	addr := dbus.iter_get_string(&rit)
	a11y: ^dbus.Connection
	aerr := dbus.Error.Unavailable
	if addr != "" { a11y, aerr = dbus.connect_address(addr, disp_allocator(disp)) }
	dbus.message_unref(reply)
	if a11y == nil || aerr != .None { return false }
	st.conn = a11y
	if !dbus.register_object_path(a11y, "/org/a11y/atspi/accessible/root", atspi_object_handler, st) ||
	   !dbus.register_fallback(a11y, "/org/a11y/atspi/accessible", atspi_object_handler, st) {
		dbus.close(a11y)
		st.conn = nil
		return false
	}
	bus_name := dbus.unique_name(a11y)
	if bus_name == "" {
		dbus.close(a11y)
		st.conn = nil
		return false
	}
	embed := dbus.message_new_method_call("org.a11y.atspi.Registry", "/org/a11y/atspi/accessible/root", "org.a11y.atspi.Socket", "Embed")
	if embed.raw == nil {
		dbus.close(a11y)
		st.conn = nil
		return false
	}
	emit := dbus.iter_init_append(embed)
	plug := dbus.iter_open_struct(&emit)
	_ = dbus.iter_append_string(&plug, bus_name)
	_ = dbus.iter_append_object_path(&plug, "/org/a11y/atspi/accessible/root")
	dbus.iter_close(&emit, &plug)
	ereply, eerr := dbus.call(a11y, embed, 1000)
	dbus.message_unref(embed)
	if eerr != .None {
		dbus.close(a11y)
		st.conn = nil
		return false
	}
	dbus.message_unref(ereply)
	st.active = true
	return true
}

// atspi_remove_window drops a closed window's snapshot from the published
// accessibility tree.
atspi_remove_window :: proc(disp: ^Display, win_key: u64) {
	if disp == nil || disp.atspi_state == nil { return }
	st := disp.atspi_state
	for i in 0..<len(st.windows) {
		if st.windows[i].win_key == win_key {
			atspi_clear_window(&st.windows[i])
			ordered_remove(&st.windows, i)
			return
		}
	}
}

@(private)
atspi_pump :: proc(disp: ^Display) -> int {
	if disp == nil || disp.atspi_state == nil || disp.atspi_state.conn == nil { return 0 }
	return dbus.pump(disp.atspi_state.conn, 8)
}

@(private)
atspi_fd :: proc(disp: ^Display) -> i32 {
	if disp == nil || disp.atspi_state == nil || disp.atspi_state.conn == nil { return -1 }
	return dbus.connection_fd(disp.atspi_state.conn)
}

@(private)
atspi_disconnect :: proc(disp: ^Display) {
	if disp == nil || disp.atspi_state == nil { return }
	st := disp.atspi_state
	allocator := disp_allocator(disp)
	for i in 0..<len(st.windows) {
		atspi_clear_window(&st.windows[i])
	}
	delete(st.windows)
	if st.conn != nil { dbus.close(st.conn) }
	free(st, allocator)
	disp.atspi_state = nil
}

// --- target resolution & helpers ------------------------------------------

@(private = "file")
Target_Kind :: enum u8 { None, App_Root, Window, Entry }

@(private = "file")
Atspi_Target :: struct {
	kind:      Target_Kind,
	win_idx:   int,
	entry_idx: int,
	win_key:   u64,
}

@(private = "file")
Atspi_Info :: struct {
	kind:       Target_Kind,
	win:        ^Atspi_Window,
	entry:      ^Atspi_Entry,
	entry_idx:  int,
	win_key:    u64,
	role_id:    u32,
	states:     [2]u32,
	name:       string,
	desc:       string,
	value:      string,
	rect:       ui.Rect,
	key:        u64,
	has_action: bool,
	is_text:    bool,
	is_value:   bool,
}

@(private = "file")
atspi_lookup_path :: proc(st: ^Atspi_State, path: string) -> Atspi_Target {
	if path == "/org/a11y/atspi/accessible/root" {
		return Atspi_Target{kind = .App_Root}
	}
	prefix :: "/org/a11y/atspi/accessible/w"
	if len(path) <= len(prefix) || path[:len(prefix)] != prefix { return {} }
	rest := path[len(prefix):]
	sep := -1
	for i in 0..<len(rest) {
		if rest[i] == '_' { sep = i; break }
	}
	win_hex := rest
	entry_hex := ""
	if sep >= 0 {
		win_hex = rest[:sep]
		entry_tail := rest[sep + 1:]
		if len(entry_tail) < 2 || entry_tail[0] != 'k' { return {} }
		entry_hex = entry_tail[1:]
	}
	win_key, ok := atspi_parse_hex(win_hex)
	if !ok { return {} }
	for wi in 0..<len(st.windows) {
		w := &st.windows[wi]
		if w.win_key != win_key { continue }
		if entry_hex == "" {
			return Atspi_Target{kind = .Window, win_idx = wi, win_key = win_key}
		}
		key, kok := atspi_parse_hex(entry_hex)
		if !kok { return {} }
		for ei in 0..<len(w.entries) {
			if w.entries[ei].key == key {
				return Atspi_Target{kind = .Entry, win_idx = wi, entry_idx = ei, win_key = win_key}
			}
		}
		return {}
	}
	return {}
}

@(private = "file")
atspi_info_for :: proc(st: ^Atspi_State, t: Atspi_Target) -> Atspi_Info {
	info := Atspi_Info{kind = t.kind}
	switch t.kind {
	case .None:
		return info
	case .App_Root:
		info.role_id = 75 // ATSPI_ROLE_APPLICATION
		info.states = atspi_state_bits({})
		info.name = "chiib"
		return info
	case .Window:
		if t.win_idx < 0 || t.win_idx >= len(st.windows) { return info }
		w := &st.windows[t.win_idx]
		info.win = w
		info.win_key = w.win_key
		info.role_id = 69 // ATSPI_ROLE_WINDOW
		info.states = atspi_state_bits({})
		info.name = atspi_string(w, w.title_off, w.title_len)
		return info
	case .Entry:
		if t.win_idx < 0 || t.win_idx >= len(st.windows) { return info }
		w := &st.windows[t.win_idx]
		if t.entry_idx < 0 || t.entry_idx >= len(w.entries) { return info }
		e := &w.entries[t.entry_idx]
		info.win = w
		info.win_key = w.win_key
		info.entry = e
		info.entry_idx = t.entry_idx
		info.role_id = e.role_id
		info.states = e.states
		info.name = atspi_string(w, e.name_off, e.name_len)
		info.desc = atspi_string(w, e.desc_off, e.desc_len)
		info.value = atspi_string(w, e.value_off, e.value_len)
		info.rect = e.rect
		info.key = e.key
		info.has_action = e.has_action
		info.is_text = e.is_text
		info.is_value = e.is_value
		return info
	}
	return info
}

@(private = "file")
atspi_child_count :: proc(st: ^Atspi_State, info: ^Atspi_Info) -> i32 {
	switch info.kind {
	case .App_Root:
		return i32(len(st.windows))
	case .Window:
		n: i32
		for e in info.win.entries { if e.parent_idx == -1 { n += 1 } }
		return n
	case .Entry:
		n: i32
		for e in info.win.entries { if e.parent_idx == i32(info.entry_idx) { n += 1 } }
		return n
	case .None:
		return 0
	}
	return 0
}

@(private = "file")
atspi_append_ref :: proc(it: ^dbus.Iter, bus: string, path: string) {
	r := dbus.iter_open_struct(it)
	_ = dbus.iter_append_string(&r, bus)
	_ = dbus.iter_append_object_path(&r, path)
	dbus.iter_close(it, &r)
}

@(private = "file")
atspi_append_null_ref :: proc(it: ^dbus.Iter) {
	atspi_append_ref(it, "", "/org/a11y/atspi/null")
}

@(private = "file")
atspi_child_path_by_index :: proc(st: ^Atspi_State, info: ^Atspi_Info, index: i32, buf: []u8) -> (path: string, ok: bool) {
	if index < 0 { return "", false }
	switch info.kind {
	case .App_Root:
		if int(index) >= len(st.windows) { return "", false }
		return atspi_window_path(st.windows[index].win_key, buf), true
	case .Window:
		n: i32
		for e in info.win.entries {
			if e.parent_idx == -1 {
				if n == index { return atspi_entry_path(info.win.win_key, e.key, buf), true }
				n += 1
			}
		}
		return "", false
	case .Entry:
		n: i32
		for e in info.win.entries {
			if e.parent_idx == i32(info.entry_idx) {
				if n == index { return atspi_entry_path(info.win.win_key, e.key, buf), true }
				n += 1
			}
		}
		return "", false
	case .None:
		return "", false
	}
	return "", false
}

@(private = "file")
atspi_append_children :: proc(arr: ^dbus.Iter, st: ^Atspi_State, info: ^Atspi_Info) {
	bus := dbus.unique_name(st.conn)
	buf: [96]u8
	n := atspi_child_count(st, info)
	for i in 0..<int(n) {
		path, ok := atspi_child_path_by_index(st, info, i32(i), buf[:])
		if ok { atspi_append_ref(arr, bus, path) }
	}
}

@(private = "file")
atspi_parent_ref :: proc(st: ^Atspi_State, info: ^Atspi_Info, buf: []u8) -> (path: string, ok: bool) {
	switch info.kind {
	case .Window:
		return "/org/a11y/atspi/accessible/root", true
	case .Entry:
		e := info.entry
		if e.parent_idx < 0 {
			return atspi_window_path(info.win.win_key, buf), true
		}
		if int(e.parent_idx) < len(info.win.entries) {
			return atspi_entry_path(info.win.win_key, info.win.entries[e.parent_idx].key, buf), true
		}
		return "", false
	case .App_Root, .None:
		return "", false
	}
	return "", false
}

@(private = "file")
atspi_index_in_parent :: proc(st: ^Atspi_State, info: ^Atspi_Info) -> i32 {
	switch info.kind {
	case .Window:
		for i in 0..<len(st.windows) {
			if &st.windows[i] == info.win { return i32(i) }
		}
	case .Entry:
		if info.entry == nil { return -1 }
		n: i32
		for i in 0..<len(info.win.entries) {
			e := &info.win.entries[i]
			if e.parent_idx == info.entry.parent_idx {
				if e == info.entry { return n }
				n += 1
			}
		}
	case .App_Root, .None:
		return -1
	}
	return -1
}

@(private = "file")
atspi_find_at_point :: proc(st: ^Atspi_State, info: ^Atspi_Info, x, y: i32, buf: []u8) -> (path: string, ok: bool) {
	if info.kind != .Window && info.kind != .Entry { return "", false }
	w := info.win
	best := -1
	for i in 0..<len(w.entries) {
		e := &w.entries[i]
		if info.kind == .Entry && i != info.entry_idx && e.parent_idx != i32(info.entry_idx) { continue }
		ex := i32(e.rect.x); ey := i32(e.rect.y); ew := i32(e.rect.w); eh := i32(e.rect.h)
		if x >= ex && x < ex + ew && y >= ey && y < ey + eh { best = i }
	}
	if best < 0 { return "", false }
	return atspi_entry_path(w.win_key, w.entries[best].key, buf), true
}

// --- reply helpers ----------------------------------------------------------

@(private = "file")
atspi_append_interfaces :: proc(arr: ^dbus.Iter, info: ^Atspi_Info) {
	_ = dbus.iter_append_string(arr, "org.a11y.atspi.Accessible")
	_ = dbus.iter_append_string(arr, "org.a11y.atspi.Component")
	if info.has_action { _ = dbus.iter_append_string(arr, "org.a11y.atspi.Action") }
	if info.is_text { _ = dbus.iter_append_string(arr, "org.a11y.atspi.Text") }
	if info.is_value { _ = dbus.iter_append_string(arr, "org.a11y.atspi.Value") }
	if info.kind == .App_Root { _ = dbus.iter_append_string(arr, "org.a11y.atspi.Application") }
}

@(private = "file")
atspi_handle_accessible :: proc(conn: ^dbus.Connection, msg: dbus.Message, st: ^Atspi_State, info: ^Atspi_Info) -> bool {
	if dbus.message_interface(msg) != "org.a11y.atspi.Accessible" { return false }
	member := dbus.message_member(msg)
	switch member {
	case "GetChildAtIndex":
		it, ok := dbus.iter_init(msg)
		idx: i32 = -1
		if ok && dbus.iter_arg_type(&it) == .Int32 { idx = dbus.iter_get_int32(&it) }
		reply := dbus.message_new_method_return(msg)
		if reply.raw == nil { return true }
		defer dbus.message_unref(reply)
		rit := dbus.iter_init_append(reply)
		buf: [96]u8
		path, found := atspi_child_path_by_index(st, info, idx, buf[:])
		if found {
			atspi_append_ref(&rit, dbus.unique_name(st.conn), path)
		} else {
			atspi_append_null_ref(&rit)
		}
		_, _ = dbus.send(conn, reply)
		return true
	case "GetChildren":
		reply := dbus.message_new_method_return(msg)
		if reply.raw == nil { return true }
		defer dbus.message_unref(reply)
		rit := dbus.iter_init_append(reply)
		arr := dbus.iter_open_array(&rit, "(so)")
		atspi_append_children(&arr, st, info)
		dbus.iter_close(&rit, &arr)
		_, _ = dbus.send(conn, reply)
		return true
	case "GetIndexInParent":
		dbus.reply_int32(conn, msg, atspi_index_in_parent(st, info))
		return true
	case "GetRelationSet":
		reply := dbus.message_new_method_return(msg)
		if reply.raw == nil { return true }
		defer dbus.message_unref(reply)
		rit := dbus.iter_init_append(reply)
		arr := dbus.iter_open_array(&rit, "(ua(so))")
		dbus.iter_close(&rit, &arr)
		_, _ = dbus.send(conn, reply)
		return true
	case "GetRole":
		dbus.reply_uint32(conn, msg, info.role_id)
		return true
	case "GetRoleName", "GetLocalizedRoleName":
		dbus.reply_string(conn, msg, atspi_role_name(info.role_id))
		return true
	case "GetState":
		reply := dbus.message_new_method_return(msg)
		if reply.raw == nil { return true }
		defer dbus.message_unref(reply)
		rit := dbus.iter_init_append(reply)
		arr := dbus.iter_open_array(&rit, "u")
		_ = dbus.iter_append_uint32(&arr, info.states[0])
		_ = dbus.iter_append_uint32(&arr, info.states[1])
		dbus.iter_close(&rit, &arr)
		_, _ = dbus.send(conn, reply)
		return true
	case "GetAttributes":
		reply := dbus.message_new_method_return(msg)
		if reply.raw == nil { return true }
		defer dbus.message_unref(reply)
		rit := dbus.iter_init_append(reply)
		arr := dbus.iter_open_array(&rit, "{ss}")
		dbus.iter_close(&rit, &arr)
		_, _ = dbus.send(conn, reply)
		return true
	case "GetApplication":
		reply := dbus.message_new_method_return(msg)
		if reply.raw == nil { return true }
		defer dbus.message_unref(reply)
		rit := dbus.iter_init_append(reply)
		atspi_append_ref(&rit, dbus.unique_name(st.conn), "/org/a11y/atspi/accessible/root")
		_, _ = dbus.send(conn, reply)
		return true
	case "GetInterfaces":
		reply := dbus.message_new_method_return(msg)
		if reply.raw == nil { return true }
		defer dbus.message_unref(reply)
		rit := dbus.iter_init_append(reply)
		arr := dbus.iter_open_array(&rit, "s")
		atspi_append_interfaces(&arr, info)
		dbus.iter_close(&rit, &arr)
		_, _ = dbus.send(conn, reply)
		return true
	}
	return false
}

@(private = "file")
atspi_handle_component :: proc(conn: ^dbus.Connection, msg: dbus.Message, st: ^Atspi_State, info: ^Atspi_Info) -> bool {
	if dbus.message_interface(msg) != "org.a11y.atspi.Component" { return false }
	switch dbus.message_member(msg) {
	case "GetExtents":
		reply := dbus.message_new_method_return(msg)
		if reply.raw == nil { return true }
		defer dbus.message_unref(reply)
		rit := dbus.iter_init_append(reply)
		r := dbus.iter_open_struct(&rit)
		_ = dbus.iter_append_int32(&r, i32(info.rect.x))
		_ = dbus.iter_append_int32(&r, i32(info.rect.y))
		_ = dbus.iter_append_int32(&r, i32(info.rect.w))
		_ = dbus.iter_append_int32(&r, i32(info.rect.h))
		dbus.iter_close(&rit, &r)
		_, _ = dbus.send(conn, reply)
		return true
	case "Contains":
		it, ok := dbus.iter_init(msg)
		x, y: i32
		if ok && dbus.iter_arg_type(&it) == .Int32 {
			x = dbus.iter_get_int32(&it)
			if dbus.iter_next(&it) && dbus.iter_arg_type(&it) == .Int32 { y = dbus.iter_get_int32(&it) }
		}
		rx := i32(info.rect.x); ry := i32(info.rect.y)
		inside := x >= rx && x < rx + i32(info.rect.w) && y >= ry && y < ry + i32(info.rect.h)
		dbus.reply_bool(conn, msg, inside)
		return true
	case "GetAccessibleAtPoint":
		it, ok := dbus.iter_init(msg)
		x, y: i32
		if ok && dbus.iter_arg_type(&it) == .Int32 {
			x = dbus.iter_get_int32(&it)
			if dbus.iter_next(&it) && dbus.iter_arg_type(&it) == .Int32 { y = dbus.iter_get_int32(&it) }
		}
		reply := dbus.message_new_method_return(msg)
		if reply.raw == nil { return true }
		defer dbus.message_unref(reply)
		rit := dbus.iter_init_append(reply)
		buf: [96]u8
		path, found := atspi_find_at_point(st, info, x, y, buf[:])
		if found {
			atspi_append_ref(&rit, dbus.unique_name(st.conn), path)
		} else {
			atspi_append_null_ref(&rit)
		}
		_, _ = dbus.send(conn, reply)
		return true
	case "GetPosition":
		reply := dbus.message_new_method_return(msg)
		if reply.raw == nil { return true }
		defer dbus.message_unref(reply)
		rit := dbus.iter_init_append(reply)
		_ = dbus.iter_append_int32(&rit, i32(info.rect.x))
		_ = dbus.iter_append_int32(&rit, i32(info.rect.y))
		_, _ = dbus.send(conn, reply)
		return true
	case "GetSize":
		reply := dbus.message_new_method_return(msg)
		if reply.raw == nil { return true }
		defer dbus.message_unref(reply)
		rit := dbus.iter_init_append(reply)
		_ = dbus.iter_append_int32(&rit, i32(info.rect.w))
		_ = dbus.iter_append_int32(&rit, i32(info.rect.h))
		_, _ = dbus.send(conn, reply)
		return true
	case "GetLayer":
		reply := dbus.message_new_method_return(msg)
		if reply.raw == nil { return true }
		defer dbus.message_unref(reply)
		rit := dbus.iter_init_append(reply)
		_ = dbus.iter_append_uint32(&rit, 3) // ATSPI_LAYER_WIDGET
		_, _ = dbus.send(conn, reply)
		return true
	case "GetMDIZOrder":
		dbus.reply_int32(conn, msg, 0)
		return true
	case "GrabFocus":
		if info.kind == .Entry && info.key != 0 && st.disp != nil {
			append(&st.disp.atspi_actions, Atspi_Action{win_key = info.win_key, key = info.key, kind = .Focus})
			display_wake(st.disp)
		}
		dbus.reply_bool(conn, msg, info.kind == .Entry && info.key != 0)
		return true
	case "GetAlpha":
		dbus.reply_double(conn, msg, 1.0)
		return true
	case "SetExtents", "SetPosition", "SetSize", "ScrollTo", "ScrollToPoint":
		dbus.reply_bool(conn, msg, false)
		return true
	}
	return false
}

@(private = "file")
atspi_handle_action :: proc(conn: ^dbus.Connection, msg: dbus.Message, st: ^Atspi_State, info: ^Atspi_Info) -> bool {
	if dbus.message_interface(msg) != "org.a11y.atspi.Action" { return false }
	switch dbus.message_member(msg) {
	case "DoAction":
		it, ok := dbus.iter_init(msg)
		index: i32 = -1
		if ok && dbus.iter_arg_type(&it) == .Int32 { index = dbus.iter_get_int32(&it) }
		did := index == 0 && info.has_action && info.kind == .Entry && info.key != 0
		if did && st.disp != nil {
			append(&st.disp.atspi_actions, Atspi_Action{win_key = info.win_key, key = info.key, kind = .Press})
			display_wake(st.disp)
		}
		dbus.reply_bool(conn, msg, did)
		return true
	case "GetName", "GetLocalizedName":
		dbus.reply_string(conn, msg, info.has_action ? "press" : "")
		return true
	case "GetDescription":
		dbus.reply_string(conn, msg, info.has_action ? "Press" : "")
		return true
	case "GetKeyBinding":
		dbus.reply_string(conn, msg, "")
		return true
	case "GetActions":
		reply := dbus.message_new_method_return(msg)
		if reply.raw == nil { return true }
		defer dbus.message_unref(reply)
		rit := dbus.iter_init_append(reply)
		arr := dbus.iter_open_array(&rit, "(sss)")
		if info.has_action {
			a := dbus.iter_open_struct(&arr)
			_ = dbus.iter_append_string(&a, "press")
			_ = dbus.iter_append_string(&a, "Press")
			_ = dbus.iter_append_string(&a, "")
			dbus.iter_close(&arr, &a)
		}
		dbus.iter_close(&rit, &arr)
		_, _ = dbus.send(conn, reply)
		return true
	}
	return false
}

@(private = "file")
atspi_handle_text :: proc(conn: ^dbus.Connection, msg: dbus.Message, st: ^Atspi_State, info: ^Atspi_Info) -> bool {
	if dbus.message_interface(msg) != "org.a11y.atspi.Text" { return false }
	switch dbus.message_member(msg) {
	case "GetCharacterCount":
		dbus.reply_int32(conn, msg, atspi_rune_count(info.value))
		return true
	case "GetText":
		it, ok := dbus.iter_init(msg)
		start, end: i32
		if ok && dbus.iter_arg_type(&it) == .Int32 {
			start = dbus.iter_get_int32(&it)
			if dbus.iter_next(&it) && dbus.iter_arg_type(&it) == .Int32 { end = dbus.iter_get_int32(&it) }
		}
		dbus.reply_string(conn, msg, atspi_text_slice(info.value, start, end))
		return true
	case "GetNSelections":
		dbus.reply_int32(conn, msg, 0)
		return true
	case "GetSelection":
		reply := dbus.message_new_method_return(msg)
		if reply.raw == nil { return true }
		defer dbus.message_unref(reply)
		rit := dbus.iter_init_append(reply)
		_ = dbus.iter_append_int32(&rit, 0)
		_ = dbus.iter_append_int32(&rit, 0)
		_, _ = dbus.send(conn, reply)
		return true
	case "AddSelection", "RemoveSelection", "SetSelection":
		dbus.reply_bool(conn, msg, false)
		return true
	}
	return false
}

@(private = "file")
atspi_handle_value :: proc(conn: ^dbus.Connection, msg: dbus.Message, st: ^Atspi_State, info: ^Atspi_Info) -> bool {
	if dbus.message_interface(msg) != "org.a11y.atspi.Value" { return false }
	if dbus.message_member(msg) == "SetCurrentValue" {
		dbus.reply_bool(conn, msg, false)
		return true
	}
	return false
}

@(private = "file")
atspi_handle_application :: proc(conn: ^dbus.Connection, msg: dbus.Message, st: ^Atspi_State, info: ^Atspi_Info) -> bool {
	if info.kind != .App_Root || dbus.message_interface(msg) != "org.a11y.atspi.Application" { return false }
	switch dbus.message_member(msg) {
	case "GetLocale":
		dbus.reply_string(conn, msg, "C")
		return true
	case "GetApplicationBusAddress":
		dbus.reply_string(conn, msg, "")
		return true
	}
	return false
}

// --- properties -------------------------------------------------------------

@(private = "file")
atspi_accessible_prop_names := [?]string{"Name", "Description", "Parent", "ChildCount", "Locale", "AccessibleId", "HelpText"}
@(private = "file")
atspi_action_prop_names := [?]string{"NActions", "version"}
@(private = "file")
atspi_value_prop_names := [?]string{"CurrentValue", "MinimumValue", "MaximumValue", "MinimumIncrement", "version"}
@(private = "file")
atspi_application_prop_names := [?]string{"ToolkitName", "Version", "ToolkitVersion", "AtspiVersion", "InterfaceVersion", "Id"}

@(private = "file")
atspi_variant_string :: proc(it: ^dbus.Iter, s: string) {
	v := dbus.iter_open_variant(it, "s")
	_ = dbus.iter_append_string(&v, s)
	dbus.iter_close(it, &v)
}

@(private = "file")
atspi_prop_variant :: proc(it: ^dbus.Iter, st: ^Atspi_State, info: ^Atspi_Info, iface, name: string) -> bool {
	if iface == "org.a11y.atspi.Accessible" {
		switch name {
		case "Name":
			atspi_variant_string(it, info.name)
			return true
		case "Description":
			atspi_variant_string(it, info.desc)
			return true
		case "Parent":
			v := dbus.iter_open_variant(it, "(so)")
			buf: [96]u8
			path, ok := atspi_parent_ref(st, info, buf[:])
			if ok {
				atspi_append_ref(&v, dbus.unique_name(st.conn), path)
			} else {
				atspi_append_null_ref(&v)
			}
			dbus.iter_close(it, &v)
			return true
		case "ChildCount":
			v := dbus.iter_open_variant(it, "i")
			_ = dbus.iter_append_int32(&v, atspi_child_count(st, info))
			dbus.iter_close(it, &v)
			return true
		case "Locale":
			atspi_variant_string(it, "C")
			return true
		case "AccessibleId", "HelpText":
			atspi_variant_string(it, "")
			return true
		}
	} else if iface == "org.a11y.atspi.Component" || iface == "org.a11y.atspi.Action" ||
	          iface == "org.a11y.atspi.Text" || iface == "org.a11y.atspi.Value" {
		if name == "version" {
			v := dbus.iter_open_variant(it, "u")
			_ = dbus.iter_append_uint32(&v, 1)
			dbus.iter_close(it, &v)
			return true
		}
		if iface == "org.a11y.atspi.Action" && name == "NActions" {
			v := dbus.iter_open_variant(it, "i")
			_ = dbus.iter_append_int32(&v, info.has_action ? 1 : 0)
			dbus.iter_close(it, &v)
			return true
		}
		if iface == "org.a11y.atspi.Value" {
			switch name {
			case "CurrentValue", "MinimumValue", "MaximumValue", "MinimumIncrement":
				v := dbus.iter_open_variant(it, "d")
				val := 0.0
				if name == "MaximumValue" { val = 100.0 }
				if name == "MinimumIncrement" { val = 1.0 }
				_ = dbus.iter_append_double(&v, val)
				dbus.iter_close(it, &v)
				return true
			}
		}
	} else if iface == "org.a11y.atspi.Application" && info.kind == .App_Root {
		switch name {
		case "ToolkitName":
			atspi_variant_string(it, "chiib")
			return true
		case "Version", "ToolkitVersion", "AtspiVersion":
			atspi_variant_string(it, "")
			return true
		case "InterfaceVersion":
			v := dbus.iter_open_variant(it, "u"); _ = dbus.iter_append_uint32(&v, 1); dbus.iter_close(it, &v)
			return true
		case "Id":
			v := dbus.iter_open_variant(it, "i"); _ = dbus.iter_append_int32(&v, 0); dbus.iter_close(it, &v)
			return true
		}
	}
	return false
}

@(private = "file")
atspi_handle_properties :: proc(conn: ^dbus.Connection, msg: dbus.Message, st: ^Atspi_State, info: ^Atspi_Info) -> bool {
	if !dbus.message_is_method_call(msg, "org.freedesktop.DBus.Properties", "") { return false }
	switch dbus.message_member(msg) {
	case "Get":
		it, ok := dbus.iter_init(msg)
		if !ok || dbus.iter_arg_type(&it) != .String {
			dbus.reply_error(conn, msg, "org.freedesktop.DBus.Error.InvalidArgs", "expected interface and property")
			return true
		}
		iface := dbus.iter_get_string(&it)
		if !dbus.iter_next(&it) || dbus.iter_arg_type(&it) != .String {
			dbus.reply_error(conn, msg, "org.freedesktop.DBus.Error.InvalidArgs", "expected interface and property")
			return true
		}
		prop := dbus.iter_get_string(&it)
		reply := dbus.message_new_method_return(msg)
		if reply.raw == nil { return true }
		defer dbus.message_unref(reply)
		rit := dbus.iter_init_append(reply)
		if !atspi_prop_variant(&rit, st, info, iface, prop) {
			dbus.reply_error(conn, msg, "org.freedesktop.DBus.Error.UnknownProperty", "unknown property")
			return true
		}
		_, _ = dbus.send(conn, reply)
		return true
	case "GetAll":
		it, ok := dbus.iter_init(msg)
		if !ok || dbus.iter_arg_type(&it) != .String {
			dbus.reply_error(conn, msg, "org.freedesktop.DBus.Error.InvalidArgs", "expected interface")
			return true
		}
		iface := dbus.iter_get_string(&it)
		reply := dbus.message_new_method_return(msg)
		if reply.raw == nil { return true }
		defer dbus.message_unref(reply)
		rit := dbus.iter_init_append(reply)
		arr := dbus.iter_open_array(&rit, "{sv}")
		version_only := [?]string{"version"}
		props: []string
		switch iface {
		case "org.a11y.atspi.Accessible": props = atspi_accessible_prop_names[:]
		case "org.a11y.atspi.Component", "org.a11y.atspi.Text": props = version_only[:]
		case "org.a11y.atspi.Action": props = atspi_action_prop_names[:]
		case "org.a11y.atspi.Value": props = atspi_value_prop_names[:]
		case "org.a11y.atspi.Application":
			if info.kind == .App_Root { props = atspi_application_prop_names[:] }
		}
		for name in props {
			entry := dbus.iter_open_dict_entry(&arr)
			_ = dbus.iter_append_string(&entry, name)
			_ = atspi_prop_variant(&entry, st, info, iface, name)
			dbus.iter_close(&arr, &entry)
		}
		dbus.iter_close(&rit, &arr)
		_, _ = dbus.send(conn, reply)
		return true
	case "Set":
		dbus.reply_error(conn, msg, "org.freedesktop.DBus.Error.PropertyReadOnly", "property is read-only")
		return true
	}
	return false
}

// --- object path dispatch ---------------------------------------------------

@(private = "file")
atspi_object_handler :: proc(conn: ^dbus.Connection, msg: dbus.Message, user: rawptr) -> dbus.Filter_Result {
	st := cast(^Atspi_State)user
	if st == nil || !st.active || conn == nil { return .Not_Yet_Handled }
	if dbus.message_type(msg) != .Method_Call { return .Not_Yet_Handled }
	path := dbus.message_path(msg)
	target := atspi_lookup_path(st, path)
	if target.kind == .None {
		dbus.reply_error(conn, msg, "org.freedesktop.DBus.Error.UnknownObject", "unknown object")
		return .Handled
	}
	info := atspi_info_for(st, target)
	if atspi_handle_properties(conn, msg, st, &info) { return .Handled }
	if dbus.message_is_method_call(msg, "org.freedesktop.DBus.Introspectable", "Introspect") {
		reply := dbus.message_new_method_return(msg)
		if reply.raw != nil {
			rit := dbus.iter_init_append(reply)
			_ = dbus.iter_append_string(&rit, "<node/>")
			_, _ = dbus.send(conn, reply)
			dbus.message_unref(reply)
		}
		return .Handled
	}
	if atspi_handle_accessible(conn, msg, st, &info) { return .Handled }
	if atspi_handle_component(conn, msg, st, &info) { return .Handled }
	if atspi_handle_action(conn, msg, st, &info) { return .Handled }
	if atspi_handle_text(conn, msg, st, &info) { return .Handled }
	if atspi_handle_value(conn, msg, st, &info) { return .Handled }
	if atspi_handle_application(conn, msg, st, &info) { return .Handled }
	dbus.reply_error(conn, msg, "org.freedesktop.DBus.Error.UnknownMethod", "unknown method")
	return .Handled
}
