package capabilities

import "core:mem"
import plug "chiib:plugin"

// Intent_Spec describes an Android Activity intent (`ACTION_VIEW`, etc.).
Intent_Spec :: struct {
	action:    string,
	uri:       string,
	pkg:       string,
	component: string,
	mime_type: string,
}

// android_start_activity launches an Android Activity intent (`ACTION_VIEW`,
// deep links, third-party app launches). Returns `.Unsupported_Platform` on
// non-Android hosts unless a custom hook is wired.
android_start_activity :: proc(h: ^Host, spec: Intent_Spec) -> plug.Error {
	if len(spec.action) == 0 && len(spec.uri) == 0 && len(spec.pkg) == 0 {
		return plug.Error{kind = .Invalid_Args, message = "intent requires action, uri, or package"}
	}
	if h != nil && h.hooks.start_activity != nil {
		return h.hooks.start_activity(h.hooks.user, spec)
	}
	return plug.Error{kind = .Unsupported_Platform, message = "android.intent is only supported on Android"}
}

@(private)
register_android_intent :: proc(reg: ^plug.Registry, h: ^Host) {
	plug.register_method(reg, "android.intent", "start_activity", proc(args: plug.Value, user: rawptr, al: mem.Allocator) -> (plug.Value, plug.Error) {
		spec := Intent_Spec{}
		spec.action, _ = arg_str(args, "action")
		spec.uri, _ = arg_str(args, "uri")
		spec.pkg, _ = arg_str(args, "package")
		spec.component, _ = arg_str(args, "component")
		spec.mime_type, _ = arg_str(args, "mime_type")
		return true, android_start_activity(cast(^Host)user, spec)
	}, h)
}
