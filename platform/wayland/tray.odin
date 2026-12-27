package wayland

// System tray via org.kde.StatusNotifierItem + com.canonical.dbusmenu on the
// shared session bus (slice 9 wave 2). Whole-list declarative tray_set: a
// wish is remembered while the StatusNotifierWatcher is absent (Pending) and
// registered when the watcher owns its name. Events are queued on the
// Display and wake the shell pump.

import "base:runtime"
import "core:mem"
import dbus "chiib:platform/dbus"

// Tray_Status is the tray registration outcome.
Tray_Status :: enum u8 { Active, Pending, Unavailable, Invalid }

// Tray_Visibility maps to the SNI Status property. Zero value (.Active)
// shows the icon normally; .Passive hides it while keeping registration.
Tray_Visibility :: enum u8 { Active, Passive, Attention }

// Tray_Item is one declarative menu entry; separator entries ignore label
// and enabled. Non-separator items must have positive, unique IDs (0 is
// reserved for the dbusmenu root).
Tray_Item :: struct {
	id:        i32,
	label:     string,
	enabled:   bool,
	separator: bool,
}

// Tray_Wish is the whole tray state. `id` is the stable SNI application ID
// (defaults to "chiib" when empty). `icon_rgba` is straight-alpha RGBA
// (`icon_w*icon_h*4` bytes) published as ARGB32 network byte order.
Tray_Wish :: struct {
	id:         string,
	title:      string,
	tooltip:    string,
	visibility: Tray_Visibility,
	icon_rgba:  []u8,
	icon_w:     i32,
	icon_h:     i32,
	items:      []Tray_Item,
}

// Tray_Event_Kind is an activation of the item, a menu entry click, or a
// pre-open menu refresh request (dbusmenu AboutToShow).
Tray_Event_Kind :: enum u8 { Activate, Menu_Item, Menu_Requested }

// Tray_Event is queued on Display.tray_events for the shell app_event hook.
Tray_Event :: struct {
	kind:    Tray_Event_Kind,
	item_id: i32,
}

@(private)
Tray_State :: struct {
	disp:          ^Display,
	status:        Tray_Status,
	id:            string,
	title:         string,
	tooltip:       string,
	visibility:    Tray_Visibility,
	icon_bytes:    []u8,
	icon_w:        i32,
	icon_h:        i32,
	items:         []Tray_Item,
	menu_revision: u32,
	registered:    bool,
	match_added:   bool,
	need_register: bool,
}

// tray_visibility_string returns the SNI Status wire string for `v`.
tray_visibility_string :: proc(v: Tray_Visibility) -> string {
	switch v {
	case .Active:    return "Active"
	case .Passive:   return "Passive"
	case .Attention: return "NeedsAttention"
	}
	return "Active"
}

// tray_wish_validate checks that every non-separator item has a positive ID
// and that no two items share the same non-zero ID.
tray_wish_validate :: proc(wish: Tray_Wish) -> bool {
	for item, i in wish.items {
		if !item.separator && item.id <= 0 { return false }
		if item.id != 0 {
			for j in 0 ..< i {
				if wish.items[j].id == item.id { return false }
			}
		}
	}
	return true
}

@(private = "file")
tray_dup_string :: proc(allocator: mem.Allocator, s: string) -> string {
	if len(s) == 0 { return "" }
	buf := make([]u8, len(s), allocator)
	copy(buf, transmute([]u8)s)
	return string(buf)
}

@(private = "file")
tray_free_string :: proc(allocator: mem.Allocator, s: string) {
	if len(s) > 0 { delete(transmute([]u8)s, allocator) }
}

@(private = "file")
tray_icon_argb32 :: proc(allocator: mem.Allocator, rgba: []u8, w, h: i32) -> []u8 {
	if w <= 0 || h <= 0 { return nil }
	count := i64(w) * i64(h)
	if i64(len(rgba)) < count * 4 { return nil }
	out := make([]u8, int(count) * 4, allocator)
	for i in 0..<int(count) {
		src := i * 4
		out[src + 0] = rgba[src + 3] // A
		out[src + 1] = rgba[src + 0] // R
		out[src + 2] = rgba[src + 1] // G
		out[src + 3] = rgba[src + 2] // B
	}
	return out
}

