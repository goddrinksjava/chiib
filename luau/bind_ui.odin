package luau

import "core:c"
import "core:strings"
import bind "chiib:bindings"
import ui "chiib:ui"

@(private = "file")
register_fn :: proc(L: ^Lua_State, name: cstring, fn: Lua_CFunction) {
	pushcclosure(L, fn, name, 0)
	setfield(L, -2, name)
}

@(private)
luau_table_reader :: proc(L: ^Lua_State) -> bind.Table_Reader {
	return bind.Table_Reader{
		user = L,
		iter_fields = proc(user: rawptr, table_handle: int, visit_ctx: rawptr, visit: bind.Field_Visit_Proc) {
			Ls := (^Lua_State)(user)
			abs := lua_absindex(Ls, c.int(table_handle))
			pushnil(Ls)
			for next(Ls, abs) != 0 {
				if type(Ls, -2) == LUA_TSTRING {
					k := lua_to_str(Ls, -2)
					vh := int(gettop(Ls))
					vk := bind.Value_Kind.Other
					switch type(Ls, -1) {
					case LUA_TBOOLEAN:        vk = .Bool
					case LUA_TNUMBER:         vk = .Number
					case LUA_TSTRING:         vk = .String
					case LUA_TTABLE:          vk = .Table
					case LUA_TNIL, LUA_TNONE: vk = .Nil
					}
					visit(visit_ctx, k, vh, vk)
				}
				lua_pop(Ls, 1) // pop value, keep key for lua_next
			}
		},
		as_bool   = proc(user: rawptr, h: int) -> bool   { return toboolean((^Lua_State)(user), c.int(h)) != 0 },
		as_f64    = proc(user: rawptr, h: int) -> f64    { return tonumber((^Lua_State)(user), c.int(h)) },
		as_string = proc(user: rawptr, h: int) -> string { return lua_to_str((^Lua_State)(user), c.int(h)) },
	}
}

@(private)
fill_from_luau :: proc(L: ^Lua_State, idx: c.int, ctx: ^ui.Context, dst: ^$T) {
	if type(L, idx) != LUA_TTABLE { return }
	rt := get_runtime(L)
	if rt == nil { return }
	r := luau_table_reader(L)
	bind.fill_struct(&rt.states.reflect, &r, int(lua_absindex(L, idx)), ctx, dst)
}

// Parse a Sizing table `{ kind = "fixed"|"fill"|"fit"|"grow"|"pct", value = n, min = n, max = n }`
// or a plain number (interpreted as dp fixed size).
@(private)
parse_sizing :: proc(L: ^Lua_State, idx: c.int, ctx: ^ui.Context) -> ui.Sizing {
	abs := lua_absindex(L, idx)
	switch type(L, abs) {
	case LUA_TNUMBER:
		return ui.fixed(ui.dp(ctx, f32(tonumber(L, abs))))
	case LUA_TTABLE:
		s := ui.sizing_fit()
		if getfield(L, abs, "kind") == LUA_TSTRING {
			switch lua_to_str(L, -1) {
			case "fixed": s.kind = .Fixed
			case "fill":  s.kind = .Fill
			case "fit":   s.kind = .Fit
			case "grow":  s.kind = .Grow
			case "pct":   s.kind = .Pct
			}
		}
		lua_pop(L, 1)
		if getfield(L, abs, "value") == LUA_TNUMBER {
			v := f32(tonumber(L, -1))
			if s.kind == .Fixed { s.value = ui.dp(ctx, v) } else { s.value = ui.Px(v) }
		}
		lua_pop(L, 1)
		if getfield(L, abs, "min") == LUA_TNUMBER { s.min = ui.dp(ctx, f32(tonumber(L, -1))) }
		lua_pop(L, 1)
		if getfield(L, abs, "max") == LUA_TNUMBER { s.max = ui.dp(ctx, f32(tonumber(L, -1))) }
		lua_pop(L, 1)
		return s
	}
	return {}
}

