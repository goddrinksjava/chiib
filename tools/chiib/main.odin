package main

// chiib — project, build, run, and device CLI over `chiib:dev`.
//
// Manages desktop & Android targets, app launching, Android device helpers
// and APK builds, Luau push (`--watch` is explicit), editor jumps, and
// toolchain diagnostics. Live hot-host and remote-inspector queries live in
// `chiib-rpc`; the DAP adapter lives in `chiib-dap`.

import "core:encoding/json"
import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:strconv"
import "core:strings"
import "core:time"
import bindings_gen "chiib:bindings/gen"
import dev "chiib:dev"
import m3 "chiib:widgets/material3"
import remote "chiib:inspect/remote"

Opts :: struct {
	as_json:      bool,
	target:       string,
	session:      string,
	pid:          int,
	host:          string,
	port:          int,
	token:         string,
	backend:       string,
	abi:           string,
	out_path:      string,
	lang:          string,
	platform:      string,
	app_name:      string,
	android_pkg:   string,
	android_manifest: string,
	validation:    bool,
	android_sdk:   Maybe(string),
	android_ndk:   Maybe(string),
	java_home:     Maybe(string),
	service_name:  string,
	password:      string,
	device_port:   int,
	editor:        string,
	module_name:   string,
	use_hot:       Maybe(bool),
	no_vendor:     bool,
	inspect_def:   bool,
	watch:         bool,
	fresh:         bool,
	bench_runs:    int,
	apk_only:      bool,
	apk_path:      string,
	perfetto_out:  string,
	perfetto_ms:   int,
	app_arg:       string,
	cmd:           string,
	pos:           [dynamic]string,
}

usage :: proc() {
	fmt.eprintln(`chiib — project, build, run, and device CLI

Usage:
  chiib [global flags] <command> [args...]

Project:
  new <dir> [--lang odin|luau] [--platform desktop|mobile|both] [--name N] [--package P]
                                    Scaffold a new Odin or Luau chiib project with chiib.json
  manifest                          Show resolved chiib.json project manifest
  sync-types [<dir>]                Write/update .chiib/chiib.d.luau for luau-lsp
  sync-scripts [<dir>]              Regenerate src/scripts_bundle.odin from scripts/**/*.luau
  bindings generate [<dir>] [--name N] [--out P]
                                    Generate bindings_gen.odin from a package's public Odin API
  theme generate material3 <theme.json> --out P [--package P] [--name N]
                                    Generate an Odin Material 3 theme file from Material Theme Builder JSON
  config [--android-sdk P] [--android-ndk P] [--java-home P]
                                    View or set machine-local SDK/NDK/JDK overrides
  doctor                            Check Odin, chiib tools, Luau, Android & LSP setup
  open <file>[:<line>]              Open source location in VS Code or Zed

Build & run:
  run [<app_dir>] [flags]           Run app (reads chiib.json when <app_dir> omitted)
  build-apk [<app_dir>] [flags]     Build Android APK using chiib.json (abis/permissions)
  push [<file.luau>] [--watch] [--fresh]
                                    Push the full Luau scripts tree (reads luau_entry; --fresh discards entry state)
  reload [<file.luau>] [--fresh]    Reload the live app (auto-detected: Odin hot DLL reload or Luau push)
  devtools [--app <dir>]            Launch native chiib-inspect companion window
  debug [<app_dir>] [--target ID]   Prepare Odin LLDB debug binary (desktop) or lldb-server (Android)

Targets & devices:
  devices                           List desktop and connected Android targets
  sessions                          List live chiib-hot and remote-inspector sessions
  stop [--pid N] [--target ID]      Stop a chiib-hot host, --pid process, or Android app
  android pair <addr> <code>        Pair an Android device wirelessly with a code
  android connect <addr>            Connect ADB over Wi-Fi
  android emulators                 List Android emulator AVDs
  android emulator <avd>            Launch an Android emulator AVD
  android forward [--target ID] [--port P] [--device-port P]
                                    Forward Android remote inspector (discovers device port from logcat if omitted)
  android qr-start                  Generate ADB QR pairing credentials/payload
  android mdns-find --service NAME  Find the pairing endpoint for a QR service name
  android bench [app_dir] [--target ID] [--runs N] [--apk-only] [--apk P] [--perfetto F]
                                    Benchmark APK size, cold start, frame/jank, memory, Perfetto

Live protocol control is in chiib-rpc:
  chiib-rpc hot reload              Low-level Odin chiib-hot DLL reload (use 'chiib reload' for projects)
  chiib-rpc tree | logs | state     Query a live remote inspector target

Global flags:
  --json                            Machine-readable JSON output
  --target <desktop|adb_serial>     Select deployment target
  --session <id|pid|app>            Select live session
  --host <h> --port <p> --token <t> Connect directly to a remote inspector
  --version / -v                    Print chiib version`)
}

main :: proc() {
	os.exit(run())
}

print_json :: proc(v: any) {
	b, err := json.marshal(v, {pretty = true, use_enum_names = true}, context.temp_allocator)
	if err != nil {
		fmt.println(`{"ok":false,"error":"json marshal failed"}`)
		return
	}
	fmt.println(string(b))
}

fail :: proc(o: ^Opts, message: string, code := 1) -> int {
	if o.as_json {
		Out :: struct {
			ok:    bool   `json:"ok"`,
			error: string `json:"error"`,
		}
		print_json(Out{ok = false, error = message})
	} else {
		fmt.eprintf("chiib: %s\n", message)
	}
	return code
}

resolve_remote_session :: proc(o: ^Opts) -> (dev.Session, bool) {
	if o.port > 0 {
		return dev.Session{
			id    = fmt.tprintf("direct:%d", o.port),
			kind  = .Remote_Inspect,
			host  = len(o.host) > 0 ? o.host : "127.0.0.1",
			port  = o.port,
			token = o.token,
		}, true
	}
	sessions := dev.discover_sessions(context.temp_allocator)
	if s, ok := dev.resolve_session(sessions[:], o.session, .Remote_Inspect); ok {
		return s, true
	}
	return {}, false
}

resolve_manifest_defaults :: proc(o: ^Opts) -> (m: dev.Manifest, proj_dir: string, has_manifest: bool) {
	start := len(o.pos) > 0 ? o.pos[0] : ""
	if mp, pdir, ok := dev.find_manifest(start, context.temp_allocator); ok {
		if loaded, lok := dev.load_manifest(mp, context.temp_allocator); lok {
			return loaded, pdir, true
		}
	}
	return {}, "", false
}

cmd_devices :: proc(o: ^Opts) -> int {
	targets := dev.discover_targets(context.temp_allocator)
	if o.as_json {
		print_json(targets[:])
		return 0
	}
	for t in targets {
		fmt.printf("%-18s  %-16v  %-10s  %-8s  %s\n", t.id, t.kind, t.state, t.abi, t.name)
	}
	return 0
}

