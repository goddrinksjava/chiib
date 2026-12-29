package luau

import "core:c"
import "core:strings"
import bind "chiib:bindings"
import ic "chiib:icons"
import ui "chiib:ui"
import wdg "chiib:widgets"
import t "chiib:text"

@(private = "file")
register_fn :: proc(L: ^Lua_State, name: cstring, fn: Lua_CFunction) {
	pushcclosure(L, fn, name, 0)
	setfield(L, -2, name)
}

@(private = "file")
l_button :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	_, ctx := require_active_ctx(L)
	k := lua_key(L, 1, ctx)
	label := lua_to_str(L, 2)
	variant := wdg.Button_Variant.Default
	if gettop(L) >= 3 && type(L, 3) == LUA_TSTRING {
		switch lua_to_str(L, 3) {
		case "default":   variant = .Default
		case "primary":   variant = .Primary
		case "secondary": variant = .Secondary
		case "ghost":     variant = .Ghost
		case "danger":    variant = .Danger
		}
	}
	style: wdg.Button_Style
	if gettop(L) >= 4 && type(L, 4) == LUA_TTABLE { fill_from_luau(L, 4, ctx, &style) }
	clicked := wdg.button(ctx, k, label, variant, style, loc = lua_loc(L))
	pushboolean(L, clicked ? 1 : 0)
	return 1
}

@(private = "file")
l_checkbox :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	_, ctx := require_active_ctx(L)
	k := lua_key(L, 1, ctx)
	label := lua_to_str(L, 2)
	val := toboolean(L, 3) != 0
	style: wdg.Checkbox_Style
	if gettop(L) >= 4 && type(L, 4) == LUA_TTABLE { fill_from_luau(L, 4, ctx, &style) }
	changed := wdg.checkbox(ctx, k, label, &val, style, loc = lua_loc(L))
	pushboolean(L, val ? 1 : 0)
	pushboolean(L, changed ? 1 : 0)
	return 2
}

@(private = "file")
l_toggle :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	_, ctx := require_active_ctx(L)
	k := lua_key(L, 1, ctx)
	label := lua_to_str(L, 2)
	val := toboolean(L, 3) != 0
	style: wdg.Toggle_Style
	if gettop(L) >= 4 && type(L, 4) == LUA_TTABLE { fill_from_luau(L, 4, ctx, &style) }
	changed := wdg.toggle(ctx, k, label, &val, style, loc = lua_loc(L))
	pushboolean(L, val ? 1 : 0)
	pushboolean(L, changed ? 1 : 0)
	return 2
}

@(private = "file")
l_radio :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	_, ctx := require_active_ctx(L)
	k := lua_key(L, 1, ctx)
	label := lua_to_str(L, 2)
	selected := toboolean(L, 3) != 0
	style: wdg.Radio_Style
	if gettop(L) >= 4 && type(L, 4) == LUA_TTABLE { fill_from_luau(L, 4, ctx, &style) }
	clicked := wdg.radio(ctx, k, label, selected, style, loc = lua_loc(L))
	pushboolean(L, clicked ? 1 : 0)
	return 1
}

@(private = "file")
l_chip :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	_, ctx := require_active_ctx(L)
	k := lua_key(L, 1, ctx)
	label := lua_to_str(L, 2)
	active := toboolean(L, 3) != 0
	style: wdg.Chip_Style
	if gettop(L) >= 4 && type(L, 4) == LUA_TTABLE { fill_from_luau(L, 4, ctx, &style) }
	clicked := wdg.chip(ctx, k, label, active, style, loc = lua_loc(L))
	pushboolean(L, clicked ? 1 : 0)
	return 1
}

@(private = "file")
l_slider :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	_, ctx := require_active_ctx(L)
	k := lua_key(L, 1, ctx)
	val := f32(tonumber(L, 2))
	lo := f32(tonumber(L, 3))
	hi := f32(tonumber(L, 4))
	opts := wdg.Slider_Opts{min = lo, max = hi}
	if gettop(L) >= 5 && type(L, 5) == LUA_TTABLE {
		fill_from_luau(L, 5, ctx, &opts)
	}
	style: wdg.Slider_Style
	if gettop(L) >= 6 && type(L, 6) == LUA_TTABLE { fill_from_luau(L, 6, ctx, &style) }
	changed := wdg.slider(ctx, k, &val, opts, style, loc = lua_loc(L))
	pushnumber(L, f64(val))
	pushboolean(L, changed ? 1 : 0)
	return 2
}

@(private = "file")
l_number_input :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	rt, ctx := require_active_ctx(L)
	k := lua_key(L, 1, ctx)
	val := tonumber(L, 2)
	opts: wdg.Number_Input_Opts
	if gettop(L) >= 3 && type(L, 3) == LUA_TTABLE { fill_from_luau(L, 3, ctx, &opts) }
	st := bind.number_input_state(&rt.states, k)
	changed := wdg.number_input(ctx, k, &val, st, opts)
	pushnumber(L, val)
	pushboolean(L, changed ? 1 : 0)
	return 2
}

@(private = "package")
Luau_Filter_Bridge :: struct {
	L:       ^Lua_State,
	fn_idx:  c.int,
	err_msg: string,
}

