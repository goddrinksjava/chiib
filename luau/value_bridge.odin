package luau

import "core:c"
import "core:mem"
import "core:strings"
import plug "chiib:plugin"

// push_plugin_value converts a `plugin.Value` onto the top of the Luau stack.
push_plugin_value :: proc(L: ^Lua_State, v: plug.Value) {
	switch val in v {
	case bool:
		pushboolean(L, val ? 1 : 0)
	case i64:
		pushnumber(L, f64(val))
	case f64:
		pushnumber(L, val)
	case string:
		lua_push_str(L, val)
	case []u8:
		if len(val) == 0 {
			pushlstring(L, nil, 0)
		} else {
			pushlstring(L, raw_data(val), c.size_t(len(val)))
		}
	case []plug.Value:
		createtable(L, c.int(len(val)), 0)
		for item, i in val {
			push_plugin_value(L, item)
			rawseti(L, -2, c.int(i + 1))
		}
	case map[string]plug.Value:
		createtable(L, 0, c.int(len(val)))
		for k, item in val {
			lua_push_str(L, k)
			push_plugin_value(L, item)
			settable(L, -3)
		}
	case nil:
		pushnil(L)
	}
}

// to_plugin_value converts the Luau value at `idx` into an owned `plugin.Value`
// allocated with `allocator`. Caller frees the result with `plugin.value_destroy`.
to_plugin_value :: proc(L: ^Lua_State, idx: c.int, allocator := context.allocator, depth := 0) -> plug.Value {
	if depth > 32 { return nil }
	abs := lua_absindex(L, idx)
	switch type(L, abs) {
	case LUA_TNIL, LUA_TNONE:
		return nil
	case LUA_TBOOLEAN:
		return toboolean(L, abs) != 0
	case LUA_TNUMBER:
		num := tonumber(L, abs)
		iv := i64(num)
		if f64(iv) == num { return iv }
		return num
	case LUA_TSTRING:
		return strings.clone(lua_to_str(L, abs), allocator)
	case LUA_TTABLE:
		// Detect array (1..n contiguous integer keys) vs map.
		arr_len := int(objlen(L, abs))
		is_array := arr_len > 0
		if is_array {
			// Verify no non-array keys exist.
			key_count := 0
			pushnil(L)
			for next(L, abs) != 0 {
				key_count += 1
				if type(L, -2) != LUA_TNUMBER {
					is_array = false
				} else {
					kn := tonumber(L, -2)
					ki := int(kn)
					if f64(ki) != kn || ki < 1 || ki > arr_len { is_array = false }
				}
				lua_pop(L, 1)
				if !is_array {
					lua_pop(L, 1) // pop key
					break
				}
			}
			if key_count != arr_len { is_array = false }
		}
		if is_array {
			out := make([]plug.Value, arr_len, allocator)
			for i in 1 ..= arr_len {
				rawgeti(L, abs, c.int(i))
				out[i-1] = to_plugin_value(L, -1, allocator, depth + 1)
				lua_pop(L, 1)
			}
			return out
		}
		out := make(map[string]plug.Value, 8, allocator)
		pushnil(L)
		for next(L, abs) != 0 {
			if type(L, -2) == LUA_TSTRING {
				k := strings.clone(lua_to_str(L, -2), allocator)
				out[k] = to_plugin_value(L, -1, allocator, depth + 1)
			}
			lua_pop(L, 1)
		}
		return out
	}
	return nil
}
