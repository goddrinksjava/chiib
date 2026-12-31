#+build linux:default
package capabilities

// Linux desktop `Host_Hooks` backed by `org.freedesktop.Notifications` over
// session D-Bus (`chiib:platform/dbus`), with graceful fallback to
// `notify-send` when D-Bus is unavailable (e.g. headless CI).

import "core:os"
import "core:strings"
import "core:sync"
import "core:sys/linux"
import "core:thread"
import dbus "chiib:platform/dbus"
import plug "chiib:plugin"

@(private = "file")
g_notif_mu: sync.Mutex

@(private = "file")
g_notif_ids: map[string]u32

@(private = "file")
dbus_urgency :: proc(imp: Notification_Importance) -> u8 {
	switch imp {
	case .Min, .Low: return 0 // Low
	case .Default:   return 1 // Normal
	case .High:      return 2 // Critical
	}
	return 1
}

@(private = "file")
linux_notification_show :: proc(user: rawptr, spec: Notification_Spec) -> plug.Error {
	_ = user
	conn, cerr := dbus.connect_session(context.temp_allocator)
	if cerr == .None && conn != nil {
		defer dbus.close(conn)

		replaces_id: u32 = 0
		if len(spec.id) > 0 {
			sync.mutex_lock(&g_notif_mu)
			replaces_id = g_notif_ids[spec.id]
			sync.mutex_unlock(&g_notif_mu)
		}

		msg := dbus.message_new_method_call(
			"org.freedesktop.Notifications",
			"/org/freedesktop/Notifications",
			"org.freedesktop.Notifications",
			"Notify",
		)
		if msg.raw != nil {
			defer dbus.message_unref(msg)
			it := dbus.iter_init_append(msg)
			app_name := len(spec.channel_name) > 0 ? spec.channel_name : "chiib"
			dbus.iter_append_string(&it, app_name)
			dbus.iter_append_uint32(&it, replaces_id)
			dbus.iter_append_string(&it, "") // app_icon
			dbus.iter_append_string(&it, spec.title)
			dbus.iter_append_string(&it, spec.body)

			// actions: as (empty)
			acts := dbus.iter_open_array(&it, "s")
			dbus.iter_close(&it, &acts)

			// hints: a{sv}
			hints := dbus.iter_open_array(&it, "{sv}")
			{
				e := dbus.iter_open_dict_entry(&hints)
				dbus.iter_append_string(&e, "urgency")
				v := dbus.iter_open_variant(&e, "y")
				dbus.iter_append_byte(&v, dbus_urgency(spec.importance))
				dbus.iter_close(&e, &v)
				dbus.iter_close(&hints, &e)
			}
			if len(spec.channel_id) > 0 {
				e := dbus.iter_open_dict_entry(&hints)
				dbus.iter_append_string(&e, "category")
				v := dbus.iter_open_variant(&e, "s")
				dbus.iter_append_string(&v, spec.channel_id)
				dbus.iter_close(&e, &v)
				dbus.iter_close(&hints, &e)
			}
			dbus.iter_close(&it, &hints)

			dbus.iter_append_int32(&it, -1) // expire_timeout: server default

			reply, rerr := dbus.call(conn, msg, 3000)
			if rerr == .None && reply.raw != nil {
				defer dbus.message_unref(reply)
				if rit, ok := dbus.iter_init(reply); ok {
					nid := dbus.iter_get_uint32(&rit)
					if nid != 0 && len(spec.id) > 0 {
						sync.mutex_lock(&g_notif_mu)
						if g_notif_ids == nil {
							g_notif_ids = make(map[string]u32, 8)
						}
						if spec.id in g_notif_ids {
							g_notif_ids[spec.id] = nid
						} else {
							g_notif_ids[strings.clone(spec.id)] = nid
						}
						sync.mutex_unlock(&g_notif_mu)
					}
				}
				return {}
			}
		}
	}

	// Fallback when session D-Bus notification daemon is unavailable.
	if _, err := os.process_start(os.Process_Desc{command = {"notify-send", spec.title, spec.body}}); err == nil {
		return {}
	}
	return plug.Error{kind = .Unsupported_Platform, message = "notifications unavailable on this host"}
}

