package dev

import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:strings"
import remote "chiib:inspect/remote"

// Run_Config configures launching a chiib app on Desktop or Android.
Run_Config :: struct {
	app_dir:     string,
	target_id:   string,      // "" or "desktop" -> local desktop; else ADB serial
	use_hot:     Maybe(bool), // nil = auto-detect from manifest/source
	backend:     string,      // "", "auto", "vulkan", "software"
	abis:        []string,    // Android ABIs (e.g. {"arm64", "x86_64"}); empty = manifest or "arm64"
	android_pkg: string,      // Android package id; empty = manifest or "org.chiib.app"
	inspect:     bool,        // pass -define:CHIIB_INSPECT=true (desktop standalone / Android APK)
	extra_flags: []string,
}

// Managed_Process tracks a desktop app process launched by `start_app`.
Managed_Process :: struct {
	handle:    os.Process,
	pid:       int,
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
	} else if !filepath.is_abs(cur) {
		if abs, err := os.get_absolute_path(cur, context.temp_allocator); err == nil {
			cur = abs
		}
	}
	for _ in 0 ..< 16 {
		// 1. Project-vendored chiib (`vendor/chiib`).
		vendored := fmt.tprintf("%s/vendor/chiib/ui/declare.odin", cur)
		if os.exists(vendored) {
			return fmt.aprintf("%s/vendor/chiib", cur, allocator = allocator), true
		}
		// 2. Direct chiib repo root.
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
		// Auto-discover Android SDK tools (`adb`, `emulator`) even if not on PATH.
		if name == "adb" || name == "emulator" {
			if sdk, sok := find_android_sdk(context.temp_allocator); sok {
				sub := "platform-tools/adb" if name == "adb" else "emulator/emulator"
				p := fmt.tprintf("%s/%s", sdk, sub)
				if os.exists(p) { return strings.clone(p, allocator), true }
			}
		}
	}
	if root, ok := find_chiib_root("", context.temp_allocator); ok {
		cand := fmt.tprintf("%s/build/%s", root, name)
		if os.exists(cand) { return strings.clone(cand, allocator), true }
	}
	return "", false
}

// find_android_sdk locates the Android SDK from machine-local `chiib config`,
// `$ANDROID_HOME`, `$ANDROID_SDK_ROOT`, or the standard Android Studio default
// (`~/Android/Sdk`, `~/Library/Android/sdk`).
find_android_sdk :: proc(allocator := context.allocator) -> (string, bool) {
	cfg := load_user_config(context.temp_allocator)
	if len(cfg.android_sdk) > 0 && os.exists(cfg.android_sdk) {
		return strings.clone(cfg.android_sdk, allocator), true
	}
	for env_name in ([?]string{"ANDROID_HOME", "ANDROID_SDK_ROOT"}) {
		if v, ok := os.lookup_env(env_name, context.temp_allocator); ok && len(v) > 0 && os.exists(v) {
			return strings.clone(v, allocator), true
		}
	}
	if home, ok := os.lookup_env("HOME", context.temp_allocator); ok && len(home) > 0 {
		for rel in ([?]string{"Android/Sdk", "Library/Android/sdk"}) {
			cand := fmt.tprintf("%s/%s", home, rel)
			if os.exists(cand) { return strings.clone(cand, allocator), true }
		}
	}
	return "", false
}

// find_android_ndk locates the Android NDK from machine-local `chiib config`,
// `$ANDROID_NDK_HOME`, `$ANDROID_NDK_ROOT`, `$ODIN_ANDROID_NDK`, or the latest
// version directory under `<SDK>/ndk/` (or `<SDK>/ndk-bundle`).
find_android_ndk :: proc(allocator := context.allocator) -> (string, bool) {
	cfg := load_user_config(context.temp_allocator)
	if len(cfg.android_ndk) > 0 && os.exists(cfg.android_ndk) {
		return strings.clone(cfg.android_ndk, allocator), true
	}
	for env_name in ([?]string{"ANDROID_NDK_HOME", "ANDROID_NDK_ROOT", "ODIN_ANDROID_NDK"}) {
		if v, ok := os.lookup_env(env_name, context.temp_allocator); ok && len(v) > 0 && os.exists(v) {
			return strings.clone(v, allocator), true
		}
	}
	if sdk, ok := find_android_sdk(context.temp_allocator); ok {
		ndk_dir := fmt.tprintf("%s/ndk", sdk)
		if f, err := os.open(ndk_dir); err == nil {
			defer os.close(f)
			if entries, rerr := os.read_dir(f, -1, context.temp_allocator); rerr == nil && len(entries) > 0 {
				best := ""
				for e in entries {
					if e.type == .Directory && e.name > best { best = e.name }
				}
				if len(best) > 0 {
					return fmt.aprintf("%s/%s", ndk_dir, best, allocator = allocator), true
				}
			}
		}
		bundle := fmt.tprintf("%s/ndk-bundle", sdk)
		if os.exists(bundle) { return strings.clone(bundle, allocator), true }
	}
	return "", false
}