@(private = "file")
tray_free_wish :: proc(st: ^Tray_State, allocator: mem.Allocator) {
	tray_free_string(allocator, st.id)
	st.id = ""
	tray_free_string(allocator, st.title)
	st.title = ""
	tray_free_string(allocator, st.tooltip)
	st.tooltip = ""
	if st.icon_bytes != nil { delete(st.icon_bytes, allocator) }
	st.icon_bytes = nil
	st.icon_w = 0
	st.icon_h = 0
	if st.items != nil {
		for it in st.items { tray_free_string(allocator, it.label) }
		delete(st.items, allocator)
	}
	st.items = nil
}

@(private = "file")
tray_store_wish :: proc(st: ^Tray_State, wish: Tray_Wish) {
	allocator := disp_allocator(st.disp)
	tray_free_wish(st, allocator)
	st.id = tray_dup_string(allocator, wish.id)
	st.title = tray_dup_string(allocator, wish.title)
	st.tooltip = tray_dup_string(allocator, wish.tooltip)
	st.visibility = wish.visibility
	if wish.icon_w > 0 && wish.icon_h > 0 {
		st.icon_bytes = tray_icon_argb32(allocator, wish.icon_rgba, wish.icon_w, wish.icon_h)
		if st.icon_bytes != nil {
			st.icon_w = wish.icon_w
			st.icon_h = wish.icon_h
		}
	}
	if len(wish.items) > 0 {
		st.items = make([]Tray_Item, len(wish.items), allocator)
		next_sep_id: i32 = -1
		for item, i in wish.items {
			id := item.id
			if item.separator && id == 0 {
				id = next_sep_id
				next_sep_id -= 1
			}
			st.items[i] = Tray_Item{
				id = id,
				label = tray_dup_string(allocator, item.label),
				enabled = item.enabled,
				separator = item.separator,
			}
		}
	}
	st.menu_revision += 1
}

// --- D-Bus reply helpers ----------------------------------------------------

@(private = "file")
tray_append_icon_pixmap :: proc(it: ^dbus.Iter, st: ^Tray_State) {
	v := dbus.iter_open_variant(it, "a(iiay)")
	arr := dbus.iter_open_array(&v, "(iiay)")
	if st.icon_bytes != nil {
		e := dbus.iter_open_struct(&arr)
		_ = dbus.iter_append_int32(&e, st.icon_w)
		_ = dbus.iter_append_int32(&e, st.icon_h)
		bytes := dbus.iter_open_array(&e, "y")
		for b in st.icon_bytes { _ = dbus.iter_append_byte(&bytes, b) }
		dbus.iter_close(&e, &bytes)
		dbus.iter_close(&arr, &e)
	}
	dbus.iter_close(&v, &arr)
	dbus.iter_close(it, &v)
}

@(private = "file")
tray_sni_prop_names := [?]string{
	"Category", "Id", "Title", "Status", "WindowId", "Menu", "ItemIsMenu",
	"IconName", "IconPixmap", "IconThemePath",
	"OverlayIconName", "OverlayIconPixmap",
	"AttentionIconName", "AttentionIconPixmap", "AttentionMovieName", "ToolTip",
}

@(private = "file")
tray_menu_prop_names := [?]string{"Version", "TextDirection", "Status"}