@(private = "package")
luau_text_filter_trampoline :: proc(old_text: string, proposed: ^[dynamic]u8, user: rawptr) -> bool {
	b := cast(^Luau_Filter_Bridge)user
	if b == nil || b.L == nil || b.fn_idx == 0 { return true }
	L := b.L
	pushvalue(L, b.fn_idx)
	lua_push_str(L, old_text)
	lua_push_str(L, string(proposed[:]))
	if pcall(L, 2, 1) != LUA_OK {
		b.err_msg = strings.clone(lua_to_str(L, -1), context.temp_allocator)
		lua_pop(L, 1)
		return false
	}
	res_t := type(L, -1)
	ok := true
	switch res_t {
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
	return ok
}

@(private = "package")
l_filter_digits :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	proposed := lua_to_str(L, 2)
	buf := make([dynamic]u8, 0, len(proposed), context.temp_allocator)
	append(&buf, ..transmute([]u8)proposed)
	pushboolean(L, wdg.text_filter_digits(lua_to_str(L, 1), &buf, nil) ? 1 : 0)
	return 1
}

@(private = "package")
l_filter_int :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	proposed := lua_to_str(L, 2)
	buf := make([dynamic]u8, 0, len(proposed), context.temp_allocator)
	append(&buf, ..transmute([]u8)proposed)
	pushboolean(L, wdg.text_filter_int(lua_to_str(L, 1), &buf, nil) ? 1 : 0)
	return 1
}

@(private = "package")
l_filter_decimal :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	proposed := lua_to_str(L, 2)
	buf := make([dynamic]u8, 0, len(proposed), context.temp_allocator)
	append(&buf, ..transmute([]u8)proposed)
	max_dec: int = -1
	user: rawptr = nil
	if gettop(L) >= 3 && type(L, 3) == LUA_TNUMBER {
		max_dec = int(tonumber(L, 3))
		user = &max_dec
	}
	pushboolean(L, wdg.text_filter_decimal(lua_to_str(L, 1), &buf, user) ? 1 : 0)
	return 1
}

@(private = "package")
l_filter_uppercase :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	proposed := lua_to_str(L, 2)
	buf := make([dynamic]u8, 0, len(proposed), context.temp_allocator)
	append(&buf, ..transmute([]u8)proposed)
	_ = wdg.text_filter_uppercase(lua_to_str(L, 1), &buf, nil)
	lua_push_str(L, string(buf[:]))
	return 1
}

@(private = "file")
l_text_input :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	rt, ctx := require_active_ctx(L)
	k := lua_key(L, 1, ctx)
	val := lua_to_str(L, 2)
	topts: wdg.Text_Input_Opts
	bridge: Luau_Filter_Bridge
	has_filter := false
	if gettop(L) >= 3 && type(L, 3) == LUA_TTABLE {
		fill_from_luau(L, 3, ctx, &topts)
		ft := getfield(L, 3, "on_filter")
		if ft == LUA_TFUNCTION {
			bridge = Luau_Filter_Bridge{L = L, fn_idx = gettop(L)}
			topts.on_filter = luau_text_filter_trampoline
			topts.filter_user = &bridge
			has_filter = true
		} else if ft != LUA_TNIL {
			lua_pop(L, 1)
			lua_raise(L, "wdg.text_input opts.on_filter must be a function")
		} else {
			lua_pop(L, 1)
		}
	}

	st := bind.text_input_state(&rt.states, k)
	if string(st.text[:]) != val {
		clear(&st.text)
		append(&st.text, ..transmute([]u8)val)
		st.head = i32(len(st.text))
		st.anchor = st.head
	}
	out := wdg.text_input(ctx, k, {width = ui.fill()}, topts, st, loc = lua_loc(L))
	if has_filter { lua_pop(L, 1) }
	if len(bridge.err_msg) > 0 { lua_raise(L, bridge.err_msg) }
	lua_push_str(L, string(st.text[:]))
	pushboolean(L, out.changed ? 1 : 0)
	pushboolean(L, out.committed ? 1 : 0)
	return 3
}

@(private = "file")
l_text :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	_, ctx := require_active_ctx(L)
	txt := lua_to_str(L, 1)
	opts: wdg.Text_Opts
	role := wdg.Text_Role.Body
	if gettop(L) >= 2 {
		if type(L, 2) == LUA_TSTRING {
			switch lua_to_str(L, 2) {
			case "title":   role = .Title
			case "body":    role = .Body
			case "small":   role = .Small
			case "caption": role = .Caption
			case "field":   role = .Field
			}
		} else if type(L, 2) != LUA_TNIL {
			lua_raise(L, "wdg.text expects (content, role?, opts?); use wdg.text_title/body/small/caption/field for role shortcuts")
		}
	}
	if gettop(L) >= 3 && type(L, 3) == LUA_TTABLE {
		fill_from_luau(L, 3, ctx, &opts)
	}
	wdg.text(ctx, txt, role, opts, loc = lua_loc(L))
	return 0
}

@(private = "file")
l_badge :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	_, ctx := require_active_ctx(L)
	txt := lua_to_str(L, 1)
	tone := wdg.Badge_Tone.Neutral
	if gettop(L) >= 2 && type(L, 2) == LUA_TSTRING {
		switch lua_to_str(L, 2) {
		case "accent": tone = .Accent
		case "ok":     tone = .Ok
		case "warn":   tone = .Warn
		case "error":  tone = .Error
		case "info":   tone = .Info
		}
	}
	style: wdg.Badge_Style
	if gettop(L) >= 3 && type(L, 3) == LUA_TTABLE {
		fill_from_luau(L, 3, ctx, &style)
	}
	wdg.badge(ctx, txt, tone, style, loc = lua_loc(L))
	return 0
}

