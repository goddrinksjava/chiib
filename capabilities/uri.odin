package capabilities

// Cross-platform URI & Android SAF document/tree file operations.
//
// Works uniformly across:
//   - POSIX paths (Linux/macOS/Windows desktop and app-private mobile paths)
//   - Android `content://` document & tree URIs (via `Host_Hooks.uri_*` ->
//     `ChiibBridge` / `ContentResolver` / `DocumentsContract`)
//   - Future iOS security-scoped URLs
//
// Security invariants for `Uri_Grant_Set` (used by `picker_only` mode):
//   1. Exact-match grant table only — NO string-prefix matching (prevents
//      `/dir` matching `/dir2` and `..` traversal escapes).
//   2. Separate `.Read` vs `.Read_Write` grants: `Open_File` picker grants
//      `.Read` only (cannot overwrite or delete); `Save_File` and
//      `Open_Directory` grant `.Read_Write`.
//   3. Child creation validates `name` as a strict single path segment (no
//      `/`, `\`, NUL, `.`, or `..`).
//   4. POSIX symlink targets are rejected when `reject_symlinks` is true so a
//      symlink inside a user-picked directory cannot escape to arbitrary paths.

import "core:mem"
import "core:os"
import "core:path/filepath"
import "core:strings"
import "core:sync"
import plug "chiib:plugin"

// Uri_Mode selects the open mode for `uri_open` and `uri_persist_permission`.
Uri_Mode :: enum u8 {
	Read,       // "r"
	Write,      // "w" (create/truncate)
	Read_Write, // "rw"
	Append,     // "wa"
}

// Uri_Stat describes metadata for a document or directory URI.
Uri_Stat :: struct {
	display_name: string,
	mime_type:    string,
	size:         i64, // -1 when unknown (e.g. streamed cloud document)
	is_dir:       bool,
}

// Uri_Entry describes one child item returned by `uri_list_dir`.
Uri_Entry :: struct {
	uri:          string,
	display_name: string,
	mime_type:    string,
	size:         i64,
	is_dir:       bool,
}

// Uri_File owns an open standard Odin `^os.File` backed either by a POSIX path
// or a detached Android `ContentResolver` file descriptor. Always release with
// `uri_close`.
Uri_File :: struct {
	file: ^os.File,
}

// Uri_Grant_Mode classifies per-URI permissions in `Uri_Grant_Set`.
Uri_Grant_Mode :: enum u8 {
	None,
	Read,
	Read_Write,
}

// Uri_Grant_Set tracks exact user-granted URIs and their read/write level for
// `picker_only` sandboxing. Thread-safe.
Uri_Grant_Set :: struct {
	mu:        sync.Mutex,
	allocator: mem.Allocator,
	grants:    map[string]Uri_Grant_Mode,
}

// uri_grant_set_init initializes an empty `Uri_Grant_Set`.
uri_grant_set_init :: proc(gs: ^Uri_Grant_Set, allocator := context.allocator) {
	if gs == nil { return }
	gs^ = {}
	gs.allocator = allocator
	gs.grants = make(map[string]Uri_Grant_Mode, 8, allocator)
}

// uri_grant_set_clear removes all recorded grants without freeing the map.
uri_grant_set_clear :: proc(gs: ^Uri_Grant_Set) {
	if gs == nil { return }
	al := gs.allocator.procedure != nil ? gs.allocator : context.allocator
	sync.mutex_lock(&gs.mu)
	for k in gs.grants { delete(k, al) }
	clear(&gs.grants)
	sync.mutex_unlock(&gs.mu)
}

// uri_grant_set_destroy frees all grant keys and the map.
uri_grant_set_destroy :: proc(gs: ^Uri_Grant_Set) {
	if gs == nil { return }
	al := gs.allocator.procedure != nil ? gs.allocator : context.allocator
	sync.mutex_lock(&gs.mu)
	for k in gs.grants { delete(k, al) }
	delete(gs.grants)
	sync.mutex_unlock(&gs.mu)
	gs^ = {}
}