@(private = "file")
tray_prop_variant :: proc(it: ^dbus.Iter, st: ^Tray_State, iface, name: string) -> bool {
	if iface == "org.kde.StatusNotifierItem" {
		switch name {
		case "Category":
			v := dbus.iter_open_variant(it, "s"); _ = dbus.iter_append_string(&v, "ApplicationStatus"); dbus.iter_close(it, &v)
			return true
		case "Id":
			sni_id := len(st.id) > 0 ? st.id : "chiib"
			v := dbus.iter_open_variant(it, "s"); _ = dbus.iter_append_string(&v, sni_id); dbus.iter_close(it, &v)
			return true
		case "Title":
			v := dbus.iter_open_variant(it, "s"); _ = dbus.iter_append_string(&v, st.title); dbus.iter_close(it, &v)
			return true
		case "Status":
			v := dbus.iter_open_variant(it, "s"); _ = dbus.iter_append_string(&v, tray_visibility_string(st.visibility)); dbus.iter_close(it, &v)
			return true
		case "WindowId":
			v := dbus.iter_open_variant(it, "i"); _ = dbus.iter_append_int32(&v, 0); dbus.iter_close(it, &v)
			return true
		case "Menu":
			v := dbus.iter_open_variant(it, "o"); _ = dbus.iter_append_object_path(&v, "/MenuBar"); dbus.iter_close(it, &v)
			return true
		case "ItemIsMenu":
			v := dbus.iter_open_variant(it, "b"); _ = dbus.iter_append_bool(&v, false); dbus.iter_close(it, &v)
			return true
		case "IconName", "IconThemePath", "OverlayIconName", "AttentionIconName", "AttentionMovieName":
			v := dbus.iter_open_variant(it, "s"); _ = dbus.iter_append_string(&v, ""); dbus.iter_close(it, &v)
			return true
		case "IconPixmap":
			tray_append_icon_pixmap(it, st)
			return true
		case "OverlayIconPixmap", "AttentionIconPixmap":
			v := dbus.iter_open_variant(it, "a(iiay)")
			arr := dbus.iter_open_array(&v, "(iiay)")
			dbus.iter_close(&v, &arr)
			dbus.iter_close(it, &v)
			return true
		case "ToolTip":
			v := dbus.iter_open_variant(it, "(sa(iiay)ss)")
			s := dbus.iter_open_struct(&v)
			_ = dbus.iter_append_string(&s, "")
			arr := dbus.iter_open_array(&s, "(iiay)")
			dbus.iter_close(&s, &arr)
			tip_title := len(st.tooltip) > 0 ? st.title : ""
			_ = dbus.iter_append_string(&s, tip_title)
			_ = dbus.iter_append_string(&s, st.tooltip)
			dbus.iter_close(&v, &s)
			dbus.iter_close(it, &v)
			return true
		}
	} else if iface == "com.canonical.dbusmenu" {
		switch name {
		case "Version":
			v := dbus.iter_open_variant(it, "u"); _ = dbus.iter_append_uint32(&v, 3); dbus.iter_close(it, &v)
			return true
		case "TextDirection":
			v := dbus.iter_open_variant(it, "s"); _ = dbus.iter_append_string(&v, "ltr"); dbus.iter_close(it, &v)
			return true
		case "Status":
			v := dbus.iter_open_variant(it, "s"); _ = dbus.iter_append_string(&v, "normal"); dbus.iter_close(it, &v)
			return true
		}
	}
	return false
}

@(private = "file")
tray_handle_prop_get :: proc(conn: ^dbus.Connection, msg: dbus.Message, st: ^Tray_State) {
	it, ok := dbus.iter_init(msg)
	if !ok || dbus.iter_arg_type(&it) != .String {
		dbus.reply_error(conn, msg, "org.freedesktop.DBus.Error.InvalidArgs", "expected interface and property")
		return
	}
	iface := dbus.iter_get_string(&it)
	if !dbus.iter_next(&it) || dbus.iter_arg_type(&it) != .String {
		dbus.reply_error(conn, msg, "org.freedesktop.DBus.Error.InvalidArgs", "expected interface and property")
		return
	}
	name := dbus.iter_get_string(&it)
	reply := dbus.message_new_method_return(msg)
	if reply.raw == nil { return }
	defer dbus.message_unref(reply)
	rit := dbus.iter_init_append(reply)
	if !tray_prop_variant(&rit, st, iface, name) {
		dbus.reply_error(conn, msg, "org.freedesktop.DBus.Error.UnknownProperty", "unknown property")
		return
	}
	_, _ = dbus.send(conn, reply)
}

