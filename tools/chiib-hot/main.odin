package main

// chiib-hot — desktop hot-reload host for chiib apps.
//
// Owns shell.Shell, Wayland windows, Vulkan/Software backend, and the
// host_allocator. Compiles the target app package as a shared library
// (-build-mode:dll -define:CHIIB_HOT=true -o:minimal by default), keeps
// two DLL slots (current + previous-good) for lossless rollback on
// compile/init failure, migrates hot.keep globals by field name, and
// serves framed JSON IPC over loopback TCP (127.0.0.1:0 + session token
// written to a discovery JSON file).

import "base:runtime"
import "core:dynlib"
import "core:encoding/json"
import "core:fmt"
import "core:log"
import "core:mem"
import "core:net"
import "core:os"
import "core:path/filepath"
import "core:strings"
import "core:sync"
import "core:thread"
import "core:time"
import ui "chiib:ui"
import sh "chiib:shell"
import hot "chiib:hot"
import ins "chiib:inspect"
import remote "chiib:inspect/remote"
import vk_backend "chiib:backends/vulkan"

Kept_Entry :: struct {
	name: string,
	ptr:  rawptr,
	ti:   ^runtime.Type_Info,
}

Dll_Slot :: struct {
	loaded:     bool,
	generation: u64,
	so_path:    string,
	lib:        dynlib.Library,
	fn_init:    hot.Init_Proc,
	fn_frame:   hot.Frame_Proc,
	fn_close:   hot.Close_Proc,
	fn_shut:      hot.Shutdown_Proc,
	logger:       log.Logger,
	kept:         [dynamic]Kept_Entry,
}

Ipc_Req :: struct {
	token: string `json:"token"`,
	cmd:   string `json:"cmd"`,
	so:    string `json:"so"`,
	mode:  string `json:"mode"`,
}

Host :: struct {
	allocator:       mem.Allocator,
	shell:           sh.Shell,
	shell_handle:    sh.Shell_Handle,
	app_dir:         string,
	app_is_so:       bool,
	tmp_dir:         string,
	extra_flags:     [dynamic]string,

	slots:           [2]Dll_Slot,
	active:          int, // 0 or 1; -1 when none loaded
	init_slot:       int, // slot index currently inside fn_init (-1 otherwise)
	default_logger:  log.Logger,
	next_gen:        u64,
	reloads:         u64,
	last_build_ms:   f64,
	last_swap_ms:    f64,
	last_stats:      hot.Migrate_Stats,
	last_error:      string,
	last_status:     string,
	failed_in_call:  bool,
	fail_msg:        string,

	// Frame timing telemetry (exposed via hot.status() and chiib-rpc hot stats)
	frame_hist:        [64]f32,
	frame_hist_len:    int,
	last_frame_t:      time.Time,
	last_fps:          f32,
	last_frame_ms:     f32,

	// Built-in inspector (F12 / Ctrl+Shift+C / Ctrl+Shift+F / chiib-rpc hot inspect)
	inspector:         ins.Controller,
	inspect_handles:   [dynamic]ins.State_Handle,
	inspect_log_data:  ins.Logger_Data,

	remote_srv:        remote.Server,
	remote_started:    bool,

	// IPC state (loopback TCP acceptor thread -> main thread handoff)
	pid:             int,
	port:            int,
	token:           string,
	disc_path:       string,
	listener:        net.TCP_Socket,
	ipc_stop:        bool,
	ipc_stop_flag:   u32,
	ipc_mu:          sync.Mutex,
	ipc_cond:        sync.Cond,
	ipc_has_req:     bool,
	ipc_req:         Ipc_Req,
	ipc_reply:       string,
	ipc_done:        bool,
}

@(private = "file")
default_font_path :: proc() -> string {
	candidates := [?]string{
		"/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf",
		"/usr/share/fonts/TTF/DejaVuSans.ttf",
		"/usr/share/fonts/dejavu-sans-fonts/DejaVuSans.ttf",
		"/usr/share/fonts/noto/NotoSans-Regular.ttf",
		"/usr/share/fonts/truetype/liberation/LiberationSans-Regular.ttf",
	}
	for c in candidates {
		if os.exists(c) { return c }
	}
	return ""
}

@(private = "file")
host_effective_logger :: proc(h: ^Host) -> log.Logger {
	if h == nil { return {} }
	if h.active >= 0 && h.active < len(h.slots) && h.slots[h.active].loaded {
		l := h.slots[h.active].logger
		if l.procedure != nil { return l }
	}
	return h.default_logger
}