// uri_grant_add records `uri` with at least `mode` permission (upgrades
// `.Read` to `.Read_Write`, never downgrades).
uri_grant_add :: proc(gs: ^Uri_Grant_Set, uri: string, mode: Uri_Grant_Mode) {
	if gs == nil || len(uri) == 0 || mode == .None { return }
	al := gs.allocator.procedure != nil ? gs.allocator : context.allocator
	sync.mutex_lock(&gs.mu)
	defer sync.mutex_unlock(&gs.mu)
	if existing, ok := gs.grants[uri]; ok {
		if u8(mode) > u8(existing) {
			gs.grants[uri] = mode
		}
		return
	}
	gs.grants[strings.clone(uri, al)] = mode
}

// uri_grant_check reports whether `uri` is explicitly granted at least `need`.
// Uses exact-key lookup only (never prefix matching).
uri_grant_check :: proc(gs: ^Uri_Grant_Set, uri: string, need: Uri_Grant_Mode) -> bool {
	if gs == nil || len(uri) == 0 || need == .None { return false }
	sync.mutex_lock(&gs.mu)
	defer sync.mutex_unlock(&gs.mu)
	got, ok := gs.grants[uri]
	return ok && u8(got) >= u8(need)
}

// uri_grant_mode returns the exact recorded grant mode for `uri`.
uri_grant_mode :: proc(gs: ^Uri_Grant_Set, uri: string) -> Uri_Grant_Mode {
	if gs == nil || len(uri) == 0 { return .None }
	sync.mutex_lock(&gs.mu)
	defer sync.mutex_unlock(&gs.mu)
	return gs.grants[uri]
}

// uri_grant_revoke removes `uri` from `gs` (e.g. after deletion).
uri_grant_revoke :: proc(gs: ^Uri_Grant_Set, uri: string) {
	if gs == nil || len(uri) == 0 { return }
	al := gs.allocator.procedure != nil ? gs.allocator : context.allocator
	sync.mutex_lock(&gs.mu)
	if uri in gs.grants {
		k, _ := delete_key(&gs.grants, uri)
		delete(k, al)
	}
	sync.mutex_unlock(&gs.mu)
}

// is_content_uri reports whether `uri` is an Android SAF `content://` URI.
is_content_uri :: proc(uri: string) -> bool {
	return strings.has_prefix(uri, "content://")
}

// validate_child_name checks that `name` is a safe single filename/directory
// component (non-empty, <= 255 bytes, no `/`, `\`, NUL, `.`, or `..`).
validate_child_name :: proc(name: string) -> bool {
	if len(name) == 0 || len(name) > 255 { return false }
	if name == "." || name == ".." { return false }
	for i in 0 ..< len(name) {
		c := name[i]
		if c == '/' || c == '\\' || c == 0 { return false }
	}
	return true
}

// uri_stat_destroy frees strings owned by `st`.
uri_stat_destroy :: proc(st: ^Uri_Stat, allocator := context.allocator) {
	if st == nil { return }
	delete(st.display_name, allocator)
	delete(st.mime_type, allocator)
	st^ = {}
}

// uri_entries_destroy frees all strings and the slice returned by `uri_list_dir`.
uri_entries_destroy :: proc(entries: ^[]Uri_Entry, allocator := context.allocator) {
	if entries == nil { return }
	for e in entries^ {
		delete(e.uri, allocator)
		delete(e.display_name, allocator)
		delete(e.mime_type, allocator)
	}
	delete(entries^, allocator)
	entries^ = nil
}

@(private = "file")
is_posix_symlink :: proc(path: string) -> bool {
	fi, err := os.lstat(path, context.temp_allocator)
	return err == nil && fi.type == .Symlink
}

