package plugins

import "core:fmt"
import "core:mem"
import "core:net"
import "core:os"
import "core:strings"
import plug "chiib:plugin"

// ---------------------------------------------------------------------------
// Tier 2: Runtime Permissions
// ---------------------------------------------------------------------------

// permission_check queries the OS grant status of `p`.
permission_check :: proc(h: ^Host, p: Permission) -> Permission_Status {
	if h != nil && h.hooks.permission_check != nil {
		return h.hooks.permission_check(h.hooks.user, p)
	}
	when ODIN_PLATFORM_SUBTARGET != .Android {
		switch p {
		case .Internet, .Notifications, .Read_Media_Images, .Read_Media_Video, .Read_Media_Audio:
			return .Granted
		case .Camera, .Microphone, .Location_Fine, .Location_Coarse,
		     .Bluetooth_Connect, .Bluetooth_Scan, .Biometric:
			return .Unsupported
		}
	}
	return .Denied
}

// permission_request prompts the user for runtime permission `p` on Android
// (or returns the current desktop status).
permission_request :: proc(h: ^Host, p: Permission) -> Permission_Status {
	if h != nil && h.hooks.permission_request != nil {
		return h.hooks.permission_request(h.hooks.user, p)
	}
	return permission_check(h, p)
}

// ---------------------------------------------------------------------------
// Tier 2: Haptics
// ---------------------------------------------------------------------------

// haptics_impact triggers tactile feedback. Safe no-op on desktop hosts.
haptics_impact :: proc(h: ^Host, kind: Haptic_Kind = .Light) -> plug.Error {
	if h != nil && h.hooks.haptics_impact != nil {
		return h.hooks.haptics_impact(h.hooks.user, kind)
	}
	return {}
}

// haptics_vibrate vibrates for `ms` milliseconds. Safe no-op on desktop hosts.
haptics_vibrate :: proc(h: ^Host, ms: i32) -> plug.Error {
	if ms <= 0 { return {} }
	if h != nil && h.hooks.haptics_vibrate != nil {
		return h.hooks.haptics_vibrate(h.hooks.user, ms)
	}
	return {}
}

// ---------------------------------------------------------------------------
// Tier 2: Local Notifications
// ---------------------------------------------------------------------------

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

// ---------------------------------------------------------------------------
// Tier 2: Biometrics
// ---------------------------------------------------------------------------

// biometrics_can_authenticate reports whether hardware biometric auth is ready.
biometrics_can_authenticate :: proc(h: ^Host) -> bool {
	if h != nil && h.hooks.biometrics_available != nil {
		return h.hooks.biometrics_available(h.hooks.user)
	}
	return false
}

// biometrics_authenticate prompts the user for biometric authentication.
biometrics_authenticate :: proc(h: ^Host, reason: string) -> (bool, plug.Error) {
	if h != nil && h.hooks.biometrics_authenticate != nil {
		return h.hooks.biometrics_authenticate(h.hooks.user, reason)
	}
	return false, plug.Error{kind = .Unsupported_Platform, message = "biometrics unavailable on this host"}
}

// ---------------------------------------------------------------------------
// Tier 2/3: Media, Camera, Location (permission-gated)
// ---------------------------------------------------------------------------

// media_play_audio plays an audio URI via the wired audio host hook.
media_play_audio :: proc(h: ^Host, uri: string) -> plug.Error {
	if len(uri) == 0 { return plug.Error{kind = .Invalid_Args, message = "uri required"} }
	if h != nil && h.hooks.media_play != nil {
		return h.hooks.media_play(h.hooks.user, uri)
	}
	return plug.Error{kind = .Unsupported_Platform, message = "media hook not attached"}
}

// media_stop_audio stops active audio playback.
media_stop_audio :: proc(h: ^Host) -> plug.Error {
	if h != nil && h.hooks.media_stop != nil {
		return h.hooks.media_stop(h.hooks.user)
	}
	return {}
}