@(private = "file")
host_sync_logger :: proc(h: ^Host) {
	if h == nil { return }
	h.shell.backend.logger = host_effective_logger(h)
}

@(private = "file")
host_set_logger_cb :: proc(user: rawptr, logger: log.Logger) {
	h := cast(^Host)user
	if h == nil { return }
	idx := h.init_slot >= 0 ? h.init_slot : h.active
	if idx < 0 || idx >= len(h.slots) || !h.slots[idx].loaded { return }
	h.slots[idx].logger = logger
	if idx == h.active {
		host_sync_logger(h)
	}
}

@(private = "file")
host_status_cb :: proc(user: rawptr) -> hot.Host_Status {
	h := cast(^Host)user
	if h == nil { return {} }
	gen := h.next_gen
	if h.active >= 0 && h.active < len(h.slots) && h.slots[h.active].loaded {
		gen = h.slots[h.active].generation
	}
	return hot.Host_Status{
		active        = true,
		generation    = gen,
		reloads       = h.reloads,
		last_build_ms = h.last_build_ms,
		last_swap_ms  = h.last_swap_ms,
		fps           = h.last_fps,
		frame_ms      = h.last_frame_ms,
		frame_history = h.frame_hist[:h.frame_hist_len],
		last_status   = h.last_status,
		last_error    = h.last_error,
	}
}

@(private = "file")
host_sync_inspector_state :: proc(h: ^Host) {
	if h == nil { return }
	for sh_h in h.inspect_handles {
		ins.inspect_state_unregister(&h.inspector, sh_h)
	}
	clear(&h.inspect_handles)
	if h.active >= 0 && h.active < len(h.slots) && h.slots[h.active].loaded {
		for k in h.slots[h.active].kept {
			if sh_h := ins.inspect_state_register_raw(&h.inspector, k.name, k.ptr, k.ti); sh_h != 0 {
				append(&h.inspect_handles, sh_h)
			}
		}
	}
}

@(private = "file")
slot_unload :: proc(h: ^Host, idx: int) {
	if idx < 0 || idx >= len(h.slots) { return }
	sl := &h.slots[idx]
	if !sl.loaded { return }
	// Detach slot logger, DLL extensions, and DLL state views before waiting/unloading
	// so no callback invokes a procedure pointer inside an unmapped DLL.
	sl.logger = {}
	ins.inspect_unregister_extensions_owner(&h.inspector, sl.generation)
	ins.inspect_clear_dll_views(&h.inspector)
	if idx == h.active {
		h.active = -1
		host_sync_inspector_state(h)
	}
	host_sync_logger(h)
	if h.shell.active_backend != .Software && h.shell.backend.device != nil {
		h.shell.backend.disp.DeviceWaitIdle(h.shell.backend.device)
	}
	_ = dynlib.unload_library(sl.lib)
	if len(sl.so_path) > 0 {
		_ = os.remove(sl.so_path)
		delete(sl.so_path, h.allocator)
	}
	for k in sl.kept { delete(k.name, h.allocator) }
	delete(sl.kept)
	sl^ = {}
}

@(private = "file")
host_keep_cb :: proc(user: rawptr, ptr: rawptr, ti: ^runtime.Type_Info, name: string) {
	h := cast(^Host)user
	if h == nil || ptr == nil || ti == nil || len(name) == 0 { return }
	target_idx := 1 - h.active
	if h.active < 0 { target_idx = 0 }
	dst_slot := &h.slots[target_idx]
	append(&dst_slot.kept, Kept_Entry{
		name = strings.clone(name, h.allocator),
		ptr  = ptr,
		ti   = ti,
	})
	// If a previous live slot kept a variable with the same name, migrate it now.
	if h.active >= 0 && h.slots[h.active].loaded {
		src_slot := &h.slots[h.active]
		for sk in src_slot.kept {
			if sk.name == name {
				hot.migrate_value(ptr, ti, sk.ptr, sk.ti, h.allocator, &h.last_stats)
				break
			}
		}
	}
}

@(private = "file")
host_open_window_cb :: proc(user: rawptr, title, app_id: cstring, width, height: i32) -> (sh.Window_Key, sh.Error) {
	host := cast(^Host)user
	if host == nil { return 0, .Display_Lost }
	return sh.shell_open_window(&host.shell, title, app_id, width, height)
}

