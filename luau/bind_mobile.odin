package luau

import "core:c"
import "core:strings"
import bind "chiib:bindings"
import ui "chiib:ui"
import mob "chiib:widgets/mobile"

@(private = "file")
register_fn :: proc(L: ^Lua_State, name: cstring, fn: Lua_CFunction) {
	pushcclosure(L, fn, name, 0)
	setfield(L, -2, name)
}

@(private = "file")
l_mob_safe_area :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	_, ctx := require_active_ctx(L)
	body_idx: c.int = 1
	if gettop(L) >= 2 && type(L, 2) == LUA_TFUNCTION { body_idx = 2 }
	if mob.safe_area_scope(ctx) {
		if type(L, body_idx) == LUA_TFUNCTION {
			pushvalue(L, body_idx)
			st := pcall(L, 0, 0)
			if st != LUA_OK {
				msg := strings.clone(lua_to_str(L, -1), context.temp_allocator)
				lua_pop(L, 1)
				lua_raise(L, msg)
			}
		}
	}
	return 0
}

@(private = "file")
l_mob_top_bar :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	_, ctx := require_active_ctx(L)
	k := ui.key(ctx, lua_to_str(L, 1))
	title := lua_to_str(L, 2)
	opts: mob.Top_Bar_Opts
	if gettop(L) >= 3 && type(L, 3) == LUA_TTABLE { fill_from_luau(L, 3, ctx, &opts) }
	back := mob.top_bar(ctx, k, title, opts)
	pushboolean(L, back ? 1 : 0)
	return 1
}

@(private = "file")
parse_nav_items :: proc(L: ^Lua_State, idx: c.int, ctx: ^ui.Context) -> []mob.Bottom_Nav_Item {
	if type(L, idx) != LUA_TTABLE { return nil }
	n := int(objlen(L, idx))
	items := make([]mob.Bottom_Nav_Item, n, ui.frame_allocator(ctx))
	for i in 1 ..= n {
		rawgeti(L, idx, c.int(i))
		if type(L, -1) == LUA_TSTRING {
			items[i-1].label = strings.clone(lua_to_str(L, -1), ui.frame_allocator(ctx))
		} else if type(L, -1) == LUA_TTABLE {
			fill_from_luau(L, -1, ctx, &items[i-1])
		}
		lua_pop(L, 1)
	}
	return items
}

@(private = "file")
l_mob_bottom_bar :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	_, ctx := require_active_ctx(L)
	k := ui.key(ctx, lua_to_str(L, 1))
	items := parse_nav_items(L, 2, ctx)
	active := i32(tonumber(L, 3)) - 1 // 1-indexed in Luau
	changed := mob.bottom_bar(ctx, k, items, &active)
	pushinteger(L, i64(active + 1))
	pushboolean(L, changed ? 1 : 0)
	return 2
}

@(private = "file")
l_mob_nav_rail :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	_, ctx := require_active_ctx(L)
	k := ui.key(ctx, lua_to_str(L, 1))
	items := parse_nav_items(L, 2, ctx)
	active := i32(tonumber(L, 3)) - 1
	changed := mob.nav_rail(ctx, k, items, &active)
	pushinteger(L, i64(active + 1))
	pushboolean(L, changed ? 1 : 0)
	return 2
}

@(private = "file")
l_mob_fab :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	_, ctx := require_active_ctx(L)
	k := ui.key(ctx, lua_to_str(L, 1))
	opts := mob.Fab_Opts{icon = "+"}
	if gettop(L) >= 2 && type(L, 2) == LUA_TTABLE { fill_from_luau(L, 2, ctx, &opts) }
	clicked := mob.fab(ctx, k, opts)
	pushboolean(L, clicked ? 1 : 0)
	return 1
}

@(private = "file")
l_mob_list_tile :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	_, ctx := require_active_ctx(L)
	k := ui.key(ctx, lua_to_str(L, 1))
	opts: mob.List_Tile_Opts
	if type(L, 2) == LUA_TTABLE {
		fill_from_luau(L, 2, ctx, &opts)
	} else {
		opts.title = strings.clone(lua_to_str(L, 2), ui.frame_allocator(ctx))
	}
	clicked := mob.list_tile(ctx, k, opts)
	pushboolean(L, clicked ? 1 : 0)
	return 1
}

@(private = "file")
l_mob_segmented :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	_, ctx := require_active_ctx(L)
	k := ui.key(ctx, lua_to_str(L, 1))
	if type(L, 2) != LUA_TTABLE { lua_raise(L, "mobile.segmented expects array of labels") }
	n := int(objlen(L, 2))
	labels := make([]string, n, ui.frame_allocator(ctx))
	for i in 1 ..= n {
		rawgeti(L, 2, c.int(i))
		labels[i-1] = strings.clone(lua_to_str(L, -1), ui.frame_allocator(ctx))
		lua_pop(L, 1)
	}
	sel := i32(tonumber(L, 3)) - 1
	changed := mob.segmented_buttons(ctx, k, labels, &sel)
	pushinteger(L, i64(sel + 1))
	pushboolean(L, changed ? 1 : 0)
	return 2
}

@(private = "file")
l_mob_picker :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	rt, ctx := require_active_ctx(L)
	k := ui.key(ctx, lua_to_str(L, 1))
	if type(L, 2) != LUA_TTABLE { lua_raise(L, "mobile.picker expects array of strings") }
	n := int(objlen(L, 2))
	opts := make([]string, n, ui.frame_allocator(ctx))
	for i in 1 ..= n {
		rawgeti(L, 2, c.int(i))
		opts[i-1] = strings.clone(lua_to_str(L, -1), ui.frame_allocator(ctx))
		lua_pop(L, 1)
	}
	sel := i32(tonumber(L, 3)) - 1
	rows := gettop(L) >= 4 && type(L, 4) == LUA_TNUMBER ? int(tonumber(L, 4)) : 5
	sc := bind.scroll_state(&rt.states, k)
	changed := mob.picker(ctx, k, opts, &sel, sc, rows)
	pushinteger(L, i64(sel + 1))
	pushboolean(L, changed ? 1 : 0)
	return 2
}

