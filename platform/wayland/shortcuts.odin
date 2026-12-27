package wayland

// Global shortcuts through the XDG Desktop Portal
// (org.freedesktop.portal.GlobalShortcuts). Whole-list declarative
// shortcuts_set creates a session and binds the shortcuts asynchronously;
// Bound.trigger is the portal's display text, kept opaque and never parsed.
// Missing D-Bus/portal degrades to Unavailable without blocking the shell.

import "base:runtime"
import "core:fmt"
import "core:mem"
import dbus "chiib:platform/dbus"

// Shortcut_Status is the binding outcome for one shortcut wish.
Shortcut_Status :: enum u8 { Bound, Pending, Denied, Unavailable }

// Shortcut_Wish is one requested global shortcut.
Shortcut_Wish :: struct {
	id:                string,
	description:       string,
	preferred_trigger: string,
}

// Shortcut_Bound is one bound shortcut; trigger is opaque display text.
Shortcut_Bound :: struct {
	id:      string,
	trigger: string,
	status:  Shortcut_Status,
}

// Shortcut_Event is queued on Display.shortcut_events when the portal emits
// Activated; id is an owned copy freed with shortcut_event_free.
Shortcut_Event :: struct {
	id: string,
}

@(private)
Shortcut_State :: struct {
	disp:           ^Display,
	wishes:         []Shortcut_Wish,
	bounds:         []Shortcut_Bound,
	session_handle: string,
	create_request: string,
	bind_request:   string,
	handle_seq:     u32,
	need_bind:      bool,
	match_added:    bool,
	filter_added:   bool,
}

@(private = "file")
shortcut_dup_string :: proc(allocator: mem.Allocator, s: string) -> string {
	if len(s) == 0 { return "" }
	buf := make([]u8, len(s), allocator)
	copy(buf, transmute([]u8)s)
	return string(buf)
}

@(private = "file")
shortcut_free_string :: proc(allocator: mem.Allocator, s: string) {
	if len(s) > 0 { delete(transmute([]u8)s, allocator) }
}

@(private = "file")
shortcut_free_bounds :: proc(st: ^Shortcut_State) {
	allocator := disp_allocator(st.disp)
	if st.bounds != nil {
		for b in st.bounds {
			shortcut_free_string(allocator, b.id)
			shortcut_free_string(allocator, b.trigger)
		}
		delete(st.bounds, allocator)
	}
	st.bounds = nil
}

@(private = "file")
shortcut_free_wishes :: proc(st: ^Shortcut_State) {
	allocator := disp_allocator(st.disp)
	if st.wishes != nil {
		for w in st.wishes {
			shortcut_free_string(allocator, w.id)
			shortcut_free_string(allocator, w.description)
			shortcut_free_string(allocator, w.preferred_trigger)
		}
		delete(st.wishes, allocator)
	}
	st.wishes = nil
}

@(private = "file")
shortcut_set_all_status :: proc(st: ^Shortcut_State, status: Shortcut_Status) {
	for i in 0..<len(st.bounds) {
		st.bounds[i].status = status
	}
}

@(private = "file")
shortcut_set_bound :: proc(st: ^Shortcut_State, id: string, trigger: string) {
	allocator := disp_allocator(st.disp)
	for i in 0..<len(st.bounds) {
		if st.bounds[i].id == id {
			shortcut_free_string(allocator, st.bounds[i].trigger)
			st.bounds[i].trigger = shortcut_dup_string(allocator, trigger)
			st.bounds[i].status = .Bound
			return
		}
	}
}

@(private = "file")
shortcut_append_dict_string :: proc(it: ^dbus.Iter, key, val: string) {
	entry := dbus.iter_open_dict_entry(it)
	_ = dbus.iter_append_string(&entry, key)
	v := dbus.iter_open_variant(&entry, "s")
	_ = dbus.iter_append_string(&v, val)
	dbus.iter_close(&entry, &v)
	dbus.iter_close(it, &entry)
}

@(private = "file")
shortcut_handle_token :: proc(st: ^Shortcut_State, prefix: string, buf: []u8) -> string {
	st.handle_seq += 1
	return fmt.bprintf(buf, "%s_%d", prefix, st.handle_seq)
}

