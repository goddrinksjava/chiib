package main

// chiib-ctl — unified developer CLI over `chiib:dev`.
//
// Manages desktop & Android targets, live `chiib-hot` and `chiib:inspect/remote`
// sessions, app launching, Luau live-push (`--watch`), remote inspection,
// editor jumps, and toolchain diagnostics (`doctor`). Supports `--json` for
// IDE extensions, scripts, and agents.

import "core:encoding/json"
import "core:fmt"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:time"
import dev "chiib:dev"
import hot "chiib:hot"
import remote "chiib:inspect/remote"

Ipc_Ok_Check :: struct {
	ok: bool `json:"ok"`,
}

Opts :: struct {
	as_json:     bool,
	target:      string,
	session:     string,
	pid:         int,
	disc_file:   string,
	host:        string,
	port:        int,
	token:       string,
	so_path:     string,
	backend:     string,
	abi:         string,
	out_path:    string,
	lang:        string,
	platform:    string,
	template:    string,
	app_name:    string,
	android_pkg: string,
	android_sdk: Maybe(string),
	android_ndk: Maybe(string),
	java_home:   Maybe(string),
	module_name: string,
	tag:         string,
	editor:      string,
	limit:       int,
	use_hot:     Maybe(bool),
	no_vendor:   bool,
	inspect_def: bool,
	watch:       bool,
	app_arg:     string,
	cmd:         string,
	pos:         [dynamic]string,
}

usage :: proc() {
	fmt.eprintln(`chiib-ctl — unified chiib developer CLI

Usage:
  chiib-ctl [global flags] <command> [args...]

Orchestration:
  new <dir> [--lang odin|luau|hybrid] [--platform desktop|mobile|both] [--name N] [--package P]
                                    Scaffold a new chiib project with chiib.json
  devices                           List desktop and connected Android targets
  sessions                          List live chiib-hot and remote-inspector sessions
  run [<app_dir>] [flags]           Run app (reads chiib.json when <app_dir> omitted)
  build-apk [<app_dir>] [flags]     Build Android APK using chiib.json (abis/permissions)
  push [<file.luau>] [--watch]      Push Luau source (reads luau_entry from chiib.json)
  inspect [--app <dir>]             Launch native chiib-inspect companion window
  dap                               Run Luau Debug Adapter Protocol bridge (for VS Code)
  debug [<app_dir>] [--target ID]   Prepare Odin LLDB debug binary (desktop) or lldb-server (Android)
  forward --target <adb_serial>     Forward Android remote inspector port (tcp:9229)
  open <file>[:<line>]              Open source location in VS Code or Zed
  manifest                          Show resolved chiib.json project manifest
  sync-types [<dir>]                Write/update .chiib/chiib.d.luau for luau-lsp
  config [--android-sdk P] [--android-ndk P] [--java-home P]
                                    View or set machine-local SDK/NDK/JDK overrides
  doctor                            Check Odin, chiib tools, Luau, Android & LSP setup
  version                           Print chiib-ctl version (--version / -v)

Hot-Reload Host (chiib-hot):
  reload [--so <path>]              Rebuild/swap DLL in live chiib-hot
  rollback | reset-state | wake     Control live chiib-hot host
  info | stats | quit               Inspect or stop live chiib-hot host
  inspect <toggle|on|off|freeze|unfreeze|pick|capture>

Remote Inspector (desktop & Android):
  hello | tree | state | profile    Query live remote target
  logs [--limit N] [--tag T]        Fetch structured logs
  freeze | unfreeze | pick <x> <y>  Control remote target

Global flags:
  --json                            Machine-readable JSON output
  --target <desktop|adb_serial>     Select deployment target
  --session <id|pid|app>            Select live session
  --pid <pid> | --file <path>       Target specific chiib-hot discovery
  --host <h> --port <p> --token <t> Connect directly to a remote inspector`)
}

main :: proc() {
	os.exit(run())
}

