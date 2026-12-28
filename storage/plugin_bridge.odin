package storage

import "core:fmt"
import "core:mem"
import "core:strings"
import "core:sync"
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

// resolve_store returns the Store scoped to `policy.storage_namespace` (or the
// base store for trusted/empty/matching policy). Scoped stores share the base
// root_dir and are cached until the base store closes.
@(private = "file")
resolve_store :: proc(base: ^Store, policy: ^plug.Policy) -> (^Store, plug.Error) {
	if base == nil { return nil, {kind = .Failed, message = "no storage store attached"} }
	ns := policy != nil ? policy.storage_namespace : ""
	if len(ns) == 0 || ns == base.namespace { return base, {} }
	if !validate_namespace(ns) {
		return nil, {kind = .Policy_Denied, message = "invalid storage namespace"}
	}
	sync.mutex_lock(&base.scope_mu)
	if sc, ok := base.scoped_stores[ns]; ok {
		sync.mutex_unlock(&base.scope_mu)
		return sc, {}
	}
	al := base.allocator.procedure != nil ? base.allocator : context.allocator
	scoped := new(Store, al)
	quota := base.quota_bytes
	if policy != nil && policy.storage_quota_bytes > 0 { quota = policy.storage_quota_bytes }
	if err := store_open(scoped, {root_dir = base.root_dir, namespace = ns, quota_bytes = quota}, al); err != .None {
		free(scoped, al)
		sync.mutex_unlock(&base.scope_mu)
		return nil, to_plugin_err(err)
	}
	if base.scoped_stores == nil {
		base.scoped_stores = make(map[string]^Store, 2, al)
	}
	base.scoped_stores[strings.clone(ns, al)] = scoped
	sync.mutex_unlock(&base.scope_mu)
	return scoped, {}
}

