// chiib:platform/dbus — minimal runtime-loaded libdbus-1 client.
//
// INVARIANT (contained unsafe, flagged per AGENTS.md): every foreign symbol
// lookup, C ABI mirror, and libdbus call lives in this package. The library
// is loaded at run time via core:dynlib from "libdbus-1.so.3" so the tree has
// no link-time dependency and headless/CI hosts without D-Bus degrade to
// typed .Unavailable results. Nothing here panics on a missing library or
// bus; connections are private and close with dbus_connection_close before
// unref so libdbus never exits the process on disconnect.

package dbus

import "base:runtime"
import "core:dynlib"
import "core:mem"

@(private)
DBus_Connection :: distinct struct{}
@(private)
DBus_Message :: distinct struct{}

// DBus_Error mirrors dbus/dbus-errors.h (two const char* + bitfield word +
// pointer pad on LP64). Initialised with dbus_error_init before each use.
@(private)
DBus_Error :: struct {
	name:    cstring,
	message: cstring,
	bits:    u32,
	pad2:    rawptr,
}

// DBus_Message_Iter mirrors dbus/dbus-message.h's opaque iterator state
// (72 bytes on LP64). libdbus writes only inside its own field offsets.
@(private)
DBus_Message_Iter :: struct {
	dummy1:  rawptr,
	dummy2:  rawptr,
	dummy3:  u32,
	dummy4:  i32,
	dummy5:  i32,
	dummy6:  i32,
	dummy7:  i32,
	dummy8:  i32,
	dummy9:  i32,
	dummy10: i32,
	dummy11: i32,
	pad1:    i32,
	pad2:    i32,
	pad3:    rawptr,
}

@(private)
Raw_Filter_Proc :: proc "c" (conn: ^DBus_Connection, msg: ^DBus_Message, user: rawptr) -> i32
@(private)
Raw_Object_Path_Unregister_Proc :: proc "c" (conn: ^DBus_Connection, user: rawptr)
@(private)
Raw_Object_Path_Message_Proc :: proc "c" (conn: ^DBus_Connection, msg: ^DBus_Message, user: rawptr) -> i32

// DBus_Object_Path_VTable mirrors dbus/dbus-connection.h (two function
// pointers followed by four ABI pad slots).
@(private)
DBus_Object_Path_VTable :: struct {
	unregister_function: Raw_Object_Path_Unregister_Proc,
	message_function:    Raw_Object_Path_Message_Proc,
	pad1:                rawptr,
	pad2:                rawptr,
	pad3:                rawptr,
	pad4:                rawptr,
}

@(private)
API :: struct {
	error_init:                            proc "c" (err: ^DBus_Error),
	error_free:                            proc "c" (err: ^DBus_Error),
	bus_get_private:                       proc "c" (bus: i32, err: ^DBus_Error) -> ^DBus_Connection,
	connection_open_private:               proc "c" (address: cstring, err: ^DBus_Error) -> ^DBus_Connection,
	connection_set_exit_on_disconnect:     proc "c" (conn: ^DBus_Connection, exit_on_disconnect: u32),
	bus_register:                          proc "c" (conn: ^DBus_Connection, err: ^DBus_Error) -> u32,
	bus_request_name:                      proc "c" (conn: ^DBus_Connection, name: cstring, flags: u32, err: ^DBus_Error) -> i32,
	bus_get_unique_name:                   proc "c" (conn: ^DBus_Connection) -> cstring,
	bus_add_match:                         proc "c" (conn: ^DBus_Connection, rule: cstring, err: ^DBus_Error) -> u32,
	connection_get_unix_fd:               proc "c" (conn: ^DBus_Connection, fd: ^i32) -> u32,
	connection_close:                      proc "c" (conn: ^DBus_Connection),
	connection_unref:                      proc "c" (conn: ^DBus_Connection),
	connection_send:                       proc "c" (conn: ^DBus_Connection, msg: ^DBus_Message, serial: ^u32) -> u32,
	connection_flush:                      proc "c" (conn: ^DBus_Connection),
	connection_send_with_reply_and_block: proc "c" (conn: ^DBus_Connection, msg: ^DBus_Message, timeout_ms: i32, err: ^DBus_Error) -> ^DBus_Message,
	connection_read_write_dispatch:        proc "c" (conn: ^DBus_Connection, timeout_ms: i32) -> u32,
	connection_add_filter:                 proc "c" (conn: ^DBus_Connection, filter: Raw_Filter_Proc, user: rawptr, free_data: rawptr) -> u32,
	connection_register_object_path:       proc "c" (conn: ^DBus_Connection, path: cstring, vtable: ^DBus_Object_Path_VTable, user: rawptr) -> u32,
	connection_register_fallback:          proc "c" (conn: ^DBus_Connection, path: cstring, vtable: ^DBus_Object_Path_VTable, user: rawptr) -> u32,
	message_new_method_call:               proc "c" (dest: cstring, path: cstring, iface: cstring, method: cstring) -> ^DBus_Message,
	message_new_method_return:             proc "c" (call: ^DBus_Message) -> ^DBus_Message,
	message_new_error:                     proc "c" (call: ^DBus_Message, name: cstring, msg: cstring) -> ^DBus_Message,
	message_new_signal:                    proc "c" (path: cstring, iface: cstring, name: cstring) -> ^DBus_Message,
	message_unref:                         proc "c" (msg: ^DBus_Message),
	message_get_type:                      proc "c" (msg: ^DBus_Message) -> i32,
	message_get_member:                    proc "c" (msg: ^DBus_Message) -> cstring,
	message_get_interface:                 proc "c" (msg: ^DBus_Message) -> cstring,
	message_get_path:                      proc "c" (msg: ^DBus_Message) -> cstring,
	message_get_error_name:                proc "c" (msg: ^DBus_Message) -> cstring,
	message_iter_init_append:              proc "c" (msg: ^DBus_Message, iter: ^DBus_Message_Iter),
	message_iter_init:                     proc "c" (msg: ^DBus_Message, iter: ^DBus_Message_Iter) -> u32,
	message_iter_append_basic:             proc "c" (iter: ^DBus_Message_Iter, type: i32, value: rawptr) -> u32,
	message_iter_open_container:           proc "c" (iter: ^DBus_Message_Iter, type: i32, contained_signature: cstring, sub: ^DBus_Message_Iter) -> u32,
	message_iter_close_container:          proc "c" (iter: ^DBus_Message_Iter, sub: ^DBus_Message_Iter),
	message_iter_get_arg_type:             proc "c" (iter: ^DBus_Message_Iter) -> i32,
	message_iter_get_basic:                proc "c" (iter: ^DBus_Message_Iter, value: rawptr),
	message_iter_recurse:                  proc "c" (iter: ^DBus_Message_Iter, sub: ^DBus_Message_Iter),
	message_iter_next:                     proc "c" (iter: ^DBus_Message_Iter) -> u32,
}

