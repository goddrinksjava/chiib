package luau

import "core:c"
import "core:strings"
import bind "chiib:bindings"
import ic "chiib:icons"
import ui "chiib:ui"
import wdg "chiib:widgets"

@(private = "file")
register_fn :: proc(L: ^Lua_State, name: cstring, fn: Lua_CFunction) {
	pushcclosure(L, fn, name, 0)
	setfield(L, -2, name)
}

@(private = "file")
l_button :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	_, ctx := require_active_ctx(L)
	k := ui.key(ctx, lua_to_str(L, 1))
	label := lua_to_str(L, 2)
	variant := wdg.Button_Variant.Secondary
	style: wdg.Button_Style
	if gettop(L) >= 3 && type(L, 3) == LUA_TSTRING {
		switch lua_to_str(L, 3) {
		case "primary":   variant = .Primary
		case "secondary": variant = .Secondary
		case "ghost":     variant = .Ghost
		case "danger":    variant = .Danger
		}
		if gettop(L) >= 4 && type(L, 4) == LUA_TTABLE { fill_from_luau(L, 4, ctx, &style) }
	} else if gettop(L) >= 3 && type(L, 3) == LUA_TTABLE {
		fill_from_luau(L, 3, ctx, &style)
	}
	clicked := wdg.button(ctx, k, label, variant, style)
	pushboolean(L, clicked ? 1 : 0)
	return 1
}

@(private = "file")
l_checkbox :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	_, ctx := require_active_ctx(L)
	k := ui.key(ctx, lua_to_str(L, 1))
	label := lua_to_str(L, 2)
	val := toboolean(L, 3) != 0
	style: wdg.Checkbox_Style
	if gettop(L) >= 4 && type(L, 4) == LUA_TTABLE { fill_from_luau(L, 4, ctx, &style) }
	changed := wdg.checkbox(ctx, k, label, &val, style)
	pushboolean(L, val ? 1 : 0)
	pushboolean(L, changed ? 1 : 0)
	return 2
}

@(private = "file")
l_toggle :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	_, ctx := require_active_ctx(L)
	k := ui.key(ctx, lua_to_str(L, 1))
	label := ""
	val_idx: c.int = 2
	if gettop(L) >= 3 && type(L, 2) == LUA_TSTRING {
		label = lua_to_str(L, 2)
		val_idx = 3
	}
	val := toboolean(L, val_idx) != 0
	style: wdg.Toggle_Style
	if gettop(L) > val_idx && type(L, val_idx + 1) == LUA_TTABLE { fill_from_luau(L, val_idx + 1, ctx, &style) }
	changed := wdg.toggle(ctx, k, label, &val, style)
	pushboolean(L, val ? 1 : 0)
	pushboolean(L, changed ? 1 : 0)
	return 2
}

@(private = "file")
l_radio :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	_, ctx := require_active_ctx(L)
	k := ui.key(ctx, lua_to_str(L, 1))
	label := lua_to_str(L, 2)
	selected := toboolean(L, 3) != 0
	style: wdg.Radio_Style
	if gettop(L) >= 4 && type(L, 4) == LUA_TTABLE { fill_from_luau(L, 4, ctx, &style) }
	clicked := wdg.radio(ctx, k, label, selected, style)
	pushboolean(L, clicked ? 1 : 0)
	return 1
}

@(private = "file")
l_chip :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	_, ctx := require_active_ctx(L)
	k := ui.key(ctx, lua_to_str(L, 1))
	label := lua_to_str(L, 2)
	active := toboolean(L, 3) != 0
	style: wdg.Chip_Style
	if gettop(L) >= 4 && type(L, 4) == LUA_TTABLE { fill_from_luau(L, 4, ctx, &style) }
	clicked := wdg.chip(ctx, k, label, active, style)
	pushboolean(L, clicked ? 1 : 0)
	return 1
}