@(private)
parse_inset :: proc(L: ^Lua_State, idx: c.int, ctx: ^ui.Context) -> ui.Inset {
	abs := lua_absindex(L, idx)
	switch type(L, abs) {
	case LUA_TNUMBER:
		return ui.dp_pad(ctx, f32(tonumber(L, abs)))
	case LUA_TTABLE:
		ins: ui.Inset
		if getfield(L, abs, "l") == LUA_TNUMBER { ins.l = ui.dp(ctx, f32(tonumber(L, -1))) }
		lua_pop(L, 1)
		if getfield(L, abs, "t") == LUA_TNUMBER { ins.t = ui.dp(ctx, f32(tonumber(L, -1))) }
		lua_pop(L, 1)
		if getfield(L, abs, "r") == LUA_TNUMBER { ins.r = ui.dp(ctx, f32(tonumber(L, -1))) }
		lua_pop(L, 1)
		if getfield(L, abs, "b") == LUA_TNUMBER { ins.b = ui.dp(ctx, f32(tonumber(L, -1))) }
		lua_pop(L, 1)
		return ins
	}
	return {}
}

@(private)
parse_options :: proc(L: ^Lua_State, idx: c.int, ctx: ^ui.Context) -> ui.Options {
	o: ui.Options
	if type(L, idx) != LUA_TTABLE { return o }
	abs := lua_absindex(L, idx)

	if getfield(L, abs, "key") == LUA_TSTRING {
		o.key = ui.key(ctx, lua_to_str(L, -1))
	}
	lua_pop(L, 1)

	if getfield(L, abs, "width") != LUA_TNIL { o.width = parse_sizing(L, -1, ctx) }
	lua_pop(L, 1)
	if getfield(L, abs, "height") != LUA_TNIL { o.height = parse_sizing(L, -1, ctx) }
	lua_pop(L, 1)

	if getfield(L, abs, "bg") == LUA_TNUMBER { o.bg = ui.Packed_Color(u32(tonumber(L, -1))) }
	lua_pop(L, 1)
	if getfield(L, abs, "text_color") == LUA_TNUMBER { o.text_color = ui.Packed_Color(u32(tonumber(L, -1))) }
	lua_pop(L, 1)
	if getfield(L, abs, "font_size") == LUA_TNUMBER { o.font_size = ui.dp(ctx, f32(tonumber(L, -1))) }
	lua_pop(L, 1)
	if getfield(L, abs, "gap") == LUA_TNUMBER { o.gap = ui.dp(ctx, f32(tonumber(L, -1))) }
	lua_pop(L, 1)
	if getfield(L, abs, "pad") != LUA_TNIL { o.pad = parse_inset(L, -1, ctx) }
	lua_pop(L, 1)
	if getfield(L, abs, "radius") == LUA_TNUMBER { o.radius = ui.dp(ctx, f32(tonumber(L, -1))) }
	lua_pop(L, 1)
	if getfield(L, abs, "border") == LUA_TNUMBER { o.border = ui.Packed_Color(u32(tonumber(L, -1))) }
	lua_pop(L, 1)
	if getfield(L, abs, "border_w") == LUA_TNUMBER { o.border_w = ui.dp(ctx, f32(tonumber(L, -1))) }
	lua_pop(L, 1)
	if getfield(L, abs, "z") == LUA_TNUMBER { o.z = u8(clamp(int(tonumber(L, -1)), 0, 255)) }
	lua_pop(L, 1)
	if getfield(L, abs, "clickable") == LUA_TBOOLEAN { o.clickable = toboolean(L, -1) != 0 }
	lua_pop(L, 1)
	if getfield(L, abs, "focusable") == LUA_TBOOLEAN { o.focusable = toboolean(L, -1) != 0 }
	lua_pop(L, 1)
	if getfield(L, abs, "clip") == LUA_TBOOLEAN && toboolean(L, -1) != 0 { o.clip = .Local }
	lua_pop(L, 1)

	if getfield(L, abs, "justify") == LUA_TSTRING {
		switch lua_to_str(L, -1) {
		case "start":   o.justify = .Start
		case "center":  o.justify = .Center
		case "end":     o.justify = .End
		case "between": o.justify = .Between
		case "around":  o.justify = .Around
		case "evenly":  o.justify = .Evenly
		}
	}
	lua_pop(L, 1)

	if getfield(L, abs, "cross") == LUA_TSTRING {
		switch lua_to_str(L, -1) {
		case "start":   o.cross = .Start
		case "center":  o.cross = .Center
		case "end":     o.cross = .End
		case "stretch": o.cross = .Stretch
		}
	}
	lua_pop(L, 1)

	if getfield(L, abs, "layer") == LUA_TSTRING {
		switch lua_to_str(L, -1) {
		case "base":    o.layer = .Base
		case "raised":  o.layer = .Raised
		case "popover": o.layer = .Popover
		case "modal":   o.layer = .Modal
		case "toast":   o.layer = .Toast
		case "tooltip": o.layer = .Tooltip
		case "overlay": o.layer = .Overlay
		}
	}
	lua_pop(L, 1)

	return o
}

