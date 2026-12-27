package wayland

// OS light/dark appearance and reduced-motion preference via
// org.freedesktop.portal.Settings (org.freedesktop.appearance color-scheme /
// reduced-motion). Degrades to Unknown when the portal or session bus is
// absent; live changes arrive through SettingChanged and mark
// Display.color_scheme_dirty / Display.reduced_motion_dirty.

import "base:runtime"
import dbus "chiib:platform/dbus"

// Color_Scheme is the OS appearance preference.
Color_Scheme :: enum u8 { Unknown, Light, Dark }

// Reduced_Motion is the OS reduced-motion preference (portal key
// org.freedesktop.appearance reduced-motion).
Reduced_Motion :: enum u8 { Unknown, No_Preference, Reduced }

// color_scheme_from_portal maps the portal value: 1 = prefer dark, 2 = prefer
// light, 0/other = Unknown.
color_scheme_from_portal :: proc(v: u32) -> Color_Scheme {
	switch v {
	case 1: return .Dark
	case 2: return .Light
	case: return .Unknown
	}
}

// reduced_motion_from_portal maps the official portal value: 1 = reduced
// motion, 0 = no preference, other = Unknown.
reduced_motion_from_portal :: proc(v: u32) -> Reduced_Motion {
	switch v {
	case 0: return .No_Preference
	case 1: return .Reduced
	case: return .Unknown
	}
}

@(private = "file")
portal_variant_u32 :: proc(it: ^dbus.Iter) -> (value: u32, ok: bool) {
	if it == nil { return 0, false }
	v := it^
	for _ in 0..<4 {
		if dbus.iter_arg_type(&v) != .Variant { break }
		v = dbus.iter_recurse(&v)
	}
	if dbus.iter_arg_type(&v) != .Uint32 { return 0, false }
	return dbus.iter_get_uint32(&v), true
}

@(private = "file")
color_scheme_from_variant :: proc(it: ^dbus.Iter) -> Color_Scheme {
	if v, ok := portal_variant_u32(it); ok {
		return color_scheme_from_portal(v)
	}
	return .Unknown
}

@(private = "file")
reduced_motion_from_variant :: proc(it: ^dbus.Iter) -> Reduced_Motion {
	if v, ok := portal_variant_u32(it); ok {
		return reduced_motion_from_portal(v)
	}
	return .Unknown
}

@(private = "file")
appearance_filter :: proc(msg: dbus.Message, user: rawptr) -> dbus.Filter_Result {
	disp := cast(^Display)user
	if disp == nil || !dbus.message_is_signal(msg, "org.freedesktop.portal.Settings", "SettingChanged") {
		return .Not_Yet_Handled
	}
	it, ok := dbus.iter_init(msg)
	if !ok || dbus.iter_arg_type(&it) != .String { return .Not_Yet_Handled }
	namespace := dbus.iter_get_string(&it)
	if !dbus.iter_next(&it) || dbus.iter_arg_type(&it) != .String { return .Not_Yet_Handled }
	key := dbus.iter_get_string(&it)
	if !dbus.iter_next(&it) { return .Not_Yet_Handled }
	if namespace != "org.freedesktop.appearance" {
		return .Not_Yet_Handled
	}
	switch key {
	case "color-scheme":
		cs := color_scheme_from_variant(&it)
		if cs != disp.color_scheme {
			disp.color_scheme = cs
			disp.color_scheme_dirty = true
			display_wake(disp)
		}
		return .Handled
	case "reduced-motion":
		disp.reduced_motion = reduced_motion_from_variant(&it)
		disp.reduced_motion_dirty = true
		display_wake(disp)
		return .Handled
	case:
		return .Not_Yet_Handled
	}
}

@(private = "file")
portal_read_setting_u32 :: proc(conn: ^dbus.Connection, namespace, key: string) -> (value: u32, ok: bool) {
	msg := dbus.message_new_method_call("org.freedesktop.portal.Desktop", "/org/freedesktop/portal/desktop", "org.freedesktop.portal.Settings", "Read")
	if msg.raw == nil { return 0, false }
	defer dbus.message_unref(msg)
	it := dbus.iter_init_append(msg)
	_ = dbus.iter_append_string(&it, namespace)
	_ = dbus.iter_append_string(&it, key)
	reply, err := dbus.call(conn, msg, 1500)
	if err != .None { return 0, false }
	defer dbus.message_unref(reply)
	rit, iok := dbus.iter_init(reply)
	if !iok { return 0, false }
	return portal_variant_u32(&rit)
}

// appearance_init queries the portal color-scheme and reduced-motion once and
// subscribes to SettingChanged. Returns the color scheme; absent portal keys
// stay Unknown. Later live changes update Display and mark their dirty flags.
appearance_init :: proc(disp: ^Display) -> Color_Scheme {
	if disp == nil { return .Unknown }
	if disp.appearance_tried { return disp.color_scheme }
	disp.appearance_tried = true
	conn, derr := session_connection(disp)
	if derr != .None { return .Unknown }
	_ = dbus.add_match(conn, "type='signal',interface='org.freedesktop.portal.Settings',member='SettingChanged'")
	_ = dbus.add_filter(conn, appearance_filter, disp)

	if v, ok := portal_read_setting_u32(conn, "org.freedesktop.appearance", "color-scheme"); ok {
		disp.color_scheme = color_scheme_from_portal(v)
	}
	if v, ok := portal_read_setting_u32(conn, "org.freedesktop.appearance", "reduced-motion"); ok {
		disp.reduced_motion = reduced_motion_from_portal(v)
	}
	return disp.color_scheme
}

// appearance_color_scheme returns the cached color scheme, querying once on
// first use. Never blocks when the session bus or portal is unavailable.
appearance_color_scheme :: proc(disp: ^Display) -> Color_Scheme {
	if disp == nil { return .Unknown }
	if !disp.appearance_tried { return appearance_init(disp) }
	return disp.color_scheme
}

// appearance_reduced_motion returns the cached OS reduced-motion preference,
// querying once on first use. Never blocks when the session bus is absent.
appearance_reduced_motion :: proc(disp: ^Display) -> Reduced_Motion {
	if disp == nil { return .Unknown }
	if !disp.appearance_tried { _ = appearance_init(disp) }
	return disp.reduced_motion
}

// appearance_take_change consumes the dirty flag set by live portal changes.
appearance_take_change :: proc(disp: ^Display) -> (scheme: Color_Scheme, changed: bool) {
	if disp == nil || !disp.color_scheme_dirty { return .Unknown, false }
	disp.color_scheme_dirty = false
	return disp.color_scheme, true
}

// appearance_take_reduced_motion_change consumes the reduced-motion dirty
// flag set by live portal changes.
appearance_take_reduced_motion_change :: proc(disp: ^Display) -> (motion: Reduced_Motion, changed: bool) {
	if disp == nil || !disp.reduced_motion_dirty { return .Unknown, false }
	disp.reduced_motion_dirty = false
	return disp.reduced_motion, true
}
