package ffmpeg

// Runtime loader for the FFmpeg 9.x library tuple. Discovery order:
// explicit search paths, CHIIB_FFMPEG_LIB_DIR, executable directory and
// its lib/, system loader default (bare sonames), Flatpak library dirs.
// Each candidate directory must provide all five libraries from that
// same candidate, loaded in strict reverse-dependency order so ld.so
// resolves DT_NEEDED against already-loaded bundled DSOs rather than
// silently mixing system libraries.
//
// INVARIANT (contained unsafe): all dynlib calls and symbol address
// casts live here; symbols are resolved and version-checked before the
// tuple is published. Successfully loaded libraries stay process-resident.

import "base:runtime"
import "core:dynlib"
import "core:fmt"
import "core:os"
import "core:c"
import "core:strings"
import "core:sync"

// Load_Config overrides library discovery; empty uses standard search.
Load_Config :: struct {
	search_paths: []string,
}

@(private)
global_lib: Lib
@(private)
lib_ready: bool
@(private)
lib_mutex: sync.Mutex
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

// version_major extracts the FFmpeg major version from a *_version()
// return value (major in bits 16..30).
version_major :: proc(version: c.uint) -> u32 {
	return (version >> 16) & 0xFFFF
}

// version_matches reports whether a *_version() value matches the
// tuple's expected major.
version_matches :: proc(version: c.uint, expected_major: u32) -> bool {
	return version_major(version) == expected_major
}

@(private = "file")
resolve :: proc(field: ^$T, lib: dynlib.Library, name: string) -> bool {
	ptr, found := dynlib.symbol_address(lib, name)
	if !found { return false }
	field^ = cast(T)ptr
	return true
}

@(private = "file")
unload_all :: proc(loaded: []dynlib.Library, count: int) {
	for i in 0..<count {
		if loaded[i] != nil { dynlib.unload_library(loaded[i]) }
	}
}

