package main

// luau_demo — Odin desktop app embedding a reloadable Luau subtree. Renders an
// Odin host toolbar alongside an explicitly reloadable `applet.luau` subtree with
// `chiib:plugin` Policy enforcement, `chiib.schema` state preservation,
// scope-safe error isolation, remote `script.reload`, and a custom Odin widget
// called from Luau. Reload is triggered by the Reload button or `chiib push`,
// never automatically on file save.

import "core:fmt"
import "core:mem"
import "core:os"
import app "chiib:app"
import inspect "chiib:inspect"
import logging "chiib:logging"
import remote "chiib:inspect/remote"
import luau "chiib:luau"
import luau_std "chiib:luau/std"
import plug "chiib:plugin"
import sh "chiib:shell"
import ui "chiib:ui"
import wdg "chiib:widgets"

APPLET_PATH :: "examples/luau_demo/applet.luau"

State :: struct {
	reload_count:   int,
	last_err:       luau.Error,
	last_err_owned: string,
	status_buf:     [128]u8,
}

g_state: State
g_app: app.Context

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

try_reload_source :: proc(a: ^app.Context, src: string, reset_state := false) -> (bool, string) {
	st := app.state(a, State)
	rerr := luau.reload_entry_source(a, src, reset_state)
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

try_reload_from_disk :: proc(a: ^app.Context) {
	data, err := os.read_entire_file_from_path(APPLET_PATH, context.temp_allocator)
	if err != nil { return }
	_, _ = try_reload_source(a, string(data))
}

build :: proc(a: ^app.Context, ctx: ^ui.Context) {
	st := app.state(a, State)
	rt := luau.runtime(a)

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
			mem_kb := luau.memory_bytes_used(rt) / 1024
			info := fmt.bprintf(st.status_buf[:], "VM: %d KB  |  Reloads: %d", mem_kb, st.reload_count)
			wdg.text(ctx, info, .Caption)
			ui.box(ctx, ui.Options{width = ui.grow()})
			if wdg.button(ctx, ui.key(ctx, "reload"), "Reload") {
				try_reload_from_disk(a)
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
			rerr := luau.render_primary(a, ctx, .Return)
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

setup :: proc(a: ^app.Context) {
	logging.install(a)
	reg := plug.install(a)
	plug.register_method(reg, "host", "greet", plugin_greet)

	src, read_err := os.read_entire_file_from_path(APPLET_PATH, context.allocator)
	if read_err != nil {
		fmt.eprintf("luau_demo: failed to read %s (%v)\n", APPLET_PATH, read_err)
	}
	scripts: []luau.Script_File
	if read_err == nil {
		scripts = {luau.Script_File{name = "applet.luau", source = string(src)}}
	}
	rt := luau.install(a, {
		plugins = reg,
		modules = {luau_std.all()},
		scripts = scripts,
		entry = "applet.luau",
		sandbox = luau.Sandbox{policy = {
			allowed_channels    = {"host.greet"},
			frame_cpu_budget_us = 16_000,
		}},
		on_log = proc(a: ^app.Context, mod, msg: string) {
			fmt.printf("[%s] %s\n", mod, msg)
			logging.push(a, .Info, mod, msg)
		},
	})
	delete(src, context.allocator)
	if rt == nil {
		fmt.eprintln("luau_demo: luau.init failed")
		return
	}
	luau.register_proc(rt, "odin_status_pill", odin_status_pill)
	app.on_deinit(a, proc(a: ^app.Context, _: rawptr) {
		delete(app.state(a, State).last_err_owned)
	})

	if read_err == nil {
		if pm, pok := luau.primary_module(a); !pok {
			_ = pm
			logging.push(a, .Error, "luau", "applet.luau failed to mount")
		}
	}

	when ui.CHIIB_INSPECT {
		inspect.install(a, {})
		if srv := remote.install(a, {app_name = "luau_demo", port = 0, dev_mode = true}); srv != nil {
			fmt.printf("luau_demo: remote inspector listening on 127.0.0.1:%d\n", srv.port)
			_ = luau.install_remote(a)
		}
	}
}

main :: proc() {
	font_path := ""
	if env := os.get_env_alloc("CHIIB_FONT", context.allocator); env != "" { font_path = env }
	pref, ok_pref := sh.backend_from_args(os.args)
	if !ok_pref {
		fmt.eprintln("luau_demo: invalid --backend (expected auto|vulkan|software)")
		os.exit(1)
	}

	app.init(&g_app, {setup = setup, build = build})
	app.set_state(&g_app, &g_state)
	if err := app.run(&g_app, {
		shell = {backend = pref},
		font_path = font_path,
		title = "chiib Luau Demo",
		app_id = "chiib-luau-demo",
		width = 680,
		height = 480,
	}); err != .None {
		fmt.eprintf("luau_demo: run failed (%v)\n", err)
		os.exit(1)
	}
}
