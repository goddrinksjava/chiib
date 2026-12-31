package luau_std

// Luau bindings for `chiib:i18n` (Fluent `.ftl` catalogs, semantic `<tag>`
// spans, and ICU4X full-locale number/date formatting).

import "core:c"
import "core:math"
import "core:strings"
import i18n_pkg "chiib:i18n"
import luau "chiib:luau"

@(private = "file")
read_i18n_args :: proc(L: ^luau.Lua_State, idx: c.int, al := context.temp_allocator) -> []i18n_pkg.Arg {
	if luau.type(L, idx) != luau.LUA_TTABLE { return nil }
	out := make([dynamic]i18n_pkg.Arg, 0, 4, al)
	t_idx := idx < 0 ? luau.gettop(L) + idx + 1 : idx
	luau.pushnil(L)
	for luau.next(L, t_idx) != 0 {
		if luau.type(L, -2) == luau.LUA_TSTRING {
			name := strings.clone(luau.stack_string(L, -2), al)
			switch luau.type(L, -1) {
			case luau.LUA_TSTRING:
				append(&out, i18n_pkg.Arg{name = name, value = strings.clone(luau.stack_string(L, -1), al)})
			case luau.LUA_TNUMBER:
				num := luau.tonumber(L, -1)
				if math.trunc(num) == num && num >= -9007199254740992.0 && num <= 9007199254740992.0 {
					append(&out, i18n_pkg.Arg{name = name, value = i64(num)})
				} else {
					append(&out, i18n_pkg.Arg{name = name, value = num})
				}
			}
		}
		luau.pop(L, 1)
	}
	return out[:]
}

@(private = "file")
l_i18n_t :: proc "c" (L: ^luau.Lua_State) -> c.int {
	context = luau.odin_context(L)
	b := cast(^i18n_pkg.Bundle)luau.touserdata(L, luau.upvalueindex(1))
	if b == nil || luau.type(L, 1) != luau.LUA_TSTRING {
		luau.push_string(L, "")
		return 1
	}
	key := luau.stack_string(L, 1)
	args := read_i18n_args(L, 2, context.temp_allocator)
	luau.push_string(L, i18n_pkg.t(b, key, args, context.temp_allocator))
	return 1
}

@(private = "file")
l_i18n_t_spans :: proc "c" (L: ^luau.Lua_State) -> c.int {
	context = luau.odin_context(L)
	b := cast(^i18n_pkg.Bundle)luau.touserdata(L, luau.upvalueindex(1))
	if b == nil || luau.type(L, 1) != luau.LUA_TSTRING {
		luau.createtable(L, 0, 0)
		return 1
	}
	key := luau.stack_string(L, 1)
	args := read_i18n_args(L, 2, context.temp_allocator)
	spans := i18n_pkg.t_spans(b, key, args, context.temp_allocator)
	luau.createtable(L, c.int(len(spans)), 0)
	for s, i in spans {
		luau.createtable(L, 0, 2)
		luau.push_string(L, s.text); luau.setfield(L, -2, "text")
		luau.push_string(L, s.tag);  luau.setfield(L, -2, "tag")
		luau.rawseti(L, -2, c.int(i + 1))
	}
	return 1
}

@(private = "file")
l_i18n_locale :: proc "c" (L: ^luau.Lua_State) -> c.int {
	context = luau.odin_context(L)
	b := cast(^i18n_pkg.Bundle)luau.touserdata(L, luau.upvalueindex(1))
	luau.push_string(L, i18n_pkg.bundle_locale(b))
	return 1
}

@(private = "file")
l_i18n_set_locale :: proc "c" (L: ^luau.Lua_State) -> c.int {
	context = luau.odin_context(L)
	b := cast(^i18n_pkg.Bundle)luau.touserdata(L, luau.upvalueindex(1))
	if b != nil && luau.type(L, 1) == luau.LUA_TSTRING {
		i18n_pkg.bundle_set_locale(b, luau.stack_string(L, 1))
	}
	return 0
}