// try_load_tuple loads every library of `tuple` from one directory (or
// from the system soname search when `bare` is true) in tuple order.
// On any failure all libraries loaded for this attempt are unloaded.
@(private)
try_load_tuple :: proc(dir: string, bare: bool, tuple := FFMPEG_9_TUPLE) -> (out_api: Lib, out_handles: [5]dynlib.Library, err: Lib_Error) {
	loaded: [5]dynlib.Library
	loaded_count := 0
	fail :: proc(loaded: []dynlib.Library, count: int, e: Lib_Error) -> (Lib, [5]dynlib.Library, Lib_Error) {
		unload_all(loaded, count)
		return {}, {}, e
	}
	for i in 0..<5 {
		spec := tuple.specs[i]
		path_buf: [1024]u8
		candidate := bare ? spec.filename : fmt.bprintf(path_buf[:], "%s/%s", dir, spec.filename)
		lib, ok := dynlib.load_library(candidate, global_symbols = true)
		if !ok {
			set_diag("ffmpeg: missing library %s in %s", spec.filename, bare ? "system loader" : dir)
			return fail(loaded[:], loaded_count, .Missing_Library)
		}
		loaded[i] = lib
		loaded_count += 1
		out_api.handles[i] = rawptr(lib)
		// Version gate before publishing this library's symbols.
		ver_ptr, found := dynlib.symbol_address(lib, spec.version_symbol)
		if !found {
			set_diag("ffmpeg: missing symbol %s in %s", spec.version_symbol, candidate)
			return fail(loaded[:], loaded_count, .Missing_Symbol)
		}
		ver_fn := cast(proc "c" () -> c.uint)ver_ptr
		ver := ver_fn()
		if !version_matches(ver, spec.major) {
			set_diag("ffmpeg: version mismatch in %s (major %d, expected %d)", candidate, version_major(ver), spec.major)
			return fail(loaded[:], loaded_count, .Version_Mismatch)
		}
		missing: string
		switch i {
		case 0:
			if !resolve(&out_api.avutil_version, lib, spec.version_symbol) { missing = spec.version_symbol }
			if missing == "" && !resolve(&out_api.av_frame_alloc, lib, "av_frame_alloc") { missing = "av_frame_alloc" }
			if missing == "" && !resolve(&out_api.av_frame_free, lib, "av_frame_free") { missing = "av_frame_free" }
			if missing == "" && !resolve(&out_api.av_frame_unref, lib, "av_frame_unref") { missing = "av_frame_unref" }
			if missing == "" && !resolve(&out_api.av_channel_layout_default, lib, "av_channel_layout_default") { missing = "av_channel_layout_default" }
			if missing == "" && !resolve(&out_api.av_channel_layout_uninit, lib, "av_channel_layout_uninit") { missing = "av_channel_layout_uninit" }
			if missing == "" && !resolve(&out_api.av_strerror, lib, "av_strerror") { missing = "av_strerror" }
			if missing == "" && !resolve(&out_api.av_opt_set_q, lib, "av_opt_set_q") { missing = "av_opt_set_q" }
		case 1:
			if !resolve(&out_api.swresample_version, lib, spec.version_symbol) { missing = spec.version_symbol }
			if missing == "" && !resolve(&out_api.swr_alloc_set_opts2, lib, "swr_alloc_set_opts2") { missing = "swr_alloc_set_opts2" }
			if missing == "" && !resolve(&out_api.swr_init, lib, "swr_init") { missing = "swr_init" }
			if missing == "" && !resolve(&out_api.swr_convert, lib, "swr_convert") { missing = "swr_convert" }
			if missing == "" && !resolve(&out_api.swr_free, lib, "swr_free") { missing = "swr_free" }
			if missing == "" && !resolve(&out_api.swr_get_out_samples, lib, "swr_get_out_samples") { missing = "swr_get_out_samples" }
		case 2:
			if !resolve(&out_api.swscale_version, lib, spec.version_symbol) { missing = spec.version_symbol }
			if missing == "" && !resolve(&out_api.sws_getContext, lib, "sws_getContext") { missing = "sws_getContext" }
			if missing == "" && !resolve(&out_api.sws_scale, lib, "sws_scale") { missing = "sws_scale" }
			if missing == "" && !resolve(&out_api.sws_freeContext, lib, "sws_freeContext") { missing = "sws_freeContext" }
		case 3:
			if !resolve(&out_api.avcodec_version, lib, spec.version_symbol) { missing = spec.version_symbol }
			if missing == "" && !resolve(&out_api.avcodec_find_decoder, lib, "avcodec_find_decoder") { missing = "avcodec_find_decoder" }
			if missing == "" && !resolve(&out_api.avcodec_alloc_context3, lib, "avcodec_alloc_context3") { missing = "avcodec_alloc_context3" }
			if missing == "" && !resolve(&out_api.avcodec_parameters_to_context, lib, "avcodec_parameters_to_context") { missing = "avcodec_parameters_to_context" }
			if missing == "" && !resolve(&out_api.avcodec_open2, lib, "avcodec_open2") { missing = "avcodec_open2" }
			if missing == "" && !resolve(&out_api.avcodec_flush_buffers, lib, "avcodec_flush_buffers") { missing = "avcodec_flush_buffers" }
			if missing == "" && !resolve(&out_api.avcodec_send_packet, lib, "avcodec_send_packet") { missing = "avcodec_send_packet" }
			if missing == "" && !resolve(&out_api.avcodec_receive_frame, lib, "avcodec_receive_frame") { missing = "avcodec_receive_frame" }
			if missing == "" && !resolve(&out_api.avcodec_free_context, lib, "avcodec_free_context") { missing = "avcodec_free_context" }
			if missing == "" && !resolve(&out_api.av_packet_alloc, lib, "av_packet_alloc") { missing = "av_packet_alloc" }
			if missing == "" && !resolve(&out_api.av_packet_free, lib, "av_packet_free") { missing = "av_packet_free" }
			if missing == "" && !resolve(&out_api.av_packet_unref, lib, "av_packet_unref") { missing = "av_packet_unref" }
		case 4:
			if !resolve(&out_api.avformat_version, lib, spec.version_symbol) { missing = spec.version_symbol }
			if missing == "" && !resolve(&out_api.avformat_open_input, lib, "avformat_open_input") { missing = "avformat_open_input" }
			if missing == "" && !resolve(&out_api.avformat_find_stream_info, lib, "avformat_find_stream_info") { missing = "avformat_find_stream_info" }
			if missing == "" && !resolve(&out_api.avformat_close_input, lib, "avformat_close_input") { missing = "avformat_close_input" }
			if missing == "" && !resolve(&out_api.av_find_best_stream, lib, "av_find_best_stream") { missing = "av_find_best_stream" }
			if missing == "" && !resolve(&out_api.av_read_frame, lib, "av_read_frame") { missing = "av_read_frame" }
			if missing == "" && !resolve(&out_api.av_seek_frame, lib, "av_seek_frame") { missing = "av_seek_frame" }
		}
		if missing != "" {
			set_diag("ffmpeg: missing symbol %s in %s", missing, candidate)
			return fail(loaded[:], loaded_count, .Missing_Symbol)
		}
	}
	return out_api, loaded, .None
}

