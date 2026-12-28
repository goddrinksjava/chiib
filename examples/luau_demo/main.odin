package main

// luau_demo — hybrid Odin + Luau desktop example. Renders an Odin host
// toolbar alongside a live-reloading `applet.luau` subtree with `chiib:plugin`
// Policy enforcement, `chiib.schema` state preservation, scope-safe error
// isolation, remote `script.reload`, and a custom Odin widget called from Luau.

import "core:fmt"
import "core:mem"
import "core:os"
import "core:time"
import inspect "chiib:inspect"
import remote "chiib:inspect/remote"
import luau "chiib:luau"
import plug "chiib:plugin"
import sh "chiib:shell"
import ui "chiib:ui"
import wdg "chiib:widgets"

APPLET_PATH :: "examples/luau_demo/applet.luau"

State :: struct {
	reg:            plug.Registry,
	rt:             luau.Runtime,
	logs:           inspect.Log_Ring,
	remote_srv:     remote.Server,
	shell_handle:   sh.Shell_Handle,
	dbg_bridge:     rawptr,
	mod_id:         luau.Module_Id,
	last_mtime:     time.Time,
	last_check_ms:  i64,
	reload_count:   int,
	last_err:       luau.Error,
	last_err_owned: string,
	status_buf:     [128]u8,
}

wake_remote :: proc(user: rawptr) {
	st := cast(^State)user
	if st != nil { sh.handle_request_frame(st.shell_handle) }
}

odin_status_pill :: proc(ctx: ^ui.Context, args: []plug.Value, user: rawptr, allocator: mem.Allocator) -> (plug.Value, string) {
	if ctx == nil { return nil, "no active ui.Context" }
	label := "Odin widget"
	if len(args) >= 1 {
		if s, ok := plug.value_as_string(args[0]); ok { label = s }
	}
	cnt: i64 = 0
	if len(args) >= 2 {
		if v, ok := plug.value_as_i64(args[1]); ok { cnt = v }
	}
	if ui.row_scope(ctx, ui.Options{
		width  = ui.fill(),
		height = ui.fit(),
		bg     = ui.rgba(56, 130, 246, 36),
		border = ui.rgba(56, 130, 246, 120),
		border_w = ui.dp(ctx, 1),
		radius = ui.dp(ctx, 6),
		pad    = ui.dp_pad_xy(ctx, 12, 8),
		gap    = ui.dp(ctx, 8),
		cross  = .Center,
	}) {
		wdg.badge(ctx, "ODIN", .Info)
		wdg.text(ctx, fmt.tprintf("%s (count=%d)", label, cnt))
	}
	return nil, ""
}

plugin_greet :: proc(args: plug.Value, user: rawptr, allocator: mem.Allocator) -> (plug.Value, plug.Error) {
	name := "world"
	if s, ok := plug.value_as_string(args); ok && len(s) > 0 { name = s }
	return fmt.aprintf("Hello, %s! (from Odin chiib:plugin)", name, allocator = allocator), {}
}

try_reload_source :: proc(st: ^State, src: string) -> (bool, string) {
	rerr := luau.reload_module(&st.rt, st.mod_id, src)
	delete(st.last_err_owned)
	st.last_err_owned = ""
	if rerr.kind != .None {
		st.last_err_owned = fmt.aprintf("[%v] %s", rerr.kind, rerr.message)
		st.last_err = luau.Error{kind = rerr.kind, message = st.last_err_owned}
		return false, st.last_err_owned
	}
	st.last_err = {}
	st.reload_count += 1
	return true, ""
}

try_reload_from_disk :: proc(st: ^State) {
	data, err := os.read_entire_file_from_path(APPLET_PATH, context.temp_allocator)
	if err != nil { return }
	_, _ = try_reload_source(st, string(data))
}

remote_script_reloader :: proc(name, src: string, user: rawptr, al: mem.Allocator) -> (bool, string) {
	st := cast(^State)user
	if st == nil { return false, "nil state" }
	ok, err_msg := try_reload_source(st, src)
	if ok {
		inspect.log_ring_push(&st.logs, .Info, "luau", fmt.tprintf("reloaded %s (%d bytes)", name, len(src)))
	}
	return ok, err_msg
}

poll_file_watch :: proc(st: ^State, now_ms: i64) {
	if now_ms - st.last_check_ms < 250 { return }
	st.last_check_ms = now_ms
	fi, err := os.stat(APPLET_PATH, context.temp_allocator)
	if err != nil { return }
	if fi.modification_time != st.last_mtime {
		st.last_mtime = fi.modification_time
		try_reload_from_disk(st)
	}
}