// uri_open opens a POSIX path or Android `content://` URI and returns a
// standard `Uri_File` (`^os.File`). Set `reject_symlinks = true` under
// `picker_only` policy so POSIX symlinks cannot escape granted paths.
uri_open :: proc(h: ^Host, uri: string, mode: Uri_Mode = .Read, reject_symlinks := false) -> (Uri_File, plug.Error) {
	if len(uri) == 0 { return {}, {kind = .Invalid_Args, message = "uri required"} }
	if is_content_uri(uri) {
		if h == nil || h.hooks.uri_open_fd == nil {
			return {}, {kind = .Unsupported_Platform, message = "content:// URIs require Android SAF host hooks"}
		}
		fd, err := h.hooks.uri_open_fd(h.hooks.user, uri, mode)
		if err.kind != .None { return {}, err }
		if fd < 0 { return {}, {kind = .Failed, message = "invalid content file descriptor"} }
		f := os.new_file(uintptr(fd), uri)
		if f == nil { return {}, {kind = .Failed, message = "failed to wrap content file descriptor"} }
		return Uri_File{file = f}, {}
	}
	if reject_symlinks && is_posix_symlink(uri) {
		return {}, {kind = .Policy_Denied, message = "symlinks are not permitted under picker_only policy"}
	}
	flags: os.File_Flags
	switch mode {
	case .Read:       flags = {.Read}
	case .Write:      flags = {.Write, .Create, .Trunc}
	case .Read_Write: flags = {.Read, .Write, .Create}
	case .Append:     flags = {.Write, .Create, .Append}
	}
	f, oerr := os.open(uri, flags, os.Permissions_Default_File)
	if oerr != nil {
		return {}, {kind = .Failed, message = "failed to open file"}
	}
	return Uri_File{file = f}, {}
}

// uri_close closes `f` and zeroes it.
uri_close :: proc(f: ^Uri_File) {
	if f == nil || f.file == nil { return }
	_ = os.close(f.file)
	f^ = {}
}

// uri_stat returns display name, MIME type, byte size, and directory flag for
// `uri`.
uri_stat :: proc(h: ^Host, uri: string, allocator := context.allocator, reject_symlinks := false) -> (Uri_Stat, plug.Error) {
	if len(uri) == 0 { return {}, {kind = .Invalid_Args, message = "uri required"} }
	if is_content_uri(uri) {
		if h == nil || h.hooks.uri_stat == nil {
			return {}, {kind = .Unsupported_Platform, message = "content:// stat requires Android SAF host hooks"}
		}
		return h.hooks.uri_stat(h.hooks.user, uri, allocator)
	}
	if reject_symlinks && is_posix_symlink(uri) {
		return {}, {kind = .Policy_Denied, message = "symlinks are not permitted under picker_only policy"}
	}
	fi, serr := os.stat(uri, context.temp_allocator)
	if serr != nil {
		return {}, {kind = .Failed, message = "file not found or unreadable"}
	}
	return Uri_Stat{
		display_name = strings.clone(filepath.base(uri), allocator),
		mime_type    = strings.clone(fi.type == .Directory ? "inode/directory" : "application/octet-stream", allocator),
		size         = fi.type == .Regular ? fi.size : -1,
		is_dir       = fi.type == .Directory,
	}, {}
}

// uri_read_all reads up to `max_bytes` (0 = default 64 MiB safety cap) from
// `uri` into a newly allocated byte slice.
uri_read_all :: proc(h: ^Host, uri: string, max_bytes: i64 = 0, allocator := context.allocator, reject_symlinks := false) -> ([]u8, plug.Error) {
	uf, err := uri_open(h, uri, .Read, reject_symlinks)
	if err.kind != .None { return nil, err }
	defer uri_close(&uf)

	limit := max_bytes > 0 ? max_bytes : 64 * 1024 * 1024
	buf := make([dynamic]u8, 0, 4096, allocator)
	chunk: [8192]u8
	for {
		n, rerr := os.read(uf.file, chunk[:])
		if n > 0 {
			if i64(len(buf)) + i64(n) > limit {
				delete(buf)
				return nil, {kind = .Failed, message = "file exceeds read size limit"}
			}
			append(&buf, ..chunk[:n])
		}
		if rerr != nil {
			if rerr == .EOF { break }
			delete(buf)
			return nil, {kind = .Failed, message = "read failed"}
		}
		if n == 0 { break }
	}
	return buf[:], {}
}