@(private = "file")
linux_notification_cancel :: proc(user: rawptr, id: string) -> plug.Error {
	_ = user
	if len(id) == 0 { return {} }
	nid: u32 = 0
	found := false
	sync.mutex_lock(&g_notif_mu)
	if v, ok := g_notif_ids[id]; ok {
		nid = v
		found = true
		k, _ := delete_key(&g_notif_ids, id)
		delete(k)
	}
	sync.mutex_unlock(&g_notif_mu)
	if !found || nid == 0 { return {} }

	conn, cerr := dbus.connect_session(context.temp_allocator)
	if cerr != .None || conn == nil { return {} }
	defer dbus.close(conn)

	msg := dbus.message_new_method_call(
		"org.freedesktop.Notifications",
		"/org/freedesktop/Notifications",
		"org.freedesktop.Notifications",
		"CloseNotification",
	)
	if msg.raw == nil { return {} }
	defer dbus.message_unref(msg)
	it := dbus.iter_init_append(msg)
	dbus.iter_append_uint32(&it, nid)
	reply, _ := dbus.call(conn, msg, 2000)
	if reply.raw != nil { dbus.message_unref(reply) }
	return {}
}

@(private = "file")
nm_get_prop_u32 :: proc(conn: ^dbus.Connection, prop: string) -> (u32, bool) {
	msg := dbus.message_new_method_call(
		"org.freedesktop.NetworkManager",
		"/org/freedesktop/NetworkManager",
		"org.freedesktop.DBus.Properties",
		"Get",
	)
	if msg.raw == nil { return 0, false }
	defer dbus.message_unref(msg)
	it := dbus.iter_init_append(msg)
	dbus.iter_append_string(&it, "org.freedesktop.NetworkManager")
	dbus.iter_append_string(&it, prop)
	reply, rerr := dbus.call(conn, msg, 1000)
	if rerr != .None || reply.raw == nil { return 0, false }
	defer dbus.message_unref(reply)
	rit, ok := dbus.iter_init(reply)
	if !ok || dbus.iter_arg_type(&rit) != .Variant { return 0, false }
	sub := dbus.iter_recurse(&rit)
	if dbus.iter_arg_type(&sub) != .Uint32 { return 0, false }
	return dbus.iter_get_uint32(&sub), true
}

@(private = "file")
nm_get_prop_str :: proc(conn: ^dbus.Connection, prop: string, al := context.temp_allocator) -> (string, bool) {
	msg := dbus.message_new_method_call(
		"org.freedesktop.NetworkManager",
		"/org/freedesktop/NetworkManager",
		"org.freedesktop.DBus.Properties",
		"Get",
	)
	if msg.raw == nil { return "", false }
	defer dbus.message_unref(msg)
	it := dbus.iter_init_append(msg)
	dbus.iter_append_string(&it, "org.freedesktop.NetworkManager")
	dbus.iter_append_string(&it, prop)
	reply, rerr := dbus.call(conn, msg, 1000)
	if rerr != .None || reply.raw == nil { return "", false }
	defer dbus.message_unref(reply)
	rit, ok := dbus.iter_init(reply)
	if !ok || dbus.iter_arg_type(&rit) != .Variant { return "", false }
	sub := dbus.iter_recurse(&rit)
	if dbus.iter_arg_type(&sub) != .String { return "", false }
	return strings.clone(dbus.iter_get_string(&sub), al), true
}

@(private = "file")
nm_query_conn :: proc(conn: ^dbus.Connection) -> (Connectivity_State, bool) {
	conn_val, ok := nm_get_prop_u32(conn, "Connectivity")
	if !ok { return {}, false }
	// NM_CONNECTIVITY: 0=UNKNOWN, 1=NONE, 2=PORTAL, 3=LIMITED, 4=FULL
	st := Connectivity_State{
		validated = conn_val == 4,
	}
	if metered, mok := nm_get_prop_u32(conn, "Metered"); mok {
		// NM_METERED: 1=YES, 3=GUESS_YES
		st.metered = metered == 1 || metered == 3
	}
	if conn_val == 1 {
		st.network = .None
		return st, true
	}
	if ptype, pok := nm_get_prop_str(conn, "PrimaryConnectionType", context.temp_allocator); pok {
		switch ptype {
		case "":
			st.network = conn_val <= 1 ? .None : .Unknown
		case "802-11-wireless", "wifi":
			st.network = .Wifi
		case "802-3-ethernet", "ethernet", "bridge", "bond", "vlan", "tun", "wireguard":
			st.network = .Ethernet
		case "gsm", "cdma", "modem", "wimax":
			st.network = .Cellular
		case:
			st.network = .Unknown
		}
	}
	return st, true
}

@(private = "file")
linux_connectivity_query :: proc(user: rawptr) -> Connectivity_State {
	_ = user
	conn, err := dbus.connect_system(context.temp_allocator)
	if err != .None || conn == nil { return {} }
	defer dbus.close(conn)
	if st, ok := nm_query_conn(conn); ok {
		return st
	}
	return {}
}