@(private = "file")
try_dir_named :: proc(dir: string, loaded_global: ^Lib) -> (err: Lib_Error) {
	api, _, e := try_load_tuple(dir, false)
	if e != .None { return e }
	loaded_global^ = api
	return .None
}

@(private = "file")
try_system :: proc(loaded_global: ^Lib) -> (err: Lib_Error) {
	api, _, e := try_load_tuple("", true)
	if e != .None { return e }
	loaded_global^ = api
	return .None
}

// load_library discovers and loads the FFmpeg 9.x tuple, validates every
// library major version, resolves required symbols, and returns the
// process-resident Lib. Missing/incompatible libraries return a typed
// error and a diagnostic naming the failed library/directory/symbol.
load_library :: proc(cfg: Load_Config = {}) -> (lib: ^Lib, err: Lib_Error, diagnostic: string) {
	sync.mutex_lock(&lib_mutex)
	defer sync.mutex_unlock(&lib_mutex)
	if lib_ready { return &global_lib, .None, "" }
	last_err: Lib_Error = .Missing_Library
	record := proc(last: ^Lib_Error, e: Lib_Error) {
		if e == .None { return }
		if e != .Missing_Library || last^ == .Missing_Library { last^ = e }
	}
	// 1. Explicit search paths (directories).
	for path in cfg.search_paths {
		e := try_dir_named(path, &global_lib)
		if e == .None {
			lib_ready = true
			return &global_lib, .None, ""
		}
		record(&last_err, e)
	}
	// 2. Environment override.
	env_buf: [512]u8
	env_dir := os.get_env_buf(env_buf[:], "CHIIB_FFMPEG_LIB_DIR")
	if env_dir != "" {
		e := try_dir_named(env_dir, &global_lib)
		if e == .None {
			lib_ready = true
			return &global_lib, .None, ""
		}
		record(&last_err, e)
	}
	// 3. Executable directory and its lib/.
	if exe_dir, ex_err := os.get_executable_directory(context.allocator); ex_err == nil {
		defer delete(exe_dir, context.allocator)
		e := try_dir_named(exe_dir, &global_lib)
		if e == .None {
			lib_ready = true
			return &global_lib, .None, ""
		}
		record(&last_err, e)
		lib_buf: [1024]u8
		lib_dir := fmt.bprintf(lib_buf[:], "%s/lib", exe_dir)
		e2 := try_dir_named(lib_dir, &global_lib)
		if e2 == .None {
			lib_ready = true
			return &global_lib, .None, ""
		}
		record(&last_err, e2)
	}
	// 4. System loader default (all bare sonames).
	e_sys := try_system(&global_lib)
	if e_sys == .None {
		lib_ready = true
		return &global_lib, .None, ""
	}
	record(&last_err, e_sys)
	// 5. Flatpak library dirs.
	flatpak_dirs := [?]string{"/app/lib", "/app/lib/x86_64-linux-gnu", "/app/lib64"}
	for dir in flatpak_dirs {
		e := try_dir_named(dir, &global_lib)
		if e == .None {
			lib_ready = true
			return &global_lib, .None, ""
		}
		record(&last_err, e)
	}
	diagnostic = last_diag()
	if diagnostic == "" {
		set_diag("ffmpeg: FFmpeg 9.x tuple not found in any search location")
		diagnostic = last_diag()
	}
	return nil, last_err, diagnostic
}
