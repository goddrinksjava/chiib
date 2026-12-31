package luau_std

// Opt-in Luau bindings for mounting, reloading, unmounting, rendering, and
// calling exports on sandboxed child namespaces (`luau.mount_namespace` etc.).
// Gated behind `"namespaces"` in `Sandbox.modules` so only trusted namespaces
// that are explicitly granted it can spawn or control child namespaces.

import "core:c"
import "core:mem"
import "core:strings"
import luau "chiib:luau"
import plug "chiib:plugin"

@(private = "file")
ns_read_string_array :: proc(L: ^luau.Lua_State, idx: c.int, al: mem.Allocator) -> []string {
	if luau.type(L, idx) != luau.LUA_TTABLE { return nil }
	t_idx := idx < 0 ? luau.gettop(L) + idx + 1 : idx
	n := int(luau.objlen(L, t_idx))
	if n <= 0 { return nil }
	out := make([dynamic]string, 0, n, al)
	for i in 1 ..= n {
		luau.rawgeti(L, t_idx, c.int(i))
		if luau.type(L, -1) == luau.LUA_TSTRING {
			append(&out, strings.clone(luau.stack_string(L, -1), al))
		}
		luau.pop(L, 1)
	}
	return out[:]
}

@(private = "file")
ns_read_scripts :: proc(L: ^luau.Lua_State, idx: c.int, al: mem.Allocator) -> ([]luau.Script_File, bool) {
	if luau.type(L, idx) != luau.LUA_TTABLE { return nil, false }
	t_idx := idx < 0 ? luau.gettop(L) + idx + 1 : idx
	out := make([dynamic]luau.Script_File, 0, 4, al)

	// Support both array form `{ { path = "a.luau", source = "..." }, ... }`
	// and map form `{ ["a.luau"] = "..." }`.
	n := int(luau.objlen(L, t_idx))
	if n > 0 {
		for i in 1 ..= n {
			luau.rawgeti(L, t_idx, c.int(i))
			if luau.type(L, -1) == luau.LUA_TTABLE {
				luau.getfield(L, -1, "name")
				if luau.type(L, -1) != luau.LUA_TSTRING {
					luau.pop(L, 1)
					luau.getfield(L, -1, "path")
				}
				name := luau.type(L, -1) == luau.LUA_TSTRING ? strings.clone(luau.stack_string(L, -1), al) : ""
				luau.pop(L, 1)
				luau.getfield(L, -1, "source")
				source := luau.type(L, -1) == luau.LUA_TSTRING ? strings.clone(luau.stack_string(L, -1), al) : ""
				luau.pop(L, 1)
				if len(name) > 0 {
					append(&out, luau.Script_File{name = name, source = source})
				}
			}
			luau.pop(L, 1)
		}
		return out[:], len(out) > 0
	}

	luau.pushnil(L)
	for luau.next(L, t_idx) != 0 {
		if luau.type(L, -2) == luau.LUA_TSTRING && luau.type(L, -1) == luau.LUA_TSTRING {
			append(&out, luau.Script_File{
				name   = strings.clone(luau.stack_string(L, -2), al),
				source = strings.clone(luau.stack_string(L, -1), al),
			})
		}
		luau.pop(L, 1)
	}
	return out[:], len(out) > 0
}

@(private = "file")
ns_read_storage_rules :: proc(L: ^luau.Lua_State, idx: c.int, al: mem.Allocator) -> []plug.Storage_Rule {
	if luau.type(L, idx) != luau.LUA_TTABLE { return nil }
	t_idx := idx < 0 ? luau.gettop(L) + idx + 1 : idx
	n := int(luau.objlen(L, t_idx))
	if n <= 0 { return nil }
	out := make([dynamic]plug.Storage_Rule, 0, n, al)
	for i in 1 ..= n {
		luau.rawgeti(L, t_idx, c.int(i))
		if luau.type(L, -1) == luau.LUA_TTABLE {
			luau.getfield(L, -1, "dir")
			if luau.type(L, -1) != luau.LUA_TSTRING {
				luau.pop(L, 1)
				luau.getfield(L, -1, "path")
			}
			dir := luau.type(L, -1) == luau.LUA_TSTRING ? strings.clone(luau.stack_string(L, -1), al) : ""
			luau.pop(L, 1)
			luau.getfield(L, -1, "access")
			acc_str := luau.type(L, -1) == luau.LUA_TSTRING ? luau.stack_string(L, -1) : ""
			luau.pop(L, 1)
			acc := plug.Storage_Access.Deny
			switch acc_str {
			case "read":       acc = .Read
			case "read_write": acc = .Read_Write
			case:              acc = .Deny
			}
			if len(dir) > 0 {
				append(&out, plug.Storage_Rule{dir = dir, access = acc})
			}
		}
		luau.pop(L, 1)
	}
	return out[:]
}

