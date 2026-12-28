package luau

import "base:runtime"
import "core:c"
import "core:strings"
import bind "chiib:bindings"
import t "chiib:text"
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


@(private = "package")
lua_key :: proc(L: ^Lua_State, idx: c.int, ctx: ^ui.Context) -> u64 {
	switch type(L, idx) {
	case LUA_TNUMBER: return u64(tonumber(L, idx))
	case LUA_TSTRING: return ui.key(ctx, lua_to_str(L, idx))
	}
	return 0
}

@(private = "file")
l_ui_key :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	_, ctx := require_active_ctx(L)
	k := ui.key(ctx, lua_to_str(L, 1))
	pushnumber(L, f64(k))
	return 1
}

@(private = "file")
l_ui_key_from :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	base: u64 = 0
	if type(L, 1) == LUA_TNUMBER { base = u64(tonumber(L, 1)) }
	name := lua_to_str(L, 2)
	k := ui.key_from(base, name)
	pushnumber(L, f64(k))
	return 1
}

@(private)
parse_options :: proc(L: ^Lua_State, idx: c.int, ctx: ^ui.Context) -> ui.Options {
	o: ui.Options
	if type(L, idx) != LUA_TTABLE { return o }
	abs := lua_absindex(L, idx)
	// Reflection fills every plain, sizing, inset, color, enum, Maybe, and
	// nested struct field on ui.Options; the special parsers below handle
	// Luau string keys, bitsets, fixed arrays, and legacy shorthands.
	fill_from_luau(L, abs, ctx, &o)

	if getfield(L, abs, "key") == LUA_TSTRING {
		o.key = lua_key(L, -1, ctx)
	}
	lua_pop(L, 1)

	// Legacy boolean `clip = true` means local clipping.
	if getfield(L, abs, "clip") == LUA_TBOOLEAN {
		o.clip = toboolean(L, -1) != 0 ? .Local : .None
	}
	lua_pop(L, 1)

	// `text_align = "center"` shorthand sets horizontal alignment.
	if getfield(L, abs, "text_align") == LUA_TSTRING {
		switch lua_to_str(L, -1) {
		case "start":  o.text_align = {.Start, .Start}
		case "center": o.text_align = {.Center, .Start}
		case "end":    o.text_align = {.End, .Start}
		}
	}
	lua_pop(L, 1)

	if getfield(L, abs, "wheel") != LUA_TNIL {
		wheel_type := type(L, -1)
		if wheel_type == LUA_TSTRING {
			parse_wheel_spec(L, -1, &o.wheel)
		} else if wheel_type == LUA_TTABLE {
			n := int(objlen(L, -1))
			for i in 1 ..= n {
				rawgeti(L, -1, c.int(i))
				if type(L, -1) == LUA_TSTRING { parse_wheel_spec(L, -1, &o.wheel) }
				lua_pop(L, 1)
			}
		}
	}
	lua_pop(L, 1)

	if getfield(L, abs, "radii4") == LUA_TTABLE {
		for i in 0 ..< 4 {
			rawgeti(L, -1, c.int(i + 1))
			if type(L, -1) == LUA_TNUMBER { o.radii4[i] = ui.dp(ctx, f32(tonumber(L, -1))) }
			lua_pop(L, 1)
		}
		o.radii4_set = true
	}
	lua_pop(L, 1)

	if getfield(L, abs, "spans") == LUA_TTABLE {
		n := int(objlen(L, -1))
		al := ui.frame_allocator(ctx)
		spans := make([]ui.Text_Span, n, al)
		for i in 1 ..= n {
			rawgeti(L, -1, c.int(i))
			if type(L, -1) == LUA_TTABLE {
				sp := &spans[i - 1]
				if getfield(L, -1, "start") == LUA_TNUMBER { sp.start = i32(tonumber(L, -1)) }
				lua_pop(L, 1)
				if getfield(L, -1, "end") == LUA_TNUMBER { sp.end = i32(tonumber(L, -1)) }
				lua_pop(L, 1)
				if getfield(L, -1, "color") == LUA_TNUMBER { sp.color = ui.Packed_Color(u32(tonumber(L, -1))) }
				lua_pop(L, 1)
				if getfield(L, -1, "font") == LUA_TNUMBER { sp.font = t.Font_Id(u32(tonumber(L, -1))) }
				lua_pop(L, 1)
				if getfield(L, -1, "font_size") == LUA_TNUMBER { sp.font_size = ui.dp(ctx, f32(tonumber(L, -1))) }
				lua_pop(L, 1)
				if getfield(L, -1, "weight") == LUA_TNUMBER { sp.weight = u16(clamp(int(tonumber(L, -1)), 0, 65535)) }
				lua_pop(L, 1)
				if getfield(L, -1, "slant") == LUA_TSTRING {
					switch lua_to_str(L, -1) {
					case "upright": sp.slant = t.Font_Slant.Upright
					case "italic":  sp.slant = t.Font_Slant.Italic
					case "oblique": sp.slant = t.Font_Slant.Oblique
					}
				}
				lua_pop(L, 1)
				if getfield(L, -1, "underline") == LUA_TBOOLEAN { sp.underline = toboolean(L, -1) != 0 }
				lua_pop(L, 1)
			}
			lua_pop(L, 1)
		}
		o.spans = spans
	}
	lua_pop(L, 1)

	if getfield(L, abs, "float") == LUA_TTABLE {
		if getfield(L, -1, "anchor") == LUA_TSTRING {
			o.float.anchor = lua_key(L, -1, ctx)
		}
		lua_pop(L, 1)
	}
	lua_pop(L, 1)

	if getfield(L, abs, "sem") == LUA_TTABLE {
		if getfield(L, -1, "states") != LUA_TNIL {
			st_type := type(L, -1)
			if st_type == LUA_TSTRING {
				o.sem.states |= parse_sem_state(L, -1)
			} else if st_type == LUA_TTABLE {
				n := int(objlen(L, -1))
				for i in 1 ..= n {
					rawgeti(L, -1, c.int(i))
					if type(L, -1) == LUA_TSTRING { o.sem.states |= parse_sem_state(L, -1) }
					lua_pop(L, 1)
				}
			}
		}
		lua_pop(L, 1)
	}
	lua_pop(L, 1)

	return o
}