// camera_pick_photo picks or captures a photo (checking `.Camera` permission on capture).
camera_pick_photo :: proc(h: ^Host, capture := false, allocator := context.allocator) -> (string, plug.Error) {
	if capture {
		st := permission_check(h, .Camera)
		if st == .Denied || st == .Permanently_Denied || st == .Restricted {
			return "", plug.Error{kind = .Permission_Denied, message = "camera permission denied"}
		}
	}
	if h != nil && h.hooks.camera_pick != nil {
		return h.hooks.camera_pick(h.hooks.user, capture, allocator)
	}
	return "", plug.Error{kind = .Unsupported_Platform, message = "camera unavailable on this host"}
}

// location_get_current reads a single geographic fix after checking `.Location_Fine`.
location_get_current :: proc(h: ^Host) -> (Location_Fix, plug.Error) {
	st := permission_check(h, .Location_Fine)
	if st == .Denied || st == .Permanently_Denied || st == .Restricted {
		return {}, plug.Error{kind = .Permission_Denied, message = "location permission denied"}
	}
	if h != nil && h.hooks.location_get != nil {
		return h.hooks.location_get(h.hooks.user)
	}
	return {}, plug.Error{kind = .Unsupported_Platform, message = "location unavailable on this host"}
}

// ---------------------------------------------------------------------------
// Tier 3: LAN TCP/UDP Probe (smart home / Android TV / SSDP / mDNS)
// ---------------------------------------------------------------------------

// lan_tcp_probe checks whether a local LAN `host:port` accepts a TCP connection.
lan_tcp_probe :: proc(host: string, port: int) -> (bool, plug.Error) {
	if len(host) == 0 || port <= 0 || port > 65535 {
		return false, plug.Error{kind = .Invalid_Args, message = "valid host and port required"}
	}
	hp := fmt.tprintf("%s:%d", host, port)
	sock, err := net.dial_tcp_from_hostname_and_port_string(hp)
	if err != nil { return false, {} }
	net.close(sock)
	return true, {}
}

// ---------------------------------------------------------------------------
// Plugin Registry Wiring (Tier 2 & Tier 3)
// ---------------------------------------------------------------------------