@(private = "file")
shortcut_parse_shortcuts :: proc(st: ^Shortcut_State, val: dbus.Iter) {
	v := val
	for _ in 0..<4 {
		if dbus.iter_arg_type(&v) != .Variant { break }
		v = dbus.iter_recurse(&v)
	}
	if dbus.iter_arg_type(&v) != .Array { return }
	arr := dbus.iter_recurse(&v)
	for dbus.iter_arg_type(&arr) == .Struct {
		e := dbus.iter_recurse(&arr)
		id := ""
		trigger := ""
		if dbus.iter_arg_type(&e) == .String {
			id = dbus.iter_get_string(&e)
			if dbus.iter_next(&e) {
				props := dbus.iter_recurse(&e)
				for dbus.iter_arg_type(&props) == .Dict_Entry {
					pe := dbus.iter_recurse(&props)
					if dbus.iter_arg_type(&pe) == .String {
						key := dbus.iter_get_string(&pe)
						if dbus.iter_next(&pe) {
							pv := dbus.iter_recurse(&pe)
							if key == "trigger_description" && dbus.iter_arg_type(&pv) == .String {
								trigger = dbus.iter_get_string(&pv)
							}
						}
					}
					if !dbus.iter_next(&props) { break }
				}
			}
		}
		if id != "" { shortcut_set_bound(st, id, trigger) }
		if !dbus.iter_next(&arr) { break }
	}
}

@(private = "file")
shortcut_parse_results :: proc(st: ^Shortcut_State, results_in: dbus.Iter) {
	results := results_in
	if dbus.iter_arg_type(&results) != .Array { return }
	arr := dbus.iter_recurse(&results)
	for dbus.iter_arg_type(&arr) == .Dict_Entry {
		entry := dbus.iter_recurse(&arr)
		if dbus.iter_arg_type(&entry) == .String {
			key := dbus.iter_get_string(&entry)
			if dbus.iter_next(&entry) && dbus.iter_arg_type(&entry) == .Variant {
				val := dbus.iter_recurse(&entry)
				if key == "session_handle" {
					v := val
					for _ in 0..<4 {
						if dbus.iter_arg_type(&v) != .Variant { break }
						v = dbus.iter_recurse(&v)
					}
					if dbus.iter_arg_type(&v) == .String {
						allocator := disp_allocator(st.disp)
						shortcut_free_string(allocator, st.session_handle)
						st.session_handle = shortcut_dup_string(allocator, dbus.iter_get_string(&v))
						if st.session_handle != "" { st.need_bind = true }
					}
				} else if key == "shortcuts" {
					shortcut_parse_shortcuts(st, val)
				}
			}
		}
		if !dbus.iter_next(&arr) { break }
	}
}

@(private = "file")
shortcut_filter :: proc(msg: dbus.Message, user: rawptr) -> dbus.Filter_Result {
	st := cast(^Shortcut_State)user
	if st == nil || st.disp == nil { return .Not_Yet_Handled }
	if dbus.message_is_signal(msg, "org.freedesktop.portal.GlobalShortcuts", "Activated") {
		it, ok := dbus.iter_init(msg)
		if ok && dbus.iter_arg_type(&it) == .Object_Path {
			session_handle := dbus.iter_get_object_path(&it)
			if dbus.iter_next(&it) && dbus.iter_arg_type(&it) == .String {
				id := dbus.iter_get_string(&it)
				if st.session_handle != "" && session_handle == st.session_handle {
					ev_id := shortcut_dup_string(disp_allocator(st.disp), id)
					if ev_id != "" {
						append(&st.disp.shortcut_events, Shortcut_Event{id = ev_id})
						display_wake(st.disp)
					}
				}
			}
		}
		return .Handled
	}
	if dbus.message_is_signal(msg, "org.freedesktop.portal.Request", "Response") {
		path := dbus.message_path(msg)
		is_create := path != "" && path == st.create_request
		is_bind := path != "" && path == st.bind_request
		if !is_create && !is_bind { return .Not_Yet_Handled }
		it, ok := dbus.iter_init(msg)
		if !ok || dbus.iter_arg_type(&it) != .Uint32 { return .Handled }
		code := dbus.iter_get_uint32(&it)
		if code != 0 {
			shortcut_set_all_status(st, .Denied)
			return .Handled
		}
		if dbus.iter_next(&it) { shortcut_parse_results(st, dbus.iter_recurse(&it)) }
		if is_bind {
			// BindShortcuts completed: shortcuts the portal did not return
			// were not granted.
			for i in 0..<len(st.bounds) {
				if st.bounds[i].status == .Pending { st.bounds[i].status = .Denied }
			}
		}
		return .Handled
	}
	return .Not_Yet_Handled
}