@(private)
api: API
@(private)
api_loaded: bool
@(private)
api_ready: bool

@(private = "file")
resolve :: proc(field: ^$T, lib: dynlib.Library, name: string) -> bool {
	ptr, ok := dynlib.symbol_address(lib, name)
	if !ok { return false }
	field^ = cast(T)ptr
	return true
}

@(private = "file")
load_api :: proc() -> bool {
	if api_loaded { return api_ready }
	api_loaded = true
	lib, ok := dynlib.load_library("libdbus-1.so.3")
	if !ok { return false }
	if !resolve(&api.error_init, lib, "dbus_error_init") { return false }
	if !resolve(&api.error_free, lib, "dbus_error_free") { return false }
	if !resolve(&api.bus_get_private, lib, "dbus_bus_get_private") { return false }
	if !resolve(&api.connection_open_private, lib, "dbus_connection_open_private") { return false }
	if !resolve(&api.connection_set_exit_on_disconnect, lib, "dbus_connection_set_exit_on_disconnect") { return false }
	if !resolve(&api.bus_register, lib, "dbus_bus_register") { return false }
	if !resolve(&api.bus_request_name, lib, "dbus_bus_request_name") { return false }
	if !resolve(&api.bus_get_unique_name, lib, "dbus_bus_get_unique_name") { return false }
	if !resolve(&api.bus_add_match, lib, "dbus_bus_add_match") { return false }
	if !resolve(&api.connection_get_unix_fd, lib, "dbus_connection_get_unix_fd") { return false }
	if !resolve(&api.connection_close, lib, "dbus_connection_close") { return false }
	if !resolve(&api.connection_unref, lib, "dbus_connection_unref") { return false }
	if !resolve(&api.connection_send, lib, "dbus_connection_send") { return false }
	if !resolve(&api.connection_flush, lib, "dbus_connection_flush") { return false }
	if !resolve(&api.connection_send_with_reply_and_block, lib, "dbus_connection_send_with_reply_and_block") { return false }
	if !resolve(&api.connection_read_write_dispatch, lib, "dbus_connection_read_write_dispatch") { return false }
	if !resolve(&api.connection_add_filter, lib, "dbus_connection_add_filter") { return false }
	if !resolve(&api.connection_register_object_path, lib, "dbus_connection_register_object_path") { return false }
	if !resolve(&api.connection_register_fallback, lib, "dbus_connection_register_fallback") { return false }
	if !resolve(&api.message_new_method_call, lib, "dbus_message_new_method_call") { return false }
	if !resolve(&api.message_new_method_return, lib, "dbus_message_new_method_return") { return false }
	if !resolve(&api.message_new_error, lib, "dbus_message_new_error") { return false }
	if !resolve(&api.message_new_signal, lib, "dbus_message_new_signal") { return false }
	if !resolve(&api.message_unref, lib, "dbus_message_unref") { return false }
	if !resolve(&api.message_get_type, lib, "dbus_message_get_type") { return false }
	if !resolve(&api.message_get_member, lib, "dbus_message_get_member") { return false }
	if !resolve(&api.message_get_interface, lib, "dbus_message_get_interface") { return false }
	if !resolve(&api.message_get_path, lib, "dbus_message_get_path") { return false }
	if !resolve(&api.message_get_error_name, lib, "dbus_message_get_error_name") { return false }
	if !resolve(&api.message_iter_init_append, lib, "dbus_message_iter_init_append") { return false }
	if !resolve(&api.message_iter_init, lib, "dbus_message_iter_init") { return false }
	if !resolve(&api.message_iter_append_basic, lib, "dbus_message_iter_append_basic") { return false }
	if !resolve(&api.message_iter_open_container, lib, "dbus_message_iter_open_container") { return false }
	if !resolve(&api.message_iter_close_container, lib, "dbus_message_iter_close_container") { return false }
	if !resolve(&api.message_iter_get_arg_type, lib, "dbus_message_iter_get_arg_type") { return false }
	if !resolve(&api.message_iter_get_basic, lib, "dbus_message_iter_get_basic") { return false }
	if !resolve(&api.message_iter_recurse, lib, "dbus_message_iter_recurse") { return false }
	if !resolve(&api.message_iter_next, lib, "dbus_message_iter_next") { return false }
	api_ready = true
	return true
}