@(private = "file")
l_mob_bottom_sheet :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	rt, ctx := require_active_ctx(L)
	k := ui.key(ctx, lua_to_str(L, 1))
	want_open := toboolean(L, 2) != 0
	if _, ok := rt.mob_sheets[k]; !ok { rt.mob_sheets[k] = {} }
	st := &rt.mob_sheets[k]
	st.open = want_open
	dismissed := false
	if mob.bottom_sheet_scope(ctx, k, st, &dismissed) {
		if gettop(L) >= 3 && type(L, 3) == LUA_TFUNCTION {
			pushvalue(L, 3)
			status := pcall(L, 0, 0)
			if status != LUA_OK {
				msg := strings.clone(lua_to_str(L, -1), context.temp_allocator)
				lua_pop(L, 1)
				lua_raise(L, msg)
			}
		}
	}
	pushboolean(L, st.open ? 1 : 0)
	pushboolean(L, dismissed ? 1 : 0)
	return 2
}

@(private = "file")
l_mob_action_sheet :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	_, ctx := require_active_ctx(L)
	k := ui.key(ctx, lua_to_str(L, 1))
	open := toboolean(L, 2) != 0
	title := lua_to_str(L, 3)
	n := type(L, 4) == LUA_TTABLE ? int(objlen(L, 4)) : 0
	items := make([]mob.Action_Item, n, ui.frame_allocator(ctx))
	for i in 1 ..= n {
		rawgeti(L, 4, c.int(i))
		if type(L, -1) == LUA_TSTRING {
			items[i-1].label = strings.clone(lua_to_str(L, -1), ui.frame_allocator(ctx))
		} else if type(L, -1) == LUA_TTABLE {
			fill_from_luau(L, -1, ctx, &items[i-1])
		}
		lua_pop(L, 1)
	}
	chosen, picked := mob.action_sheet(ctx, k, &open, title, items)
	pushboolean(L, open ? 1 : 0)
	pushinteger(L, i64(chosen + 1))
	pushboolean(L, picked ? 1 : 0)
	return 3
}

@(private = "file")
l_mob_alert_dialog :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	_, ctx := require_active_ctx(L)
	k := ui.key(ctx, lua_to_str(L, 1))
	open := toboolean(L, 2) != 0
	title := lua_to_str(L, 3)
	msg := lua_to_str(L, 4)
	confirm := gettop(L) >= 5 && type(L, 5) == LUA_TSTRING ? lua_to_str(L, 5) : "OK"
	cancel := gettop(L) >= 6 && type(L, 6) == LUA_TSTRING ? lua_to_str(L, 6) : "Cancel"
	destructive := gettop(L) >= 7 && toboolean(L, 7) != 0
	res := mob.alert_dialog(ctx, k, &open, title, msg, confirm, cancel, destructive)
	pushboolean(L, open ? 1 : 0)
	switch res {
	case .None:      lua_push_str(L, "none")
	case .Confirmed: lua_push_str(L, "confirmed")
	case .Cancelled: lua_push_str(L, "cancelled")
	}
	return 2
}

@(private = "file")
l_mob_snackbar_show :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	rt, ctx := require_active_ctx(L)
	msg := lua_to_str(L, 1)
	act := gettop(L) >= 2 && type(L, 2) == LUA_TSTRING ? lua_to_str(L, 2) : ""
	ttl := gettop(L) >= 3 && type(L, 3) == LUA_TNUMBER ? i64(tonumber(L, 3)) : i64(3500)
	mob.snackbar_show(&rt.mob_snackbar, ctx.now_ms, msg, act, ttl, rt.allocator)
	return 0
}

@(private = "file")
l_mob_snackbar :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	rt, ctx := require_active_ctx(L)
	k := ui.key(ctx, gettop(L) >= 1 && type(L, 1) == LUA_TSTRING ? lua_to_str(L, 1) : "snackbar")
	off := gettop(L) >= 2 && type(L, 2) == LUA_TNUMBER ? f32(tonumber(L, 2)) : f32(16)
	clicked := mob.snackbar(ctx, k, &rt.mob_snackbar, off)
	pushboolean(L, clicked ? 1 : 0)
	return 1
}

@(private)
register_mobile_bindings :: proc(rt: ^Runtime) {
	L := rt.L
	createtable(L, 0, 14)
	register_fn(L, "safe_area", l_mob_safe_area)
	register_fn(L, "top_bar", l_mob_top_bar)
	register_fn(L, "bottom_bar", l_mob_bottom_bar)
	register_fn(L, "nav_rail", l_mob_nav_rail)
	register_fn(L, "fab", l_mob_fab)
	register_fn(L, "list_tile", l_mob_list_tile)
	register_fn(L, "segmented", l_mob_segmented)
	register_fn(L, "picker", l_mob_picker)
	register_fn(L, "bottom_sheet", l_mob_bottom_sheet)
	register_fn(L, "action_sheet", l_mob_action_sheet)
	register_fn(L, "alert_dialog", l_mob_alert_dialog)
	register_fn(L, "snackbar_show", l_mob_snackbar_show)
	register_fn(L, "snackbar", l_mob_snackbar)
	setglobal(L, "mobile")
}
