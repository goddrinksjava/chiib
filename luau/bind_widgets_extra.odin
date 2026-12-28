package luau

// Additional widget bindings: chrome bars, tooltip/menu, tabs/tree/table,
// multi-select, split panes, charts, and banners.

import "core:c"
import "core:strings"
import bind "chiib:bindings"
import ui "chiib:ui"
import wdg "chiib:widgets"

@(private = "file")
register_fn :: proc(L: ^Lua_State, name: cstring, fn: Lua_CFunction) {
	pushcclosure(L, fn, name, 0)
	setfield(L, -2, name)
}

@(private = "file")
pcall_body :: proc(L: ^Lua_State, idx: c.int, nargs: c.int = 0) -> (ok: bool, msg: string) {
	if idx == 0 || type(L, idx) != LUA_TFUNCTION { return true, "" }
	pushvalue(L, idx)
	st := pcall(L, nargs, 0)
	if st != LUA_OK {
		m := strings.clone(lua_to_str(L, -1), context.temp_allocator)
		lua_pop(L, 1)
		return false, m
	}
	return true, ""
}

@(private = "file")
parse_tab_items :: proc(L: ^Lua_State, idx: c.int, ctx: ^ui.Context) -> []wdg.Tab_Item {
	if type(L, idx) != LUA_TTABLE { return nil }
	n := int(objlen(L, idx))
	items := make([]wdg.Tab_Item, n, ui.frame_allocator(ctx))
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
parse_tone :: proc(L: ^Lua_State, idx: c.int) -> wdg.Toast_Tone {
	if idx > gettop(L) || type(L, idx) != LUA_TSTRING { return .Info }
	switch lua_to_str(L, idx) {
	case "ok":    return .Ok
	case "warn":  return .Warn
	case "error": return .Error
	}
	return .Info
}

// --- bars / banners / misc ------------------------------------------------

@(private = "file")
l_status_bar :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	_, ctx := require_active_ctx(L)
	k: u64 = 0
	style: wdg.Bar_Style
	body_idx: c.int = 0
	for i in 1 ..= gettop(L) {
		switch type(L, i) {
		case LUA_TFUNCTION: if body_idx == 0 { body_idx = i }
		case LUA_TSTRING:   if k == 0 { k = lua_key(L, i, ctx) }
		case LUA_TTABLE:    fill_from_luau(L, i, ctx, &style)
		}
	}
	wdg.status_bar_begin(ctx, k, style)
	ok, msg := pcall_body(L, body_idx)
	wdg.status_bar_end(ctx)
	if !ok { lua_raise(L, msg) }
	return 0
}

@(private = "file")
l_bottom_nav :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	_, ctx := require_active_ctx(L)
	k := lua_key(L, 1, ctx)
	items := parse_tab_items(L, 2, ctx)
	active := i32(tonumber(L, 3)) - 1
	safe_bottom: ui.Px = 0
	style: wdg.Bar_Style
	for i in 4 ..= gettop(L) {
		if type(L, i) == LUA_TNUMBER { safe_bottom = ui.dp(ctx, f32(tonumber(L, i))) }
		else if type(L, i) == LUA_TTABLE { fill_from_luau(L, i, ctx, &style) }
	}
	changed := wdg.bottom_nav(ctx, k, items, &active, safe_bottom, style)
	pushinteger(L, i64(active + 1))
	pushboolean(L, changed ? 1 : 0)
	return 2
}

@(private = "file")
l_breadcrumb :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	_, ctx := require_active_ctx(L)
	k := lua_key(L, 1, ctx)
	n := type(L, 2) == LUA_TTABLE ? int(objlen(L, 2)) : 0
	crumbs := make([]string, n, ui.frame_allocator(ctx))
	for i in 1 ..= n {
		rawgeti(L, 2, c.int(i))
		crumbs[i-1] = strings.clone(lua_to_str(L, -1), ui.frame_allocator(ctx))
		lua_pop(L, 1)
	}
	style: wdg.Bar_Style
	if gettop(L) >= 3 && type(L, 3) == LUA_TTABLE { fill_from_luau(L, 3, ctx, &style) }
	clicked := wdg.breadcrumb(ctx, k, crumbs, style)
	pushinteger(L, i64(clicked + 1))
	return 1
}

@(private = "file")
l_banner :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	_, ctx := require_active_ctx(L)
	k := lua_key(L, 1, ctx)
	text := lua_to_str(L, 2)
	tone := parse_tone(L, 3)
	dismissible := gettop(L) >= 4 && type(L, 4) == LUA_TBOOLEAN && toboolean(L, 4) != 0
	style: wdg.Toast_Style
	for i in 3 ..= gettop(L) {
		if type(L, i) == LUA_TBOOLEAN { dismissible = toboolean(L, i) != 0 }
		else if type(L, i) == LUA_TTABLE { fill_from_luau(L, i, ctx, &style) }
	}
	dismissed := wdg.banner(ctx, k, text, tone, dismissible, style)
	pushboolean(L, dismissed ? 1 : 0)
	return 1
}

