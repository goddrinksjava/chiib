package capabilities

import "core:mem"
import plug "chiib:plugin"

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

@(private)
register_media :: proc(reg: ^plug.Registry, h: ^Host) {
	plug.register_method(reg, "media", "play_audio", proc(args: plug.Value, user: rawptr, al: mem.Allocator) -> (plug.Value, plug.Error) {
		u, ok := plug.value_as_string(args)
		if !ok { u, ok = arg_str(args, "uri") }
		if !ok { return nil, plug.Error{kind = .Invalid_Args, message = "uri required"} }
		return true, media_play_audio(cast(^Host)user, u)
	}, h)
	plug.register_method(reg, "media", "stop_audio", proc(args: plug.Value, user: rawptr, al: mem.Allocator) -> (plug.Value, plug.Error) {
		return true, media_stop_audio(cast(^Host)user)
	}, h)
}