@(private = "file")
l_kbd :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	_, ctx := require_active_ctx(L)
	style: wdg.Kbd_Style
	if gettop(L) >= 2 && type(L, 2) == LUA_TTABLE { fill_from_luau(L, 2, ctx, &style) }
	wdg.kbd(ctx, lua_to_str(L, 1), style)
	return 0
}

@(private = "file")
l_kv_row :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	_, ctx := require_active_ctx(L)
	k := lua_key(L, 1, ctx)
	label := lua_to_str(L, 2)
	val := lua_to_str(L, 3)
	opts := wdg.KV_Row_Opts{divider = true, mono_key = true, mono_value = true, selectable = true}
	if gettop(L) >= 4 && type(L, 4) == LUA_TTABLE { fill_from_luau(L, 4, ctx, &opts) }
	wdg.kv_row(ctx, k, label, val, opts, loc = lua_loc(L))
	return 0
}

@(private = "file")
l_divider :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	_, ctx := require_active_ctx(L)
	vertical := gettop(L) >= 1 && type(L, 1) == LUA_TBOOLEAN && toboolean(L, 1) != 0
	style: wdg.Divider_Style
	for i in 1 ..= gettop(L) {
		if type(L, i) == LUA_TTABLE { fill_from_luau(L, i, ctx, &style) }
	}
	wdg.divider(ctx, vertical, style, loc = lua_loc(L))
	return 0
}

@(private = "file")
l_progress :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	_, ctx := require_active_ctx(L)
	k := lua_key(L, 1, ctx)
	frac := f32(tonumber(L, 2))
	style: wdg.Progress_Style
	if gettop(L) >= 3 && type(L, 3) == LUA_TTABLE {
		fill_from_luau(L, 3, ctx, &style)
	}
	wdg.progress(ctx, k, frac, style, loc = lua_loc(L))
	return 0
}

@(private = "file")
l_list_row :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	_, ctx := require_active_ctx(L)
	k := lua_key(L, 1, ctx)
	if type(L, 2) != LUA_TTABLE {
		lua_raise(L, "wdg.list_row expects an opts table")
	}
	opts: wdg.List_Row_Opts
	fill_from_luau(L, 2, ctx, &opts)
	sig := wdg.list_row(ctx, k, opts, loc = lua_loc(L))
	pushboolean(L, sig.left_clicked ? 1 : 0)
	return 1
}

@(private = "file")
l_segmented :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	_, ctx := require_active_ctx(L)
	k := lua_key(L, 1, ctx)
	if type(L, 2) != LUA_TTABLE { lua_raise(L, "wdg.segmented expects an array of labels") }
	n := int(objlen(L, 2))
	items := make([]wdg.Segmented_Item, n, ui.frame_allocator(ctx))
	for i in 1 ..= n {
		rawgeti(L, 2, c.int(i))
		if type(L, -1) != LUA_TTABLE { lua_raise(L, "wdg.segmented items must be tables") }
		fill_from_luau(L, -1, ctx, &items[i-1])
		lua_pop(L, 1)
	}
	sel := i32(tonumber(L, 3)) - 1 // 1-indexed in Luau
	style: wdg.Segmented_Control_Style
	if gettop(L) >= 4 && type(L, 4) == LUA_TTABLE { fill_from_luau(L, 4, ctx, &style) }
	changed := wdg.segmented_control(ctx, k, items, &sel, style, loc = lua_loc(L))
	pushinteger(L, i64(sel + 1))
	pushboolean(L, changed ? 1 : 0)
	return 2
}

@(private = "file")
l_tabs :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	_, ctx := require_active_ctx(L)
	k := lua_key(L, 1, ctx)
	if type(L, 2) != LUA_TTABLE { lua_raise(L, "wdg.tabs expects an array of tab labels/items") }
	n := int(objlen(L, 2))
	items := make([]wdg.Tab_Item, n, ui.frame_allocator(ctx))
	for i in 1 ..= n {
		rawgeti(L, 2, c.int(i))
		if type(L, -1) != LUA_TTABLE { lua_raise(L, "wdg.tabs items must be tables") }
		fill_from_luau(L, -1, ctx, &items[i-1])
		lua_pop(L, 1)
	}
	active := i32(tonumber(L, 3)) - 1 // 1-indexed in Luau
	variant := wdg.Tab_Variant.Underline
	if gettop(L) >= 4 && type(L, 4) == LUA_TSTRING {
		switch lua_to_str(L, 4) {
		case "segmented": variant = .Segmented
		case "underline": variant = .Underline
		}
	}
	style: wdg.Tabs_Style
	if gettop(L) >= 5 && type(L, 5) == LUA_TTABLE { fill_from_luau(L, 5, ctx, &style) }
	changed := wdg.tabs(ctx, k, items, &active, variant, style, loc = lua_loc(L))
	pushinteger(L, i64(active + 1))
	pushboolean(L, changed ? 1 : 0)
	return 2
}