@(private = "file")
l_toast_dismiss :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	rt, _ := require_active_ctx(L)
	wdg.toast_dismiss(&rt.states.toasts, u64(tonumber(L, 1)))
	return 0
}

@(private = "file")
l_settings_row_label :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	_, ctx := require_active_ctx(L)
	sub := gettop(L) >= 2 && type(L, 2) == LUA_TSTRING ? lua_to_str(L, 2) : ""
	wdg.settings_row_label(ctx, lua_to_str(L, 1), sub, lua_loc(L))
	return 0
}

@(private = "file")
l_text_title :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	_, ctx := require_active_ctx(L)
	opts: wdg.Text_Opts
	if gettop(L) >= 2 && type(L, 2) == LUA_TTABLE { fill_from_luau(L, 2, ctx, &opts) }
	wdg.text_title(ctx, lua_to_str(L, 1), opts, lua_loc(L))
	return 0
}

@(private = "file")
l_text_caption :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	_, ctx := require_active_ctx(L)
	opts: wdg.Text_Opts
	if gettop(L) >= 2 && type(L, 2) == LUA_TTABLE { fill_from_luau(L, 2, ctx, &opts) }
	wdg.text_caption(ctx, lua_to_str(L, 1), opts, lua_loc(L))
	return 0
}

@(private = "file")
l_text_body :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	_, ctx := require_active_ctx(L)
	opts: wdg.Text_Opts
	if gettop(L) >= 2 && type(L, 2) == LUA_TTABLE { fill_from_luau(L, 2, ctx, &opts) }
	wdg.text_body(ctx, lua_to_str(L, 1), opts, lua_loc(L))
	return 0
}

@(private = "file")
l_text_small :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	_, ctx := require_active_ctx(L)
	opts: wdg.Text_Opts
	if gettop(L) >= 2 && type(L, 2) == LUA_TTABLE { fill_from_luau(L, 2, ctx, &opts) }
	wdg.text_small(ctx, lua_to_str(L, 1), opts, lua_loc(L))
	return 0
}

@(private = "file")
l_text_field :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	_, ctx := require_active_ctx(L)
	opts: wdg.Text_Opts
	if gettop(L) >= 2 && type(L, 2) == LUA_TTABLE { fill_from_luau(L, 2, ctx, &opts) }
	wdg.text_field(ctx, lua_to_str(L, 1), opts, lua_loc(L))
	return 0
}

@(private = "file")
l_sash :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	rt, ctx := require_active_ctx(L)
	k := lua_key(L, 1, ctx)
	opts := wdg.sash_style_default(ctx)
	opts.key = k
	if gettop(L) >= 2 && type(L, 2) == LUA_TTABLE {
		fill_from_luau(L, 2, ctx, &opts)
		opts.key = k
	}
	st := bind.user_state(&rt.states, 0x53415348, k, wdg.Sash_State)
	res := wdg.sash(ctx, opts, st, loc = lua_loc(L))
	off := f32(res.offset)
	if ctx.scale > 0 { off /= ctx.scale }
	pushboolean(L, res.changed ? 1 : 0)
	pushnumber(L, f64(off))
	pushboolean(L, res.started ? 1 : 0)
	pushboolean(L, res.ended ? 1 : 0)
	pushboolean(L, res.hovering ? 1 : 0)
	return 5
}

// --- tooltip / menu -------------------------------------------------------

@(private = "file")
parse_menu_side :: proc(s: string) -> wdg.Menu_Side {
	return strings.equal_fold(s, "above") ? .Above : .Below
}

@(private = "file")
parse_menu_align :: proc(s: string) -> wdg.Menu_Align {
	return strings.equal_fold(s, "end") ? .End : .Start
}

@(private = "file")
l_tooltip :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	rt, ctx := require_active_ctx(L)
	k := lua_key(L, 1, ctx)
	anchor := lua_key(L, 2, ctx)
	text := lua_to_str(L, 3)
	side := wdg.Menu_Side.Below
	align := wdg.Menu_Align.Start
	style: wdg.Tooltip_Style
	if gettop(L) >= 4 && type(L, 4) == LUA_TTABLE {
		fill_from_luau(L, 4, ctx, &style)
		if getfield(L, 4, "side") == LUA_TSTRING { side = parse_menu_side(lua_to_str(L, -1)) }
		lua_pop(L, 1)
		if getfield(L, 4, "align") == LUA_TSTRING { align = parse_menu_align(lua_to_str(L, -1)) }
		lua_pop(L, 1)
	}
	st := bind.tooltip_state(&rt.states, k)
	has_tip := ui.hovered(ctx, anchor)
	tip := wdg.Tip{at = wdg.Menu_At{anchor = anchor, side = side, align = align}, text = text}
	wdg.tooltip(ctx, k, st, tip, has_tip, style, loc = lua_loc(L))
	pushboolean(L, wdg.tooltip_visible(st) ? 1 : 0)
	return 1
}

