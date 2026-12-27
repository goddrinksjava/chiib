package storage

import "core:fmt"
import "core:mem"
import "core:strings"
import plug "chiib:plugin"

@(private = "file")
to_plugin_err :: proc(e: Error) -> plug.Error {
	if e == .None { return {} }
	switch e {
	case .None:              return {}
	case .Invalid_Namespace: return {kind = .Invalid_Args, message = "invalid storage namespace"}
	case .Invalid_Path:      return {kind = .Invalid_Args, message = "invalid or unsafe storage path"}
	case .Quota_Exceeded:    return {kind = .Failed, message = "storage quota exceeded"}
	case .Not_Found:         return {kind = .Failed, message = "storage file not found"}
	case .IO_Error:          return {kind = .Failed, message = "storage IO error"}
	case .Serialize_Error:   return {kind = .Failed, message = "storage serialization error"}
	}
	return {kind = .Failed, message = "storage error"}
}

// register_plugin_methods registers the `"storage"` channel on `reg` backed by
// `store`, exposing `kv_get`, `kv_set`, `kv_delete`, `kv_keys`, `file_read`,
// `file_write`, `file_delete`, `file_list`, and `usage` to Luau, JS, and any
// other `chiib:plugin` consumer under `Policy` enforcement.
register_plugin_methods :: proc(reg: ^plug.Registry, store: ^Store, channel := "storage") {
	plug.register_method(reg, channel, "kv_get", proc(args: plug.Value, u: rawptr, al: mem.Allocator) -> (plug.Value, plug.Error) {
		k, ok := plug.value_as_string(args)
		if !ok { return nil, {kind = .Invalid_Args, message = "kv_get expects string key"} }
		v, found := kv_get((^Store)(u), k, al)
		if !found { return nil, {} }
		return v, {}
	}, store)

	plug.register_method(reg, channel, "kv_set", proc(args: plug.Value, u: rawptr, al: mem.Allocator) -> (plug.Value, plug.Error) {
		kv_k, ok_k := plug.value_map_get(args, "key")
		k, is_str := plug.value_as_string(kv_k)
		if !ok_k || !is_str { return nil, {kind = .Invalid_Args, message = "kv_set expects {key, value}"} }
		val, _ := plug.value_map_get(args, "value")
		if err := kv_set((^Store)(u), k, val); err != .None { return nil, to_plugin_err(err) }
		return true, {}
	}, store)

	plug.register_method(reg, channel, "kv_delete", proc(args: plug.Value, u: rawptr, al: mem.Allocator) -> (plug.Value, plug.Error) {
		k, ok := plug.value_as_string(args)
		if !ok { return nil, {kind = .Invalid_Args, message = "kv_delete expects string key"} }
		if err := kv_delete((^Store)(u), k); err != .None { return nil, to_plugin_err(err) }
		return true, {}
	}, store)

	plug.register_method(reg, channel, "kv_keys", proc(args: plug.Value, u: rawptr, al: mem.Allocator) -> (plug.Value, plug.Error) {
		ks := kv_keys((^Store)(u), context.temp_allocator)
		out := make([]plug.Value, len(ks), al)
		for k, i in ks { out[i] = strings.clone(k, al) }
		return out, {}
	}, store)

	plug.register_method(reg, channel, "file_write", proc(args: plug.Value, u: rawptr, al: mem.Allocator) -> (plug.Value, plug.Error) {
		pv, ok_p := plug.value_map_get(args, "path")
		path, is_p := plug.value_as_string(pv)
		dv, ok_d := plug.value_map_get(args, "data")
		data, is_d := plug.value_as_string(dv)
		if !ok_p || !is_p || !ok_d || !is_d {
			return nil, {kind = .Invalid_Args, message = "file_write expects {path, data}"}
		}
		if err := file_write((^Store)(u), path, transmute([]u8)data); err != .None {
			return nil, to_plugin_err(err)
		}
		return true, {}
	}, store)

	plug.register_method(reg, channel, "file_read", proc(args: plug.Value, u: rawptr, al: mem.Allocator) -> (plug.Value, plug.Error) {
		path, ok := plug.value_as_string(args)
		if !ok { return nil, {kind = .Invalid_Args, message = "file_read expects string path"} }
		bytes, err := file_read((^Store)(u), path, al)
		if err != .None { return nil, to_plugin_err(err) }
		return string(bytes), {}
	}, store)

	plug.register_method(reg, channel, "file_delete", proc(args: plug.Value, u: rawptr, al: mem.Allocator) -> (plug.Value, plug.Error) {
		path, ok := plug.value_as_string(args)
		if !ok { return nil, {kind = .Invalid_Args, message = "file_delete expects string path"} }
		if err := file_delete((^Store)(u), path); err != .None { return nil, to_plugin_err(err) }
		return true, {}
	}, store)

	plug.register_method(reg, channel, "file_list", proc(args: plug.Value, u: rawptr, al: mem.Allocator) -> (plug.Value, plug.Error) {
		files := file_list((^Store)(u), context.temp_allocator)
		out := make([]plug.Value, len(files), al)
		for f, i in files { out[i] = strings.clone(f, al) }
		return out, {}
	}, store)

	plug.register_method(reg, channel, "usage", proc(args: plug.Value, u: rawptr, al: mem.Allocator) -> (plug.Value, plug.Error) {
		used, quota := store_usage((^Store)(u))
		m := make(map[string]plug.Value, 2, al)
		m[strings.clone("used", al)] = i64(used)
		m[strings.clone("quota", al)] = i64(quota)
		return m, {}
	}, store)
	_ = fmt.tprintf
}
