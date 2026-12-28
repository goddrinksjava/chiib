package luau

import "core:c"
import "core:strings"
import bind "chiib:bindings"
import ic "chiib:icons"
import ui "chiib:ui"
import wdg "chiib:widgets"
import mob "chiib:widgets/mobile"

@(private = "file")
resolve_lucide_icon :: proc(name: string) -> (wdg.Icon_Draw_Proc, rawptr) {
	if id, ok := ic.by_name(name); ok {
		return ic.draw_user, rawptr(uintptr(id))
	}
	return nil, nil
}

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
	act_clicked: i32 = -1
	opts.out_action = &act_clicked
	if gettop(L) >= 3 && type(L, 3) == LUA_TTABLE {
		fill_from_luau(L, 3, ctx, &opts)
		if len(opts.back_text) > 0 {
			opts.back_icon, opts.back_user = resolve_lucide_icon(opts.back_text)
		}
		getfield(L, 3, "actions")
		if type(L, -1) == LUA_TTABLE {
			n := int(objlen(L, -1))
			if n > 0 {
				acts := make([]mob.Top_Bar_Action, n, ui.frame_allocator(ctx))
				for i in 1 ..= n {
					rawgeti(L, -1, c.int(i))
					nm := strings.clone(lua_to_str(L, -1), ui.frame_allocator(ctx))
					fn, usr := resolve_lucide_icon(nm)
					acts[i-1] = {icon = nm, draw_icon = fn, icon_user = usr}
					lua_pop(L, 1)
				}
				opts.actions = acts
			}
		}
		lua_pop(L, 1)
	}
	back := mob.top_bar(ctx, k, title, opts)
	pushboolean(L, back ? 1 : 0)
	pushinteger(L, i64(act_clicked + 1))
	return 2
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
			if len(items[i-1].icon) > 0 {
				items[i-1].draw_icon, items[i-1].icon_user = resolve_lucide_icon(items[i-1].icon)
			}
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
	opts := mob.Fab_Opts{icon = "plus"}
	if gettop(L) >= 2 && type(L, 2) == LUA_TTABLE { fill_from_luau(L, 2, ctx, &opts) }
	if len(opts.icon) > 0 {
		opts.draw_icon, opts.icon_user = resolve_lucide_icon(opts.icon)
	}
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

@(private = "file")
l_mob_theme_scope :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	_, ctx := require_active_ctx(L)
	mode := lua_to_str(L, 1)
	accent: ui.Packed_Color = 0
	fn_idx: c.int = 2
	if type(L, 2) == LUA_TNUMBER {
		accent = ui.Packed_Color(u32(tonumber(L, 2)))
		fn_idx = 3
	}
	theme := mode == "light" ? mob.theme_material3_light(accent) : mob.theme_material3_dark(accent)
	if wdg.theme_scope(ctx, &theme) {
		if gettop(L) >= fn_idx && type(L, fn_idx) == LUA_TFUNCTION {
			pushvalue(L, fn_idx)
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
l_mob_nav_step :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	rt, ctx := require_active_ctx(L)
	route, _, _ := mob.nav_stack_step(ctx, &rt.mob_nav)
	lua_push_str(L, route)
	pushinteger(L, i64(len(rt.mob_nav.entries)))
	pushboolean(L, mob.nav_can_pop(&rt.mob_nav) ? 1 : 0)
	return 3
}

@(private = "file")
l_mob_nav_push :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	rt, _ := require_active_ctx(L)
	id := mob.nav_push(&rt.mob_nav, lua_to_str(L, 1))
	pushboolean(L, id != 0 ? 1 : 0)
	return 1
}

@(private = "file")
l_mob_nav_pop :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	rt, _ := require_active_ctx(L)
	ok := mob.nav_pop(&rt.mob_nav)
	pushboolean(L, ok ? 1 : 0)
	return 1
}

@(private = "file")
l_mob_search_bar :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	rt, ctx := require_active_ctx(L)
	k := ui.key(ctx, lua_to_str(L, 1))
	placeholder := lua_to_str(L, 2)
	val := gettop(L) >= 3 && type(L, 3) == LUA_TSTRING ? lua_to_str(L, 3) : ""
	st := bind.text_input_state(&rt.states, k)
	if !st.was_focused && string(st.text[:]) != val {
		clear(&st.text)
		append(&st.text, ..transmute([]u8)val)
		st.head = i32(len(st.text))
		st.anchor = st.head
	}
	s_fn, s_usr := resolve_lucide_icon("search")
	c_fn, c_usr := resolve_lucide_icon("x")
	changed, submitted := mob.search_bar(ctx, k, placeholder, st, s_fn, s_usr, c_fn, c_usr)
	lua_push_str(L, string(st.text[:]))
	pushboolean(L, changed ? 1 : 0)
	pushboolean(L, submitted ? 1 : 0)
	return 3
}