print_json :: proc(v: any) {
	b, err := json.marshal(v, {pretty = true, use_enum_names = true}, context.temp_allocator)
	if err != nil {
		fmt.eprintln(`{"ok":false,"error":"json marshal failed"}`)
		return
	}
	fmt.println(string(b))
}

resolve_hot_session :: proc(o: ^Opts) -> (dev.Session, bool) {
	if len(o.disc_file) > 0 {
		if d, ok := hot.ipc_read_discovery(o.disc_file, context.temp_allocator); ok {
			return dev.Session{
				id = "file", kind = .Hot_Host, pid = d.pid, app = d.app,
				host = "127.0.0.1", port = d.port, token = d.token,
			}, true
		}
		return {}, false
	}
	if o.pid > 0 {
		p := hot.ipc_discovery_path(o.pid, context.temp_allocator)
		if d, ok := hot.ipc_read_discovery(p, context.temp_allocator); ok {
			return dev.Session{
				id = fmt.tprintf("hot:%d", d.pid), kind = .Hot_Host, pid = d.pid, app = d.app,
				host = "127.0.0.1", port = d.port, token = d.token,
			}, true
		}
		return {}, false
	}
	sessions := dev.discover_sessions(context.temp_allocator)
	if s, ok := dev.resolve_session(sessions[:], o.session, .Hot_Host); ok {
		return s, true
	}
	return {}, false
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

is_hot_inspect_mode :: proc(s: string) -> bool {
	switch s {
	case "toggle", "on", "off", "freeze", "unfreeze", "pick", "capture":
		return true
	}
	return false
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

resolve_manifest_defaults :: proc(o: ^Opts) -> (m: dev.Manifest, proj_dir: string, has_manifest: bool) {
	start := len(o.pos) > 0 ? o.pos[0] : ""
	if mp, pdir, ok := dev.find_manifest(start, context.temp_allocator); ok {
		if loaded, lok := dev.load_manifest(mp, context.temp_allocator); lok {
			return loaded, pdir, true
		}
	}
	return {}, "", false
}

cmd_new :: proc(o: ^Opts) -> int {
	if len(o.pos) == 0 {
		fmt.eprintln("chiib-ctl new: missing <dir>")
		return 2
	}
	lang := dev.Scaffold_Lang.Odin
	plat := dev.Scaffold_Platform.Desktop

	// Legacy --template alias (desktop|mobile|hybrid).
	switch strings.to_lower(o.template, context.temp_allocator) {
	case "":
	case "desktop": lang = .Odin; plat = .Desktop
	case "mobile":  lang = .Odin; plat = .Mobile
	case "hybrid":  lang = .Hybrid; plat = .Both
	case:
		fmt.eprintf("chiib-ctl new: unknown --template '%s'\n", o.template)
		return 2
	}

	switch strings.to_lower(o.lang, context.temp_allocator) {
	case "":
	case "odin":   lang = .Odin
	case "luau":   lang = .Luau
	case "hybrid": lang = .Hybrid
	case:
		fmt.eprintf("chiib-ctl new: unknown --lang '%s' (expected odin|luau|hybrid)\n", o.lang)
		return 2
	}

	switch strings.to_lower(o.platform, context.temp_allocator) {
	case "":
	case "desktop":         plat = .Desktop
	case "mobile":          plat = .Mobile
	case "both", "hybrid":  plat = .Both
	case:
		fmt.eprintf("chiib-ctl new: unknown --platform '%s' (expected desktop|mobile|both)\n", o.platform)
		return 2
	}

	ok, err_msg := dev.scaffold_project({
		dir          = o.pos[0],
		name         = o.app_name,
		android_pkg  = o.android_pkg,
		vendor_chiib = !o.no_vendor,
		lang         = lang,
		platform     = plat,
	}, context.temp_allocator)
	if !ok {
		fmt.eprintf("chiib-ctl new: %s\n", err_msg)
		return 1
	}
	fmt.printf("Created chiib project at %s (%v / %v)\n", o.pos[0], lang, plat)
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
		fmt.eprintf("chiib-ctl sync-types: failed to write %s/.chiib/chiib.d.luau\n", dir)
		return 1
	}
	fmt.printf("Wrote %s/.chiib/chiib.d.luau\n", dir)
	return 0
}

cmd_manifest :: proc(o: ^Opts) -> int {
	m, pdir, ok := resolve_manifest_defaults(o)
	if !ok {
		fmt.eprintln("chiib-ctl manifest: no chiib.json found")
		return 1
	}
	if o.as_json {
		print_json(m)
		return 0
	}
	fmt.printf("project:     %s (%s)\n", m.name, pdir)
	if len(m.chiib_version) > 0 { fmt.printf("chiib_ver:   %s\n", m.chiib_version) }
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
	if len(app_dir) == 0 {
		fmt.eprintln("chiib-ctl build-apk: missing <app_dir> (and no chiib.json found)")
		return 2
	}
	abis: []string
	if len(o.abi) > 0 {
		abis = strings.split(o.abi, ",", context.temp_allocator)
	} else if has_m && len(m.android.abis) > 0 {
		abis = m.android.abis
	}
	apk, ok, err_msg := dev.build_android_apk({
		app_dir     = app_dir,
		abis        = abis,
		android_pkg = has_m ? m.android.pkg : "",
	}, o.out_path, context.temp_allocator)
	if !ok {
		fmt.eprintf("chiib-ctl build-apk: %s\n", err_msg)
		return 1
	}
	fmt.printf("built APK: %s\n", apk)
	return 0
}

cmd_run :: proc(o: ^Opts) -> int {
	m, pdir, has_m := resolve_manifest_defaults(o)
	app_dir := len(o.pos) > 0 ? o.pos[0] : ""
	if len(app_dir) == 0 && has_m {
		entry := len(m.entry) > 0 ? m.entry : "src"
		app_dir = fmt.tprintf("%s/%s", pdir, entry)
	}
	if len(app_dir) == 0 {
		fmt.eprintln("chiib-ctl run: missing <app_dir> (and no chiib.json found)")
		return 2
	}
	use_hot := o.use_hot
	if use_hot == nil && has_m { use_hot = m.hot }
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
		fmt.printf("chiib-ctl: building & deploying %s to Android target %s...\n", cfg.app_dir, cfg.target_id)
		ok, err_msg := dev.run_android_app(cfg, context.temp_allocator)
		if !ok {
			fmt.eprintf("chiib-ctl: %s\n", err_msg)
			return 1
		}
		fmt.printf("chiib-ctl: launched on %s (remote inspector forwarded on 127.0.0.1:9229)\n", cfg.target_id)
		return 0
	}

	proc_h, err_msg := dev.start_desktop_app(cfg, true, context.temp_allocator)
	if len(err_msg) > 0 {
		fmt.eprintf("chiib-ctl: %s\n", err_msg)
		return 1
	}
	state, werr := os.process_wait(proc_h.handle)
	if werr != nil { return 1 }
	return state.exit_code
}