// uri_write_all writes `data` to `uri` (truncating existing content).
uri_write_all :: proc(h: ^Host, uri: string, data: []u8, reject_symlinks := false) -> plug.Error {
	uf, err := uri_open(h, uri, .Write, reject_symlinks)
	if err.kind != .None { return err }
	defer uri_close(&uf)

	written := 0
	for written < len(data) {
		n, werr := os.write(uf.file, data[written:])
		if werr != nil || n <= 0 {
			return {kind = .Failed, message = "write failed"}
		}
		written += n
	}
	return {}
}

// uri_list_dir lists direct children of a POSIX directory or Android SAF
// `content://` tree URI. When `reject_symlinks` is true, symlink entries are
// omitted so they can never be granted.
uri_list_dir :: proc(h: ^Host, tree_uri: string, allocator := context.allocator, reject_symlinks := false) -> ([]Uri_Entry, plug.Error) {
	if len(tree_uri) == 0 { return nil, {kind = .Invalid_Args, message = "tree_uri required"} }
	if is_content_uri(tree_uri) {
		if h == nil || h.hooks.uri_list_dir == nil {
			return nil, {kind = .Unsupported_Platform, message = "content:// tree listing requires Android SAF host hooks"}
		}
		return h.hooks.uri_list_dir(h.hooks.user, tree_uri, allocator)
	}
	if reject_symlinks && is_posix_symlink(tree_uri) {
		return nil, {kind = .Policy_Denied, message = "symlinks are not permitted under picker_only policy"}
	}
	f, oerr := os.open(tree_uri)
	if oerr != nil { return nil, {kind = .Failed, message = "failed to open directory"} }
	defer os.close(f)
	entries, rerr := os.read_dir(f, -1, context.temp_allocator)
	if rerr != nil { return nil, {kind = .Failed, message = "failed to read directory"} }
	out := make([dynamic]Uri_Entry, 0, len(entries), allocator)
	for e in entries {
		if reject_symlinks && e.type == .Symlink { continue }
		if e.type != .Regular && e.type != .Directory { continue }
		append(&out, Uri_Entry{
			uri          = strings.clone(e.fullpath, allocator),
			display_name = strings.clone(e.name, allocator),
			mime_type    = strings.clone(e.type == .Directory ? "inode/directory" : "application/octet-stream", allocator),
			size         = e.type == .Regular ? e.size : -1,
			is_dir       = e.type == .Directory,
		})
	}
	return out[:], {}
}

// uri_create_file creates a new child file named `name` inside `tree_uri` and
// returns its URI/path. `name` must pass `validate_child_name`.
uri_create_file :: proc(h: ^Host, tree_uri, name: string, mime_type := "application/octet-stream", allocator := context.allocator, reject_symlinks := false) -> (string, plug.Error) {
	if len(tree_uri) == 0 || !validate_child_name(name) {
		return "", {kind = .Invalid_Args, message = "valid tree_uri and single-segment name required"}
	}
	if is_content_uri(tree_uri) {
		if h == nil || h.hooks.uri_create_file == nil {
			return "", {kind = .Unsupported_Platform, message = "content:// create_file requires Android SAF host hooks"}
		}
		return h.hooks.uri_create_file(h.hooks.user, tree_uri, name, mime_type, allocator)
	}
	if reject_symlinks && is_posix_symlink(tree_uri) {
		return "", {kind = .Policy_Denied, message = "symlinks are not permitted under picker_only policy"}
	}
	full, jerr := filepath.join({tree_uri, name}, allocator)
	if jerr != nil { return "", {kind = .Failed, message = "failed to join child path"} }
	if reject_symlinks && is_posix_symlink(full) {
		delete(full, allocator)
		return "", {kind = .Policy_Denied, message = "symlinks are not permitted under picker_only policy"}
	}
	f, oerr := os.open(full, {.Write, .Create}, os.Permissions_Default_File)
	if oerr != nil {
		delete(full, allocator)
		return "", {kind = .Failed, message = "failed to create file"}
	}
	_ = os.close(f)
	return full, {}
}