cmd_sessions :: proc(o: ^Opts) -> int {
	sessions := dev.discover_sessions(context.temp_allocator)
	if o.as_json {
		print_json(sessions[:])
		return 0
	}
	if len(sessions) == 0 {
		fmt.println("No live chiib sessions found.")
		return 0
	}
	for s in sessions {
		kind_s := s.kind == .Hot_Host ? "hot" : "inspect"
		fmt.printf("%-22s  %-8s  pid=%-7d  %s:%-5d  (%s)  %s\n",
			s.id, kind_s, s.pid, s.host, s.port, s.platform, s.app)
	}
	return 0
}

cmd_new :: proc(o: ^Opts) -> int {
	if len(o.pos) == 0 { return fail(o, "new: missing <dir>", 2) }
	lang := dev.Scaffold_Lang.Odin
	plat := dev.Scaffold_Platform.Desktop

	switch strings.to_lower(o.lang, context.temp_allocator) {
	case "":
	case "odin": lang = .Odin
	case "luau": lang = .Luau
	case:
		return fail(o, fmt.tprintf("new: unknown --lang '%s' (expected odin|luau)", o.lang), 2)
	}

	switch strings.to_lower(o.platform, context.temp_allocator) {
	case "":
	case "desktop": plat = .Desktop
	case "mobile":  plat = .Mobile
	case "both":    plat = .Both
	case:
		return fail(o, fmt.tprintf("new: unknown --platform '%s' (expected desktop|mobile|both)", o.platform), 2)
	}

	ok, err_msg := dev.scaffold_project({
		dir          = o.pos[0],
		name         = o.app_name,
		android_pkg  = o.android_pkg,
		vendor_chiib = !o.no_vendor,
		lang         = lang,
		platform     = plat,
	}, context.temp_allocator)
	if !ok { return fail(o, fmt.tprintf("new: %s", err_msg)) }
	if o.as_json {
		Out :: struct {
			ok:       bool   `json:"ok"`,
			dir:      string `json:"dir"`,
			lang:     string `json:"lang"`,
			platform: string `json:"platform"`,
		}
		lang_name := lang == .Luau ? "luau" : "odin"
		plat_name := "desktop"
		switch plat {
		case .Desktop: plat_name = "desktop"
		case .Mobile:  plat_name = "mobile"
		case .Both:    plat_name = "both"
		}
		print_json(Out{ok = true, dir = o.pos[0], lang = lang_name, platform = plat_name})
	} else {
		fmt.printf("Created chiib project at %s (%v / %v)\n", o.pos[0], lang, plat)
	}
	return 0
}

cmd_sync_types :: proc(o: ^Opts) -> int {
	dir := len(o.pos) > 0 ? o.pos[0] : ""
	if len(dir) == 0 {
		if _, pdir, ok := dev.find_manifest("", context.temp_allocator); ok {
			dir = pdir
		} else if wd, err := os.get_working_directory(context.temp_allocator); err == nil {
			dir = wd
		}
	}
	if !dev.write_luau_defs(dir) {
		return fail(o, fmt.tprintf("sync-types: failed to write %s/.chiib/chiib.d.luau", dir))
	}
	if o.as_json {
		Out :: struct {
			ok:   bool   `json:"ok"`,
			path: string `json:"path"`,
		}
		print_json(Out{ok = true, path = fmt.tprintf("%s/.chiib/chiib.d.luau", dir)})
	} else {
		fmt.printf("Wrote %s/.chiib/chiib.d.luau\n", dir)
	}
	return 0
}

cmd_sync_scripts :: proc(o: ^Opts) -> int {
	dir := len(o.pos) > 0 ? o.pos[0] : ""
	if len(dir) == 0 {
		if _, pdir, ok := dev.find_manifest("", context.temp_allocator); ok {
			dir = pdir
		} else if wd, err := os.get_working_directory(context.temp_allocator); err == nil {
			dir = wd
		}
	}
	ok, err_msg := dev.write_scripts_bundle(dir, context.temp_allocator)
	if !ok { return fail(o, fmt.tprintf("sync-scripts: %s", err_msg)) }
	if o.as_json {
		Out :: struct { ok: bool `json:"ok"`, path: string `json:"path"` }
		print_json(Out{ok = true, path = fmt.tprintf("%s/src/scripts_bundle.odin", dir)})
	} else {
		fmt.printf("Wrote %s/src/scripts_bundle.odin\n", dir)
	}
	return 0
}

cmd_manifest :: proc(o: ^Opts) -> int {
	m, pdir, ok := resolve_manifest_defaults(o)
	if !ok { return fail(o, "manifest: no chiib.json found") }
	if o.as_json {
		print_json(m)
		return 0
	}
	lang := dev.manifest_project_lang(&m)
	if lang == .Unknown {
		entry := len(m.entry) > 0 ? m.entry : "src"
		lang = dev.detect_app_project_lang(fmt.tprintf("%s/%s", pdir, entry), context.temp_allocator)
	}
	lang_name := "unknown"
	switch lang {
	case .Odin: lang_name = "odin"
	case .Luau: lang_name = "luau"
	case .Unknown:
	}
	fmt.printf("project:     %s (%s)\n", m.name, pdir)
	if len(m.chiib_version) > 0 { fmt.printf("chiib_ver:   %s\n", m.chiib_version) }
	fmt.printf("lang:        %s\n", lang_name)
	fmt.printf("entry:       %s\n", m.entry)
	if len(m.luau_entry) > 0 { fmt.printf("luau_entry:  %s\n", m.luau_entry) }
	if len(m.android.pkg) > 0 { fmt.printf("android.pkg: %s\n", m.android.pkg) }
	if len(m.android.manifest) > 0 { fmt.printf("android.xml: %s\n", m.android.manifest) }
	if len(m.android.abis) > 0 { fmt.printf("android.abi: %s\n", strings.join(m.android.abis, ", ", context.temp_allocator)) }
	return 0
}

cmd_build_apk :: proc(o: ^Opts) -> int {
	m, pdir, has_m := resolve_manifest_defaults(o)
	app_dir := len(o.pos) > 0 ? o.pos[0] : ""
	if len(app_dir) == 0 && has_m {
		entry := len(m.entry) > 0 ? m.entry : "src"
		app_dir = fmt.tprintf("%s/%s", pdir, entry)
	}
	if len(app_dir) == 0 { return fail(o, "build-apk: missing <app_dir> (and no chiib.json found)", 2) }
	abis: []string
	if len(o.abi) > 0 {
		abis = strings.split(o.abi, ",", context.temp_allocator)
	} else if has_m && len(m.android.abis) > 0 {
		abis = m.android.abis
	}
	apk, ok, err_msg := dev.build_android_apk_native({
		app_dir       = app_dir,
		out_apk       = o.out_path,
		abis          = abis,
		manifest_path = o.android_manifest,
		validation    = o.validation,
		inspect       = o.inspect_def,
	}, context.temp_allocator)
	if !ok { return fail(o, fmt.tprintf("build-apk: %s", err_msg)) }
	if o.as_json {
		Out :: struct {
			ok:  bool   `json:"ok"`,
			apk: string `json:"apk"`,
		}
		print_json(Out{ok = true, apk = apk})
	} else {
		fmt.printf("built APK: %s\n", apk)
	}
	return 0
}