cmd_push :: proc(o: ^Opts) -> int {
	path := len(o.pos) > 0 ? o.pos[0] : ""
	if len(path) == 0 {
		if m, pdir, ok := resolve_manifest_defaults(o); ok && len(m.luau_entry) > 0 {
			path = fmt.tprintf("%s/%s", pdir, m.luau_entry)
		}
	}
	if len(path) == 0 {
		fmt.eprintln("chiib-ctl push: missing <file.luau> (and no luau_entry in chiib.json)")
		return 2
	}
	do_one := proc(o: ^Opts, path: string) -> bool {
		sess, ok := resolve_remote_session(o)
		if !ok {
			fmt.eprintln("chiib-ctl push: no live remote inspector session found")
			return false
		}
		pok, perr := dev.push_luau_file(sess, path, o.module_name, context.temp_allocator)
		if !pok {
			fmt.eprintf("chiib-ctl push: %s\n", perr)
			return false
		}
		fmt.printf("pushed %s -> %s (%s:%d)\n", path, sess.app, sess.host, sess.port)
		return true
	}

	if !o.watch {
		return do_one(o, path) ? 0 : 1
	}

	fmt.printf("chiib-ctl: watching %s (Ctrl-C to stop)...\n", path)
	last_mtime: time.Time
	if fi, err := os.stat(path, context.temp_allocator); err == nil {
		last_mtime = fi.modification_time
	}
	_ = do_one(o, path)
	for {
		time.sleep(150 * time.Millisecond)
		if fi, err := os.stat(path, context.temp_allocator); err == nil {
			if fi.modification_time != last_mtime {
				last_mtime = fi.modification_time
				_ = do_one(o, path)
			}
		}
	}
}