// Error classifies D-Bus and connection failures; optional environments map
// to Unavailable, access refusals to Denied, everything else to Failed.
Error :: enum u8 { None, Unavailable, Denied, Failed }

// Message_Type mirrors DBusMessageType (dbus-message.h).
Message_Type :: enum i32 {
	Invalid       = 0,
	Method_Call   = 1,
	Method_Return = 2,
	Error         = 3,
	Signal        = 4,
}

// Type mirrors the D-Bus iterator type codes used by libdbus.
Type :: enum i32 {
	Invalid     = 0,
	Byte        = 'y',
	Boolean     = 'b',
	Int16       = 'n',
	Uint16      = 'q',
	Int32       = 'i',
	Uint32      = 'u',
	Int64       = 'x',
	Uint64      = 't',
	Double      = 'd',
	String      = 's',
	Object_Path = 'o',
	Signature   = 'g',
	Array       = 'a',
	Variant     = 'v',
	Struct      = 'r',
	Dict_Entry  = 'e',
	Unix_Fd     = 'h',
}

// Filter_Result mirrors DBusHandlerResult.
Filter_Result :: enum i32 { Handled = 0, Not_Yet_Handled = 1, Need_Memory = 2 }

// Message is an owned or borrowed DBusMessage handle. Constructors return an
// owned reference released with message_unref; callback messages are borrowed
// for the callback duration only.
Message :: struct {
	raw: ^DBus_Message,
}

// Iter wraps a libdbus message iterator. Values are stack copies; pass their
// address to iterator procs and close child containers before unrefing the
// message.
Iter :: struct {
	raw: DBus_Message_Iter,
}

@(private = "file")
cstr :: proc(s: string) -> (cstring, []u8) {
	buf := make([]u8, len(s) + 1)
	copy(buf, transmute([]u8)s)
	buf[len(s)] = 0
	return cstring(raw_data(buf)), buf
}

@(private = "file")
cstr_to_string :: proc(s: cstring) -> string {
	if s == nil { return "" }
	p := transmute([^]u8)s
	n := 0
	for p[n] != 0 { n += 1 }
	return string(p[:n])
}

@(private)
classify_error_name :: proc(name: string) -> Error {
	if name == "" { return .Unavailable }
	switch name {
	case "org.freedesktop.DBus.Error.ServiceUnknown",
	     "org.freedesktop.DBus.Error.NameHasNoOwner",
	     "org.freedesktop.DBus.Error.UnknownObject",
	     "org.freedesktop.DBus.Error.UnknownInterface",
	     "org.freedesktop.DBus.Error.UnknownMethod",
	     "org.freedesktop.DBus.Error.NotSupported",
	     "org.freedesktop.DBus.Error.FileNotFound":
		return .Unavailable
	case "org.freedesktop.DBus.Error.AccessDenied",
	     "org.freedesktop.DBus.Error.AuthFailed":
		return .Denied
	}
	return .Failed
}

@(private = "file")
classify_error :: proc(err: ^DBus_Error) -> Error {
	if err == nil || err.name == nil { return .Unavailable }
	return classify_error_name(cstr_to_string(err.name))
}

// Connection is a private D-Bus connection with owned filters and object
// path registrations; close releases them and frees the handle.
Connection :: struct {
	raw:       ^DBus_Connection,
	allocator: mem.Allocator,
	filters:   [dynamic]^Filter_Entry,
	paths:     [dynamic]^Object_Path_Entry,
}

@(private)
Filter_Entry :: struct {
	owner: ^Connection,
	cb:    Filter_Proc,
	user:  rawptr,
}

@(private)
Object_Path_Entry :: struct {
	owner:  ^Connection,
	cb:     Object_Path_Proc,
	user:   rawptr,
	vtable: DBus_Object_Path_VTable,
}

