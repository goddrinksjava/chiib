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

// Scaffold_Lang selects the app model of a newly scaffolded project (Odin or
// Luau; Odin and Luau state stay separate).
Scaffold_Lang :: enum {
	Odin,
	Luau,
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
// `opts.lang` (`Odin`, `Luau`) and `opts.platform` (`Desktop`, `Mobile`,
// `Both`), writing `chiib.json` (including explicit `lang`), `ols.json`,
// `.zed/tasks.json`, editable `android/AndroidManifest.xml` (for Mobile /
// Both), and compilable starter source files.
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
	uses_luau := opts.lang == .Luau

	src_dir := fmt.tprintf("%s/src", opts.dir)
	zed_dir := fmt.tprintf("%s/.zed", opts.dir)
	if !ensure_dir(src_dir) || !ensure_dir(zed_dir) {
		return false, fmt.aprintf("failed to create directories under %s", opts.dir, allocator = allocator)
	}

	// 1. chiib.json manifest.
	m := Manifest{
		schema  = DEFAULT_SCHEMA_URL,
		name    = app_name,
		lang    = opts.lang == .Luau ? "luau" : "odin",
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
		<service
			android:name="org.chiib.ChiibJobService"
			android:permission="android.permission.BIND_JOB_SERVICE"
			android:exported="false"/>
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
    "label": "chiib: Reload App",
    "command": "chiib",
    "args": ["reload"],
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

	// 4. Luau script + IDE luau-lsp wiring (Luau projects).
	if uses_luau {
		scripts_dir := fmt.tprintf("%s/scripts", opts.dir)
		if !ensure_dir(scripts_dir) {
			return false, strings.clone("failed to create scripts/", allocator)
		}
		luau_src := build_luau_starter(app_name, opts.platform, context.temp_allocator)
		if !write_text_file(fmt.tprintf("%s/app.luau", scripts_dir), luau_src) {
			return false, strings.clone("failed to write scripts/app.luau", allocator)
		}
		views_dir := fmt.tprintf("%s/views", scripts_dir)
		if !ensure_dir(views_dir) {
			return false, strings.clone("failed to create scripts/views/", allocator)
		}
		if !write_text_file(fmt.tprintf("%s/counter.luau", views_dir), build_luau_counter_module(context.temp_allocator)) {
			return false, strings.clone("failed to write scripts/views/counter.luau", allocator)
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
	if uses_luau {
		if bok, berr := write_scripts_bundle(opts.dir, context.temp_allocator); !bok {
			return false, strings.clone(berr, allocator)
		}
	}
	return true, ""
}

@(private = "file")
build_luau_counter_module :: proc(al := context.allocator) -> string {
	return fmt.aprintf(
`--!strict
-- Reusable Luau view module required by app.luau.
type CounterState = {{
	count: number,
}}

local function draw(state: CounterState, title: string)
	ui.column({{ pad = ui.pad(20), gap = 12 }}, function()
		wdg.text(title, "title")
		wdg.text("Count: " .. tostring(state.count))
		if wdg.button(ui.key("inc"), "Increment", "primary") then
			state.count += 1
			chiib.log("count=" .. tostring(state.count))
		end
	end)
end

return {{
	draw = draw,
}}
`, allocator = al)
}

@(private = "file")
build_luau_starter :: proc(app_name: string, plat: Scaffold_Platform, al := context.allocator) -> string {
	switch plat {
	case .Mobile:
		return fmt.aprintf(
`--!strict
-- Live-reloadable mobile Luau app. Push edits explicitly with: chiib reload

local counter = require("./views/counter")

type State = {{
	count: number,
}}

local function init(): State
	return {{ count = 0 }}
end

local function frame(state: State)
	material3.top_bar(ui.key("top"), "%s")
	counter.draw(state, "Tap me")
end

return {{
	init = init,
	frame = frame,
}}
`, app_name, allocator = al)

	case .Both:
		return fmt.aprintf(
`--!strict
-- Adaptive Desktop + Mobile Luau app. Push edits explicitly with: chiib reload

local counter = require("./views/counter")

type State = {{
	count: number,
}}

local function init(): State
	return {{ count = 0 }}
end

local function frame(state: State)
	if chiib.platform == "android" then
		material3.top_bar(ui.key("top"), "%s")
	end
	counter.draw(state, "%s (" .. chiib.platform .. ")")
end

return {{
	init = init,
	frame = frame,
}}
`, app_name, app_name, allocator = al)

	case .Desktop:
		return fmt.aprintf(
`--!strict
-- Live-reloadable Desktop Luau app. Push edits explicitly with: chiib reload

local counter = require("./views/counter")

type State = {{
	count: number,
}}

local function init(): State
	return {{ count = 0 }}
end

local function frame(state: State)
	counter.draw(state, "%s (Luau)")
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
import "chiib:app"
import hot "chiib:hot"
import sh "chiib:shell"
import ui "chiib:ui"
import wdg "chiib:widgets"

State :: struct {{
	count: int,
}}

g_state: State
g_app: app.Context

build :: proc(a: ^app.Context, ctx: ^ui.Context) {{
	st := app.state(a, State)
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

when #config(CHIIB_HOT, false) {{
	@(export)
	hot_init :: proc(api: ^hot.Host_Api) -> bool {{
		hot.bind(api)
		hot.keep(&g_state, "state")
		app.init(&g_app, {{allocator = hot.allocator(), build = build}})
		app.set_state(&g_app, &g_state)
		app.start(&g_app)
		_, err := hot.open_window("%s", "%s", %d, %d)
		return err == .None
	}}

	@(export)
	hot_frame :: proc(s: ^sh.Shell, key: sh.Window_Key, ctx: ^ui.Context) {{
		_ = s
		_ = key
		app.build_trampoline(ctx, &g_app)
	}}

	@(export)
	hot_shutdown :: proc() {{
		app.shutdown(&g_app)
	}}
}} else {{
	main :: proc() {{
		app.init(&g_app, {{build = build}})
		app.set_state(&g_app, &g_state)
		if err := app.run(&g_app, {{
			title  = "%s",
			app_id = "%s",
			width  = %d,
			height = %d,
		}}); err != .None {{
			fmt.eprintf("%s: run failed (%%v)\\n", err)
		}}
	}}
}}
`, app_name, app_name, pkg_seg, win_w, win_h, app_name, pkg_seg, win_w, win_h, app_name, allocator = al)
	}

	if lang == .Odin {
		// Mobile or Both (adaptive Material 3 + desktop).
		return fmt.aprintf(
`package main

import "core:fmt"
import "chiib:app"
import inspect "chiib:inspect"
import logging "chiib:logging"
import remote "chiib:inspect/remote"
import sh "chiib:shell"
import ui "chiib:ui"
import m3 "chiib:widgets/material3"

State :: struct {{
	count: int,
}}

g_state: State
g_app: app.Context

setup :: proc(a: ^app.Context) {{
	logging.install(a)
	when ui.CHIIB_INSPECT {{
		inspect.install(a, {{}})
		remote.install(a, {{app_name = "%s", port = 0, dev_mode = true}})
	}}
}}

build :: proc(a: ^app.Context, ctx: ^ui.Context) {{
	st := app.state(a, State)
	compact := f32(ctx.avail.x) < 600
	theme := m3.default_theme()
	scheme := m3.scheme_for(&theme.schemes, true)
	if m3.theme_scope(ctx, scheme) {{
		if ui.column_scope(ctx, ui.Options{{
			key = ui.key_from(0, "root"), width = ui.fill(), height = ui.fill(),
			bg = scheme.background,
		}}) {{
			if compact {{
				_ = m3.top_bar(ctx, ui.key(ctx, "top"), "%s")
			}} else if ui.row_scope(ctx, ui.Options{{
				width = ui.fill(), height = ui.fixed(ui.dp(ctx, 40)), bg = scheme.surface,
				pad = ui.dp_pad_xy(ctx, 12, 0), cross = .Center,
			}}) {{
				m3.text(ctx, "%s", .Title_Medium)
			}}
			if ui.column_scope(ctx, ui.Options{{width = ui.fill(), height = ui.grow(), pad = ui.dp_pad(ctx, 16), gap = ui.dp(ctx, 12)}}) {{
				m3.text(ctx, fmt.tprintf("Count: %%d", st.count), .Title_Large)
				if m3.button(ctx, ui.key(ctx, "tap"), "Increment", .Filled) {{
					st.count += 1
					logging.push(a, .Info, "app", fmt.tprintf("count=%%d", st.count))
				}}
			}}
		}}
	}}
}}

when ODIN_PLATFORM_SUBTARGET == .Android {{
	android_init :: proc(raw: rawptr) {{
		a := cast(^app.Context)raw
		app.init(a, {{setup = setup, build = build}})
		app.set_state(a, &g_state)
		app.start(a)
		_ = app.bind_android_shell(a)
	}}

	android_deinit :: proc(raw: rawptr) {{
		app.shutdown(cast(^app.Context)raw)
	}}

	@(init)
	android_entry :: proc "contextless" () {{
		sh.android_register_app_config({{
			build          = app.build_trampoline,
			init           = android_init,
			deinit         = android_deinit,
			state          = &g_app,
			opaque_surface = true,
		}})
	}}
}} else {{
	main :: proc() {{
		app.init(&g_app, {{setup = setup, build = build}})
		app.set_state(&g_app, &g_state)
		if err := app.run(&g_app, {{
			title  = "%s",
			app_id = "%s",
			width  = %d,
			height = %d,
		}}); err != .None {{
			fmt.eprintf("%s: run failed (%%v)\\n", err)
		}}
	}}
}}
`, app_name, app_name, app_name, app_name, pkg_seg, win_w, win_h, app_name, allocator = al)
	}

	// Luau app: thin Odin host; Luau owns app state and UI composition.
	return fmt.aprintf(
`package main

import "core:fmt"
import "core:log"
import "core:os"
import "core:strings"
import app "chiib:app"
import inspect "chiib:inspect"
import logging "chiib:logging"
import remote "chiib:inspect/remote"
import luau "chiib:luau"
import luau_std "chiib:luau/std"
import sh "chiib:shell"
import ui "chiib:ui"
import wdg "chiib:widgets"

g_app: app.Context
last_render_error: string

on_luau_log :: proc(a: ^app.Context, mod, msg: string) {{
	logging.push(a, .Info, mod, msg)
	log.infof("[%%s] %%s", mod, msg)
}}

setup :: proc(a: ^app.Context) {{
	logging.install(a)
	when ui.CHIIB_INSPECT {{
		inspect.install(a, {{}})
		remote.install(a, {{app_name = "%s", port = 0, dev_mode = true}})
	}}
	luau.install(a, {{
		modules = {{luau_std.all()}},
		scripts = SCRIPTS,
		entry = "app.luau",
		on_log = on_luau_log,
	}})
	when ui.CHIIB_INSPECT {{
		_ = luau.install_remote(a)
	}}
	app.on_deinit(a, proc(a: ^app.Context, _: rawptr) {{
		delete(last_render_error)
	}})
}}

build :: proc(a: ^app.Context, ctx: ^ui.Context) {{
	if ui.column_scope(ctx, ui.Options{{
		key = ui.key_from(0, "root"), width = ui.fill(), height = ui.fill(),
		bg = wdg.current_theme(ctx).colors.background,
	}}) {{
		rerr := luau.render_primary(a, ctx, .Return)
		if rerr.kind != .None {{
			if rerr.message != last_render_error {{
				delete(last_render_error)
				last_render_error = strings.clone(rerr.message)
				logging.push(a, .Error, "luau", rerr.message)
				log.errorf("[luau] %%s", rerr.message)
			}}
			wdg.badge(ctx, "LUAU ERROR", .Error)
			wdg.text(ctx, rerr.message)
		}} else if len(last_render_error) > 0 {{
			delete(last_render_error)
			last_render_error = ""
		}}
	}}
}}

when ODIN_PLATFORM_SUBTARGET == .Android {{
	android_init :: proc(raw: rawptr) {{
		a := cast(^app.Context)raw
		app.init(a, {{setup = setup, build = build}})
		app.start(a)
		_ = app.bind_android_shell(a)
	}}

	android_deinit :: proc(raw: rawptr) {{
		app.shutdown(cast(^app.Context)raw)
	}}

	@(init)
	android_entry :: proc "contextless" () {{
		sh.android_register_app_config({{
			build          = app.build_trampoline,
			init           = android_init,
			deinit         = android_deinit,
			state          = &g_app,
			opaque_surface = true,
		}})
	}}
}} else {{
	main :: proc() {{
		logger := log.create_console_logger()
		context.logger = logger
		defer log.destroy_console_logger(logger)

		app.init(&g_app, {{setup = setup, build = build}})
		if err := app.run(&g_app, {{
			title  = "%s",
			app_id = "%s",
			width  = %d,
			height = %d,
		}}); err != .None {{
			fmt.eprintf("%s: run failed (%%v)\\n", err)
			os.exit(1)
		}}
	}}
}}
`, app_name, app_name, pkg_seg, win_w, win_h, app_name, allocator = al)
}