cmd_launch_inspector :: proc(o: ^Opts) -> int {
	bin, ok := dev.find_tool_binary("chiib-inspect", context.temp_allocator)
	if !ok {
		fmt.eprintln("chiib-ctl inspect: chiib-inspect binary not found (run sh scripts/install-tools.sh)")
		return 1
	}
	argv := make([dynamic]string, 0, 8, context.temp_allocator)
	append(&argv, bin)
	if len(o.app_arg) > 0 { append(&argv, "--app", o.app_arg) }
	if len(o.session) > 0 { append(&argv, "--session", o.session) }
	if o.port > 0 { append(&argv, "--port", fmt.tprintf("%d", o.port)) }
	if len(o.host) > 0 { append(&argv, "--host", o.host) }
	if len(o.token) > 0 { append(&argv, "--token", o.token) }
	_, perr := os.process_start(os.Process_Desc{command = argv[:]})
	if perr != nil {
		fmt.eprintf("chiib-ctl inspect: failed to launch %s (%v)\n", bin, perr)
		return 1
	}
	return 0
}

cmd_open :: proc(o: ^Opts) -> int {
	if len(o.pos) == 0 {
		fmt.eprintln("chiib-ctl open: missing <file>[:<line>]")
		return 2
	}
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
		fmt.eprintf("chiib-ctl open: no supported editor found for %s:%d\n", file, line)
		return 1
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
		if len(c.hint) > 0 {
			fmt.printf("       -> %s\n", c.hint)
		}
	}
	return has_missing ? 1 : 0
}

cmd_hot_ipc :: proc(o: ^Opts, hot_cmd: string, mode := "") -> int {
	sess, ok := resolve_hot_session(o)
	if !ok {
		fmt.eprintln(`{"ok":false,"error":"no live chiib-hot instance found (or ambiguous; pass --pid or --session)"}`)
		return 1
	}
	rep, rok := dev.hot_ipc_call(sess, hot_cmd, o.so_path, mode, context.temp_allocator)
	if !rok {
		fmt.eprintln(`{"ok":false,"error":"chiib-hot IPC call failed"}`)
		return 1
	}
	fmt.println(string(rep))
	chk: Ipc_Ok_Check
	if uerr := json.unmarshal(rep, &chk); uerr == nil && chk.ok {
		return 0
	}
	return 1
}

cmd_remote_rpc :: proc(o: ^Opts, req: remote.Rpc_Request) -> int {
	sess, ok := resolve_remote_session(o)
	if !ok {
		fmt.eprintln(`{"ok":false,"error":"no live remote inspector session found (pass --session or --port/--token)"}`)
		return 1
	}
	raw, rok := dev.remote_rpc_call(sess, req, context.temp_allocator)
	if !rok {
		fmt.eprintln(`{"ok":false,"error":"remote inspector RPC failed"}`)
		return 1
	}
	fmt.println(string(raw))
	chk: Ipc_Ok_Check
	if uerr := json.unmarshal(raw, &chk); uerr == nil && chk.ok {
		return 0
	}
	return 1
}

cmd_forward :: proc(o: ^Opts) -> int {
	if len(o.target) == 0 || o.target == "desktop" {
		fmt.eprintln("chiib-ctl forward: pass --target <adb_serial>")
		return 2
	}
	port := o.port > 0 ? o.port : 9229
	if !dev.adb_forward(o.target, port, 9229) {
		fmt.eprintf("chiib-ctl forward: adb forward failed for %s\n", o.target)
		return 1
	}
	fmt.printf("Forwarded 127.0.0.1:%d -> %s:9229\n", port, o.target)
	return 0
}

