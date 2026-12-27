package dev

import "core:encoding/json"
import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:strings"

// Scaffold_Template chooses the starter layout created by `scaffold_project`.
// This is only used at generation time; it is not stored in `chiib.json`.
Scaffold_Template :: enum {
	Desktop,
	Mobile,
	Hybrid,
}

// Scaffold_Options configures `scaffold_project`.
Scaffold_Options :: struct {
	dir:         string,
	name:        string, // defaults to directory basename
	android_pkg: string, // defaults to org.chiib.<sanitized_name>
	chiib_root:  string, // optional absolute path for ols.json collection
	template:    Scaffold_Template,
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

// scaffold_project generates a new chiib project directory containing
// `chiib.json`, `ols.json`, `.zed/tasks.json`, and starter Odin / Luau source
// files for the chosen `Scaffold_Template`.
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

	src_dir := fmt.tprintf("%s/src", opts.dir)
	zed_dir := fmt.tprintf("%s/.zed", opts.dir)
	android_dir := fmt.tprintf("%s/android", opts.dir)
	if !ensure_dir(src_dir) || !ensure_dir(zed_dir) || !ensure_dir(android_dir) {
		return false, fmt.aprintf("failed to create directories under %s", opts.dir, allocator = allocator)
	}

	// 1. chiib.json manifest (no template field; abis as list; points to editable AndroidManifest.xml).
	m := Manifest{
		schema  = DEFAULT_SCHEMA_URL,
		name    = app_name,
		entry   = "src",
		backend = "auto",
		android = Android_Config{
			pkg          = android_pkg,
			manifest     = "android/AndroidManifest.xml",
			version_code = 1,
			version_name = "0.1.0",
			min_sdk      = 34,
			target_sdk   = 34,
			abis         = {"arm64", "x86_64"},
		},
	}
	switch opts.template {
	case .Desktop:
		m.hot = true
	case .Mobile:
		m.hot = false
	case .Hybrid:
		m.hot = false
		m.luau_entry = "scripts/applet.luau"
	}
	m_bytes, merr := json.marshal(m, {pretty = true}, context.temp_allocator)
	if merr != nil || !write_text_file(fmt.tprintf("%s/chiib.json", opts.dir), string(m_bytes)) {
		return false, strings.clone("failed to write chiib.json", allocator)
	}

	// 1b. Editable AndroidManifest.xml with sane Android Studio-like defaults.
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

	// 2. ols.json so Odin Language Server resolves `chiib:*`.
	chiib_path := opts.chiib_root
	if len(chiib_path) == 0 {
		if r, rok := find_chiib_root("", context.temp_allocator); rok {
			chiib_path = r
		} else {
			chiib_path = "../chiib"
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
    "command": "chiib-ctl",
    "args": ["run", "--inspect"],
    "reveal": "always"
  },
  {
    "label": "chiib: Reload",
    "command": "chiib-ctl",
    "args": ["reload"],
    "reveal": "no_focus"
  },
  {
    "label": "chiib: Push Luau",
    "command": "chiib-ctl",
    "args": ["push"],
    "reveal": "no_focus"
  },
  {
    "label": "chiib: Open DevTools Companion",
    "command": "chiib-ctl",
    "args": ["inspect"],
    "reveal": "never"
  }
]
`
	_ = write_text_file(fmt.tprintf("%s/tasks.json", zed_dir), zed_tasks)

	// 4. Template starter source.
	switch opts.template {
	case .Desktop:
		src := fmt.tprintf(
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
		_, err := hot.open_window("%s", "%s", 800, 560)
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
		if sh.open_window(&s, "%s", "%s", 800, 560) != .None {{ return }}
		_ = sh.run(&s, proc(ctx: ^ui.Context, u: rawptr) {{ build(ctx, cast(^State)u) }}, &g_state)
	}}
}}
`, app_name, app_name, pkg_seg, app_name, pkg_seg)
		if !write_text_file(fmt.tprintf("%s/main.odin", src_dir), src) {
			return false, strings.clone("failed to write src/main.odin", allocator)
		}

	case .Mobile:
		src := fmt.tprintf(
`package main

import "core:fmt"
import inspect "chiib:inspect"
import remote "chiib:inspect/remote"
import sh "chiib:shell"
import ui "chiib:ui"
import wdg "chiib:widgets"
import mob "chiib:widgets/mobile"

State :: struct {{
	logs:       inspect.Log_Ring,
	remote_srv: remote.Server,
	count:      int,
}}

build :: proc(ctx: ^ui.Context, raw: rawptr) {{
	st := cast(^State)raw
	_ = remote.server_poll(&st.remote_srv, ctx, nil, &st.logs)
	theme := mob.theme_material3_dark()
	if wdg.theme_scope(ctx, &theme) {{
		if ui.column_scope(ctx, ui.Options{{
			key = ui.key_from(0, "root"), width = ui.fill(), height = ui.fill(),
			bg = theme.colors.background,
		}}) {{
			_ = mob.top_bar(ctx, ui.key(ctx, "top"), "%s")
			if ui.column_scope(ctx, ui.Options{{width = ui.fill(), height = ui.grow(), pad = ui.dp_pad(ctx, 16), gap = ui.dp(ctx, 12)}}) {{
				wdg.text(ctx, fmt.tprintf("Taps: %%d", st.count), .Title)
				if wdg.button(ctx, ui.key(ctx, "tap"), "Tap me", .Primary) {{
					st.count += 1
					inspect.log_ring_push(&st.logs, .Info, "app", fmt.tprintf("count=%%d", st.count))
				}}
			}}
		}}
	}}
}}

main :: proc() {{
	st: State
	inspect.log_ring_init(&st.logs)
	defer inspect.log_ring_destroy(&st.logs)
	_ = remote.server_start(&st.remote_srv, {{app_name = "%s", port = 9229}})
	defer remote.server_stop(&st.remote_srv)

	s: sh.Shell
	if sh.shell_init(&s, context.allocator, "") != .None {{ return }}
	defer sh.shell_deinit(&s)
	if sh.open_window(&s, "%s", "%s", 390, 844) != .None {{ return }}
	_ = sh.run(&s, build, &st)
}}
`, app_name, app_name, app_name, pkg_seg)
		if !write_text_file(fmt.tprintf("%s/main.odin", src_dir), src) {
			return false, strings.clone("failed to write src/main.odin", allocator)
		}

	case .Hybrid:
		scripts_dir := fmt.tprintf("%s/scripts", opts.dir)
		if !ensure_dir(scripts_dir) {
			return false, strings.clone("failed to create scripts/", allocator)
		}
		luau_src := fmt.tprintf(
`--!strict
-- Live-reloadable Luau applet. Push changes with: chiib-ctl push

local M = {{}}

M.schema = {{
	count = {{ kind = "number", default = 0 }},
}}

function M.frame(state: any)
	chiib.column({{ pad = 20, gap = 12 }}, function()
		chiib.text("%s (Luau)", "title")
		chiib.text("Count: " .. tostring(state.count))
		if chiib.button("inc", "Increment", "primary") then
			state.count += 1
			chiib.log("count=" .. tostring(state.count))
		end
	end)
end

return M
`, app_name)
		if !write_text_file(fmt.tprintf("%s/applet.luau", scripts_dir), luau_src) {
			return false, strings.clone("failed to write scripts/applet.luau", allocator)
		}

		src := fmt.tprintf(
`package main

import "core:fmt"
import "core:mem"
import "core:os"
import inspect "chiib:inspect"
import remote "chiib:inspect/remote"
import luau "chiib:luau"
import plug "chiib:plugin"
import sh "chiib:shell"
import ui "chiib:ui"
import wdg "chiib:widgets"

State :: struct {{
	reg:        plug.Registry,
	rt:         luau.Runtime,
	logs:       inspect.Log_Ring,
	remote_srv: remote.Server,
	mod_id:     luau.Module_Id,
}}

on_script_reload :: proc(name, src: string, user: rawptr, al: mem.Allocator) -> (bool, string) {{
	st := cast(^State)user
	rerr := luau.reload_module(&st.rt, st.mod_id, src)
	if rerr.kind != .None {{ return false, rerr.message }}
	inspect.log_ring_push(&st.logs, .Info, "luau", fmt.tprintf("reloaded %%s", name))
	return true, ""
}}

build :: proc(ctx: ^ui.Context, raw: rawptr) {{
	st := cast(^State)raw
	_ = remote.server_poll(&st.remote_srv, ctx, nil, &st.logs)
	if ui.column_scope(ctx, ui.Options{{
		key = ui.key_from(0, "root"), width = ui.fill(), height = ui.fill(),
		bg = wdg.current_theme(ctx).colors.background,
	}}) {{
		rerr := luau.render(&st.rt, ctx, st.mod_id, .Return)
		if rerr.kind != .None {{
			wdg.badge(ctx, "LUAU ERROR", .Error)
			wdg.text(ctx, rerr.message)
		}}
	}}
}}

main :: proc() {{
	st: State
	plug.registry_init(&st.reg)
	defer plug.registry_destroy(&st.reg)
	inspect.log_ring_init(&st.logs)
	defer inspect.log_ring_destroy(&st.logs)
	if !luau.init(&st.rt, {{plugins = &st.reg}}) {{ return }}
	defer luau.destroy(&st.rt)

	data, rerr := os.read_entire_file_from_path("scripts/applet.luau", context.allocator)
	if rerr != nil {{ return }}
	defer delete(data)
	mod_id, lerr := luau.load_module(&st.rt, "applet.luau", string(data), {{}})
	if lerr.kind != .None {{ return }}
	st.mod_id = mod_id

	if remote.server_start(&st.remote_srv, {{app_name = "%s", port = 9229}}) {{
		remote.server_set_script_reloader(&st.remote_srv, on_script_reload, &st)
	}}
	defer remote.server_stop(&st.remote_srv)

	s: sh.Shell
	if sh.shell_init(&s, context.allocator, "") != .None {{ return }}
	defer sh.shell_deinit(&s)
	if sh.open_window(&s, "%s", "%s", 680, 480) != .None {{ return }}
	_ = sh.run(&s, build, &st)
}}
`, app_name, app_name, pkg_seg)
		if !write_text_file(fmt.tprintf("%s/main.odin", src_dir), src) {
			return false, strings.clone("failed to write src/main.odin", allocator)
		}
	}

	return true, ""
}