@(private = "file")
tray_handle_prop_get_all :: proc(conn: ^dbus.Connection, msg: dbus.Message, st: ^Tray_State) {
	it, ok := dbus.iter_init(msg)
	if !ok || dbus.iter_arg_type(&it) != .String {
		dbus.reply_error(conn, msg, "org.freedesktop.DBus.Error.InvalidArgs", "expected interface")
		return
	}
	iface := dbus.iter_get_string(&it)
	reply := dbus.message_new_method_return(msg)
	if reply.raw == nil { return }
	defer dbus.message_unref(reply)
	rit := dbus.iter_init_append(reply)
	arr := dbus.iter_open_array(&rit, "{sv}")
	if iface == "org.kde.StatusNotifierItem" {
		for name in tray_sni_prop_names {
			entry := dbus.iter_open_dict_entry(&arr)
			_ = dbus.iter_append_string(&entry, name)
			_ = tray_prop_variant(&entry, st, iface, name)
			dbus.iter_close(&arr, &entry)
		}
	} else if iface == "com.canonical.dbusmenu" {
		for name in tray_menu_prop_names {
			entry := dbus.iter_open_dict_entry(&arr)
			_ = dbus.iter_append_string(&entry, name)
			_ = tray_prop_variant(&entry, st, iface, name)
			dbus.iter_close(&arr, &entry)
		}
	}
	dbus.iter_close(&rit, &arr)
	_, _ = dbus.send(conn, reply)
}

@(private = "file")
tray_handle_properties :: proc(conn: ^dbus.Connection, msg: dbus.Message, st: ^Tray_State) -> bool {
	if !dbus.message_is_method_call(msg, "org.freedesktop.DBus.Properties", "") { return false }
	switch dbus.message_member(msg) {
	case "Get":
		tray_handle_prop_get(conn, msg, st)
		return true
	case "GetAll":
		tray_handle_prop_get_all(conn, msg, st)
		return true
	case "Set":
		dbus.reply_error(conn, msg, "org.freedesktop.DBus.Error.PropertyReadOnly", "property is read-only")
		return true
	}
	return false
}

@(private = "file")
tray_handle_introspect :: proc(conn: ^dbus.Connection, msg: dbus.Message) -> bool {
	if !dbus.message_is_method_call(msg, "org.freedesktop.DBus.Introspectable", "Introspect") { return false }
	reply := dbus.message_new_method_return(msg)
	if reply.raw == nil { return true }
	defer dbus.message_unref(reply)
	rit := dbus.iter_init_append(reply)
	_ = dbus.iter_append_string(&rit, "<node/>")
	_, _ = dbus.send(conn, reply)
	return true
}

// --- StatusNotifierItem object ---------------------------------------------

@(private = "file")
tray_sni_object :: proc(conn: ^dbus.Connection, msg: dbus.Message, user: rawptr) -> dbus.Filter_Result {
	st := cast(^Tray_State)user
	if st == nil || conn == nil { return .Not_Yet_Handled }
	if dbus.message_type(msg) != .Method_Call { return .Not_Yet_Handled }
	if tray_handle_properties(conn, msg, st) { return .Handled }
	if tray_handle_introspect(conn, msg) { return .Handled }
	if dbus.message_interface(msg) == "org.kde.StatusNotifierItem" {
		switch dbus.message_member(msg) {
		case "Activate":
			if st.disp != nil {
				append(&st.disp.tray_events, Tray_Event{kind = .Activate, item_id = 0})
				display_wake(st.disp)
			}
			dbus.reply_ok(conn, msg)
			return .Handled
		case "ContextMenu", "SecondaryActivate", "Scroll", "ProvideXdgActivationToken":
			dbus.reply_ok(conn, msg)
			return .Handled
		}
	}
	dbus.reply_error(conn, msg, "org.freedesktop.DBus.Error.UnknownMethod", "unknown method")
	return .Handled
}