@(private = "file")
l_menu :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	rt, ctx := require_active_ctx(L)
	k := lua_key(L, 1, ctx)
	anchor := lua_key(L, 2, ctx)
	side := wdg.Menu_Side.Below
	align := wdg.Menu_Align.Start
	style: wdg.Menu_Style
	if gettop(L) >= 5 && type(L, 5) == LUA_TTABLE {
		fill_from_luau(L, 5, ctx, &style)
		if getfield(L, 5, "side") == LUA_TSTRING { side = parse_menu_side(lua_to_str(L, -1)) }
		lua_pop(L, 1)
		if getfield(L, 5, "align") == LUA_TSTRING { align = parse_menu_align(lua_to_str(L, -1)) }
		lua_pop(L, 1)
	}
	n := type(L, 3) == LUA_TTABLE ? int(objlen(L, 3)) : 0
	items := make([]wdg.Menu_Item, n, ui.frame_allocator(ctx))
	for i in 1 ..= n {
		rawgeti(L, 3, c.int(i))
		if type(L, -1) == LUA_TSTRING {
			items[i-1] = wdg.menu_item(strings.clone(lua_to_str(L, -1), ui.frame_allocator(ctx)))
		} else if type(L, -1) == LUA_TTABLE {
			items[i-1].enabled = true
			fill_from_luau(L, -1, ctx, &items[i-1])
			if items[i-1].label != "" {
				items[i-1].label = strings.clone(items[i-1].label, ui.frame_allocator(ctx))
			}
		}
		lua_pop(L, 1)
	}
	anim := bind.menu_state(&rt.states, k)
	out := wdg.menu(ctx, k, wdg.Menu_At{anchor = anchor, side = side, align = align}, items, style, anim, loc = lua_loc(L))
	switch out.kind {
	case .Open:
		lua_push_str(L, "open")
		pushinteger(L, 0)
	case .Chosen:
		lua_push_str(L, "chosen")
		pushinteger(L, i64(out.index + 1))
		anim^ = {}
	case .Dismissed:
		lua_push_str(L, "dismissed")
		pushinteger(L, 0)
		anim^ = {}
	}
	return 2
}

// --- multi_select / split / tree / table ----------------------------------

@(private = "file")
l_multi_select :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	rt, ctx := require_active_ctx(L)
	k := lua_key(L, 1, ctx)
	n := type(L, 2) == LUA_TTABLE ? int(objlen(L, 2)) : 0
	options := make([]wdg.Multi_Select_Option, n, ui.frame_allocator(ctx))
	for i in 1 ..= n {
		rawgeti(L, 2, c.int(i))
		if type(L, -1) == LUA_TSTRING {
			options[i-1].label = strings.clone(lua_to_str(L, -1), ui.frame_allocator(ctx))
		} else if type(L, -1) == LUA_TTABLE {
			fill_from_luau(L, -1, ctx, &options[i-1])
		}
		lua_pop(L, 1)
	}
	selected := make([dynamic]string, 0, 4, context.temp_allocator)
	if gettop(L) >= 3 && type(L, 3) == LUA_TTABLE {
		ns := int(objlen(L, 3))
		for i in 1 ..= ns {
			rawgeti(L, 3, c.int(i))
			if type(L, -1) == LUA_TSTRING { append(&selected, lua_to_str(L, -1)) }
			lua_pop(L, 1)
		}
	}
	opts: wdg.Multi_Select_Opts
	if gettop(L) >= 4 && type(L, 4) == LUA_TTABLE { fill_from_luau(L, 4, ctx, &opts) }
	st := bind.multi_select_state(&rt.states, k)
	changed := wdg.multi_select(ctx, k, st, options, &selected, opts, loc = lua_loc(L))
	createtable(L, c.int(len(selected)), 0)
	for s, i in selected {
		lua_push_str(L, s)
		rawseti(L, -2, c.int(i + 1))
	}
	pushboolean(L, changed ? 1 : 0)
	return 2
}

