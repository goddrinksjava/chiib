package capabilities

import "core:mem"
import "core:strings"
import plug "chiib:plugin"

// Permission enumerates standard runtime permissions across Android and desktop.
Permission :: enum u8 {
	Internet,
	Camera,
	Microphone,
	Notifications,
	Location_Fine,
	Location_Coarse,
	Bluetooth_Connect,
	Bluetooth_Scan,
	Read_Media_Images,
	Read_Media_Video,
	Read_Media_Audio,
	Biometric,
}

// Permission_Status reports the OS grant state of a `Permission`.
Permission_Status :: enum u8 {
	Granted,
	Denied,
	Permanently_Denied,
	Restricted,
	Unsupported,
}

// android_permission_string returns the canonical `android.permission.*` name.
android_permission_string :: proc(p: Permission) -> string {
	switch p {
	case .Internet:          return "android.permission.INTERNET"
	case .Camera:            return "android.permission.CAMERA"
	case .Microphone:        return "android.permission.RECORD_AUDIO"
	case .Notifications:     return "android.permission.POST_NOTIFICATIONS"
	case .Location_Fine:     return "android.permission.ACCESS_FINE_LOCATION"
	case .Location_Coarse:   return "android.permission.ACCESS_COARSE_LOCATION"
	case .Bluetooth_Connect: return "android.permission.BLUETOOTH_CONNECT"
	case .Bluetooth_Scan:    return "android.permission.BLUETOOTH_SCAN"
	case .Read_Media_Images: return "android.permission.READ_MEDIA_IMAGES"
	case .Read_Media_Video:  return "android.permission.READ_MEDIA_VIDEO"
	case .Read_Media_Audio:  return "android.permission.READ_MEDIA_AUDIO"
	case .Biometric:         return "android.permission.USE_BIOMETRIC"
	}
	return ""
}

// parse_permission parses either a short name (`"camera"`, `"notifications"`)
// or full Android constant (`"android.permission.CAMERA"`).
parse_permission :: proc(name: string) -> (Permission, bool) {
	lo := strings.to_lower(strings.trim_space(name), context.temp_allocator)
	lo = strings.trim_prefix(lo, "android.permission.")
	switch lo {
	case "internet":                       return .Internet, true
	case "camera":                         return .Camera, true
	case "microphone", "record_audio":     return .Microphone, true
	case "notifications", "post_notifications": return .Notifications, true
	case "location", "location_fine", "access_fine_location": return .Location_Fine, true
	case "location_coarse", "access_coarse_location": return .Location_Coarse, true
	case "bluetooth_connect":              return .Bluetooth_Connect, true
	case "bluetooth_scan":                 return .Bluetooth_Scan, true
	case "read_media_images", "photos":    return .Read_Media_Images, true
	case "read_media_video", "videos":     return .Read_Media_Video, true
	case "read_media_audio", "audio":      return .Read_Media_Audio, true
	case "biometric", "use_biometric":     return .Biometric, true
	}
	return .Internet, false
}

// permission_status_name returns the canonical lowercase status string.
permission_status_name :: proc(s: Permission_Status) -> string {
	switch s {
	case .Granted:            return "granted"
	case .Denied:             return "denied"
	case .Permanently_Denied: return "permanently_denied"
	case .Restricted:         return "restricted"
	case .Unsupported:        return "unsupported"
	}
	return "denied"
}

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

@(private)
register_permissions :: proc(reg: ^plug.Registry, h: ^Host) {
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
}
