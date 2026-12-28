package luau

// App-level Luau runtime installer: owns Runtime and primary-script metadata,
// exposes typed service accessors, and tears down through chiib:app hooks.

import "core:log"
import "core:mem"
import app "chiib:app"
import http "chiib:http"
import plug "chiib:plugin"
import ui "chiib:ui"

// Log_Handler receives chiib.log/print output with the app context.
Log_Handler :: proc(a: ^app.Context, module_name, message: string)

// Script_Options configures the optional initial Luau module loaded during
// install. `policy` is enforced per module.
Script_Options :: struct {
	name:   string, // default "app.luau" when installed with a script
	source: string,
	policy: plug.Policy,
}

// Install_Options configures luau.install.
Install_Options :: struct {
	max_memory_bytes:        u64,
	default_frame_budget_us: u32,
	plugins:                 ^plug.Registry, // default: app plugin.Registry service
	http_client:             ^http.Client,
	resolve_image:           Image_Resolve_Proc,
	image_user:              rawptr,
	on_log:                  Log_Handler,
	script:                  Script_Options,
	allocator:               mem.Allocator, // default: app.Context.allocator
}

@(private = "package")
Install_Data :: struct {
	app:         ^app.Context,
	rt:          ^Runtime,
	on_log:      Log_Handler,
	allocator:   mem.Allocator,
	primary_id:       Module_Id,
	has_primary:      bool,
	remote_installed: bool,
}

@(private = "file")
log_trampoline :: proc(module_name, message: string, user: rawptr) {
	data := cast(^Install_Data)user
	if data == nil || data.on_log == nil || data.app == nil { return }
	data.on_log(data.app, module_name, message)
}

@(private = "file")
destroy_app :: proc(a: ^app.Context, user: rawptr) {
	_ = a
	data := cast(^Install_Data)user
	if data == nil { return }
	if data.rt != nil {
		destroy(data.rt)
		free(data.rt, data.allocator)
		data.rt = nil
	}
	free(data, data.allocator)
}

@(private = "package")
install_data :: proc(a: ^app.Context) -> ^Install_Data {
	return app.service_get(a, Install_Data)
}

// install creates a Runtime service on `a` using the app plugin.Registry and
// optional initial script, registers teardown on app shutdown, and returns the
// installed runtime (nil on init failure).
install :: proc(a: ^app.Context, opts: Install_Options = {}) -> ^Runtime {
	if a == nil { return nil }
	if existing := app.service_get(a, Runtime); existing != nil { return existing }
	alloc := opts.allocator.procedure != nil ? opts.allocator : a.allocator
	plugins := opts.plugins
	if plugins == nil { plugins = app.service_get(a, plug.Registry) }

	rt := new(Runtime, alloc)
	data := new(Install_Data, alloc)
	data^ = Install_Data{app = a, rt = rt, on_log = opts.on_log, allocator = alloc}

	if !init(rt, {
		max_memory_bytes        = opts.max_memory_bytes,
		default_frame_budget_us = opts.default_frame_budget_us,
		plugins                 = plugins,
		http_client             = opts.http_client,
		on_log                  = log_trampoline,
		log_user                = data,
		resolve_image           = opts.resolve_image,
		image_user              = opts.image_user,
	}, alloc) {
		free(rt, alloc)
		free(data, alloc)
		log.error("luau.install: runtime init failed")
		return nil
	}

	app.service_set(a, rt)
	app.service_set(a, data)
	app.on_deinit(a, destroy_app, data)

	name := len(opts.script.name) > 0 ? opts.script.name : "app.luau"
	if len(opts.script.source) > 0 {
		if _, err := load_script(a, name, opts.script.source, opts.script.policy); err.kind != .None {
			log.errorf("luau.install: load %s failed: %s", name, err.message)
		}
	}
	return rt
}

// runtime returns the installed Runtime service (nil when luau.install was not
// called).
runtime :: proc(a: ^app.Context) -> ^Runtime {
	return app.service_get(a, Runtime)
}

// load_script loads a Luau module on the installed runtime and records it as
// the primary module when none is set yet.
load_script :: proc(
	a: ^app.Context,
	name, source: string,
	policy: plug.Policy = {},
) -> (Module_Id, Error) {
	rt := runtime(a)
	data := install_data(a)
	if rt == nil || data == nil {
		return 0, Error{kind = .Invalid_Module, message = "luau.install has not run"}
	}
	id, err := load_module(rt, name, source, policy)
	if err.kind == .None && !data.has_primary {
		data.primary_id = id
		data.has_primary = true
	}
	return id, err
}

// primary_module returns the first script loaded through install/load_script.
primary_module :: proc(a: ^app.Context) -> (id: Module_Id, ok: bool) {
	data := install_data(a)
	if data == nil || !data.has_primary { return 0, false }
	return data.primary_id, true
}

// render_primary renders the primary module into `ctx`.
render_primary :: proc(a: ^app.Context, ctx: ^ui.Context, action: Error_Action = .Return) -> Error {
	rt := runtime(a)
	data := install_data(a)
	if rt == nil || data == nil || !data.has_primary {
		return Error{kind = .Invalid_Module, message = "no primary Luau module loaded"}
	}
	return render(rt, ctx, data.primary_id, action)
}

// reload_primary reloads the primary module's source on the installed runtime.
reload_primary :: proc(a: ^app.Context, source: string, reset_state := false) -> Error {
	rt := runtime(a)
	data := install_data(a)
	if rt == nil || data == nil || !data.has_primary {
		return Error{kind = .Invalid_Module, message = "no primary Luau module loaded"}
	}
	return reload_module(rt, data.primary_id, source, reset_state)
}
