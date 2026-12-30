package luau_std

import "core:c"
import "core:strings"
import luau "chiib:luau"
import pm "chiib:platform/mobile"
import ui "chiib:ui"

@(private = "file")
parse_safe_edges :: proc(L: ^luau.Lua_State, idx: c.int) -> pm.Safe_Edges {
	edges: pm.Safe_Edges
	if luau.type(L, idx) != luau.LUA_TTABLE { return edges }
	n := int(luau.objlen(L, idx))
	for i in 1 ..= n {
		luau.rawgeti(L, idx, c.int(i))
		if luau.type(L, -1) == luau.LUA_TSTRING {
			switch luau.stack_string(L, -1) {
			case "left":   edges |= {.Left}
			case "top":    edges |= {.Top}
			case "right":  edges |= {.Right}
			case "bottom": edges |= {.Bottom}
			}
		}
		luau.pop(L, 1)
	}
	return edges
}

@(private = "file")
l_mob_safe_area :: proc "c" (L: ^luau.Lua_State) -> c.int {
	context = luau.odin_context(L)
	_, ctx := luau.require_active_ui(L)
	if luau.gettop(L) < 2 || luau.type(L, 1) != luau.LUA_TTABLE || luau.type(L, 2) != luau.LUA_TFUNCTION {
		luau.raise(L, "platform.safe_area expects (opts, body)")
	}
	edges := pm.SAFE_ALL
	key: u64 = 0
	bg: ui.Packed_Color = 0
	if luau.getfield(L, 1, "edges") != luau.LUA_TNIL { edges = parse_safe_edges(L, -1) }
	luau.pop(L, 1)
	if luau.getfield(L, 1, "key") != luau.LUA_TNIL { key = luau.stack_key(L, -1, ctx) }
	luau.pop(L, 1)
	if luau.getfield(L, 1, "bg") == luau.LUA_TNUMBER { bg = ui.Packed_Color(u32(luau.tonumber(L, -1))) }
	luau.pop(L, 1)
	err_msg := ""
	if pm.safe_area_scope(ctx, edges, key, bg) {
		luau.pushvalue(L, 2)
		st := luau.pcall(L, 0, 0)
		if st != luau.LUA_OK {
			err_msg = strings.clone(luau.stack_string(L, -1), context.temp_allocator)
			luau.pop(L, 1)
		}
	}
	if err_msg != "" { luau.raise(L, err_msg) }
	return 0
}

@(private = "package")
install_mobile :: proc(rt: ^luau.Runtime, _: rawptr) {
	L := rt.L
	luau.createtable(L, 0, 2)
	luau.pushcclosure(L, l_mob_safe_area, "safe_area", 0)
	luau.setfield(L, -2, "safe_area")
	luau.setglobal(L, "platform")
}

// mobile returns a Module_Installer that mounts the `platform` global table
// (`safe_area`).
mobile :: proc() -> luau.Module_Installer {
	return luau.Module_Installer{install = install_mobile}
}