// find_java_home locates a JDK containing `bin/javac` from `chiib config`,
// `$JAVA_HOME`, `javac` on `$PATH`, or Android Studio's bundled JBR.
find_java_home :: proc(allocator := context.allocator) -> (string, bool) {
	cfg := load_user_config(context.temp_allocator)
	if len(cfg.java_home) > 0 && os.exists(fmt.tprintf("%s/bin/javac", cfg.java_home)) {
		return strings.clone(cfg.java_home, allocator), true
	}
	if v, ok := os.lookup_env("JAVA_HOME", context.temp_allocator); ok && len(v) > 0 {
		if os.exists(fmt.tprintf("%s/bin/javac", v)) {
			return strings.clone(v, allocator), true
		}
	}
	if jc, ok := find_tool_binary("javac", context.temp_allocator); ok {
		bin_dir := filepath.dir(jc)
		home_dir := filepath.dir(bin_dir)
		if len(home_dir) > 0 && os.exists(fmt.tprintf("%s/bin/javac", home_dir)) {
			return strings.clone(home_dir, allocator), true
		}
	}
	if home, ok := os.lookup_env("HOME", context.temp_allocator); ok && len(home) > 0 {
		for rel in ([?]string{
			"android-studio/jbr",
			".local/share/flatpak/app/com.google.AndroidStudio/current/active/files/extra/android-studio/jbr",
		}) {
			cand := fmt.tprintf("%s/%s", home, rel)
			if os.exists(fmt.tprintf("%s/bin/javac", cand)) {
				return strings.clone(cand, allocator), true
			}
		}
	}
	for abs in ([?]string{
		"/opt/android-studio/jbr",
		"/usr/local/android-studio/jbr",
		"/snap/android-studio/current/jbr",
		"/var/lib/flatpak/app/com.google.AndroidStudio/current/active/files/extra/android-studio/jbr",
		"/Applications/Android Studio.app/Contents/jbr/Contents/Home",
	}) {
		if os.exists(fmt.tprintf("%s/bin/javac", abs)) {
			return strings.clone(abs, allocator), true
		}
	}
	return "", false
}

// detect_app_uses_luau reports whether any `.odin` file in `app_dir` imports `chiib:luau`.
detect_app_uses_luau :: proc(app_dir: string) -> bool {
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
		if strings.contains(string(data), `"chiib:luau"`) { return true }
	}
	return false
}

// ensure_desktop_shims automatically builds any missing desktop static shims
// (`libchiib_vector.a`, and `libchiib_luau.a` when `uses_luau` is true) inside
// `chiib_root` so freshly vendored `vendor/chiib` submodules work on first run.
ensure_desktop_shims :: proc(chiib_root: string, uses_luau: bool, allocator := context.allocator) -> (ok: bool, err_msg: string) {
	if len(chiib_root) == 0 { return true, "" }
	when ODIN_OS == .Linux && ODIN_ARCH == .amd64 {
		vec_lib := fmt.tprintf("%s/images/vector_shim/lib/linux_amd64/libchiib_vector.a", chiib_root)
		luau_lib := fmt.tprintf("%s/luau/shim/lib/linux_amd64/libchiib_luau.a", chiib_root)
		if !os.exists(vec_lib) || (uses_luau && !os.exists(luau_lib)) {
			_ = fetch_prebuilt_shims(chiib_root)
		}
		if !os.exists(vec_lib) {
			fmt.println("chiib: building missing desktop vector shim (one-time)...")
			st, out, err_b, perr := os.process_exec(os.Process_Desc{
				command = {"sh", fmt.tprintf("%s/scripts/build-vector-shim.sh", chiib_root)},
			}, context.temp_allocator)
			if perr != nil || st.exit_code != 0 {
				msg := len(err_b) > 0 ? string(err_b) : string(out)
				return false, fmt.aprintf(
					"vector shim build failed: %s (install meson + ninja or allow prebuilt release download)",
					strings.trim_space(msg), allocator = allocator,
				)
			}
		}
		if uses_luau && !os.exists(luau_lib) {
			fmt.println("chiib: building missing desktop Luau shim (one-time)...")
			st, out, err_b, perr := os.process_exec(os.Process_Desc{
				command = {"sh", fmt.tprintf("%s/scripts/build-luau-shim.sh", chiib_root)},
			}, context.temp_allocator)
			if perr != nil || st.exit_code != 0 {
				msg := len(err_b) > 0 ? string(err_b) : string(out)
				return false, fmt.aprintf("Luau shim build failed: %s", strings.trim_space(msg), allocator = allocator)
			}
		}
	}
	return true, ""
}

