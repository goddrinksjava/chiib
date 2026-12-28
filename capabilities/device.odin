package capabilities

import "core:mem"
import "core:os"
import "core:strings"
import plug "chiib:plugin"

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

// device_info queries host OS, arch, battery, and network connectivity.
device_info :: proc(h: ^Host, allocator := context.allocator) -> Device_Info {
	if h != nil && h.hooks.device_info != nil {
		return h.hooks.device_info(h.hooks.user, allocator)
	}
	arch := "x86_64"
	when ODIN_ARCH == .arm64 { arch = "arm64" }
	app_ver := (h != nil && len(h.app_version) > 0) ? h.app_version : "0.1.0"
	info := Device_Info{
		platform    = strings.clone(plug.platform_name(), allocator),
		os_version  = strings.clone("unknown", allocator),
		model       = strings.clone("desktop", allocator),
		app_version = strings.clone(app_ver, allocator),
		arch        = strings.clone(arch, allocator),
		network     = .Unknown,
		battery_pct = -1,
	}
	when ODIN_OS == .Linux && ODIN_PLATFORM_SUBTARGET != .Android {
		if data, err := os.read_entire_file_from_path("/etc/os-release", context.temp_allocator); err == nil {
			for line in strings.split_lines(string(data), context.temp_allocator) {
				if strings.has_prefix(line, "PRETTY_NAME=") {
					v := strings.trim(strings.trim_prefix(line, "PRETTY_NAME="), "\"'")
					delete(info.os_version, allocator)
					info.os_version = strings.clone(v, allocator)
					break
				}
			}
		}
		if cap_b, err := os.read_entire_file_from_path("/sys/class/power_supply/BAT0/capacity", context.temp_allocator); err == nil {
			pct := 0
			for ch in strings.trim_space(string(cap_b)) {
				if ch >= '0' && ch <= '9' { pct = pct * 10 + int(ch - '0') }
			}
			info.battery_pct = i32(pct)
		}
		if st_b, err := os.read_entire_file_from_path("/sys/class/power_supply/BAT0/status", context.temp_allocator); err == nil {
			info.charging = strings.trim_space(string(st_b)) == "Charging"
		}
	}
	return info
}

@(private)
register_device :: proc(reg: ^plug.Registry, h: ^Host) {
	plug.register_method(reg, "device", "info", proc(args: plug.Value, user: rawptr, al: mem.Allocator) -> (plug.Value, plug.Error) {
		d := device_info(cast(^Host)user, al)
		obj := make(map[string]plug.Value, 9, al)
		obj[strings.clone("platform", al)]    = d.platform
		obj[strings.clone("os_version", al)]  = d.os_version
		obj[strings.clone("model", al)]       = d.model
		obj[strings.clone("app_version", al)] = d.app_version
		obj[strings.clone("arch", al)]        = d.arch
		obj[strings.clone("network", al)]     = strings.clone(network_type_name(d.network), al)
		obj[strings.clone("battery_pct", al)] = i64(d.battery_pct)
		obj[strings.clone("charging", al)]    = d.charging
		obj[strings.clone("dark_mode", al)]   = d.dark_mode
		return obj, {}
	}, h)
}