cmd_debug :: proc(o: ^Opts) -> int {
	m, pdir, has_m := resolve_manifest_defaults(o)
	app_dir := len(o.pos) > 0 ? o.pos[0] : ""
	if len(app_dir) == 0 && has_m {
		entry := len(m.entry) > 0 ? m.entry : "src"
		app_dir = fmt.tprintf("%s/%s", pdir, entry)
	}
	if len(app_dir) == 0 {
		fmt.eprintln("chiib-ctl debug: missing <app_dir> (and no chiib.json found)")
		return 2
	}
	target := len(o.target) > 0 ? o.target : "desktop"
	if target != "desktop" {
		ndk, ok_ndk := dev.find_android_ndk(context.temp_allocator)
		if !ok_ndk || len(ndk) == 0 {
			fmt.eprintln("chiib-ctl debug: Android NDK not found (install NDK in Android Studio SDK Manager)")
			return 1
		}
		abi_dir := o.abi == "x86_64" ? "x86_64" : "aarch64"
		// Locate lldb-server under NDK llvm clang resource dir.
		find_st, find_out, _, ferr := os.process_exec(os.Process_Desc{
			command = {"find", ndk, "-path", fmt.tprintf("*/%s/lldb-server", abi_dir), "-type", "f"},
		}, context.temp_allocator)
		srv_path := strings.trim_space(string(find_out))
		if ferr != nil || find_st.exit_code != 0 || len(srv_path) == 0 {
			fmt.eprintf("chiib-ctl debug: lldb-server (%s) not found under %s\n", abi_dir, ndk)
			return 1
		}
		if nl := strings.index_byte(srv_path, '\n'); nl >= 0 { srv_path = srv_path[:nl] }
		adb_bin, adb_ok := dev.find_tool_binary("adb", context.temp_allocator)
		if !adb_ok { fmt.eprintln("chiib-ctl debug: adb not found"); return 1 }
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

	root, _ := dev.find_chiib_root(app_dir, context.temp_allocator)
	odin_bin, ok_odin := dev.find_tool_binary("odin", context.temp_allocator)
	if !ok_odin { fmt.eprintln("chiib-ctl debug: odin not found"); return 1 }
	out_bin := fmt.tprintf("%s/chiib-debug-bin", os.temp_dir(context.temp_allocator))
	cmd := make([dynamic]string, 0, 8, context.temp_allocator)
	append(&cmd, odin_bin, "build", app_dir, "-debug", "-o:none", fmt.tprintf("-out:%s", out_bin))
	if len(root) > 0 { append(&cmd, fmt.tprintf("-collection:chiib=%s", root)) }
	if o.inspect_def { append(&cmd, "-define:CHIIB_INSPECT=true") }
	st, out_b, err_b, perr := os.process_exec(os.Process_Desc{command = cmd[:]}, context.temp_allocator)
	if perr != nil || st.exit_code != 0 {
		msg := len(err_b) > 0 ? string(err_b) : string(out_b)
		fmt.eprintf("chiib-ctl debug: build failed: %s\n", strings.trim_space(msg))
		return 1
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
	if changed {
		if !dev.save_user_config(cfg) {
			fmt.eprintln("chiib-ctl config: failed to write config file")
			return 1
		}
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

cmd_version :: proc(o: ^Opts) -> int {
	if o.as_json {
		Ver :: struct {
			name:    string `json:"name"`,
			version: string `json:"version"`,
		}
		print_json(Ver{name = "chiib-ctl", version = dev.CHIIB_VERSION})
		return 0
	}
	fmt.printf("chiib-ctl %s\n", dev.CHIIB_VERSION)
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
		case a == "--watch" || a == "-w":
			o.watch = true; i += 1
		case a == "--target" && i + 1 < len(args):
			o.target = args[i + 1]; i += 2
		case a == "--session" && i + 1 < len(args):
			o.session = args[i + 1]; i += 2
		case a == "--pid" && i + 1 < len(args):
			if p, ok := strconv.parse_int(args[i + 1]); ok { o.pid = p }
			i += 2
		case a == "--file" && i + 1 < len(args):
			o.disc_file = args[i + 1]; i += 2
		case a == "--host" && i + 1 < len(args):
			o.host = args[i + 1]; i += 2
		case a == "--port" && i + 1 < len(args):
			if p, ok := strconv.parse_int(args[i + 1]); ok { o.port = p }
			i += 2
		case a == "--token" && i + 1 < len(args):
			o.token = args[i + 1]; i += 2
		case a == "--so" && i + 1 < len(args):
			o.so_path = args[i + 1]; i += 2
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
		case a == "--template" && i + 1 < len(args):
			o.template = args[i + 1]; i += 2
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
		case a == "--tag" && i + 1 < len(args):
			o.tag = args[i + 1]; i += 2
		case a == "--editor" && i + 1 < len(args):
			o.editor = args[i + 1]; i += 2
		case a == "--app" && i + 1 < len(args):
			o.app_arg = args[i + 1]; i += 2
		case a == "--limit" && i + 1 < len(args):
			if n, ok := strconv.parse_int(args[i + 1]); ok { o.limit = n }
			i += 2
		case len(o.cmd) == 0:
			o.cmd = a; i += 1
		case:
			append(&o.pos, a); i += 1
		}
	}

	switch o.cmd {
	case "version":   return cmd_version(&o)
	case "dap":       return cmd_dap(&o)
	case "debug":     return cmd_debug(&o)
	case "forward":   return cmd_forward(&o)
	case "new":       return cmd_new(&o)
	case "manifest":   return cmd_manifest(&o)
	case "sync-types": return cmd_sync_types(&o)
	case "config":     return cmd_config(&o)
	case "build-apk": return cmd_build_apk(&o)
	case "devices":   return cmd_devices(&o)
	case "sessions":  return cmd_sessions(&o)
	case "run":       return cmd_run(&o)
	case "push":      return cmd_push(&o)
	case "open":      return cmd_open(&o)
	case "doctor":    return cmd_doctor(&o)

	case "inspect":
		// Legacy `chiib-ctl inspect <toggle|on|off|...>` routes to chiib-hot;
		// bare `chiib-ctl inspect` launches the native companion window.
		if len(o.pos) > 0 && is_hot_inspect_mode(o.pos[0]) {
			return cmd_hot_ipc(&o, "inspect", o.pos[0])
		}
		return cmd_launch_inspector(&o)

	case "reload", "rollback", "reset-state", "info", "stats", "wake", "quit":
		return cmd_hot_ipc(&o, o.cmd)

	case "hello":    return cmd_remote_rpc(&o, {method = "hello"})
	case "tree":     return cmd_remote_rpc(&o, {method = "tree.get"})
	case "state":    return cmd_remote_rpc(&o, {method = "state.get"})
	case "logs":     return cmd_remote_rpc(&o, {method = "logs.query", limit = o.limit > 0 ? o.limit : 200, tag = o.tag})
	case "profile":  return cmd_remote_rpc(&o, {method = "profile.get"})
	case "freeze":   return cmd_remote_rpc(&o, {method = "control.freeze"})
	case "unfreeze": return cmd_remote_rpc(&o, {method = "control.unfreeze"})
	case "pick":
		x, y: f32 = 0, 0
		if len(o.pos) >= 2 {
			if v, ok := strconv.parse_f32(o.pos[0]); ok { x = v }
			if v, ok := strconv.parse_f32(o.pos[1]); ok { y = v }
		}
		return cmd_remote_rpc(&o, {method = "control.pick_at", x = x, y = y})

	case:
		fmt.eprintf("chiib-ctl: unknown command '%s'\n", o.cmd)
		usage()
		return 2
	}
}