// android_script_env builds a child environment inheriting the current process
// environment and propagating resolved `ANDROID_HOME` / `ANDROID_NDK_HOME` /
// `JAVA_HOME` (including overrides from `chiib config` and Android Studio JBR).
@(private = "file")
android_script_env :: proc(allocator := context.temp_allocator) -> []string {
	sdk, has_sdk := find_android_sdk(allocator)
	ndk, has_ndk := find_android_ndk(allocator)
	jdk, has_jdk := find_java_home(allocator)
	if !has_sdk && !has_ndk && !has_jdk { return nil }
	base, err := os.environ(allocator)
	if err != nil { return nil }
	out := make([dynamic]string, 0, len(base) + 3, allocator)
	for kv in base {
		if has_sdk && strings.has_prefix(kv, "ANDROID_HOME=") { continue }
		if has_ndk && strings.has_prefix(kv, "ANDROID_NDK_HOME=") { continue }
		if has_jdk && strings.has_prefix(kv, "JAVA_HOME=") { continue }
		append(&out, kv)
	}
	if has_sdk { append(&out, fmt.aprintf("ANDROID_HOME=%s", sdk, allocator = allocator)) }
	if has_ndk { append(&out, fmt.aprintf("ANDROID_NDK_HOME=%s", ndk, allocator = allocator)) }
	if has_jdk { append(&out, fmt.aprintf("JAVA_HOME=%s", jdk, allocator = allocator)) }
	return out[:]
}

// ensure_android_shims automatically builds missing Android static deps
// (`.android-deps/` FreeType+HarfBuzz and `libchiib_luau.a` when `uses_luau`).
ensure_android_shims :: proc(chiib_root: string, abis: []string, uses_luau: bool, allocator := context.allocator) -> (ok: bool, err_msg: string) {
	if len(chiib_root) == 0 { return true, "" }
	check_abis := len(abis) > 0 ? abis : []string{"arm64"}
	need_ft := false
	need_luau := false
	for a in check_abis {
		norm := a == "arm64-v8a" ? "arm64" : a
		if !os.exists(fmt.tprintf("%s/.android-deps/%s/libfreetype.a", chiib_root, norm)) {
			need_ft = true
		}
		if uses_luau && !os.exists(fmt.tprintf("%s/luau/shim/lib/android_%s/libchiib_luau.a", chiib_root, norm)) {
			need_luau = true
		}
	}
	if need_ft || need_luau {
		_ = fetch_prebuilt_shims(chiib_root)
		need_ft = false
		need_luau = false
		for a in check_abis {
			norm := a == "arm64-v8a" ? "arm64" : a
			if !os.exists(fmt.tprintf("%s/.android-deps/%s/libfreetype.a", chiib_root, norm)) {
				need_ft = true
			}
			if uses_luau && !os.exists(fmt.tprintf("%s/luau/shim/lib/android_%s/libchiib_luau.a", chiib_root, norm)) {
				need_luau = true
			}
		}
	}
	env := android_script_env(context.temp_allocator)
	if need_ft {
		fmt.println("chiib: building missing Android FreeType/HarfBuzz deps (one-time)...")
		st, out, err_b, perr := os.process_exec(os.Process_Desc{
			command = {"sh", fmt.tprintf("%s/scripts/build-android-deps.sh", chiib_root)},
			env     = env,
		}, context.temp_allocator)
		if perr != nil || st.exit_code != 0 {
			msg := len(err_b) > 0 ? string(err_b) : string(out)
			return false, fmt.aprintf("Android deps build failed: %s", strings.trim_space(msg), allocator = allocator)
		}
	}
	if need_luau {
		fmt.println("chiib: building missing Android Luau shim (one-time)...")
		abi_arg := len(check_abis) == 1 ? check_abis[0] : "all"
		st, out, err_b, perr := os.process_exec(os.Process_Desc{
			command = {"sh", fmt.tprintf("%s/scripts/build-luau-shim.sh", chiib_root), "--android", abi_arg},
			env     = env,
		}, context.temp_allocator)
		if perr != nil || st.exit_code != 0 {
			msg := len(err_b) > 0 ? string(err_b) : string(out)
			return false, fmt.aprintf("Android Luau shim build failed: %s", strings.trim_space(msg), allocator = allocator)
		}
	}
	return true, ""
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
	if bok, berr := ensure_project_scripts_bundle(cfg.app_dir); !bok {
		return {}, strings.clone(berr, allocator)
	}
	root, _ := find_chiib_root(cfg.app_dir, context.temp_allocator)
	if len(root) > 0 {
		if sok, serr := ensure_desktop_shims(root, detect_app_uses_luau(cfg.app_dir), allocator); !sok {
			return {}, serr
		}
	}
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
		pid       = p.pid,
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
	if bok, berr := ensure_project_scripts_bundle(cfg.app_dir); !bok {
		return "", false, strings.clone(berr, allocator)
	}
	root, rok := find_chiib_root(cfg.app_dir, context.temp_allocator)
	if !rok {
		return "", false, strings.clone("could not locate chiib root (vendor/chiib or CHIIB_ROOT)", allocator)
	}
	if sok, serr := ensure_android_shims(root, cfg.abis, detect_app_uses_luau(cfg.app_dir), allocator); !sok {
		return "", false, serr
	}
	script := fmt.tprintf("%s/scripts/build-android-apk.sh", root)
	apk := len(out_apk) > 0 ? strings.clone(out_apk, allocator) : fmt.aprintf("%s/build/%s.apk", root, filepath.base(cfg.app_dir), allocator = allocator)

	argv := make([dynamic]string, 0, 12, context.temp_allocator)
	append(&argv, "sh", script, cfg.app_dir, "--out", apk)
	if len(cfg.abis) > 0 {
		joined := strings.join(cfg.abis, ",", context.temp_allocator)
		append(&argv, "--abi", joined)
	}
	if cfg.inspect {
		append(&argv, "--inspect")
	}

	st, out, err_b, perr := os.process_exec(os.Process_Desc{
		command = argv[:],
		env     = android_script_env(context.temp_allocator),
	}, context.temp_allocator)
	if perr != nil || st.exit_code != 0 {
		delete(apk, allocator)
		msg := len(err_b) > 0 ? string(err_b) : string(out)
		return "", false, fmt.aprintf("APK build failed: %s", strings.trim_space(msg), allocator = allocator)
	}
	return apk, true, ""
}