// Filter_Proc handles every incoming message on a connection; return
// Not_Yet_Handled to let object-path dispatch continue.
Filter_Proc :: proc(msg: Message, user: rawptr) -> Filter_Result

// Object_Path_Proc handles a method call routed to a registered path or
// fallback subtree; return Handled to suppress UnknownMethod replies.
Object_Path_Proc :: proc(conn: ^Connection, msg: Message, user: rawptr) -> Filter_Result

@(private = "file")
filter_thunk :: proc "c" (raw_conn: ^DBus_Connection, raw_msg: ^DBus_Message, data: rawptr) -> i32 {
	context = runtime.default_context()
	fe := cast(^Filter_Entry)data
	if fe == nil || fe.cb == nil { return 1 }
	return i32(fe.cb(Message{raw = raw_msg}, fe.user))
}

@(private = "file")
object_path_message_thunk :: proc "c" (raw_conn: ^DBus_Connection, raw_msg: ^DBus_Message, data: rawptr) -> i32 {
	context = runtime.default_context()
	pe := cast(^Object_Path_Entry)data
	if pe == nil || pe.cb == nil { return 1 }
	return i32(pe.cb(pe.owner, Message{raw = raw_msg}, pe.user))
}

@(private = "file")
object_path_unregister_thunk :: proc "c" (raw_conn: ^DBus_Connection, data: rawptr) { _ = raw_conn; _ = data }

@(private = "file")
make_connection :: proc(raw: ^DBus_Connection, allocator: mem.Allocator) -> (^Connection, Error) {
	if raw == nil { return nil, .Unavailable }
	api.connection_set_exit_on_disconnect(raw, 0)
	if cstr_to_string(api.bus_get_unique_name(raw)) == "" {
		err: DBus_Error
		api.error_init(&err)
		defer api.error_free(&err)
		if api.bus_register(raw, &err) == 0 && err.name != nil {
			api.connection_close(raw)
			api.connection_unref(raw)
			return nil, .Unavailable
		}
	}
	c := new(Connection, allocator)
	c.raw = raw
	c.allocator = allocator
	c.filters.allocator = allocator
	c.paths.allocator = allocator
	return c, .None
}

// connect_session connects privately to the session bus. Unavailable when
// libdbus or the bus is missing; the connection never auto-exits the process.
connect_session :: proc(allocator := context.allocator) -> (^Connection, Error) {
	if !load_api() { return nil, .Unavailable }
	err: DBus_Error
	api.error_init(&err)
	defer api.error_free(&err)
	raw := api.bus_get_private(0, &err) // DBUS_BUS_SESSION = 0
	if raw == nil { return nil, .Unavailable }
	return make_connection(raw, allocator)
}

// connect_system connects privately to the system bus (e.g. for
// org.freedesktop.NetworkManager). Unavailable when libdbus or the system
// bus is missing; the connection never auto-exits the process.
connect_system :: proc(allocator := context.allocator) -> (^Connection, Error) {
	if !load_api() { return nil, .Unavailable }
	err: DBus_Error
	api.error_init(&err)
	defer api.error_free(&err)
	raw := api.bus_get_private(1, &err) // DBUS_BUS_SYSTEM = 1
	if raw == nil { return nil, .Unavailable }
	return make_connection(raw, allocator)
}

// connect_address opens a private connection to an explicit D-Bus address
// (for example the accessibility bus returned by org.a11y.Bus.GetAddress).
connect_address :: proc(address: string, allocator := context.allocator) -> (^Connection, Error) {
	if !load_api() { return nil, .Unavailable }
	caddr, buf := cstr(address)
	defer delete(buf)
	err: DBus_Error
	api.error_init(&err)
	defer api.error_free(&err)
	raw := api.connection_open_private(caddr, &err)
	if raw == nil { return nil, .Unavailable }
	return make_connection(raw, allocator)
}

// close tears down a private connection and releases filters and paths.
// The handle is freed and must not be used afterward.
close :: proc(c: ^Connection) {
	if c == nil { return }
	alloc := c.allocator
	if c.raw != nil {
		api.connection_close(c.raw)
		api.connection_unref(c.raw)
		c.raw = nil
	}
	for fe in c.filters { free(fe, alloc) }
	delete(c.filters)
	for pe in c.paths { free(pe, alloc) }
	delete(c.paths)
	free(c, alloc)
}

// unique_name returns the connection's unique bus name borrowed from the
// connection (valid until close); empty when unavailable.
unique_name :: proc(c: ^Connection) -> string {
	if c == nil || c.raw == nil || !api_ready { return "" }
	return cstr_to_string(api.bus_get_unique_name(c.raw))
}

// connection_fd returns the connection's unix socket fd, or -1 when
// unavailable. Poll it for readability to wake an idle shell loop.
connection_fd :: proc(c: ^Connection) -> i32 {
	if c == nil || c.raw == nil || !api_ready { return -1 }
	fd: i32
	if api.connection_get_unix_fd(c.raw, &fd) == 0 { return -1 }
	return fd
}

