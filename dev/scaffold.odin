package dev

import "core:encoding/json"
import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:strings"

// CHIIB_LUAU_DEFS embeds the canonical `luau/chiib.d.luau` type definitions
// directly into `chiib:dev` / `chiib` so scaffolded projects get portable,
// self-contained `.chiib/chiib.d.luau` definitions without requiring the chiib
// source tree to be cloned locally.
CHIIB_LUAU_DEFS :: string(#load("../luau/chiib.d.luau"))

// write_luau_defs writes the embedded `chiib.d.luau` to `<project_dir>/.chiib/chiib.d.luau`.
write_luau_defs :: proc(project_dir: string) -> bool {
	if len(project_dir) == 0 { return false }
	dir := fmt.tprintf("%s/.chiib", project_dir)
	if !ensure_dir(dir) { return false }
	return write_text_file(fmt.tprintf("%s/chiib.d.luau", dir), CHIIB_LUAU_DEFS)
}

// Scaffold_Lang selects the primary language(s) of a newly scaffolded project.
Scaffold_Lang :: enum {
	Odin,
	Luau,
	Hybrid,
}

// Scaffold_Platform selects the target form factor(s) of a newly scaffolded project.
Scaffold_Platform :: enum {
	Desktop,
	Mobile,
	Both,
}

// Scaffold_Options configures `scaffold_project`.
Scaffold_Options :: struct {
	dir:          string,
	name:         string, // defaults to directory basename
	android_pkg:  string, // defaults to org.chiib.<sanitized_name>
	chiib_root:   string, // optional override for ols.json collection path
	vendor_chiib: bool,   // when true, runs `git init` + `git submodule add ... vendor/chiib`
	lang:         Scaffold_Lang,
	platform:     Scaffold_Platform,
}

@(private = "file")
sanitize_pkg_segment :: proc(name: string, allocator := context.allocator) -> string {
	b := strings.builder_make(allocator)
	for r in name {
		switch {
		case r >= 'a' && r <= 'z': strings.write_rune(&b, r)
		case r >= 'A' && r <= 'Z': strings.write_rune(&b, r + ('a' - 'A'))
		case r >= '0' && r <= '9': strings.write_rune(&b, r)
		case:                      strings.write_rune(&b, '_')
		}
	}
	if strings.builder_len(b) == 0 {
		strings.write_string(&b, "app")
	}
	return strings.to_string(b)
}

@(private = "file")
ensure_dir :: proc(path: string) -> bool {
	if os.exists(path) { return true }
	return os.make_directory_all(path) == nil
}

@(private = "file")
write_text_file :: proc(path, content: string) -> bool {
	return os.write_entire_file(path, transmute([]u8)content) == nil
}

// scaffold_project generates a new chiib project directory combining
// `opts.lang` (`Odin`, `Luau`, `Hybrid`) and `opts.platform` (`Desktop`,
// `Mobile`, `Both`), writing `chiib.json`, `ols.json`, `.zed/tasks.json`,
// editable `android/AndroidManifest.xml` (for Mobile / Both), and compilable
// starter source files.
scaffold_project :: proc(
	opts: Scaffold_Options,
	allocator := context.allocator,
) -> (ok: bool, err_msg: string) {
	if len(opts.dir) == 0 {
		return false, strings.clone("target directory is required", allocator)
	}
	app_name := len(opts.name) > 0 ? opts.name : filepath.base(opts.dir)
	pkg_seg := sanitize_pkg_segment(app_name, context.temp_allocator)
	android_pkg := len(opts.android_pkg) > 0 ? opts.android_pkg : fmt.tprintf("org.chiib.%s", pkg_seg)
	has_android := opts.platform == .Mobile || opts.platform == .Both
	uses_luau := opts.lang == .Luau || opts.lang == .Hybrid

	src_dir := fmt.tprintf("%s/src", opts.dir)
	zed_dir := fmt.tprintf("%s/.zed", opts.dir)
	if !ensure_dir(src_dir) || !ensure_dir(zed_dir) {
		return false, fmt.aprintf("failed to create directories under %s", opts.dir, allocator = allocator)
	}

	// 1. chiib.json manifest.
	m := Manifest{
		schema  = DEFAULT_SCHEMA_URL,
		name    = app_name,
		entry   = "src",
		backend = "auto",
		hot     = opts.lang == .Odin && opts.platform == .Desktop,
	}
	if uses_luau {
		m.luau_entry = "scripts/app.luau"
	}
	if has_android {
		m.android = Android_Config{
			pkg          = android_pkg,
			manifest     = "android/AndroidManifest.xml",
			version_code = 1,
			version_name = "0.1.0",
			min_sdk      = 34,
			target_sdk   = 34,
			abis         = {"arm64", "x86_64"},
		}
	}
	m_bytes, merr := json.marshal(m, {pretty = true}, context.temp_allocator)
	if merr != nil || !write_text_file(fmt.tprintf("%s/chiib.json", opts.dir), string(m_bytes)) {
		return false, strings.clone("failed to write chiib.json", allocator)
	}

	// 1b. Editable AndroidManifest.xml (only for Mobile / Both).
	if has_android {
		android_dir := fmt.tprintf("%s/android", opts.dir)
		if !ensure_dir(android_dir) {
			return false, strings.clone("failed to create android/", allocator)
		}
		android_xml := fmt.tprintf(
`<?xml version="1.0" encoding="utf-8"?>
<manifest xmlns:android="http://schemas.android.com/apk/res/android" package="%s">
	<!-- Add or remove Android permissions directly here. -->
	<uses-permission android:name="android.permission.INTERNET"/>
	<!-- <uses-permission android:name="android.permission.CAMERA"/> -->
	<!-- <uses-permission android:name="android.permission.POST_NOTIFICATIONS"/> -->

	<application
		android:label="%s"
		android:enableOnBackInvokedCallback="true"
		android:theme="@android:style/Theme.DeviceDefault.NoActionBar"
		android:extractNativeLibs="true">
		<activity
			android:name="org.chiib.ChiibActivity"
			android:exported="true"
			android:windowSoftInputMode="adjustResize"
			android:configChanges="orientation|screenSize|screenLayout|smallestScreenSize|keyboard|keyboardHidden|navigation|density|uiMode">
			<intent-filter>
				<action android:name="android.intent.action.MAIN"/>
				<category android:name="android.intent.category.LAUNCHER"/>
			</intent-filter>
		</activity>
	</application>
</manifest>
`, android_pkg, app_name)
		if !write_text_file(fmt.tprintf("%s/AndroidManifest.xml", android_dir), android_xml) {
			return false, strings.clone("failed to write android/AndroidManifest.xml", allocator)
		}
	}

	// 2. Vendor chiib via git submodule (when requested) and write portable ols.json.
	chiib_path := len(opts.chiib_root) > 0 ? opts.chiib_root : "vendor/chiib"
	if opts.vendor_chiib {
		if git_bin, gok := find_tool_binary("git", context.temp_allocator); gok {
			if !os.exists(fmt.tprintf("%s/.git", opts.dir)) {
				_, _, _, _ = os.process_exec(os.Process_Desc{
					working_dir = opts.dir,
					command     = {git_bin, "init"},
				}, context.temp_allocator)
			}
			st, out_b, err_b, perr := os.process_exec(os.Process_Desc{
				working_dir = opts.dir,
				command     = {git_bin, "submodule", "add", "--depth", "1", "https://github.com/goddrinksjava/chiib.git", "vendor/chiib"},
			}, context.temp_allocator)
			if perr != nil || st.exit_code != 0 {
				msg := len(err_b) > 0 ? string(err_b) : string(out_b)
				return false, fmt.aprintf("git submodule add failed: %s", strings.trim_space(msg), allocator = allocator)
			}
		} else {
			return false, strings.clone("git not found on PATH to vendor chiib submodule", allocator)
		}
	}
	ols_json := fmt.tprintf(
`{{
  "$schema": "https://raw.githubusercontent.com/DanielGavin/ols/master/misc/ols.schema.json",
  "collections": [
    {{ "name": "chiib", "path": "%s" }}
  ]
}}
`, chiib_path)
	if !write_text_file(fmt.tprintf("%s/ols.json", opts.dir), ols_json) {
		return false, strings.clone("failed to write ols.json", allocator)
	}

	// 3. .zed/tasks.json for Zed users.
	zed_tasks := `[
  {
    "label": "chiib: Run",
    "command": "chiib",
    "args": ["run", "--inspect"],
    "reveal": "always"
  },
  {
    "label": "chiib: Hot Reload",
    "command": "chiib-rpc",
    "args": ["hot", "reload"],
    "reveal": "no_focus"
  },
  {
    "label": "chiib: Push Luau File",
    "command": "chiib",
    "args": ["push"],
    "reveal": "no_focus"
  },
  {
    "label": "chiib: Open DevTools Companion",
    "command": "chiib",
    "args": ["devtools"],
    "reveal": "never"
  }
]
`
	_ = write_text_file(fmt.tprintf("%s/tasks.json", zed_dir), zed_tasks)

	// 4. Luau script + IDE luau-lsp wiring (when lang is Luau or Hybrid).
	if uses_luau {
		scripts_dir := fmt.tprintf("%s/scripts", opts.dir)
		if !ensure_dir(scripts_dir) {
			return false, strings.clone("failed to create scripts/", allocator)
		}
		luau_src := build_luau_starter(app_name, opts.platform, context.temp_allocator)
		if !write_text_file(fmt.tprintf("%s/app.luau", scripts_dir), luau_src) {
			return false, strings.clone("failed to write scripts/app.luau", allocator)
		}

		_ = write_luau_defs(opts.dir)
		defs_rel := ".chiib/chiib.d.luau"
		vscode_dir := fmt.tprintf("%s/.vscode", opts.dir)
		if ensure_dir(vscode_dir) {
			vscode_settings := fmt.tprintf(
`{{
  "luau-lsp.types.definitionFiles": [
    "%s"
  ],
  "luau-lsp.platform.type": "standard"
}}
`, defs_rel)
			_ = write_text_file(fmt.tprintf("%s/settings.json", vscode_dir), vscode_settings)
		}
		zed_settings := fmt.tprintf(
`{{
  "lsp": {{
    "luau-lsp": {{
      "settings": {{
        "types": {{
          "definitionFiles": ["%s"]
        }},
        "platform": {{
          "type": "standard"
        }}
      }}
    }}
  }}
}}
`, defs_rel)
		_ = write_text_file(fmt.tprintf("%s/settings.json", zed_dir), zed_settings)
	}

	// 5. Odin entry source (`src/main.odin`).
	odin_src := build_odin_starter(app_name, pkg_seg, android_pkg, opts.lang, opts.platform, context.temp_allocator)
	if !write_text_file(fmt.tprintf("%s/main.odin", src_dir), odin_src) {
		return false, strings.clone("failed to write src/main.odin", allocator)
	}
	return true, ""
}

@(private = "file")
build_luau_starter :: proc(app_name: string, plat: Scaffold_Platform, al := context.allocator) -> string {
	switch plat {
	case .Mobile:
		return fmt.aprintf(
`--!strict
-- Live-reloadable mobile Luau app. Push edits explicitly with: chiib push

type State = {{
	count: number,
}}

local function init(): State
	return {{ count = 0 }}
end

local function frame(state: State)
	mobile.top_bar("top", "%s")
	ui.column({{ pad = 16, gap = 12 }}, function()
		wdg.text("Taps: " .. tostring(state.count), "title")
		if wdg.button("inc", "Tap me", "primary") then
			state.count += 1
			chiib.log("count=" .. tostring(state.count))
		end
	end)
end

return {{
	init = init,
	frame = frame,
}}
`, app_name, allocator = al)

	case .Both:
		return fmt.aprintf(
`--!strict
-- Adaptive Desktop + Mobile Luau app. Push edits explicitly with: chiib push

type State = {{
	count: number,
}}

local function init(): State
	return {{ count = 0 }}
end

local function frame(state: State)
	if chiib.platform == "android" then
		mobile.top_bar("top", "%s")
	end
	ui.column({{ pad = 20, gap = 12 }}, function()
		wdg.text("%s (" .. chiib.platform .. ")", "title")
		wdg.text("Count: " .. tostring(state.count))
		if wdg.button("inc", "Increment", "primary") then
			state.count += 1
			chiib.log("count=" .. tostring(state.count))
		end
	end)
end

return {{
	init = init,
	frame = frame,
}}
`, app_name, app_name, allocator = al)

	case .Desktop:
		return fmt.aprintf(
`--!strict
-- Live-reloadable Desktop Luau app. Push edits explicitly with: chiib push

type State = {{
	count: number,
}}

local function init(): State
	return {{ count = 0 }}
end

local function frame(state: State)
	ui.column({{ pad = 20, gap = 12 }}, function()
		wdg.text("%s (Luau)", "title")
		wdg.text("Count: " .. tostring(state.count))
		if wdg.button("inc", "Increment", "primary") then
			state.count += 1
			chiib.log("count=" .. tostring(state.count))
		end
	end)
end

return {{
	init = init,
	frame = frame,
}}
`, app_name, allocator = al)
	}
	return ""
}

@(private = "file")
build_odin_starter :: proc(
	app_name, pkg_seg, android_pkg: string,
	lang: Scaffold_Lang,
	plat: Scaffold_Platform,
	al := context.allocator,
) -> string {
	win_w: i32 = plat == .Mobile ? 390 : 800
	win_h: i32 = plat == .Mobile ? 844 : 560

	if lang == .Odin && plat == .Desktop {
		return fmt.aprintf(
`package main

import "core:fmt"
import hot "chiib:hot"
import sh "chiib:shell"
import ui "chiib:ui"
import wdg "chiib:widgets"

State :: struct {{
	count: int,
}}

g_state: State

build :: proc(ctx: ^ui.Context, st: ^State) {{
	if ui.column_scope(ctx, ui.Options{{
		key    = ui.key_from(0, "root"),
		width  = ui.fill(),
		height = ui.fill(),
		pad    = ui.dp_pad(ctx, 20),
		gap    = ui.dp(ctx, 12),
		bg     = wdg.current_theme(ctx).colors.background,
	}}) {{
		wdg.text(ctx, "%s", .Title)
		wdg.text(ctx, fmt.tprintf("Count: %%d", st.count))
		if wdg.button(ctx, ui.key(ctx, "inc"), "Increment", .Primary) {{
			st.count += 1
		}}
	}}
}}

when hot.CHIIB_HOT {{
	@(export)
	hot_init :: proc(api: ^hot.Host_Api) -> bool {{
		hot.bind(api)
		hot.keep("state", &g_state)
		_, err := hot.open_window("%s", "%s", %d, %d)
		return err == .None
	}}

	@(export)
	hot_frame :: proc(s: ^sh.Shell, key: sh.Window_Key, ctx: ^ui.Context) {{
		build(ctx, &g_state)
	}}
}} else {{
	main :: proc() {{
		s: sh.Shell
		if sh.shell_init(&s, context.allocator, "") != .None {{ return }}
		defer sh.shell_deinit(&s)
		if sh.open_window(&s, "%s", "%s", %d, %d) != .None {{ return }}
		_ = sh.run(&s, proc(ctx: ^ui.Context, u: rawptr) {{ build(ctx, cast(^State)u) }}, &g_state)
	}}
}}
`, app_name, app_name, pkg_seg, win_w, win_h, app_name, pkg_seg, win_w, win_h, allocator = al)
	}

	if lang == .Odin {
		// Mobile or Both (adaptive Material 3 + desktop).
		return fmt.aprintf(
`package main

import "core:fmt"
import inspect "chiib:inspect"
import logging "chiib:logging"
import remote "chiib:inspect/remote"
import sh "chiib:shell"
import ui "chiib:ui"
import wdg "chiib:widgets"
import mob "chiib:widgets/mobile"

State :: struct {{
	logs:         logging.Log_Ring,
	inspector:    inspect.Controller,
	remote_srv:   remote.Server,
	shell_handle: sh.Shell_Handle,
	count:        int,
}}

g_state: State

wake_remote :: proc(user: rawptr) {{
	st := cast(^State)user
	if st != nil {{ sh.handle_request_frame(st.shell_handle) }}
}}

tick_remote :: proc(ctx: ^ui.Context, user: rawptr) {{
	st := cast(^State)user
	if st != nil {{ _ = remote.server_poll(&st.remote_srv, ctx, &st.inspector, &st.logs) }}
}}

app_init :: proc(raw: rawptr) {{
	st := cast(^State)raw
	logging.log_ring_init(&st.logs)
	when ui.CHIIB_INSPECT {{
		inspect.inspect_init(&st.inspector, allocator = context.allocator)
		inspect.inspect_state_register(&st.inspector, "count", &st.count)
		inspect.inspect_set_tick_callback(&st.inspector, tick_remote, st)
	}}
	when ODIN_PLATFORM_SUBTARGET == .Android {{
		if s := sh.shell_android_shell(); s != nil {{
			st.shell_handle = sh.shell_handle(s)
			when ui.CHIIB_INSPECT {{ inspect.inspect_attach(&st.inspector, s) }}
		}}
	}}
	when ui.CHIIB_INSPECT {{
		_ = remote.server_start(&st.remote_srv, {{app_name = "%s", port = 9229, dev_mode = true, wake = wake_remote, wake_user = st}})
	}}
}}

app_deinit :: proc(raw: rawptr) {{
	st := cast(^State)raw
	when ui.CHIIB_INSPECT {{
		remote.server_stop(&st.remote_srv)
		inspect.inspect_destroy(&st.inspector)
	}}
	logging.log_ring_destroy(&st.logs)
}}

build :: proc(ctx: ^ui.Context, raw: rawptr) {{
	st := cast(^State)raw
	compact := f32(ctx.avail.x) < 600
	theme := mob.theme_material3_dark()
	if wdg.theme_scope(ctx, &theme) {{
		if ui.column_scope(ctx, ui.Options{{
			key = ui.key_from(0, "root"), width = ui.fill(), height = ui.fill(),
			bg = theme.colors.background,
		}}) {{
			if compact {{
				_ = mob.top_bar(ctx, ui.key(ctx, "top"), "%s")
			}} else if wdg.toolbar_scope(ctx, ui.key(ctx, "bar")) {{
				wdg.text(ctx, "%s", .Title)
			}}
			if ui.column_scope(ctx, ui.Options{{width = ui.fill(), height = ui.grow(), pad = ui.dp_pad(ctx, 16), gap = ui.dp(ctx, 12)}}) {{
				wdg.text(ctx, fmt.tprintf("Count: %%d", st.count), .Title)
				if wdg.button(ctx, ui.key(ctx, "tap"), "Increment", .Primary) {{
					st.count += 1
					logging.log_ring_push(&st.logs, .Info, "app", fmt.tprintf("count=%%d", st.count))
				}}
			}}
		}}
	}}
}}

when ODIN_PLATFORM_SUBTARGET == .Android {{
	@(init)
	android_entry :: proc "contextless" () {{
		sh.android_register_app_config({{
			build          = build,
			init           = app_init,
			deinit         = app_deinit,
			state          = &g_state,
			opaque_surface = true,
		}})
	}}
}} else {{
	main :: proc() {{
		app_init(&g_state)
		defer app_deinit(&g_state)

		s: sh.Shell
		if sh.shell_init(&s, context.allocator, "") != .None {{ return }}
		g_state.shell_handle = sh.shell_handle(&s)
		defer g_state.shell_handle = {{}}
		when ui.CHIIB_INSPECT {{ inspect.inspect_attach(&g_state.inspector, &s) }}
		defer sh.shell_deinit(&s)
		if sh.open_window(&s, "%s", "%s", %d, %d) != .None {{ return }}
		_ = sh.run(&s, build, &g_state)
	}}
}}
`, app_name, app_name, app_name, app_name, pkg_seg, win_w, win_h, allocator = al)
	}

	// Luau or Hybrid host shell (Hybrid includes an Odin host toolbar).
	host_bar := ""
	if lang == .Hybrid {
		host_bar = fmt.tprintf(`
		if wdg.toolbar_scope(ctx, ui.key(ctx, "host_bar")) {{
			wdg.badge(ctx, "ODIN + LUAU", .Accent)
			wdg.text(ctx, "%s", .Caption)
		}}`, app_name)
	}
	return fmt.aprintf(
`package main

import "core:fmt"
import "core:log"
import "core:mem"
import "core:strings"
import inspect "chiib:inspect"
import logging "chiib:logging"
import remote "chiib:inspect/remote"
import luau "chiib:luau"
import plug "chiib:plugin"
import capabilities "chiib:capabilities"
import sh "chiib:shell"
import stor "chiib:storage"
import ui "chiib:ui"
import wdg "chiib:widgets"

INITIAL_LUAU :: string(#load("../scripts/app.luau"))

State :: struct {{
	reg:               plug.Registry,
	host:              capabilities.Host,
	store:             stor.Store,
	rt:                luau.Runtime,
	logs:              logging.Log_Ring,
	inspector:         inspect.Controller,
	remote_srv:        remote.Server,
	shell_handle:      sh.Shell_Handle,
	dbg_bridge:        rawptr,
	mod_id:            luau.Module_Id,
	last_render_error: string,
}}

g_state: State

wake_remote :: proc(user: rawptr) {{
	st := cast(^State)user
	if st != nil {{ sh.handle_request_frame(st.shell_handle) }}
}}

tick_remote :: proc(ctx: ^ui.Context, user: rawptr) {{
	st := cast(^State)user
	if st != nil {{ _ = remote.server_poll(&st.remote_srv, ctx, &st.inspector, &st.logs) }}
}}

on_luau_log :: proc(mod, msg: string, user: rawptr) {{
	st := cast(^State)user
	if st == nil {{ return }}
	logging.log_ring_push(&st.logs, .Info, mod, msg)
	log.infof("[%%s] %%s", mod, msg)
}}

on_script_reload :: proc(name, src: string, reset_state: bool, user: rawptr, al: mem.Allocator) -> (bool, string) {{
	st := cast(^State)user
	rerr := luau.reload_module(&st.rt, st.mod_id, src, reset_state)
	if rerr.kind != .None {{
		logging.log_ring_push(&st.logs, .Error, "luau", rerr.message)
		log.errorf("[luau] reload %%s failed: %%s", name, rerr.message)
		return false, rerr.message
	}}
	logging.log_ring_push(&st.logs, .Info, "luau", fmt.tprintf("reloaded %%s", name))
	return true, ""
}}

app_init :: proc(raw: rawptr) {{
	st := cast(^State)raw
	plug.registry_init(&st.reg)
	capabilities.host_init(&st.host)
	capabilities.register_all(&st.reg, &st.host)
	when ODIN_PLATFORM_SUBTARGET == .Android {{
		storage_root := "/data/data/%s/files/chiib-storage"
	}} else {{
		storage_root := ".chiib-storage"
	}}
	_ = stor.store_open(&st.store, {{root_dir = storage_root, namespace = "%s"}})
	stor.register_plugin_methods(&st.reg, &st.store)
	logging.log_ring_init(&st.logs)
	when ui.CHIIB_INSPECT {{
		inspect.inspect_init(&st.inspector, allocator = context.allocator)
		inspect.inspect_set_tick_callback(&st.inspector, tick_remote, st)
	}}
	when ODIN_PLATFORM_SUBTARGET == .Android {{
		if s := sh.shell_android_shell(); s != nil {{
			st.shell_handle = sh.shell_handle(s)
			when ui.CHIIB_INSPECT {{ inspect.inspect_attach(&st.inspector, s) }}
		}}
	}}
	if !luau.init(&st.rt, {{plugins = &st.reg, on_log = on_luau_log, log_user = st}}) {{
		log.error("[luau] init failed")
		return
	}}

	mod_id, lerr := luau.load_module(&st.rt, "app.luau", INITIAL_LUAU, {{
		allowed_channels = {{"storage", "device", "clipboard", "haptics", "permissions", "launcher"}},
	}})
	if lerr.kind != .None {{
		logging.log_ring_push(&st.logs, .Error, "luau", lerr.message)
		log.errorf("[luau] load failed: %%s", lerr.message)
		return
	}}
	st.mod_id = mod_id

	when ui.CHIIB_INSPECT {{
		if remote.server_start(&st.remote_srv, {{app_name = "%s", port = 9229, dev_mode = true, wake = wake_remote, wake_user = st}}) {{
			remote.server_set_script_reloader(&st.remote_srv, on_script_reload, st)
			luau.debug_attach_remote(&st.rt, &st.remote_srv, &st.dbg_bridge)
		}}
	}}
}}

app_deinit :: proc(raw: rawptr) {{
	st := cast(^State)raw
	when ui.CHIIB_INSPECT {{
		luau.debug_detach_remote(&st.rt, &st.remote_srv, &st.dbg_bridge)
		remote.server_stop(&st.remote_srv)
		inspect.inspect_destroy(&st.inspector)
	}}
	luau.destroy(&st.rt)
	delete(st.last_render_error)
	logging.log_ring_destroy(&st.logs)
	stor.store_close(&st.store)
	capabilities.host_destroy(&st.host)
	plug.registry_destroy(&st.reg)
}}

build :: proc(ctx: ^ui.Context, raw: rawptr) {{
	st := cast(^State)raw
	if ui.column_scope(ctx, ui.Options{{
		key = ui.key_from(0, "root"), width = ui.fill(), height = ui.fill(),
		bg = wdg.current_theme(ctx).colors.background,
	}}) {{%s
		rerr := luau.render(&st.rt, ctx, st.mod_id, .Return)
		if rerr.kind != .None {{
			if rerr.message != st.last_render_error {{
				delete(st.last_render_error)
				st.last_render_error = strings.clone(rerr.message)
				logging.log_ring_push(&st.logs, .Error, "luau", rerr.message)
				log.errorf("[luau] %%s", rerr.message)
			}}
			wdg.badge(ctx, "LUAU ERROR", .Error)
			wdg.text(ctx, rerr.message)
		}} else if len(st.last_render_error) > 0 {{
			delete(st.last_render_error)
			st.last_render_error = ""
		}}
	}}
}}

when ODIN_PLATFORM_SUBTARGET == .Android {{
	@(init)
	android_entry :: proc "contextless" () {{
		sh.android_register_app_config({{
			build          = build,
			init           = app_init,
			deinit         = app_deinit,
			state          = &g_state,
			opaque_surface = true,
		}})
	}}
}} else {{
	main :: proc() {{
		logger := log.create_console_logger()
		context.logger = logger
		defer log.destroy_console_logger(logger)
		app_init(&g_state)
		defer app_deinit(&g_state)

		s: sh.Shell
		if sh.shell_init(&s, context.allocator, "") != .None {{ return }}
		g_state.shell_handle = sh.shell_handle(&s)
		defer g_state.shell_handle = {{}}
		when ui.CHIIB_INSPECT {{ inspect.inspect_attach(&g_state.inspector, &s) }}
		defer sh.shell_deinit(&s)
		if sh.open_window(&s, "%s", "%s", %d, %d) != .None {{ return }}
		_ = sh.run(&s, build, &g_state)
	}}
}}
`, android_pkg, pkg_seg, app_name, host_bar, app_name, pkg_seg, win_w, win_h, allocator = al)
}