// --- com.canonical.dbusmenu object -----------------------------------------

@(private = "file")
tray_menu_item_find :: proc(st: ^Tray_State, id: i32) -> ^Tray_Item {
	if st == nil || id == 0 { return nil }
	for i in 0..<len(st.items) {
		if st.items[i].id == id { return &st.items[i] }
	}
	return nil
}

@(private = "file")
tray_item_prop_variant :: proc(it: ^dbus.Iter, item: ^Tray_Item, name: string) -> bool {
	if item == nil { return false }
	switch name {
	case "label":
		v := dbus.iter_open_variant(it, "s"); _ = dbus.iter_append_string(&v, item.label); dbus.iter_close(it, &v)
		return true
	case "enabled":
		v := dbus.iter_open_variant(it, "b"); _ = dbus.iter_append_bool(&v, item.enabled); dbus.iter_close(it, &v)
		return true
	case "visible":
		v := dbus.iter_open_variant(it, "b"); _ = dbus.iter_append_bool(&v, true); dbus.iter_close(it, &v)
		return true
	case "type":
		v := dbus.iter_open_variant(it, "s"); _ = dbus.iter_append_string(&v, item.separator ? "separator" : "standard"); dbus.iter_close(it, &v)
		return true
	}
	return false
}

@(private = "file")
tray_menu_prop_variant :: proc(it: ^dbus.Iter, st: ^Tray_State, id: i32, name: string) -> bool {
	if id == 0 {
		if name == "children-display" {
			v := dbus.iter_open_variant(it, "s"); _ = dbus.iter_append_string(&v, "submenu"); dbus.iter_close(it, &v)
			return true
		}
		return tray_prop_variant(it, st, "com.canonical.dbusmenu", name)
	}
	return tray_item_prop_variant(it, tray_menu_item_find(st, id), name)
}

@(private = "file")
tray_item_prop_dict_entry :: proc(props: ^dbus.Iter, item: ^Tray_Item, name: string) {
	switch name {
	case "label", "enabled", "visible", "type":
	case:
		return
	}
	entry := dbus.iter_open_dict_entry(props)
	_ = dbus.iter_append_string(&entry, name)
	_ = tray_item_prop_variant(&entry, item, name)
	dbus.iter_close(props, &entry)
}

@(private = "file")
tray_menu_item_variant :: proc(arr: ^dbus.Iter, item: Tray_Item) {
	v := dbus.iter_open_variant(arr, "(ia{sv}av)")
	e := dbus.iter_open_struct(&v)
	_ = dbus.iter_append_int32(&e, item.id)
	props := dbus.iter_open_array(&e, "{sv}")
	dbus.iter_append_dict_string(&props, "label", item.label)
	dbus.iter_append_dict_bool(&props, "enabled", item.enabled)
	if item.separator { dbus.iter_append_dict_string(&props, "type", "separator") }
	dbus.iter_close(&e, &props)
	kids := dbus.iter_open_array(&e, "v")
	dbus.iter_close(&e, &kids)
	dbus.iter_close(&v, &e)
}

@(private = "file")
tray_menu_layout :: proc(rit: ^dbus.Iter, st: ^Tray_State) {
	_ = dbus.iter_append_uint32(rit, st.menu_revision)
	root := dbus.iter_open_struct(rit)
	_ = dbus.iter_append_int32(&root, 0)
	props := dbus.iter_open_array(&root, "{sv}")
	dbus.iter_append_dict_string(&props, "children-display", "submenu")
	dbus.iter_close(&root, &props)
	kids := dbus.iter_open_array(&root, "v")
	for item in st.items { tray_menu_item_variant(&kids, item) }
	dbus.iter_close(&root, &kids)
	dbus.iter_close(rit, &root)
}