// uri_create_dir creates a new child directory named `name` inside `tree_uri`
// and returns its URI/path. `name` must pass `validate_child_name`.
uri_create_dir :: proc(h: ^Host, tree_uri, name: string, allocator := context.allocator, reject_symlinks := false) -> (string, plug.Error) {
	if len(tree_uri) == 0 || !validate_child_name(name) {
		return "", {kind = .Invalid_Args, message = "valid tree_uri and single-segment name required"}
	}
	if is_content_uri(tree_uri) {
		if h == nil || h.hooks.uri_create_dir == nil {
			return "", {kind = .Unsupported_Platform, message = "content:// create_dir requires Android SAF host hooks"}
		}
		return h.hooks.uri_create_dir(h.hooks.user, tree_uri, name, allocator)
	}
	if reject_symlinks && is_posix_symlink(tree_uri) {
		return "", {kind = .Policy_Denied, message = "symlinks are not permitted under picker_only policy"}
	}
	full, jerr := filepath.join({tree_uri, name}, allocator)
	if jerr != nil { return "", {kind = .Failed, message = "failed to join child dir path"} }
	if mkerr := os.make_directory(full); mkerr != nil && mkerr != .Exist {
		delete(full, allocator)
		return "", {kind = .Failed, message = "failed to create directory"}
	}
	return full, {}
}

// uri_delete removes a POSIX file/directory or Android SAF document URI.
uri_delete :: proc(h: ^Host, uri: string, reject_symlinks := false) -> plug.Error {
	if len(uri) == 0 { return {kind = .Invalid_Args, message = "uri required"} }
	if is_content_uri(uri) {
		if h == nil || h.hooks.uri_delete == nil {
			return {kind = .Unsupported_Platform, message = "content:// delete requires Android SAF host hooks"}
		}
		return h.hooks.uri_delete(h.hooks.user, uri)
	}
	if reject_symlinks && is_posix_symlink(uri) {
		return {kind = .Policy_Denied, message = "symlinks are not permitted under picker_only policy"}
	}
	if err := os.remove(uri); err != nil {
		return {kind = .Failed, message = "failed to delete file"}
	}
	return {}
}

// uri_persist_permission requests a persistent OS grant for `uri` across
// restarts (Android `takePersistableUriPermission`; no-op on POSIX).
uri_persist_permission :: proc(h: ^Host, uri: string, mode: Uri_Mode = .Read) -> plug.Error {
	if len(uri) == 0 { return {kind = .Invalid_Args, message = "uri required"} }
	if is_content_uri(uri) {
		if h == nil || h.hooks.uri_persist_permission == nil {
			return {kind = .Unsupported_Platform, message = "content:// persist_permission requires Android SAF host hooks"}
		}
		return h.hooks.uri_persist_permission(h.hooks.user, uri, mode)
	}
	return {}
}

