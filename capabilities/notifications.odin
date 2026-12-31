package capabilities

import "core:mem"
import "core:os"
import plug "chiib:plugin"

// Notification_Importance maps to Android NotificationManager importance levels.
Notification_Importance :: enum u8 {
	Default,
	Min,
	Low,
	High,
}

// Notification_Spec describes a local system notification.
Notification_Spec :: struct {
	id:           string,
	title:        string,
	body:         string,
	channel_id:   string,
	channel_name: string,
	importance:   Notification_Importance,
	deep_link:    string, // optional URI delivered to the app when tapped
	group:        string, // optional notification group key
	delay_ms:     i64,
}

// notification_show displays a local notification after verifying the
// `Notifications` permission.
notification_show :: proc(h: ^Host, spec: Notification_Spec) -> plug.Error {
	if len(spec.title) == 0 && len(spec.body) == 0 {
		return plug.Error{kind = .Invalid_Args, message = "title or body required"}
	}
	st := permission_check(h, .Notifications)
	if st == .Denied || st == .Permanently_Denied || st == .Restricted {
		return plug.Error{kind = .Permission_Denied, message = "notifications permission denied"}
	}
	if h != nil && h.hooks.notification_show != nil {
		return h.hooks.notification_show(h.hooks.user, spec)
	}
	when ODIN_OS == .Linux && ODIN_PLATFORM_SUBTARGET != .Android {
		_, err := os.process_start(os.Process_Desc{command = {"notify-send", spec.title, spec.body}})
		if err == nil { return {} }
	}
	return plug.Error{kind = .Unsupported_Platform, message = "notifications unavailable on this host"}
}

// notification_cancel dismisses a previously posted notification.
notification_cancel :: proc(h: ^Host, id: string) -> plug.Error {
	if h != nil && h.hooks.notification_cancel != nil {
		return h.hooks.notification_cancel(h.hooks.user, id)
	}
	return {}
}

@(private)
register_notifications :: proc(reg: ^plug.Registry, h: ^Host) {
	plug.register_method(reg, "notifications", "show", proc(args: plug.Value, user: rawptr, al: mem.Allocator) -> (plug.Value, plug.Error) {
		spec := Notification_Spec{}
		spec.id, _ = arg_str(args, "id")
		spec.title, _ = arg_str(args, "title")
		spec.body, _ = arg_str(args, "body")
		spec.channel_id, _ = arg_str(args, "channel_id")
		spec.channel_name, _ = arg_str(args, "channel_name")
		if imp, ok := arg_str(args, "importance"); ok {
			switch imp {
			case "min":  spec.importance = .Min
			case "low":  spec.importance = .Low
			case "high": spec.importance = .High
			case:        spec.importance = .Default
			}
		}
		spec.deep_link, _ = arg_str(args, "deep_link")
		spec.group, _ = arg_str(args, "group")
		spec.delay_ms = arg_i64(args, "delay_ms")
		return true, notification_show(cast(^Host)user, spec)
	}, h)
	plug.register_method(reg, "notifications", "cancel", proc(args: plug.Value, user: rawptr, al: mem.Allocator) -> (plug.Value, plug.Error) {
		id, _ := plug.value_as_string(args)
		if len(id) == 0 { id, _ = arg_str(args, "id") }
		return true, notification_cancel(cast(^Host)user, id)
	}, h)
}