@(private = "file")
l_combo :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	rt, ctx := require_active_ctx(L)
	k := lua_key(L, 1, ctx)
	if type(L, 2) != LUA_TTABLE { lua_raise(L, "wdg.combo expects an array of option labels") }
	n := int(objlen(L, 2))
	options := make([]wdg.Combo_Option, n, ui.frame_allocator(ctx))
	for i in 1 ..= n {
		rawgeti(L, 2, c.int(i))
		if type(L, -1) != LUA_TTABLE { lua_raise(L, "wdg.combo options must be tables") }
		fill_from_luau(L, -1, ctx, &options[i-1])
		lua_pop(L, 1)
	}
	selected := int(tonumber(L, 3)) - 1 // 1-indexed in Luau
	opts := wdg.combo_opts_default()
	if gettop(L) >= 4 && type(L, 4) == LUA_TTABLE { fill_from_luau(L, 4, ctx, &opts) }
	st := bind.combo_state(&rt.states, k)
	if !st.open && selected >= 0 && selected < n && (st.chosen_kind != .Option || int(st.chosen_index) != selected) {
		st.chosen_kind = .Option
		st.chosen_index = i32(selected)
		clear(&st.shown)
		append(&st.shown, ..transmute([]u8)options[selected].label)
	}
	style: wdg.Combo_Style
	if gettop(L) >= 5 && type(L, 5) == LUA_TTABLE { fill_from_luau(L, 5, ctx, &style) }
	info := wdg.combo(ctx, k, opts, options, style, st)
	pushinteger(L, i64(st.chosen_index + 1))
	pushboolean(L, info.changed ? 1 : 0)
	return 2
}

@(private = "file")
l_sparkline :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	_, ctx := require_active_ctx(L)
	k := lua_key(L, 1, ctx)
	if type(L, 2) != LUA_TTABLE { lua_raise(L, "wdg.sparkline expects an array of numbers") }
	n := int(objlen(L, 2))
	vals := make([]f32, n, ui.frame_allocator(ctx))
	for i in 1 ..= n {
		rawgeti(L, 2, c.int(i))
		vals[i-1] = f32(tonumber(L, -1))
		lua_pop(L, 1)
	}
	opts := wdg.Sparkline_Opts{fill_alpha = 0.28, stroke_w = 1.6, smooth = true, auto_range = true}
	if gettop(L) >= 3 && type(L, 3) == LUA_TTABLE { fill_from_luau(L, 3, ctx, &opts) }
	wdg.sparkline(ctx, k, vals, opts, loc = lua_loc(L))
	return 0
}

@(private = "package")
parse_scope_key_style_body :: proc(L: ^Lua_State, ctx: ^ui.Context, style_ptr: rawptr, fill: proc(L: ^Lua_State, idx: c.int, ctx: ^ui.Context, dst: rawptr)) -> (key: u64, body_idx: c.int) {
	if gettop(L) >= 1 && type(L, 1) == LUA_TFUNCTION {
		body_idx = 1
		return
	}
	if gettop(L) >= 1 && type(L, 1) == LUA_TNUMBER {
		key = lua_key(L, 1, ctx)
	} else {
		lua_raise(L, "scope expects (body), (key, body), or (key, style, body) with a numeric key")
	}
	if gettop(L) >= 2 && type(L, 2) == LUA_TFUNCTION {
		body_idx = 2
		return
	}
	if gettop(L) >= 2 && type(L, 2) == LUA_TTABLE {
		fill(L, 2, ctx, style_ptr)
	}
	if gettop(L) >= 3 && type(L, 3) == LUA_TFUNCTION {
		body_idx = 3
	}
	if body_idx == 0 {
		lua_raise(L, "scope expects a body callback")
	}
	return
}

@(private = "package")
fill_card_style :: proc(L: ^Lua_State, idx: c.int, ctx: ^ui.Context, dst: rawptr) {
	fill_from_luau(L, idx, ctx, (^wdg.Card_Style)(dst))
}

@(private = "package")
fill_bar_style :: proc(L: ^Lua_State, idx: c.int, ctx: ^ui.Context, dst: rawptr) {
	fill_from_luau(L, idx, ctx, (^wdg.Bar_Style)(dst))
}

@(private = "file")
l_card :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	_, ctx := require_active_ctx(L)
	style: wdg.Card_Style
	k, body_idx := parse_scope_key_style_body(L, ctx, &style, fill_card_style)
	wdg.card_begin(ctx, k, style, loc = lua_loc(L))
	pushvalue(L, body_idx)
	st := pcall(L, 0, 0)
	wdg.card_end(ctx)
	if st != LUA_OK {
		msg := strings.clone(lua_to_str(L, -1), context.temp_allocator)
		lua_pop(L, 1)
		lua_raise(L, msg)
	}
	return 0
}

@(private = "file")
l_toolbar :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	_, ctx := require_active_ctx(L)
	style: wdg.Bar_Style
	k, body_idx := parse_scope_key_style_body(L, ctx, &style, fill_bar_style)
	wdg.toolbar_begin(ctx, k, style)
	pushvalue(L, body_idx)
	st := pcall(L, 0, 0)
	wdg.toolbar_end(ctx, style)
	if st != LUA_OK {
		msg := strings.clone(lua_to_str(L, -1), context.temp_allocator)
		lua_pop(L, 1)
		lua_raise(L, msg)
	}
	return 0
}

@(private = "file")
l_collapsible :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	_, ctx := require_active_ctx(L)
	k := lua_key(L, 1, ctx)
	title := lua_to_str(L, 2)
	open := toboolean(L, 3) != 0
	style: wdg.Collapsible_Style
	body_idx: c.int = 0
	for i in 4 ..= gettop(L) {
		if type(L, i) == LUA_TFUNCTION && body_idx == 0 { body_idx = i }
		else if type(L, i) == LUA_TTABLE { fill_from_luau(L, i, ctx, &style) }
	}
	if wdg.collapsible_begin(ctx, k, title, &open, style, loc = lua_loc(L)) {
		if body_idx != 0 {
			pushvalue(L, body_idx)
			st := pcall(L, 0, 0)
			wdg.collapsible_end(ctx)
			if st != LUA_OK {
				msg := strings.clone(lua_to_str(L, -1), context.temp_allocator)
				lua_pop(L, 1)
				lua_raise(L, msg)
			}
		} else {
			wdg.collapsible_end(ctx)
		}
	}
	pushboolean(L, open ? 1 : 0)
	return 1
}