@(private = "file")
host_fail_cb :: proc(user: rawptr, msg: string) {
	h := cast(^Host)user
	if h == nil { return }
	h.failed_in_call = true
	if len(h.fail_msg) > 0 { delete(h.fail_msg, h.allocator) }
	h.fail_msg = strings.clone(msg, h.allocator)
}

@(private = "file")
host_set_error :: proc(h: ^Host, msg: string) {
	if len(h.last_error) > 0 { delete(h.last_error, h.allocator) }
	h.last_error = strings.clone(msg, h.allocator)
	log.errorf("chiib-hot: %s", h.last_error)
}

@(private = "file")
host_clear_error :: proc(h: ^Host) {
	if len(h.last_error) > 0 {
		delete(h.last_error, h.allocator)
		h.last_error = ""
	}
}

@(private = "file")
build_app_so :: proc(h: ^Host, gen: u64) -> (so_path: string, build_ms: f64, err_out: string, ok: bool) {
	so_path = fmt.aprintf("%s/app_%d.so", h.tmp_dir, gen, allocator = h.allocator)
	cmd := make([dynamic]string, 0, 16, context.temp_allocator)
	append(&cmd, "odin", "build", h.app_dir, "-build-mode:dll", "-define:CHIIB_HOT=true")
	when ui.CHIIB_INSPECT {
		append(&cmd, "-define:CHIIB_INSPECT=true")
	}
	has_opt := false
	for f in h.extra_flags {
		if strings.has_prefix(f, "-o:") { has_opt = true }
	}
	if !has_opt {
		append(&cmd, "-o:minimal")
	}
	out_arg := fmt.aprintf("-out:%s", so_path, allocator = context.temp_allocator)
	append(&cmd, out_arg)
	for f in h.extra_flags {
		append(&cmd, f)
	}

	t0 := time.now()
	state, stdout, stderr, perr := os.process_exec(os.Process_Desc{command = cmd[:]}, context.temp_allocator)
	build_ms = time.duration_milliseconds(time.diff(t0, time.now()))
	if perr != nil || state.exit_code != 0 {
		delete(so_path, h.allocator)
		msg := string(stderr)
		if len(msg) == 0 { msg = string(stdout) }
		if len(msg) == 0 { msg = fmt.aprintf("odin build failed (exit %d)", state.exit_code, allocator = context.temp_allocator) }
		return "", build_ms, strings.trim_space(msg), false
	}
	return so_path, build_ms, "", true
}

@(private = "file")
copy_prebuilt_so :: proc(h: ^Host, src_path: string, gen: u64) -> (so_path: string, err_out: string, ok: bool) {
	data, rerr := os.read_entire_file(src_path, context.temp_allocator)
	if rerr != nil {
		return "", fmt.aprintf("failed to read %s: %v", src_path, rerr, allocator = context.temp_allocator), false
	}
	dst := fmt.aprintf("%s/app_%d.so", h.tmp_dir, gen, allocator = h.allocator)
	if werr := os.write_entire_file(dst, data); werr != nil {
		delete(dst, h.allocator)
		return "", fmt.aprintf("failed to copy %s: %v", src_path, werr, allocator = context.temp_allocator), false
	}
	return dst, "", true
}

