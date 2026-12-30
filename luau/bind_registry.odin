package luau

// Generic dynamic binding adapter: mounts every module in `chiib:bindings.Registry`
// as a Luau table of procedures and scopes.
//
// Typed bindings (`fast_io == true`) use `bind.Host_IO` to read arguments
// directly from the Luau stack (with lazy `Table_Reader` struct decoding) and
// push return values directly onto the Luau return stack — zero `[]plug.Value`
// or `map[string]plug.Value` allocations. Manual `add_proc_module` handlers
// continue to receive boxed `[]plug.Value` args.

import "base:runtime"
import "core:c"
import "core:mem"
import "core:strings"
import bind "chiib:bindings"
import plug "chiib:plugin"
import ui "chiib:ui"

@(private = "file")
luau_io_arg_kind :: proc(u: rawptr, idx: int) -> bind.Value_Kind {
	L := cast(^Lua_State)u
	switch type(L, c.int(idx + 1)) {
	case LUA_TNIL, LUA_TNONE: return .Nil
	case LUA_TBOOLEAN:        return .Bool
	case LUA_TNUMBER:         return .Number
	case LUA_TSTRING:         return .String
	case LUA_TTABLE:          return .Table
	}
	return .Other
}

@(private = "file")
luau_io_arg_bool :: proc(u: rawptr, idx: int) -> (bool, bool) {
	L := cast(^Lua_State)u
	s := c.int(idx + 1)
	if type(L, s) != LUA_TBOOLEAN { return false, false }
	return toboolean(L, s) != 0, true
}

@(private = "file")
luau_io_arg_i64 :: proc(u: rawptr, idx: int) -> (i64, bool) {
	L := cast(^Lua_State)u
	s := c.int(idx + 1)
	if type(L, s) != LUA_TNUMBER { return 0, false }
	return i64(tonumber(L, s)), true
}

@(private = "file")
luau_io_arg_f64 :: proc(u: rawptr, idx: int) -> (f64, bool) {
	L := cast(^Lua_State)u
	s := c.int(idx + 1)
	if type(L, s) != LUA_TNUMBER { return 0, false }
	return tonumber(L, s), true
}

@(private = "file")
luau_io_arg_string :: proc(u: rawptr, idx: int) -> (string, bool) {
	L := cast(^Lua_State)u
	s := c.int(idx + 1)
	if type(L, s) != LUA_TSTRING { return "", false }
	return lua_to_str(L, s), true
}

@(private = "file")
luau_io_arg_bytes :: proc(u: rawptr, idx: int) -> ([]u8, bool) {
	L := cast(^Lua_State)u
	s := c.int(idx + 1)
	if type(L, s) == LUA_TSTRING {
		str := lua_to_str(L, s)
		return transmute([]u8)str, true
	}
	return nil, false
}

@(private = "file")
luau_io_arg_table :: proc(u: rawptr, idx: int) -> (bind.Table_Reader, int, bool) {
	L := cast(^Lua_State)u
	s := c.int(idx + 1)
	if type(L, s) != LUA_TTABLE { return {}, 0, false }
	return luau_table_reader(L), int(s), true
}

@(private = "file")
luau_io_arg_array_len :: proc(u: rawptr, idx: int) -> (int, bool) {
	L := cast(^Lua_State)u
	s := c.int(idx + 1)
	if type(L, s) != LUA_TTABLE { return 0, false }
	return int(objlen(L, s)), true
}

@(private = "file")
luau_io_arg_array_str :: proc(u: rawptr, arr_idx: int, elem_idx: int) -> (string, bool) {
	L := cast(^Lua_State)u
	rawgeti(L, c.int(arr_idx + 1), c.int(elem_idx + 1))
	defer lua_pop(L, 1)
	if type(L, -1) != LUA_TSTRING { return "", false }
	return strings.clone(lua_to_str(L, -1), context.temp_allocator), true
}

@(private = "file")
luau_io_arg_array_f64 :: proc(u: rawptr, arr_idx: int, elem_idx: int) -> (f64, bool) {
	L := cast(^Lua_State)u
	rawgeti(L, c.int(arr_idx + 1), c.int(elem_idx + 1))
	defer lua_pop(L, 1)
	if type(L, -1) != LUA_TNUMBER { return 0, false }
	return tonumber(L, -1), true
}

@(private = "file")
luau_io_arg_array_fill :: proc(
	u: rawptr,
	arr_idx: int,
	elem_idx: int,
	cache: ^bind.Reflect_Cache,
	ctx: ^ui.Context,
	dst: rawptr,
	ti: ^runtime.Type_Info,
) -> bool {
	L := cast(^Lua_State)u
	rawgeti(L, c.int(arr_idx + 1), c.int(elem_idx + 1))
	defer lua_pop(L, 1)
	if type(L, -1) != LUA_TTABLE { return false }
	r := luau_table_reader(L)
	bind.fill_struct_by_type(cache, &r, int(lua_absindex(L, -1)), ctx, dst, ti)
	return true
}