@(private = "file")
l_modal :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	rt, ctx := require_active_ctx(L)
	k := lua_key(L, 1, ctx)
	want_open := toboolean(L, 2) != 0
	st := bind.modal_state(&rt.states, k)
	st.open = want_open
	outcome := wdg.Modal_Outcome.Open
	style: wdg.Modal_Style
	if gettop(L) < 3 || type(L, 3) != LUA_TFUNCTION {
		lua_raise(L, "wdg.modal expects (key, open, body, style?)")
	}
	if gettop(L) >= 4 && type(L, 4) == LUA_TTABLE {
		fill_from_luau(L, 4, ctx, &style)
	}
	if wdg.modal_scope(ctx, k, st, &outcome, style, loc = lua_loc(L)) {
		pushvalue(L, 3)
		status := pcall(L, 0, 0)
		if status != LUA_OK {
			msg := strings.clone(lua_to_str(L, -1), context.temp_allocator)
			lua_pop(L, 1)
			lua_raise(L, msg)
		}
	}
	pushboolean(L, st.open && outcome != .Dismissed ? 1 : 0)
	pushboolean(L, outcome == .Dismissed ? 1 : 0)
	return 2
}

@(private = "file")
l_toast_push :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	rt, ctx := require_active_ctx(L)
	title := lua_to_str(L, 1)
	body := gettop(L) >= 2 && type(L, 2) == LUA_TSTRING ? lua_to_str(L, 2) : ""
	tone := wdg.Toast_Tone.Info
	if gettop(L) >= 3 && type(L, 3) == LUA_TSTRING {
		switch lua_to_str(L, 3) {
		case "info":  tone = .Info
		case "ok":    tone = .Ok
		case "warn":  tone = .Warn
		case "error": tone = .Error
		}
	}
	ttl := gettop(L) >= 4 && type(L, 4) == LUA_TNUMBER ? i64(tonumber(L, 4)) : i64(4000)
	wdg.toast_push(&rt.states.toasts, ctx.now_ms, title, body, tone, ttl)
	return 0
}

@(private = "file")
l_toasts :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	rt, ctx := require_active_ctx(L)
	k: u64
	if gettop(L) >= 1 && type(L, 1) != LUA_TNIL {
		k = lua_key(L, 1, ctx)
	} else {
		k = ui.key(ctx, "toasts")
	}
	host_key := len(ctx.frame_stack) > 0 ? ctx.frame_stack[0].parent_key : u64(0)
	style: wdg.Toast_Style
	if gettop(L) >= 2 && type(L, 2) == LUA_TTABLE { fill_from_luau(L, 2, ctx, &style) }
	action_id := wdg.toasts(ctx, k, &rt.states.toasts, host_key, style)
	pushinteger(L, i64(action_id))
	return 1
}

@(private = "file")
l_spinner :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	_, ctx := require_active_ctx(L)
	k := lua_key(L, 1, ctx)
	sz := gettop(L) >= 2 && type(L, 2) == LUA_TNUMBER ? ui.dp(ctx, f32(tonumber(L, 2))) : ui.dp(ctx, 24)
	style: wdg.Progress_Style
	for i in 2 ..= gettop(L) {
		if type(L, i) == LUA_TTABLE { fill_from_luau(L, i, ctx, &style) }
	}
	wdg.spinner(ctx, k, sz, style, loc = lua_loc(L))
	return 0
}

@(private = "file")
Luau_Icon_Draw :: struct {
	icon:  ic.Icon,
	color: ui.Packed_Color,
}

@(private = "file")
luau_icon_draw_cb :: proc(dl: ^ui.Draw_List, box: ui.Rect, user: rawptr) {
	d := cast(^Luau_Icon_Draw)user
	if d == nil { return }
	ic.dl_draw(dl, box, d.icon, ui.linear(d.color))
}

@(private = "file")
l_icon :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	_, ctx := require_active_ctx(L)
	name := lua_to_str(L, 1)
	sz_dp := gettop(L) >= 2 && type(L, 2) == LUA_TNUMBER ? f32(tonumber(L, 2)) : f32(18)
	col := gettop(L) >= 3 && type(L, 3) == LUA_TNUMBER ? ui.Packed_Color(u32(tonumber(L, 3))) : wdg.current_theme(ctx).colors.on_surface
	if icon_id, ok := ic.by_name(name); ok {
		sz := ui.dp(ctx, sz_dp)
		ui.custom_draw_val(ctx, ui.Options{width = ui.fixed(sz), height = ui.fixed(sz)}, luau_icon_draw_cb, Luau_Icon_Draw{
			icon  = icon_id,
			color = col,
		}, lua_loc(L))
	} else {
		ui.label(ctx, name, ui.Options{font_size = ui.dp(ctx, sz_dp), text_color = col}, lua_loc(L))
	}
	return 0
}

@(private = "file")
l_icon_button :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	_, ctx := require_active_ctx(L)
	k := lua_key(L, 1, ctx)
	name := lua_to_str(L, 2)
	opts: wdg.Icon_Button_Opts
	if gettop(L) >= 3 && type(L, 3) == LUA_TTABLE {
		fill_from_luau(L, 3, ctx, &opts)
	}
	if icon_id, ok := ic.by_name(name); ok {
		out := wdg.icon_button(ctx, k, ic.draw_user, rawptr(uintptr(icon_id)), name, opts, loc = lua_loc(L))
		pushboolean(L, out.clicked ? 1 : 0)
		return 1
	}
	clicked := wdg.icon_button(ctx, k, name, name, loc = lua_loc(L))
	pushboolean(L, clicked ? 1 : 0)
	return 1
}