@(private = "file")
l_mob_filter_chip :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	_, ctx := require_active_ctx(L)
	k := ui.key(ctx, lua_to_str(L, 1))
	lbl := lua_to_str(L, 2)
	sel := toboolean(L, 3) != 0
	clicked := mob.filter_chip(ctx, k, lbl, sel)
	pushboolean(L, clicked ? 1 : 0)
	return 1
}

@(private = "file")
l_mob_dialog :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	_, ctx := require_active_ctx(L)
	k := ui.key(ctx, lua_to_str(L, 1))
	open := toboolean(L, 2) != 0
	title := lua_to_str(L, 3)
	width_dp := gettop(L) >= 5 && type(L, 5) == LUA_TNUMBER ? f32(tonumber(L, 5)) : f32(320)
	if mob.dialog_scope(ctx, k, &open, title, width_dp) {
		if gettop(L) >= 4 && type(L, 4) == LUA_TFUNCTION {
			pushvalue(L, 4)
			st := pcall(L, 0, 0)
			if st != LUA_OK {
				msg := strings.clone(lua_to_str(L, -1), context.temp_allocator)
				lua_pop(L, 1)
				lua_raise(L, msg)
			}
		}
	}
	pushboolean(L, open ? 1 : 0)
	return 1
}

@(private = "file")
l_mob_swipe_row :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	rt, ctx := require_active_ctx(L)
	k := ui.key(ctx, lua_to_str(L, 1))
	title := lua_to_str(L, 2)
	action_lbl := lua_to_str(L, 3)
	sub := gettop(L) >= 4 && type(L, 4) == LUA_TSTRING ? lua_to_str(L, 4) : ""
	if _, ok := rt.mob_swipes[k]; !ok { rt.mob_swipes[k] = {} }
	st := &rt.mob_swipes[k]
	r_clk, a_clk := mob.swipe_row(ctx, k, title, action_lbl, st, sub)
	pushboolean(L, r_clk ? 1 : 0)
	pushboolean(L, a_clk ? 1 : 0)
	return 2
}

@(private = "file")
l_mob_pull_to_refresh :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	rt, ctx := require_active_ctx(L)
	k := ui.key(ctx, lua_to_str(L, 1))
	refreshing := toboolean(L, 2) != 0
	if _, ok := rt.mob_refresh[k]; !ok { rt.mob_refresh[k] = {} }
	st := &rt.mob_refresh[k]
	st.refreshing = refreshing
	sc := bind.scroll_state(&rt.states, k)
	trig := mob.pull_to_refresh(ctx, k, st, sc)
	if gettop(L) >= 3 && type(L, 3) == LUA_TFUNCTION {
		if ui.scroll_scope(ctx, {key = k, width = ui.fill(), height = ui.grow(), thumbs = {.Y}}, sc) {
			pushvalue(L, 3)
			pst := pcall(L, 0, 0)
			if pst != LUA_OK {
				msg := strings.clone(lua_to_str(L, -1), context.temp_allocator)
				lua_pop(L, 1)
				lua_raise(L, msg)
			}
		}
	}
	pushboolean(L, trig ? 1 : 0)
	return 1
}

@(private)
register_mobile_bindings :: proc(rt: ^Runtime) {
	L := rt.L
	createtable(L, 0, 24)
	register_fn(L, "safe_area", l_mob_safe_area)
	register_fn(L, "theme_scope", l_mob_theme_scope)
	register_fn(L, "top_bar", l_mob_top_bar)
	register_fn(L, "bottom_bar", l_mob_bottom_bar)
	register_fn(L, "nav_rail", l_mob_nav_rail)
	register_fn(L, "nav_step", l_mob_nav_step)
	register_fn(L, "nav_push", l_mob_nav_push)
	register_fn(L, "nav_pop", l_mob_nav_pop)
	register_fn(L, "fab", l_mob_fab)
	register_fn(L, "list_tile", l_mob_list_tile)
	register_fn(L, "search_bar", l_mob_search_bar)
	register_fn(L, "filter_chip", l_mob_filter_chip)
	register_fn(L, "segmented", l_mob_segmented)
	register_fn(L, "picker", l_mob_picker)
	register_fn(L, "dialog", l_mob_dialog)
	register_fn(L, "bottom_sheet", l_mob_bottom_sheet)
	register_fn(L, "action_sheet", l_mob_action_sheet)
	register_fn(L, "alert_dialog", l_mob_alert_dialog)
	register_fn(L, "swipe_row", l_mob_swipe_row)
	register_fn(L, "pull_to_refresh", l_mob_pull_to_refresh)
	register_fn(L, "snackbar_show", l_mob_snackbar_show)
	register_fn(L, "snackbar", l_mob_snackbar)
	setglobal(L, "mobile")
}