@(private = "file")
parse_wheel_spec :: proc(L: ^Lua_State, idx: c.int, out: ^bit_set[ui.Wheel_Dir]) {
	s := lua_to_str(L, idx)
	rest := s
	for tok in strings.split_iterator(&rest, ",") {
		t := strings.trim_space(tok)
		switch t {
		case "all", "*":
			out^ |= {.Up, .Down, .Left, .Right}
		case "vertical":
			out^ |= {.Up, .Down}
		case "horizontal":
			out^ |= {.Left, .Right}
		case "up":    out^ |= {.Up}
		case "down":  out^ |= {.Down}
		case "left":  out^ |= {.Left}
		case "right": out^ |= {.Right}
		}
	}
}

@(private = "file")
parse_sem_state :: proc(L: ^Lua_State, idx: c.int) -> ui.Sem_State {
	s := lua_to_str(L, idx)
	for tok in strings.split_iterator(&s, ",") {
		switch strings.trim_space(tok) {
		case "focused":         return {.Focused}
		case "disabled":        return {.Disabled}
		case "checked":         return {.Checked}
		case "expanded":        return {.Expanded}
		case "selected":        return {.Selected}
		case "modal":           return {.Modal}
		case "read_only", "readonly": return {.Read_Only}
		}
	}
	return {}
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
	if is_row { ui.row(ctx, opts, lua_loc(L)) } else { ui.column(ctx, opts, lua_loc(L)) }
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
	ui.column(ctx, opts, lua_loc(L))
	return 0
}

@(private = "file")
l_open_row :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	_, ctx := require_active_ctx(L)
	opts := gettop(L) >= 1 ? parse_options(L, 1, ctx) : ui.Options{}
	ui.row(ctx, opts, lua_loc(L))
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
	ui.box(ctx, opts, lua_loc(L))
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
	ui.label(ctx, txt, opts, lua_loc(L))
	return 0
}