@(private = "file")
Widget_Scope_Close :: enum u8 { Style, Theme, Editor }

@(private = "file")
close_widget_scope :: proc(ctx: ^ui.Context, kind: Widget_Scope_Close) {
	switch kind {
	case .Style:  wdg.style_pop(ctx)
	case .Theme:  wdg.theme_pop(ctx)
	case .Editor: wdg.editor_style_pop(ctx)
	}
}

@(private = "file")
finish_widget_scope :: proc(L: ^Lua_State, ctx: ^ui.Context, body_idx: c.int, kind: Widget_Scope_Close) -> c.int {
	if body_idx != 0 && type(L, body_idx) == LUA_TFUNCTION {
		pushvalue(L, body_idx)
		st := pcall(L, 0, 0)
		close_widget_scope(ctx, kind)
		if st != LUA_OK {
			msg := strings.clone(lua_to_str(L, -1), context.temp_allocator)
			lua_pop(L, 1)
			lua_raise(L, msg)
		}
	} else {
		close_widget_scope(ctx, kind)
	}
	return 0
}

@(private = "file")
l_style_scope :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	_, ctx := require_active_ctx(L)
	if gettop(L) < 2 || type(L, 1) != LUA_TTABLE || type(L, 2) != LUA_TFUNCTION {
		lua_raise(L, "wdg.style_scope expects (overrides, body)")
	}
	ov: wdg.Style_Overrides
	fill_from_luau(L, 1, ctx, &ov)
	wdg.style_push(ctx, ov)
	return finish_widget_scope(L, ctx, 2, .Style)
}

@(private = "file")
l_text_font_scope :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	_, ctx := require_active_ctx(L)
	ov: wdg.Style_Overrides
	if type(L, 1) == LUA_TNUMBER {
		ov.font = t.Font_Id(u32(tonumber(L, 1)))
	}
	wdg.style_push(ctx, ov)
	return finish_widget_scope(L, ctx, 2, .Style)
}

@(private = "file")
l_text_size_scope :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	_, ctx := require_active_ctx(L)
	wdg.style_push(ctx, wdg.Style_Overrides{font_size = ui.dp(ctx, f32(tonumber(L, 1)))})
	return finish_widget_scope(L, ctx, 2, .Style)
}

@(private = "file")
l_text_color_scope :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	_, ctx := require_active_ctx(L)
	wdg.style_push(ctx, wdg.Style_Overrides{text_color = ui.Packed_Color(u32(tonumber(L, 1)))})
	return finish_widget_scope(L, ctx, 2, .Style)
}

@(private = "file")
l_text_weight_scope :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	_, ctx := require_active_ctx(L)
	wdg.style_push(ctx, wdg.Style_Overrides{weight = u16(clamp(int(tonumber(L, 1)), 0, 65535))})
	return finish_widget_scope(L, ctx, 2, .Style)
}

@(private = "file")
l_text_slant_scope :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	_, ctx := require_active_ctx(L)
	ov: wdg.Style_Overrides
	if type(L, 1) == LUA_TSTRING {
		switch lua_to_str(L, 1) {
		case "upright": ov.slant = t.Font_Slant.Upright
		case "italic":  ov.slant = t.Font_Slant.Italic
		case "oblique": ov.slant = t.Font_Slant.Oblique
		}
	}
	wdg.style_push(ctx, ov)
	return finish_widget_scope(L, ctx, 2, .Style)
}

@(private = "file")
l_line_height_scope :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	_, ctx := require_active_ctx(L)
	wdg.style_push(ctx, wdg.Style_Overrides{line_height = ui.dp(ctx, f32(tonumber(L, 1)))})
	return finish_widget_scope(L, ctx, 2, .Style)
}

@(private = "file")
l_letter_spacing_scope :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	_, ctx := require_active_ctx(L)
	wdg.style_push(ctx, wdg.Style_Overrides{letter_spacing = f32(tonumber(L, 1))})
	return finish_widget_scope(L, ctx, 2, .Style)
}

@(private = "file")
l_hinting_scope :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	_, ctx := require_active_ctx(L)
	ov: wdg.Style_Overrides
	if type(L, 1) == LUA_TSTRING {
		switch lua_to_str(L, 1) {
		case "default": ov.hinting = ui.Hinting_Mode.Default
		case "off":     ov.hinting = ui.Hinting_Mode.Off
		case "on":      ov.hinting = ui.Hinting_Mode.On
		}
	}
	wdg.style_push(ctx, ov)
	return finish_widget_scope(L, ctx, 2, .Style)
}

@(private = "file")
l_selection_color_scope :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	_, ctx := require_active_ctx(L)
	wdg.style_push(ctx, wdg.Style_Overrides{selection_color = ui.Packed_Color(u32(tonumber(L, 1)))})
	return finish_widget_scope(L, ctx, 2, .Style)
}

@(private = "file")
l_selection_text_color_scope :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	_, ctx := require_active_ctx(L)
	wdg.style_push(ctx, wdg.Style_Overrides{selection_text_color = ui.Packed_Color(u32(tonumber(L, 1)))})
	return finish_widget_scope(L, ctx, 2, .Style)
}

