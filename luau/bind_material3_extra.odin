package luau

// Extended Material 3 Luau bindings.
//
// Procs with plain values, generic `in_out` pointers (`^bool`, `^f32`, `^Enum`,
// `^Struct`), and `@(deferred_in)` scopes are bound automatically via
// `chiib:bindings` (`bind.add_proc` / `bind.add_scope_proc`). Only widgets
// needing Luau-specific ergonomics (the `on_filter` trampoline, Lucide icon
// name resolution, 1-based Luau indexing, or non-zero defaults) keep small
// manual wrappers.

import "core:c"
import "core:strings"
import bind "chiib:bindings"
import ui "chiib:ui"
import m3 "chiib:widgets/material3"

@(private = "file")
register_m3_fn :: proc(L: ^Lua_State, name: cstring, fn: Lua_CFunction) {
	pushcclosure(L, fn, name, 0)
	setfield(L, -2, name)
}

@(private = "file")
call_luau_body :: proc(L: ^Lua_State, fn_idx: c.int) -> string {
	pushvalue(L, fn_idx)
	if pcall(L, 0, 0) != LUA_OK {
		msg := strings.clone(lua_to_str(L, -1), context.temp_allocator)
		lua_pop(L, 1)
		return msg
	}
	return ""
}

// Sparse role-name table override for typography_scope.
@(private = "file")
l_m3_typography_scope :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	_, ctx := require_active_ctx(L)
	if type(L, 1) != LUA_TTABLE || gettop(L) < 2 || type(L, 2) != LUA_TFUNCTION {
		lua_raise(L, "material3.typography_scope expects (overrides, body)")
	}
	typo := m3.current_typography(ctx)
	role_names := [m3.Type_Role]cstring{
		.Display_Large   = "display_large",
		.Display_Medium  = "display_medium",
		.Display_Small   = "display_small",
		.Headline_Large  = "headline_large",
		.Headline_Medium = "headline_medium",
		.Headline_Small  = "headline_small",
		.Title_Large     = "title_large",
		.Title_Medium    = "title_medium",
		.Title_Small     = "title_small",
		.Body_Large      = "body_large",
		.Body_Medium     = "body_medium",
		.Body_Small      = "body_small",
		.Label_Large     = "label_large",
		.Label_Medium    = "label_medium",
		.Label_Small     = "label_small",
	}
	for rname, role in role_names {
		if getfield(L, 1, rname) == LUA_TTABLE {
			fill_from_luau(L, -1, ctx, &typo[role])
		}
		lua_pop(L, 1)
	}
	m3.typography_push(ctx, typo)
	err := call_luau_body(L, 2)
	m3.typography_pop(ctx)
	if err != "" { lua_raise(L, err) }
	return 0
}

@(private = "file")
parse_m3_button_variant :: proc(L: ^Lua_State, idx: c.int) -> m3.Button_Variant {
	if type(L, idx) != LUA_TSTRING { return .Filled }
	switch lua_to_str(L, idx) {
	case "tonal":    return .Tonal
	case "outlined": return .Outlined
	case "text":     return .Text
	case "elevated": return .Elevated
	case "danger":   return .Danger
	}
	return .Filled
}

// Scopes that also return a click/back boolean alongside running the body.
@(private = "file")
l_m3_button_scope :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	_, ctx := require_active_ctx(L)
	k := lua_key(L, 1, ctx)
	variant := m3.Button_Variant.Filled
	opts: m3.Button_Opts
	body_idx: c.int = 2
	if type(L, 2) == LUA_TSTRING {
		variant = parse_m3_button_variant(L, 2)
		body_idx = 3
	}
	if gettop(L) >= body_idx && type(L, body_idx) == LUA_TTABLE {
		fill_from_luau(L, body_idx, ctx, &opts)
		body_idx += 1
	}
	if gettop(L) < body_idx || type(L, body_idx) != LUA_TFUNCTION {
		lua_raise(L, "material3.button_scope expects (key, variant?, opts?, body)")
	}
	_, clicked := m3.button_begin(ctx, k, variant, opts, loc = lua_loc(L))
	err := call_luau_body(L, body_idx)
	m3.button_end(ctx)
	if err != "" { lua_raise(L, err) }
	pushboolean(L, clicked ? 1 : 0)
	return 1
}