cmd_run :: proc(o: ^Opts) -> int {
	m, pdir, has_m := resolve_manifest_defaults(o)
	app_dir := len(o.pos) > 0 ? o.pos[0] : ""
	if len(app_dir) == 0 && has_m {
		entry := len(m.entry) > 0 ? m.entry : "src"
		app_dir = fmt.tprintf("%s/%s", pdir, entry)
	}
	if len(app_dir) == 0 { return fail(o, "run: missing <app_dir> (and no chiib.json found)", 2) }
	project_lang := dev.Project_Lang.Unknown
	if has_m { project_lang = dev.manifest_project_lang(&m) }
	if project_lang == .Unknown { project_lang = dev.detect_app_project_lang(app_dir, context.temp_allocator) }
	use_hot := o.use_hot
	if project_lang == .Luau {
		if v, explicit := use_hot.?; explicit && v {
			return fail(o, "run: Luau projects reload with `chiib reload` / `chiib push`; --hot (chiib-hot) is for Odin projects", 2)
		}
		use_hot = false
	} else if use_hot == nil && has_m {
		use_hot = m.hot
	}
	backend := len(o.backend) > 0 ? o.backend : (has_m ? m.backend : "")
	abis: []string
	if len(o.abi) > 0 {
		abis = strings.split(o.abi, ",", context.temp_allocator)
	} else if has_m && len(m.android.abis) > 0 {
		abis = m.android.abis
	}

	cfg := dev.Run_Config{
		app_dir     = app_dir,
		target_id   = len(o.target) > 0 ? o.target : "desktop",
		use_hot     = use_hot,
		backend     = backend,
		abis        = abis,
		android_pkg = has_m ? m.android.pkg : "",
		inspect     = o.inspect_def,
	}
	if cfg.target_id != "desktop" {
		if !o.as_json {
			fmt.printf("chiib: building & deploying %s to Android target %s...\n", cfg.app_dir, cfg.target_id)
		}
		host_port, ok, err_msg := dev.run_android_app(cfg, context.temp_allocator)
		if !ok { return fail(o, fmt.tprintf("run: %s", err_msg)) }
		if o.as_json {
			Out :: struct {
				ok:     bool   `json:"ok"`,
				target: string `json:"target"`,
				app:    string `json:"app"`,
				port:   int    `json:"port,omitempty"`,
			}
			print_json(Out{ok = true, target = cfg.target_id, app = cfg.app_dir, port = host_port})
		} else if o.inspect_def {
			if host_port > 0 {
				fmt.printf("chiib: launched on %s (remote inspector forwarded on 127.0.0.1:%d)\n", cfg.target_id, host_port)
			} else {
				fmt.printf("chiib: launched on %s (remote inspector forwarding failed; use chiib android forward)\n", cfg.target_id)
			}
		} else {
			fmt.printf("chiib: launched on %s (remote inspector disabled; pass --inspect for dev builds)\n", cfg.target_id)
		}
		return 0
	}

	if o.as_json {
		proc_h, err_msg := dev.start_desktop_app(cfg, false, context.temp_allocator)
		if len(err_msg) > 0 { return fail(o, fmt.tprintf("run: %s", err_msg)) }
		Out :: struct {
			ok:     bool   `json:"ok"`,
			target: string `json:"target"`,
			app:    string `json:"app"`,
			pid:    int    `json:"pid,omitempty"`,
		}
		print_json(Out{ok = true, target = "desktop", app = cfg.app_dir, pid = proc_h.pid})
		return 0
	}
	proc_h, err_msg := dev.start_desktop_app(cfg, true, context.temp_allocator)
	if len(err_msg) > 0 { return fail(o, fmt.tprintf("run: %s", err_msg)) }
	state, werr := os.process_wait(proc_h.handle)
	if werr != nil { return fail(o, "run: failed waiting for desktop app") }
	return state.exit_code
}

cmd_reload :: proc(o: ^Opts) -> int {
	m, pdir, has_m := resolve_manifest_defaults(o)
	arg := len(o.pos) > 0 ? o.pos[0] : ""
	lang := dev.Project_Lang.Unknown
	if has_m { lang = dev.manifest_project_lang(&m) }
	if strings.has_suffix(strings.to_lower(arg, context.temp_allocator), ".luau") {
		lang = .Luau
	}
	if lang == .Unknown {
		app_dir := ""
		if has_m {
			entry := len(m.entry) > 0 ? m.entry : "src"
			app_dir = fmt.tprintf("%s/%s", pdir, entry)
		} else if len(arg) > 0 {
			app_dir = arg
		}
		if len(app_dir) > 0 {
			lang = dev.detect_app_project_lang(app_dir, context.temp_allocator)
		}
	}
	if lang == .Luau {
		return cmd_push(o)
	}

	sessions := dev.discover_sessions(context.temp_allocator)
	defer dev.sessions_destroy(&sessions, context.temp_allocator)
	found := false
	sess: dev.Session
	if len(o.session) > 0 {
		sess, found = dev.resolve_session(sessions[:], o.session, .Hot_Host)
	} else {
		if has_m && len(m.name) > 0 {
			sess, found = dev.resolve_session(sessions[:], m.name, .Hot_Host)
		}
		if !found {
			sess, found = dev.resolve_session(sessions[:], "", .Hot_Host)
		}
	}
	if !found {
		return fail(o, "reload: no live chiib-hot host found for Odin project (run with --hot; Luau apps reload via `chiib reload <file.luau>`)")
	}
	reply, rok := dev.hot_ipc_call(sess, "reload", "", "", context.temp_allocator)
	if !rok { return fail(o, "reload: chiib-hot IPC reload failed") }
	Resp :: struct {
		ok:         bool   `json:"ok"`,
		error:      string `json:"error"`,
		generation: u64    `json:"generation"`,
		reloads:    u64    `json:"reloads"`,
	}
	resp: Resp
	if uerr := json.unmarshal(reply, &resp, allocator = context.temp_allocator); uerr != nil {
		return fail(o, "reload: invalid chiib-hot response")
	}
	if !resp.ok { return fail(o, fmt.tprintf("reload: %s", resp.error)) }
	if o.as_json {
		Out :: struct {
			ok:         bool   `json:"ok"`,
			mode:       string `json:"mode"`,
			session:    string `json:"session"`,
			generation: u64    `json:"generation"`,
			reloads:    u64    `json:"reloads"`,
		}
		print_json(Out{ok = true, mode = "odin-hot", session = sess.id, generation = resp.generation, reloads = resp.reloads})
	} else {
		fmt.printf("hot reloaded %s (generation %d, reloads %d)\n", sess.id, resp.generation, resp.reloads)
	}
	return 0
}

