package luau

// App-level dev bridge: wires the installed Luau runtime to the installed
// remote inspector Server for script.reload and debug.* RPCs. Call inside
// `when ui.CHIIB_INSPECT` after remote.install.

import "core:log"
import "core:mem"
import app "chiib:app"
import remote "chiib:inspect/remote"

@(private = "file")
Remote_Install :: struct {
	allocator:  mem.Allocator,
	rt:         ^Runtime,
	srv:        ^remote.Server,
	data:       ^Install_Data,
	dbg_bridge: rawptr,
}

@(private = "file")
remote_reload :: proc(
	name, source: string,
	reset_state: bool,
	user: rawptr,
	allocator: mem.Allocator,
) -> (bool, string) {
	_ = name; _ = allocator
	st := cast(^Remote_Install)user
	if st == nil || st.rt == nil || st.data == nil || !st.data.has_primary {
		return false, "no primary Luau module loaded"
	}
	err := reload_module(st.rt, st.data.primary_id, source, reset_state)
	if err.kind != .None {
		log.errorf("luau: remote reload failed: %s", err.message)
		return false, err.message
	}
	return true, ""
}

@(private = "file")
destroy_remote :: proc(a: ^app.Context, user: rawptr) {
	_ = a
	st := cast(^Remote_Install)user
	if st == nil { return }
	debug_detach_remote(st.rt, st.srv, &st.dbg_bridge)
	if st.srv != nil {
		remote.server_set_script_reloader(st.srv, nil, nil)
	}
	if st.data != nil { st.data.remote_installed = false }
	free(st, st.allocator)
}

// install_remote connects the installed Runtime service to the installed
// remote.Server service for script.reload and debug.* support. Returns false
// when either service is absent.
install_remote :: proc(a: ^app.Context) -> bool {
	if a == nil { return false }
	rt := runtime(a)
	data := install_data(a)
	srv := app.service_get(a, remote.Server)
	if rt == nil || data == nil || srv == nil { return false }
	if data.remote_installed { return true }

	st := new(Remote_Install, a.allocator)
	st^ = Remote_Install{allocator = a.allocator, rt = rt, srv = srv, data = data}
	data.remote_installed = true
	remote.server_set_script_reloader(srv, remote_reload, st)
	debug_attach_remote(rt, srv, &st.dbg_bridge)
	app.on_deinit(a, destroy_remote, st)
	return true
}
