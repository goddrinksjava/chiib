package capabilities

import "core:mem"
import plug "chiib:plugin"

// share_text opens the OS share sheet (Android `ACTION_SEND`) or copies to
// clipboard as a desktop fallback.
share_text :: proc(h: ^Host, text: string, title := "") -> plug.Error {
	if len(text) == 0 { return plug.Error{kind = .Invalid_Args, message = "text required"} }
	if h != nil && h.hooks.share_text != nil {
		return h.hooks.share_text(h.hooks.user, text, title)
	}
	return clipboard_set(h, text)
}

@(private)
register_share :: proc(reg: ^plug.Registry, h: ^Host) {
	plug.register_method(reg, "share", "text", proc(args: plug.Value, user: rawptr, al: mem.Allocator) -> (plug.Value, plug.Error) {
		txt, ok := plug.value_as_string(args)
		title := ""
		if !ok {
			txt, ok = arg_str(args, "text")
			title, _ = arg_str(args, "title")
		}
		if !ok { return nil, plug.Error{kind = .Invalid_Args, message = "text required"} }
		return true, share_text(cast(^Host)user, txt, title)
	}, h)
}