@(private = "file")
l_slider :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	_, ctx := require_active_ctx(L)
	k := ui.key(ctx, lua_to_str(L, 1))
	val := f32(tonumber(L, 2))
	lo := f32(tonumber(L, 3))
	hi := f32(tonumber(L, 4))
	opts := wdg.Slider_Opts{min = lo, max = hi}
	if gettop(L) >= 5 && type(L, 5) == LUA_TTABLE {
		fill_from_luau(L, 5, ctx, &opts)
	}
	changed := wdg.slider(ctx, k, &val, opts)
	pushnumber(L, f64(val))
	pushboolean(L, changed ? 1 : 0)
	return 2
}

@(private = "file")
l_number_input :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	rt, ctx := require_active_ctx(L)
	k := ui.key(ctx, lua_to_str(L, 1))
	val := tonumber(L, 2)
	opts: wdg.Number_Input_Opts
	if gettop(L) >= 3 && type(L, 3) == LUA_TTABLE { fill_from_luau(L, 3, ctx, &opts) }
	st := bind.number_input_state(&rt.states, k)
	changed := wdg.number_input(ctx, k, &val, st, opts)
	pushnumber(L, val)
	pushboolean(L, changed ? 1 : 0)
	return 2
}

@(private = "file")
l_text_input :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	rt, ctx := require_active_ctx(L)
	k := ui.key(ctx, lua_to_str(L, 1))
	val := lua_to_str(L, 2)
	topts: wdg.Text_Input_Opts
	if gettop(L) >= 3 {
		if type(L, 3) == LUA_TSTRING {
			topts.placeholder = lua_to_str(L, 3)
		} else if type(L, 3) == LUA_TTABLE {
			fill_from_luau(L, 3, ctx, &topts)
		}
	}

	st := bind.text_input_state(&rt.states, k)
	if string(st.text[:]) != val {
		clear(&st.text)
		append(&st.text, ..transmute([]u8)val)
		st.head = i32(len(st.text))
		st.anchor = st.head
	}
	out := wdg.text_input(ctx, k, {width = ui.fill()}, topts, st)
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
	if gettop(L) >= 2 && type(L, 2) == LUA_TSTRING {
		switch lua_to_str(L, 2) {
		case "title":   role = .Title
		case "body":    role = .Body
		case "small":   role = .Small
		case "caption": role = .Caption
		case "field":   role = .Field
		}
	} else if gettop(L) >= 2 && type(L, 2) == LUA_TTABLE {
		fill_from_luau(L, 2, ctx, &opts)
		if getfield(L, 2, "size") == LUA_TNUMBER { opts.font_size = ui.dp(ctx, f32(tonumber(L, -1))) }
		lua_pop(L, 1)
		if getfield(L, 2, "color") == LUA_TNUMBER { opts.text_color = ui.Packed_Color(u32(tonumber(L, -1))) }
		lua_pop(L, 1)
		if getfield(L, 2, "role") == LUA_TSTRING {
			switch lua_to_str(L, -1) {
			case "title":   role = .Title
			case "body":    role = .Body
			case "small":   role = .Small
			case "caption": role = .Caption
			case "field":   role = .Field
			}
		}
		lua_pop(L, 1)
	}
	wdg.text(ctx, txt, role, opts)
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
	wdg.badge(ctx, txt, tone)
	return 0
}

@(private = "file")
l_kbd :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	_, ctx := require_active_ctx(L)
	wdg.kbd(ctx, lua_to_str(L, 1))
	return 0
}

@(private = "file")
l_kv_row :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	_, ctx := require_active_ctx(L)
	k := ui.key(ctx, lua_to_str(L, 1))
	label := lua_to_str(L, 2)
	val := lua_to_str(L, 3)
	opts := wdg.KV_Row_Opts{divider = true, mono_key = true, mono_value = true, selectable = true}
	if gettop(L) >= 4 && type(L, 4) == LUA_TTABLE { fill_from_luau(L, 4, ctx, &opts) }
	wdg.kv_row(ctx, k, label, val, opts)
	return 0
}

@(private = "file")
l_divider :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	_, ctx := require_active_ctx(L)
	vertical := gettop(L) >= 1 && toboolean(L, 1) != 0
	wdg.divider(ctx, vertical)
	return 0
}

