package wayland

// Shared session-bus plumbing for tray, global shortcuts, color scheme and
// the AT-SPI2 bridge. A Display opens one private session connection lazily
// and pumps it together with the accessibility connection once per shell
// loop iteration.

import "core:mem"
import dbus "chiib:platform/dbus"

@(private)
disp_allocator :: proc(disp: ^Display) -> mem.Allocator {
	if disp != nil && disp.allocator.procedure != nil { return disp.allocator }
	return context.allocator
}

@(private)
session_connection :: proc(disp: ^Display) -> (^dbus.Connection, dbus.Error) {
	if disp == nil { return nil, .Unavailable }
	if disp.session_bus != nil { return disp.session_bus, .None }
	conn, err := dbus.connect_session(disp_allocator(disp))
	if err != .None { return nil, err }
	disp.session_bus = conn
	return conn, .None
}

@(private)
session_disconnect :: proc(disp: ^Display) {
	if disp == nil || disp.session_bus == nil { return }
	dbus.close(disp.session_bus)
	disp.session_bus = nil
}

// dbus_pump dispatches non-blockingly on the session and accessibility
// connections and runs deferred portal steps. Returns -1 if a connection
// was lost, else the number of dispatch rounds attempted.
dbus_pump :: proc(disp: ^Display) -> int {
	if disp == nil { return 0 }
	n := 0
	lost := false
	if disp.session_bus != nil {
		r := dbus.pump(disp.session_bus, 8)
		if r < 0 { lost = true } else { n += r }
	}
	tray_tick(disp)
	shortcuts_tick(disp)
	if disp.atspi_state != nil {
		r := atspi_pump(disp)
		if r < 0 { lost = true } else { n += r }
	}
	if lost { return -1 }
	return n
}
