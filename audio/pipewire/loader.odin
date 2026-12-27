package pipewire

// Runtime loader for libpipewire-0.3.so.0. Discovery order: explicit
// search paths, CHIIB_PIPEWIRE_LIB_DIR, executable directory and its
// lib/, system soname, Flatpak library dirs. Loaded library is kept
// process-resident and pw_init runs once process-wide under a mutex.
//
// INVARIANT (contained unsafe): all dynlib calls and symbol address
// casts live here; every required symbol is resolved and typed before
// the API is published. Missing/incompatible libraries return typed
// errors with a diagnostic naming the failed library/directory/symbol.

import "base:runtime"
import "core:dynlib"
import "core:fmt"
import "core:os"
import "core:strings"
import "core:sync"

LIB_SONAME :: "libpipewire-0.3.so.0"

Load_Error :: enum u8 { None, Missing_Library, Version_Mismatch, Missing_Symbol, Init_Failed }

// Load_Config overrides library discovery; empty uses standard search.
Load_Config :: struct {
	search_paths: []string,
}

@(private)
api: Pw_Api
@(private)
api_ready: bool
@(private)
api_mutex: sync.Mutex
@(private)
init_done: bool
@(private)
diag_buf: [512]u8
@(private)
diag_len: int

@(private = "file")
set_diag :: proc(format: string, args: ..any) {
	s := fmt.bprintf(diag_buf[:], format, ..args)
	diag_len = len(s)
}

@(private)
last_diag :: proc() -> string {
	return string(diag_buf[:diag_len])
}

// parse_library_major extracts the leading major version from a
// PipeWire version string such as "1.6.12". Returns ok=false for empty
// or non-numeric versions.
parse_library_major :: proc(version: string) -> (major: int, ok: bool) {
	if len(version) == 0 { return 0, false }
	value := 0
	digits := 0
	for i in 0..<len(version) {
		ch := version[i]
		if ch == '.' { break }
		if ch < '0' || ch > '9' { return 0, false }
		value = value * 10 + int(ch - '0')
		digits += 1
	}
	if digits == 0 { return 0, false }
	return value, true
}

@(private = "file")
resolve :: proc(field: ^$T, lib: dynlib.Library, name: string) -> bool {
	ptr, found := dynlib.symbol_address(lib, name)
	if !found { return false }
	field^ = cast(T)ptr
	return true
}