@(private = "file")
l_split_pane :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	rt, ctx := require_active_ctx(L)
	k := lua_key(L, 1, ctx)
	axis_name := gettop(L) >= 2 && type(L, 2) == LUA_TSTRING ? lua_to_str(L, 2) : "horizontal"
	axis := wdg.Split_Axis.Horizontal
	if strings.equal_fold(axis_name, "vertical") || strings.equal_fold(axis_name, "column") { axis = .Vertical }
	opts_idx: c.int = 0
	if gettop(L) >= 3 && type(L, 3) == LUA_TTABLE { opts_idx = 3 }
	primary_idx: c.int = 0
	secondary_idx: c.int = 0
	for i in 2 ..= gettop(L) {
		if type(L, i) == LUA_TFUNCTION {
			if primary_idx == 0 { primary_idx = i } else if secondary_idx == 0 { secondary_idx = i }
		}
	}
	if opts_idx == 0 {
		for i in 2 ..= gettop(L) {
			if type(L, i) == LUA_TTABLE { opts_idx = i; break }
		}
	}
	style: wdg.Split_Style
	min_a: ui.Px = 0
	min_b: ui.Px = 0
	open := true
	ratio: f32 = 0
	if opts_idx != 0 {
		fill_from_luau(L, opts_idx, ctx, &style)
		if getfield(L, opts_idx, "min_a") == LUA_TNUMBER { min_a = ui.dp(ctx, f32(tonumber(L, -1))) }
		lua_pop(L, 1)
		if getfield(L, opts_idx, "min_b") == LUA_TNUMBER { min_b = ui.dp(ctx, f32(tonumber(L, -1))) }
		lua_pop(L, 1)
		if getfield(L, opts_idx, "open") == LUA_TBOOLEAN { open = toboolean(L, -1) != 0 }
		lua_pop(L, 1)
		if getfield(L, opts_idx, "ratio") == LUA_TNUMBER { ratio = f32(tonumber(L, -1)) }
		lua_pop(L, 1)
	}
	st := bind.split_state(&rt.states, k)
	st.open = open
	if ratio > 0 && st.ratio <= 0 { st.ratio = ratio }
	wdg.split_begin(ctx, k, axis, st, min_a, min_b, style, loc = lua_loc(L))
	ok, msg := pcall_body(L, primary_idx)
	if !ok {
		wdg.split_end(ctx, nil)
		lua_raise(L, msg)
	}
	show_second := wdg.split_second(ctx, k, st, style)
	err_msg := ""
	if show_second && secondary_idx != 0 {
		ok2, msg2 := pcall_body(L, secondary_idx)
		if !ok2 { err_msg = msg2 }
	}
	wdg.split_end(ctx, st)
	if err_msg != "" { lua_raise(L, err_msg) }
	return 0
}

@(private = "file")
l_tree :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	rt, ctx := require_active_ctx(L)
	k := lua_key(L, 1, ctx)
	n := type(L, 2) == LUA_TTABLE ? int(objlen(L, 2)) : 0
	nodes := make([]wdg.Tree_Node_View, n, ui.frame_allocator(ctx))
	for i in 1 ..= n {
		rawgeti(L, 2, c.int(i))
		if type(L, -1) == LUA_TTABLE {
			node := &nodes[i-1]
			abs := lua_absindex(L, -1)
			if getfield(L, abs, "id") == LUA_TNUMBER { node.id = u64(tonumber(L, -1)) }
			lua_pop(L, 1)
			if getfield(L, abs, "depth") == LUA_TNUMBER { node.depth = i32(tonumber(L, -1)) }
			lua_pop(L, 1)
			if getfield(L, abs, "label") == LUA_TSTRING { node.label = strings.clone(lua_to_str(L, -1), ui.frame_allocator(ctx)) }
			lua_pop(L, 1)
			if getfield(L, abs, "badge") == LUA_TSTRING { node.badge = strings.clone(lua_to_str(L, -1), ui.frame_allocator(ctx)) }
			lua_pop(L, 1)
			if getfield(L, abs, "has_children") == LUA_TBOOLEAN { node.has_children = toboolean(L, -1) != 0 }
			lua_pop(L, 1)
			if getfield(L, abs, "expanded") == LUA_TBOOLEAN { node.expanded = toboolean(L, -1) != 0 }
			lua_pop(L, 1)
			if getfield(L, abs, "selected") == LUA_TBOOLEAN { node.selected = toboolean(L, -1) != 0 }
			lua_pop(L, 1)
		}
		lua_pop(L, 1)
	}
	style: wdg.Tree_Style
	if gettop(L) >= 3 && type(L, 3) == LUA_TTABLE { fill_from_luau(L, 3, ctx, &style) }
	st := bind.tree_state(&rt.states, k)
	out := wdg.tree(ctx, k, st, nodes, style, loc = lua_loc(L))
	pushnumber(L, f64(out.selected_id))
	pushnumber(L, f64(out.toggled_id))
	pushnumber(L, f64(out.hovered_id))
	return 3
}

@(private = "file")
l_tree_branch_begin :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	_, ctx := require_active_ctx(L)
	k := lua_key(L, 1, ctx)
	label := lua_to_str(L, 2)
	depth := i32(tonumber(L, 3))
	open := gettop(L) >= 4 && type(L, 4) == LUA_TBOOLEAN && toboolean(L, 4) != 0
	selected := false
	badge := ""
	style: wdg.Tree_Style
	for i in 5 ..= gettop(L) {
		if type(L, i) == LUA_TBOOLEAN { selected = toboolean(L, i) != 0 }
		else if type(L, i) == LUA_TSTRING { badge = lua_to_str(L, i) }
		else if type(L, i) == LUA_TTABLE { fill_from_luau(L, i, ctx, &style) }
	}
	show, clicked := wdg.tree_branch_begin(ctx, k, label, depth, &open, selected, badge, nil, nil, style)
	pushboolean(L, open ? 1 : 0)
	pushboolean(L, show ? 1 : 0)
	pushboolean(L, clicked ? 1 : 0)
	return 3
}