@(private = "file")
l_m3_card :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	_, ctx := require_active_ctx(L)
	k := lua_key(L, 1, ctx)
	variant := m3.Card_Variant.Elevated
	opts: m3.Card_Opts
	body_idx: c.int = 2
	if type(L, 2) == LUA_TSTRING {
		switch lua_to_str(L, 2) {
		case "filled":   variant = .Filled
		case "outlined": variant = .Outlined
		}
		body_idx = 3
	}
	if gettop(L) >= body_idx && type(L, body_idx) == LUA_TTABLE {
		fill_from_luau(L, body_idx, ctx, &opts)
		body_idx += 1
	}
	if gettop(L) < body_idx || type(L, body_idx) != LUA_TFUNCTION {
		lua_raise(L, "material3.card expects (key, variant?, opts?, body)")
	}
	_, clicked := m3.card_begin(ctx, k, variant, opts, loc = lua_loc(L))
	err := call_luau_body(L, body_idx)
	m3.card_end(ctx)
	if err != "" { lua_raise(L, err) }
	pushboolean(L, clicked ? 1 : 0)
	return 1
}

@(private = "file")
l_m3_top_bar_scope :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	_, ctx := require_active_ctx(L)
	k := lua_key(L, 1, ctx)
	title := lua_to_str(L, 2)
	opts: m3.Top_Bar_Opts
	body_idx: c.int = 3
	if gettop(L) >= 3 && type(L, 3) == LUA_TTABLE {
		fill_from_luau(L, 3, ctx, &opts)
		body_idx = 4
	}
	if gettop(L) < body_idx || type(L, body_idx) != LUA_TFUNCTION {
		lua_raise(L, "material3.top_bar_scope expects (key, title, opts?, body)")
	}
	back := false
	err := ""
	if m3.top_bar_scope(ctx, k, title, opts, &back) {
		err = call_luau_body(L, body_idx)
	}
	if err != "" { lua_raise(L, err) }
	pushboolean(L, back ? 1 : 0)
	return 1
}

// Text field needs rt.states managed text buffer + Luau on_filter trampoline.
@(private = "file")
l_m3_text_field :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	rt, ctx := require_active_ctx(L)
	k := lua_key(L, 1, ctx)
	val := lua_to_str(L, 2)
	variant := m3.Text_Field_Variant.Outlined
	opts: m3.Text_Field_Opts
	opt_idx: c.int = 3
	if gettop(L) >= 3 && type(L, 3) == LUA_TSTRING {
		if lua_to_str(L, 3) == "filled" { variant = .Filled }
		opt_idx = 4
	}
	bridge: Luau_Filter_Bridge
	has_filter := false
	if gettop(L) >= opt_idx && type(L, opt_idx) == LUA_TTABLE {
		fill_from_luau(L, opt_idx, ctx, &opts)
		ft := getfield(L, opt_idx, "on_filter")
		if ft == LUA_TFUNCTION {
			bridge = Luau_Filter_Bridge{L = L, fn_idx = gettop(L)}
			opts.on_filter = luau_text_filter_trampoline
			opts.filter_user = &bridge
			has_filter = true
		} else if ft != LUA_TNIL {
			lua_pop(L, 1)
			lua_raise(L, "material3.text_field opts.on_filter must be a function")
		} else {
			lua_pop(L, 1)
		}
	}
	st := bind.material3_search_bar_state(&rt.states, k)
	if string(st.text[:]) != val {
		clear(&st.text)
		append(&st.text, ..transmute([]u8)val)
		st.head = i32(len(st.text))
	}
	changed, submitted := m3.text_field(ctx, k, st, variant, opts, loc = lua_loc(L))
	if has_filter { lua_pop(L, 1) }
	if len(bridge.err_msg) > 0 { lua_raise(L, bridge.err_msg) }
	lua_push_str(L, string(st.text[:]))
	pushboolean(L, changed ? 1 : 0)
	pushboolean(L, submitted ? 1 : 0)
	return 3
}