@(private)
try_load_candidate :: proc(candidate: string) -> (loaded: dynlib.Library, err: Load_Error) {
	lib, ok := dynlib.load_library(candidate)
	if !ok {
		set_diag("libpipewire: could not load %s from %s", LIB_SONAME, candidate)
		return nil, .Missing_Library
	}
	// Resolve version first and validate major >= 1 before publishing.
	raw_version: rawptr
	got_version := false
	if p, found := dynlib.symbol_address(lib, "pw_get_library_version"); found {
		raw_version = p
		got_version = true
	}
	if !got_version {
		set_diag("libpipewire: missing symbol pw_get_library_version in %s", candidate)
		dynlib.unload_library(lib)
		return nil, .Missing_Symbol
	}
	version_proc := cast(proc "c" () -> cstring)raw_version
	version_str := ""
	if cs := version_proc(); cs != nil {
		version_str = string(cs)
	}
	major, parsed := parse_library_major(version_str)
	if !parsed || major < 1 {
		set_diag("libpipewire: version mismatch in %s (version %s, need major >= 1)", candidate, version_str)
		dynlib.unload_library(lib)
		return nil, .Version_Mismatch
	}
	next: Pw_Api
	next.library = rawptr(lib)
	next.get_library_version = version_proc
	ok = true
	if !resolve(&next.init, lib, "pw_init") { set_diag_symbol(candidate, "pw_init"); ok = false }
	if !resolve(&next.properties_new_string, lib, "pw_properties_new_string") { if ok { set_diag_symbol(candidate, "pw_properties_new_string") }; ok = false }
	if !resolve(&next.properties_free, lib, "pw_properties_free") { if ok { set_diag_symbol(candidate, "pw_properties_free") }; ok = false }
	if !resolve(&next.thread_loop_new, lib, "pw_thread_loop_new") { if ok { set_diag_symbol(candidate, "pw_thread_loop_new") }; ok = false }
	if !resolve(&next.thread_loop_destroy, lib, "pw_thread_loop_destroy") { if ok { set_diag_symbol(candidate, "pw_thread_loop_destroy") }; ok = false }
	if !resolve(&next.thread_loop_start, lib, "pw_thread_loop_start") { if ok { set_diag_symbol(candidate, "pw_thread_loop_start") }; ok = false }
	if !resolve(&next.thread_loop_stop, lib, "pw_thread_loop_stop") { if ok { set_diag_symbol(candidate, "pw_thread_loop_stop") }; ok = false }
	if !resolve(&next.thread_loop_lock, lib, "pw_thread_loop_lock") { if ok { set_diag_symbol(candidate, "pw_thread_loop_lock") }; ok = false }
	if !resolve(&next.thread_loop_unlock, lib, "pw_thread_loop_unlock") { if ok { set_diag_symbol(candidate, "pw_thread_loop_unlock") }; ok = false }
	if !resolve(&next.thread_loop_get_loop, lib, "pw_thread_loop_get_loop") { if ok { set_diag_symbol(candidate, "pw_thread_loop_get_loop") }; ok = false }
	if !resolve(&next.stream_new_simple, lib, "pw_stream_new_simple") { if ok { set_diag_symbol(candidate, "pw_stream_new_simple") }; ok = false }
	if !resolve(&next.stream_connect, lib, "pw_stream_connect") { if ok { set_diag_symbol(candidate, "pw_stream_connect") }; ok = false }
	if !resolve(&next.stream_disconnect, lib, "pw_stream_disconnect") { if ok { set_diag_symbol(candidate, "pw_stream_disconnect") }; ok = false }
	if !resolve(&next.stream_destroy, lib, "pw_stream_destroy") { if ok { set_diag_symbol(candidate, "pw_stream_destroy") }; ok = false }
	if !resolve(&next.stream_set_active, lib, "pw_stream_set_active") { if ok { set_diag_symbol(candidate, "pw_stream_set_active") }; ok = false }
	if !resolve(&next.stream_flush, lib, "pw_stream_flush") { if ok { set_diag_symbol(candidate, "pw_stream_flush") }; ok = false }
	if !resolve(&next.stream_dequeue_buffer, lib, "pw_stream_dequeue_buffer") { if ok { set_diag_symbol(candidate, "pw_stream_dequeue_buffer") }; ok = false }
	if !resolve(&next.stream_queue_buffer, lib, "pw_stream_queue_buffer") { if ok { set_diag_symbol(candidate, "pw_stream_queue_buffer") }; ok = false }
	if !resolve(&next.stream_get_time_n, lib, "pw_stream_get_time_n") { if ok { set_diag_symbol(candidate, "pw_stream_get_time_n") }; ok = false }
	if !resolve(&next.stream_get_nsec, lib, "pw_stream_get_nsec") { if ok { set_diag_symbol(candidate, "pw_stream_get_nsec") }; ok = false }
	if !ok {
		dynlib.unload_library(lib)
		return nil, .Missing_Symbol
	}
	api = next
	return lib, .None
}

@(private = "file")
set_diag_symbol :: proc(candidate, symbol: string) {
	set_diag("libpipewire: missing symbol %s in %s", symbol, candidate)
}

@(private = "file")
join_dir :: proc(buf: []u8, dir: string) -> string {
	return fmt.bprintf(buf, "%s/%s", dir, LIB_SONAME)
}