// pump reads, writes, and dispatches up to `max_steps` non-blocking rounds
// (timeout 0) so the shell pump never blocks. Returns -1 when the connection
// is lost, else the number of rounds attempted.
pump :: proc(c: ^Connection, max_steps := 8) -> int {
	if c == nil || c.raw == nil || !api_ready { return 0 }
	for _ in 0..<max_steps {
		if api.connection_read_write_dispatch(c.raw, 0) == 0 { return -1 }
	}
	return max_steps
}

// add_match subscribes to signals matching a D-Bus match rule.
add_match :: proc(c: ^Connection, rule: string) -> Error {
	if c == nil || c.raw == nil || !api_ready { return .Unavailable }
	cr, buf := cstr(rule)
	defer delete(buf)
	err: DBus_Error
	api.error_init(&err)
	defer api.error_free(&err)
	if api.bus_add_match(c.raw, cr, &err) == 0 { return classify_error(&err) }
	api.connection_flush(c.raw)
	return .None
}

// request_name asks the bus for a well-known name; flags are the
// DBUS_NAME_FLAG_* bits. Returns the DBusRequestNameReply integer.
request_name :: proc(c: ^Connection, name: string, flags := u32(0)) -> (i32, Error) {
	if c == nil || c.raw == nil || !api_ready { return 0, .Unavailable }
	cn, buf := cstr(name)
	defer delete(buf)
	err: DBus_Error
	api.error_init(&err)
	defer api.error_free(&err)
	reply := api.bus_request_name(c.raw, cn, flags, &err)
	if err.name != nil { return 0, classify_error(&err) }
	api.connection_flush(c.raw)
	return reply, .None
}

// add_filter installs a message filter on the connection.
add_filter :: proc(c: ^Connection, cb: Filter_Proc, user: rawptr) -> bool {
	if c == nil || c.raw == nil || cb == nil || !api_ready { return false }
	fe := new(Filter_Entry, c.allocator)
	fe.owner = c
	fe.cb = cb
	fe.user = user
	if api.connection_add_filter(c.raw, filter_thunk, fe, nil) == 0 {
		free(fe, c.allocator)
		return false
	}
	append(&c.filters, fe)
	return true
}

@(private = "file")
register_path :: proc(c: ^Connection, path: string, cb: Object_Path_Proc, user: rawptr, fallback: bool) -> bool {
	if c == nil || c.raw == nil || cb == nil || !api_ready { return false }
	pe := new(Object_Path_Entry, c.allocator)
	pe.owner = c
	pe.cb = cb
	pe.user = user
	pe.vtable = DBus_Object_Path_VTable{
		unregister_function = object_path_unregister_thunk,
		message_function    = object_path_message_thunk,
	}
	cp, buf := cstr(path)
	defer delete(buf)
	ok: u32
	if fallback {
		ok = api.connection_register_fallback(c.raw, cp, &pe.vtable, pe)
	} else {
		ok = api.connection_register_object_path(c.raw, cp, &pe.vtable, pe)
	}
	if ok == 0 {
		free(pe, c.allocator)
		return false
	}
	append(&c.paths, pe)
	return true
}

// register_object_path routes method calls for `path` to `cb`.
register_object_path :: proc(c: ^Connection, path: string, cb: Object_Path_Proc, user: rawptr) -> bool {
	return register_path(c, path, cb, user, false)
}

// register_fallback routes method calls for `path` and unclaimed descendant
// paths to `cb`.
register_fallback :: proc(c: ^Connection, path: string, cb: Object_Path_Proc, user: rawptr) -> bool {
	return register_path(c, path, cb, user, true)
}

// --- messages ---------------------------------------------------------------

// message_new_method_call creates an owned method-call message.
message_new_method_call :: proc(destination, path, iface, method: string) -> Message {
	if !api_ready { return {} }
	cd, bd := cstr(destination); defer delete(bd)
	cp, bp := cstr(path); defer delete(bp)
	ci, bi := cstr(iface); defer delete(bi)
	cm, bm := cstr(method); defer delete(bm)
	return Message{raw = api.message_new_method_call(cd, cp, ci, cm)}
}

// message_new_method_return creates the empty reply to a method call.
message_new_method_return :: proc(call: Message) -> Message {
	if !api_ready || call.raw == nil { return {} }
	return Message{raw = api.message_new_method_return(call.raw)}
}

// message_new_error creates an error reply to a method call.
message_new_error :: proc(call: Message, name, text: string) -> Message {
	if !api_ready || call.raw == nil { return {} }
	cn, bn := cstr(name); defer delete(bn)
	cm, bm := cstr(text); defer delete(bm)
	return Message{raw = api.message_new_error(call.raw, cn, cm)}
}

// message_new_signal creates an owned signal message.
message_new_signal :: proc(path, iface, name: string) -> Message {
	if !api_ready { return {} }
	cp, bp := cstr(path); defer delete(bp)
	ci, bi := cstr(iface); defer delete(bi)
	cn, bn := cstr(name); defer delete(bn)
	return Message{raw = api.message_new_signal(cp, ci, cn)}
}