@(private = "file")
l_progress :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	_, ctx := require_active_ctx(L)
	k: u64 = 0
	frac: f32 = 0
	if gettop(L) >= 2 && type(L, 1) == LUA_TSTRING {
		k = ui.key(ctx, lua_to_str(L, 1))
		frac = f32(tonumber(L, 2))
	} else {
		frac = f32(tonumber(L, 1))
	}
	wdg.progress(ctx, k, frac)
	return 0
}

@(private = "file")
l_list_row :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	_, ctx := require_active_ctx(L)
	k := ui.key(ctx, lua_to_str(L, 1))
	opts: wdg.List_Row_Opts
	if type(L, 2) == LUA_TTABLE {
		fill_from_luau(L, 2, ctx, &opts)
	} else {
		opts.title = strings.clone(lua_to_str(L, 2), ui.frame_allocator(ctx))
		if gettop(L) >= 3 && type(L, 3) == LUA_TBOOLEAN { opts.selected = toboolean(L, 3) != 0 }
		if gettop(L) >= 4 && type(L, 4) == LUA_TSTRING {
			opts.subtitle = strings.clone(lua_to_str(L, 4), ui.frame_allocator(ctx))
		}
	}
	sig := wdg.list_row(ctx, k, opts)
	pushboolean(L, sig.left_clicked ? 1 : 0)
	return 1
}

@(private = "file")
l_segmented :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	_, ctx := require_active_ctx(L)
	k := ui.key(ctx, lua_to_str(L, 1))
	if type(L, 2) != LUA_TTABLE { lua_raise(L, "wdg.segmented expects an array of labels") }
	n := int(objlen(L, 2))
	items := make([]wdg.Segmented_Item, n, ui.frame_allocator(ctx))
	for i in 1 ..= n {
		rawgeti(L, 2, c.int(i))
		if type(L, -1) == LUA_TSTRING {
			items[i-1].label = strings.clone(lua_to_str(L, -1), ui.frame_allocator(ctx))
		} else if type(L, -1) == LUA_TTABLE {
			fill_from_luau(L, -1, ctx, &items[i-1])
		}
		lua_pop(L, 1)
	}
	sel := i32(tonumber(L, 3)) - 1 // 1-indexed in Luau
	changed := wdg.segmented_control(ctx, k, items, &sel)
	pushinteger(L, i64(sel + 1))
	pushboolean(L, changed ? 1 : 0)
	return 2
}

@(private = "file")
l_tabs :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	_, ctx := require_active_ctx(L)
	k := ui.key(ctx, lua_to_str(L, 1))
	if type(L, 2) != LUA_TTABLE { lua_raise(L, "wdg.tabs expects an array of tab labels/items") }
	n := int(objlen(L, 2))
	items := make([]wdg.Tab_Item, n, ui.frame_allocator(ctx))
	for i in 1 ..= n {
		rawgeti(L, 2, c.int(i))
		if type(L, -1) == LUA_TSTRING {
			items[i-1].label = strings.clone(lua_to_str(L, -1), ui.frame_allocator(ctx))
		} else if type(L, -1) == LUA_TTABLE {
			fill_from_luau(L, -1, ctx, &items[i-1])
		}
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
	changed := wdg.tabs(ctx, k, items, &active, variant)
	pushinteger(L, i64(active + 1))
	pushboolean(L, changed ? 1 : 0)
	return 2
}

@(private = "file")
l_combo :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	rt, ctx := require_active_ctx(L)
	k := ui.key(ctx, lua_to_str(L, 1))
	if type(L, 2) != LUA_TTABLE { lua_raise(L, "wdg.combo expects an array of option labels") }
	n := int(objlen(L, 2))
	options := make([]wdg.Combo_Option, n, ui.frame_allocator(ctx))
	for i in 1 ..= n {
		rawgeti(L, 2, c.int(i))
		if type(L, -1) == LUA_TSTRING {
			options[i-1].label = strings.clone(lua_to_str(L, -1), ui.frame_allocator(ctx))
		} else if type(L, -1) == LUA_TTABLE {
			fill_from_luau(L, -1, ctx, &options[i-1])
		}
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
	info := wdg.combo(ctx, k, opts, options, {}, st)
	pushinteger(L, i64(st.chosen_index + 1))
	pushboolean(L, info.changed ? 1 : 0)
	return 2
}