@(private = "file")
l_background_scope :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	_, ctx := require_active_ctx(L)
	wdg.style_push(ctx, wdg.Style_Overrides{background = ui.Packed_Color(u32(tonumber(L, 1)))})
	return finish_widget_scope(L, ctx, 2, .Style)
}

@(private = "file")
l_border_scope :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	_, ctx := require_active_ctx(L)
	wdg.style_push(ctx, wdg.Style_Overrides{border = ui.Packed_Color(u32(tonumber(L, 1)))})
	return finish_widget_scope(L, ctx, 2, .Style)
}

@(private = "file")
l_border_width_scope :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	_, ctx := require_active_ctx(L)
	wdg.style_push(ctx, wdg.Style_Overrides{border_w = ui.dp(ctx, f32(tonumber(L, 1)))})
	return finish_widget_scope(L, ctx, 2, .Style)
}

@(private = "file")
l_radius_scope :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	_, ctx := require_active_ctx(L)
	wdg.style_push(ctx, wdg.Style_Overrides{radius = ui.dp(ctx, f32(tonumber(L, 1)))})
	return finish_widget_scope(L, ctx, 2, .Style)
}

@(private = "file")
l_caret_color_scope :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	_, ctx := require_active_ctx(L)
	wdg.style_push(ctx, wdg.Style_Overrides{caret_color = ui.Packed_Color(u32(tonumber(L, 1)))})
	return finish_widget_scope(L, ctx, 2, .Style)
}

@(private = "file")
l_editor_style_scope :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	_, ctx := require_active_ctx(L)
	style: wdg.Editor_Style
	if gettop(L) >= 1 && type(L, 1) == LUA_TTABLE { fill_from_luau(L, 1, ctx, &style) }
	wdg.editor_style_push(ctx, style)
	return finish_widget_scope(L, ctx, 2, .Editor)
}

@(private = "file")
parse_theme_fonts :: proc(L: ^Lua_State, ctx: ^ui.Context) -> wdg.Fonts {
	fonts: wdg.Fonts
	if gettop(L) >= 1 && type(L, 1) == LUA_TTABLE {
		fill_from_luau(L, 1, ctx, &fonts)
	}
	return fonts
}

@(private = "package")
push_theme_value :: proc(L: ^Lua_State, ctx: ^ui.Context, theme: wdg.Theme) -> c.int {
	push_plugin_value(L, bind.to_value(theme, context.temp_allocator, ctx))
	return 1
}

@(private = "file")
fill_theme_table :: proc(L: ^Lua_State, idx: c.int, ctx: ^ui.Context, theme: ^wdg.Theme) {
	if type(L, idx) != LUA_TTABLE { return }
	abs := lua_absindex(L, idx)
	// Reflection fills colors/syntax/fonts/text/shapes/spacing/titlebar/overlay.
	fill_from_luau(L, abs, ctx, theme)
	// Fixed array `colors.chart_palette` is not reflection-fillable.
	if getfield(L, abs, "colors") == LUA_TTABLE {
		if getfield(L, -1, "chart_palette") == LUA_TTABLE {
			for i in 0 ..< 8 {
				rawgeti(L, -1, c.int(i + 1))
				if type(L, -1) == LUA_TNUMBER {
					theme.colors.chart_palette[i] = ui.Packed_Color(u32(tonumber(L, -1)))
				}
				lua_pop(L, 1)
			}
		}
		lua_pop(L, 1)
	}
	lua_pop(L, 1)
	// Bit-set `titlebar.buttons` is not reflection-fillable.
	if getfield(L, abs, "titlebar") == LUA_TTABLE {
		if getfield(L, -1, "buttons") == LUA_TTABLE {
			set: bit_set[wdg.Titlebar_Button]
			n := int(objlen(L, -1))
			for i in 1 ..= n {
				rawgeti(L, -1, c.int(i))
				if type(L, -1) == LUA_TSTRING {
					switch lua_to_str(L, -1) {
					case "minimize": set |= {.Minimize}
					case "maximize": set |= {.Maximize}
					case "close":    set |= {.Close}
					}
				}
				lua_pop(L, 1)
			}
			theme.titlebar.buttons = set
		}
		lua_pop(L, 1)
	}
	lua_pop(L, 1)
}

@(private = "file")
l_theme_default :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	_, ctx := require_active_ctx(L)
	return push_theme_value(L, ctx, wdg.theme_default())
}

@(private = "file")
l_theme_dark :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	_, ctx := require_active_ctx(L)
	return push_theme_value(L, ctx, wdg.theme_dark(parse_theme_fonts(L, ctx)))
}

@(private = "file")
l_theme_light :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	_, ctx := require_active_ctx(L)
	return push_theme_value(L, ctx, wdg.theme_light(parse_theme_fonts(L, ctx)))
}

@(private = "file")
l_theme_catppuccin_mocha :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	_, ctx := require_active_ctx(L)
	return push_theme_value(L, ctx, wdg.theme_catppuccin_mocha(parse_theme_fonts(L, ctx)))
}

@(private = "file")
l_theme_catppuccin_latte :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	_, ctx := require_active_ctx(L)
	return push_theme_value(L, ctx, wdg.theme_catppuccin_latte(parse_theme_fonts(L, ctx)))
}

@(private = "file")
l_theme_one_dark :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	_, ctx := require_active_ctx(L)
	return push_theme_value(L, ctx, wdg.theme_one_dark(parse_theme_fonts(L, ctx)))
}

@(private = "file")
l_theme_one_light :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	_, ctx := require_active_ctx(L)
	return push_theme_value(L, ctx, wdg.theme_one_light(parse_theme_fonts(L, ctx)))
}