@(private = "file")
load_and_swap :: proc(h: ^Host, prebuilt_so: string = "") -> (ok: bool, err_msg: string) {
	gen := h.next_gen + 1
	so_path := ""
	build_ms: f64 = 0
	src_so := len(prebuilt_so) > 0 ? prebuilt_so : (h.app_is_so ? h.app_dir : "")
	if len(src_so) > 0 {
		cp, cerr, cok := copy_prebuilt_so(h, src_so, gen)
		if !cok {
			host_set_error(h, cerr)
			return false, h.last_error
		}
		so_path = cp
	} else {
		bp, bms, berr, bok := build_app_so(h, gen)
		build_ms = bms
		if !bok {
			host_set_error(h, berr)
			return false, h.last_error
		}
		so_path = bp
	}

	t_swap := time.now()
	lib, lok := dynlib.load_library(so_path)
	if !lok {
		err_s := fmt.aprintf("dynlib.load_library failed: %s", dynlib.last_error(), allocator = context.temp_allocator)
		host_set_error(h, err_s)
		_ = os.remove(so_path)
		delete(so_path, h.allocator)
		return false, h.last_error
	}

	sym_init, ok_init := dynlib.symbol_address(lib, "chiib_hot_init")
	sym_frame, ok_frame := dynlib.symbol_address(lib, "chiib_hot_frame")
	if !ok_init || !ok_frame {
		_ = dynlib.unload_library(lib)
		_ = os.remove(so_path)
		delete(so_path, h.allocator)
		host_set_error(h, "DLL missing required chiib_hot_init or chiib_hot_frame export")
		return false, h.last_error
	}
	sym_close, _ := dynlib.symbol_address(lib, "chiib_hot_close")
	sym_shut, _ := dynlib.symbol_address(lib, "chiib_hot_shutdown")

	target_idx := 1 - h.active
	if h.active < 0 { target_idx = 0 }
	if h.slots[target_idx].loaded {
		slot_unload(h, target_idx)
	}

	h.slots[target_idx] = Dll_Slot{
		loaded     = true,
		generation = gen,
		so_path    = so_path,
		lib        = lib,
		fn_init    = cast(hot.Init_Proc)sym_init,
		fn_frame   = cast(hot.Frame_Proc)sym_frame,
		fn_close   = cast(hot.Close_Proc)sym_close,
		fn_shut    = cast(hot.Shutdown_Proc)sym_shut,
		kept       = make([dynamic]Kept_Entry, 0, 8, h.allocator),
	}

	h.last_stats = {}
	h.failed_in_call = false
	api := hot.Host_Api{
		abi_version     = hot.HOT_ABI_VERSION,
		ui_ctx_size     = size_of(ui.Context),
		inspect_enabled = ui.CHIIB_INSPECT,
		shell           = &h.shell,
		host_allocator = h.allocator,
		keep_user      = h,
		keep           = host_keep_cb,
		fail_user      = h,
		fail           = host_fail_cb,
		open_window    = host_open_window_cb,
		set_logger     = host_set_logger_cb,
		status         = host_status_cb,
		generation     = gen,
		inspector      = &h.inspector,
		remote_server  = h.remote_started ? &h.remote_srv : nil,
		default_logger = h.default_logger,
	}

	h.init_slot = target_idx
	init_ok := h.slots[target_idx].fn_init(&api)
	h.init_slot = -1
	if !init_ok || h.failed_in_call {
		msg := len(h.fail_msg) > 0 ? h.fail_msg : "chiib_hot_init returned false"
		host_set_error(h, msg)
		slot_unload(h, target_idx)
		return false, h.last_error
	}

	if h.active >= 0 && h.slots[h.active].loaded && h.slots[h.active].fn_shut != nil {
		h.slots[h.active].fn_shut()
	}

	h.active = target_idx
	host_sync_logger(h)
	host_sync_inspector_state(h)
	h.next_gen = gen
	if gen > 1 { h.reloads += 1 }
	h.last_build_ms = build_ms
	h.last_swap_ms = time.duration_milliseconds(time.diff(t_swap, time.now()))
	host_clear_error(h)
	if len(h.last_status) > 0 { delete(h.last_status, h.allocator) }
	h.last_status = fmt.aprintf(
		"gen %d · %.0f ms build · %.1f ms swap",
		gen, h.last_build_ms, h.last_swap_ms,
		allocator = h.allocator,
	)
	if gen > 1 {
		log.infof("chiib-hot: reloaded (%s)", h.last_status)
	}
	sh.shell_mark_all_dirty(&h.shell)
	return true, ""
}

@(private = "file")
host_rollback :: proc(h: ^Host) -> (ok: bool, err_msg: string) {
	if h.active < 0 { return false, "no active DLL" }
	prev := 1 - h.active
	if !h.slots[prev].loaded { return false, "no previous-good DLL loaded" }
	if h.slots[h.active].fn_shut != nil {
		h.slots[h.active].fn_shut()
	}
	h.active = prev
	host_sync_logger(h)
	host_sync_inspector_state(h)
	host_clear_error(h)
	if len(h.last_status) > 0 { delete(h.last_status, h.allocator) }
	h.last_status = fmt.aprintf("rolled back to gen %d", h.slots[prev].generation, allocator = h.allocator)
	sh.shell_mark_all_dirty(&h.shell)
	return true, ""
}