// Progress indicators default omitted `value` to -1 (indeterminate).
@(private = "file")
l_m3_progress_linear :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	_, ctx := require_active_ctx(L)
	k := lua_key(L, 1, ctx)
	val := gettop(L) >= 2 && type(L, 2) == LUA_TNUMBER ? f32(tonumber(L, 2)) : f32(-1)
	m3.progress_linear(ctx, k, val, loc = lua_loc(L))
	return 0
}

@(private = "file")
l_m3_progress_circular :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	_, ctx := require_active_ctx(L)
	k := lua_key(L, 1, ctx)
	val := gettop(L) >= 2 && type(L, 2) == LUA_TNUMBER ? f32(tonumber(L, 2)) : f32(-1)
	sz := gettop(L) >= 3 && type(L, 3) == LUA_TNUMBER ? f32(tonumber(L, 3)) : f32(40)
	sw := gettop(L) >= 4 && type(L, 4) == LUA_TNUMBER ? f32(tonumber(L, 4)) : f32(4)
	m3.progress_circular(ctx, k, val, sz, sw, loc = lua_loc(L))
	return 0
}

// Widgets resolving Lucide icon names by string (and 1-based Luau indices).
@(private = "file")
l_m3_icon_button :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	_, ctx := require_active_ctx(L)
	k := lua_key(L, 1, ctx)
	variant := m3.Icon_Button_Variant.Standard
	opts: m3.Icon_Button_Opts
	opt_idx: c.int = 2
	if gettop(L) >= 2 && type(L, 2) == LUA_TSTRING {
		switch lua_to_str(L, 2) {
		case "filled":   variant = .Filled
		case "tonal":    variant = .Tonal
		case "outlined": variant = .Outlined
		}
		opt_idx = 3
	}
	if gettop(L) >= opt_idx && type(L, opt_idx) == LUA_TTABLE {
		fill_from_luau(L, opt_idx, ctx, &opts)
		if len(opts.icon) > 0 { opts.draw_icon, opts.icon_user = resolve_lucide_icon(opts.icon) }
	}
	pushboolean(L, m3.icon_button(ctx, k, variant, opts, loc = lua_loc(L)) ? 1 : 0)
	return 1
}

@(private = "file")
l_m3_assist_chip :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	_, ctx := require_active_ctx(L)
	k := lua_key(L, 1, ctx)
	label := lua_to_str(L, 2)
	opts: m3.Chip_Opts
	if gettop(L) >= 3 && type(L, 3) == LUA_TTABLE {
		fill_from_luau(L, 3, ctx, &opts)
		if len(opts.icon) > 0 { opts.draw_icon, opts.icon_user = resolve_lucide_icon(opts.icon) }
	}
	pushboolean(L, m3.assist_chip(ctx, k, label, opts, loc = lua_loc(L)) ? 1 : 0)
	return 1
}

@(private = "file")
l_m3_suggestion_chip :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	_, ctx := require_active_ctx(L)
	k := lua_key(L, 1, ctx)
	label := lua_to_str(L, 2)
	opts: m3.Chip_Opts
	if gettop(L) >= 3 && type(L, 3) == LUA_TTABLE {
		fill_from_luau(L, 3, ctx, &opts)
		if len(opts.icon) > 0 { opts.draw_icon, opts.icon_user = resolve_lucide_icon(opts.icon) }
	}
	pushboolean(L, m3.suggestion_chip(ctx, k, label, opts, loc = lua_loc(L)) ? 1 : 0)
	return 1
}

