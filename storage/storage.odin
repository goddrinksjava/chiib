package storage

import "core:fmt"
import "core:mem"
import "core:os"
import "core:path/filepath"
import "core:strings"
import "core:sync"
import plug "chiib:plugin"

// Access classifies directory-level filesystem permissions.
Access :: plug.Storage_Access

// Path_Rule grants or denies access to a relative directory subtree (`""` or
// `"/"` matches the store root). When multiple rules match a path, the deepest
// matching directory wins.
Path_Rule :: plug.Storage_Rule

// Error classifies storage operation failures.
Error :: enum u8 {
	None,
	Invalid_Namespace,
	Invalid_Path,
	Access_Denied,
	Quota_Exceeded,
	Not_Found,
	IO_Error,
}

// Config configures a sandboxed `Store`.
Config :: struct {
	root_dir:    string,      // base directory (e.g. from platform.app_dirs)
	namespace:   string,      // isolated namespace (alphanumeric, '_', '-' only)
	quota_bytes: u64,         // 0 = unlimited; > 0 enforces strict total byte cap
	rules:       []Path_Rule, // optional store-wide directory ACLs (empty = full RW)
}

// Store owns one isolated namespace's file sandbox, directory ACLs, and byte
// quota. Safe for concurrent calls across threads.
Store :: struct {
	mu:            sync.Mutex,
	allocator:     mem.Allocator,
	root_dir:      string,
	namespace:     string,
	ns_dir:        string,
	files_dir:     string,
	quota_bytes:   u64,
	used_bytes:    u64,
	tmp_seq:       u64,
	rules:         []Path_Rule,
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
// traversal segments, empty segments, and internal temp filenames.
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
	return true
}

// normalize_rule_dir validates a directory path used in a `Path_Rule` and trims
// optional leading/trailing slashes. `""` or `"/"` normalizes to `""` (root).
normalize_rule_dir :: proc(dir: string) -> (normalized: string, ok: bool) {
	trimmed := strings.trim(dir, "/")
	if len(trimmed) == 0 {
		for i in 0 ..< len(dir) {
			if dir[i] != '/' { return "", false }
		}
		return "", true
	}
	if !validate_rel_path(trimmed) { return "", false }
	return trimmed, true
}

@(private = "file")
path_depth :: proc(norm_dir: string) -> int {
	if len(norm_dir) == 0 { return 0 }
	depth := 1
	for i in 0 ..< len(norm_dir) {
		if norm_dir[i] == '/' { depth += 1 }
	}
	return depth
}

@(private = "file")
rule_matches_path :: proc(norm_dir: string, rel_path: string) -> bool {
	if len(norm_dir) == 0 { return true }
	if !strings.has_prefix(rel_path, norm_dir) { return false }
	if len(rel_path) == len(norm_dir) { return true }
	return rel_path[len(norm_dir)] == '/'
}

// check_access evaluates nested directory ACL `rules` for `rel_path`.
// Empty `rules` defaults to `.Read_Write`. Non-empty `rules` is fail-closed
// (`.Deny` when no rule matches); when multiple rules match on segment
// boundaries, the deepest directory wins (later rule breaks exact ties).
check_access :: proc(rules: []Path_Rule, rel_path: string) -> Access {
	if len(rules) == 0 { return .Read_Write }
	best_depth := -1
	best_access := Access.Deny
	for rule in rules {
		norm, ok := normalize_rule_dir(rule.dir)
		if !ok { continue }
		if !rule_matches_path(norm, rel_path) { continue }
		d := path_depth(norm)
		if d >= best_depth {
			best_depth = d
			best_access = rule.access
		}
	}
	return best_access
}

@(private = "file")
effective_access :: proc(s: ^Store, rel_path: string, extra_rules: []Path_Rule) -> Access {
	base := check_access(s.rules, rel_path)
	if base == .Deny { return .Deny }
	if len(extra_rules) == 0 { return base }
	extra := check_access(extra_rules, rel_path)
	return Access(min(u8(base), u8(extra)))
}

@(private = "file")
has_symlink_component :: proc(base_dir: string, rel_path: string) -> bool {
	cur := base_dir
	rest := rel_path
	for seg in strings.split_iterator(&rest, "/") {
		next, jerr := filepath.join({cur, seg}, context.temp_allocator)
		if jerr != nil { return true }
		if fi, serr := os.lstat(next, context.temp_allocator); serr == nil {
			if fi.type == .Symlink { return true }
		}
		cur = next
	}
	return false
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
// `<cfg.root_dir>/<cfg.namespace>/files/`, copying any `cfg.rules` and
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

	if len(cfg.rules) > 0 {
		s.rules = make([]Path_Rule, len(cfg.rules), allocator)
		for r, i in cfg.rules {
			norm, ok := normalize_rule_dir(r.dir)
			if !ok {
				store_close(s)
				return .Invalid_Path
			}
			s.rules[i] = Path_Rule{
				dir    = strings.clone(norm, allocator),
				access = r.access,
			}
		}
	}

	if err := os.make_directory_all(s.files_dir); err != nil && err != .Exist {
		store_close(s)
		return .IO_Error
	}

	s.used_bytes = dir_bytes_recursive(s.files_dir)
	return .None
}