cmd_push :: proc(o: ^Opts) -> int {
	m, pdir, has_m := resolve_manifest_defaults(o)
	path := len(o.pos) > 0 ? o.pos[0] : ""
	scripts_root := ""
	entry := ""

	if has_m {
		manifest_entry := pdir
		if len(m.luau_entry) > 0 {
			manifest_entry = fmt.tprintf("%s/%s", pdir, m.luau_entry)
		}
		scripts_guess := fmt.tprintf("%s/scripts", pdir)
		if len(m.luau_entry) > 0 && os.exists(scripts_guess) {
			scripts_root = scripts_guess
			entry = strings.trim_prefix(m.luau_entry, "scripts/")
		} else if len(m.luau_entry) > 0 {
			scripts_root = filepath.dir(manifest_entry)
			entry = filepath.base(manifest_entry)
		}
		if len(path) == 0 && len(m.luau_entry) > 0 { path = manifest_entry }
	} else if len(path) == 0 {
		if mp, ppdir, ok := dev.find_manifest("", context.temp_allocator); ok {
			_ = mp
			if lm, lok := dev.load_manifest(mp, context.temp_allocator); lok && len(lm.luau_entry) > 0 {
				pdir = ppdir
				has_m = true
				path = fmt.tprintf("%s/%s", pdir, lm.luau_entry)
				scripts_guess := fmt.tprintf("%s/scripts", pdir)
				if os.exists(scripts_guess) {
					scripts_root = scripts_guess
					entry = strings.trim_prefix(lm.luau_entry, "scripts/")
				} else {
					scripts_root = filepath.dir(path)
					entry = filepath.base(path)
				}
			}
		}
	}
	if len(path) == 0 { return fail(o, "push: missing <file.luau> (and no luau_entry in chiib.json)", 2) }
	if _, err := os.stat(path, context.temp_allocator); err != nil {
		return fail(o, fmt.tprintf("push: file not found: %s", path))
	}
	if len(scripts_root) == 0 {
		scripts_root = filepath.dir(path)
	}
	if len(entry) == 0 {
		entry = filepath.base(path)
	}
	if len(o.module_name) > 0 { entry = o.module_name }

	do_one := proc(o: ^Opts, path, scripts_root, entry: string) -> bool {
		sess, ok := resolve_remote_session(o)
		if !ok {
			if o.as_json {
				Out_Err :: struct { ok: bool `json:"ok"`, error: string `json:"error"` }
				print_json(Out_Err{ok = false, error = "push: no live remote inspector session found"})
			} else {
				fmt.eprintln("chiib: push: no live remote inspector session found")
			}
			return false
		}
		files, cerr := dev.collect_luau_scripts(scripts_root, context.allocator)
		if len(cerr) > 0 {
			if !o.as_json { fmt.eprintf("chiib: push: %s\n", cerr) }
			return false
		}
		defer dev.free_luau_scripts(files, context.allocator)
		has_entry := false
		for f in files { if f.name == entry { has_entry = true } }
		if !has_entry {
			msg := fmt.tprintf("push: entry script '%s' not found under %s", entry, scripts_root)
			if o.as_json {
				Out_Err :: struct { ok: bool `json:"ok"`, error: string `json:"error"` }
				print_json(Out_Err{ok = false, error = msg})
			} else {
				fmt.eprintf("chiib: %s\n", msg)
			}
			return false
		}
		pok, perr := dev.push_luau_bundle(sess, "app", entry, files, context.temp_allocator, o.fresh)
		if !pok {
			if o.as_json {
				Out_Err :: struct { ok: bool `json:"ok"`, error: string `json:"error"` }
				print_json(Out_Err{ok = false, error = fmt.tprintf("push: %s", perr)})
			} else {
				fmt.eprintf("chiib: push: %s\n", perr)
			}
			return false
		}
		if o.as_json {
			Out :: struct {
				ok:     bool   `json:"ok"`,
				file:   string `json:"file"`,
				app:    string `json:"app"`,
				host:   string `json:"host"`,
				port:   int    `json:"port"`,
				scripts: int  `json:"scripts"`,
			}
			print_json(Out{ok = true, file = path, app = sess.app, host = sess.host, port = sess.port, scripts = len(files)})
		} else {
			fmt.printf("pushed %s (%d scripts) -> %s (%s:%d)\n", entry, len(files), sess.app, sess.host, sess.port)
		}
		return true
	}

	if !o.watch {
		return do_one(o, path, scripts_root, entry) ? 0 : 1
	}

	if !o.as_json { fmt.printf("chiib: watching %s (Ctrl-C to stop)...\n", scripts_root) }
	last_fp, _ := dev.luau_scripts_fingerprint(scripts_root)
	_ = do_one(o, path, scripts_root, entry)
	for {
		time.sleep(150 * time.Millisecond)
		if fp, ok := dev.luau_scripts_fingerprint(scripts_root); ok && fp != last_fp {
			last_fp = fp
			_ = do_one(o, path, scripts_root, entry)
		}
	}
}

cmd_devtools :: proc(o: ^Opts) -> int {
	bin, ok := dev.find_tool_binary("chiib-inspect", context.temp_allocator)
	if !ok { return fail(o, "devtools: chiib-inspect binary not found (run sh scripts/install-tools.sh)") }
	argv := make([dynamic]string, 0, 8, context.temp_allocator)
	append(&argv, bin)
	if len(o.app_arg) > 0 { append(&argv, "--app", o.app_arg) }
	if len(o.session) > 0 { append(&argv, "--session", o.session) }
	if o.port > 0 { append(&argv, "--port", fmt.tprintf("%d", o.port)) }
	if len(o.host) > 0 { append(&argv, "--host", o.host) }
	if len(o.token) > 0 { append(&argv, "--token", o.token) }
	_, perr := os.process_start(os.Process_Desc{command = argv[:]})
	if perr != nil { return fail(o, fmt.tprintf("devtools: failed to launch %s (%v)", bin, perr)) }
	return 0
}

cmd_open :: proc(o: ^Opts) -> int {
	if len(o.pos) == 0 { return fail(o, "open: missing <file>[:<line>]", 2) }
	raw := o.pos[0]
	file := raw
	line := 1
	if idx := strings.last_index_byte(raw, ':'); idx > 0 {
		if n, ok := strconv.parse_int(raw[idx + 1:]); ok {
			file = raw[:idx]
			line = n
		}
	}
	kind := dev.Editor_Kind.Auto
	switch o.editor {
	case "code", "vscode": kind = .VSCode
	case "zed":            kind = .Zed
	}
	if !dev.open_in_editor(file, line, kind) {
		return fail(o, fmt.tprintf("open: no supported editor found for %s:%d", file, line))
	}
	return 0
}