@(private = "file")
ns_read_policy :: proc(L: ^luau.Lua_State, idx: c.int, al: mem.Allocator) -> plug.Policy {
	p: plug.Policy
	if luau.type(L, idx) != luau.LUA_TTABLE { return p }
	t_idx := idx < 0 ? luau.gettop(L) + idx + 1 : idx

	luau.getfield(L, t_idx, "allow_all")
	if luau.type(L, -1) == luau.LUA_TBOOLEAN { p.allow_all = luau.toboolean(L, -1) != 0 }
	luau.pop(L, 1)

	luau.getfield(L, t_idx, "allowed_channels")
	p.allowed_channels = ns_read_string_array(L, -1, al)
	luau.pop(L, 1)

	luau.getfield(L, t_idx, "allowed_http_hosts")
	p.allowed_http_hosts = ns_read_string_array(L, -1, al)
	luau.pop(L, 1)

	luau.getfield(L, t_idx, "storage_namespace")
	if luau.type(L, -1) == luau.LUA_TSTRING { p.storage_namespace = strings.clone(luau.stack_string(L, -1), al) }
	luau.pop(L, 1)

	luau.getfield(L, t_idx, "storage_quota_bytes")
	if luau.type(L, -1) == luau.LUA_TNUMBER {
		v := luau.tonumber(L, -1)
		if v > 0 { p.storage_quota_bytes = u64(v) }
	}
	luau.pop(L, 1)

	luau.getfield(L, t_idx, "storage_rules")
	p.storage_rules = ns_read_storage_rules(L, -1, al)
	luau.pop(L, 1)

	luau.getfield(L, t_idx, "files_picker_only")
	if luau.type(L, -1) == luau.LUA_TBOOLEAN { p.files_picker_only = luau.toboolean(L, -1) != 0 }
	luau.pop(L, 1)

	luau.getfield(L, t_idx, "max_memory_bytes")
	if luau.type(L, -1) == luau.LUA_TNUMBER {
		v := luau.tonumber(L, -1)
		if v > 0 { p.max_memory_bytes = u64(v) }
	}
	luau.pop(L, 1)

	luau.getfield(L, t_idx, "frame_cpu_budget_us")
	if luau.type(L, -1) == luau.LUA_TNUMBER {
		v := luau.tonumber(L, -1)
		if v > 0 { p.frame_cpu_budget_us = u32(v) }
	}
	luau.pop(L, 1)

	luau.getfield(L, t_idx, "max_timers")
	if luau.type(L, -1) == luau.LUA_TNUMBER {
		v := luau.tonumber(L, -1)
		if v > 0 { p.max_timers = int(v) }
	}
	luau.pop(L, 1)

	return p
}

@(private = "file")
ns_read_sandbox :: proc(L: ^luau.Lua_State, idx: c.int, al: mem.Allocator) -> luau.Sandbox {
	s: luau.Sandbox
	if luau.type(L, idx) != luau.LUA_TTABLE { return s }
	t_idx := idx < 0 ? luau.gettop(L) + idx + 1 : idx

	luau.getfield(L, t_idx, "modules")
	s.modules = ns_read_string_array(L, -1, al)
	luau.pop(L, 1)

	luau.getfield(L, t_idx, "custom_procs")
	s.custom_procs = ns_read_string_array(L, -1, al)
	luau.pop(L, 1)

	luau.getfield(L, t_idx, "allow_all_procs")
	if luau.type(L, -1) == luau.LUA_TBOOLEAN { s.allow_all_procs = luau.toboolean(L, -1) != 0 }
	luau.pop(L, 1)

	luau.getfield(L, t_idx, "require")
	if luau.type(L, -1) == luau.LUA_TTABLE {
		r_idx := luau.gettop(L)
		luau.getfield(L, r_idx, "same_namespace")
		if luau.type(L, -1) == luau.LUA_TBOOLEAN { s.require.same_namespace = luau.toboolean(L, -1) != 0 }
		luau.pop(L, 1)

		luau.getfield(L, r_idx, "allow_namespaces")
		s.require.allow_namespaces = ns_read_string_array(L, -1, al)
		luau.pop(L, 1)

		luau.getfield(L, r_idx, "allow_modules")
		s.require.allow_modules = ns_read_string_array(L, -1, al)
		luau.pop(L, 1)
	}
	luau.pop(L, 1)

	luau.getfield(L, t_idx, "policy")
	s.policy = ns_read_policy(L, -1, al)
	luau.pop(L, 1)

	return s
}