@(private = "file")
l_theme_gruvbox_dark :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	_, ctx := require_active_ctx(L)
	return push_theme_value(L, ctx, wdg.theme_gruvbox_dark(parse_theme_fonts(L, ctx)))
}

@(private = "file")
l_theme_gruvbox_light :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	_, ctx := require_active_ctx(L)
	return push_theme_value(L, ctx, wdg.theme_gruvbox_light(parse_theme_fonts(L, ctx)))
}

@(private = "file")
l_theme_ayu_dark :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	_, ctx := require_active_ctx(L)
	return push_theme_value(L, ctx, wdg.theme_ayu_dark(parse_theme_fonts(L, ctx)))
}

@(private = "file")
l_theme_scope :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	_, ctx := require_active_ctx(L)
	if type(L, 1) != LUA_TTABLE {
		lua_raise(L, "wdg.theme_scope expects a Theme table (create one with wdg.theme_*())")
	}
	if gettop(L) < 2 || type(L, 2) != LUA_TFUNCTION {
		lua_raise(L, "wdg.theme_scope expects a callback function")
	}
	// The borrowed theme pointer must outlive this C frame while the Lua body runs.
	theme := new(wdg.Theme, ui.frame_allocator(ctx))
	theme^ = wdg.theme_dark()
	fill_theme_table(L, 1, ctx, theme)
	wdg.theme_push(ctx, theme)
	return finish_widget_scope(L, ctx, 2, .Theme)
}

@(private = "file")
l_current_theme :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	_, ctx := require_active_ctx(L)
	push_plugin_value(L, bind.to_value(wdg.current_theme(ctx), context.temp_allocator, ctx))
	return 1
}

@(private)
register_widget_bindings :: proc(rt: ^Runtime) {
	L := rt.L
	createtable(L, 0, 30)
	register_fn(L, "button", l_button)
	register_fn(L, "icon", l_icon)
	register_fn(L, "icon_button", l_icon_button)
	register_fn(L, "checkbox", l_checkbox)
	register_fn(L, "toggle", l_toggle)
	register_fn(L, "radio", l_radio)
	register_fn(L, "chip", l_chip)
	register_fn(L, "slider", l_slider)
	register_fn(L, "number_input", l_number_input)
	register_fn(L, "text_input", l_text_input)
	register_fn(L, "filter_digits", l_filter_digits)
	register_fn(L, "filter_int", l_filter_int)
	register_fn(L, "filter_decimal", l_filter_decimal)
	register_fn(L, "filter_uppercase", l_filter_uppercase)
	register_fn(L, "text", l_text)
	register_fn(L, "badge", l_badge)
	register_fn(L, "kbd", l_kbd)
	register_fn(L, "kv_row", l_kv_row)
	register_fn(L, "divider", l_divider)
	register_fn(L, "progress", l_progress)
	register_fn(L, "spinner", l_spinner)
	register_fn(L, "list_row", l_list_row)
	register_fn(L, "segmented", l_segmented)
	register_fn(L, "tabs", l_tabs)
	register_fn(L, "combo", l_combo)
	register_fn(L, "sparkline", l_sparkline)
	register_fn(L, "card", l_card)
	register_fn(L, "toolbar", l_toolbar)
	register_fn(L, "collapsible", l_collapsible)
	register_fn(L, "modal", l_modal)
	register_fn(L, "toast_push", l_toast_push)
	register_fn(L, "toasts", l_toasts)
	register_fn(L, "style_scope", l_style_scope)
	register_fn(L, "text_font_scope", l_text_font_scope)
	register_fn(L, "text_size_scope", l_text_size_scope)
	register_fn(L, "text_color_scope", l_text_color_scope)
	register_fn(L, "text_weight_scope", l_text_weight_scope)
	register_fn(L, "text_slant_scope", l_text_slant_scope)
	register_fn(L, "line_height_scope", l_line_height_scope)
	register_fn(L, "letter_spacing_scope", l_letter_spacing_scope)
	register_fn(L, "hinting_scope", l_hinting_scope)
	register_fn(L, "selection_color_scope", l_selection_color_scope)
	register_fn(L, "selection_text_color_scope", l_selection_text_color_scope)
	register_fn(L, "background_scope", l_background_scope)
	register_fn(L, "border_scope", l_border_scope)
	register_fn(L, "border_width_scope", l_border_width_scope)
	register_fn(L, "radius_scope", l_radius_scope)
	register_fn(L, "caret_color_scope", l_caret_color_scope)
	register_fn(L, "editor_style_scope", l_editor_style_scope)
	register_fn(L, "theme_default", l_theme_default)
	register_fn(L, "theme_dark", l_theme_dark)
	register_fn(L, "theme_light", l_theme_light)
	register_fn(L, "theme_catppuccin_mocha", l_theme_catppuccin_mocha)
	register_fn(L, "theme_catppuccin_latte", l_theme_catppuccin_latte)
	register_fn(L, "theme_one_dark", l_theme_one_dark)
	register_fn(L, "theme_one_light", l_theme_one_light)
	register_fn(L, "theme_gruvbox_dark", l_theme_gruvbox_dark)
	register_fn(L, "theme_gruvbox_light", l_theme_gruvbox_light)
	register_fn(L, "theme_ayu_dark", l_theme_ayu_dark)
	register_fn(L, "theme_scope", l_theme_scope)
	register_fn(L, "current_theme", l_current_theme)
	register_extra_widget_bindings(L)
	setglobal(L, "wdg")
}