@(private = "file")
l_tree_branch_end :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	_, ctx := require_active_ctx(L)
	wdg.tree_branch_end(ctx)
	return 0
}

@(private = "file")
l_tree_leaf :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	_, ctx := require_active_ctx(L)
	k := lua_key(L, 1, ctx)
	label := lua_to_str(L, 2)
	depth := i32(tonumber(L, 3))
	selected := gettop(L) >= 4 && type(L, 4) == LUA_TBOOLEAN && toboolean(L, 4) != 0
	trailing := ""
	style: wdg.Tree_Style
	for i in 4 ..= gettop(L) {
		if type(L, i) == LUA_TBOOLEAN { selected = toboolean(L, i) != 0 }
		else if type(L, i) == LUA_TSTRING { trailing = lua_to_str(L, i) }
		else if type(L, i) == LUA_TTABLE { fill_from_luau(L, i, ctx, &style) }
	}
	clicked := wdg.tree_leaf(ctx, k, label, depth, selected, trailing, nil, nil, style)
	pushboolean(L, clicked ? 1 : 0)
	return 1
}

@(private = "file")
table_cell_row_id :: proc(i: i32, _: rawptr) -> u64 {
	return u64(i) + 1
}

@(private = "file")
l_table :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	rt, ctx := require_active_ctx(L)
	k := lua_key(L, 1, ctx)
	if type(L, 2) != LUA_TTABLE { lua_raise(L, "wdg.table expects an array of columns") }
	nc := int(objlen(L, 2))
	cols := make([]wdg.Table_Column, nc, ui.frame_allocator(ctx))
	for i in 1 ..= nc {
		rawgeti(L, 2, c.int(i))
		if type(L, -1) == LUA_TSTRING {
			cols[i-1].title = strings.clone(lua_to_str(L, -1), ui.frame_allocator(ctx))
			cols[i-1].weight = 1
			cols[i-1].sortable = true
			cols[i-1].resizable = true
		} else if type(L, -1) == LUA_TTABLE {
			fill_from_luau(L, -1, ctx, &cols[i-1])
		}
		lua_pop(L, 1)
	}
	row_count := i32(tonumber(L, 3))
	render_idx: c.int = 0
	style: wdg.Table_Style
	for i in 4 ..= gettop(L) {
		if type(L, i) == LUA_TFUNCTION && render_idx == 0 { render_idx = i }
		else if type(L, i) == LUA_TTABLE { fill_from_luau(L, i, ctx, &style) }
	}
	st := bind.table_state(&rt.states, k)
	first, last, sort_changed, activated := wdg.table_begin(ctx, k, st, cols, row_count, table_cell_row_id, u64(row_count), nil, style, loc = lua_loc(L))
	for row in first ..< last {
		rid := table_cell_row_id(row, nil)
		_ = wdg.table_row_begin(ctx, st, row, rid)
		for ci in 0 ..< nc {
			wdg.table_cell_begin(ctx, st, i32(ci))
			if render_idx != 0 && type(L, render_idx) == LUA_TFUNCTION {
				pushvalue(L, render_idx)
				pushinteger(L, i64(row + 1))
				pushinteger(L, i64(ci + 1))
				pst := pcall(L, 2, 0)
				if pst != LUA_OK {
					msg := strings.clone(lua_to_str(L, -1), context.temp_allocator)
					lua_pop(L, 1)
					wdg.table_cell_end(ctx)
					wdg.table_row_end(ctx)
					wdg.table_end(ctx, st)
					lua_raise(L, msg)
				}
			}
			wdg.table_cell_end(ctx)
		}
		wdg.table_row_end(ctx)
	}
	wdg.table_end(ctx, st)
	pushinteger(L, i64(st.sort.col + 1))
	pushboolean(L, st.sort.desc ? 1 : 0)
	pushinteger(L, i64(activated + 1))
	_ = sort_changed
	return 3
}

// --- charts ---------------------------------------------------------------

@(private = "file")
parse_f32_array :: proc(L: ^Lua_State, idx: c.int, ctx: ^ui.Context) -> []f32 {
	if type(L, idx) != LUA_TTABLE { return nil }
	n := int(objlen(L, idx))
	out := make([]f32, n, ui.frame_allocator(ctx))
	for i in 1 ..= n {
		rawgeti(L, idx, c.int(i))
		if type(L, -1) == LUA_TNUMBER { out[i-1] = f32(tonumber(L, -1)) }
		lua_pop(L, 1)
	}
	return out
}