@(private = "file")
l_i18n_is_rtl :: proc "c" (L: ^luau.Lua_State) -> c.int {
	context = luau.odin_context(L)
	b := cast(^i18n_pkg.Bundle)luau.touserdata(L, luau.upvalueindex(1))
	luau.pushboolean(L, i18n_pkg.bundle_is_rtl(b) ? 1 : 0)
	return 1
}

@(private = "file")
l_i18n_format_int :: proc "c" (L: ^luau.Lua_State) -> c.int {
	context = luau.odin_context(L)
	b := cast(^i18n_pkg.Bundle)luau.touserdata(L, luau.upvalueindex(1))
	v := i64(luau.tonumber(L, 1))
	luau.push_string(L, i18n_pkg.format_int(i18n_pkg.bundle_locale(b), v, context.temp_allocator))
	return 1
}

@(private = "file")
l_i18n_format_decimal :: proc "c" (L: ^luau.Lua_State) -> c.int {
	context = luau.odin_context(L)
	b := cast(^i18n_pkg.Bundle)luau.touserdata(L, luau.upvalueindex(1))
	v := luau.tonumber(L, 1)
	frac: i32 = -1
	if luau.gettop(L) >= 2 && luau.type(L, 2) == luau.LUA_TNUMBER {
		frac = i32(luau.tointeger(L, 2))
	}
	luau.push_string(L, i18n_pkg.format_decimal(i18n_pkg.bundle_locale(b), v, frac, context.temp_allocator))
	return 1
}

@(private = "file")
l_i18n_format_unix :: proc "c" (L: ^luau.Lua_State) -> c.int {
	context = luau.odin_context(L)
	b := cast(^i18n_pkg.Bundle)luau.touserdata(L, luau.upvalueindex(1))
	secs := i64(luau.tonumber(L, 1))
	style := i18n_pkg.Date_Style.Date_Medium
	if luau.gettop(L) >= 2 && luau.type(L, 2) == luau.LUA_TSTRING {
		switch luau.stack_string(L, 2) {
		case "date_short":      style = .Date_Short
		case "date_medium":     style = .Date_Medium
		case "date_long":       style = .Date_Long
		case "time_short":      style = .Time_Short
		case "datetime_medium": style = .DateTime_Medium
		}
	}
	luau.push_string(L, i18n_pkg.format_unix(i18n_pkg.bundle_locale(b), secs, style, context.temp_allocator))
	return 1
}

@(private = "package")
install_i18n :: proc(rt: ^luau.Runtime, user: rawptr) {
	L := rt.L
	luau.createtable(L, 0, 8)
	luau.pushlightuserdata(L, user); luau.pushcclosure(L, l_i18n_t, "t", 1);                           luau.setfield(L, -2, "t")
	luau.pushlightuserdata(L, user); luau.pushcclosure(L, l_i18n_t_spans, "t_spans", 1);               luau.setfield(L, -2, "t_spans")
	luau.pushlightuserdata(L, user); luau.pushcclosure(L, l_i18n_locale, "locale", 1);                 luau.setfield(L, -2, "locale")
	luau.pushlightuserdata(L, user); luau.pushcclosure(L, l_i18n_set_locale, "set_locale", 1);         luau.setfield(L, -2, "set_locale")
	luau.pushlightuserdata(L, user); luau.pushcclosure(L, l_i18n_is_rtl, "is_rtl", 1);                 luau.setfield(L, -2, "is_rtl")
	luau.pushlightuserdata(L, user); luau.pushcclosure(L, l_i18n_format_int, "format_int", 1);         luau.setfield(L, -2, "format_int")
	luau.pushlightuserdata(L, user); luau.pushcclosure(L, l_i18n_format_decimal, "format_decimal", 1); luau.setfield(L, -2, "format_decimal")
	luau.pushlightuserdata(L, user); luau.pushcclosure(L, l_i18n_format_unix, "format_unix", 1);       luau.setfield(L, -2, "format_unix")
	luau.setglobal(L, "i18n")
}

// i18n returns a Module_Installer that mounts the `i18n` global table backed
// by `bundle`.
i18n :: proc(bundle: ^i18n_pkg.Bundle) -> luau.Module_Installer {
	return luau.Module_Installer{
		install = install_i18n,
		user    = bundle,
	}
}