@(private = "file")
luau_io_arg_is_fn :: proc(u: rawptr, idx: int) -> bool {
	L := cast(^Lua_State)u
	return type(L, c.int(idx + 1)) == LUA_TFUNCTION
}

@(private = "file")
luau_io_call_body :: proc(u: rawptr, fn_idx: int) -> (bool, string) {
	L := cast(^Lua_State)u
	pushvalue(L, c.int(fn_idx + 1))
	if pcall(L, 0, 0) != LUA_OK {
		msg := strings.clone(lua_to_str(L, -1), context.temp_allocator)
		lua_pop(L, 1)
		return false, msg
	}
	return true, ""
}

@(private = "file")
luau_io_arg_field_fn :: proc(u: rawptr, table_idx: int, field: string) -> (int, bool, bool) {
	L := cast(^Lua_State)u
	cfield := strings.clone_to_cstring(field, context.temp_allocator)
	ft := getfield(L, c.int(table_idx + 1), cfield)
	if ft == LUA_TNIL {
		lua_pop(L, 1)
		return 0, false, true
	}
	if ft != LUA_TFUNCTION {
		lua_pop(L, 1)
		return 0, true, false
	}
	return int(gettop(L)), true, true
}

@(private = "file")
luau_io_release_fn :: proc(u: rawptr, fn_handle: int) {
	_ = fn_handle
	lua_pop(cast(^Lua_State)u, 1)
}

@(private = "file")
luau_io_call_text_filter :: proc(u: rawptr, fn_handle: int, old_text: string, proposed: ^[dynamic]u8) -> (bool, string) {
	L := cast(^Lua_State)u
	pushvalue(L, c.int(fn_handle))
	lua_push_str(L, old_text)
	lua_push_str(L, string(proposed[:]))
	if pcall(L, 2, 1) != LUA_OK {
		msg := strings.clone(lua_to_str(L, -1), context.temp_allocator)
		lua_pop(L, 1)
		return false, msg
	}
	ok := true
	switch type(L, -1) {
	case LUA_TNIL:
		ok = false
	case LUA_TBOOLEAN:
		ok = toboolean(L, -1) != 0
	case LUA_TSTRING:
		s := lua_to_str(L, -1)
		clear(proposed)
		append(proposed, ..transmute([]u8)s)
		ok = true
	}
	lua_pop(L, 1)
	return ok, ""
}

@(private = "file")
luau_io_arg_value :: proc(u: rawptr, idx: int, al: mem.Allocator) -> plug.Value {
	L := cast(^Lua_State)u
	return to_plugin_value(L, c.int(idx + 1), al)
}

@(private = "file")
luau_io_push_nil :: proc(u: rawptr) { pushnil(cast(^Lua_State)u) }

@(private = "file")
luau_io_push_bool :: proc(u: rawptr, v: bool) { pushboolean(cast(^Lua_State)u, v ? 1 : 0) }

@(private = "file")
luau_io_push_i64 :: proc(u: rawptr, v: i64) { pushinteger(cast(^Lua_State)u, v) }

@(private = "file")
luau_io_push_f64 :: proc(u: rawptr, v: f64) { pushnumber(cast(^Lua_State)u, v) }

@(private = "file")
luau_io_push_string :: proc(u: rawptr, v: string) { lua_push_str(cast(^Lua_State)u, v) }

@(private = "file")
luau_io_push_bytes :: proc(u: rawptr, v: []u8) {
	L := cast(^Lua_State)u
	if len(v) == 0 {
		pushlstring(L, nil, 0)
		return
	}
	pushlstring(L, raw_data(v), c.size_t(len(v)))
}

@(private = "file")
luau_io_push_value :: proc(u: rawptr, v: plug.Value) { push_plugin_value(cast(^Lua_State)u, v) }

@(private = "file")
luau_io_call_fn :: proc(u: rawptr, fn_idx: int, nargs: int, nrets: int) -> (bool, string) {
	L := cast(^Lua_State)u
	_ = fn_idx
	if pcall(L, c.int(nargs), c.int(nrets)) != LUA_OK {
		msg := strings.clone(lua_to_str(L, -1), context.temp_allocator)
		lua_pop(L, 1)
		return false, msg
	}
	return true, ""
}