@(private = "file")
l_spacer :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	_, ctx := require_active_ctx(L)
	w := gettop(L) >= 1 && type(L, 1) == LUA_TNUMBER ? f32(tonumber(L, 1)) : 1
	ui.box(ctx, ui.Options{width = ui.grow(w), height = ui.grow(w)}, lua_loc(L))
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
	k := lua_key(L, 1, ctx)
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
			if ui.column_scope(ctx, ui.Options{key = rk, width = ui.fill(), height = ui.fit()}, lua_loc(L)) {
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
	k := lua_key(L, 1, ctx)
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
			if ui.row_scope(ctx, ui.Options{width = ui.fill(), height = ui.fixed(cell_h), gap = gap}, lua_loc(L)) {
				for c_i in 0 ..< eff_cols {
					idx := row_start + c_i
					if idx >= last {
						ui.box(ctx, ui.Options{width = ui.grow(), height = ui.fill()})
						continue
					}
					ck := ui.vgrid_cell_key(vg, u64(idx) + 1)
					if ui.column_scope(ctx, ui.Options{key = ck, width = ui.grow(), height = ui.fill()}, lua_loc(L)) {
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
	k := lua_key(L, 1, ctx)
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
			ui.texture(ctx, opts, tex.idx, tex.gen, ui.Px(w), ui.Px(h), loc = lua_loc(L))
			return 0
		}
	}
	if opts.bg == 0 { opts.bg = ui.rgba(128, 128, 128, 36) }
	ui.box(ctx, opts, lua_loc(L))
	return 0
}

@(private = "file")
Container_Kind :: enum u8 {
	Overlay,
	Absolute,
	Wrap_Row,
	Wrap_Column,
	Inline,
	Selection_Area,
}

@(private = "file")
container_open :: proc(ctx: ^ui.Context, kind: Container_Kind, o: ui.Options, loc: runtime.Source_Code_Location = {}) {
	switch kind {
	case .Overlay:         ui.overlay(ctx, o, loc)
	case .Absolute:        ui.absolute(ctx, o, loc)
	case .Wrap_Row:        ui.wrap_row(ctx, o, loc)
	case .Wrap_Column:     ui.wrap_column(ctx, o, loc)
	case .Inline:          ui.inline(ctx, o, loc)
	case .Selection_Area:  _ = ui.selection_area_begin(ctx, o)
	}
}

@(private = "file")
container_close :: proc(ctx: ^ui.Context, kind: Container_Kind) {
	switch kind {
	case .Overlay, .Absolute, .Wrap_Row, .Wrap_Column, .Inline:
		ui.end(ctx)
	case .Selection_Area:
		_ = ui.selection_area_end(ctx)
	}
}

@(private = "file")
run_container_kind :: proc(L: ^Lua_State, kind: Container_Kind) -> c.int {
	context = odin_ctx_for_c(L)
	_, ctx := require_active_ctx(L)
	nargs := gettop(L)
	opts: ui.Options
	body_idx: c.int = 0
	key_str := ""
	if nargs >= 1 && type(L, 1) == LUA_TFUNCTION {
		body_idx = 1
	} else {
		if nargs >= 1 && type(L, 1) == LUA_TTABLE {
			opts = parse_options(L, 1, ctx)
		} else if nargs >= 1 && type(L, 1) == LUA_TSTRING {
			key_str = lua_to_str(L, 1)
		}
		if nargs >= 2 && type(L, 2) == LUA_TFUNCTION {
			body_idx = 2
		} else if nargs >= 2 && type(L, 2) == LUA_TTABLE && key_str != "" {
			opts = parse_options(L, 2, ctx)
			if nargs >= 3 && type(L, 3) == LUA_TFUNCTION { body_idx = 3 }
		}
	}
	if key_str != "" { opts.key = ui.key(ctx, key_str) }
	if kind == .Selection_Area && opts.key == 0 {
		lua_raise(L, "ui.selection_area_scope requires a key (opts.key or a key string)")
	}
	container_open(ctx, kind, opts, lua_loc(L))
	if body_idx != 0 {
		pushvalue(L, body_idx)
		st := pcall(L, 0, 0)
		container_close(ctx, kind)
		if st != LUA_OK {
			msg := strings.clone(lua_to_str(L, -1), context.temp_allocator)
			lua_pop(L, 1)
			lua_raise(L, msg)
		}
	} else {
		// With no body argument the caller gets an explicit open_* container
		// only through the open_* bindings; a bare scope call is a no-op body.
		container_close(ctx, kind)
	}
	return 0
}

@(private = "file")
l_overlay :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	return run_container_kind(L, .Overlay)
}

