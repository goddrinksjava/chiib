package hot

// Host/DLL hot-reload contract.
//
// Apps import chiib:hot and call hot.keep(&state, "state") during init.
// When built without -define:CHIIB_HOT=true, all app-side helpers compile
// down to no-ops with zero runtime overhead.

import "base:runtime"
import "core:log"
import "core:mem"
import ui "chiib:ui"
import sh "chiib:shell"
import vk_backend "chiib:backends/vulkan"
import vk "vendor:vulkan"

// HOT_ABI_VERSION guards host/DLL layout compatibility alongside ui_ctx_size.
HOT_ABI_VERSION :: u32(8)

// Keep_Proc registers one app global for cross-reload RTTI migration.
Keep_Proc :: #type proc(user: rawptr, ptr: rawptr, ti: ^runtime.Type_Info, name: string)

// Fail_Proc cooperatively reports a recoverable init/frame error to the host
// so it can roll back to the previous-good DLL and report the error.
Fail_Proc :: #type proc(user: rawptr, msg: string)

// Open_Window_Proc opens a window inside the host's Shell so Wayland/libdecor
// listeners always live in the host binary (never dangling on DLL unload).
Open_Window_Proc :: #type proc(user: rawptr, title, app_id: cstring, width, height: i32) -> (sh.Window_Key, sh.Error)

// Set_Logger_Proc installs a core:log.Logger on the host for the currently
// loaded DLL slot. The host clears it before unloading the DLL so no stale
// procedure pointer can be invoked across reloads.
Set_Logger_Proc :: #type proc(user: rawptr, logger: log.Logger)

// Host_Status exposes chiib-hot's reload and frame timing telemetry to an app
// DLL so the app can render its own diagnostics panel or status bar.
Host_Status :: struct {
	active:        bool,
	generation:    u64,
	reloads:       u64,
	last_build_ms: f64,
	last_swap_ms:  f64,
	fps:           f32,
	frame_ms:      f32,
	frame_history: []f32,
	last_status:   string,
	last_error:    string,
}

// Status_Proc returns the host's current reload and frame telemetry snapshot.
Status_Proc :: #type proc(user: rawptr) -> Host_Status

// Host_Api is passed from chiib-hot into each loaded app DLL's chiib_hot_init.
Host_Api :: struct {
	abi_version:     u32,
	ui_ctx_size:     int,
	inspect_enabled: bool, // host was built with -define:CHIIB_INSPECT=true
	shell:           ^sh.Shell,
	host_allocator: mem.Allocator,
	keep_user:      rawptr,
	keep:           Keep_Proc,
	fail_user:      rawptr,
	fail:           Fail_Proc,
	open_window:    Open_Window_Proc,
	set_logger:     Set_Logger_Proc,
	status:         Status_Proc,
	generation:     u64,
	inspector:      rawptr,     // ^inspect.Controller owned by chiib-hot (nil when unavailable)
	remote_server:  rawptr,     // ^inspect/remote.Server owned by chiib-hot (nil in standalone builds)
	default_logger: log.Logger, // host logger routing into inspector Logs + console
}

// Exported DLL entry-point signatures resolved by chiib-hot.
Init_Proc :: #type proc(api: ^Host_Api) -> bool
Frame_Proc :: #type proc(s: ^sh.Shell, key: sh.Window_Key, ctx: ^ui.Context)
Close_Proc :: #type proc(s: ^sh.Shell, key: sh.Window_Key) -> bool
Shutdown_Proc :: #type proc()

@(private = "file")
active_api: ^Host_Api

// bind stores `api` for subsequent hot.keep / hot.fail / hot.allocator calls
// inside the loaded DLL. No-op when CHIIB_HOT is false.
bind :: proc(api: ^Host_Api) {
	when #config(CHIIB_HOT, false) {
		active_api = api
	}
}

// check_abi verifies that the host and DLL agree on HOT_ABI_VERSION and
// size_of(ui.Context).
check_abi :: proc(api: ^Host_Api) -> bool {
	if api == nil { return false }
	return api.abi_version == HOT_ABI_VERSION && api.ui_ctx_size == size_of(ui.Context)
}

// inspect_config_matches reports whether the host and DLL were compiled with
// the same CHIIB_INSPECT flag (mismatches are safe for ABI layout but would
// otherwise silently omit DLL debug names/profile spans).
inspect_config_matches :: proc(api: ^Host_Api) -> bool {
	if api == nil { return false }
	return api.inspect_enabled == ui.CHIIB_INSPECT
}

