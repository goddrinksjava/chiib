package plugins

import "core:strings"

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

// Haptic_Kind selects a tactile feedback pattern.
Haptic_Kind :: enum u8 {
	Light,
	Medium,
	Heavy,
	Selection,
	Success,
	Warning,
	Error,
}

// parse_haptic_kind parses a lowercase haptic kind string.
parse_haptic_kind :: proc(s: string) -> Haptic_Kind {
	switch strings.to_lower(s, context.temp_allocator) {
	case "medium":    return .Medium
	case "heavy":     return .Heavy
	case "selection": return .Selection
	case "success":   return .Success
	case "warning":   return .Warning
	case "error":     return .Error
	}
	return .Light
}

// Network_Type summarizes current device network connectivity.
Network_Type :: enum u8 {
	Unknown,
	None,
	Wifi,
	Cellular,
	Ethernet,
}

// network_type_name returns the canonical lowercase connectivity name.
network_type_name :: proc(n: Network_Type) -> string {
	switch n {
	case .Unknown:  return "unknown"
	case .None:     return "none"
	case .Wifi:     return "wifi"
	case .Cellular: return "cellular"
	case .Ethernet: return "ethernet"
	}
	return "unknown"
}

// Device_Info describes host OS, hardware, battery, and connectivity.
Device_Info :: struct {
	platform:    string,
	os_version:  string,
	model:       string,
	app_version: string,
	arch:        string,
	network:     Network_Type,
	battery_pct: i32, // -1 if unavailable
	charging:    bool,
	dark_mode:   bool,
}

// device_info_destroy frees heap strings owned by `d`.
device_info_destroy :: proc(d: ^Device_Info, allocator := context.allocator) {
	if d == nil { return }
	delete(d.platform, allocator)
	delete(d.os_version, allocator)
	delete(d.model, allocator)
	delete(d.app_version, allocator)
	delete(d.arch, allocator)
	d^ = {}
}

// Intent_Spec describes an Android Activity intent (`ACTION_VIEW`, etc.).
Intent_Spec :: struct {
	action:    string,
	uri:       string,
	pkg:       string,
	component: string,
	mime_type: string,
}

// Notification_Spec describes a local system notification.
Notification_Spec :: struct {
	id:         string,
	title:      string,
	body:       string,
	channel_id: string,
	delay_ms:   i64,
}

// File_Pick_Result holds paths returned by `pick_files`.
File_Pick_Result :: struct {
	cancelled: bool,
	paths:     []string,
}

// file_pick_result_destroy frees owned path strings and slice.
file_pick_result_destroy :: proc(r: ^File_Pick_Result, allocator := context.allocator) {
	if r == nil { return }
	for p in r.paths { delete(p, allocator) }
	delete(r.paths, allocator)
	r^ = {}
}

// Location_Fix holds a single geographic coordinate reading.
Location_Fix :: struct {
	latitude:   f64,
	longitude:  f64,
	accuracy_m: f32,
	altitude_m: f64,
}

// Ws_Handle identifies an active WebSocket managed by `Host`.
Ws_Handle :: distinct u64