@(private = "file")
l_absolute :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	return run_container_kind(L, .Absolute)
}

@(private = "file")
l_wrap_row :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	return run_container_kind(L, .Wrap_Row)
}

@(private = "file")
l_wrap_column :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	return run_container_kind(L, .Wrap_Column)
}

@(private = "file")
l_inline :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	return run_container_kind(L, .Inline)
}

@(private = "file")
l_selection_area_scope :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	return run_container_kind(L, .Selection_Area)
}

@(private = "file")
l_open_overlay :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	_, ctx := require_active_ctx(L)
	ui.overlay(ctx, gettop(L) >= 1 ? parse_options(L, 1, ctx) : ui.Options{}, lua_loc(L))
	return 0
}

@(private = "file")
l_open_absolute :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	_, ctx := require_active_ctx(L)
	ui.absolute(ctx, gettop(L) >= 1 ? parse_options(L, 1, ctx) : ui.Options{}, lua_loc(L))
	return 0
}

@(private = "file")
l_open_wrap_row :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	_, ctx := require_active_ctx(L)
	ui.wrap_row(ctx, gettop(L) >= 1 ? parse_options(L, 1, ctx) : ui.Options{}, lua_loc(L))
	return 0
}

@(private = "file")
l_open_wrap_column :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	_, ctx := require_active_ctx(L)
	ui.wrap_column(ctx, gettop(L) >= 1 ? parse_options(L, 1, ctx) : ui.Options{}, lua_loc(L))
	return 0
}

@(private = "file")
l_open_inline :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	_, ctx := require_active_ctx(L)
	ui.inline(ctx, gettop(L) >= 1 ? parse_options(L, 1, ctx) : ui.Options{}, lua_loc(L))
	return 0
}

@(private = "file")
parse_input_channels :: proc(L: ^Lua_State, idx: c.int, has_arg: bool) -> ui.Input_Channels {
	if !has_arg { return ui.INPUT_ALL }
	abs := lua_absindex(L, idx)
	out: ui.Input_Channels
	add := proc(out: ^ui.Input_Channels, name: string) {
		rest := name
		for tok in strings.split_iterator(&rest, ",") {
			t := strings.trim_space(tok)
			switch t {
			case "all", "*":     out^ |= {.Pointer, .Keyboard, .Wheel}
			case "pointer":      out^ |= {.Pointer}
			case "keyboard":     out^ |= {.Keyboard}
			case "wheel":        out^ |= {.Wheel}
			}
		}
	}
	if type(L, abs) == LUA_TSTRING {
		add(&out, lua_to_str(L, abs))
	} else if type(L, abs) == LUA_TTABLE {
		n := int(objlen(L, abs))
		for i in 1 ..= n {
			rawgeti(L, abs, c.int(i))
			if type(L, -1) == LUA_TSTRING { add(&out, lua_to_str(L, -1)) }
			lua_pop(L, 1)
		}
	}
	return out
}

