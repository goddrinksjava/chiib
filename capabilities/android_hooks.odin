#+build linux:android
package capabilities

// Android `Host_Hooks` backed by `org.chiib.ChiibBridge` via
// `platform/android/bridge_jni.odin`.

import "core:hash"
import "core:mem"
import "core:strings"
import and "chiib:platform/android"
import plug "chiib:plugin"

@(init)
@(private = "file")
init_android_bg_dispatcher :: proc "contextless" () {
	and.android_set_bg_job_dispatcher(proc(id, payload: string, cancelled: ^bool) -> i32 {
		return i32(job_dispatch(id, payload, cancelled))
	})
}

@(private = "file")
android_net_from_i32 :: proc(v: i32) -> Network_Type {
	switch v {
	case 1: return .None
	case 2: return .Wifi
	case 3: return .Cellular
	case 4: return .Ethernet
	}
	return .Unknown
}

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
		pick_launch = proc(user: rawptr, h: ^Host, id: Pick_Request_Id, kind: Pick_Kind, opts: Pick_Options) -> plug.Error {
			_ = user
			and.android_set_file_pick_callback(proc(u: rawptr, req_id: u64, k: i32, cancelled: bool, uris: []string) {
				pick_complete(cast(^Host)u, Pick_Request_Id(req_id), Pick_Kind(k), cancelled, uris)
			}, h)
			if !and.bridge_launch_file_picker(u64(id), i32(kind), opts.multi, opts.mime_types, opts.suggested_name, opts.persist_permission) {
				return {kind = .Failed, message = "failed to launch Android file picker"}
			}
			return {}
		},
		uri_open_fd = proc(user: rawptr, uri: string, mode: Uri_Mode) -> (i32, plug.Error) {
			_ = user
			m := "r"
			switch mode {
			case .Read:       m = "r"
			case .Write:      m = "wt"
			case .Read_Write: m = "rw"
			case .Append:     m = "wa"
			}
			fd := and.bridge_open_content_fd(uri, m)
			if fd < 0 { return -1, {kind = .Failed, message = "openContentFd failed"} }
			return fd, {}
		},
		uri_stat = proc(user: rawptr, uri: string, al: mem.Allocator) -> (Uri_Stat, plug.Error) {
			_ = user
			st, ok := and.bridge_stat_uri(uri, al)
			if !ok { return {}, {kind = .Failed, message = "statUri failed"} }
			return Uri_Stat{
				display_name = st.display_name,
				mime_type    = st.mime_type,
				size         = st.size,
				is_dir       = st.is_dir,
			}, {}
		},
		uri_list_dir = proc(user: rawptr, tree_uri: string, al: mem.Allocator) -> ([]Uri_Entry, plug.Error) {
			_ = user
			entries, ok := and.bridge_list_tree(tree_uri, al)
			if !ok { return nil, {kind = .Failed, message = "listTree failed"} }
			out := make([]Uri_Entry, len(entries), al)
			for e, i in entries {
				out[i] = Uri_Entry{
					uri          = e.uri,
					display_name = e.display_name,
					mime_type    = e.mime_type,
					size         = e.size,
					is_dir       = e.is_dir,
				}
			}
			delete(entries, al)
			return out, {}
		},
		uri_create_file = proc(user: rawptr, tree_uri, name, mime_type: string, al: mem.Allocator) -> (string, plug.Error) {
			_ = user
			uri, ok := and.bridge_create_document(tree_uri, name, mime_type, al)
			if !ok { return "", {kind = .Failed, message = "createDocument failed"} }
			return uri, {}
		},
		uri_create_dir = proc(user: rawptr, tree_uri, name: string, al: mem.Allocator) -> (string, plug.Error) {
			_ = user
			uri, ok := and.bridge_create_document(tree_uri, name, "vnd.android.document/directory", al)
			if !ok { return "", {kind = .Failed, message = "createDocument(dir) failed"} }
			return uri, {}
		},
		uri_delete = proc(user: rawptr, uri: string) -> plug.Error {
			_ = user
			if !and.bridge_delete_document(uri) {
				return {kind = .Failed, message = "deleteDocument failed"}
			}
			return {}
		},
		uri_persist_permission = proc(user: rawptr, uri: string, mode: Uri_Mode) -> plug.Error {
			_ = user
			write := mode == .Write || mode == .Read_Write || mode == .Append
			if !and.bridge_persist_uri_permission(uri, write) {
				return {kind = .Failed, message = "persistUriPermission failed"}
			}
			return {}
		},
		connectivity_query = proc(user: rawptr) -> Connectivity_State {
			_ = user
			nt, metered, validated := and.bridge_query_connectivity()
			return Connectivity_State{
				network   = android_net_from_i32(nt),
				metered   = metered,
				validated = validated,
			}
		},
		connectivity_watch_start = proc(user: rawptr, h: ^Host) {
			_ = user
			and.android_set_connectivity_callback(proc(u: rawptr, nt: i32, metered: bool, validated: bool) {
				connectivity_push(cast(^Host)u, Connectivity_State{
					network   = android_net_from_i32(nt),
					metered   = metered,
					validated = validated,
				})
			}, h)
			_ = and.bridge_start_connectivity_watcher()
		},
		connectivity_watch_stop = proc(user: rawptr, h: ^Host) {
			_, _ = user, h
			and.bridge_stop_connectivity_watcher()
			and.android_set_connectivity_callback(nil, nil)
		},
		job_schedule = proc(user: rawptr, spec: Job_Spec) -> plug.Error {
			_ = user
			ok := and.bridge_schedule_job(
				job_id_to_i32(spec.id),
				spec.id,
				spec.payload,
				spec.periodic_ms,
				spec.initial_delay_ms,
				i32(spec.network),
				spec.charging,
				spec.battery_not_low,
				spec.expedited,
				spec.persisted,
				spec.policy == .Replace,
				i32(spec.backoff),
				spec.backoff_ms,
			)
			if !ok { return {kind = .Failed, message = "scheduleJob failed"} }
			return {}
		},
		job_cancel = proc(user: rawptr, id: string) -> plug.Error {
			_ = user
			if !and.bridge_cancel_job(job_id_to_i32(id)) {
				return {kind = .Failed, message = "cancelJob failed"}
			}
			return {}
		},
		job_cancel_all = proc(user: rawptr) -> plug.Error {
			_ = user
			if !and.bridge_cancel_all_jobs() {
				return {kind = .Failed, message = "cancelAllJobs failed"}
			}
			return {}
		},
		job_is_scheduled = proc(user: rawptr, id: string) -> (bool, plug.Error) {
			_ = user
			return and.bridge_is_job_scheduled(job_id_to_i32(id)), {}
		},
	}
}