// run_android_app builds an APK with `build_android_apk`, installs it onto
// `cfg.target_id`, launches `org.chiib.ChiibActivity`, and (when `cfg.inspect`
// is set) discovers the target's advertised remote-inspector port from logcat
// and forwards it to a host port. Returns the host port used (0 when
// inspection is disabled or forwarding failed).
run_android_app :: proc(cfg: Run_Config, allocator := context.allocator) -> (host_port: int, ok: bool, err_msg: string) {
	apk_path, bok, berr := build_android_apk(cfg, "", context.temp_allocator)
	if !bok { return 0, false, strings.clone(berr, allocator) }

	pkg := cfg.android_pkg
	app_hint := ""
	if mp, _, found := find_manifest(cfg.app_dir, context.temp_allocator); found {
		if m, mok := load_manifest(mp, context.temp_allocator); mok {
			if len(pkg) == 0 { pkg = m.android.pkg }
			app_hint = m.name
		}
	}
	if len(pkg) == 0 { pkg = "org.chiib.app" }
	if len(app_hint) == 0 { app_hint = filepath.base(cfg.app_dir) }

	if cfg.inspect {
		// Ensure a fresh process so the announcement belongs to this launch.
		_, _ = adb_force_stop(cfg.target_id, pkg, context.temp_allocator)
	}
	inst_ok, inst_err := adb_install_and_launch(
		cfg.target_id, apk_path,
		pkg, "org.chiib.ChiibActivity",
		allocator,
	)
	if !inst_ok { return 0, false, inst_err }
	if cfg.inspect {
		launch_pid := wait_for_android_pid(cfg.target_id, pkg, 2_000)
		if ann, found := wait_for_inspect_announcement(
			cfg.target_id,
			app_hint = app_hint,
			pid_filter = launch_pid,
			timeout_ms = 5_000,
			allocator = allocator,
		); found {
			defer destroy_inspect_announcement(&ann, allocator)
			if local, fok := adb_forward_auto(cfg.target_id, ann.port, 9229); fok {
				_ = write_forward_record({
					serial      = cfg.target_id,
					host_port   = local,
					device_port = ann.port,
					token       = ann.token,
					app         = ann.app,
				})
				host_port = local
			}
		}
		if host_port <= 0 {
			// Fallback for fixed-port targets or when logcat is unavailable.
			if local, fok := adb_forward_auto(cfg.target_id, 9229, 9229); fok {
				host_port = local
				_ = write_forward_record({
					serial      = cfg.target_id,
					host_port   = local,
					device_port = 9229,
					token       = remote.DEV_TOKEN,
					app         = app_hint,
				})
			}
		}
	}
	return host_port, true, ""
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