@(private = "file")
l_inert_scope :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	_, ctx := require_active_ctx(L)
	on := toboolean(L, 1) != 0
	body_idx: c.int = 0
	channels := ui.INPUT_ALL
	nargs := gettop(L)
	if nargs >= 2 && type(L, 2) == LUA_TFUNCTION {
		body_idx = 2
	} else {
		if nargs >= 2 { channels = parse_input_channels(L, 2, true) }
		if nargs >= 3 && type(L, 3) == LUA_TFUNCTION { body_idx = 3 }
	}
	ui.push_inert(ctx, on, channels)
	if body_idx != 0 {
		pushvalue(L, body_idx)
		st := pcall(L, 0, 0)
		ui.pop_inert(ctx)
		if st != LUA_OK {
			msg := strings.clone(lua_to_str(L, -1), context.temp_allocator)
			lua_pop(L, 1)
			lua_raise(L, msg)
		}
	} else {
		ui.pop_inert(ctx)
	}
	return 0
}

@(private = "file")
l_selection_group_scope :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	_, ctx := require_active_ctx(L)
	group := u32(tonumber(L, 1))
	ui.begin_selection(ctx, group)
	if gettop(L) >= 2 && type(L, 2) == LUA_TFUNCTION {
		pushvalue(L, 2)
		st := pcall(L, 0, 0)
		ui.end_selection(ctx)
		if st != LUA_OK {
			msg := strings.clone(lua_to_str(L, -1), context.temp_allocator)
			lua_pop(L, 1)
			lua_raise(L, msg)
		}
	} else {
		ui.end_selection(ctx)
	}
	return 0
}

@(private = "file")
parse_text_pt :: proc(L: ^Lua_State, idx: c.int, ctx: ^ui.Context) -> ui.Text_Pt {
	pt: ui.Text_Pt
	if type(L, idx) != LUA_TTABLE { return pt }
	abs := lua_absindex(L, idx)
	if getfield(L, abs, "key") == LUA_TSTRING {
		pt.key = lua_key(L, -1, ctx)
	} else if getfield(L, abs, "key") == LUA_TNUMBER {
		pt.key = u64(u32(tonumber(L, -1)))
	}
	lua_pop(L, 1)
	if getfield(L, abs, "byte") == LUA_TNUMBER { pt.byte = i32(tonumber(L, -1)) }
	lua_pop(L, 1)
	return pt
}

@(private = "file")
l_selection_text :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	_, ctx := require_active_ctx(L)
	s, ok := ui.selection_text(ctx)
	lua_push_str(L, s)
	pushboolean(L, ok ? 1 : 0)
	return 2
}

@(private = "file")
l_selection_clear :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	_, ctx := require_active_ctx(L)
	ui.selection_clear(ctx)
	return 0
}

@(private = "file")
l_select_all :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	_, ctx := require_active_ctx(L)
	k := lua_key(L, 1, ctx)
	ui.select_all(ctx, k)
	return 0
}

@(private = "file")
l_area_select :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	_, ctx := require_active_ctx(L)
	area := lua_key(L, 1, ctx)
	anchor := parse_text_pt(L, 2, ctx)
	focus := parse_text_pt(L, 3, ctx)
	ui.area_select(ctx, area, anchor, focus)
	return 0
}

@(private = "file")
l_text_set_selection :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	_, ctx := require_active_ctx(L)
	k := lua_key(L, 1, ctx)
	lo := i32(tonumber(L, 2))
	hi := i32(tonumber(L, 3))
	ui.text_set_selection(ctx, k, lo, hi)
	return 0
}

@(private = "file")
parse_key_u64 :: proc(L: ^Lua_State, idx: c.int, ctx: ^ui.Context) -> u64 {
	switch type(L, idx) {
	case LUA_TSTRING: return ui.key(ctx, lua_to_str(L, idx))
	case LUA_TNUMBER: return u64(u32(tonumber(L, idx)))
	}
	return 0
}

@(private = "file")
l_anim :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	_, ctx := require_active_ctx(L)
	k := parse_key_u64(L, 1, ctx)
	target := f32(tonumber(L, 2))
	half_life := gettop(L) >= 3 && type(L, 3) == LUA_TNUMBER ? f32(tonumber(L, 3)) : f32(1000.0 / 60.0)
	eps := gettop(L) >= 4 && type(L, 4) == LUA_TNUMBER ? f32(tonumber(L, 4)) : f32(0.005)
	pushnumber(L, f64(ui.anim(ctx, k, target, half_life, eps)))
	return 1
}

