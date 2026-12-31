#+build linux:default
package capabilities

// Linux desktop `Host_Hooks` backed by `org.freedesktop.Notifications` over
// session D-Bus (`chiib:platform/dbus`), with graceful fallback to
// `notify-send` when D-Bus is unavailable (e.g. headless CI).

import "core:os"
import "core:strings"
import "core:sync"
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

// default_hooks returns Linux desktop `Host_Hooks` (session D-Bus
// `org.freedesktop.Notifications` with `notify-send` fallback).
default_hooks :: proc() -> Host_Hooks {
	return Host_Hooks{
		notification_show   = linux_notification_show,
		notification_cancel = linux_notification_cancel,
	}
}
