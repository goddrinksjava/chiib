package luau

import "core:c"
import "core:strings"
import bind "chiib:bindings"
import ic "chiib:icons"
import ui "chiib:ui"
import wdg "chiib:widgets"
import m3 "chiib:widgets/material3"
import pm "chiib:platform/mobile"

@(private = "package")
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
		lua_raise(L, "material3.safe_area expects (opts, body)")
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
l_mob_top_bar :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	_, ctx := require_active_ctx(L)
	k := lua_key(L, 1, ctx)
	title := lua_to_str(L, 2)
	opts: m3.Top_Bar_Opts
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
				acts := make([]m3.Top_Bar_Action, n, ui.frame_allocator(ctx))
				for i in 1 ..= n {
					rawgeti(L, -1, c.int(i))
					if type(L, -1) != LUA_TTABLE {
						lua_raise(L, "material3.top_bar actions must be tables with an icon field")
					}
					nm := ""
					if getfield(L, -1, "icon") == LUA_TSTRING { nm = lua_to_str(L, -1) }
					lua_pop(L, 1)
					fn, usr := resolve_lucide_icon(nm)
					acts[i-1] = {icon = nm, draw_icon = fn, icon_user = usr}
					lua_pop(L, 1)
				}
				opts.actions = acts
			}
		}
		lua_pop(L, 1)
	}
	back := m3.top_bar(ctx, k, title, opts)
	pushboolean(L, back ? 1 : 0)
	pushinteger(L, i64(act_clicked + 1))
	return 2
}

@(private = "file")
parse_nav_items :: proc(L: ^Lua_State, idx: c.int, ctx: ^ui.Context) -> []m3.Bottom_Nav_Item {
	if type(L, idx) != LUA_TTABLE { return nil }
	n := int(objlen(L, idx))
	items := make([]m3.Bottom_Nav_Item, n, ui.frame_allocator(ctx))
	for i in 1 ..= n {
		rawgeti(L, idx, c.int(i))
		if type(L, -1) != LUA_TTABLE { lua_raise(L, "mobile navigation items must be tables") }
		fill_from_luau(L, -1, ctx, &items[i-1])
		if len(items[i-1].icon) > 0 {
			items[i-1].draw_icon, items[i-1].icon_user = resolve_lucide_icon(items[i-1].icon)
		}
		lua_pop(L, 1)
	}
	return items
}

@(private = "file")
l_mob_bottom_bar :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	_, ctx := require_active_ctx(L)
	k := lua_key(L, 1, ctx)
	items := parse_nav_items(L, 2, ctx)
	active := i32(tonumber(L, 3)) - 1 // 1-indexed in Luau
	changed := m3.bottom_bar(ctx, k, items, &active)
	pushinteger(L, i64(active + 1))
	pushboolean(L, changed ? 1 : 0)
	return 2
}

@(private = "file")
l_mob_nav_rail :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	_, ctx := require_active_ctx(L)
	k := lua_key(L, 1, ctx)
	items := parse_nav_items(L, 2, ctx)
	active := i32(tonumber(L, 3)) - 1
	changed := m3.nav_rail(ctx, k, items, &active)
	pushinteger(L, i64(active + 1))
	pushboolean(L, changed ? 1 : 0)
	return 2
}

@(private = "file")
l_mob_fab :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	_, ctx := require_active_ctx(L)
	k := lua_key(L, 1, ctx)
	opts := m3.Fab_Opts{icon = "plus"}
	if gettop(L) >= 2 && type(L, 2) == LUA_TTABLE { fill_from_luau(L, 2, ctx, &opts) }
	if len(opts.icon) > 0 {
		opts.draw_icon, opts.icon_user = resolve_lucide_icon(opts.icon)
	}
	clicked := m3.fab(ctx, k, opts)
	pushboolean(L, clicked ? 1 : 0)
	return 1
}

@(private = "file")
l_mob_list_tile :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	_, ctx := require_active_ctx(L)
	k := lua_key(L, 1, ctx)
	if type(L, 2) != LUA_TTABLE {
		lua_raise(L, "material3.list_tile expects an opts table")
	}
	opts: m3.List_Tile_Opts
	fill_from_luau(L, 2, ctx, &opts)
	clicked := m3.list_tile(ctx, k, opts)
	pushboolean(L, clicked ? 1 : 0)
	return 1
}