@(private = "file")
l_sparkline :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	_, ctx := require_active_ctx(L)
	k := ui.key(ctx, lua_to_str(L, 1))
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
	wdg.sparkline(ctx, k, vals, opts)
	return 0
}

@(private = "file")
l_card :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	_, ctx := require_active_ctx(L)
	nargs := gettop(L)
	k: u64 = 0
	body_idx: c.int = 0
	if nargs >= 1 && type(L, 1) == LUA_TFUNCTION {
		body_idx = 1
	} else {
		if nargs >= 1 && type(L, 1) == LUA_TSTRING { k = ui.key(ctx, lua_to_str(L, 1)) }
		if nargs >= 2 && type(L, 2) == LUA_TFUNCTION { body_idx = 2 }
	}
	if wdg.card_scope(ctx, k) {
		if body_idx != 0 {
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
l_toolbar :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	_, ctx := require_active_ctx(L)
	nargs := gettop(L)
	k: u64 = 0
	body_idx: c.int = 0
	if nargs >= 1 && type(L, 1) == LUA_TFUNCTION {
		body_idx = 1
	} else {
		if nargs >= 1 && type(L, 1) == LUA_TSTRING { k = ui.key(ctx, lua_to_str(L, 1)) }
		if nargs >= 2 && type(L, 2) == LUA_TFUNCTION { body_idx = 2 }
	}
	if wdg.toolbar_scope(ctx, k) {
		if body_idx != 0 {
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
l_collapsible :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	_, ctx := require_active_ctx(L)
	k := ui.key(ctx, lua_to_str(L, 1))
	title := lua_to_str(L, 2)
	open := toboolean(L, 3) != 0
	if wdg.collapsible_begin(ctx, k, title, &open) {
		if gettop(L) >= 4 && type(L, 4) == LUA_TFUNCTION {
			pushvalue(L, 4)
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
	k := ui.key(ctx, lua_to_str(L, 1))
	want_open := toboolean(L, 2) != 0
	st := bind.modal_state(&rt.states, k)
	st.open = want_open
	outcome := wdg.Modal_Outcome.Open
	if wdg.modal_scope(ctx, k, st, &outcome) {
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
	k := ui.key(ctx, gettop(L) >= 1 && type(L, 1) == LUA_TSTRING ? lua_to_str(L, 1) : "toasts")
	host_key := len(ctx.frame_stack) > 0 ? ctx.frame_stack[0].parent_key : u64(0)
	_ = wdg.toasts(ctx, k, &rt.states.toasts, host_key)
	return 0
}

@(private = "file")
l_spinner :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	_, ctx := require_active_ctx(L)
	k := ui.key(ctx, lua_to_str(L, 1))
	sz := gettop(L) >= 2 && type(L, 2) == LUA_TNUMBER ? ui.dp(ctx, f32(tonumber(L, 2))) : ui.dp(ctx, 24)
	wdg.spinner(ctx, k, sz)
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
		})
	} else {
		ui.label(ctx, name, ui.Options{font_size = ui.dp(ctx, sz_dp), text_color = col})
	}
	return 0
}

@(private = "file")
l_icon_button :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	_, ctx := require_active_ctx(L)
	k := ui.key(ctx, lua_to_str(L, 1))
	name := lua_to_str(L, 2)
	active := gettop(L) >= 3 && toboolean(L, 3) != 0
	if icon_id, ok := ic.by_name(name); ok {
		out := wdg.icon_button(ctx, k, ic.draw_user, rawptr(uintptr(icon_id)), name, wdg.Icon_Button_Opts{active = active})
		pushboolean(L, out.clicked ? 1 : 0)
		return 1
	}
	clicked := wdg.icon_button(ctx, k, name, name)
	pushboolean(L, clicked ? 1 : 0)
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
	setglobal(L, "wdg")
}