@(private = "file")
l_m3_input_chip :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	_, ctx := require_active_ctx(L)
	k := lua_key(L, 1, ctx)
	label := lua_to_str(L, 2)
	sel := gettop(L) >= 3 && type(L, 3) == LUA_TBOOLEAN && toboolean(L, 3) != 0
	dism := gettop(L) >= 4 && type(L, 4) == LUA_TBOOLEAN ? (toboolean(L, 4) != 0) : true
	opts: m3.Chip_Opts
	if gettop(L) >= 5 && type(L, 5) == LUA_TTABLE {
		fill_from_luau(L, 5, ctx, &opts)
		if len(opts.icon) > 0 { opts.draw_icon, opts.icon_user = resolve_lucide_icon(opts.icon) }
	}
	clicked, dismissed := m3.input_chip(ctx, k, label, sel, dism, opts, loc = lua_loc(L))
	pushboolean(L, clicked ? 1 : 0)
	pushboolean(L, dismissed ? 1 : 0)
	return 2
}

@(private = "file")
l_m3_tabs :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	_, ctx := require_active_ctx(L)
	k := lua_key(L, 1, ctx)
	if type(L, 2) != LUA_TTABLE { lua_raise(L, "material3.tabs expects items array") }
	n := int(objlen(L, 2))
	items := make([]m3.Tab_Item, n, ui.frame_allocator(ctx))
	for i in 1 ..= n {
		rawgeti(L, 2, c.int(i))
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
	active := i32(tonumber(L, 3)) - 1
	variant := m3.Tab_Variant.Primary
	if gettop(L) >= 4 && type(L, 4) == LUA_TSTRING && lua_to_str(L, 4) == "secondary" { variant = .Secondary }
	changed := m3.tabs(ctx, k, items, &active, variant, loc = lua_loc(L))
	pushinteger(L, i64(active + 1))
	pushboolean(L, changed ? 1 : 0)
	return 2
}

@(private = "file")
l_m3_nav_drawer :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	_, ctx := require_active_ctx(L)
	k := lua_key(L, 1, ctx)
	if type(L, 2) != LUA_TTABLE { lua_raise(L, "material3.nav_drawer expects items array") }
	n := int(objlen(L, 2))
	items := make([]m3.Nav_Drawer_Item, n, ui.frame_allocator(ctx))
	for i in 1 ..= n {
		rawgeti(L, 2, c.int(i))
		if type(L, -1) == LUA_TTABLE {
			fill_from_luau(L, -1, ctx, &items[i-1])
			if len(items[i-1].icon) > 0 {
				items[i-1].draw_icon, items[i-1].icon_user = resolve_lucide_icon(items[i-1].icon)
			}
		}
		lua_pop(L, 1)
	}
	active := i32(tonumber(L, 3)) - 1
	open := true
	variant := m3.Nav_Drawer_Variant.Standard
	header := ""
	width_dp: f32 = 300
	if gettop(L) >= 4 && type(L, 4) == LUA_TTABLE {
		if getfield(L, 4, "open") == LUA_TBOOLEAN { open = toboolean(L, -1) != 0 }
		lua_pop(L, 1)
		if getfield(L, 4, "variant") == LUA_TSTRING && lua_to_str(L, -1) == "modal" { variant = .Modal }
		lua_pop(L, 1)
		if getfield(L, 4, "header") == LUA_TSTRING { header = strings.clone(lua_to_str(L, -1), ui.frame_allocator(ctx)) }
		lua_pop(L, 1)
		if getfield(L, 4, "width_dp") == LUA_TNUMBER { width_dp = f32(tonumber(L, -1)) }
		lua_pop(L, 1)
	}
	changed := m3.nav_drawer(ctx, k, items, &active, &open, variant, header, width_dp, loc = lua_loc(L))
	pushinteger(L, i64(active + 1))
	pushboolean(L, changed ? 1 : 0)
	pushboolean(L, open ? 1 : 0)
	return 3
}