@(private = "file")
l_mob_segmented :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	_, ctx := require_active_ctx(L)
	k := lua_key(L, 1, ctx)
	if type(L, 2) != LUA_TTABLE { lua_raise(L, "material3.segmented expects array of labels") }
	n := int(objlen(L, 2))
	labels := make([]string, n, ui.frame_allocator(ctx))
	for i in 1 ..= n {
		rawgeti(L, 2, c.int(i))
		labels[i-1] = strings.clone(lua_to_str(L, -1), ui.frame_allocator(ctx))
		lua_pop(L, 1)
	}
	sel := i32(tonumber(L, 3)) - 1
	changed := m3.segmented_buttons(ctx, k, labels, &sel)
	pushinteger(L, i64(sel + 1))
	pushboolean(L, changed ? 1 : 0)
	return 2
}

@(private = "file")
l_mob_picker :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	rt, ctx := require_active_ctx(L)
	k := lua_key(L, 1, ctx)
	if type(L, 2) != LUA_TTABLE { lua_raise(L, "material3.picker expects array of strings") }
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
	changed := m3.picker(ctx, k, opts, &sel, sc, rows)
	pushinteger(L, i64(sel + 1))
	pushboolean(L, changed ? 1 : 0)
	return 2
}

@(private = "file")
l_mob_bottom_sheet :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	rt, ctx := require_active_ctx(L)
	k := lua_key(L, 1, ctx)
	want_open := toboolean(L, 2) != 0
	if _, ok := rt.mob_sheets[k]; !ok { rt.mob_sheets[k] = {} }
	st := &rt.mob_sheets[k]
	st.open = want_open
	dismissed := false
	if m3.bottom_sheet_scope(ctx, k, st, &dismissed) {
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
	k := lua_key(L, 1, ctx)
	open := toboolean(L, 2) != 0
	title := lua_to_str(L, 3)
	n := type(L, 4) == LUA_TTABLE ? int(objlen(L, 4)) : 0
	items := make([]m3.Action_Item, n, ui.frame_allocator(ctx))
	for i in 1 ..= n {
		rawgeti(L, 4, c.int(i))
		if type(L, -1) != LUA_TTABLE { lua_raise(L, "material3.action_sheet items must be tables") }
		fill_from_luau(L, -1, ctx, &items[i-1])
		lua_pop(L, 1)
	}
	chosen, picked := m3.action_sheet(ctx, k, &open, title, items)
	pushboolean(L, open ? 1 : 0)
	pushinteger(L, i64(chosen + 1))
	pushboolean(L, picked ? 1 : 0)
	return 3
}

@(private = "file")
l_mob_alert_dialog :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	_, ctx := require_active_ctx(L)
	k := lua_key(L, 1, ctx)
	open := toboolean(L, 2) != 0
	title := lua_to_str(L, 3)
	msg := lua_to_str(L, 4)
	confirm := gettop(L) >= 5 && type(L, 5) == LUA_TSTRING ? lua_to_str(L, 5) : "OK"
	cancel := gettop(L) >= 6 && type(L, 6) == LUA_TSTRING ? lua_to_str(L, 6) : "Cancel"
	destructive := gettop(L) >= 7 && toboolean(L, 7) != 0
	res := m3.alert_dialog(ctx, k, &open, title, msg, confirm, cancel, destructive)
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
	m3.snackbar_show(&rt.mob_snackbar, ctx.now_ms, msg, act, ttl, rt.allocator)
	return 0
}

@(private = "file")
l_mob_snackbar :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	rt, ctx := require_active_ctx(L)
	k: u64
	if gettop(L) >= 1 && type(L, 1) != LUA_TNIL {
		k = lua_key(L, 1, ctx)
	} else {
		k = ui.key(ctx, "snackbar")
	}
	off := gettop(L) >= 2 && type(L, 2) == LUA_TNUMBER ? f32(tonumber(L, 2)) : f32(16)
	clicked := m3.snackbar(ctx, k, &rt.mob_snackbar, off)
	pushboolean(L, clicked ? 1 : 0)
	return 1
}

@(private = "file")
parse_m3_contrast :: proc(L: ^Lua_State, idx: c.int) -> m3.Contrast {
	if type(L, idx) == LUA_TSTRING {
		switch lua_to_str(L, idx) {
		case "medium": return .Medium
		case "high":   return .High
		}
	}
	return .Standard
}