// store_close frees all scoped stores, ACL rules, and path strings.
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
	for r in s.rules {
		delete(r.dir, al)
	}
	delete(s.rules, al)
	delete(s.root_dir, al)
	delete(s.namespace, al)
	delete(s.ns_dir, al)
	delete(s.files_dir, al)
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

// file_write atomically writes `data` to `<files_dir>/<rel_path>` after
// validating `rel_path`, checking store + optional `rules` for `.Read_Write`,
// rejecting symlink components, and enforcing `quota_bytes`.
file_write :: proc(s: ^Store, rel_path: string, data: []u8, rules: []Path_Rule = nil) -> Error {
	if s == nil || !validate_rel_path(rel_path) { return .Invalid_Path }
	sync.mutex_lock(&s.mu)
	defer sync.mutex_unlock(&s.mu)

	if effective_access(s, rel_path, rules) != .Read_Write {
		return .Access_Denied
	}
	if has_symlink_component(s.files_dir, rel_path) {
		return .Invalid_Path
	}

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

// file_read reads `<files_dir>/<rel_path>` into bytes owned by `allocator`
// after checking store + optional `rules` for at least `.Read`.
file_read :: proc(s: ^Store, rel_path: string, allocator := context.allocator, rules: []Path_Rule = nil) -> ([]u8, Error) {
	if s == nil || !validate_rel_path(rel_path) { return nil, .Invalid_Path }
	sync.mutex_lock(&s.mu)
	defer sync.mutex_unlock(&s.mu)

	if effective_access(s, rel_path, rules) == .Deny {
		return nil, .Access_Denied
	}
	if has_symlink_component(s.files_dir, rel_path) {
		return nil, .Invalid_Path
	}

	full, _ := filepath.join({s.files_dir, rel_path}, context.temp_allocator)
	data, err := os.read_entire_file_from_path(full, allocator)
	if err != nil {
		if err == .Not_Exist { return nil, .Not_Found }
		return nil, .IO_Error
	}
	return data, .None
}

// file_exists reports whether `<files_dir>/<rel_path>` exists as a regular file
// and is readable under store + optional `rules`.
file_exists :: proc(s: ^Store, rel_path: string, rules: []Path_Rule = nil) -> bool {
	if s == nil || !validate_rel_path(rel_path) { return false }
	sync.mutex_lock(&s.mu)
	defer sync.mutex_unlock(&s.mu)

	if effective_access(s, rel_path, rules) == .Deny { return false }
	if has_symlink_component(s.files_dir, rel_path) { return false }
	full, _ := filepath.join({s.files_dir, rel_path}, context.temp_allocator)
	fi, err := os.lstat(full, context.temp_allocator)
	return err == nil && fi.type == .Regular
}

// file_delete removes `<files_dir>/<rel_path>` and reclaims its quota bytes
// after checking store + optional `rules` for `.Read_Write`.
file_delete :: proc(s: ^Store, rel_path: string, rules: []Path_Rule = nil) -> Error {
	if s == nil || !validate_rel_path(rel_path) { return .Invalid_Path }
	sync.mutex_lock(&s.mu)
	defer sync.mutex_unlock(&s.mu)

	if effective_access(s, rel_path, rules) != .Read_Write {
		return .Access_Denied
	}
	if has_symlink_component(s.files_dir, rel_path) {
		return .Invalid_Path
	}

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
list_files_rec :: proc(s: ^Store, base_dir, cur_dir: string, rules: []Path_Rule, out: ^[dynamic]string, allocator: mem.Allocator) {
	f, err := os.open(cur_dir)
	if err != nil { return }
	defer os.close(f)
	entries, rerr := os.read_dir(f, -1, context.temp_allocator)
	if rerr != nil { return }
	for e in entries {
		if e.type == .Directory {
			list_files_rec(s, base_dir, e.fullpath, rules, out, allocator)
		} else if e.type == .Regular {
			if strings.has_prefix(e.fullpath, base_dir) {
				rel := e.fullpath[len(base_dir):]
				trimmed := strings.trim_left(rel, "/\\")
				if effective_access(s, trimmed, rules) != .Deny {
					append(out, strings.clone(trimmed, allocator))
				}
			}
		}
	}
}

// file_list returns relative paths of all readable files stored in `s` under
// store + optional `rules`, owned by `allocator`.
file_list :: proc(s: ^Store, allocator := context.allocator, rules: []Path_Rule = nil) -> []string {
	if s == nil { return nil }
	sync.mutex_lock(&s.mu)
	defer sync.mutex_unlock(&s.mu)
	out := make([dynamic]string, 0, 8, allocator)
	list_files_rec(s, s.files_dir, s.files_dir, rules, &out, allocator)
	return out[:]
}
