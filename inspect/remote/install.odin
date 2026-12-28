package inspect_remote

// App-level remote inspector Server installer: starts the loopback RPC server,
// polls it from app tick hooks, and provides app.wake for parked targets.

import "core:mem"
import app "chiib:app"
import inspect "chiib:inspect"
import logging "chiib:logging"
import ui "chiib:ui"
import sh "chiib:shell"

// Install_Options configures remote.install.
Install_Options :: struct {
	app_name:     string,
	port:         int,
	token:        string,
	dev_mode:     bool,
	no_discovery: bool,
	controller:   ^inspect.Controller, // default: app's inspect.Controller service
	logs:         ^logging.Log_Ring,   // default: app logging service or controller ring
	allocator:    mem.Allocator,       // default: app.Context.allocator
}

@(private = "file")
Install_State :: struct {
	allocator: mem.Allocator,
	srv:       ^Server,
	ctrl:      ^inspect.Controller,
	logs:      ^logging.Log_Ring,
}

@(private = "file")
app_wake_cb :: proc(user: rawptr) {
	a := cast(^app.Context)user
	if a != nil { app.wake(a) }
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
	_ = a; _ = s; _ = key; _ = now_ms
	st := cast(^Install_State)user
	if st == nil || st.srv == nil { return }
	_ = server_poll(st.srv, ctx, st.ctrl, st.logs)
}

@(private = "file")
destroy_install :: proc(a: ^app.Context, user: rawptr) {
	_ = a
	st := cast(^Install_State)user
	if st == nil { return }
	if st.ctrl != nil {
		inspect.inspect_set_remote_active(st.ctrl, false)
	}
	if st.srv != nil {
		server_stop(st.srv)
		free(st.srv, st.allocator)
		st.srv = nil
	}
	free(st, st.allocator)
}

// install starts a remote RPC Server service on `a`. Requires inspect.install
// first (or opts.controller); uses the app logging.Log_Ring service or the
// controller ring for log snapshots. Returns nil when startup fails.
install :: proc(a: ^app.Context, opts: Install_Options = {}) -> ^Server {
	if a == nil { return nil }
	if existing := app.service_get(a, Server); existing != nil { return existing }

	ctrl := opts.controller
	if ctrl == nil { ctrl = app.service_get(a, inspect.Controller) }
	if ctrl == nil {
		app.service_require(a, inspect.Controller, "remote.install")
		return nil
	}
	logs := opts.logs
	if logs == nil { logs = app.service_get(a, logging.Log_Ring) }
	if logs == nil { logs = inspect.inspect_log_ring(ctrl) }

	alloc := opts.allocator.procedure != nil ? opts.allocator : a.allocator
	srv := new(Server, alloc)
	st := new(Install_State, alloc)
	st^ = Install_State{allocator = alloc, srv = srv, ctrl = ctrl, logs = logs}

	if !server_start(srv, {
		app_name     = opts.app_name,
		port         = opts.port,
		token        = opts.token,
		dev_mode     = opts.dev_mode,
		no_discovery = opts.no_discovery,
		wake         = app_wake_cb,
		wake_user    = a,
	}, alloc) {
		free(srv, alloc)
		free(st, alloc)
		return nil
	}

	app.service_set(a, srv)
	inspect.inspect_set_remote_active(ctrl, true)
	app.on_tick(a, app_tick_cb, st)
	app.on_deinit(a, destroy_install, st)
	return srv
}

// server returns the installed Server service (nil when remote.install was not
// called).
server :: proc(a: ^app.Context) -> ^Server {
	return app.service_get(a, Server)
}