@(private = "file")
luau_io_call_fn_2i :: proc(u: rawptr, fn_idx: int, a: i64, b: i64) -> (bool, string) {
	L := cast(^Lua_State)u
	pushvalue(L, c.int(fn_idx + 1))
	pushinteger(L, a)
	pushinteger(L, b)
	if pcall(L, 2, 0) != LUA_OK {
		msg := strings.clone(lua_to_str(L, -1), context.temp_allocator)
		lua_pop(L, 1)
		return false, msg
	}
	return true, ""
}

@(private = "file")
luau_host_io :: proc(L: ^Lua_State, argc: int) -> bind.Host_IO {
	return bind.Host_IO{
		user        = L,
		argc        = argc,
		index_base  = 1,
		arg_kind    = luau_io_arg_kind,
		arg_bool    = luau_io_arg_bool,
		arg_i64     = luau_io_arg_i64,
		arg_f64     = luau_io_arg_f64,
		arg_string  = luau_io_arg_string,
		arg_bytes   = luau_io_arg_bytes,
		arg_table        = luau_io_arg_table,
		arg_array_len    = luau_io_arg_array_len,
		arg_array_str    = luau_io_arg_array_str,
		arg_array_f64    = luau_io_arg_array_f64,
		arg_array_fill   = luau_io_arg_array_fill,
		arg_value        = luau_io_arg_value,
		push_nil         = luau_io_push_nil,
		push_bool        = luau_io_push_bool,
		push_i64         = luau_io_push_i64,
		push_f64         = luau_io_push_f64,
		push_string      = luau_io_push_string,
		push_bytes       = luau_io_push_bytes,
		push_value       = luau_io_push_value,
		arg_is_fn        = luau_io_arg_is_fn,
		call_body        = luau_io_call_body,
		arg_field_fn     = luau_io_arg_field_fn,
		release_fn       = luau_io_release_fn,
		call_text_filter = luau_io_call_text_filter,
		call_fn          = luau_io_call_fn,
		call_fn_2i       = luau_io_call_fn_2i,
	}
}

@(private = "file")
l_registry_proc :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	rt := get_runtime(L)
	entry := cast(^bind.Proc)(touserdata(L, upvalueindex(1)))
	if rt == nil || entry == nil || entry.handler == nil {
		lua_raise(L, "binding procedure unavailable")
	}
	nargs := int(gettop(L))
	if entry.fast_io {
		io := luau_host_io(L, nargs)
		call := bind.Call{
			ctx        = rt.active_ctx,
			state      = &rt.states,
			cache      = &rt.states.reflect,
			allocator  = context.temp_allocator,
			registry   = rt.bindings,
			module     = entry.module,
			proc_entry = entry,
			io         = &io,
			user       = entry.user != nil ? entry.user : (entry.module != nil ? entry.module.user : nil),
			loc        = lua_caller_location(L, rt),
		}
		_, err := entry.handler(&call, nil, entry.call_user)
		if len(err.message) > 0 {
			lua_raise(L, err.message)
		}
		return c.int(io.ret_count)
	}
	args := make([]plug.Value, max(nargs, 0), context.temp_allocator)
	for i in 0 ..< nargs {
		args[i] = to_plugin_value(L, c.int(i + 1), context.temp_allocator)
	}
	call := bind.Call{
		ctx        = rt.active_ctx,
		state      = &rt.states,
		cache      = &rt.states.reflect,
		allocator  = context.temp_allocator,
		registry   = rt.bindings,
		module     = entry.module,
		proc_entry = entry,
		args       = args,
		user       = entry.user != nil ? entry.user : (entry.module != nil ? entry.module.user : nil),
		loc        = lua_caller_location(L, rt),
	}
	results, err := entry.handler(&call, args, entry.call_user)
	if len(err.message) > 0 {
		lua_raise(L, err.message)
	}
	for r in results {
		push_plugin_value(L, r)
	}
	return c.int(len(results))
}

