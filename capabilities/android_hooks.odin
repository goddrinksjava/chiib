#+build linux:android
package capabilities

// Android `Host_Hooks` backed by `org.chiib.ChiibBridge` via
// `platform/android/bridge_jni.odin`.

import "core:hash"
import "core:mem"
import "core:strings"
import and "chiib:platform/android"
import plug "chiib:plugin"

@(private = "file")
notif_id_to_i32 :: proc(id: string) -> i32 {
	if len(id) == 0 { return 1 }
	return i32(hash.fnv32a(transmute([]u8)id) & 0x7FFFFFFF)
}

// default_hooks returns platform-wired `Host_Hooks` backed by
// `org.chiib.ChiibBridge` on Android (clipboard, open_url, share, intents,
// permissions, haptics, notifications, device_info, secure_storage).
default_hooks :: proc() -> Host_Hooks {
	return Host_Hooks{
		clipboard_get = proc(user: rawptr, al: mem.Allocator) -> (string, plug.Error) {
			_ = user
			text, ok := and.android_activity_get_clipboard(al)
			if !ok { return "", {kind = .Failed, message = "clipboard read failed"} }
			return text, {}
		},
		clipboard_set = proc(user: rawptr, text: string) -> plug.Error {
			_ = user
			and.android_activity_set_clipboard(text)
			return {}
		},
		open_url = proc(user: rawptr, url: string) -> plug.Error {
			_ = user
			if !and.bridge_open_url(url) {
				return {kind = .Failed, message = "failed to open url"}
			}
			return {}
		},
		open_app_settings = proc(user: rawptr) -> plug.Error {
			_ = user
			if !and.bridge_open_app_settings() {
				return {kind = .Failed, message = "failed to open app settings"}
			}
			return {}
		},
		share_text = proc(user: rawptr, text, title: string) -> plug.Error {
			_ = user
			if !and.bridge_share_text(text, title) {
				return {kind = .Failed, message = "share failed"}
			}
			return {}
		},
		start_activity = proc(user: rawptr, spec: Intent_Spec) -> plug.Error {
			_ = user
			if !and.bridge_start_activity(spec.action, spec.uri, spec.pkg, spec.component, spec.mime_type) {
				return {kind = .Failed, message = "startActivity failed"}
			}
			return {}
		},
		permission_check = proc(user: rawptr, p: Permission) -> Permission_Status {
			_ = user
			ap := android_permission_string(p)
			if len(ap) == 0 { return .Unsupported }
			switch and.bridge_check_permission(ap) {
			case 0: return .Granted
			case 2: return .Permanently_Denied
			case:   return .Denied
			}
		},
		permission_request = proc(user: rawptr, p: Permission) -> Permission_Status {
			_ = user
			ap := android_permission_string(p)
			if len(ap) == 0 { return .Unsupported }
			if and.bridge_check_permission(ap) == 0 { return .Granted }
			and.bridge_request_permission(ap, i32(p) + 100)
			return .Denied
		},
		haptics_impact = proc(user: rawptr, kind: Haptic_Kind) -> plug.Error {
			_ = user
			and.bridge_haptic_impact(i32(kind))
			return {}
		},
		haptics_vibrate = proc(user: rawptr, ms: i32) -> plug.Error {
			_ = user
			and.bridge_haptic_vibrate(ms)
			return {}
		},
		notification_show = proc(user: rawptr, spec: Notification_Spec) -> plug.Error {
			_ = user
			ok := and.bridge_show_notification(
				notif_id_to_i32(spec.id),
				spec.title, spec.body,
				spec.channel_id, spec.channel_name,
				i32(spec.importance),
				spec.deep_link, spec.group, spec.delay_ms,
			)
			if !ok { return {kind = .Failed, message = "showNotification failed"} }
			return {}
		},
		notification_cancel = proc(user: rawptr, id: string) -> plug.Error {
			_ = user
			and.bridge_cancel_notification(notif_id_to_i32(id))
			return {}
		},
		secure_get = proc(user: rawptr, ns, key: string, al: mem.Allocator) -> (string, bool, plug.Error) {
			_ = user
			val, found := and.bridge_secure_get(ns, key, al)
			return val, found, {}
		},
		secure_set = proc(user: rawptr, ns, key, val: string) -> plug.Error {
			_ = user
			if !and.bridge_secure_set(ns, key, val) {
				return {kind = .Failed, message = "secureSet failed"}
			}
			return {}
		},
		secure_delete = proc(user: rawptr, ns, key: string) -> plug.Error {
			_ = user
			if !and.bridge_secure_delete(ns, key) {
				return {kind = .Failed, message = "secureDelete failed"}
			}
			return {}
		},
		device_info = proc(user: rawptr, al: mem.Allocator) -> Device_Info {
			_ = user
			net := Network_Type.Unknown
			switch and.bridge_network_type() {
			case 1: net = .None
			case 2: net = .Wifi
			case 3: net = .Cellular
			case 4: net = .Ethernet
			}
			return Device_Info{
				platform    = strings.clone("android", al),
				os_version  = and.bridge_os_version(al),
				model       = and.bridge_device_model(al),
				arch        = strings.clone(ODIN_ARCH == .arm64 ? "arm64" : "x86_64", al),
				network     = net,
				battery_pct = and.bridge_battery_percent(),
				charging    = and.bridge_is_charging(),
			}
		},
	}
}