@(private = "file")
l_m3_default_scheme :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	_, ctx := require_active_ctx(L)
	dark := false
	contrast := m3.Contrast.Standard
	if gettop(L) >= 1 && type(L, 1) == LUA_TTABLE {
		if getfield(L, 1, "dark") == LUA_TBOOLEAN { dark = toboolean(L, -1) != 0 }
		lua_pop(L, 1)
		if getfield(L, 1, "contrast") == LUA_TSTRING {
			contrast = parse_m3_contrast(L, -1)
		}
		lua_pop(L, 1)
	}
	base := m3.default_theme()
	scheme := m3.scheme_for(&base.schemes, dark, contrast)
	push_plugin_value(L, bind.to_value(scheme, context.temp_allocator, ctx))
	return 1
}

@(private = "file")
l_m3_theme_scope :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	_, ctx := require_active_ctx(L)
	if type(L, 1) != LUA_TTABLE {
		lua_raise(L, "material3.theme_scope expects a ColorScheme table")
	}
	if gettop(L) < 2 || type(L, 2) != LUA_TFUNCTION {
		lua_raise(L, "material3.theme_scope expects (scheme, body)")
	}
	scheme: m3.Color_Scheme
	fill_from_luau(L, 1, ctx, &scheme)
	m3.scheme_push(ctx, scheme)
	err := ""
	pushvalue(L, 2)
	st := pcall(L, 0, 0)
	m3.scheme_pop(ctx)
	if st != LUA_OK {
		err = strings.clone(lua_to_str(L, -1), context.temp_allocator)
		lua_pop(L, 1)
	}
	if err != "" { lua_raise(L, err) }
	return 0
}

@(private = "file")
l_m3_color_scope :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	_, ctx := require_active_ctx(L)
	if type(L, 1) != LUA_TTABLE || gettop(L) < 2 || type(L, 2) != LUA_TFUNCTION {
		lua_raise(L, "material3.color_scope expects (overrides, body)")
	}
	overrides: m3.Color_Overrides
	fill_from_luau(L, 1, ctx, &overrides)
	scheme := m3.current_scheme(ctx)
	m3.apply_color_overrides(&scheme, overrides)
	m3.scheme_push(ctx, scheme)
	err := ""
	pushvalue(L, 2)
	st := pcall(L, 0, 0)
	m3.scheme_pop(ctx)
	if st != LUA_OK {
		err = strings.clone(lua_to_str(L, -1), context.temp_allocator)
		lua_pop(L, 1)
	}
	if err != "" { lua_raise(L, err) }
	return 0
}


@(private = "file")
parse_m3_variant :: proc(name: string) -> m3.Scheme_Variant {
	switch strings.to_lower(name, context.temp_allocator) {
	case "vibrant": return .Vibrant
	case "expressive": return .Expressive
	case "content": return .Content
	case "neutral": return .Neutral
	case "monochrome": return .Monochrome
	case "fidelity": return .Fidelity
	case "rainbow": return .Rainbow
	case "fruit_salad": return .Fruit_Salad
	}
	return .Tonal_Spot
}

@(private = "file")
parse_m3_scheme_options :: proc(L: ^Lua_State, idx: c.int) -> m3.Scheme_Options {
	opts: m3.Scheme_Options
	if type(L, idx) != LUA_TTABLE { return opts }
	abs := lua_absindex(L, idx)
	if getfield(L, abs, "seed") == LUA_TNUMBER { opts.seed = ui.Packed_Color(u32(tonumber(L, -1))) }
	lua_pop(L, 1)
	if getfield(L, abs, "dark") == LUA_TBOOLEAN { opts.dark = toboolean(L, -1) != 0 }
	lua_pop(L, 1)
	if getfield(L, abs, "contrast") == LUA_TSTRING { opts.contrast = parse_m3_contrast(L, -1) }
	lua_pop(L, 1)
	if getfield(L, abs, "variant") == LUA_TSTRING { opts.variant = parse_m3_variant(lua_to_str(L, -1)) }
	lua_pop(L, 1)
	return opts
}

