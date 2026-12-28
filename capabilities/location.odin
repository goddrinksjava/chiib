package capabilities

import "core:mem"
import "core:strings"
import plug "chiib:plugin"

// Location_Fix holds a single geographic coordinate reading.
Location_Fix :: struct {
	latitude:   f64,
	longitude:  f64,
	accuracy_m: f32,
	altitude_m: f64,
}

// location_get_current reads a single geographic fix after checking `.Location_Fine`.
location_get_current :: proc(h: ^Host) -> (Location_Fix, plug.Error) {
	st := permission_check(h, .Location_Fine)
	if st == .Denied || st == .Permanently_Denied || st == .Restricted {
		return {}, plug.Error{kind = .Permission_Denied, message = "location permission denied"}
	}
	if h != nil && h.hooks.location_get != nil {
		return h.hooks.location_get(h.hooks.user)
	}
	return {}, plug.Error{kind = .Unsupported_Platform, message = "location unavailable on this host"}
}

@(private)
register_location :: proc(reg: ^plug.Registry, h: ^Host) {
	plug.register_method(reg, "location", "get_current", proc(args: plug.Value, user: rawptr, al: mem.Allocator) -> (plug.Value, plug.Error) {
		fix, err := location_get_current(cast(^Host)user)
		if err.kind != .None { return nil, err }
		obj := make(map[string]plug.Value, 4, al)
		obj[strings.clone("latitude", al)]   = fix.latitude
		obj[strings.clone("longitude", al)]  = fix.longitude
		obj[strings.clone("accuracy_m", al)] = f64(fix.accuracy_m)
		obj[strings.clone("altitude_m", al)] = fix.altitude_m
		return obj, {}
	}, h)
}