@(private)
register_tier2_3 :: proc(reg: ^plug.Registry, h: ^Host) {
	// permissions
	plug.register_method(reg, "permissions", "check", proc(args: plug.Value, user: rawptr, al: mem.Allocator) -> (plug.Value, plug.Error) {
		name, ok := plug.value_as_string(args)
		if !ok { name, ok = arg_str(args, "permission") }
		p, pok := parse_permission(name)
		if !ok || !pok { return nil, plug.Error{kind = .Invalid_Args, message = "unknown permission"} }
		st := permission_check(cast(^Host)user, p)
		return strings.clone(permission_status_name(st), al), {}
	}, h)
	plug.register_method(reg, "permissions", "request", proc(args: plug.Value, user: rawptr, al: mem.Allocator) -> (plug.Value, plug.Error) {
		name, ok := plug.value_as_string(args)
		if !ok { name, ok = arg_str(args, "permission") }
		p, pok := parse_permission(name)
		if !ok || !pok { return nil, plug.Error{kind = .Invalid_Args, message = "unknown permission"} }
		st := permission_request(cast(^Host)user, p)
		return strings.clone(permission_status_name(st), al), {}
	}, h)
	plug.register_method(reg, "permissions", "android_name", proc(args: plug.Value, user: rawptr, al: mem.Allocator) -> (plug.Value, plug.Error) {
		name, ok := plug.value_as_string(args)
		if !ok { name, ok = arg_str(args, "permission") }
		p, pok := parse_permission(name)
		if !ok || !pok { return nil, plug.Error{kind = .Invalid_Args, message = "unknown permission"} }
		return strings.clone(android_permission_string(p), al), {}
	}, h)

	// haptics
	plug.register_method(reg, "haptics", "impact", proc(args: plug.Value, user: rawptr, al: mem.Allocator) -> (plug.Value, plug.Error) {
		s, _ := plug.value_as_string(args)
		if len(s) == 0 { s, _ = arg_str(args, "kind") }
		return true, haptics_impact(cast(^Host)user, parse_haptic_kind(s))
	}, h)
	plug.register_method(reg, "haptics", "vibrate", proc(args: plug.Value, user: rawptr, al: mem.Allocator) -> (plug.Value, plug.Error) {
		ms, ok := plug.value_as_i64(args)
		if !ok { ms = arg_i64(args, "ms", 20) }
		return true, haptics_vibrate(cast(^Host)user, i32(ms))
	}, h)

	// notifications
	plug.register_method(reg, "notifications", "show", proc(args: plug.Value, user: rawptr, al: mem.Allocator) -> (plug.Value, plug.Error) {
		spec := Notification_Spec{}
		spec.id, _ = arg_str(args, "id")
		spec.title, _ = arg_str(args, "title")
		spec.body, _ = arg_str(args, "body")
		spec.channel_id, _ = arg_str(args, "channel_id")
		spec.delay_ms = arg_i64(args, "delay_ms")
		return true, notification_show(cast(^Host)user, spec)
	}, h)
	plug.register_method(reg, "notifications", "cancel", proc(args: plug.Value, user: rawptr, al: mem.Allocator) -> (plug.Value, plug.Error) {
		id, _ := plug.value_as_string(args)
		if len(id) == 0 { id, _ = arg_str(args, "id") }
		return true, notification_cancel(cast(^Host)user, id)
	}, h)

	// biometrics
	plug.register_method(reg, "biometrics", "can_authenticate", proc(args: plug.Value, user: rawptr, al: mem.Allocator) -> (plug.Value, plug.Error) {
		return biometrics_can_authenticate(cast(^Host)user), {}
	}, h)
	plug.register_method(reg, "biometrics", "authenticate", proc(args: plug.Value, user: rawptr, al: mem.Allocator) -> (plug.Value, plug.Error) {
		reason, _ := plug.value_as_string(args)
		if len(reason) == 0 { reason, _ = arg_str(args, "reason") }
		ok, err := biometrics_authenticate(cast(^Host)user, reason)
		if err.kind != .None { return nil, err }
		return ok, {}
	}, h)

	// media, camera, location
	plug.register_method(reg, "media", "play_audio", proc(args: plug.Value, user: rawptr, al: mem.Allocator) -> (plug.Value, plug.Error) {
		u, ok := plug.value_as_string(args)
		if !ok { u, ok = arg_str(args, "uri") }
		if !ok { return nil, plug.Error{kind = .Invalid_Args, message = "uri required"} }
		return true, media_play_audio(cast(^Host)user, u)
	}, h)
	plug.register_method(reg, "media", "stop_audio", proc(args: plug.Value, user: rawptr, al: mem.Allocator) -> (plug.Value, plug.Error) {
		return true, media_stop_audio(cast(^Host)user)
	}, h)
	plug.register_method(reg, "camera", "pick_photo", proc(args: plug.Value, user: rawptr, al: mem.Allocator) -> (plug.Value, plug.Error) {
		p, err := camera_pick_photo(cast(^Host)user, arg_bool(args, "capture", false), al)
		if err.kind != .None { return nil, err }
		return p, {}
	}, h)
	plug.register_method(reg, "location", "get_current", proc(args: plug.Value, user: rawptr, al: mem.Allocator) -> (plug.Value, plug.Error) {
		fix, err := location_get_current(cast(^Host)user)
		if err.kind != .None { return nil, err }
		obj := make(map[string]plug.Value, 4, al)
		obj[strings.clone("latitude", al)]   = fix.latitude
		obj[strings.clone("longitude", al)]  = fix.longitude
		obj[strings.clone("accuracy_m", al)] = f64(fix.accuracy_m)
		obj[strings.clone("altitude_m", al)] = fix.altitude_m
		return obj, {}
	}, h)

	// lan (Tier 3)
	plug.register_method(reg, "lan", "tcp_probe", proc(args: plug.Value, user: rawptr, al: mem.Allocator) -> (plug.Value, plug.Error) {
		host_s, ok := arg_str(args, "host")
		port := int(arg_i64(args, "port"))
		if !ok || port <= 0 { return nil, plug.Error{kind = .Invalid_Args, message = "host and port required"} }
		reachable, err := lan_tcp_probe(host_s, port)
		if err.kind != .None { return nil, err }
		return reachable, {}
	}, h)
}
