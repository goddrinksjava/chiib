package capabilities

import "core:mem"
import "core:strings"
import plug "chiib:plugin"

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

@(private)
register_haptics :: proc(reg: ^plug.Registry, h: ^Host) {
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
}