@(private = "file")
host_reset_state :: proc(h: ^Host) -> (ok: bool, err_msg: string) {
	if h.active < 0 || !h.slots[h.active].loaded { return false, "no active DLL" }
	sl := &h.slots[h.active]
	if sl.fn_shut != nil { sl.fn_shut() }
	sl.logger = {}
	host_sync_logger(h)
	for k in sl.kept { delete(k.name, h.allocator) }
	clear(&sl.kept)
	saved_active := h.active
	h.active = -1 // prevent migrating old state into itself
	h.failed_in_call = false
	api := hot.Host_Api{
		abi_version     = hot.HOT_ABI_VERSION,
		ui_ctx_size     = size_of(ui.Context),
		inspect_enabled = ui.CHIIB_INSPECT,
		shell           = &h.shell,
		host_allocator = h.allocator,
		keep_user      = h,
		keep           = host_keep_cb,
		fail_user      = h,
		fail           = host_fail_cb,
		open_window    = host_open_window_cb,
		set_logger     = host_set_logger_cb,
		status         = host_status_cb,
		generation     = sl.generation,
		inspector      = &h.inspector,
		remote_server  = h.remote_started ? &h.remote_srv : nil,
		default_logger = h.default_logger,
	}
	h.init_slot = saved_active
	init_ok := sl.fn_init(&api)
	h.init_slot = -1
	h.active = saved_active
	host_sync_logger(h)
	host_sync_inspector_state(h)
	if !init_ok || h.failed_in_call {
		return false, len(h.fail_msg) > 0 ? h.fail_msg : "reset-state init failed"
	}
	sh.shell_mark_all_dirty(&h.shell)
	return true, ""
}

@(private = "file")
host_remote_wake :: proc(user: rawptr) {
	h := cast(^Host)user
	if h != nil { sh.handle_request_frame(h.shell_handle) }
}

@(private = "file")
host_remote_tick :: proc(ctx: ^ui.Context, user: rawptr) {
	h := cast(^Host)user
	if h != nil && h.remote_started {
		_ = remote.server_poll(&h.remote_srv, ctx, &h.inspector, &h.inspector.log_ring)
	}
}

@(private = "file")
host_build_trampoline :: proc(s: ^sh.Shell, key: sh.Window_Key, ctx: ^ui.Context, user: rawptr) {
	h := cast(^Host)user
	if h == nil || h.active < 0 || !h.slots[h.active].loaded { return }
	now := time.now()
	if h.last_frame_t._nsec != 0 {
		dt_ms := f32(time.duration_milliseconds(time.diff(h.last_frame_t, now)))
		if dt_ms > 0.01 && dt_ms < 2000 {
			h.last_frame_ms = dt_ms
			h.last_fps = 1000.0 / dt_ms
			if h.frame_hist_len < len(h.frame_hist) {
				h.frame_hist[h.frame_hist_len] = dt_ms
				h.frame_hist_len += 1
			} else {
				copy(h.frame_hist[:len(h.frame_hist)-1], h.frame_hist[1:])
				h.frame_hist[len(h.frame_hist)-1] = dt_ms
			}
		}
	}
	h.last_frame_t = now
	h.failed_in_call = false
	h.slots[h.active].fn_frame(s, key, ctx)
	if h.failed_in_call {
		msg := len(h.fail_msg) > 0 ? h.fail_msg : "hot.fail during frame"
		host_set_error(h, msg)
		_, _ = host_rollback(h)
	}
}

@(private = "file")
host_close_trampoline :: proc(s: ^sh.Shell, key: sh.Window_Key, user: rawptr) -> sh.Close_Action {
	h := cast(^Host)user
	if h == nil || h.active < 0 || !h.slots[h.active].loaded || h.slots[h.active].fn_close == nil {
		return .Close
	}
	// When the UI is frozen/replaying, unfreeze first so the app's close
	// callback (including any confirmation dialog if it vetoes) runs normally.
	if h.inspector.frozen || h.inspector.scrub_index >= 0 {
		h.inspector.frozen = false
		h.inspector.scrub_index = -1
		h.inspector.playing = false
		sh.shell_mark_all_dirty(s)
	}
	return h.slots[h.active].fn_close(s, key) ? .Close : .Dismiss
}