@(private = "file")
parse_string_array :: proc(L: ^Lua_State, idx: c.int, ctx: ^ui.Context) -> []string {
	if type(L, idx) != LUA_TTABLE { return nil }
	n := int(objlen(L, idx))
	out := make([]string, n, ui.frame_allocator(ctx))
	for i in 1 ..= n {
		rawgeti(L, idx, c.int(i))
		if type(L, -1) == LUA_TSTRING { out[i-1] = strings.clone(lua_to_str(L, -1), ui.frame_allocator(ctx)) }
		lua_pop(L, 1)
	}
	return out
}

@(private = "file")
fill_chart_style :: proc(L: ^Lua_State, idx: c.int, ctx: ^ui.Context, style: ^wdg.Chart_Style) {
	if idx == 0 || type(L, idx) != LUA_TTABLE { return }
	fill_from_luau(L, idx, ctx, style)
	abs := lua_absindex(L, idx)
	if getfield(L, abs, "palette") == LUA_TTABLE {
		for i in 0 ..< 8 {
			rawgeti(L, -1, c.int(i + 1))
			if type(L, -1) == LUA_TNUMBER { style.palette[i] = ui.Packed_Color(u32(tonumber(L, -1))) }
			lua_pop(L, 1)
		}
	}
	lua_pop(L, 1)
}

@(private = "file")
l_bar_chart :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	_, ctx := require_active_ctx(L)
	k := lua_key(L, 1, ctx)
	categories := parse_string_array(L, 2, ctx)
	n := type(L, 3) == LUA_TTABLE ? int(objlen(L, 3)) : 0
	series := make([]wdg.Bar_Series, n, ui.frame_allocator(ctx))
	for i in 1 ..= n {
		rawgeti(L, 3, c.int(i))
		if type(L, -1) == LUA_TTABLE {
			abs := lua_absindex(L, -1)
			s := &series[i-1]
			if getfield(L, abs, "label") == LUA_TSTRING { s.label = strings.clone(lua_to_str(L, -1), ui.frame_allocator(ctx)) }
			lua_pop(L, 1)
			if getfield(L, abs, "color") == LUA_TNUMBER { s.color = ui.Packed_Color(u32(tonumber(L, -1))) }
			lua_pop(L, 1)
			if getfield(L, abs, "values") == LUA_TTABLE {
				s.values = parse_f32_array(L, -1, ctx)
			}
			lua_pop(L, 1)
		}
		lua_pop(L, 1)
	}
	mode := wdg.Bar_Mode.Grouped
	horizontal := false
	title := ""
	show_legend := true
	style: wdg.Chart_Style
	if gettop(L) >= 4 && type(L, 4) == LUA_TTABLE {
		fill_chart_style(L, 4, ctx, &style)
		abs := lua_absindex(L, 4)
		if getfield(L, abs, "mode") == LUA_TSTRING {
			if strings.equal_fold(lua_to_str(L, -1), "stacked") { mode = .Stacked }
		}
		lua_pop(L, 1)
		if getfield(L, abs, "horizontal") == LUA_TBOOLEAN { horizontal = toboolean(L, -1) != 0 }
		lua_pop(L, 1)
		if getfield(L, abs, "title") == LUA_TSTRING { title = lua_to_str(L, -1) }
		lua_pop(L, 1)
		if getfield(L, abs, "show_legend") == LUA_TBOOLEAN { show_legend = toboolean(L, -1) != 0 }
		lua_pop(L, 1)
	}
	wdg.bar_chart(ctx, k, categories, series, mode, horizontal, style, title, show_legend, loc = lua_loc(L))
	return 0
}