@(private = "file")
Linux_Conn_Watcher :: struct {
	host:    ^Host,
	wake_fd: linux.Fd,
	stop:    bool,
	dirty:   bool,
	th:      ^thread.Thread,
}

@(private = "file")
g_conn_mu: sync.Mutex
@(private = "file")
g_conn_watcher: ^Linux_Conn_Watcher

@(private = "file")
nm_signal_filter :: proc(msg: dbus.Message, user: rawptr) -> dbus.Filter_Result {
	w := cast(^Linux_Conn_Watcher)user
	if w == nil { return .Not_Yet_Handled }
	if dbus.message_is_signal(msg, "org.freedesktop.NetworkManager", "StateChanged") ||
	   dbus.message_is_signal(msg, "org.freedesktop.DBus.Properties", "PropertiesChanged") {
		w.dirty = true
	}
	return .Not_Yet_Handled
}

@(private = "file")
linux_conn_thread :: proc(t: ^thread.Thread) {
	w := cast(^Linux_Conn_Watcher)t.data
	if w == nil { return }
	conn, err := dbus.connect_system()
	if err != .None || conn == nil { return }
	defer dbus.close(conn)

	_ = dbus.add_match(conn, "type='signal',interface='org.freedesktop.NetworkManager',path='/org/freedesktop/NetworkManager',member='StateChanged'")
	_ = dbus.add_match(conn, "type='signal',interface='org.freedesktop.DBus.Properties',path='/org/freedesktop/NetworkManager',member='PropertiesChanged'")
	_ = dbus.add_filter(conn, nm_signal_filter, w)

	if st, ok := nm_query_conn(conn); ok {
		connectivity_push(w.host, st)
	}

	dbus_fd := dbus.connection_fd(conn)
	if dbus_fd < 0 { return }

	for !sync.atomic_load_explicit(&w.stop, .Acquire) {
		fds := [2]linux.Poll_Fd{
			{fd = linux.Fd(dbus_fd), events = {.IN}},
			{fd = w.wake_fd,         events = {.IN}},
		}
		_, perr := linux.poll(fds[:], -1)
		if perr != .NONE {
			if perr == .EINTR { continue }
			break
		}
		if sync.atomic_load_explicit(&w.stop, .Acquire) { break }
		if .IN in fds[0].revents {
			_ = dbus.pump(conn, 16)
			if w.dirty {
				w.dirty = false
				if st, ok := nm_query_conn(conn); ok {
					connectivity_push(w.host, st)
				}
			}
		}
		free_all(context.temp_allocator)
	}
}

@(private = "file")
linux_connectivity_watch_start :: proc(user: rawptr, h: ^Host) {
	_ = user
	if h == nil { return }
	sync.mutex_lock(&g_conn_mu)
	if g_conn_watcher != nil {
		sync.mutex_unlock(&g_conn_mu)
		return
	}
	wfd, ferr := linux.eventfd(0, {.NONBLOCK, .CLOEXEC})
	if ferr != .NONE {
		sync.mutex_unlock(&g_conn_mu)
		return
	}
	w := new(Linux_Conn_Watcher)
	w.host = h
	w.wake_fd = wfd
	th := thread.create(linux_conn_thread)
	if th == nil {
		_ = linux.close(wfd)
		free(w)
		sync.mutex_unlock(&g_conn_mu)
		return
	}
	th.data = w
	w.th = th
	g_conn_watcher = w
	sync.mutex_unlock(&g_conn_mu)
	thread.start(th)
}

@(private = "file")
linux_connectivity_watch_stop :: proc(user: rawptr, h: ^Host) {
	_, _ = user, h
	sync.mutex_lock(&g_conn_mu)
	w := g_conn_watcher
	g_conn_watcher = nil
	sync.mutex_unlock(&g_conn_mu)
	if w == nil { return }
	sync.atomic_store_explicit(&w.stop, true, .Release)
	v := u64(1)
	bytes := transmute([8]u8)v
	_, _ = linux.write(w.wake_fd, bytes[:])
	if w.th != nil {
		thread.join(w.th)
		thread.destroy(w.th)
	}
	_ = linux.close(w.wake_fd)
	free(w)
}

// default_hooks returns Linux desktop `Host_Hooks` (session D-Bus
// `org.freedesktop.Notifications` with `notify-send` fallback, plus lazy
// system D-Bus `org.freedesktop.NetworkManager` live connectivity).
default_hooks :: proc() -> Host_Hooks {
	return Host_Hooks{
		notification_show        = linux_notification_show,
		notification_cancel      = linux_notification_cancel,
		connectivity_query       = linux_connectivity_query,
		connectivity_watch_start = linux_connectivity_watch_start,
		connectivity_watch_stop  = linux_connectivity_watch_stop,
	}
}