@(private = "file")
l_anim_from :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	_, ctx := require_active_ctx(L)
	k := parse_key_u64(L, 1, ctx)
	from := f32(tonumber(L, 2))
	target := f32(tonumber(L, 3))
	half_life := gettop(L) >= 4 && type(L, 4) == LUA_TNUMBER ? f32(tonumber(L, 4)) : f32(1000.0 / 60.0)
	eps := gettop(L) >= 5 && type(L, 5) == LUA_TNUMBER ? f32(tonumber(L, 5)) : f32(0.005)
	pushnumber(L, f64(ui.anim_from(ctx, k, from, target, half_life, eps)))
	return 1
}

@(private = "file")
l_wake_next_frame :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	_, ctx := require_active_ctx(L)
	ui.wake_next_frame(ctx)
	return 0
}

@(private = "file")
l_wake :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	_, ctx := require_active_ctx(L)
	ui.wake(ctx, i64(tonumber(L, 1)))
	return 0
}

@(private = "file")
l_wake_after :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	_, ctx := require_active_ctx(L)
	ui.wake(ctx, ctx.now_ms + i64(tonumber(L, 1)))
	return 0
}

@(private = "file")
l_dt_ms :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	_, ctx := require_active_ctx(L)
	pushnumber(L, f64(ui.dt_ms(ctx)))
	return 1
}

@(private = "file")
l_clipboard_set :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	_, ctx := require_active_ctx(L)
	ui.clipboard_set(ctx, lua_to_str(L, 1))
	return 0
}

@(private = "file")
l_clipboard_get :: proc "c" (L: ^Lua_State) -> c.int {
	context = odin_ctx_for_c(L)
	_, ctx := require_active_ctx(L)
	s, ok := ui.clipboard_get(ctx)
	lua_push_str(L, s)
	pushboolean(L, ok ? 1 : 0)
	return 2
}

@(private)
register_ui_bindings :: proc(rt: ^Runtime) {
	L := rt.L
	createtable(L, 0, 28)
	register_fn(L, "column", l_column)
	register_fn(L, "row", l_row)
	register_fn(L, "overlay", l_overlay)
	register_fn(L, "absolute", l_absolute)
	register_fn(L, "wrap_row", l_wrap_row)
	register_fn(L, "wrap_column", l_wrap_column)
	register_fn(L, "inline", l_inline)
	register_fn(L, "open_column", l_open_column)
	register_fn(L, "open_row", l_open_row)
	register_fn(L, "open_overlay", l_open_overlay)
	register_fn(L, "open_absolute", l_open_absolute)
	register_fn(L, "open_wrap_row", l_open_wrap_row)
	register_fn(L, "open_wrap_column", l_open_wrap_column)
	register_fn(L, "open_inline", l_open_inline)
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
	register_fn(L, "inert_scope", l_inert_scope)
	register_fn(L, "selection_group_scope", l_selection_group_scope)
	register_fn(L, "selection_area_scope", l_selection_area_scope)
	register_fn(L, "selection_text", l_selection_text)
	register_fn(L, "selection_clear", l_selection_clear)
	register_fn(L, "select_all", l_select_all)
	register_fn(L, "area_select", l_area_select)
	register_fn(L, "text_set_selection", l_text_set_selection)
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
	register_fn(L, "anim", l_anim)
	register_fn(L, "anim_from", l_anim_from)
	register_fn(L, "wake", l_wake)
	register_fn(L, "wake_after", l_wake_after)
	register_fn(L, "wake_next_frame", l_wake_next_frame)
	register_fn(L, "dt_ms", l_dt_ms)
	register_fn(L, "clipboard_set", l_clipboard_set)
	register_fn(L, "clipboard_get", l_clipboard_get)
	register_fn(L, "key", l_ui_key)
	register_fn(L, "key_from", l_ui_key_from)
	setglobal(L, "ui")
}
