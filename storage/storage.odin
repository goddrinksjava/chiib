package storage

import "core:encoding/json"
import "core:fmt"
import "core:mem"
import "core:os"
import "core:path/filepath"
import "core:strings"
import "core:sync"
import plug "chiib:plugin"

// Error classifies storage operation failures.
Error :: enum u8 {
	None,
	Invalid_Namespace,
	Invalid_Path,
	Quota_Exceeded,
	Not_Found,
	IO_Error,
	Serialize_Error,
}

// Config configures a sandboxed `Store`.
Config :: struct {
	root_dir:    string, // base directory (e.g. app data dir or temp dir)
	namespace:   string, // isolated namespace (alphanumeric, '_', '-' only)
	quota_bytes: u64,    // 0 = unlimited; > 0 enforces strict total byte cap
}

// Store owns one isolated namespace's KV table, file sandbox, and byte quota.
// Safe for concurrent calls across threads.
Store :: struct {
	mu:            sync.Mutex,
	allocator:     mem.Allocator,
	root_dir:      string,
	namespace:     string,
	ns_dir:        string,
	files_dir:     string,
	kv_path:       string,
	quota_bytes:   u64,
	used_bytes:    u64,
	kv_file_sz:    u64,
	tmp_seq:       u64,
	kv:            map[string]plug.Value,
	// Lazily-opened per-policy namespaces under the same root_dir.
	scope_mu:      sync.Mutex,
	scoped_stores: map[string]^Store,
}