// message_unref releases one owned message reference; do not use m after.
message_unref :: proc(m: Message) {
	if api_ready && m.raw != nil { api.message_unref(m.raw) }
}

// message_type returns the D-Bus message type.
message_type :: proc(m: Message) -> Message_Type {
	if !api_ready || m.raw == nil { return .Invalid }
	return Message_Type(api.message_get_type(m.raw))
}

@(private = "file")
raw_cstr_string :: proc(c: cstring) -> string { return cstr_to_string(c) }

// message_member returns the member name borrowed from the message.
message_member :: proc(m: Message) -> string {
	if !api_ready || m.raw == nil { return "" }
	return raw_cstr_string(api.message_get_member(m.raw))
}

// message_interface returns the interface name borrowed from the message.
message_interface :: proc(m: Message) -> string {
	if !api_ready || m.raw == nil { return "" }
	return raw_cstr_string(api.message_get_interface(m.raw))
}

// message_path returns the object path borrowed from the message.
message_path :: proc(m: Message) -> string {
	if !api_ready || m.raw == nil { return "" }
	return raw_cstr_string(api.message_get_path(m.raw))
}

// message_error_name returns the D-Bus error name borrowed from an error
// message (empty if absent).
message_error_name :: proc(m: Message) -> string {
	if !api_ready || m.raw == nil { return "" }
	return raw_cstr_string(api.message_get_error_name(m.raw))
}

// message_is_method_call reports whether m is a method call matching iface
// and member (an empty iface/member matches any).
message_is_method_call :: proc(m: Message, iface, member: string) -> bool {
	if message_type(m) != .Method_Call { return false }
	if iface != "" && message_interface(m) != iface { return false }
	if member != "" && message_member(m) != member { return false }
	return true
}

// message_is_signal reports whether m is a signal matching iface and member
// (an empty iface/member matches any).
message_is_signal :: proc(m: Message, iface, member: string) -> bool {
	if message_type(m) != .Signal { return false }
	if iface != "" && message_interface(m) != iface { return false }
	if member != "" && message_member(m) != member { return false }
	return true
}

// send queues an owned message and flushes the connection.
send :: proc(c: ^Connection, m: Message) -> (serial: u32, err: Error) {
	if c == nil || c.raw == nil || m.raw == nil || !api_ready { return 0, .Unavailable }
	s: u32
	if api.connection_send(c.raw, m.raw, &s) == 0 { return 0, .Failed }
	api.connection_flush(c.raw)
	return s, .None
}

// call sends a method call and blocks up to timeout_ms for its reply. The
// request is not consumed; the caller unrefs both request and reply.
call :: proc(c: ^Connection, m: Message, timeout_ms: i32 = 5000) -> (Message, Error) {
	if c == nil || c.raw == nil || m.raw == nil || !api_ready { return {}, .Unavailable }
	err: DBus_Error
	api.error_init(&err)
	defer api.error_free(&err)
	reply := api.connection_send_with_reply_and_block(c.raw, m.raw, timeout_ms, &err)
	if reply == nil { return {}, classify_error(&err) }
	if api.message_get_type(reply) == i32(Message_Type.Error) {
		ename := cstr_to_string(api.message_get_error_name(reply))
		api.message_unref(reply)
		return {}, classify_error_name(ename)
	}
	return Message{raw = reply}, .None
}

// --- iterator writing -------------------------------------------------------

// iter_init_append returns an append iterator for the message's top level.
iter_init_append :: proc(m: Message) -> Iter {
	it: Iter
	if api_ready && m.raw != nil { api.message_iter_init_append(m.raw, &it.raw) }
	return it
}

// iter_open_array opens an array container with element signature sig.
iter_open_array :: proc(it: ^Iter, sig: string) -> Iter {
	sub: Iter
	if !api_ready || it == nil { return sub }
	cs, buf := cstr(sig); defer delete(buf)
	_ = api.message_iter_open_container(&it.raw, i32(Type.Array), cs, &sub.raw)
	return sub
}

// iter_open_struct opens a struct container.
iter_open_struct :: proc(it: ^Iter) -> Iter {
	sub: Iter
	if !api_ready || it == nil { return sub }
	_ = api.message_iter_open_container(&it.raw, i32(Type.Struct), nil, &sub.raw)
	return sub
}

// iter_open_dict_entry opens a dict-entry container.
iter_open_dict_entry :: proc(it: ^Iter) -> Iter {
	sub: Iter
	if !api_ready || it == nil { return sub }
	_ = api.message_iter_open_container(&it.raw, i32(Type.Dict_Entry), nil, &sub.raw)
	return sub
}

// iter_open_variant opens a variant container with contained signature sig.
iter_open_variant :: proc(it: ^Iter, sig: string) -> Iter {
	sub: Iter
	if !api_ready || it == nil { return sub }
	cs, buf := cstr(sig); defer delete(buf)
	_ = api.message_iter_open_container(&it.raw, i32(Type.Variant), cs, &sub.raw)
	return sub
}