@(private = "file")
handle_ipc_command :: proc(h: ^Host, req: Ipc_Req) -> string {
	switch req.cmd {
	case "reload":
		ok, err_msg := load_and_swap(h, req.so)
		if !ok {
			Resp_Err :: struct { ok: bool, error: string }
			b, _ := json.marshal(Resp_Err{ok = false, error = err_msg}, {}, h.allocator)
			return string(b)
		}
		Resp_Reload :: struct {
			ok:            bool,
			generation:    u64,
			reloads:       u64,
			build_ms:      f64,
			swap_ms:       f64,
			fields_copied: u32,
			fields_reset:  u32,
		}
		b, _ := json.marshal(Resp_Reload{
			ok            = true,
			generation    = h.slots[h.active].generation,
			reloads       = h.reloads,
			build_ms      = h.last_build_ms,
			swap_ms       = h.last_swap_ms,
			fields_copied = h.last_stats.fields_copied,
			fields_reset  = h.last_stats.fields_reset,
		}, {}, h.allocator)
		return string(b)

	case "rollback":
		ok, err_msg := host_rollback(h)
		if !ok {
			Resp_Err :: struct { ok: bool, error: string }
			b, _ := json.marshal(Resp_Err{ok = false, error = err_msg}, {}, h.allocator)
			return string(b)
		}
		Resp_Ok :: struct { ok: bool, generation: u64 }
		b, _ := json.marshal(Resp_Ok{ok = true, generation = h.slots[h.active].generation}, {}, h.allocator)
		return string(b)

	case "reset-state":
		ok, err_msg := host_reset_state(h)
		if !ok {
			Resp_Err :: struct { ok: bool, error: string }
			b, _ := json.marshal(Resp_Err{ok = false, error = err_msg}, {}, h.allocator)
			return string(b)
		}
		return strings.clone(`{"ok":true}`, h.allocator)

	case "info":
		gen := h.active >= 0 ? h.slots[h.active].generation : u64(0)
		Resp_Info :: struct {
			ok:            bool,
			pid:           int,
			port:          int,
			generation:    u64,
			reloads:       u64,
			status:        string,
			error:         string,
			last_build_ms: f64,
			last_swap_ms:  f64,
			fields_reset:  u32,
		}
		b, _ := json.marshal(Resp_Info{
			ok            = true,
			pid           = h.pid,
			port          = h.port,
			generation    = gen,
			reloads       = h.reloads,
			status        = h.last_status,
			error         = h.last_error,
			last_build_ms = h.last_build_ms,
			last_swap_ms  = h.last_swap_ms,
			fields_reset  = h.last_stats.fields_reset,
		}, {}, h.allocator)
		return string(b)

	case "stats":
		bk := &h.shell.backend
		Resp_Stats :: struct {
			ok:             bool,
			frame_no:       u64,
			fps:            f32,
			frame_ms:       f32,
			frames_partial: u64,
			frames_full:    u64,
			frames_skipped: u64,
			tess_hits:      u64,
			tess_misses:    u64,
			backend_errors: u64,
			windows:        u32,
		}
		b, _ := json.marshal(Resp_Stats{
			ok             = true,
			frame_no       = h.shell.frame_clock,
			fps            = h.last_fps,
			frame_ms       = h.last_frame_ms,
			frames_partial = bk.frames_partial,
			frames_full    = bk.frames_full,
			frames_skipped = bk.frames_skipped,
			tess_hits      = bk.tess_cache.hits,
			tess_misses    = bk.tess_cache.misses,
			backend_errors = bk.errors,
			windows        = sh.handle_window_count(h.shell_handle),
		}, {}, h.allocator)
		return string(b)

	case "inspect":
		switch req.mode {
		case "on":
			h.inspector.open = true
		case "off":
			h.inspector.open = false
			h.inspector.frozen = false
			h.inspector.pick_armed = false
		case "toggle", "":
			h.inspector.open = !h.inspector.open
			if !h.inspector.open {
				h.inspector.frozen = false
				h.inspector.pick_armed = false
			}
		case "freeze":
			h.inspector.open = true
			h.inspector.frozen = true
		case "unfreeze":
			h.inspector.frozen = false
			h.inspector.scrub_index = -1
			h.inspector.playing = false
		case "pick":
			h.inspector.open = true
			h.inspector.pick_armed = !h.inspector.pick_armed
		case "capture":
			h.inspector.capture.enabled = !h.inspector.capture.enabled
		}
		h.inspector.overlay_dirty = true
		sh.shell_mark_all_dirty(&h.shell)
		Resp_Ins :: struct { ok: bool, open: bool, frozen: bool, pick_armed: bool, capture: bool }
		b, _ := json.marshal(Resp_Ins{
			ok         = true,
			open       = h.inspector.open,
			frozen     = h.inspector.frozen,
			pick_armed = h.inspector.pick_armed,
			capture    = h.inspector.capture.enabled,
		}, {}, h.allocator)
		return string(b)

	case "wake":
		sh.shell_mark_all_dirty(&h.shell)
		return strings.clone(`{"ok":true}`, h.allocator)

	case "quit":
		sh.shell_quit(&h.shell)
		return strings.clone(`{"ok":true}`, h.allocator)
	}
	return strings.clone(`{"ok":false,"error":"unknown command"}`, h.allocator)
}