@(private = "file")
l_m3_scheme_from_seed :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	_, ctx := require_active_ctx(L)
	if type(L, 1) != LUA_TNUMBER { lua_raise(L, "material3.scheme_from_seed expects (seed, opts?)") }
	opts := parse_m3_scheme_options(L, 2)
	opts.seed = ui.Packed_Color(u32(tonumber(L, 1)))
	scheme := m3.scheme_from_options(opts)
	push_plugin_value(L, bind.to_value(scheme, context.temp_allocator, ctx))
	return 1
}

@(private = "file")
l_m3_seed_scope :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	_, ctx := require_active_ctx(L)
	if type(L, 1) != LUA_TTABLE || gettop(L) < 2 || type(L, 2) != LUA_TFUNCTION {
		lua_raise(L, "material3.seed_scope expects (opts, body)")
	}
	if getfield(L, 1, "seed") != LUA_TNUMBER {
		lua_raise(L, "material3.seed_scope requires opts.seed")
	}
	lua_pop(L, 1)
	opts := parse_m3_scheme_options(L, 1)
	m3.scheme_push(ctx, m3.scheme_from_options_cached(opts))
	err := ""
	pushvalue(L, 2)
	st := pcall(L, 0, 0)
	m3.scheme_pop(ctx)
	if st != LUA_OK {
		err = strings.clone(lua_to_str(L, -1), context.temp_allocator)
		lua_pop(L, 1)
	}
	if err != "" { lua_raise(L, err) }
	return 0
}

@(private = "file")
l_m3_current_scheme :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	_, ctx := require_active_ctx(L)
	scheme := m3.current_scheme(ctx)
	push_plugin_value(L, bind.to_value(scheme, context.temp_allocator, ctx))
	return 1
}

@(private = "file")
l_m3_text :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	_, ctx := require_active_ctx(L)
	content := lua_to_str(L, 1)
	role := m3.Type_Role.Body_Large
	if gettop(L) >= 2 && type(L, 2) == LUA_TSTRING { role = parse_m3_type_role(lua_to_str(L, 2)) }
	opts: m3.Text_Opts
	if gettop(L) >= 3 && type(L, 3) == LUA_TTABLE { fill_from_luau(L, 3, ctx, &opts) }
	m3.text(ctx, content, role, opts, lua_loc(L))
	return 0
}

@(private = "file")
parse_m3_type_role :: proc(name: string) -> m3.Type_Role {
	switch strings.to_lower(name, context.temp_allocator) {
	case "display_large": return .Display_Large
	case "display_medium": return .Display_Medium
	case "display_small": return .Display_Small
	case "headline_large": return .Headline_Large
	case "headline_medium": return .Headline_Medium
	case "headline_small": return .Headline_Small
	case "title_large": return .Title_Large
	case "title_medium": return .Title_Medium
	case "title_small": return .Title_Small
	case "body_large": return .Body_Large
	case "body_medium": return .Body_Medium
	case "body_small": return .Body_Small
	case "label_large": return .Label_Large
	case "label_medium": return .Label_Medium
	case "label_small": return .Label_Small
	}
	return .Body_Large
}

@(private = "file")
l_m3_divider :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	_, ctx := require_active_ctx(L)
	vertical := gettop(L) >= 1 && type(L, 1) == LUA_TBOOLEAN && toboolean(L, 1) != 0
	m3.divider(ctx, vertical, {}, lua_loc(L))
	return 0
}

@(private = "file")
l_m3_badge :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	_, ctx := require_active_ctx(L)
	m3.badge(ctx, lua_to_str(L, 1), {}, lua_loc(L))
	return 0
}

@(private = "file")
l_m3_button :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	_, ctx := require_active_ctx(L)
	k := lua_key(L, 1, ctx)
	label := lua_to_str(L, 2)
	variant := m3.Button_Variant.Filled
	if gettop(L) >= 3 && type(L, 3) == LUA_TSTRING {
		switch lua_to_str(L, 3) {
		case "tonal":    variant = .Tonal
		case "outlined": variant = .Outlined
		case "text":     variant = .Text
		case "elevated": variant = .Elevated
		case "danger":   variant = .Danger
		}
	}
	opts: m3.Button_Opts
	if gettop(L) >= 4 && type(L, 4) == LUA_TTABLE {
		if getfield(L, 4, "disabled") == LUA_TBOOLEAN { opts.disabled = toboolean(L, -1) != 0 }
		lua_pop(L, 1)
		if getfield(L, 4, "height") == LUA_TNUMBER { opts.height = ui.dp(ctx, f32(tonumber(L, -1))) }
		lua_pop(L, 1)
	}
	pushboolean(L, m3.button(ctx, k, label, variant, opts, loc = lua_loc(L)) ? 1 : 0)
	return 1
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