cmd_doctor :: proc(o: ^Opts) -> int {
	checks := dev.run_doctor(context.temp_allocator)
	if o.as_json {
		print_json(checks[:])
		return 0
	}
	has_missing := false
	for c in checks {
		tag := "[OK]  "
		switch c.status {
		case .Ok:      tag = "[OK]  "
		case .Warn:    tag = "[WARN]"
		case .Missing: tag = "[MISS]"; has_missing = true
		}
		fmt.printf("%s %-18s  %s\n", tag, c.name, c.detail)
		if len(c.hint) > 0 { fmt.printf("       -> %s\n", c.hint) }
	}
	return has_missing ? 1 : 0
}

cmd_android_forward :: proc(o: ^Opts) -> int {
	target := o.target
	if len(target) == 0 || target == "desktop" {
		targets := dev.discover_targets(context.temp_allocator)
		found := ""
		cnt := 0
		for t in targets {
			if t.kind != .Desktop && t.state == "device" {
				found = t.id
				cnt += 1
			}
		}
		if cnt == 0 { return fail(o, "android forward: no connected Android device found (pass --target)") }
		if cnt > 1 { return fail(o, "android forward: multiple Android devices connected (pass --target)") }
		target = found
	}
	device_port := o.device_port
	token := len(o.token) > 0 ? o.token : remote.DEV_TOKEN
	app := ""
	ann, has_ann := dev.adb_discover_inspect_announcement(target, "", 0, context.temp_allocator)
	if has_ann {
		if device_port <= 0 {
			device_port = ann.port
			token = len(o.token) > 0 ? o.token : ann.token
			app = ann.app
		} else if ann.port == device_port {
			if len(o.token) == 0 { token = ann.token }
			app = ann.app
		}
	}
	if device_port <= 0 { device_port = 9229 }
	if device_port > 65535 {
		if has_ann { dev.destroy_inspect_announcement(&ann, context.temp_allocator) }
		return fail(o, "android forward: invalid device port")
	}
	port: int
	fok: bool
	if o.port > 0 {
		if o.port > 65535 {
			if has_ann { dev.destroy_inspect_announcement(&ann, context.temp_allocator) }
			return fail(o, "android forward: invalid host port")
		}
		_ = dev.adb_forward_remove(target, o.port)
		port = o.port
		fok = dev.adb_forward(target, port, device_port)
	} else {
		port, fok = dev.adb_forward_auto(target, device_port, 9229)
	}
	if !fok {
		if has_ann { dev.destroy_inspect_announcement(&ann, context.temp_allocator) }
		return fail(o, fmt.tprintf("android forward: adb forward failed for %s", target))
	}
	_ = dev.write_forward_record({
		serial      = target,
		host_port   = port,
		device_port = device_port,
		token       = token,
		app         = app,
	})
	if has_ann { dev.destroy_inspect_announcement(&ann, context.temp_allocator) }
	if o.as_json {
		Out :: struct {
			ok:          bool   `json:"ok"`,
			target:      string `json:"target"`,
			port:        int    `json:"port"`,
			device_port: int    `json:"device_port"`,
		}
		print_json(Out{ok = true, target = target, port = port, device_port = device_port})
	} else {
		fmt.printf("Forwarded 127.0.0.1:%d -> %s:%d\n", port, target, device_port)
	}
	return 0
}

cmd_android :: proc(o: ^Opts) -> int {
	if len(o.pos) == 0 {
		return fail(o, "android: missing subcommand (pair|connect|emulators|emulator|forward|qr-start|mdns-find)", 2)
	}
	sub := o.pos[0]
	args := o.pos[1:]
	switch sub {
	case "pair":
		if len(args) < 2 { return fail(o, "android pair: usage: chiib android pair <addr> <code>", 2) }
		ok, msg := dev.adb_pair(args[0], args[1], context.temp_allocator)
		if o.as_json {
			Out :: struct {
				ok:      bool   `json:"ok"`,
				message: string `json:"message"`,
			}
			print_json(Out{ok = ok, message = msg})
		} else if len(msg) > 0 {
			fmt.println(msg)
		}
		return ok ? 0 : 1
	case "connect":
		if len(args) < 1 { return fail(o, "android connect: usage: chiib android connect <addr>", 2) }
		ok, msg := dev.adb_connect(args[0], context.temp_allocator)
		if o.as_json {
			Out :: struct {
				ok:      bool   `json:"ok"`,
				message: string `json:"message"`,
			}
			print_json(Out{ok = ok, message = msg})
		} else if len(msg) > 0 {
			fmt.println(msg)
		}
		return ok ? 0 : 1
	case "emulators":
		avds := dev.list_avds(context.temp_allocator)
		defer dev.avds_destroy(&avds, context.temp_allocator)
		if o.as_json {
			Out :: struct {
				avds: []string `json:"avds"`,
			}
			print_json(Out{avds = avds[:]})
		} else {
			for a in avds { fmt.println(a) }
		}
		return 0
	case "emulator":
		if len(args) < 1 { return fail(o, "android emulator: usage: chiib android emulator <avd>", 2) }
		ok, err_msg := dev.launch_emulator(args[0], context.temp_allocator)
		if !ok { return fail(o, fmt.tprintf("android emulator: %s", err_msg)) }
		if o.as_json {
			Out :: struct {
				ok:  bool   `json:"ok"`,
				avd: string `json:"avd"`,
			}
			print_json(Out{ok = true, avd = args[0]})
		} else {
			fmt.printf("Launching emulator \"%s\"...\n", args[0])
		}
		return 0
	case "forward":
		return cmd_android_forward(o)
	case "qr-start":
		info := dev.qr_pair_info_start(context.temp_allocator)
		if o.as_json {
			Out :: struct {
				service:  string `json:"service"`,
				password: string `json:"password"`,
				payload:  string `json:"payload"`,
			}
			print_json(Out{service = info.service, password = info.password, payload = info.payload})
		} else {
			fmt.printf("service:  %s\npassword: %s\npayload:  %s\n", info.service, info.password, info.payload)
		}
		return 0
	case "mdns-find":
		if len(o.service_name) == 0 {
			return fail(o, "android mdns-find: missing --service <name>", 2)
		}
		endpoint, ok := dev.adb_mdns_find_pairing(o.service_name, context.temp_allocator)
		if o.as_json {
			Out :: struct {
				ok:       bool   `json:"ok"`,
				endpoint: string `json:"endpoint"`,
				error:    string `json:"error,omitempty"`,
			}
			if ok {
				print_json(Out{ok = true, endpoint = endpoint})
				return 0
			}
			print_json(Out{ok = false, error = "not found"})
			return 1
		}
		if ok {
			fmt.println(endpoint)
			return 0
		}
		return 1
	case "bench":
		app_dir := len(args) > 0 ? args[0] : o.app_arg
		if len(app_dir) == 0 { app_dir = "." }
		abis: []string
		if len(o.abi) > 0 { abis = {o.abi} }
		rep, ok, err_msg := dev.run_android_bench(dev.Android_Bench_Opts{
			app_dir       = app_dir,
			apk_path      = o.apk_path,
			pkg           = o.android_pkg,
			serial        = o.target,
			runs          = o.bench_runs,
			apk_only      = o.apk_only,
			perfetto_out  = o.perfetto_out,
			perfetto_ms   = o.perfetto_ms,
			abis          = abis,
			manifest_path = o.android_manifest,
		}, context.temp_allocator)
		if !ok { return fail(o, fmt.tprintf("android bench: %s", err_msg)) }
		if o.as_json {
			print_json(rep)
			return 0
		}
		fmt.printf("APK size (%s): %.2f MiB (native %.2f MiB, dex %.1f KiB, assets %.1f KiB, res %.1f KiB, entries %d)\n",
			rep.apk.apk_path,
			f64(rep.apk.total_bytes) / (1024.0 * 1024.0),
			f64(rep.apk.native_lib_bytes) / (1024.0 * 1024.0),
			f64(rep.apk.dex_bytes) / 1024.0,
			f64(rep.apk.assets_bytes) / 1024.0,
			f64(rep.apk.res_bytes + rep.apk.arsc_bytes) / 1024.0,
			rep.apk.entry_count)
		if rep.ttid_ms.count > 0 {
			fmt.printf("Cold start TTID (%d runs): min=%.1fms p50=%.1fms p90=%.1fms max=%.1fms iqr=%.1fms\n",
				rep.ttid_ms.count, rep.ttid_ms.min, rep.ttid_ms.p50, rep.ttid_ms.p90, rep.ttid_ms.max, rep.ttid_ms.iqr)
		}
		if rep.ttfd_ms.count > 0 {
			fmt.printf("Cold start TTFD (%d runs): min=%.1fms p50=%.1fms p90=%.1fms max=%.1fms iqr=%.1fms\n",
				rep.ttfd_ms.count, rep.ttfd_ms.min, rep.ttfd_ms.p50, rep.ttfd_ms.p90, rep.ttfd_ms.max, rep.ttfd_ms.iqr)
		}
		if rep.gfxinfo.total_frames > 0 || rep.gfxinfo.frame_ms.count > 0 {
			fmt.printf("Frames: total=%d janky=%d (%.1f%%) p50=%.2fms p90=%.2fms p99=%.2fms\n",
				rep.gfxinfo.total_frames, rep.gfxinfo.janky_frames, rep.gfxinfo.jank_pct,
				rep.gfxinfo.frame_ms.p50, rep.gfxinfo.frame_ms.p90, rep.gfxinfo.frame_ms.p99)
		}
		if rep.meminfo.total_pss_kb > 0 {
			fmt.printf("Memory: total_pss=%.1f MiB native_heap=%.1f MiB graphics=%.1f MiB\n",
				f64(rep.meminfo.total_pss_kb) / 1024.0,
				f64(rep.meminfo.native_heap_kb) / 1024.0,
				f64(rep.meminfo.graphics_kb) / 1024.0)
		}
		if len(rep.perfetto_trace) > 0 {
			fmt.printf("Perfetto trace: %s\n", rep.perfetto_trace)
		}
		return 0
	case:
		return fail(o, fmt.tprintf("android: unknown subcommand '%s'", sub), 2)
	}
}