@(private = "file")
ipc_acceptor_proc :: proc(h: ^Host) {
	for {
		if sync.atomic_load(&h.ipc_stop_flag) != 0 { break }
		cli, _, aerr := net.accept_tcp(h.listener)
		if aerr != nil {
			if sync.atomic_load(&h.ipc_stop_flag) != 0 { break }
			continue
		}
		if sync.atomic_load(&h.ipc_stop_flag) != 0 {
			net.close(cli)
			break
		}
		req_bytes, rok := hot.ipc_recv_json(cli, context.allocator)
		if !rok {
			net.close(cli)
			continue
		}
		req: Ipc_Req
		uerr := json.unmarshal(req_bytes, &req, allocator = context.allocator)
		delete(req_bytes)
		if uerr != nil || req.token != h.token {
			_ = hot.ipc_send_json(cli, transmute([]u8)string(`{"ok":false,"error":"unauthorized or invalid json"}`))
			delete(req.token); delete(req.cmd); delete(req.so); delete(req.mode)
			net.close(cli)
			continue
		}

		sync.mutex_lock(&h.ipc_mu)
		h.ipc_req = req
		h.ipc_done = false
		h.ipc_has_req = true
		sh.handle_request_frame(h.shell_handle)
		for !h.ipc_done && !h.ipc_stop {
			sync.cond_wait(&h.ipc_cond, &h.ipc_mu)
		}
		reply := h.ipc_reply
		h.ipc_reply = ""
		sync.mutex_unlock(&h.ipc_mu)

		if len(reply) > 0 {
			_ = hot.ipc_send_json(cli, transmute([]u8)reply)
			delete(reply, h.allocator)
		}
		delete(req.token); delete(req.cmd); delete(req.so); delete(req.mode)
		net.close(cli)
	}
}

