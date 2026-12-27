package dev

import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:strings"

// Run_Config configures launching a chiib app on Desktop or Android.
Run_Config :: struct {
	app_dir:     string,
	target_id:   string,      // "" or "desktop" -> local desktop; else ADB serial
	use_hot:     Maybe(bool), // nil = auto-detect from manifest/source
	backend:     string,      // "", "auto", "vulkan", "software"
	abis:        []string,    // Android ABIs (e.g. {"arm64", "x86_64"}); empty = manifest or "arm64"
	android_pkg: string,      // Android package id; empty = manifest or "org.chiib.app"
	inspect:     bool,        // pass -define:CHIIB_INSPECT=true on standalone runs
	extra_flags: []string,
}

// Managed_Process tracks a desktop app process launched by `start_app`.
Managed_Process :: struct {
	handle:    os.Process,
	running:   bool,
	target_id: string,
	app_dir:   string,
}

// find_chiib_root locates the chiib repository root by checking `$CHIIB_ROOT`
// and then walking upward from `start_dir` (or current working directory) for
// `ui/declare.odin`.
find_chiib_root :: proc(start_dir: string = "", allocator := context.allocator) -> (string, bool) {
	if env, ok := os.lookup_env("CHIIB_ROOT", allocator); ok && len(env) > 0 {
		marker := fmt.tprintf("%s/ui/declare.odin", env)
		if os.exists(marker) { return env, true }
		delete(env, allocator)
	}

	cur := start_dir
	if len(cur) == 0 {
		wd, err := os.get_working_directory(context.temp_allocator)
		if err != nil { return "", false }
		cur = wd
	}
	for _ in 0 ..< 16 {
		marker := fmt.tprintf("%s/ui/declare.odin", cur)
		if os.exists(marker) {
			return strings.clone(cur, allocator), true
		}
		parent := filepath.dir(cur)
		if parent == cur || len(parent) == 0 { break }
		cur = parent
	}
	return "", false
}

// find_tool_binary resolves an executable `name` by searching `$PATH`,
// `$HOME/.local/bin`, and `<chiib_root>/build`.
find_tool_binary :: proc(name: string, allocator := context.allocator) -> (string, bool) {
	if path_env, ok := os.lookup_env("PATH", context.temp_allocator); ok {
		for dir in strings.split(path_env, ":", context.temp_allocator) {
			if len(dir) == 0 { continue }
			cand := fmt.tprintf("%s/%s", dir, name)
			if os.exists(cand) { return strings.clone(cand, allocator), true }
		}
	}
	if home, ok := os.lookup_env("HOME", context.temp_allocator); ok && len(home) > 0 {
		cand := fmt.tprintf("%s/.local/bin/%s", home, name)
		if os.exists(cand) { return strings.clone(cand, allocator), true }
	}
	if root, ok := find_chiib_root("", context.temp_allocator); ok {
		cand := fmt.tprintf("%s/build/%s", root, name)
		if os.exists(cand) { return strings.clone(cand, allocator), true }
	}
	return "", false
}

// detect_app_uses_hot reports whether any `.odin` file in `app_dir` imports
// `chiib:hot` or exports `hot_init`.
detect_app_uses_hot :: proc(app_dir: string) -> bool {
	f, oerr := os.open(app_dir)
	if oerr != nil { return false }
	defer os.close(f)
	entries, rerr := os.read_dir(f, -1, context.temp_allocator)
	if rerr != nil { return false }
	for e in entries {
		if !strings.has_suffix(e.name, ".odin") { continue }
		full := fmt.tprintf("%s/%s", app_dir, e.name)
		data, derr := os.read_entire_file_from_path(full, context.temp_allocator)
		if derr != nil { continue }
		src := string(data)
		if strings.contains(src, `"chiib:hot"`) || strings.contains(src, "hot_init") {
			return true
		}
	}
	return false
}

// build_desktop_run_command constructs the argv for running `cfg` on desktop
// (either `chiib-hot` when hot-reload is enabled/detected, or `odin run`).
// Pure builder testable without spawning a subprocess.
build_desktop_run_command :: proc(
	cfg: Run_Config,
	chiib_root: string,
	hot_bin: string,
	odin_bin: string,
	allocator := context.allocator,
) -> (argv: [dynamic]string, ok: bool, err_msg: string) {
	out := make([dynamic]string, 0, 12, allocator)
	want_hot, has_hot := cfg.use_hot.?
	if !has_hot {
		want_hot = detect_app_uses_hot(cfg.app_dir)
	}

	col_flag := len(chiib_root) > 0 ? fmt.aprintf("-collection:chiib=%s", chiib_root, allocator = allocator) : ""

	if want_hot {
		if len(hot_bin) == 0 {
			delete(col_flag, allocator)
			delete(out)
			return nil, false, strings.clone("chiib-hot binary not found (run sh scripts/install-tools.sh)", allocator)
		}
		append(&out, strings.clone(hot_bin, allocator))
		append(&out, strings.clone(cfg.app_dir, allocator))
		if len(cfg.backend) > 0 {
			append(&out, strings.clone("--backend", allocator))
			append(&out, strings.clone(cfg.backend, allocator))
		}
		if len(col_flag) > 0 {
			append(&out, strings.clone("--", allocator))
			append(&out, col_flag)
		}
		for f in cfg.extra_flags {
			append(&out, strings.clone(f, allocator))
		}
		return out, true, ""
	}

	if len(odin_bin) == 0 {
		delete(col_flag, allocator)
		delete(out)
		return nil, false, strings.clone("odin compiler not found on PATH", allocator)
	}
	append(&out, strings.clone(odin_bin, allocator))
	append(&out, strings.clone("run", allocator))
	append(&out, strings.clone(cfg.app_dir, allocator))
	if len(col_flag) > 0 {
		append(&out, col_flag)
	}
	if cfg.inspect {
		append(&out, strings.clone("-define:CHIIB_INSPECT=true", allocator))
	}
	for f in cfg.extra_flags {
		append(&out, strings.clone(f, allocator))
	}
	if len(cfg.backend) > 0 {
		append(&out, strings.clone("--", allocator))
		append(&out, strings.clone("--backend", allocator))
		append(&out, strings.clone(cfg.backend, allocator))
	}
	return out, true, ""
}