@(private = "file")
tray_menu_object :: proc(conn: ^dbus.Connection, msg: dbus.Message, user: rawptr) -> dbus.Filter_Result {
	st := cast(^Tray_State)user
	if st == nil || conn == nil { return .Not_Yet_Handled }
	if dbus.message_type(msg) != .Method_Call { return .Not_Yet_Handled }
	if tray_handle_properties(conn, msg, st) { return .Handled }
	if tray_handle_introspect(conn, msg) { return .Handled }
	if dbus.message_interface(msg) == "com.canonical.dbusmenu" {
		switch dbus.message_member(msg) {
		case "GetLayout":
			reply := dbus.message_new_method_return(msg)
			if reply.raw == nil { return .Handled }
			rit := dbus.iter_init_append(reply)
			tray_menu_layout(&rit, st)
			_, _ = dbus.send(conn, reply)
			dbus.message_unref(reply)
			return .Handled
		case "Event":
			it, ok := dbus.iter_init(msg)
			if ok && dbus.iter_arg_type(&it) == .Int32 {
				id := dbus.iter_get_int32(&it)
				if dbus.iter_next(&it) && dbus.iter_arg_type(&it) == .String {
					event_id := dbus.iter_get_string(&it)
					if event_id == "clicked" && st.disp != nil {
						append(&st.disp.tray_events, Tray_Event{kind = .Menu_Item, item_id = id})
						display_wake(st.disp)
					}
				}
			}
			dbus.reply_ok(conn, msg)
			return .Handled
		case "AboutToShow":
			if st.disp != nil {
				append(&st.disp.tray_events, Tray_Event{kind = .Menu_Requested})
				display_wake(st.disp)
			}
			reply := dbus.message_new_method_return(msg)
			if reply.raw == nil { return .Handled }
			rit := dbus.iter_init_append(reply)
			_ = dbus.iter_append_bool(&rit, false)
			_, _ = dbus.send(conn, reply)
			dbus.message_unref(reply)
			return .Handled
		case "GetProperty":
			it, ok := dbus.iter_init(msg)
			id: i32
			prop: string
			if ok && dbus.iter_arg_type(&it) == .Int32 {
				id = dbus.iter_get_int32(&it)
				if dbus.iter_next(&it) && dbus.iter_arg_type(&it) == .String {
					prop = dbus.iter_get_string(&it)
				}
			}
			reply := dbus.message_new_method_return(msg)
			if reply.raw == nil { return .Handled }
			defer dbus.message_unref(reply)
			rit := dbus.iter_init_append(reply)
			if prop != "" && tray_menu_prop_variant(&rit, st, id, prop) {
				_, _ = dbus.send(conn, reply)
			} else {
				dbus.reply_error(conn, msg, "org.freedesktop.DBus.Error.UnknownProperty", "unknown property")
			}
			return .Handled
		case "GetGroupProperties":
			it, ok := dbus.iter_init(msg)
			allocator := disp_allocator(st.disp)
			ids := make([dynamic]i32, 0, allocator)
			defer delete(ids)
			names := make([dynamic]string, 0, allocator)
			defer delete(names)
			if ok && dbus.iter_arg_type(&it) == .Array {
				ids_it := dbus.iter_recurse(&it)
				for dbus.iter_arg_type(&ids_it) == .Int32 {
					append(&ids, dbus.iter_get_int32(&ids_it))
					if !dbus.iter_next(&ids_it) { break }
				}
				if dbus.iter_next(&it) && dbus.iter_arg_type(&it) == .Array {
					names_it := dbus.iter_recurse(&it)
					for dbus.iter_arg_type(&names_it) == .String {
						append(&names, dbus.iter_get_string(&names_it))
						if !dbus.iter_next(&names_it) { break }
					}
				}
			}
			reply := dbus.message_new_method_return(msg)
			if reply.raw == nil { return .Handled }
			rit := dbus.iter_init_append(reply)
			arr := dbus.iter_open_array(&rit, "(ia{sv})")
			default_names := [?]string{"label", "enabled", "visible", "type"}
			for id in ids {
				e := dbus.iter_open_struct(&arr)
				_ = dbus.iter_append_int32(&e, id)
				props := dbus.iter_open_array(&e, "{sv}")
				if id == 0 {
					entry := dbus.iter_open_dict_entry(&props)
					_ = dbus.iter_append_string(&entry, "children-display")
					v := dbus.iter_open_variant(&entry, "s")
					_ = dbus.iter_append_string(&v, "submenu")
					dbus.iter_close(&entry, &v)
					dbus.iter_close(&props, &entry)
				} else if item := tray_menu_item_find(st, id); item != nil {
					if len(names) == 0 {
						for name in default_names { tray_item_prop_dict_entry(&props, item, name) }
					} else {
						for name in names { tray_item_prop_dict_entry(&props, item, name) }
					}
				}
				dbus.iter_close(&e, &props)
				dbus.iter_close(&arr, &e)
			}
			dbus.iter_close(&rit, &arr)
			_, _ = dbus.send(conn, reply)
			dbus.message_unref(reply)
			return .Handled
		case "AboutToShowGroup":
			reply := dbus.message_new_method_return(msg)
			if reply.raw == nil { return .Handled }
			rit := dbus.iter_init_append(reply)
			arr := dbus.iter_open_array(&rit, "i")
			dbus.iter_close(&rit, &arr)
			_, _ = dbus.send(conn, reply)
			dbus.message_unref(reply)
			return .Handled
		}
	}
	dbus.reply_error(conn, msg, "org.freedesktop.DBus.Error.UnknownMethod", "unknown method")
	return .Handled
}