// keep registers `ptr` under `name` so chiib-hot migrates its fields by name
// across DLL reloads. No-op when CHIIB_HOT is false or no host is bound.
keep :: proc(ptr: ^$T, name: string) {
	when #config(CHIIB_HOT, false) {
		if active_api != nil && active_api.keep != nil {
			active_api.keep(active_api.keep_user, ptr, type_info_of(T), name)
		}
	}
}

// fail cooperatively reports a recoverable error to chiib-hot, triggering
// rollback to the previous-good DLL. No-op when CHIIB_HOT is false.
fail :: proc(msg: string) {
	when #config(CHIIB_HOT, false) {
		if active_api != nil && active_api.fail != nil {
			active_api.fail(active_api.fail_user, msg)
		}
	}
}

// allocator returns the host-owned allocator when running under chiib-hot
// (so dynamic arrays and maps survive old DLL unloads), or context.allocator
// in standalone builds.
allocator :: proc() -> mem.Allocator {
	when #config(CHIIB_HOT, false) {
		if active_api != nil && active_api.host_allocator.procedure != nil {
			return active_api.host_allocator
		}
	}
	return context.allocator
}

// open_window opens a window via the host's Shell (when CHIIB_HOT is true)
// so OS listener callbacks always reside in the host binary.
open_window :: proc(title, app_id: cstring, width, height: i32) -> (sh.Window_Key, sh.Error) {
	when #config(CHIIB_HOT, false) {
		if active_api != nil && active_api.open_window != nil {
			return active_api.open_window(active_api.keep_user, title, app_id, width, height)
		}
	}
	return 0, .Display_Lost
}

// set_logger registers `logger` with chiib-hot for the current DLL slot so
// host/shell/vulkan logs route to the app's logger while this slot is active.
// In standalone builds (CHIIB_HOT == false), this is a no-op.
set_logger :: proc(logger: log.Logger) {
	when #config(CHIIB_HOT, false) {
		if active_api != nil && active_api.set_logger != nil {
			active_api.set_logger(active_api.keep_user, logger)
		}
	}
}

// status returns chiib-hot's current reload and frame telemetry snapshot
// (zero value with active == false in standalone builds).
status :: proc() -> Host_Status {
	when #config(CHIIB_HOT, false) {
		if active_api != nil && active_api.status != nil {
			return active_api.status(active_api.keep_user)
		}
	}
	return {}
}

// generation returns the current reload generation (0 in standalone builds).
generation :: proc() -> u64 {
	when #config(CHIIB_HOT, false) {
		if active_api != nil { return active_api.generation }
	}
	return 0
}

// inspector returns an opaque pointer to chiib-hot's built-in inspect.Controller
// (nil in standalone builds). Prefer `inspect.inspect_from_hot()`.
inspector :: proc() -> rawptr {
	when #config(CHIIB_HOT, false) {
		if active_api != nil { return active_api.inspector }
	}
	return nil
}

// remote_server returns an opaque pointer to chiib-hot's remote inspector
// Server (nil in standalone builds).
remote_server :: proc() -> rawptr {
	when #config(CHIIB_HOT, false) {
		if active_api != nil { return active_api.remote_server }
	}
	return nil
}

// default_logger returns chiib-hot's default core:log.Logger (routes to inspector
// Logs + console), or a zero Logger in standalone builds.
default_logger :: proc() -> log.Logger {
	when #config(CHIIB_HOT, false) {
		if active_api != nil { return active_api.default_logger }
	}
	return {}
}

// hydrate_vulkan reloads vendor:vulkan global proc pointers inside a hot DLL
// from the host Backend's live instance and device so custom Gpu_Canvas code
// can invoke vk.* directly.
hydrate_vulkan :: proc(b: ^vk_backend.Backend) {
	when #config(CHIIB_HOT, false) {
		if b == nil { return }
		if b.disp.GetInstanceProcAddr != nil && b.instance != nil {
			vk.load_proc_addresses_global(rawptr(b.disp.GetInstanceProcAddr))
			vk.load_proc_addresses_instance(b.instance)
		}
		if b.device != nil {
			vk.load_proc_addresses_device(b.device)
		}
	}
}
