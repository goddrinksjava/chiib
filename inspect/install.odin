package inspect

// App-level inspector installer: owns the Controller service, registers app
// state roots with the State tab, composes overlay/frame/hotkey hooks through
// chiib:app, and tears everything down in app shutdown order.

import "core:mem"
import app "chiib:app"
import ui "chiib:ui"
import sh "chiib:shell"

// Install_Options configures inspect.install.
Install_Options :: struct {
	capture:   Capture_Config,
	panel:     Inspector_Panel_Config,
	hotkeys:   Inspector_Hotkeys,
	allocator: mem.Allocator, // default app.Context.allocator
}

@(private = "file")
Hotkey_Binding :: struct {
	ctrl:   ^Controller,
	action: u32,
}

@(private = "file")
Install_Data :: struct {
	allocator:        mem.Allocator,
	ctrl:             ^Controller,
	hotkey_ids:       [dynamic]app.Hotkey_Id,
	hotkey_bindings:  []Hotkey_Binding,
}

@(private = "file")
app_tick_cb :: proc(
	a: ^app.Context,
	s: ^sh.Shell,
	key: sh.Window_Key,
	ctx: ^ui.Context,
	now_ms: i64,
	user: rawptr,
) {
	_ = a
	hook_on_tick(s, key, ctx, now_ms, user)
}

@(private = "file")
app_frame_start_cb :: proc(
	a: ^app.Context,
	s: ^sh.Shell,
	key: sh.Window_Key,
	ctx: ^ui.Context,
	frame_seq: u64,
	now_ms: i64,
	user: rawptr,
) {
	_ = a
	hook_on_frame_start(s, key, ctx, frame_seq, now_ms, user)
}

@(private = "file")
app_frame_cb :: proc(
	a: ^app.Context,
	s: ^sh.Shell,
	key: sh.Window_Key,
	obs: sh.Frame_Observation,
	user: rawptr,
) {
	_ = a
	hook_on_frame(s, key, obs, user)
}

@(private = "file")
app_state_root_cb :: proc(a: ^app.Context, root: app.State_Root, user: rawptr) {
	_ = a
	ctrl := cast(^Controller)user
	if ctrl == nil { return }
	_ = inspect_state_register_raw(ctrl, root.name, root.ptr, root.ti)
}

@(private = "file")
app_hotkey_cb :: proc(a: ^app.Context, s: ^sh.Shell, key: sh.Window_Key, user: rawptr) {
	_ = a
	b := cast(^Hotkey_Binding)user
	if b == nil || b.ctrl == nil { return }
	hook_on_hotkey(s, key, b.action, b.ctrl)
}

@(private = "file")
app_shell_attach_cb :: proc(a: ^app.Context, user: rawptr) {
	ctrl := cast(^Controller)user
	if a == nil || ctrl == nil || a.shell == nil { return }
	inspect_bind_shell(ctrl, a.shell)
	ctrl.overlay_ctx.host = rawptr(a)
}

@(private = "file")
app_shell_detach_cb :: proc(a: ^app.Context, user: rawptr) {
	_ = a
	ctrl := cast(^Controller)user
	if ctrl == nil { return }
	ctrl.shell = nil
	ctrl.attached = false
}

@(private = "file")
destroy_install :: proc(a: ^app.Context, user: rawptr) {
	data := cast(^Install_Data)user
	if data == nil { return }
	for id in data.hotkey_ids {
		app.remove_hotkey(a, id)
	}
	delete(data.hotkey_ids)
	if data.hotkey_bindings != nil {
		delete(data.hotkey_bindings, data.allocator)
	}
	app.clear_overlay(a)
	if data.ctrl != nil {
		inspect_destroy(data.ctrl)
		free(data.ctrl, data.allocator)
		data.ctrl = nil
	}
	free(data, data.allocator)
}

// install creates a Controller service on `a`, binds the shared
// logging.Log_Ring service when present, mirrors app state roots into the
// State tab, and registers overlay/frame/hotkey hooks with the app runtime.
// Call inside `when ui.CHIIB_INSPECT` so release builds compile it out.
install :: proc(a: ^app.Context, opts: Install_Options = {}) -> ^Controller {
	if a == nil { return nil }
	if existing := app.service_get(a, Controller); existing != nil { return existing }
	alloc := opts.allocator.procedure != nil ? opts.allocator : a.allocator
	ctrl := new(Controller, alloc)
	inspect_init(ctrl, opts.capture, opts.panel, opts.hotkeys, alloc)
	inspect_attach_logging(ctrl, a)
	app.service_set(a, ctrl)

	data := new(Install_Data, alloc)
	data.allocator = alloc
	data.ctrl = ctrl
	data.hotkey_ids = make([dynamic]app.Hotkey_Id, 0, 4, alloc)

	app.on_state_root(a, app_state_root_cb, ctrl)
	app.set_overlay(a, inspect_controller_overlay_hook(), ctrl)
	app.on_tick(a, app_tick_cb, ctrl)
	app.on_frame_start(a, app_frame_start_cb, ctrl)
	app.on_frame(a, app_frame_cb, ctrl)
	app.on_shell_attach(a, app_shell_attach_cb, ctrl)
	app.on_shell_detach(a, app_shell_detach_cb, ctrl)

	n := int(ctrl.shell_hk_len)
	if n > 0 {
		data.hotkey_bindings = make([]Hotkey_Binding, n, alloc)
		for i in 0 ..< n {
			data.hotkey_bindings[i] = Hotkey_Binding{
				ctrl   = ctrl,
				action = ctrl.shell_hotkeys[i].action,
			}
			id := app.on_hotkey(
				a,
				ctrl.shell_hotkeys[i].chord,
				app_hotkey_cb,
				&data.hotkey_bindings[i],
			)
			if id != 0 { append(&data.hotkey_ids, id) }
		}
	}

	app.on_deinit(a, destroy_install, data)
	return ctrl
}

// controller returns the installed Controller service (nil when inspect.install
// was not called).
controller :: proc(a: ^app.Context) -> ^Controller {
	return app.service_get(a, Controller)
}

// state registers an additional app state root under `name`; app.Context
// observers (including an installed inspector) receive it immediately.
state :: proc(a: ^app.Context, name: string, ptr: ^$T) -> app.State_Handle {
	return app.state_register_root(a, name, ptr)
}
