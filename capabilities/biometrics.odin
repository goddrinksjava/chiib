package capabilities

import "core:mem"
import plug "chiib:plugin"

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

@(private)
register_biometrics :: proc(reg: ^plug.Registry, h: ^Host) {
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
}