@(private = "file")
push_sizing_table :: proc(L: ^Lua_State, kind: cstring, val: f64) -> c.int {
	createtable(L, 0, 2)
	pushlstring(L, raw_data(string(kind)), c.size_t(len(kind)))
	setfield(L, -2, "kind")
	pushnumber(L, val)
	setfield(L, -2, "value")
	return 1
}

@(private = "file")
l_fixed :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	return push_sizing_table(L, "fixed", tonumber(L, 1))
}

@(private = "file")
l_fill :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	w := gettop(L) >= 1 && type(L, 1) == LUA_TNUMBER ? tonumber(L, 1) : 1.0
	return push_sizing_table(L, "fill", w)
}

@(private = "file")
l_fit :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	return push_sizing_table(L, "fit", 0)
}

@(private = "file")
l_grow :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	w := gettop(L) >= 1 && type(L, 1) == LUA_TNUMBER ? tonumber(L, 1) : 1.0
	return push_sizing_table(L, "grow", w)
}

@(private = "file")
l_pct :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	return push_sizing_table(L, "pct", tonumber(L, 1))
}

@(private = "file")
l_pad :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	v := tonumber(L, 1)
	createtable(L, 0, 4)
	pushnumber(L, v); setfield(L, -2, "l")
	pushnumber(L, v); setfield(L, -2, "t")
	pushnumber(L, v); setfield(L, -2, "r")
	pushnumber(L, v); setfield(L, -2, "b")
	return 1
}

@(private = "file")
l_pad_xy :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	x := tonumber(L, 1)
	y := tonumber(L, 2)
	createtable(L, 0, 4)
	pushnumber(L, x); setfield(L, -2, "l")
	pushnumber(L, y); setfield(L, -2, "t")
	pushnumber(L, x); setfield(L, -2, "r")
	pushnumber(L, y); setfield(L, -2, "b")
	return 1
}

@(private = "file")
l_rgb :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	r := u8(clamp(int(tonumber(L, 1)), 0, 255))
	g := u8(clamp(int(tonumber(L, 2)), 0, 255))
	b := u8(clamp(int(tonumber(L, 3)), 0, 255))
	pushnumber(L, f64(u32(ui.rgb(r, g, b))))
	return 1
}

@(private = "file")
l_rgba :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	r := u8(clamp(int(tonumber(L, 1)), 0, 255))
	g := u8(clamp(int(tonumber(L, 2)), 0, 255))
	b := u8(clamp(int(tonumber(L, 3)), 0, 255))
	a := u8(clamp(int(tonumber(L, 4)), 0, 255))
	pushnumber(L, f64(u32(ui.rgba(r, g, b, a))))
	return 1
}

@(private = "file")
l_hex :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	v := u32(tonumber(L, 1))
	a := gettop(L) >= 2 && type(L, 2) == LUA_TNUMBER ? u8(clamp(int(tonumber(L, 2)), 0, 255)) : u8(255)
	pushnumber(L, f64(u32(ui.hex(v, a))))
	return 1
}

@(private = "file")
run_container :: proc(L: ^Lua_State, is_row: bool) -> c.int {
	_, ctx := require_active_ctx(L)
	nargs := gettop(L)
	opts: ui.Options
	body_idx: c.int = 0
	if nargs >= 1 && type(L, 1) == LUA_TFUNCTION {
		body_idx = 1
	} else {
		if nargs >= 1 && type(L, 1) == LUA_TTABLE {
			opts = parse_options(L, 1, ctx)
		}
		if nargs >= 2 && type(L, 2) == LUA_TFUNCTION {
			body_idx = 2
		}
	}
	if is_row { ui.row(ctx, opts) } else { ui.column(ctx, opts) }
	if body_idx != 0 {
		pushvalue(L, body_idx)
		st := pcall(L, 0, 0)
		ui.end(ctx)
		if st != LUA_OK {
			msg := strings.clone(lua_to_str(L, -1), context.temp_allocator)
			lua_pop(L, 1)
			lua_raise(L, msg)
		}
	} else {
		ui.end(ctx)
	}
	return 0
}

@(private = "file")
l_column :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	return run_container(L, false)
}

@(private = "file")
l_row :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	return run_container(L, true)
}