@(private = "file")
l_line_plot :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	_, ctx := require_active_ctx(L)
	k := lua_key(L, 1, ctx)
	n := type(L, 2) == LUA_TTABLE ? int(objlen(L, 2)) : 0
	series := make([]wdg.Line_Series, n, ui.frame_allocator(ctx))
	for i in 1 ..= n {
		rawgeti(L, 2, c.int(i))
		if type(L, -1) == LUA_TTABLE {
			abs := lua_absindex(L, -1)
			s := &series[i-1]
			if getfield(L, abs, "label") == LUA_TSTRING { s.label = strings.clone(lua_to_str(L, -1), ui.frame_allocator(ctx)) }
			lua_pop(L, 1)
			if getfield(L, abs, "color") == LUA_TNUMBER { s.color = ui.Packed_Color(u32(tonumber(L, -1))) }
			lua_pop(L, 1)
			if getfield(L, abs, "fill_area") == LUA_TBOOLEAN { s.fill_area = toboolean(L, -1) != 0 }
			lua_pop(L, 1)
			if getfield(L, abs, "smooth") == LUA_TBOOLEAN { s.smooth = toboolean(L, -1) != 0 }
			lua_pop(L, 1)
			if getfield(L, abs, "stroke_w") == LUA_TNUMBER { s.stroke_w = ui.dp(ctx, f32(tonumber(L, -1))) }
			lua_pop(L, 1)
			if getfield(L, abs, "xs") == LUA_TTABLE { s.xs = parse_f32_array(L, -1, ctx) }
			lua_pop(L, 1)
			if getfield(L, abs, "ys") == LUA_TTABLE { s.ys = parse_f32_array(L, -1, ctx) }
			lua_pop(L, 1)
		}
		lua_pop(L, 1)
	}
	opts := wdg.Line_Plot_Opts{auto_y = true, show_grid = true, show_legend = true, show_crosshair = true}
	style: wdg.Chart_Style
	if gettop(L) >= 3 && type(L, 3) == LUA_TTABLE {
		fill_from_luau(L, 3, ctx, &opts)
		abs := lua_absindex(L, 3)
		if getfield(L, abs, "ref_lines") == LUA_TTABLE {
			rn := int(objlen(L, -1))
			refs := make([]wdg.Ref_Line, rn, ui.frame_allocator(ctx))
			for ri in 1 ..= rn {
				rawgeti(L, -1, c.int(ri))
				if type(L, -1) == LUA_TTABLE {
					ref := &refs[ri-1]
					rabs := lua_absindex(L, -1)
					if getfield(L, rabs, "value") == LUA_TNUMBER { ref.value = f32(tonumber(L, -1)) }
					lua_pop(L, 1)
					if getfield(L, rabs, "label") == LUA_TSTRING { ref.label = strings.clone(lua_to_str(L, -1), ui.frame_allocator(ctx)) }
					lua_pop(L, 1)
					if getfield(L, rabs, "color") == LUA_TNUMBER { ref.color = ui.Packed_Color(u32(tonumber(L, -1))) }
					lua_pop(L, 1)
					if getfield(L, rabs, "dashed") == LUA_TBOOLEAN { ref.dashed = toboolean(L, -1) != 0 }
					lua_pop(L, 1)
				}
				lua_pop(L, 1)
			}
			opts.ref_lines = refs
		}
		lua_pop(L, 1)
		if getfield(L, abs, "style") == LUA_TTABLE { fill_chart_style(L, lua_absindex(L, -1), ctx, &style) }
		lua_pop(L, 1)
	}
	if gettop(L) >= 4 && type(L, 4) == LUA_TTABLE { fill_chart_style(L, 4, ctx, &style) }
	wdg.line_plot(ctx, k, series, opts, style, loc = lua_loc(L))
	return 0
}

@(private = "file")
l_radar_chart :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	_, ctx := require_active_ctx(L)
	k := lua_key(L, 1, ctx)
	axes := parse_string_array(L, 2, ctx)
	n := type(L, 3) == LUA_TTABLE ? int(objlen(L, 3)) : 0
	series := make([]wdg.Radar_Series, n, ui.frame_allocator(ctx))
	for i in 1 ..= n {
		rawgeti(L, 3, c.int(i))
		if type(L, -1) == LUA_TTABLE {
			abs := lua_absindex(L, -1)
			s := &series[i-1]
			if getfield(L, abs, "label") == LUA_TSTRING { s.label = strings.clone(lua_to_str(L, -1), ui.frame_allocator(ctx)) }
			lua_pop(L, 1)
			if getfield(L, abs, "color") == LUA_TNUMBER { s.color = ui.Packed_Color(u32(tonumber(L, -1))) }
			lua_pop(L, 1)
			if getfield(L, abs, "fill_alpha") == LUA_TNUMBER { s.fill_alpha = f32(tonumber(L, -1)) }
			lua_pop(L, 1)
			if getfield(L, abs, "values") == LUA_TTABLE { s.values = parse_f32_array(L, -1, ctx) }
			lua_pop(L, 1)
		}
		lua_pop(L, 1)
	}
	rings: i32 = 4
	title := ""
	show_legend := true
	style: wdg.Chart_Style
	if gettop(L) >= 4 && type(L, 4) == LUA_TTABLE {
		fill_chart_style(L, 4, ctx, &style)
		abs := lua_absindex(L, 4)
		if getfield(L, abs, "rings") == LUA_TNUMBER { rings = i32(tonumber(L, -1)) }
		lua_pop(L, 1)
		if getfield(L, abs, "title") == LUA_TSTRING { title = lua_to_str(L, -1) }
		lua_pop(L, 1)
		if getfield(L, abs, "show_legend") == LUA_TBOOLEAN { show_legend = toboolean(L, -1) != 0 }
		lua_pop(L, 1)
	}
	wdg.radar_chart(ctx, k, axes, series, rings, style, title, show_legend, loc = lua_loc(L))
	return 0
}