cmd_stop :: proc(o: ^Opts) -> int {
	if o.pid > 0 {
		p, oerr := os.process_open(o.pid)
		if oerr != nil { return fail(o, fmt.tprintf("stop: cannot open pid %d: %v", o.pid, oerr)) }
		_ = os.process_kill(p)
		_, _ = os.process_wait(p)
		if o.as_json {
			Out :: struct { ok: bool `json:"ok"`, pid: int `json:"pid"` }
			print_json(Out{ok = true, pid = o.pid})
		} else {
			fmt.printf("stopped pid %d\n", o.pid)
		}
		return 0
	}
	m, pdir, has_m := resolve_manifest_defaults(o)
	target := o.target
	if len(target) > 0 && target != "desktop" {
		pkg := len(o.android_pkg) > 0 ? o.android_pkg : (has_m ? m.android.pkg : "")
		if len(pkg) == 0 { return fail(o, "stop: no android package (set android.package in chiib.json or pass --package)") }
		ok, msg := dev.adb_force_stop(target, pkg, context.temp_allocator)
		if !ok { return fail(o, fmt.tprintf("stop: %s", msg)) }
		if o.as_json {
			Out :: struct { ok: bool `json:"ok"`, target: string `json:"target"`, pkg: string `json:"package"` }
			print_json(Out{ok = true, target = target, pkg = pkg})
		} else {
			fmt.println(msg)
		}
		return 0
	}
	// Desktop: ask a live chiib-hot host (matching --session/app or unique) to quit.
	sessions := dev.discover_sessions(context.temp_allocator)
	defer dev.sessions_destroy(&sessions, context.temp_allocator)
	sel := o.session
	if len(sel) == 0 && has_m && len(m.name) > 0 { sel = m.name }
	if s, ok := dev.resolve_session(sessions[:], sel, .Hot_Host); ok {
		_, rok := dev.hot_ipc_call(s, "quit", "", "", context.temp_allocator)
		if !rok { return fail(o, "stop: chiib-hot IPC quit failed") }
		if o.as_json {
			Out :: struct { ok: bool `json:"ok"`, session: string `json:"session"` }
			print_json(Out{ok = true, session = s.id})
		} else {
			fmt.printf("stopped chiib-hot host %s\n", s.id)
		}
		return 0
	}
	return fail(o, "stop: no live chiib-hot host found; pass --pid <pid> or --target <adb_serial>")
}

