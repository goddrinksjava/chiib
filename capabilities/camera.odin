package capabilities

import "core:mem"
import plug "chiib:plugin"

// camera_pick_photo picks or captures a photo (checking `.Camera` permission on capture).
camera_pick_photo :: proc(h: ^Host, capture := false, allocator := context.allocator) -> (string, plug.Error) {
	if capture {
		st := permission_check(h, .Camera)
		if st == .Denied || st == .Permanently_Denied || st == .Restricted {
			return "", plug.Error{kind = .Permission_Denied, message = "camera permission denied"}
		}
	}
	if h != nil && h.hooks.camera_pick != nil {
		return h.hooks.camera_pick(h.hooks.user, capture, allocator)
	}
	return "", plug.Error{kind = .Unsupported_Platform, message = "camera unavailable on this host"}
}

@(private)
register_camera :: proc(reg: ^plug.Registry, h: ^Host) {
	plug.register_method(reg, "camera", "pick_photo", proc(args: plug.Value, user: rawptr, al: mem.Allocator) -> (plug.Value, plug.Error) {
		p, err := camera_pick_photo(cast(^Host)user, arg_bool(args, "capture", false), al)
		if err.kind != .None { return nil, err }
		return p, {}
	}, h)
}
