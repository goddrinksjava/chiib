package luau

// App-level Luau runtime installer: owns Runtime and the default "app" script
// namespace, exposes typed service accessors, and tears down through
// chiib:app hooks.

import "core:log"
import "core:mem"
import "core:strings"
import app "chiib:app"
import bind "chiib:bindings"
import plug "chiib:plugin"
import ui "chiib:ui"

// Log_Handler receives chiib.log/print output with the app context.
Log_Handler :: proc(a: ^app.Context, module_name, message: string)

// Install_Options configures luau.install.
Install_Options :: struct {
	max_memory_bytes:        u64,
	default_frame_budget_us: u32,
	plugins:                 ^plug.Registry, // default: app plugin.Registry service
	bindings:                ^bind.Registry, // default: app bindings.Registry service
	modules:                 []Module_Installer,
	resolve_image:           Image_Resolve_Proc,
	image_user:              rawptr,
	on_log:                  Log_Handler,
	scripts:                 []Script_File,
	entry:                   string, // default "app.luau" when scripts are provided
	sandbox:                 Sandbox, // zero = trusted App sandbox
	allocator:               mem.Allocator, // default: app.Context.allocator
}

@(private = "package")
Install_Data :: struct {
	app:              ^app.Context,
	rt:               ^Runtime,
	on_log:           Log_Handler,
	allocator:        mem.Allocator,
	namespace:        Namespace_Id,
	primary_id:       Module_Id,
	has_primary:      bool,
	remote_installed: bool,
	entry:            string,
	sandbox:          Sandbox,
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
	delete(data.entry, data.allocator)
	free_sandbox(&data.sandbox, data.allocator)
	free(data, data.allocator)
}

@(private = "package")
install_data :: proc(a: ^app.Context) -> ^Install_Data {
	return app.service_get(a, Install_Data)
}

// install creates a Runtime service and mounts the default "app" namespace on
// `a`, registers teardown on app shutdown, and returns the runtime (nil on
// init failure).
install :: proc(a: ^app.Context, opts: Install_Options = {}) -> ^Runtime {
	if a == nil { return nil }
	if existing := app.service_get(a, Runtime); existing != nil { return existing }
	alloc := opts.allocator.procedure != nil ? opts.allocator : a.allocator
	plugins := opts.plugins
	if plugins == nil { plugins = app.service_get(a, plug.Registry) }
	bindings := opts.bindings
	if bindings == nil { bindings = app.service_get(a, bind.Registry) }

	rt := new(Runtime, alloc)
	data := new(Install_Data, alloc)
	data^ = Install_Data{app = a, rt = rt, on_log = opts.on_log, allocator = alloc}

	if !init(rt, {
		max_memory_bytes        = opts.max_memory_bytes,
		default_frame_budget_us = opts.default_frame_budget_us,
		plugins                 = plugins,
		bindings                = bindings,
		modules                 = opts.modules,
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

	entry := opts.entry
	if len(entry) == 0 && len(opts.scripts) > 0 { entry = "app.luau" }
	data.entry = strings.clone(entry, alloc)
	sb := opts.sandbox
	if sb.modules == nil {
		sb = app_sandbox(opts.sandbox.policy)
	}
	data.sandbox = clone_sandbox(sb, alloc)
	ns_id, merr := mount_namespace(rt, Namespace_Config{
		name    = "app",
		entry   = data.entry,
		scripts = opts.scripts,
		sandbox = sb,
	})
	if merr.kind != .None {
		log.errorf("luau.install: mount app scripts failed: %s", merr.message)
	} else {
		data.namespace = ns_id
		if ns := find_namespace(rt, ns_id); ns != nil && ns.entry_id != 0 {
			data.primary_id = ns.entry_id
			data.has_primary = true
		}
	}
	return rt
}

// runtime returns the installed Runtime service (nil when luau.install was not
// called).
runtime :: proc(a: ^app.Context) -> ^Runtime {
	return app.service_get(a, Runtime)
}

// namespace returns the default app namespace id (0 when unavailable).
namespace :: proc(a: ^app.Context) -> Namespace_Id {
	data := install_data(a)
	if data == nil { return 0 }
	return data.namespace
}

// primary_module returns the app namespace entry module id when loaded.
primary_module :: proc(a: ^app.Context) -> (id: Module_Id, ok: bool) {
	data := install_data(a)
	if data == nil || !data.has_primary { return 0, false }
	return data.primary_id, true
}

// render_primary renders the app entry module into `ctx`.
render_primary :: proc(a: ^app.Context, ctx: ^ui.Context, action: Error_Action = .Return) -> Error {
	rt := runtime(a)
	data := install_data(a)
	if rt == nil || data == nil || !data.has_primary {
		return Error{kind = .Invalid_Module, message = "no primary Luau module loaded"}
	}
	return render(rt, ctx, data.primary_id, action)
}

// reload_scripts replaces the full app namespace script set and reloads all
// modules atomically (entry state migrates unless reset_state is true).
reload_scripts :: proc(a: ^app.Context, scripts: []Script_File, reset_state := false) -> Error {
	rt := runtime(a)
	data := install_data(a)
	if rt == nil || data == nil {
		return Error{kind = .Invalid_Module, message = "luau.install has not run"}
	}
	if data.namespace == 0 || find_namespace(rt, data.namespace) == nil {
		ns := find_namespace_by_name(rt, "app")
		if ns != nil {
			data.namespace = ns.id
		} else {
			ns_id, merr := mount_namespace(rt, Namespace_Config{
				name    = "app",
				entry   = data.entry,
				scripts = scripts,
				sandbox = data.sandbox,
			})
			if merr.kind != .None { return merr }
			data.namespace = ns_id
			if n := find_namespace(rt, ns_id); n != nil && n.entry_id != 0 {
				data.primary_id = n.entry_id
				data.has_primary = true
			}
			return {}
		}
	}
	rerr := reload_namespace(rt, data.namespace, scripts, reset_state)
	if rerr.kind == .None {
		if ns := find_namespace(rt, data.namespace); ns != nil && ns.entry_id != 0 {
			data.primary_id = ns.entry_id
			data.has_primary = true
		} else {
			data.has_primary = false
		}
	}
	return rerr
}

// reload_entry_source updates the app entry script while preserving any other
// scripts in the app namespace and reloads the namespace.
reload_entry_source :: proc(a: ^app.Context, source: string, reset_state := false) -> Error {
	rt := runtime(a)
	data := install_data(a)
	if rt == nil || data == nil || data.namespace == 0 {
		return Error{kind = .Invalid_Module, message = "luau.install has not run"}
	}
	ns := find_namespace(rt, data.namespace)
	if ns == nil || len(ns.entry) == 0 {
		return Error{kind = .Invalid_Module, message = "app namespace has no entry module"}
	}
	files := make([dynamic]Script_File, 0, len(ns.scripts), context.temp_allocator)
	for k, src in ns.scripts {
		files_name := k
		files_source := src
		if k == ns.entry { files_source = source }
		append(&files, Script_File{name = files_name, source = files_source})
	}
	return reload_scripts(a, files[:], reset_state)
}
