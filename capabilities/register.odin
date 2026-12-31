package capabilities

import plug "chiib:plugin"

@(private)
arg_str :: proc(args: plug.Value, key: string) -> (string, bool) {
	if s, ok := plug.value_as_string(args); ok && len(key) == 0 { return s, true }
	if obj, ok := args.(map[string]plug.Value); ok {
		if v, has := obj[key]; has {
			return plug.value_as_string(v)
		}
	}
	return "", false
}

@(private)
arg_bool :: proc(args: plug.Value, key: string, def := false) -> bool {
	if obj, ok := args.(map[string]plug.Value); ok {
		if v, has := obj[key]; has {
			if b, bok := v.(bool); bok { return b }
		}
	}
	return def
}

@(private)
arg_i64 :: proc(args: plug.Value, key: string, def: i64 = 0) -> i64 {
	if obj, ok := args.(map[string]plug.Value); ok {
		if v, has := obj[key]; has {
			if n, nok := plug.value_as_i64(v); nok { return n }
		}
	}
	return def
}

// register_all registers every standard capability channel on `reg`, backed
// by `h`.
register_all :: proc(reg: ^plug.Registry, h: ^Host) {
	if reg == nil || h == nil { return }
	register_clipboard(reg, h)
	register_launcher(reg, h)
	register_share(reg, h)
	register_android_intent(reg, h)
	register_device(reg, h)
	register_connectivity(reg, h)
	register_secure_storage(reg, h)
	register_file_picker(reg, h)
	register_uri(reg, h)
	register_ws(reg, h)
	register_permissions(reg, h)
	register_haptics(reg, h)
	register_notifications(reg, h)
	register_biometrics(reg, h)
	register_media(reg, h)
	register_camera(reg, h)
	register_location(reg, h)
	register_lan(reg, h)
}
