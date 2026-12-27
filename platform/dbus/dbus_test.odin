package dbus

import "core:testing"

@(test)
test_error_classification :: proc(t: ^testing.T) {
	testing.expect(t, classify_error_name("") == .Unavailable, "empty error name degrades")
	testing.expect(t, classify_error_name("org.freedesktop.DBus.Error.ServiceUnknown") == .Unavailable, "missing service unavailable")
	testing.expect(t, classify_error_name("org.freedesktop.DBus.Error.NameHasNoOwner") == .Unavailable, "missing owner unavailable")
	testing.expect(t, classify_error_name("org.freedesktop.DBus.Error.UnknownMethod") == .Unavailable, "unknown method unavailable")
	testing.expect(t, classify_error_name("org.freedesktop.DBus.Error.AccessDenied") == .Denied, "access denied")
	testing.expect(t, classify_error_name("org.other.Error.Broken") == .Failed, "other failures")
}

@(test)
test_connect_bad_address_degrades :: proc(t: ^testing.T) {
	conn, err := connect_address("unix:path=/nonexistent/chiib-dbus-test", context.allocator)
	if conn != nil { close(conn) }
	testing.expect(t, conn == nil, "bad address returns nil connection")
	testing.expect(t, err == .Unavailable, "bad address degrades to Unavailable")
	testing.expect(t, connection_fd(nil) == -1, "nil connection has no fd")
	testing.expect(t, pump(nil) == 0, "nil pump no-op")
}