@(private = "file")
l_ns_mount :: proc "c" (L: ^luau.Lua_State) -> c.int {
	context = luau.odin_context(L)
	rt := luau.runtime_from_lua(L)
	if rt == nil || luau.type(L, 1) != luau.LUA_TTABLE {
		luau.pushnil(L)
		luau.push_string(L, "invalid_arg")
		return 2
	}
	al := context.temp_allocator

	luau.getfield(L, 1, "name")
	name := luau.type(L, -1) == luau.LUA_TSTRING ? strings.clone(luau.stack_string(L, -1), al) : ""
	luau.pop(L, 1)

	luau.getfield(L, 1, "entry")
	entry := luau.type(L, -1) == luau.LUA_TSTRING ? strings.clone(luau.stack_string(L, -1), al) : ""
	luau.pop(L, 1)

	luau.getfield(L, 1, "scripts")
	scripts, sok := ns_read_scripts(L, -1, al)
	luau.pop(L, 1)
	if !sok {
		luau.pushnil(L)
		luau.push_string(L, "scripts table required")
		return 2
	}

	luau.getfield(L, 1, "sandbox")
	sb := ns_read_sandbox(L, -1, al)
	luau.pop(L, 1)

	ns_id, err := luau.mount_namespace(rt, luau.Namespace_Config{
		name    = name,
		entry   = entry,
		scripts = scripts,
		sandbox = sb,
	})
	if err.kind != .None {
		luau.pushnil(L)
		luau.push_string(L, len(err.message) > 0 ? err.message : "mount failed")
		return 2
	}
	luau.pushnumber(L, f64(ns_id))
	luau.pushnil(L)
	return 2
}

@(private = "file")
l_ns_reload :: proc "c" (L: ^luau.Lua_State) -> c.int {
	context = luau.odin_context(L)
	rt := luau.runtime_from_lua(L)
	if rt == nil || luau.type(L, 1) != luau.LUA_TNUMBER {
		luau.pushboolean(L, 0)
		luau.push_string(L, "invalid_arg")
		return 2
	}
	ns_id := luau.Namespace_Id(u32(luau.tonumber(L, 1)))
	scripts, sok := ns_read_scripts(L, 2, context.temp_allocator)
	if !sok {
		luau.pushboolean(L, 0)
		luau.push_string(L, "scripts table required")
		return 2
	}
	reset_state := luau.type(L, 3) == luau.LUA_TBOOLEAN && luau.toboolean(L, 3) != 0
	err := luau.reload_namespace(rt, ns_id, scripts, reset_state)
	if err.kind != .None {
		luau.pushboolean(L, 0)
		luau.push_string(L, len(err.message) > 0 ? err.message : "reload failed")
		return 2
	}
	luau.pushboolean(L, 1)
	luau.pushnil(L)
	return 2
}

@(private = "file")
l_ns_unmount :: proc "c" (L: ^luau.Lua_State) -> c.int {
	context = luau.odin_context(L)
	rt := luau.runtime_from_lua(L)
	if rt == nil || luau.type(L, 1) != luau.LUA_TNUMBER {
		luau.pushboolean(L, 0)
		return 1
	}
	ns_id := luau.Namespace_Id(u32(luau.tonumber(L, 1)))
	ok := luau.unmount_namespace(rt, ns_id)
	luau.pushboolean(L, ok ? 1 : 0)
	return 1
}