@(private = "file")
l_open_column :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	_, ctx := require_active_ctx(L)
	opts := gettop(L) >= 1 ? parse_options(L, 1, ctx) : ui.Options{}
	ui.column(ctx, opts)
	return 0
}

@(private = "file")
l_open_row :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	_, ctx := require_active_ctx(L)
	opts := gettop(L) >= 1 ? parse_options(L, 1, ctx) : ui.Options{}
	ui.row(ctx, opts)
	return 0
}

@(private = "file")
l_close :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	_, ctx := require_active_ctx(L)
	ui.end(ctx)
	return 0
}

@(private = "file")
l_box :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	_, ctx := require_active_ctx(L)
	opts := gettop(L) >= 1 ? parse_options(L, 1, ctx) : ui.Options{}
	ui.box(ctx, opts)
	return 0
}

@(private = "file")
l_label :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	_, ctx := require_active_ctx(L)
	txt := lua_to_str(L, 1)
	opts := gettop(L) >= 2 ? parse_options(L, 2, ctx) : ui.Options{width = ui.fit(), height = ui.fit()}
	if opts.width.kind == .Unset { opts.width = ui.fit() }
	if opts.height.kind == .Unset { opts.height = ui.fit() }
	ui.label(ctx, txt, opts)
	return 0
}

@(private = "file")
l_spacer :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	_, ctx := require_active_ctx(L)
	w := gettop(L) >= 1 && type(L, 1) == LUA_TNUMBER ? f32(tonumber(L, 1)) : 1
	ui.box(ctx, ui.Options{width = ui.grow(w), height = ui.grow(w)})
	return 0
}

@(private = "file")
l_scroll :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	rt, ctx := require_active_ctx(L)
	key_str := lua_to_str(L, 1)
	k := ui.key(ctx, key_str)
	opts := ui.Scroll_Opts{
		key    = k,
		width  = ui.fill(),
		height = ui.fill(),
		axes   = {.Y},
		thumbs = {.Y},
	}
	body_idx: c.int = 2
	if gettop(L) >= 3 && type(L, 2) == LUA_TTABLE {
		if getfield(L, 2, "width") != LUA_TNIL { opts.width = parse_sizing(L, -1, ctx) }
		lua_pop(L, 1)
		if getfield(L, 2, "height") != LUA_TNIL { opts.height = parse_sizing(L, -1, ctx) }
		lua_pop(L, 1)
		body_idx = 3
	}
	st := bind.scroll_state(&rt.states, k)
	panel := ui.scroll_begin(ctx, opts, st)
	if type(L, body_idx) == LUA_TFUNCTION {
		pushvalue(L, body_idx)
		status := pcall(L, 0, 0)
		ui.scroll_end(ctx, opts, st, panel)
		if status != LUA_OK {
			msg := strings.clone(lua_to_str(L, -1), context.temp_allocator)
			lua_pop(L, 1)
			lua_raise(L, msg)
		}
	} else {
		ui.scroll_end(ctx, opts, st, panel)
	}
	return 0
}

@(private = "file")
l_key_scope :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	_, ctx := require_active_ctx(L)
	name := lua_to_str(L, 1)
	ui.push_key(ctx, name)
	if type(L, 2) == LUA_TFUNCTION {
		pushvalue(L, 2)
		st := pcall(L, 0, 0)
		ui.pop_key(ctx)
		if st != LUA_OK {
			msg := strings.clone(lua_to_str(L, -1), context.temp_allocator)
			lua_pop(L, 1)
			lua_raise(L, msg)
		}
	} else {
		ui.pop_key(ctx)
	}
	return 0
}

@(private = "file")
l_alpha_scope :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	_, ctx := require_active_ctx(L)
	a := f32(tonumber(L, 1))
	ui.push_alpha(ctx, a)
	if type(L, 2) == LUA_TFUNCTION {
		pushvalue(L, 2)
		st := pcall(L, 0, 0)
		ui.pop_alpha(ctx)
		if st != LUA_OK {
			msg := strings.clone(lua_to_str(L, -1), context.temp_allocator)
			lua_pop(L, 1)
			lua_raise(L, msg)
		}
	} else {
		ui.pop_alpha(ctx)
	}
	return 0
}