// free_argv frees all strings in `argv` and deletes the dynamic array.
free_argv :: proc(argv: ^[dynamic]string, allocator := context.allocator) {
	if argv == nil { return }
	for s in argv { delete(s, allocator) }
	delete(argv^)
	argv^ = nil
}

// start_desktop_app spawns a desktop app as a background `Managed_Process`.
start_desktop_app :: proc(
	cfg: Run_Config,
	inherit_stdio := true,
	allocator := context.allocator,
) -> (proc_out: Managed_Process, err_msg: string) {
	root, _ := find_chiib_root(cfg.app_dir, context.temp_allocator)
	hot_bin, _ := find_tool_binary("chiib-hot", context.temp_allocator)
	odin_bin, _ := find_tool_binary("odin", context.temp_allocator)

	argv, ok, berr := build_desktop_run_command(cfg, root, hot_bin, odin_bin, context.temp_allocator)
	if !ok {
		return {}, strings.clone(berr, allocator)
	}
	desc := os.Process_Desc{command = argv[:]}
	if inherit_stdio {
		desc.stdin = os.stdin
		desc.stdout = os.stdout
		desc.stderr = os.stderr
	}
	p, perr := os.process_start(desc)
	if perr != nil {
		return {}, fmt.aprintf("failed to start %s: %v", argv[0], perr, allocator = allocator)
	}
	return Managed_Process{
		handle    = p,
		running   = true,
		target_id = strings.clone("desktop", allocator),
		app_dir   = strings.clone(cfg.app_dir, allocator),
	}, ""
}

// build_android_apk builds an APK using `scripts/build-android-apk.sh`,
// honoring `cfg.abis` and any `chiib.json` manifest (package, label,
// permissions, version, SDK levels).
build_android_apk :: proc(
	cfg: Run_Config,
	out_apk: string = "",
	allocator := context.allocator,
) -> (apk_path: string, ok: bool, err_msg: string) {
	root, rok := find_chiib_root(cfg.app_dir, context.temp_allocator)
	if !rok {
		return "", false, strings.clone("could not locate chiib root (set CHIIB_ROOT)", allocator)
	}
	script := fmt.tprintf("%s/scripts/build-android-apk.sh", root)
	apk := len(out_apk) > 0 ? strings.clone(out_apk, allocator) : fmt.aprintf("%s/build/%s.apk", root, filepath.base(cfg.app_dir), allocator = allocator)

	argv := make([dynamic]string, 0, 10, context.temp_allocator)
	append(&argv, "sh", script, cfg.app_dir, "--out", apk)
	if len(cfg.abis) > 0 {
		joined := strings.join(cfg.abis, ",", context.temp_allocator)
		append(&argv, "--abi", joined)
	}

	st, out, err_b, perr := os.process_exec(os.Process_Desc{command = argv[:]}, context.temp_allocator)
	if perr != nil || st.exit_code != 0 {
		delete(apk, allocator)
		msg := len(err_b) > 0 ? string(err_b) : string(out)
		return "", false, fmt.aprintf("APK build failed: %s", strings.trim_space(msg), allocator = allocator)
	}
	return apk, true, ""
}

// run_android_app builds an APK with `build_android_apk`, installs it onto
// `cfg.target_id`, launches `org.chiib.ChiibActivity`, and sets up
// `adb forward` on port 9229 for remote inspection.
run_android_app :: proc(cfg: Run_Config, allocator := context.allocator) -> (ok: bool, err_msg: string) {
	apk_path, bok, berr := build_android_apk(cfg, "", context.temp_allocator)
	if !bok { return false, strings.clone(berr, allocator) }

	pkg := cfg.android_pkg
	if len(pkg) == 0 {
		if mp, _, found := find_manifest(cfg.app_dir, context.temp_allocator); found {
			if m, mok := load_manifest(mp, context.temp_allocator); mok && len(m.android.pkg) > 0 {
				pkg = m.android.pkg
			}
		}
	}
	if len(pkg) == 0 { pkg = "org.chiib.app" }

	inst_ok, inst_err := adb_install_and_launch(
		cfg.target_id, apk_path,
		pkg, "org.chiib.ChiibActivity",
		allocator,
	)
	if !inst_ok { return false, inst_err }
	_ = adb_forward(cfg.target_id, 9229, 9229)
	return true, ""
}

// stop_app terminates a running `Managed_Process` and frees its owned strings.
stop_app :: proc(p: ^Managed_Process, allocator := context.allocator) {
	if p == nil { return }
	if p.running {
		_ = os.process_kill(p.handle)
		_, _ = os.process_wait(p.handle)
		p.running = false
	}
	delete(p.target_id, allocator)
	delete(p.app_dir, allocator)
	p^ = {}
}