@(private = "file")
l_donut_chart :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	_, ctx := require_active_ctx(L)
	k := lua_key(L, 1, ctx)
	n := type(L, 2) == LUA_TTABLE ? int(objlen(L, 2)) : 0
	slices := make([]wdg.Donut_Slice, n, ui.frame_allocator(ctx))
	for i in 1 ..= n {
		rawgeti(L, 2, c.int(i))
		if type(L, -1) == LUA_TTABLE {
			abs := lua_absindex(L, -1)
			s := &slices[i-1]
			if getfield(L, abs, "label") == LUA_TSTRING { s.label = strings.clone(lua_to_str(L, -1), ui.frame_allocator(ctx)) }
			lua_pop(L, 1)
			if getfield(L, abs, "value") == LUA_TNUMBER { s.value = f32(tonumber(L, -1)) }
			lua_pop(L, 1)
			if getfield(L, abs, "color") == LUA_TNUMBER { s.color = ui.Packed_Color(u32(tonumber(L, -1))) }
			lua_pop(L, 1)
		}
		lua_pop(L, 1)
	}
	inner_ratio: f32 = 0.62
	gap_rad: f32 = 0
	show_legend := true
	title := ""
	style: wdg.Chart_Style
	if gettop(L) >= 3 && type(L, 3) == LUA_TTABLE {
		fill_chart_style(L, 3, ctx, &style)
		abs := lua_absindex(L, 3)
		if getfield(L, abs, "inner_ratio") == LUA_TNUMBER { inner_ratio = f32(tonumber(L, -1)) }
		lua_pop(L, 1)
		if getfield(L, abs, "gap_rad") == LUA_TNUMBER { gap_rad = f32(tonumber(L, -1)) }
		lua_pop(L, 1)
		if getfield(L, abs, "show_legend") == LUA_TBOOLEAN { show_legend = toboolean(L, -1) != 0 }
		lua_pop(L, 1)
		if getfield(L, abs, "title") == LUA_TSTRING { title = lua_to_str(L, -1) }
		lua_pop(L, 1)
	}
	wdg.donut_chart(ctx, k, slices, inner_ratio, gap_rad, show_legend, style, title, loc = lua_loc(L))
	return 0
}

@(private = "file")
l_ring_gauge :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	_, ctx := require_active_ctx(L)
	k := lua_key(L, 1, ctx)
	n := type(L, 2) == LUA_TTABLE ? int(objlen(L, 2)) : 0
	arcs := make([]wdg.Ring_Arc, n, ui.frame_allocator(ctx))
	for i in 1 ..= n {
		rawgeti(L, 2, c.int(i))
		if type(L, -1) == LUA_TTABLE {
			abs := lua_absindex(L, -1)
			a := &arcs[i-1]
			if getfield(L, abs, "fraction") == LUA_TNUMBER { a.fraction = f32(tonumber(L, -1)) }
			lua_pop(L, 1)
			if getfield(L, abs, "color") == LUA_TNUMBER { a.color = ui.Packed_Color(u32(tonumber(L, -1))) }
			lua_pop(L, 1)
			if getfield(L, abs, "track_color") == LUA_TNUMBER { a.track_color = ui.Packed_Color(u32(tonumber(L, -1))) }
			lua_pop(L, 1)
		}
		lua_pop(L, 1)
	}
	center_title := gettop(L) >= 3 && type(L, 3) == LUA_TSTRING ? lua_to_str(L, 3) : ""
	center_sub := gettop(L) >= 4 && type(L, 4) == LUA_TSTRING ? lua_to_str(L, 4) : ""
	style: wdg.Chart_Style
	for i in 3 ..= gettop(L) {
		if type(L, i) == LUA_TTABLE { fill_chart_style(L, i, ctx, &style) }
	}
	wdg.ring_gauge(ctx, k, arcs, center_title, center_sub, style)
	return 0
}

@(private)
register_extra_widget_bindings :: proc(L: ^Lua_State) {
	register_fn(L, "status_bar", l_status_bar)
	register_fn(L, "bottom_nav", l_bottom_nav)
	register_fn(L, "breadcrumb", l_breadcrumb)
	register_fn(L, "banner", l_banner)
	register_fn(L, "toast_dismiss", l_toast_dismiss)
	register_fn(L, "settings_row_label", l_settings_row_label)
	register_fn(L, "text_title", l_text_title)
	register_fn(L, "text_body", l_text_body)
	register_fn(L, "text_small", l_text_small)
	register_fn(L, "text_caption", l_text_caption)
	register_fn(L, "text_field", l_text_field)
	register_fn(L, "sash", l_sash)
	register_fn(L, "tooltip", l_tooltip)
	register_fn(L, "menu", l_menu)
	register_fn(L, "multi_select", l_multi_select)
	register_fn(L, "split_pane", l_split_pane)
	register_fn(L, "tree", l_tree)
	register_fn(L, "tree_branch_begin", l_tree_branch_begin)
	register_fn(L, "tree_branch_end", l_tree_branch_end)
	register_fn(L, "tree_leaf", l_tree_leaf)
	register_fn(L, "table", l_table)
	register_fn(L, "bar_chart", l_bar_chart)
	register_fn(L, "line_plot", l_line_plot)
	register_fn(L, "radar_chart", l_radar_chart)
	register_fn(L, "donut_chart", l_donut_chart)
	register_fn(L, "ring_gauge", l_ring_gauge)
}