@(private = "file")
shortcut_close_session :: proc(st: ^Shortcut_State) {
	if st == nil || st.session_handle == "" { return }
	allocator := disp_allocator(st.disp)
	if st.disp != nil && st.disp.session_bus != nil {
		msg := dbus.message_new_method_call("org.freedesktop.portal.Desktop", st.session_handle, "org.freedesktop.portal.Session", "Close")
		if msg.raw != nil {
			reply, err := dbus.call(st.disp.session_bus, msg, 500)
			dbus.message_unref(msg)
			if err == .None { dbus.message_unref(reply) }
		}
	}
	shortcut_free_string(allocator, st.session_handle)
	st.session_handle = ""
}

@(private = "file")
shortcut_send_bind :: proc(st: ^Shortcut_State) {
	conn := st.disp.session_bus
	if conn == nil || st.session_handle == "" { return }
	msg := dbus.message_new_method_call("org.freedesktop.portal.Desktop", "/org/freedesktop/portal/desktop", "org.freedesktop.portal.GlobalShortcuts", "BindShortcuts")
	if msg.raw == nil {
		shortcut_set_all_status(st, .Unavailable)
		return
	}
	defer dbus.message_unref(msg)
	it := dbus.iter_init_append(msg)
	_ = dbus.iter_append_object_path(&it, st.session_handle)
	arr := dbus.iter_open_array(&it, "(sa{sv})")
	for w in st.wishes {
		e := dbus.iter_open_struct(&arr)
		_ = dbus.iter_append_string(&e, w.id)
		props := dbus.iter_open_array(&e, "{sv}")
		shortcut_append_dict_string(&props, "description", w.description)
		if w.preferred_trigger != "" {
			shortcut_append_dict_string(&props, "preferred_trigger", w.preferred_trigger)
		}
		dbus.iter_close(&e, &props)
		dbus.iter_close(&arr, &e)
	}
	dbus.iter_close(&it, &arr)
	_ = dbus.iter_append_string(&it, "")
	token_buf: [48]u8
	token := shortcut_handle_token(st, "chiib_bind", token_buf[:])
	opts := dbus.iter_open_array(&it, "{sv}")
	shortcut_append_dict_string(&opts, "handle_token", token)
	dbus.iter_close(&it, &opts)

	reply, err := dbus.call(conn, msg, 1500)
	if err != .None {
		if err == .Denied { shortcut_set_all_status(st, .Denied) } else { shortcut_set_all_status(st, .Unavailable) }
		return
	}
	defer dbus.message_unref(reply)
	rit, ok := dbus.iter_init(reply)
	allocator := disp_allocator(st.disp)
	if ok && dbus.iter_arg_type(&rit) == .Object_Path {
		shortcut_free_string(allocator, st.bind_request)
		st.bind_request = shortcut_dup_string(allocator, dbus.iter_get_object_path(&rit))
	}
}

@(private)
shortcuts_tick :: proc(disp: ^Display) {
	if disp == nil || disp.shortcut_state == nil { return }
	st := disp.shortcut_state
	if !st.need_bind { return }
	st.need_bind = false
	if disp.session_bus != nil { shortcut_send_bind(st) }
}

