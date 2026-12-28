package luau

// Lua caller source-location capture for Odin UI/widget metadata and generic
// bindings. Converts the current Luau stack frame into a stable
// `runtime.Source_Code_Location` instead of letting Odin's `#caller_location`
// default to the binding implementation site.

import "base:runtime"
import "core:c"
import "core:strings"

@(private = "file")
c_buf_to_string :: proc(buf: []u8) -> string {
	n := 0
	for n < len(buf) && buf[n] != 0 { n += 1 }
	return string(buf[:n])
}

@(private)
intern_location_string :: proc(rt: ^Runtime, s: string) -> string {
	if rt == nil || len(s) == 0 { return "" }
	for k in rt.loc_intern {
		if k == s { return k }
	}
	k := strings.clone(s, rt.allocator)
	rt.loc_intern[k] = true
	return k
}

// lua_caller_location captures the nearest Lua stack frame above the current C
// binding as an Odin `Source_Code_Location`. Returned strings are interned in
// `rt` so debug-node records stay valid across frames and reloads.
lua_caller_location :: proc(L: ^Lua_State, rt: ^Runtime) -> runtime.Source_Code_Location {
	if L == nil { return {} }
	src_buf: [512]u8
	name_buf: [256]u8
	line: c.int = 0
	ok := c_caller_location(
		L,
		&src_buf[0], c.size_t(len(src_buf)),
		&line,
		&name_buf[0], c.size_t(len(name_buf)),
	)
	if ok == 0 { return {} }
	src := c_buf_to_string(src_buf[:])
	name := c_buf_to_string(name_buf[:])
	runtime_ := rt
	if runtime_ == nil { runtime_ = get_runtime(L) }
	if len(name) == 0 {
		if runtime_ != nil && runtime_.active_mod != nil { name = runtime_.active_mod.name }
		if len(name) == 0 { name = "luau" }
	}
	return runtime.Source_Code_Location{
		file_path = intern_location_string(runtime_, src),
		line      = i32(line),
		column    = 0,
		procedure = intern_location_string(runtime_, name),
	}
}


@(private = "package")
lua_loc :: proc(L: ^Lua_State) -> runtime.Source_Code_Location {
	return lua_caller_location(L, get_runtime(L))
}