@(private = "file")
l_registry_scope :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	rt := get_runtime(L)
	scope := cast(^bind.Scope_Proc)(touserdata(L, upvalueindex(1)))
	if rt == nil || scope == nil || scope.open_handler == nil || scope.close_handler == nil {
		lua_raise(L, "scope procedure unavailable")
	}
	nargs := int(gettop(L))
	body_idx: c.int = 0
	if nargs >= 1 && type(L, c.int(nargs)) == LUA_TFUNCTION {
		body_idx = c.int(nargs)
		nargs -= 1
	}

	if scope.fast_io && scope.mode == .Deferred_In {
		io := luau_host_io(L, nargs)
		call := bind.Call{
			ctx       = rt.active_ctx,
			state     = &rt.states,
			cache     = &rt.states.reflect,
			allocator = context.temp_allocator,
			registry  = rt.bindings,
			module    = scope.module,
			io        = &io,
			user      = scope.user,
			loc       = lua_caller_location(L, rt),
		}
		_, err := scope.open_handler(&call, nil, scope.open_holder)
		if len(err.message) > 0 { lua_raise(L, err.message) }
		if io.ret_count > 0 {
			lua_pop(L, c.int(io.ret_count))
			io.ret_count = 0
		}
		body_err := ""
		if body_idx != 0 {
			pushvalue(L, body_idx)
			if pcall(L, 0, 0) != LUA_OK {
				body_err = strings.clone(lua_to_str(L, -1), context.temp_allocator)
				lua_pop(L, 1)
			}
		}
		call.loc = lua_caller_location(L, rt)
		_, cerr := scope.close_handler(&call, nil, scope.close_holder)
		if io.ret_count > 0 { lua_pop(L, c.int(io.ret_count)) }
		if body_err != "" { lua_raise(L, body_err) }
		if len(cerr.message) > 0 { lua_raise(L, cerr.message) }
		return 0
	}

	args := make([]plug.Value, max(nargs, 0), context.temp_allocator)
	for i in 0 ..< nargs {
		args[i] = to_plugin_value(L, c.int(i + 1), context.temp_allocator)
	}
	call := bind.Call{
		ctx       = rt.active_ctx,
		state     = &rt.states,
		cache     = &rt.states.reflect,
		allocator = context.temp_allocator,
		registry  = rt.bindings,
		module    = scope.module,
		args      = args,
		user      = scope.user,
		loc       = lua_caller_location(L, rt),
	}
	open_res, err := scope.open_handler(&call, args, scope.open_holder)
	if len(err.message) > 0 { lua_raise(L, err.message) }

	run_body := true
	if scope.mode == .Deferred_In_Out && len(open_res) > 0 {
		if b, ok := open_res[0].(bool); ok && !b { run_body = false }
	}
	body_err := ""
	if run_body && body_idx != 0 {
		pushvalue(L, body_idx)
		st := pcall(L, 0, 0)
		if st != LUA_OK {
			body_err = strings.clone(lua_to_str(L, -1), context.temp_allocator)
			lua_pop(L, 1)
		}
	}
	close_args := args
	if scope.mode == .Deferred_In_Out && len(open_res) > 0 {
		close_args = make([]plug.Value, len(args) + len(open_res), context.temp_allocator)
		copy(close_args, args)
		for r, i in open_res { close_args[len(args) + i] = r }
	}
	call.args = close_args
	call.loc = lua_caller_location(L, rt)
	_, cerr := scope.close_handler(&call, close_args, scope.close_holder)
	if body_err != "" { lua_raise(L, body_err) }
	if len(cerr.message) > 0 { lua_raise(L, cerr.message) }
	return 0
}

@(private)
mount_binding_module_into_table :: proc(L: ^Lua_State, mod: ^bind.Module) {
	if L == nil || mod == nil { return }
	for val in mod.values {
		cname := strings.clone_to_cstring(val.name, context.temp_allocator)
		push_plugin_value(L, val.value)
		setfield(L, -2, cname)
	}
	for p in mod.procs {
		cname := strings.clone_to_cstring(p.name, context.temp_allocator)
		pushlightuserdata(L, rawptr(p))
		pushcclosure(L, l_registry_proc, cname, 1)
		setfield(L, -2, cname)
	}
	for sc in mod.scopes {
		cname := strings.clone_to_cstring(sc.name, context.temp_allocator)
		pushlightuserdata(L, rawptr(sc))
		pushcclosure(L, l_registry_scope, cname, 1)
		setfield(L, -2, cname)
	}
}

// mount_binding_module mounts `mod` as a global Luau table named `mod.name`.
// Must be called during `init` (via a `Module_Installer`), before `sandbox`.
mount_binding_module :: proc(rt: ^Runtime, mod: ^bind.Module) {
	if rt == nil || rt.L == nil || mod == nil { return }
	L := rt.L
	createtable(L, 0, c.int(len(mod.procs) + len(mod.scopes) + len(mod.values)))
	mount_binding_module_into_table(L, mod)
	mname := strings.clone_to_cstring(mod.name, context.temp_allocator)
	setglobal(L, mname)
}

@(private)
register_binding_modules :: proc(rt: ^Runtime) {
	if rt == nil || rt.L == nil || rt.bindings == nil { return }
	L := rt.L
	for mod in rt.bindings.modules {
		if mod == nil { continue }
		createtable(L, 0, c.int(len(mod.procs) + len(mod.values)))
		mount_binding_module_into_table(L, mod)
		setreadonly(L, -1, 1)
		mname := strings.clone_to_cstring(mod.name, context.temp_allocator)
		setglobal(L, mname)
	}
}