cmd_debug :: proc(o: ^Opts) -> int {
	m, pdir, has_m := resolve_manifest_defaults(o)
	app_dir := len(o.pos) > 0 ? o.pos[0] : ""
	if len(app_dir) == 0 && has_m {
		entry := len(m.entry) > 0 ? m.entry : "src"
		app_dir = fmt.tprintf("%s/%s", pdir, entry)
	}
	if len(app_dir) == 0 { return fail(o, "debug: missing <app_dir> (and no chiib.json found)", 2) }
	target := len(o.target) > 0 ? o.target : "desktop"
	if target != "desktop" {
		ndk, ok_ndk := dev.find_android_ndk(context.temp_allocator)
		if !ok_ndk || len(ndk) == 0 {
			return fail(o, "debug: Android NDK not found (install NDK in Android Studio SDK Manager)")
		}
		abi_dir := o.abi == "x86_64" ? "x86_64" : "aarch64"
		find_st, find_out, _, ferr := os.process_exec(os.Process_Desc{
			command = {"find", ndk, "-path", fmt.tprintf("*/%s/lldb-server", abi_dir), "-type", "f"},
		}, context.temp_allocator)
		srv_path := strings.trim_space(string(find_out))
		if ferr != nil || find_st.exit_code != 0 || len(srv_path) == 0 {
			return fail(o, fmt.tprintf("debug: lldb-server (%s) not found under %s", abi_dir, ndk))
		}
		if nl := strings.index_byte(srv_path, '\n'); nl >= 0 { srv_path = srv_path[:nl] }
		adb_bin, adb_ok := dev.find_tool_binary("adb", context.temp_allocator)
		if !adb_ok { return fail(o, "debug: adb not found") }
		_, _, _, _ = os.process_exec(os.Process_Desc{command = {adb_bin, "-s", target, "push", srv_path, "/data/local/tmp/lldb-server"}}, context.temp_allocator)
		_, _, _, _ = os.process_exec(os.Process_Desc{command = {adb_bin, "-s", target, "shell", "chmod", "+x", "/data/local/tmp/lldb-server"}}, context.temp_allocator)
		_ = dev.adb_forward(target, 5039, 5039)
		_, _ = os.process_start(os.Process_Desc{command = {adb_bin, "-s", target, "shell", "/data/local/tmp/lldb-server", "platform", "--listen", "*:5039"}})
		if o.as_json {
			Info :: struct { mode: string `json:"mode"`, connect: string `json:"connect"`, target: string `json:"target"` }
			print_json(Info{mode = "android", connect = "connect://127.0.0.1:5039", target = target})
		} else {
			fmt.printf("lldb-server listening on %s -> connect://127.0.0.1:5039\n", target)
		}
		return 0
	}

	if bok, berr := dev.ensure_project_scripts_bundle(app_dir); !bok {
		return fail(o, fmt.tprintf("debug: %s", berr))
	}
	root, _ := dev.find_chiib_root(app_dir, context.temp_allocator)
	odin_bin, ok_odin := dev.find_tool_binary("odin", context.temp_allocator)
	if !ok_odin { return fail(o, "debug: odin not found") }
	out_bin := fmt.tprintf("%s/chiib-debug-bin", os.temp_dir(context.temp_allocator))
	cmd := make([dynamic]string, 0, 8, context.temp_allocator)
	append(&cmd, odin_bin, "build", app_dir, "-debug", "-o:none", fmt.tprintf("-out:%s", out_bin))
	if len(root) > 0 { append(&cmd, fmt.tprintf("-collection:chiib=%s", root)) }
	if o.inspect_def { append(&cmd, "-define:CHIIB_INSPECT=true") }
	st, out_b, err_b, perr := os.process_exec(os.Process_Desc{command = cmd[:]}, context.temp_allocator)
	if perr != nil || st.exit_code != 0 {
		msg := len(err_b) > 0 ? string(err_b) : string(out_b)
		return fail(o, fmt.tprintf("debug: build failed: %s", strings.trim_space(msg)))
	}
	if o.as_json {
		Info :: struct { mode: string `json:"mode"`, program: string `json:"program"` }
		print_json(Info{mode = "desktop", program = out_bin})
	} else {
		fmt.printf("Built debug binary: %s\nRun with: lldb %s\n", out_bin, out_bin)
	}
	return 0
}

cmd_config :: proc(o: ^Opts) -> int {
	cfg := dev.load_user_config(context.temp_allocator)
	changed := false
	if sdk, ok := o.android_sdk.?; ok {
		cfg.android_sdk = sdk
		changed = true
	}
	if ndk, ok := o.android_ndk.?; ok {
		cfg.android_ndk = ndk
		changed = true
	}
	if jdk, ok := o.java_home.?; ok {
		cfg.java_home = jdk
		changed = true
	}
	if changed && !dev.save_user_config(cfg) {
		return fail(o, "config: failed to write config file")
	}
	cfg_path, _ := dev.user_config_path(context.temp_allocator)
	eff_sdk, _ := dev.find_android_sdk(context.temp_allocator)
	eff_ndk, _ := dev.find_android_ndk(context.temp_allocator)
	eff_jdk, _ := dev.find_java_home(context.temp_allocator)
	if o.as_json {
		Out :: struct {
			config_path:           string `json:"config_path"`,
			android_sdk:           string `json:"android_sdk"`,
			android_ndk:           string `json:"android_ndk"`,
			java_home:             string `json:"java_home"`,
			effective_android_sdk: string `json:"effective_android_sdk"`,
			effective_android_ndk: string `json:"effective_android_ndk"`,
			effective_java_home:   string `json:"effective_java_home"`,
		}
		print_json(Out{
			config_path           = cfg_path,
			android_sdk           = cfg.android_sdk,
			android_ndk           = cfg.android_ndk,
			java_home             = cfg.java_home,
			effective_android_sdk = eff_sdk,
			effective_android_ndk = eff_ndk,
			effective_java_home   = eff_jdk,
		})
		return 0
	}
	fmt.printf("config file : %s\n", cfg_path)
	fmt.printf("android_sdk : %s (effective: %s)\n", len(cfg.android_sdk) > 0 ? cfg.android_sdk : "(auto)", len(eff_sdk) > 0 ? eff_sdk : "not found")
	fmt.printf("android_ndk : %s (effective: %s)\n", len(cfg.android_ndk) > 0 ? cfg.android_ndk : "(auto)", len(eff_ndk) > 0 ? eff_ndk : "not found")
	fmt.printf("java_home   : %s (effective: %s)\n", len(cfg.java_home) > 0 ? cfg.java_home : "(auto)", len(eff_jdk) > 0 ? eff_jdk : "not found")
	return 0
}

cmd_bindings :: proc(o: ^Opts) -> int {
	if len(o.pos) == 0 || o.pos[0] != "generate" {
		return fail(o, "usage: chiib bindings generate [<dir>] [--name N] [--out P]", 2)
	}
	dir := len(o.pos) > 1 ? o.pos[1] : "."
	out, ok, err := bindings_gen.generate(dir, {
		module_name = o.app_name,
		out_path    = o.out_path,
	})
	if !ok { return fail(o, fmt.tprintf("bindings generate: %s", err)) }
	if o.as_json {
		Out :: struct {
			ok:   bool   `json:"ok"`,
			path: string `json:"path"`,
		}
		print_json(Out{ok = true, path = out})
	} else {
		fmt.printf("Wrote %s\n", out)
	}
	return 0
}

cmd_theme :: proc(o: ^Opts) -> int {
	if len(o.pos) < 3 || o.pos[0] != "generate" || o.pos[1] != "material3" {
		return fail(o, "usage: chiib theme generate material3 <theme.json> --out P [--package P] [--name N]", 2)
	}
	if len(o.out_path) == 0 {
		return fail(o, "theme generate: --out is required", 2)
	}
	data, rerr := os.read_entire_file_from_path(o.pos[2], context.temp_allocator)
	if rerr != nil { return fail(o, fmt.tprintf("theme generate: cannot read %s", o.pos[2])) }
	theme, ok := m3.parse_theme_builder_json(data)
	if !ok { return fail(o, "theme generate: invalid Material Theme Builder JSON") }
	pkg := len(o.android_pkg) > 0 ? o.android_pkg : "theme"
	symbol := len(o.app_name) > 0 ? o.app_name : "theme"
	src := m3.emit_theme_odin(&theme, pkg, symbol, context.temp_allocator)
	if werr := os.write_entire_file(o.out_path, transmute([]u8)src); werr != nil {
		return fail(o, fmt.tprintf("theme generate: cannot write %s", o.out_path))
	}
	if o.as_json {
		Out :: struct {
			ok:   bool   `json:"ok"`,
			path: string `json:"path"`,
		}
		print_json(Out{ok = true, path = o.out_path})
	} else {
		fmt.printf("Wrote %s\n", o.out_path)
	}
	return 0
}