// load_library discovers and loads libpipewire-0.3.so.0, validates major
// version >= 1, resolves all required symbols, runs pw_init once, and
// returns the process-resident API. On failure returns a typed error and
// a human-readable diagnostic; failed loads are not cached.
load_library :: proc(cfg: Load_Config = {}) -> (result: ^Pw_Api, err: Load_Error, diagnostic: string) {
	sync.mutex_lock(&api_mutex)
	defer sync.mutex_unlock(&api_mutex)
	if api_ready { return &api, .None, "" }
	last_err: Load_Error = .Missing_Library
	record := proc(last: ^Load_Error, e: Load_Error) {
		if e == .None { return }
		if e != .Missing_Library || last^ == .Missing_Library { last^ = e }
	}
	accept :: proc(a: ^Pw_Api, last: ^Load_Error) -> (ok: bool, e: Load_Error) {
		if !api_init_pw(a) { return false, .Init_Failed }
		api_ready = true
		return true, .None
	}
	// Explicit search paths.
	for path in cfg.search_paths {
		candidate := path
		path_buf: [1024]u8
		if !strings.contains(path, ".so") {
			candidate = join_dir(path_buf[:], path)
		}
		_, e := try_load_candidate(candidate)
		if e == .None {
			ok, ie := accept(&api, &last_err)
			if ok { return &api, .None, "" }
			record(&last_err, ie)
			return nil, ie, last_diag()
		}
		record(&last_err, e)
	}
	// Environment override.
	env_buf: [512]u8
	env_dir := os.get_env_buf(env_buf[:], "CHIIB_PIPEWIRE_LIB_DIR")
	if env_dir != "" {
		candidate := env_dir
		path_buf: [1024]u8
		if !strings.contains(env_dir, ".so") {
			candidate = join_dir(path_buf[:], env_dir)
		}
		_, e := try_load_candidate(candidate)
		if e == .None {
			ok, ie := accept(&api, &last_err)
			if ok { return &api, .None, "" }
			record(&last_err, ie)
			return nil, ie, last_diag()
		}
		record(&last_err, e)
	}
	// Executable directory and its lib/.
	if exe_dir, ex_err := os.get_executable_directory(context.allocator); ex_err == nil {
		defer delete(exe_dir, context.allocator)
		path_buf: [1024]u8
		_, e := try_load_candidate(join_dir(path_buf[:], exe_dir))
		if e == .None {
			ok, ie := accept(&api, &last_err)
			if ok { return &api, .None, "" }
			record(&last_err, ie)
			return nil, ie, last_diag()
		}
		record(&last_err, e)
		lib_buf: [1024]u8
		lib_dir := fmt.bprintf(lib_buf[:], "%s/lib", exe_dir)
		path_buf2: [1024]u8
		_, e2 := try_load_candidate(join_dir(path_buf2[:], lib_dir))
		if e2 == .None {
			ok, ie := accept(&api, &last_err)
			if ok { return &api, .None, "" }
			record(&last_err, ie)
			return nil, ie, last_diag()
		}
		record(&last_err, e2)
	}
	// System loader default (bare soname).
	_, e_sys := try_load_candidate(LIB_SONAME)
	if e_sys == .None {
		ok, ie := accept(&api, &last_err)
		if ok { return &api, .None, "" }
		record(&last_err, ie)
		return nil, ie, last_diag()
	}
	record(&last_err, e_sys)
	// Flatpak library directories.
	flatpak_dirs := [?]string{"/app/lib", "/app/lib/x86_64-linux-gnu", "/app/lib64"}
	for dir in flatpak_dirs {
		path_buf: [1024]u8
		_, e := try_load_candidate(join_dir(path_buf[:], dir))
		if e == .None {
			ok, ie := accept(&api, &last_err)
			if ok { return &api, .None, "" }
			record(&last_err, ie)
			return nil, ie, last_diag()
		}
		record(&last_err, e)
	}
	diagnostic = last_diag()
	if diagnostic == "" {
		set_diag("libpipewire: %s not found in any search location", LIB_SONAME)
		diagnostic = last_diag()
	}
	return nil, last_err, diagnostic
}

@(private = "file")
api_init_pw :: proc(a: ^Pw_Api) -> bool {
	if init_done { return true }
	if a.init == nil {
		set_diag("libpipewire: pw_init symbol unavailable")
		return false
	}
	a.init(nil, nil)
	init_done = true
	return true
}