// shortcuts_set replaces the whole shortcut wish list and starts a portal
// session asynchronously. Returns the Display-owned bound list (valid until
// the next shortcuts_set or display disconnect); entries move from Pending
// to Bound/Denied as portal Response signals arrive, then Activated signals
// queue Shortcut_Events. Degrades to Unavailable without D-Bus/portal.
shortcuts_set :: proc(disp: ^Display, wishes: []Shortcut_Wish) -> []Shortcut_Bound {
	if disp == nil { return nil }
	st := disp.shortcut_state
	if st == nil {
		st = new(Shortcut_State, disp_allocator(disp))
		st.disp = disp
		disp.shortcut_state = st
	}
	allocator := disp_allocator(disp)
	shortcut_free_wishes(st)
	shortcut_free_bounds(st)
	shortcut_free_string(allocator, st.create_request); st.create_request = ""
	shortcut_free_string(allocator, st.bind_request); st.bind_request = ""
	st.need_bind = false
	reuse_session := st.session_handle != ""
	if len(wishes) == 0 {
		shortcut_close_session(st)
		reuse_session = false
	}

	if len(wishes) > 0 {
		st.wishes = make([]Shortcut_Wish, len(wishes), allocator)
		for w, i in wishes {
			st.wishes[i] = Shortcut_Wish{
				id = shortcut_dup_string(allocator, w.id),
				description = shortcut_dup_string(allocator, w.description),
				preferred_trigger = shortcut_dup_string(allocator, w.preferred_trigger),
			}
		}
		st.bounds = make([]Shortcut_Bound, len(wishes), allocator)
		for w, i in wishes {
			st.bounds[i] = Shortcut_Bound{
				id = shortcut_dup_string(allocator, w.id),
				status = .Pending,
			}
		}
	}

	conn, derr := session_connection(disp)
	if derr != .None {
		shortcut_set_all_status(st, .Unavailable)
		return st.bounds[:]
	}
	if !st.match_added {
		_ = dbus.add_match(conn, "type='signal',interface='org.freedesktop.portal.Request',member='Response'")
		_ = dbus.add_match(conn, "type='signal',interface='org.freedesktop.portal.GlobalShortcuts',member='Activated'")
		st.match_added = true
	}
	if !st.filter_added {
		_ = dbus.add_filter(conn, shortcut_filter, st)
		st.filter_added = true
	}
	if len(wishes) == 0 { return st.bounds[:] }
	if reuse_session {
		// rebind on the live portal session instead of leaking/creating one
		st.need_bind = true
		return st.bounds[:]
	}
	if st.session_handle != "" { shortcut_close_session(st) }

	msg := dbus.message_new_method_call("org.freedesktop.portal.Desktop", "/org/freedesktop/portal/desktop", "org.freedesktop.portal.GlobalShortcuts", "CreateSession")
	if msg.raw == nil {
		shortcut_set_all_status(st, .Unavailable)
		return st.bounds[:]
	}
	defer dbus.message_unref(msg)
	it := dbus.iter_init_append(msg)
	opts := dbus.iter_open_array(&it, "{sv}")
	token_buf: [48]u8
	session_buf: [48]u8
	handle_token := shortcut_handle_token(st, "chiib_create", token_buf[:])
	session_token := shortcut_handle_token(st, "chiib_session", session_buf[:])
	shortcut_append_dict_string(&opts, "handle_token", handle_token)
	shortcut_append_dict_string(&opts, "session_handle_token", session_token)
	dbus.iter_close(&it, &opts)

	reply, err := dbus.call(conn, msg, 1500)
	if err != .None {
		if err == .Denied { shortcut_set_all_status(st, .Denied) } else { shortcut_set_all_status(st, .Unavailable) }
		return st.bounds[:]
	}
	defer dbus.message_unref(reply)
	rit, ok := dbus.iter_init(reply)
	if ok && dbus.iter_arg_type(&rit) == .Object_Path {
		st.create_request = shortcut_dup_string(allocator, dbus.iter_get_object_path(&rit))
	} else {
		shortcut_set_all_status(st, .Unavailable)
	}
	return st.bounds[:]
}

// shortcut_event_free releases an event id after the shell delivers it.
shortcut_event_free :: proc(disp: ^Display, ev: ^Shortcut_Event) {
	if disp == nil || ev == nil { return }
	shortcut_free_string(disp_allocator(disp), ev.id)
	ev.id = ""
}

@(private)
shortcuts_disconnect :: proc(disp: ^Display) {
	if disp == nil { return }
	allocator := disp_allocator(disp)
	for i in 0..<len(disp.shortcut_events) {
		shortcut_free_string(allocator, disp.shortcut_events[i].id)
		disp.shortcut_events[i].id = ""
	}
	clear(&disp.shortcut_events)
	st := disp.shortcut_state
	if st != nil {
		shortcut_free_wishes(st)
		shortcut_free_bounds(st)
		shortcut_free_string(allocator, st.session_handle)
		shortcut_free_string(allocator, st.create_request)
		shortcut_free_string(allocator, st.bind_request)
		free(st, allocator)
		disp.shortcut_state = nil
	}
}