main :: proc() {
	args := os.args[1:]
	if len(args) == 0 {
		fmt.eprintln("usage: chiib-hot <app_pkg_dir | app.so> [--font <path>] [--software] [-- <extra odin flags>]")
		os.exit(2)
	}

	h: Host
	h.allocator = context.allocator
	h.active = -1
	h.init_slot = -1
	h.default_logger = context.logger
	font_path := default_font_path()
	backend_pref := sh.Backend_Preference.Auto

	i := 0
	for i < len(args) {
		a := args[i]
		if a == "--" {
			for j in i + 1 ..< len(args) {
				append(&h.extra_flags, args[j])
			}
			break
		} else if a == "--font" && i + 1 < len(args) {
			font_path = args[i + 1]
			i += 2
		} else if a == "--software" {
			backend_pref = .Software
			i += 1
		} else if len(h.app_dir) == 0 {
			h.app_dir = a
			i += 1
		} else {
			i += 1
		}
	}
	if len(h.app_dir) == 0 {
		fmt.eprintln("chiib-hot: missing <app_pkg_dir | app.so>")
		os.exit(2)
	}
	h.app_is_so = strings.has_suffix(h.app_dir, ".so") || strings.has_suffix(h.app_dir, ".dylib")

	h.pid = os.get_pid()
	h.tmp_dir = fmt.aprintf("/tmp/chiib-hot-%d", h.pid, allocator = h.allocator)
	_ = os.make_directory(h.tmp_dir)
	defer {
		_ = os.remove(h.tmp_dir)
		delete(h.tmp_dir, h.allocator)
		delete(h.extra_flags)
		if len(h.last_error) > 0 { delete(h.last_error, h.allocator) }
		if len(h.last_status) > 0 { delete(h.last_status, h.allocator) }
		if len(h.fail_msg) > 0 { delete(h.fail_msg, h.allocator) }
	}

	cfg := sh.Shell_Config{
		backend = backend_pref,
	}
	when !ui.CHIIB_INSPECT {
		fmt.eprintln("chiib-hot: built without -define:CHIIB_INSPECT=true; inspector debug names/profile/capture are disabled")
	}
	if serr := sh.shell_init_with_config(&h.shell, h.allocator, font_path, cfg); serr != .None {
		fmt.eprintf("chiib-hot: shell_init failed: %v\n", serr)
		os.exit(1)
	}
	defer sh.shell_deinit(&h.shell)
	h.shell_handle = sh.shell_handle(&h.shell)

	ins.inspect_init(&h.inspector, allocator = h.allocator)
	ins.inspect_attach(&h.inspector, &h.shell)
	h.default_logger = ins.inspect_logger(&h.inspect_log_data, &h.inspector, "app", h.default_logger)
	context.logger = h.default_logger
	if remote.server_start(&h.remote_srv, {
		app_name = filepath.base(h.app_dir),
		port = 0,
		dev_mode = true,
		wake = host_remote_wake,
		wake_user = &h,
	}, h.allocator) {
		h.remote_started = true
		ins.inspect_set_tick_callback(&h.inspector, host_remote_tick, &h)
	}
	defer if h.remote_started { remote.server_stop(&h.remote_srv) }
	host_sync_logger(&h)
	defer {
		delete(h.inspect_handles)
		ins.inspect_destroy(&h.inspector)
	}
	// Unload DLL slots BEFORE inspect_destroy and shell_deinit (LIFO defer order)
	// so vkDeviceWaitIdle and inspect_clear_dll_views run while both are alive.
	defer {
		slot_unload(&h, 0)
		slot_unload(&h, 1)
	}

	// Start loopback TCP IPC server on ephemeral port.
	ep := net.Endpoint{address = net.IP4_Loopback, port = 0}
	listener, lerr := net.listen_tcp(ep)
	if lerr != nil {
		fmt.eprintf("chiib-hot: listen_tcp failed: %v\n", lerr)
		os.exit(1)
	}
	h.listener = listener
	bound_ep, _ := net.bound_endpoint(listener)
	h.port = bound_ep.port
	h.token = hot.ipc_generate_token(h.allocator)
	h.disc_path = hot.ipc_discovery_path(h.pid, h.allocator)
	_ = hot.ipc_write_discovery(h.disc_path, hot.Ipc_Discovery{
		pid   = h.pid,
		port  = h.port,
		token = h.token,
		app   = h.app_dir,
	})
	defer {
		hot.ipc_remove_discovery(h.disc_path)
		delete(h.disc_path, h.allocator)
		delete(h.token, h.allocator)
	}

	ipc_th := thread.create_and_start_with_poly_data(&h, ipc_acceptor_proc)
	defer {
		sync.atomic_store(&h.ipc_stop_flag, u32(1))
		sync.mutex_lock(&h.ipc_mu)
		h.ipc_stop = true
		sync.cond_broadcast(&h.ipc_cond)
		sync.mutex_unlock(&h.ipc_mu)
		// On Linux, closing a listening socket from another thread does not
		// reliably unblock accept(); dial loopback once to wake ipc_acceptor_proc.
		wake_ep := net.Endpoint{address = net.IP4_Loopback, port = h.port}
		if wake_sock, derr := net.dial_tcp(wake_ep); derr == nil {
			net.close(wake_sock)
		}
		net.close(h.listener)
		thread.join(ipc_th)
		thread.destroy(ipc_th)
	}

	fmt.printf("chiib-hot: pid=%d port=127.0.0.1:%d app=%s\n", h.pid, h.port, h.app_dir)

	if ok, err_msg := load_and_swap(&h); !ok {
		fmt.eprintf("chiib-hot: initial build failed:\n%s\n", err_msg)
		os.exit(1)
	}

	start := time.now()
	for {
		// Service any pending IPC command cleanly between frames.
		sync.mutex_lock(&h.ipc_mu)
		if h.ipc_has_req {
			req := h.ipc_req
			h.ipc_has_req = false
			sync.mutex_unlock(&h.ipc_mu)

			reply := handle_ipc_command(&h, req)

			sync.mutex_lock(&h.ipc_mu)
			h.ipc_reply = reply
			h.ipc_done = true
			sync.cond_signal(&h.ipc_cond)
			sync.mutex_unlock(&h.ipc_mu)
		} else {
			sync.mutex_unlock(&h.ipc_mu)
		}

		context.logger = host_effective_logger(&h)
		running, terr := sh.shell_tick_multi(
			&h.shell,
			start,
			&h,
			host_build_trampoline,
			host_close_trampoline,
			nil,
		)
		if terr != .None {
			fmt.eprintf("chiib-hot: shell error: %v\n", terr)
			break
		}
		free_all(context.temp_allocator)
		if !running { break }
	}
}