@(private = "file")
l_disabled_scope :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	_, ctx := require_active_ctx(L)
	on := toboolean(L, 1) != 0
	ui.push_disabled(ctx, on)
	if type(L, 2) == LUA_TFUNCTION {
		pushvalue(L, 2)
		st := pcall(L, 0, 0)
		ui.pop_disabled(ctx)
		if st != LUA_OK {
			msg := strings.clone(lua_to_str(L, -1), context.temp_allocator)
			lua_pop(L, 1)
			lua_raise(L, msg)
		}
	} else {
		ui.pop_disabled(ctx)
	}
	return 0
}

@(private = "file")
l_now_ms :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	_, ctx := require_active_ctx(L)
	pushnumber(L, f64(ctx.now_ms))
	return 1
}

@(private = "file")
l_scale :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	_, ctx := require_active_ctx(L)
	pushnumber(L, f64(ctx.scale))
	return 1
}

@(private = "file")
l_avail :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	_, ctx := require_active_ctx(L)
	s := ctx.scale > 0 ? ctx.scale : 1.0
	pushnumber(L, f64(f32(ctx.avail.x) / s))
	pushnumber(L, f64(f32(ctx.avail.y) / s))
	return 2
}

@(private = "file")
vlist_identity_id :: proc(i: i32, _: rawptr) -> u64 {
	return u64(i) + 1
}

// ui.vlist(key, count, est_item_h_dp, render_item_fn, opts?)
@(private = "file")
l_vlist :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	rt, ctx := require_active_ctx(L)
	k := ui.key(ctx, lua_to_str(L, 1))
	count := i32(tonumber(L, 2))
	est_h := ui.dp(ctx, f32(tonumber(L, 3)))
	if est_h <= 0 { est_h = ui.dp(ctx, 48) }
	if type(L, 4) != LUA_TFUNCTION { lua_raise(L, "ui.vlist expects render function as arg 4") }

	sopts := ui.Scroll_Opts{
		key    = k,
		width  = ui.fill(),
		height = ui.grow(),
		thumbs = {.Y},
	}
	if gettop(L) >= 5 && type(L, 5) == LUA_TTABLE {
		o := parse_options(L, 5, ctx)
		if o.width.kind != .Fit || o.width.value != 0 { sopts.width = o.width }
		if o.height.kind != .Fit || o.height.value != 0 { sopts.height = o.height }
	}
	sc := bind.scroll_state(&rt.states, k)
	if _, ok := rt.vlists[k]; !ok { rt.vlists[k] = {} }
	vl := &rt.vlists[k]
	vp_h := ctx.avail.y
	if r, ok := ui.last_rect(ctx, k); ok && r.h > 0 { vp_h = r.h }

	if ui.scroll_scope(ctx, sopts, sc) {
		first, last := ui.vlist_begin(ctx, vl, sc, vp_h, count, vlist_identity_id, u64(count), est_h, nil)
		for i in first ..< last {
			rk := ui.vlist_row_key(vl, u64(i) + 1)
			if ui.column_scope(ctx, ui.Options{key = rk, width = ui.fill(), height = ui.fit()}) {
				pushvalue(L, 4)
				pushinteger(L, i64(i + 1)) // 1-indexed in Luau
				st := pcall(L, 1, 0)
				if st != LUA_OK {
					msg := strings.clone(lua_to_str(L, -1), context.temp_allocator)
					lua_pop(L, 1)
					ui.vlist_end(ctx, vl, sc)
					lua_raise(L, msg)
				}
			}
		}
		ui.vlist_end(ctx, vl, sc)
	}
	return 0
}