// --- registration / lifecycle ----------------------------------------------

@(private = "file")
tray_register_now :: proc(st: ^Tray_State) -> Tray_Status {
	if st == nil || st.disp == nil { return .Unavailable }
	conn := st.disp.session_bus
	if conn == nil { return .Unavailable }
	svc := dbus.unique_name(conn)
	if svc == "" { return .Unavailable }
	msg := dbus.message_new_method_call("org.kde.StatusNotifierWatcher", "/StatusNotifierWatcher", "org.kde.StatusNotifierWatcher", "RegisterStatusNotifierItem")
	if msg.raw == nil { return .Unavailable }
	it := dbus.iter_init_append(msg)
	_ = dbus.iter_append_string(&it, svc)
	reply, err := dbus.call(conn, msg, 750)
	dbus.message_unref(msg)
	if err != .None { return .Pending }
	dbus.message_unref(reply)
	return .Active
}

@(private = "file")
tray_filter :: proc(msg: dbus.Message, user: rawptr) -> dbus.Filter_Result {
	st := cast(^Tray_State)user
	if st == nil || !dbus.message_is_signal(msg, "org.freedesktop.DBus", "NameOwnerChanged") {
		return .Not_Yet_Handled
	}
	it, ok := dbus.iter_init(msg)
	if !ok || dbus.iter_arg_type(&it) != .String { return .Handled }
	name := dbus.iter_get_string(&it)
	if !dbus.iter_next(&it) || !dbus.iter_next(&it) { return .Handled }
	new_owner := dbus.iter_get_string(&it)
	if name == "org.kde.StatusNotifierWatcher" {
		if new_owner == "" {
			st.status = .Pending
		} else if st.status != .Active {
			st.need_register = true
		}
	}
	return .Handled
}

@(private)
tray_tick :: proc(disp: ^Display) {
	if disp == nil || disp.tray_state == nil { return }
	st := disp.tray_state
	if !st.need_register || st.status == .Active { return }
	st.need_register = false
	if disp.session_bus == nil { return }
	st.status = tray_register_now(st)
	if st.status == .Active { display_wake(disp) }
}