@(private = "file")
l_ns_render :: proc "c" (L: ^luau.Lua_State) -> c.int {
	context = luau.odin_context(L)
	rt, ctx := luau.require_active_ui(L)
	if rt == nil || ctx == nil || luau.type(L, 1) != luau.LUA_TNUMBER {
		luau.pushboolean(L, 0)
		luau.push_string(L, "invalid_arg")
		return 2
	}
	ns_id := luau.Namespace_Id(u32(luau.tonumber(L, 1)))
	err := luau.render_namespace(rt, ctx, ns_id, .Return)
	if err.kind != .None {
		luau.pushboolean(L, 0)
		luau.push_string(L, len(err.message) > 0 ? err.message : "render failed")
		return 2
	}
	luau.pushboolean(L, 1)
	luau.pushnil(L)
	return 2
}

@(private = "file")
ns_call_impl :: proc(L: ^luau.Lua_State, with_ui: bool) -> c.int {
	rt := luau.runtime_from_lua(L)
	if rt == nil || luau.type(L, 1) != luau.LUA_TNUMBER ||
	   luau.type(L, 2) != luau.LUA_TSTRING || luau.type(L, 3) != luau.LUA_TSTRING {
		luau.pushnil(L)
		luau.push_string(L, "invalid_arg")
		return 2
	}
	ns_id := luau.Namespace_Id(u32(luau.tonumber(L, 1)))
	mod_path := luau.stack_string(L, 2)
	export_name := luau.stack_string(L, 3)

	al := context.temp_allocator
	args: []plug.Value
	if luau.type(L, 4) == luau.LUA_TTABLE {
		n := int(luau.objlen(L, 4))
		if n > 0 {
			args = make([]plug.Value, n, al)
			for i in 0 ..< n {
				luau.rawgeti(L, 4, c.int(i + 1))
				args[i] = luau.to_plugin_value(L, -1, al)
				luau.pop(L, 1)
			}
		}
	}

	res: plug.Value
	err: luau.Error
	if with_ui {
		_, ctx := luau.require_active_ui(L)
		res, err = luau.call_export_with_ctx(rt, ctx, ns_id, mod_path, export_name, args, al)
	} else {
		res, err = luau.call_export(rt, ns_id, mod_path, export_name, args, al)
	}
	if err.kind != .None {
		luau.pushnil(L)
		luau.push_string(L, len(err.message) > 0 ? err.message : "call failed")
		return 2
	}
	luau.push_plugin_value(L, res)
	luau.pushnil(L)
	return 2
}

@(private = "file")
l_ns_call :: proc "c" (L: ^luau.Lua_State) -> c.int {
	context = luau.odin_context(L)
	return ns_call_impl(L, false)
}

@(private = "file")
l_ns_call_ui :: proc "c" (L: ^luau.Lua_State) -> c.int {
	context = luau.odin_context(L)
	return ns_call_impl(L, true)
}

@(private = "package")
install_namespaces :: proc(rt: ^luau.Runtime, user: rawptr) {
	_ = user
	L := rt.L
	luau.createtable(L, 0, 6)
	luau.pushcclosure(L, l_ns_mount, "mount", 0)
	luau.setfield(L, -2, "mount")

	luau.pushcclosure(L, l_ns_reload, "reload", 0)
	luau.setfield(L, -2, "reload")

	luau.pushcclosure(L, l_ns_unmount, "unmount", 0)
	luau.setfield(L, -2, "unmount")

	luau.pushcclosure(L, l_ns_render, "render", 0)
	luau.setfield(L, -2, "render")

	luau.pushcclosure(L, l_ns_call, "call", 0)
	luau.setfield(L, -2, "call")

	luau.pushcclosure(L, l_ns_call_ui, "call_ui", 0)
	luau.setfield(L, -2, "call_ui")

	luau.setglobal(L, "namespaces")
}

// namespaces returns a Module_Installer that mounts the `namespaces` global
// table (`mount`, `reload`, `unmount`, `render`, `call`, `call_ui`). Gated
// behind `"namespaces"` in `Sandbox.modules` so child namespaces mounted
// without `"namespaces"` cannot spawn or manage other namespaces.
namespaces :: proc() -> luau.Module_Installer {
	return luau.Module_Installer{
		install = install_namespaces,
	}
}
