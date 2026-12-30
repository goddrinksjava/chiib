package luau

import "core:c"
import "core:strings"
import bind "chiib:bindings"
import bind_m3 "chiib:bindings/material3"
import ui "chiib:ui"
import pm "chiib:platform/mobile"

@(private = "file")
register_fn :: proc(L: ^Lua_State, name: cstring, fn: Lua_CFunction) {
	pushcclosure(L, fn, name, 0)
	setfield(L, -2, name)
}

@(private = "file")
parse_safe_edges :: proc(L: ^Lua_State, idx: c.int) -> pm.Safe_Edges {
	edges: pm.Safe_Edges
	if type(L, idx) != LUA_TTABLE { return edges }
	n := int(objlen(L, idx))
	for i in 1 ..= n {
		rawgeti(L, idx, c.int(i))
		if type(L, -1) == LUA_TSTRING {
			switch lua_to_str(L, -1) {
			case "left":   edges |= {.Left}
			case "top":    edges |= {.Top}
			case "right":  edges |= {.Right}
			case "bottom": edges |= {.Bottom}
			}
		}
		lua_pop(L, 1)
	}
	return edges
}

@(private = "file")
l_mob_safe_area :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	_, ctx := require_active_ctx(L)
	if gettop(L) < 2 || type(L, 1) != LUA_TTABLE || type(L, 2) != LUA_TFUNCTION {
		lua_raise(L, "platform.safe_area expects (opts, body)")
	}
	edges := pm.SAFE_ALL
	key: u64 = 0
	bg: ui.Packed_Color = 0
	if getfield(L, 1, "edges") != LUA_TNIL { edges = parse_safe_edges(L, -1) }
	lua_pop(L, 1)
	if getfield(L, 1, "key") != LUA_TNIL { key = lua_key(L, -1, ctx) }
	lua_pop(L, 1)
	if getfield(L, 1, "bg") == LUA_TNUMBER { bg = ui.Packed_Color(u32(tonumber(L, -1))) }
	lua_pop(L, 1)
	err_msg := ""
	if pm.safe_area_scope(ctx, edges, key, bg) {
		pushvalue(L, 2)
		st := pcall(L, 0, 0)
		if st != LUA_OK {
			err_msg = strings.clone(lua_to_str(L, -1), context.temp_allocator)
			lua_pop(L, 1)
		}
	}
	if err_msg != "" { lua_raise(L, err_msg) }
	return 0
}

@(private = "file")
l_mob_nav_step :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	rt, ctx := require_active_ctx(L)
	route, _, _ := pm.nav_stack_step(ctx, &rt.mob_nav)
	lua_push_str(L, route)
	pushinteger(L, i64(len(rt.mob_nav.entries)))
	pushboolean(L, pm.nav_can_pop(&rt.mob_nav) ? 1 : 0)
	return 3
}

@(private = "file")
l_mob_nav_push :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	rt, _ := require_active_ctx(L)
	id := pm.nav_push(&rt.mob_nav, lua_to_str(L, 1))
	pushboolean(L, id != 0 ? 1 : 0)
	return 1
}

@(private = "file")
l_mob_nav_pop :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	rt, _ := require_active_ctx(L)
	ok := pm.nav_pop(&rt.mob_nav)
	pushboolean(L, ok ? 1 : 0)
	return 1
}

@(private)
register_material3_bindings :: proc(rt: ^Runtime) {
	L := rt.L
	mod := bind.register_module(&rt.builtin_bindings, "material3")
	bind_m3.register(mod)
	createtable(L, 0, c.int(len(mod.procs) + len(mod.scopes)))
	mount_binding_module_into_table(L, mod)
	setglobal(L, "material3")
	register_platform_mobile_bindings(L)
}

@(private = "file")
register_platform_mobile_bindings :: proc(L: ^Lua_State) {
	createtable(L, 0, 6)
	register_fn(L, "safe_area", l_mob_safe_area)
	register_fn(L, "nav_step", l_mob_nav_step)
	register_fn(L, "nav_push", l_mob_nav_push)
	register_fn(L, "nav_pop", l_mob_nav_pop)
	setglobal(L, "platform")
}
