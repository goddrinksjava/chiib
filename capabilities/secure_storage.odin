package capabilities

import "core:encoding/json"
import "core:fmt"
import "core:mem"
import "core:os"
import "core:strings"
import "core:sys/posix"
import plug "chiib:plugin"

@(private = "file")
secure_store_path :: proc(h: ^Host, ns: string, allocator := context.allocator) -> string {
	base := ""
	if h != nil && len(h.secure_dir) > 0 {
		base = h.secure_dir
	} else if xdg, ok := os.lookup_env("XDG_DATA_HOME", context.temp_allocator); ok && len(xdg) > 0 {
		base = fmt.tprintf("%s/chiib/secure", xdg)
	} else if home, ok := os.lookup_env("HOME", context.temp_allocator); ok && len(home) > 0 {
		base = fmt.tprintf("%s/.local/share/chiib/secure", home)
	} else {
		base = "/tmp/chiib-secure"
	}
	_ = os.make_directory_all(base)
	safe_ns := "default"
	if len(ns) > 0 {
		safe_ns, _ = strings.replace_all(ns, "/", "_", context.temp_allocator)
	}
	return fmt.aprintf("%s/%s.json", base, safe_ns, allocator = allocator)
}

@(private = "file")
secure_load_map :: proc(path: string, al: mem.Allocator) -> map[string]string {
	m := make(map[string]string, 8, al)
	data, err := os.read_entire_file_from_path(path, context.temp_allocator)
	if err != nil { return m }
	_ = json.unmarshal(data, &m, allocator = al)
	return m
}

@(private = "file")
secure_save_map :: proc(path: string, m: map[string]string) -> bool {
	b, err := json.marshal(m, {}, context.temp_allocator)
	if err != nil { return false }
	if os.write_entire_file(path, b) != nil { return false }
	when ODIN_OS == .Linux || ODIN_OS == .Darwin {
		cp := strings.clone_to_cstring(path, context.temp_allocator)
		_ = posix.chmod(cp, {.IRUSR, .IWUSR})
	}
	return true
}

// secure_get retrieves a secret from `ns`/`key`.
secure_get :: proc(h: ^Host, ns, key: string, allocator := context.allocator) -> (string, bool, plug.Error) {
	if len(key) == 0 { return "", false, plug.Error{kind = .Invalid_Args, message = "key required"} }
	if h != nil && h.hooks.secure_get != nil {
		return h.hooks.secure_get(h.hooks.user, ns, key, allocator)
	}
	path := secure_store_path(h, ns, context.temp_allocator)
	m := secure_load_map(path, context.temp_allocator)
	if v, ok := m[key]; ok {
		return strings.clone(v, allocator), true, {}
	}
	return "", false, {}
}

// secure_set stores a secret at `ns`/`key` with mode-0600 protection (or OS Keystore via hook).
secure_set :: proc(h: ^Host, ns, key, val: string) -> plug.Error {
	if len(key) == 0 { return plug.Error{kind = .Invalid_Args, message = "key required"} }
	if h != nil && h.hooks.secure_set != nil {
		return h.hooks.secure_set(h.hooks.user, ns, key, val)
	}
	path := secure_store_path(h, ns, context.temp_allocator)
	m := secure_load_map(path, context.temp_allocator)
	m[key] = val
	if !secure_save_map(path, m) {
		return plug.Error{kind = .Failed, message = "failed to persist secure storage"}
	}
	return {}
}

// secure_delete removes `ns`/`key` from secure storage.
secure_delete :: proc(h: ^Host, ns, key: string) -> plug.Error {
	if len(key) == 0 { return plug.Error{kind = .Invalid_Args, message = "key required"} }
	if h != nil && h.hooks.secure_delete != nil {
		return h.hooks.secure_delete(h.hooks.user, ns, key)
	}
	path := secure_store_path(h, ns, context.temp_allocator)
	m := secure_load_map(path, context.temp_allocator)
	delete_key(&m, key)
	_ = secure_save_map(path, m)
	return {}
}

@(private)
register_secure_storage :: proc(reg: ^plug.Registry, h: ^Host) {
	plug.register_method(reg, "secure_storage", "get", proc(args: plug.Value, user: rawptr, al: mem.Allocator) -> (plug.Value, plug.Error) {
		ns, _ := arg_str(args, "namespace")
		key, ok := arg_str(args, "key")
		if !ok { return nil, plug.Error{kind = .Invalid_Args, message = "key required"} }
		v, found, err := secure_get(cast(^Host)user, ns, key, al)
		if err.kind != .None { return nil, err }
		if !found { return nil, {} }
		return v, {}
	}, h)
	plug.register_method(reg, "secure_storage", "set", proc(args: plug.Value, user: rawptr, al: mem.Allocator) -> (plug.Value, plug.Error) {
		ns, _ := arg_str(args, "namespace")
		key, ok1 := arg_str(args, "key")
		val, ok2 := arg_str(args, "value")
		if !ok1 || !ok2 { return nil, plug.Error{kind = .Invalid_Args, message = "key and value required"} }
		return true, secure_set(cast(^Host)user, ns, key, val)
	}, h)
	plug.register_method(reg, "secure_storage", "delete", proc(args: plug.Value, user: rawptr, al: mem.Allocator) -> (plug.Value, plug.Error) {
		ns, _ := arg_str(args, "namespace")
		key, ok := arg_str(args, "key")
		if !ok { return nil, plug.Error{kind = .Invalid_Args, message = "key required"} }
		return true, secure_delete(cast(^Host)user, ns, key)
	}, h)
}