@(private)
register_uri :: proc(reg: ^plug.Registry, h: ^Host) {
	plug.register_method(reg, "uri", "stat", proc(args: plug.Value, user: rawptr, al: mem.Allocator) -> (plug.Value, plug.Error) {
		u, ok := arg_str(args, "")
		if !ok { u, ok = arg_str(args, "uri") }
		if !ok { return nil, {kind = .Invalid_Args, message = "uri required"} }
		st, err := uri_stat(cast(^Host)user, u, al)
		if err.kind != .None { return nil, err }
		obj := make(map[string]plug.Value, 4, al)
		obj[strings.clone("display_name", al)] = st.display_name
		obj[strings.clone("mime_type", al)] = st.mime_type
		obj[strings.clone("size", al)] = st.size
		obj[strings.clone("is_dir", al)] = st.is_dir
		return obj, {}
	}, h)

	plug.register_method(reg, "uri", "read", proc(args: plug.Value, user: rawptr, al: mem.Allocator) -> (plug.Value, plug.Error) {
		u, ok := arg_str(args, "")
		if !ok { u, ok = arg_str(args, "uri") }
		if !ok { return nil, {kind = .Invalid_Args, message = "uri required"} }
		max_b := arg_i64(args, "max_bytes", 0)
		data, err := uri_read_all(cast(^Host)user, u, max_b, al)
		if err.kind != .None { return nil, err }
		return string(data), {}
	}, h)

	plug.register_method(reg, "uri", "write", proc(args: plug.Value, user: rawptr, al: mem.Allocator) -> (plug.Value, plug.Error) {
		_ = al
		u, ok_u := arg_str(args, "uri")
		d, ok_d := arg_str(args, "data")
		if !ok_u || !ok_d { return nil, {kind = .Invalid_Args, message = "write expects {uri, data}"} }
		return true, uri_write_all(cast(^Host)user, u, transmute([]u8)d)
	}, h)

	plug.register_method(reg, "uri", "list_dir", proc(args: plug.Value, user: rawptr, al: mem.Allocator) -> (plug.Value, plug.Error) {
		u, ok := arg_str(args, "")
		if !ok { u, ok = arg_str(args, "uri") }
		if !ok { return nil, {kind = .Invalid_Args, message = "uri required"} }
		entries, err := uri_list_dir(cast(^Host)user, u, al)
		if err.kind != .None { return nil, err }
		arr := make([]plug.Value, len(entries), al)
		for e, i in entries {
			obj := make(map[string]plug.Value, 5, al)
			obj[strings.clone("uri", al)] = e.uri
			obj[strings.clone("display_name", al)] = e.display_name
			obj[strings.clone("mime_type", al)] = e.mime_type
			obj[strings.clone("size", al)] = e.size
			obj[strings.clone("is_dir", al)] = e.is_dir
			arr[i] = obj
		}
		delete(entries, al)
		return arr, {}
	}, h)

	plug.register_method(reg, "uri", "create_file", proc(args: plug.Value, user: rawptr, al: mem.Allocator) -> (plug.Value, plug.Error) {
		t, ok_t := arg_str(args, "tree_uri")
		n, ok_n := arg_str(args, "name")
		if !ok_t || !ok_n { return nil, {kind = .Invalid_Args, message = "create_file expects {tree_uri, name}"} }
		mime, has_m := arg_str(args, "mime_type")
		if !has_m { mime = "application/octet-stream" }
		return uri_create_file(cast(^Host)user, t, n, mime, al)
	}, h)

	plug.register_method(reg, "uri", "create_dir", proc(args: plug.Value, user: rawptr, al: mem.Allocator) -> (plug.Value, plug.Error) {
		t, ok_t := arg_str(args, "tree_uri")
		n, ok_n := arg_str(args, "name")
		if !ok_t || !ok_n { return nil, {kind = .Invalid_Args, message = "create_dir expects {tree_uri, name}"} }
		return uri_create_dir(cast(^Host)user, t, n, al)
	}, h)

	plug.register_method(reg, "uri", "delete", proc(args: plug.Value, user: rawptr, al: mem.Allocator) -> (plug.Value, plug.Error) {
		_ = al
		u, ok := arg_str(args, "")
		if !ok { u, ok = arg_str(args, "uri") }
		if !ok { return nil, {kind = .Invalid_Args, message = "uri required"} }
		return true, uri_delete(cast(^Host)user, u)
	}, h)

	plug.register_method(reg, "uri", "persist_permission", proc(args: plug.Value, user: rawptr, al: mem.Allocator) -> (plug.Value, plug.Error) {
		_ = al
		u, ok := arg_str(args, "")
		if !ok { u, ok = arg_str(args, "uri") }
		if !ok { return nil, {kind = .Invalid_Args, message = "uri required"} }
		mode := Uri_Mode.Read
		if m, has_m := arg_str(args, "mode"); has_m && (m == "rw" || m == "write" || m == "read_write") {
			mode = .Read_Write
		}
		return true, uri_persist_permission(cast(^Host)user, u, mode)
	}, h)
}