// validate_namespace checks that `ns` is a safe single directory component.
validate_namespace :: proc(ns: string) -> bool {
	if len(ns) == 0 || len(ns) > 64 { return false }
	for i in 0 ..< len(ns) {
		c := ns[i]
		ok := (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') ||
		      (c >= '0' && c <= '9') || c == '_' || c == '-'
		if !ok { return false }
	}
	return true
}

// validate_rel_path rejects absolute paths, backslashes, NUL bytes, `..`/`.`
// traversal segments, empty segments, and reserved internal filenames.
validate_rel_path :: proc(rel: string) -> bool {
	if len(rel) == 0 || len(rel) > 512 { return false }
	if rel[0] == '/' || rel[0] == '\\' { return false }
	for i in 0 ..< len(rel) {
		c := rel[i]
		if c == 0 || c == '\\' { return false }
	}
	rest := rel
	for seg in strings.split_iterator(&rest, "/") {
		if len(seg) == 0 || seg == "." || seg == ".." { return false }
		if strings.has_prefix(seg, ".tmp.") { return false }
	}
	if rel == "_kv.json" { return false }
	return true
}

@(private = "file")
dir_bytes_recursive :: proc(dir: string) -> u64 {
	total: u64 = 0
	f, err := os.open(dir)
	if err != nil { return 0 }
	defer os.close(f)
	entries, rerr := os.read_dir(f, -1, context.temp_allocator)
	if rerr != nil { return 0 }
	for e in entries {
		if e.type == .Directory {
			total += dir_bytes_recursive(e.fullpath)
		} else if e.type == .Regular && e.size > 0 {
			total += u64(e.size)
		}
	}
	return total
}

@(private = "file")
atomic_write :: proc(s: ^Store, target: string, data: []u8) -> Error {
	parent := filepath.dir(target)
	if len(parent) > 0 && parent != "." {
		if mk_err := os.make_directory_all(parent); mk_err != nil && mk_err != .Exist {
			return .IO_Error
		}
	}
	s.tmp_seq += 1
	tmp := fmt.tprintf("%s.tmp.%d", target, s.tmp_seq)
	if werr := os.write_entire_file(tmp, data); werr != nil {
		_ = os.remove(tmp)
		return .IO_Error
	}
	if rerr := os.rename(tmp, target); rerr != nil {
		_ = os.remove(tmp)
		return .IO_Error
	}
	return .None
}

// store_open initializes or reopens a sandboxed namespace store at
// `<cfg.root_dir>/<cfg.namespace>/`, loading any persisted KV data and
// calculating current disk usage against `cfg.quota_bytes`.
store_open :: proc(s: ^Store, cfg: Config, allocator := context.allocator) -> Error {
	s^ = {}
	if len(cfg.root_dir) == 0 || !validate_namespace(cfg.namespace) {
		return .Invalid_Namespace
	}
	s.allocator = allocator
	s.root_dir = strings.clone(cfg.root_dir, allocator)
	s.namespace = strings.clone(cfg.namespace, allocator)
	s.quota_bytes = cfg.quota_bytes
	s.scoped_stores = make(map[string]^Store, 2, allocator)
	s.ns_dir, _ = filepath.join({cfg.root_dir, cfg.namespace}, allocator)
	s.files_dir, _ = filepath.join({s.ns_dir, "files"}, allocator)
	s.kv_path, _ = filepath.join({s.ns_dir, "_kv.json"}, allocator)
	s.kv = make(map[string]plug.Value, 16, allocator)

	if err := os.make_directory_all(s.files_dir); err != nil && err != .Exist {
		store_close(s)
		return .IO_Error
	}

	// Load existing KV file if present.
	if raw, rerr := os.read_entire_file_from_path(s.kv_path, context.temp_allocator); rerr == nil {
		s.kv_file_sz = u64(len(raw))
		if v, ok := plug.value_from_json(raw, allocator); ok {
			if m, is_map := v.(map[string]plug.Value); is_map {
				delete(s.kv)
				s.kv = m
			} else {
				plug.value_destroy(v, allocator)
			}
		}
	}
	s.used_bytes = s.kv_file_sz + dir_bytes_recursive(s.files_dir)
	return .None
}

// store_close frees all in-memory KV entries, scoped stores, and path strings.
store_close :: proc(s: ^Store) {
	if s == nil { return }
	al := s.allocator.procedure != nil ? s.allocator : context.allocator
	sync.mutex_lock(&s.scope_mu)
	scoped := s.scoped_stores
	s.scoped_stores = nil
	sync.mutex_unlock(&s.scope_mu)
	for k, sc in scoped {
		if sc != nil {
			store_close(sc)
			free(sc, al)
		}
		delete(k, al)
	}
	delete(scoped)
	sync.mutex_lock(&s.mu)
	for k, v in s.kv {
		delete(k, al)
		plug.value_destroy(v, al)
	}
	delete(s.kv)
	delete(s.root_dir, al)
	delete(s.namespace, al)
	delete(s.ns_dir, al)
	delete(s.files_dir, al)
	delete(s.kv_path, al)
	sync.mutex_unlock(&s.mu)
	s^ = {}
}

// store_usage returns `(used_bytes, quota_bytes)` for `s`.
store_usage :: proc(s: ^Store) -> (used: u64, quota: u64) {
	if s == nil { return 0, 0 }
	sync.mutex_lock(&s.mu)
	defer sync.mutex_unlock(&s.mu)
	return s.used_bytes, s.quota_bytes
}

@(private = "file")
persist_kv_locked :: proc(s: ^Store) -> Error {
	js, ok := plug.value_to_json(s.kv, context.temp_allocator)
	if !ok { return .Serialize_Error }
	new_sz := u64(len(js))
	next_total := (s.used_bytes >= s.kv_file_sz ? s.used_bytes - s.kv_file_sz : 0) + new_sz
	if s.quota_bytes > 0 && next_total > s.quota_bytes {
		return .Quota_Exceeded
	}
	if err := atomic_write(s, s.kv_path, transmute([]u8)js); err != .None {
		return err
	}
	s.used_bytes = next_total
	s.kv_file_sz = new_sz
	return .None
}

// kv_set stores a deep copy of `val` under `key` and atomically persists the
// KV file, rolling back in-memory state if `quota_bytes` would be exceeded.
kv_set :: proc(s: ^Store, key: string, val: plug.Value) -> Error {
	if s == nil || len(key) == 0 { return .Invalid_Path }
	sync.mutex_lock(&s.mu)
	defer sync.mutex_unlock(&s.mu)

	had_old := false
	old_val: plug.Value
	if existing, ok := s.kv[key]; ok {
		had_old = true
		old_val = existing
		s.kv[key] = plug.value_clone(val, s.allocator)
	} else {
		s.kv[strings.clone(key, s.allocator)] = plug.value_clone(val, s.allocator)
	}

	err := persist_kv_locked(s)
	if err != .None {
		// Roll back in-memory change on quota/IO failure.
		if cur, ok := s.kv[key]; ok { plug.value_destroy(cur, s.allocator) }
		if had_old {
			s.kv[key] = old_val
		} else {
			if key in s.kv {
				k, _ := delete_key(&s.kv, key)
				delete(k, s.allocator)
			}
		}
		return err
	}
	if had_old { plug.value_destroy(old_val, s.allocator) }
	return .None
}

// kv_get returns a deep-cloned `plug.Value` for `key` allocated with
// `allocator`, or `(nil, false)` if absent.
kv_get :: proc(s: ^Store, key: string, allocator := context.allocator) -> (plug.Value, bool) {
	if s == nil { return nil, false }
	sync.mutex_lock(&s.mu)
	defer sync.mutex_unlock(&s.mu)
	v, ok := s.kv[key]
	if !ok { return nil, false }
	return plug.value_clone(v, allocator), true
}

// kv_delete removes `key` from the KV store and persists the update.
kv_delete :: proc(s: ^Store, key: string) -> Error {
	if s == nil { return .Invalid_Path }
	sync.mutex_lock(&s.mu)
	defer sync.mutex_unlock(&s.mu)
	if key not_in s.kv { return .None }
	k, v := delete_key(&s.kv, key)
	delete(k, s.allocator)
	plug.value_destroy(v, s.allocator)
	return persist_kv_locked(s)
}

// kv_keys returns all keys currently in the KV store, owned by `allocator`.
kv_keys :: proc(s: ^Store, allocator := context.allocator) -> []string {
	if s == nil { return nil }
	sync.mutex_lock(&s.mu)
	defer sync.mutex_unlock(&s.mu)
	out := make([]string, len(s.kv), allocator)
	i := 0
	for k in s.kv {
		out[i] = strings.clone(k, allocator)
		i += 1
	}
	return out
}

// file_write atomically writes `data` to `<files_dir>/<rel_path>` after
// validating `rel_path` and enforcing `quota_bytes`.
file_write :: proc(s: ^Store, rel_path: string, data: []u8) -> Error {
	if s == nil || !validate_rel_path(rel_path) { return .Invalid_Path }
	sync.mutex_lock(&s.mu)
	defer sync.mutex_unlock(&s.mu)

	full, _ := filepath.join({s.files_dir, rel_path}, context.temp_allocator)
	old_sz: u64 = 0
	if fi, serr := os.stat(full, context.temp_allocator); serr == nil && fi.size > 0 {
		old_sz = u64(fi.size)
	}
	new_sz := u64(len(data))
	next_total := (s.used_bytes >= old_sz ? s.used_bytes - old_sz : 0) + new_sz
	if s.quota_bytes > 0 && next_total > s.quota_bytes {
		return .Quota_Exceeded
	}
	if err := atomic_write(s, full, data); err != .None {
		return err
	}
	s.used_bytes = next_total
	return .None
}

// file_read reads `<files_dir>/<rel_path>` into bytes owned by `allocator`.
file_read :: proc(s: ^Store, rel_path: string, allocator := context.allocator) -> ([]u8, Error) {
	if s == nil || !validate_rel_path(rel_path) { return nil, .Invalid_Path }
	sync.mutex_lock(&s.mu)
	defer sync.mutex_unlock(&s.mu)

	full, _ := filepath.join({s.files_dir, rel_path}, context.temp_allocator)
	data, err := os.read_entire_file_from_path(full, allocator)
	if err != nil {
		if err == .Not_Exist { return nil, .Not_Found }
		return nil, .IO_Error
	}
	return data, .None
}

// file_delete removes `<files_dir>/<rel_path>` and reclaims its quota bytes.
file_delete :: proc(s: ^Store, rel_path: string) -> Error {
	if s == nil || !validate_rel_path(rel_path) { return .Invalid_Path }
	sync.mutex_lock(&s.mu)
	defer sync.mutex_unlock(&s.mu)

	full, _ := filepath.join({s.files_dir, rel_path}, context.temp_allocator)
	old_sz: u64 = 0
	if fi, serr := os.stat(full, context.temp_allocator); serr == nil && fi.size > 0 {
		old_sz = u64(fi.size)
	} else {
		return .Not_Found
	}
	if rerr := os.remove(full); rerr != nil { return .IO_Error }
	s.used_bytes = s.used_bytes >= old_sz ? s.used_bytes - old_sz : 0
	return .None
}

@(private = "file")
list_files_rec :: proc(base_dir, cur_dir: string, out: ^[dynamic]string, allocator: mem.Allocator) {
	f, err := os.open(cur_dir)
	if err != nil { return }
	defer os.close(f)
	entries, rerr := os.read_dir(f, -1, context.temp_allocator)
	if rerr != nil { return }
	for e in entries {
		if e.type == .Directory {
			list_files_rec(base_dir, e.fullpath, out, allocator)
		} else if e.type == .Regular {
			if strings.has_prefix(e.fullpath, base_dir) {
				rel := e.fullpath[len(base_dir):]
				trimmed := strings.trim_left(rel, "/\\")
				append(out, strings.clone(trimmed, allocator))
			}
		}
	}
}

// file_list returns relative paths of all files stored in `s`, owned by `allocator`.
file_list :: proc(s: ^Store, allocator := context.allocator) -> []string {
	if s == nil { return nil }
	sync.mutex_lock(&s.mu)
	defer sync.mutex_unlock(&s.mu)
	out := make([dynamic]string, 0, 8, allocator)
	list_files_rec(s.files_dir, s.files_dir, &out, allocator)
	return out[:]
}