// ui.vgrid(key, count, cols, cell_h_dp, render_item_fn, opts?)
@(private = "file")
l_vgrid :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	rt, ctx := require_active_ctx(L)
	k := ui.key(ctx, lua_to_str(L, 1))
	count := i32(tonumber(L, 2))
	cols := i32(tonumber(L, 3))
	cell_h := ui.dp(ctx, f32(tonumber(L, 4)))
	if cell_h <= 0 { cell_h = ui.dp(ctx, 80) }
	if type(L, 5) != LUA_TFUNCTION { lua_raise(L, "ui.vgrid expects render function as arg 5") }

	sopts := ui.Scroll_Opts{
		key    = k,
		width  = ui.fill(),
		height = ui.grow(),
		thumbs = {.Y},
	}
	gap := ui.dp(ctx, 8)
	if gettop(L) >= 6 && type(L, 6) == LUA_TTABLE {
		o := parse_options(L, 6, ctx)
		if o.width.kind != .Fit || o.width.value != 0 { sopts.width = o.width }
		if o.height.kind != .Fit || o.height.value != 0 { sopts.height = o.height }
		if o.gap > 0 { gap = o.gap }
	}
	sc := bind.scroll_state(&rt.states, k)
	if _, ok := rt.vgrids[k]; !ok { rt.vgrids[k] = {} }
	vg := &rt.vgrids[k]
	vp_w := ctx.avail.x
	vp_h := ctx.avail.y
	if r, ok := ui.last_rect(ctx, k); ok && r.w > 0 && r.h > 0 { vp_w = r.w; vp_h = r.h }

	if ui.scroll_scope(ctx, sopts, sc) {
		first, last := ui.vgrid_begin(ctx, vg, sc, vp_w, vp_h, {
			count  = count,
			cols   = max(cols, 1),
			cell_h = cell_h,
			gap_x  = gap,
			gap_y  = gap,
		})
		eff_cols := max(vg.cols, 1)
		for row_start := first; row_start < last; row_start += eff_cols {
			if ui.row_scope(ctx, ui.Options{width = ui.fill(), height = ui.fixed(cell_h), gap = gap}) {
				for c_i in 0 ..< eff_cols {
					idx := row_start + c_i
					if idx >= last {
						ui.box(ctx, ui.Options{width = ui.grow(), height = ui.fill()})
						continue
					}
					ck := ui.vgrid_cell_key(vg, u64(idx) + 1)
					if ui.column_scope(ctx, ui.Options{key = ck, width = ui.grow(), height = ui.fill()}) {
						pushvalue(L, 5)
						pushinteger(L, i64(idx + 1))
						st := pcall(L, 1, 0)
						if st != LUA_OK {
							msg := strings.clone(lua_to_str(L, -1), context.temp_allocator)
							lua_pop(L, 1)
							ui.vgrid_end(ctx, vg, sc)
							lua_raise(L, msg)
						}
					}
				}
			}
		}
		ui.vgrid_end(ctx, vg, sc)
	}
	return 0
}

// ui.image(key, src, opts?)
@(private = "file")
l_image :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	rt, ctx := require_active_ctx(L)
	k := ui.key(ctx, lua_to_str(L, 1))
	src := lua_to_str(L, 2)
	opts := ui.Options{
		key    = k,
		width  = ui.fill(),
		height = ui.fixed(ui.dp(ctx, 160)),
		radius = ui.dp(ctx, 8),
	}
	if gettop(L) >= 3 && type(L, 3) == LUA_TTABLE {
		parsed := parse_options(L, 3, ctx)
		parsed.key = k
		opts = parsed
	}
	if rt.resolve_image != nil {
		if tex, w, h, ok := rt.resolve_image(src, rt.image_user); ok && tex != {} {
			ui.texture(ctx, opts, tex.idx, tex.gen, ui.Px(w), ui.Px(h))
			return 0
		}
	}
	if opts.bg == 0 { opts.bg = ui.rgba(128, 128, 128, 36) }
	ui.box(ctx, opts)
	return 0
}

@(private)
register_ui_bindings :: proc(rt: ^Runtime) {
	L := rt.L
	createtable(L, 0, 28)
	register_fn(L, "column", l_column)
	register_fn(L, "row", l_row)
	register_fn(L, "open_column", l_open_column)
	register_fn(L, "open_row", l_open_row)
	register_fn(L, "close", l_close)
	register_fn(L, "box", l_box)
	register_fn(L, "label", l_label)
	register_fn(L, "spacer", l_spacer)
	register_fn(L, "scroll", l_scroll)
	register_fn(L, "vlist", l_vlist)
	register_fn(L, "vgrid", l_vgrid)
	register_fn(L, "image", l_image)
	register_fn(L, "key_scope", l_key_scope)
	register_fn(L, "alpha_scope", l_alpha_scope)
	register_fn(L, "disabled_scope", l_disabled_scope)
	register_fn(L, "fixed", l_fixed)
	register_fn(L, "fill", l_fill)
	register_fn(L, "fit", l_fit)
	register_fn(L, "grow", l_grow)
	register_fn(L, "pct", l_pct)
	register_fn(L, "pad", l_pad)
	register_fn(L, "pad_xy", l_pad_xy)
	register_fn(L, "rgb", l_rgb)
	register_fn(L, "rgba", l_rgba)
	register_fn(L, "hex", l_hex)
	register_fn(L, "now_ms", l_now_ms)
	register_fn(L, "scale", l_scale)
	register_fn(L, "avail", l_avail)
	setglobal(L, "ui")
}