// iter_close closes a child container previously opened from parent.
iter_close :: proc(parent: ^Iter, child: ^Iter) {
	if !api_ready || parent == nil || child == nil { return }
	api.message_iter_close_container(&parent.raw, &child.raw)
}

@(private = "file")
append_basic :: proc(it: ^Iter, t: Type, value: rawptr) -> bool {
	if !api_ready || it == nil { return false }
	return api.message_iter_append_basic(&it.raw, i32(t), value) != 0
}

// iter_append_string appends a D-Bus string ('s').
iter_append_string :: proc(it: ^Iter, s: string) -> bool {
	cs, buf := cstr(s); defer delete(buf)
	v := cs
	return append_basic(it, .String, &v)
}

// iter_append_object_path appends a D-Bus object path ('o').
iter_append_object_path :: proc(it: ^Iter, path: string) -> bool {
	cp, buf := cstr(path); defer delete(buf)
	v := cp
	return append_basic(it, .Object_Path, &v)
}

// iter_append_signature appends a D-Bus signature ('g').
iter_append_signature :: proc(it: ^Iter, sig: string) -> bool {
	cs, buf := cstr(sig); defer delete(buf)
	v := cs
	return append_basic(it, .Signature, &v)
}

// iter_append_uint32 appends a D-Bus UINT32 ('u').
iter_append_uint32 :: proc(it: ^Iter, v: u32) -> bool {
	x := v
	return append_basic(it, .Uint32, &x)
}

// iter_append_int32 appends a D-Bus INT32 ('i').
iter_append_int32 :: proc(it: ^Iter, v: i32) -> bool {
	x := v
	return append_basic(it, .Int32, &x)
}

// iter_append_uint64 appends a D-Bus UINT64 ('t').
iter_append_uint64 :: proc(it: ^Iter, v: u64) -> bool {
	x := v
	return append_basic(it, .Uint64, &x)
}

// iter_append_int64 appends a D-Bus INT64 ('x').
iter_append_int64 :: proc(it: ^Iter, v: i64) -> bool {
	x := v
	return append_basic(it, .Int64, &x)
}

// iter_append_bool appends a D-Bus BOOLEAN ('b').
iter_append_bool :: proc(it: ^Iter, v: bool) -> bool {
	x := u32(0)
	if v { x = 1 }
	return append_basic(it, .Boolean, &x)
}

// iter_append_byte appends a D-Bus BYTE ('y').
iter_append_byte :: proc(it: ^Iter, v: u8) -> bool {
	x := v
	return append_basic(it, .Byte, &x)
}

// iter_append_double appends a D-Bus DOUBLE ('d').
iter_append_double :: proc(it: ^Iter, v: f64) -> bool {
	x := v
	return append_basic(it, .Double, &x)
}

// --- iterator reading -------------------------------------------------------

// iter_init returns a read iterator over the message's top level.
iter_init :: proc(m: Message) -> (Iter, bool) {
	it: Iter
	if !api_ready || m.raw == nil { return it, false }
	if api.message_iter_init(m.raw, &it.raw) == 0 { return it, false }
	return it, true
}

// iter_arg_type returns the current argument's D-Bus type.
iter_arg_type :: proc(it: ^Iter) -> Type {
	if !api_ready || it == nil { return .Invalid }
	return Type(api.message_iter_get_arg_type(&it.raw))
}

// iter_next advances to the next argument; false at the end.
iter_next :: proc(it: ^Iter) -> bool {
	if !api_ready || it == nil { return false }
	return api.message_iter_next(&it.raw) != 0
}

// iter_recurse returns a child iterator into the current container.
iter_recurse :: proc(it: ^Iter) -> Iter {
	sub: Iter
	if !api_ready || it == nil { return sub }
	api.message_iter_recurse(&it.raw, &sub.raw)
	return sub
}

// iter_get_string reads the current STRING/OBJECT_PATH/SIGNATURE as a
// borrowed string valid while the message is alive.
iter_get_string :: proc(it: ^Iter) -> string {
	if !api_ready || it == nil { return "" }
	cs: cstring
	api.message_iter_get_basic(&it.raw, &cs)
	return cstr_to_string(cs)
}

// iter_get_object_path reads the current object path as a borrowed string.
iter_get_object_path :: proc(it: ^Iter) -> string { return iter_get_string(it) }

// iter_get_uint32 reads the current UINT32.
iter_get_uint32 :: proc(it: ^Iter) -> u32 {
	if !api_ready || it == nil { return 0 }
	x: u32
	api.message_iter_get_basic(&it.raw, &x)
	return x
}

// iter_get_int32 reads the current INT32.
iter_get_int32 :: proc(it: ^Iter) -> i32 {
	if !api_ready || it == nil { return 0 }
	x: i32
	api.message_iter_get_basic(&it.raw, &x)
	return x
}