@(private = "file")
tray_notify_changed :: proc(conn: ^dbus.Connection, st: ^Tray_State) {
	if conn == nil { return }
	sig := dbus.message_new_signal("/StatusNotifierItem", "org.kde.StatusNotifierItem", "NewTitle")
	if sig.raw != nil { _, _ = dbus.send(conn, sig); dbus.message_unref(sig) }
	sig_icon := dbus.message_new_signal("/StatusNotifierItem", "org.kde.StatusNotifierItem", "NewIcon")
	if sig_icon.raw != nil { _, _ = dbus.send(conn, sig_icon); dbus.message_unref(sig_icon) }
	sig_tip := dbus.message_new_signal("/StatusNotifierItem", "org.kde.StatusNotifierItem", "NewToolTip")
	if sig_tip.raw != nil { _, _ = dbus.send(conn, sig_tip); dbus.message_unref(sig_tip) }
	sig_st := dbus.message_new_signal("/StatusNotifierItem", "org.kde.StatusNotifierItem", "NewStatus")
	if sig_st.raw != nil {
		it := dbus.iter_init_append(sig_st)
		_ = dbus.iter_append_string(&it, tray_visibility_string(st.visibility))
		_, _ = dbus.send(conn, sig_st)
		dbus.message_unref(sig_st)
	}
	sig2 := dbus.message_new_signal("/MenuBar", "com.canonical.dbusmenu", "LayoutUpdated")
	if sig2.raw != nil {
		it := dbus.iter_init_append(sig2)
		_ = dbus.iter_append_uint32(&it, st.menu_revision)
		_ = dbus.iter_append_int32(&it, 0)
		_, _ = dbus.send(conn, sig2)
		dbus.message_unref(sig2)
	}
}

// tray_set replaces the whole tray wish and registers the StatusNotifierItem
// object paths. Returns Invalid when `wish` fails `tray_wish_validate`,
// Active when registered, Pending when the session bus exists but the
// watcher is not yet available (the wish is remembered and registered on
// NameOwnerChanged), and Unavailable without D-Bus.
tray_set :: proc(disp: ^Display, wish: Tray_Wish) -> Tray_Status {
	if disp == nil { return .Unavailable }
	if !tray_wish_validate(wish) { return .Invalid }
	st := disp.tray_state
	if st == nil {
		st = new(Tray_State, disp_allocator(disp))
		st.disp = disp
		disp.tray_state = st
	}
	prev_status := st.status
	tray_store_wish(st, wish)
	conn, err := session_connection(disp)
	if err != .None {
		st.status = .Unavailable
		return .Unavailable
	}
	if !st.registered {
		_ = dbus.register_object_path(conn, "/StatusNotifierItem", tray_sni_object, st)
		_ = dbus.register_object_path(conn, "/MenuBar", tray_menu_object, st)
		st.registered = true
	}
	if !st.match_added {
		_ = dbus.add_match(conn, "type='signal',sender='org.freedesktop.DBus',interface='org.freedesktop.DBus',member='NameOwnerChanged',arg0='org.kde.StatusNotifierWatcher'")
		_ = dbus.add_filter(conn, tray_filter, st)
		st.match_added = true
	}
	st.status = tray_register_now(st)
	if st.status == .Active && prev_status == .Active {
		tray_notify_changed(conn, st)
	}
	return st.status
}

// tray_clear hides and clears the tray item (emits SNI NewStatus("Passive")
// and releases the stored wish). A subsequent `tray_set` re-activates it.
tray_clear :: proc(disp: ^Display) {
	if disp == nil || disp.tray_state == nil { return }
	st := disp.tray_state
	st.visibility = .Passive
	st.need_register = false
	if disp.session_bus != nil && st.registered {
		tray_notify_changed(disp.session_bus, st)
	}
	tray_free_wish(st, disp_allocator(disp))
	st.status = .Unavailable
}

// tray_status reports the current tray registration state.
tray_status :: proc(disp: ^Display) -> Tray_Status {
	if disp == nil || disp.tray_state == nil { return .Unavailable }
	return disp.tray_state.status
}

@(private)
tray_disconnect :: proc(disp: ^Display) {
	if disp == nil || disp.tray_state == nil { return }
	st := disp.tray_state
	alloc := disp_allocator(disp)
	tray_free_wish(st, alloc)
	free(st, alloc)
	disp.tray_state = nil
}