build :: proc(ctx: ^ui.Context, state_raw: rawptr) {
	st := cast(^State)state_raw
	_ = remote.server_poll(&st.remote_srv, ctx, nil, &st.logs)
	poll_file_watch(st, ctx.now_ms)
	// Gentle 250ms poll for demo file watching.
	ui.wake(ctx, ctx.now_ms + 250)

	root := ui.key_from(0, "luau_demo")
	if ui.column_scope(ctx, ui.Options{
		key    = root,
		width  = ui.fill(),
		height = ui.fill(),
		bg     = wdg.current_theme(ctx).colors.background,
	}) {
		// Odin host toolbar.
		if wdg.toolbar_scope(ctx, ui.key(ctx, "bar")) {
			wdg.badge(ctx, "LUAU 0.660", .Accent)
			mem_kb := luau.memory_bytes_used(&st.rt) / 1024
			info := fmt.bprintf(st.status_buf[:], "VM: %d KB  |  Reloads: %d", mem_kb, st.reload_count)
			wdg.text(ctx, info, .Caption)
			ui.box(ctx, ui.Options{width = ui.grow()})
			if wdg.button(ctx, ui.key(ctx, "reload"), "Reload") {
				try_reload_from_disk(st)
			}
		}

		// Luau subtree inside scope-safe error boundary.
		if ui.column_scope(ctx, ui.Options{key = ui.key(ctx, "slot"), width = ui.fill(), height = ui.grow()}) {
			if st.last_err.kind != .None {
				if ui.column_scope(ctx, ui.Options{
					width = ui.fill(), height = ui.fit(),
					pad = ui.dp_pad(ctx, 12), gap = ui.dp(ctx, 6),
					bg = ui.rgba(220, 60, 60, 40),
				}) {
					wdg.badge(ctx, "RELOAD ERROR (previous live module kept)", .Error)
					wdg.text(ctx, st.last_err.message, .Small)
				}
			}
			rerr := luau.render(&st.rt, ctx, st.mod_id, .Return)
			if rerr.kind != .None {
				if ui.column_scope(ctx, ui.Options{
					width = ui.fill(), height = ui.fit(),
					pad = ui.dp_pad(ctx, 16), gap = ui.dp(ctx, 8),
					bg = ui.rgba(220, 60, 60, 40),
				}) {
					wdg.badge(ctx, "LUAU RUNTIME ERROR (isolated)", .Error)
					wdg.text(ctx, rerr.message)
				}
			}
		}
	}
}

main :: proc() {
	st: State
	plug.registry_init(&st.reg)
	defer plug.registry_destroy(&st.reg)
	plug.register_method(&st.reg, "host", "greet", plugin_greet)
	inspect.log_ring_init(&st.logs)
	defer inspect.log_ring_destroy(&st.logs)

	if !luau.init(&st.rt, {
		plugins  = &st.reg,
		log_user = &st,
		on_log      = proc(mod, msg: string, user: rawptr) {
			fmt.printf("[%s] %s\n", mod, msg)
			if s := cast(^State)user; s != nil {
				inspect.log_ring_push(&s.logs, .Info, mod, msg)
			}
		},
	}) {
		fmt.eprintln("luau_demo: luau.init failed")
		os.exit(1)
	}
	defer luau.destroy(&st.rt)
	defer delete(st.last_err_owned)

	if remote.server_start(&st.remote_srv, {app_name = "luau_demo", port = 0, dev_mode = true, wake = wake_remote, wake_user = &st}) {
		remote.server_set_script_reloader(&st.remote_srv, remote_script_reloader, &st)
		luau.debug_attach_remote(&st.rt, &st.remote_srv, &st.dbg_bridge)
		fmt.printf("luau_demo: remote inspector listening on 127.0.0.1:%d\n", st.remote_srv.port)
	}
	defer luau.debug_detach_remote(&st.rt, &st.remote_srv, &st.dbg_bridge)
	defer remote.server_stop(&st.remote_srv)

	luau.register_proc(&st.rt, "odin_status_pill", odin_status_pill)

	src, read_err := os.read_entire_file_from_path(APPLET_PATH, context.allocator)
	if read_err != nil {
		fmt.eprintf("luau_demo: failed to read %s (%v)\n", APPLET_PATH, read_err)
		os.exit(1)
	}
	defer delete(src)

	if fi, serr := os.stat(APPLET_PATH, context.temp_allocator); serr == nil {
		st.last_mtime = fi.modification_time
	}

	mod_id, lerr := luau.load_module(&st.rt, "applet.luau", string(src), {
		allowed_channels    = {"host.greet"},
		frame_cpu_budget_us = 16_000,
	})
	if lerr.kind != .None {
		fmt.eprintf("luau_demo: load_module failed (%v): %s\n", lerr.kind, lerr.message)
		os.exit(1)
	}
	st.mod_id = mod_id

	font_path := ""
	if env := os.get_env_alloc("CHIIB_FONT", context.allocator); env != "" { font_path = env }
	pref, ok_pref := sh.backend_from_args(os.args)
	if !ok_pref {
		fmt.eprintln("luau_demo: invalid --backend (expected auto|vulkan|software)")
		os.exit(1)
	}
	s: sh.Shell
	if err := sh.shell_init_with_config(&s, context.allocator, font_path, sh.Shell_Config{backend = pref}); err != .None {
		fmt.eprintf("luau_demo: shell init failed (%v)\n", err)
		os.exit(1)
	}
	st.shell_handle = sh.shell_handle(&s)
	defer sh.shell_deinit(&s)
	if err := sh.open_window(&s, "chiib Luau Demo", "chiib-luau-demo", 680, 480); err != .None {
		fmt.eprintf("luau_demo: window failed (%v)\n", err)
		os.exit(1)
	}
	if err := sh.run(&s, build, &st); err != .None {
		fmt.eprintf("luau_demo: run failed (%v)\n", err)
		os.exit(1)
	}
}