// iter_get_uint64 reads the current UINT64.
iter_get_uint64 :: proc(it: ^Iter) -> u64 {
	if !api_ready || it == nil { return 0 }
	x: u64
	api.message_iter_get_basic(&it.raw, &x)
	return x
}

// iter_get_int64 reads the current INT64.
iter_get_int64 :: proc(it: ^Iter) -> i64 {
	if !api_ready || it == nil { return 0 }
	x: i64
	api.message_iter_get_basic(&it.raw, &x)
	return x
}

// iter_get_bool reads the current BOOLEAN.
iter_get_bool :: proc(it: ^Iter) -> bool {
	if !api_ready || it == nil { return false }
	x: u32
	api.message_iter_get_basic(&it.raw, &x)
	return x != 0
}

// iter_get_byte reads the current BYTE.
iter_get_byte :: proc(it: ^Iter) -> u8 {
	if !api_ready || it == nil { return 0 }
	x: u8
	api.message_iter_get_basic(&it.raw, &x)
	return x
}

// iter_get_double reads the current DOUBLE.
iter_get_double :: proc(it: ^Iter) -> f64 {
	if !api_ready || it == nil { return 0 }
	x: f64
	api.message_iter_get_basic(&it.raw, &x)
	return x
}

// --- shared reply / variant / dict-entry helpers ----------------------------

// reply_ok sends an empty method return for `call`.
reply_ok :: proc(conn: ^Connection, call: Message) {
	reply := message_new_method_return(call)
	if reply.raw == nil { return }
	_, _ = send(conn, reply)
	message_unref(reply)
}

// reply_error sends a D-Bus error reply for `call`.
reply_error :: proc(conn: ^Connection, call: Message, name, text: string) {
	reply := message_new_error(call, name, text)
	if reply.raw == nil { return }
	_, _ = send(conn, reply)
	message_unref(reply)
}

// reply_string sends a method return carrying a single STRING argument.
reply_string :: proc(conn: ^Connection, call: Message, val: string) {
	reply := message_new_method_return(call)
	if reply.raw == nil { return }
	defer message_unref(reply)
	it := iter_init_append(reply)
	_ = iter_append_string(&it, val)
	_, _ = send(conn, reply)
}

// reply_bool sends a method return carrying a single BOOLEAN argument.
reply_bool :: proc(conn: ^Connection, call: Message, val: bool) {
	reply := message_new_method_return(call)
	if reply.raw == nil { return }
	defer message_unref(reply)
	it := iter_init_append(reply)
	_ = iter_append_bool(&it, val)
	_, _ = send(conn, reply)
}

// reply_int32 sends a method return carrying a single INT32 argument.
reply_int32 :: proc(conn: ^Connection, call: Message, val: i32) {
	reply := message_new_method_return(call)
	if reply.raw == nil { return }
	defer message_unref(reply)
	it := iter_init_append(reply)
	_ = iter_append_int32(&it, val)
	_, _ = send(conn, reply)
}

// reply_uint32 sends a method return carrying a single UINT32 argument.
reply_uint32 :: proc(conn: ^Connection, call: Message, val: u32) {
	reply := message_new_method_return(call)
	if reply.raw == nil { return }
	defer message_unref(reply)
	it := iter_init_append(reply)
	_ = iter_append_uint32(&it, val)
	_, _ = send(conn, reply)
}

// reply_double sends a method return carrying a single DOUBLE argument.
reply_double :: proc(conn: ^Connection, call: Message, val: f64) {
	reply := message_new_method_return(call)
	if reply.raw == nil { return }
	defer message_unref(reply)
	it := iter_init_append(reply)
	_ = iter_append_double(&it, val)
	_, _ = send(conn, reply)
}

// iter_append_dict_string appends one `{s, v(s)}` dict entry into `arr`.
iter_append_dict_string :: proc(arr: ^Iter, key, val: string) {
	entry := iter_open_dict_entry(arr)
	_ = iter_append_string(&entry, key)
	v := iter_open_variant(&entry, "s")
	_ = iter_append_string(&v, val)
	iter_close(&entry, &v)
	iter_close(arr, &entry)
}

// iter_append_dict_bool appends one `{s, v(b)}` dict entry into `arr`.
iter_append_dict_bool :: proc(arr: ^Iter, key: string, val: bool) {
	entry := iter_open_dict_entry(arr)
	_ = iter_append_string(&entry, key)
	v := iter_open_variant(&entry, "b")
	_ = iter_append_bool(&v, val)
	iter_close(&entry, &v)
	iter_close(arr, &entry)
}

// iter_append_dict_int32 appends one `{s, v(i)}` dict entry into `arr`.
iter_append_dict_int32 :: proc(arr: ^Iter, key: string, val: i32) {
	entry := iter_open_dict_entry(arr)
	_ = iter_append_string(&entry, key)
	v := iter_open_variant(&entry, "i")
	_ = iter_append_int32(&v, val)
	iter_close(&entry, &v)
	iter_close(arr, &entry)
}