@(private = "file")
l_mob_search_bar :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	rt, ctx := require_active_ctx(L)
	k := lua_key(L, 1, ctx)
	placeholder := lua_to_str(L, 2)
	val := gettop(L) >= 3 && type(L, 3) == LUA_TSTRING ? lua_to_str(L, 3) : ""
	st := bind.material3_search_bar_state(&rt.states, k)
	if string(st.text[:]) != val {
		clear(&st.text)
		append(&st.text, ..transmute([]u8)val)
		st.head = i32(len(st.text))
	}
	s_fn, s_usr := resolve_lucide_icon("search")
	c_fn, c_usr := resolve_lucide_icon("x")
	changed, submitted := m3.search_bar(ctx, k, placeholder, st, s_fn, s_usr, c_fn, c_usr)
	lua_push_str(L, string(st.text[:]))
	pushboolean(L, changed ? 1 : 0)
	pushboolean(L, submitted ? 1 : 0)
	return 3
}

@(private = "file")
l_mob_filter_chip :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	_, ctx := require_active_ctx(L)
	k := lua_key(L, 1, ctx)
	lbl := lua_to_str(L, 2)
	sel := toboolean(L, 3) != 0
	clicked := m3.filter_chip(ctx, k, lbl, sel)
	pushboolean(L, clicked ? 1 : 0)
	return 1
}

@(private = "file")
l_mob_dialog :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	_, ctx := require_active_ctx(L)
	k := lua_key(L, 1, ctx)
	open := toboolean(L, 2) != 0
	title := lua_to_str(L, 3)
	width_dp := gettop(L) >= 5 && type(L, 5) == LUA_TNUMBER ? f32(tonumber(L, 5)) : f32(320)
	if m3.dialog_scope(ctx, k, &open, title, width_dp) {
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
	k := lua_key(L, 1, ctx)
	title := lua_to_str(L, 2)
	action_lbl := lua_to_str(L, 3)
	sub := gettop(L) >= 4 && type(L, 4) == LUA_TSTRING ? lua_to_str(L, 4) : ""
	if _, ok := rt.mob_swipes[k]; !ok { rt.mob_swipes[k] = {} }
	st := &rt.mob_swipes[k]
	r_clk, a_clk := m3.swipe_row(ctx, k, title, action_lbl, st, sub)
	pushboolean(L, r_clk ? 1 : 0)
	pushboolean(L, a_clk ? 1 : 0)
	return 2
}

@(private = "file")
l_mob_pull_to_refresh :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	rt, ctx := require_active_ctx(L)
	k := lua_key(L, 1, ctx)
	refreshing := toboolean(L, 2) != 0
	if _, ok := rt.mob_refresh[k]; !ok { rt.mob_refresh[k] = {} }
	st := &rt.mob_refresh[k]
	st.refreshing = refreshing
	sc := bind.scroll_state(&rt.states, k)
	trig := m3.pull_to_refresh(ctx, k, st, sc)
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
register_material3_bindings :: proc(rt: ^Runtime) {
	L := rt.L
	createtable(L, 0, 24)
	register_fn(L, "default_scheme", l_m3_default_scheme)
	register_fn(L, "theme_scope", l_m3_theme_scope)
	register_fn(L, "color_scope", l_m3_color_scope)
	register_fn(L, "current_scheme", l_m3_current_scheme)
	register_fn(L, "scheme_from_seed", l_m3_scheme_from_seed)
	register_fn(L, "seed_scope", l_m3_seed_scope)
	register_fn(L, "text", l_m3_text)
	register_fn(L, "divider", l_m3_divider)
	register_fn(L, "badge", l_m3_badge)
	register_fn(L, "button", l_m3_button)
	register_fn(L, "top_bar", l_mob_top_bar)
	register_fn(L, "bottom_bar", l_mob_bottom_bar)
	register_fn(L, "nav_rail", l_mob_nav_rail)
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
	extra_mod := bind.register_module(&rt.builtin_bindings, "material3_extra")
	bind.register_material3_extra(extra_mod)
	mount_binding_module_into_table(L, extra_mod)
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