cmd_version :: proc(o: ^Opts) -> int {
	if o.as_json {
		Ver :: struct {
			name:    string `json:"name"`,
			version: string `json:"version"`,
		}
		print_json(Ver{name = "chiib", version = dev.CHIIB_VERSION})
		return 0
	}
	fmt.printf("chiib %s\n", dev.CHIIB_VERSION)
	return 0
}

run :: proc() -> int {
	args := os.args[1:]
	if len(args) == 0 {
		usage()
		return 2
	}

	o: Opts
	o.pos = make([dynamic]string, 0, 8, context.temp_allocator)

	for i := 0; i < len(args); {
		a := args[i]
		switch {
		case a == "-h" || a == "--help":
			usage()
			return 0
		case a == "-v" || a == "--version":
			o.cmd = "version"; i += 1
		case a == "--json":
			o.as_json = true; i += 1
		case a == "--hot":
			o.use_hot = true; i += 1
		case a == "--no-hot":
			o.use_hot = false; i += 1
		case a == "--no-vendor":
			o.no_vendor = true; i += 1
		case a == "--inspect":
			o.inspect_def = true; i += 1
		case a == "--validation":
			o.validation = true; i += 1
		case a == "--manifest" && i + 1 < len(args):
			o.android_manifest = args[i + 1]; i += 2
		case a == "--watch" || a == "-w":
			o.watch = true; i += 1
		case a == "--fresh":
			o.fresh = true; i += 1
		case a == "--apk-only":
			o.apk_only = true; i += 1
		case a == "--runs" && i + 1 < len(args):
			if n, ok := strconv.parse_int(args[i + 1]); ok { o.bench_runs = n }
			i += 2
		case a == "--apk" && i + 1 < len(args):
			o.apk_path = args[i + 1]; i += 2
		case a == "--perfetto" && i + 1 < len(args):
			o.perfetto_out = args[i + 1]; i += 2
		case a == "--perfetto-ms" && i + 1 < len(args):
			if n, ok := strconv.parse_int(args[i + 1]); ok { o.perfetto_ms = n }
			i += 2
		case a == "--pid" && i + 1 < len(args):
			if n, ok := strconv.parse_int(args[i + 1]); ok { o.pid = n }
			i += 2
		case a == "--target" && i + 1 < len(args):
			o.target = args[i + 1]; i += 2
		case a == "--session" && i + 1 < len(args):
			o.session = args[i + 1]; i += 2
		case a == "--host" && i + 1 < len(args):
			o.host = args[i + 1]; i += 2
		case a == "--port" && i + 1 < len(args):
			if p, ok := strconv.parse_int(args[i + 1]); ok { o.port = p }
			i += 2
		case a == "--device-port" && i + 1 < len(args):
			if p, ok := strconv.parse_int(args[i + 1]); ok { o.device_port = p }
			i += 2
		case a == "--token" && i + 1 < len(args):
			o.token = args[i + 1]; i += 2
		case a == "--backend" && i + 1 < len(args):
			o.backend = args[i + 1]; i += 2
		case a == "--abi" && i + 1 < len(args):
			o.abi = args[i + 1]; i += 2
		case a == "--out" && i + 1 < len(args):
			o.out_path = args[i + 1]; i += 2
		case a == "--lang" && i + 1 < len(args):
			o.lang = args[i + 1]; i += 2
		case a == "--platform" && i + 1 < len(args):
			o.platform = args[i + 1]; i += 2
		case a == "--name" && i + 1 < len(args):
			o.app_name = args[i + 1]; i += 2
		case a == "--package" && i + 1 < len(args):
			o.android_pkg = args[i + 1]; i += 2
		case a == "--android-sdk" && i + 1 < len(args):
			o.android_sdk = args[i + 1]; i += 2
		case a == "--android-ndk" && i + 1 < len(args):
			o.android_ndk = args[i + 1]; i += 2
		case a == "--java-home" && i + 1 < len(args):
			o.java_home = args[i + 1]; i += 2
		case a == "--module" && i + 1 < len(args):
			o.module_name = args[i + 1]; i += 2
		case a == "--editor" && i + 1 < len(args):
			o.editor = args[i + 1]; i += 2
		case a == "--app" && i + 1 < len(args):
			o.app_arg = args[i + 1]; i += 2
		case a == "--service" && i + 1 < len(args):
			o.service_name = args[i + 1]; i += 2
		case a == "--password" && i + 1 < len(args):
			o.password = args[i + 1]; i += 2
		case a == "--":
			for j := i + 1; j < len(args); j += 1 { append(&o.pos, args[j]) }
			i = len(args)
		case len(o.cmd) == 0:
			o.cmd = a; i += 1
		case strings.has_prefix(a, "-"):
			return fail(&o, fmt.tprintf("unknown option '%s'", a), 2)
		case:
			append(&o.pos, a); i += 1
		}
	}

	switch o.cmd {
	case "version":    return cmd_version(&o)
	case "debug":      return cmd_debug(&o)
	case "new":        return cmd_new(&o)
	case "manifest":   return cmd_manifest(&o)
	case "sync-types": return cmd_sync_types(&o)
	case "sync-scripts": return cmd_sync_scripts(&o)
	case "bindings":   return cmd_bindings(&o)
	case "theme":      return cmd_theme(&o)
	case "config":     return cmd_config(&o)
	case "build-apk":  return cmd_build_apk(&o)
	case "devices":    return cmd_devices(&o)
	case "sessions":   return cmd_sessions(&o)
	case "stop":       return cmd_stop(&o)
	case "run":        return cmd_run(&o)
	case "push":       return cmd_push(&o)
	case "reload":     return cmd_reload(&o)
	case "open":       return cmd_open(&o)
	case "doctor":     return cmd_doctor(&o)
	case "android":    return cmd_android(&o)
	case "forward":    return cmd_android_forward(&o)
	case "devtools":   return cmd_devtools(&o)
	case "inspect":
		return fail(&o, "inspect was split: use `chiib devtools` for the companion window; hot controls are in `chiib-rpc hot inspect`", 2)
	case "rollback", "reset-state", "info", "stats", "wake", "quit",
	     "hello", "tree", "state", "logs", "profile", "freeze", "unfreeze", "pick", "dap":
		return fail(&o, fmt.tprintf("'%s' moved to chiib-rpc / chiib-dap (see chiib-rpc --help)", o.cmd), 2)
	case:
		return fail(&o, fmt.tprintf("unknown command '%s'", o.cmd), 2)
	}
}