// register_plugin_methods registers the `"storage"` channel on `reg` backed by
// `store`, exposing `kv_get`, `kv_set`, `kv_delete`, `kv_keys`, `file_read`,
// `file_write`, `file_delete`, `file_list`, and `usage` to Luau, JS, and any
// other `chiib:plugin` consumer under `Policy` enforcement. A non-empty
// `Policy.storage_namespace` routes operations to an isolated Store under the
// same root with `Policy.storage_quota_bytes` when set.
register_plugin_methods :: proc(reg: ^plug.Registry, store: ^Store, channel := "storage") {
	plug.register_method_policy(reg, channel, "kv_get", proc(policy: ^plug.Policy, args: plug.Value, u: rawptr, al: mem.Allocator) -> (plug.Value, plug.Error) {
		s, perr := resolve_store((^Store)(u), policy)
		if perr.kind != .None { return nil, perr }
		k, ok := plug.value_as_string(args)
		if !ok { return nil, {kind = .Invalid_Args, message = "kv_get expects string key"} }
		v, found := kv_get(s, k, al)
		if !found { return nil, {} }
		return v, {}
	}, store)

	plug.register_method_policy(reg, channel, "kv_set", proc(policy: ^plug.Policy, args: plug.Value, u: rawptr, al: mem.Allocator) -> (plug.Value, plug.Error) {
		s, perr := resolve_store((^Store)(u), policy)
		if perr.kind != .None { return nil, perr }
		kv_k, ok_k := plug.value_map_get(args, "key")
		k, is_str := plug.value_as_string(kv_k)
		if !ok_k || !is_str { return nil, {kind = .Invalid_Args, message = "kv_set expects {key, value}"} }
		val, _ := plug.value_map_get(args, "value")
		if err := kv_set(s, k, val); err != .None { return nil, to_plugin_err(err) }
		return true, {}
	}, store)

	plug.register_method_policy(reg, channel, "kv_delete", proc(policy: ^plug.Policy, args: plug.Value, u: rawptr, al: mem.Allocator) -> (plug.Value, plug.Error) {
		s, perr := resolve_store((^Store)(u), policy)
		if perr.kind != .None { return nil, perr }
		k, ok := plug.value_as_string(args)
		if !ok { return nil, {kind = .Invalid_Args, message = "kv_delete expects string key"} }
		if err := kv_delete(s, k); err != .None { return nil, to_plugin_err(err) }
		return true, {}
	}, store)

	plug.register_method_policy(reg, channel, "kv_keys", proc(policy: ^plug.Policy, args: plug.Value, u: rawptr, al: mem.Allocator) -> (plug.Value, plug.Error) {
		s, perr := resolve_store((^Store)(u), policy)
		if perr.kind != .None { return nil, perr }
		ks := kv_keys(s, context.temp_allocator)
		out := make([]plug.Value, len(ks), al)
		for k, i in ks { out[i] = strings.clone(k, al) }
		return out, {}
	}, store)

	plug.register_method_policy(reg, channel, "file_write", proc(policy: ^plug.Policy, args: plug.Value, u: rawptr, al: mem.Allocator) -> (plug.Value, plug.Error) {
		s, perr := resolve_store((^Store)(u), policy)
		if perr.kind != .None { return nil, perr }
		pv, ok_p := plug.value_map_get(args, "path")
		path, is_p := plug.value_as_string(pv)
		dv, ok_d := plug.value_map_get(args, "data")
		data, is_d := plug.value_as_string(dv)
		if !ok_p || !is_p || !ok_d || !is_d {
			return nil, {kind = .Invalid_Args, message = "file_write expects {path, data}"}
		}
		if err := file_write(s, path, transmute([]u8)data); err != .None {
			return nil, to_plugin_err(err)
		}
		return true, {}
	}, store)

	plug.register_method_policy(reg, channel, "file_read", proc(policy: ^plug.Policy, args: plug.Value, u: rawptr, al: mem.Allocator) -> (plug.Value, plug.Error) {
		s, perr := resolve_store((^Store)(u), policy)
		if perr.kind != .None { return nil, perr }
		path, ok := plug.value_as_string(args)
		if !ok { return nil, {kind = .Invalid_Args, message = "file_read expects string path"} }
		bytes, err := file_read(s, path, al)
		if err != .None { return nil, to_plugin_err(err) }
		return string(bytes), {}
	}, store)

	plug.register_method_policy(reg, channel, "file_delete", proc(policy: ^plug.Policy, args: plug.Value, u: rawptr, al: mem.Allocator) -> (plug.Value, plug.Error) {
		s, perr := resolve_store((^Store)(u), policy)
		if perr.kind != .None { return nil, perr }
		path, ok := plug.value_as_string(args)
		if !ok { return nil, {kind = .Invalid_Args, message = "file_delete expects string path"} }
		if err := file_delete(s, path); err != .None { return nil, to_plugin_err(err) }
		return true, {}
	}, store)

	plug.register_method_policy(reg, channel, "file_list", proc(policy: ^plug.Policy, args: plug.Value, u: rawptr, al: mem.Allocator) -> (plug.Value, plug.Error) {
		s, perr := resolve_store((^Store)(u), policy)
		if perr.kind != .None { return nil, perr }
		files := file_list(s, context.temp_allocator)
		out := make([]plug.Value, len(files), al)
		for f, i in files { out[i] = strings.clone(f, al) }
		return out, {}
	}, store)

	plug.register_method_policy(reg, channel, "usage", proc(policy: ^plug.Policy, args: plug.Value, u: rawptr, al: mem.Allocator) -> (plug.Value, plug.Error) {
		s, perr := resolve_store((^Store)(u), policy)
		if perr.kind != .None { return nil, perr }
		used, quota := store_usage(s)
		m := make(map[string]plug.Value, 2, al)
		m[strings.clone("used", al)] = i64(used)
		m[strings.clone("quota", al)] = i64(quota)
		return m, {}
	}, store)
	_ = fmt.tprintf
}
