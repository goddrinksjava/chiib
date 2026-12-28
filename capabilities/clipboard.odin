package capabilities

import "core:mem"
import "core:os"
import "core:strings"
import plug "chiib:plugin"

// clipboard_get reads UTF-8 text from the OS clipboard.
clipboard_get :: proc(h: ^Host, allocator := context.allocator) -> (string, plug.Error) {
	if h != nil && h.hooks.clipboard_get != nil {
		return h.hooks.clipboard_get(h.hooks.user, allocator)
	}
	when ODIN_OS == .Linux && ODIN_PLATFORM_SUBTARGET != .Android {
		st, out, _, err := os.process_exec(os.Process_Desc{command = {"wl-paste", "--no-newline"}}, context.temp_allocator)
		if err == nil && st.exit_code == 0 {
			return strings.clone(string(out), allocator), {}
		}
		st2, out2, _, err2 := os.process_exec(os.Process_Desc{command = {"xclip", "-o", "-selection", "clipboard"}}, context.temp_allocator)
		if err2 == nil && st2.exit_code == 0 {
			return strings.clone(string(out2), allocator), {}
		}
	}
	return "", plug.Error{kind = .Unsupported_Platform, message = "clipboard unavailable on this host"}
}

// clipboard_set writes UTF-8 `text` to the OS clipboard.
clipboard_set :: proc(h: ^Host, text: string) -> plug.Error {
	if h != nil && h.hooks.clipboard_set != nil {
		return h.hooks.clipboard_set(h.hooks.user, text)
	}
	when ODIN_OS == .Linux && ODIN_PLATFORM_SUBTARGET != .Android {
		st, _, _, err := os.process_exec(os.Process_Desc{command = {"wl-copy", "--", text}}, context.temp_allocator)
		if err == nil && st.exit_code == 0 { return {} }
	}
	return plug.Error{kind = .Unsupported_Platform, message = "clipboard write unavailable on this host"}
}

@(private)
register_clipboard :: proc(reg: ^plug.Registry, h: ^Host) {
	plug.register_method(reg, "clipboard", "get_text", proc(args: plug.Value, user: rawptr, al: mem.Allocator) -> (plug.Value, plug.Error) {
		s, err := clipboard_get(cast(^Host)user, al)
		if err.kind != .None { return nil, err }
		return s, {}
	}, h)
	plug.register_method(reg, "clipboard", "set_text", proc(args: plug.Value, user: rawptr, al: mem.Allocator) -> (plug.Value, plug.Error) {
		txt, ok := plug.value_as_string(args)
		if !ok { txt, ok = arg_str(args, "text") }
		if !ok { return nil, plug.Error{kind = .Invalid_Args, message = "text required"} }
		return true, clipboard_set(cast(^Host)user, txt)
	}, h)
}
