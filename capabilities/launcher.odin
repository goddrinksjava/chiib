package capabilities

import "core:mem"
import "core:os"
import plug "chiib:plugin"

// open_url opens `url` in the system browser or handler app.
open_url :: proc(h: ^Host, url: string) -> plug.Error {
	if len(url) == 0 { return plug.Error{kind = .Invalid_Args, message = "url required"} }
	if h != nil && h.hooks.open_url != nil {
		return h.hooks.open_url(h.hooks.user, url)
	}
	when ODIN_OS == .Linux && ODIN_PLATFORM_SUBTARGET != .Android {
		_, err := os.process_start(os.Process_Desc{command = {"xdg-open", url}})
		if err == nil { return {} }
		return plug.Error{kind = .Failed, message = "xdg-open failed"}
	} else when ODIN_OS == .Darwin {
		_, err := os.process_start(os.Process_Desc{command = {"open", url}})
		if err == nil { return {} }
		return plug.Error{kind = .Failed, message = "open failed"}
	}
	return plug.Error{kind = .Unsupported_Platform, message = "open_url unavailable on this host"}
}

// open_app_settings opens the OS settings page for this application
// (Android `ACTION_APPLICATION_DETAILS_SETTINGS`, future iOS
// `UIApplication.openSettingsURLString`).
open_app_settings :: proc(h: ^Host) -> plug.Error {
	if h != nil && h.hooks.open_app_settings != nil {
		return h.hooks.open_app_settings(h.hooks.user)
	}
	return plug.Error{kind = .Unsupported_Platform, message = "open_app_settings unavailable on this host"}
}

@(private)
register_launcher :: proc(reg: ^plug.Registry, h: ^Host) {
	plug.register_method(reg, "launcher", "open_url", proc(args: plug.Value, user: rawptr, al: mem.Allocator) -> (plug.Value, plug.Error) {
		u, ok := plug.value_as_string(args)
		if !ok { u, ok = arg_str(args, "url") }
		if !ok { return nil, plug.Error{kind = .Invalid_Args, message = "url required"} }
		return true, open_url(cast(^Host)user, u)
	}, h)
	plug.register_method(reg, "launcher", "open_app_settings", proc(args: plug.Value, user: rawptr, al: mem.Allocator) -> (plug.Value, plug.Error) {
		_, _ = args, al
		return true, open_app_settings(cast(^Host)user)
	}, h)
}