@(private = "file")
l_m3_menu :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	_, ctx := require_active_ctx(L)
	k := lua_key(L, 1, ctx)
	anchor := lua_key(L, 2, ctx)
	open := toboolean(L, 3) != 0
	if type(L, 4) != LUA_TTABLE { lua_raise(L, "material3.menu expects items array") }
	n := int(objlen(L, 4))
	items := make([]m3.Menu_Item, n, ui.frame_allocator(ctx))
	for i in 1 ..= n {
		rawgeti(L, 4, c.int(i))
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
	min_w := gettop(L) >= 5 && type(L, 5) == LUA_TNUMBER ? f32(tonumber(L, 5)) : f32(160)
	picked := m3.menu(ctx, k, anchor, &open, items, min_w, loc = lua_loc(L))
	pushinteger(L, i64(picked >= 0 ? picked + 1 : 0))
	pushboolean(L, open ? 1 : 0)
	return 2
}

@(private)
register_material3_extra_bindings :: proc(rt: ^Runtime) {
	L := rt.L

	// Auto-bound via generic `chiib:bindings` (including `in_out` pointers & scopes).
	mod := bind.register_module(&rt.builtin_bindings, "material3_extra")
	bind.add_proc(mod, "window_size_class", "Material 3 window width class.", m3.window_size_class)
	bind.add_scope_proc(mod, "shapes_scope", "Material 3 shapes scope.", m3.shapes_scope, m3.shapes_scope_end)
	bind.add_scope_proc(mod, "motion_scope", "Material 3 motion scope.", m3.motion_scope, m3.motion_scope_end)
	bind.add_scope_proc(mod, "list_tile_scope", "Composable Material 3 list tile scope.", m3.list_tile_scope, m3.list_tile_scope_end)
	bind.add_proc(mod, "toggle", "Material 3 switch.", m3.toggle)
	bind.add_proc(mod, "checkbox", "Material 3 checkbox.", m3.checkbox)
	bind.add_proc(mod, "checkbox_tristate", "Material 3 tri-state checkbox.", m3.checkbox_tristate)
	bind.add_proc(mod, "radio", "Material 3 radio button.", m3.radio)
	bind.add_proc(mod, "slider", "Material 3 slider.", m3.slider)
	bind.add_proc(mod, "range_slider", "Material 3 two-thumb range slider.", m3.range_slider)
	bind.add_proc(mod, "badge_dot", "Material 3 6dp notification dot badge.", m3.badge_dot)
	bind.add_proc(mod, "badge_count", "Material 3 numeric count badge.", m3.badge_count)
	bind.add_proc(mod, "tooltip", "Material 3 plain or rich tooltip.", m3.tooltip)
	bind.add_proc(mod, "date_picker", "Material 3 calendar date picker.", m3.date_picker)
	bind.add_proc(mod, "time_picker", "Material 3 time picker.", m3.time_picker)
	mount_binding_module_into_table(L, mod)

	// Manual wrappers only where Luau-specific ergonomics apply.
	register_m3_fn(L, "typography_scope", l_m3_typography_scope)
	register_m3_fn(L, "button_scope", l_m3_button_scope)
	register_m3_fn(L, "card", l_m3_card)
	register_m3_fn(L, "top_bar_scope", l_m3_top_bar_scope)
	register_m3_fn(L, "icon_button", l_m3_icon_button)
	register_m3_fn(L, "text_field", l_m3_text_field)
	register_m3_fn(L, "progress_linear", l_m3_progress_linear)
	register_m3_fn(L, "progress_circular", l_m3_progress_circular)
	register_m3_fn(L, "assist_chip", l_m3_assist_chip)
	register_m3_fn(L, "suggestion_chip", l_m3_suggestion_chip)
	register_m3_fn(L, "input_chip", l_m3_input_chip)
	register_m3_fn(L, "tabs", l_m3_tabs)
	register_m3_fn(L, "nav_drawer", l_m3_nav_drawer)
	register_m3_fn(L, "menu", l_m3_menu)
	register_m3_fn(L, "filter_digits", l_filter_digits)
	register_m3_fn(L, "filter_int", l_filter_int)
	register_m3_fn(L, "filter_decimal", l_filter_decimal)
	register_m3_fn(L, "filter_uppercase", l_filter_uppercase)
}
