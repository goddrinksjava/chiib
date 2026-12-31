package dev

// Native Odin Android APK builder (replaces `scripts/build-android-apk.sh`).
//
// Compiles the Java Activity host (`javac` + `d8`), cross-compiles
// `libchiib_app.so` for each requested ABI via `odin build`, validates ELF
// `NEEDED` libraries, links resources with `aapt2`, packages `classes.dex` +
// native libs + `assets/`, aligns with `zipalign`, and signs with `apksigner`.
// Zero bash dependency; works identically across desktop hosts.

import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:slice"
import "core:strconv"
import "core:strings"

// Apk_Build_Opts configures a native Android APK build.
Apk_Build_Opts :: struct {
	app_dir:       string,
	out_apk:       string,   // empty -> <chiib_root>/build/<app_base>.apk
	abis:          []string, // empty -> manifest android.abis or {"arm64", "x86_64"}
	manifest_path: string,   // explicit AndroidManifest.xml override
	res_dir:       string,   // explicit Android res/ directory override
	validation:    bool,     // enable VK_LAYER_KHRONOS_validation + bundle layer
	inspect:       bool,     // pass -define:CHIIB_INSPECT=true
}

@(private = "file")
DEFAULT_ANDROID_MANIFEST :: `<?xml version="1.0" encoding="utf-8"?>
<manifest xmlns:android="http://schemas.android.com/apk/res/android" package="org.chiib.app">
	<application android:label="Chiib" android:enableOnBackInvokedCallback="true"
		android:theme="@android:style/Theme.DeviceDefault.NoActionBar"
		android:extractNativeLibs="true">
		<activity android:name="org.chiib.ChiibActivity" android:exported="true"
			android:windowSoftInputMode="adjustResize"
			android:configChanges="orientation|screenSize|screenLayout|smallestScreenSize|keyboard|keyboardHidden|navigation|density|uiMode">
			<intent-filter>
				<action android:name="android.intent.action.MAIN"/>
				<category android:name="android.intent.category.LAUNCHER"/>
			</intent-filter>
		</activity>
		<service android:name="org.chiib.ChiibJobService"
			android:permission="android.permission.BIND_JOB_SERVICE"
			android:exported="false"/>
	</application>
</manifest>
`

// normalize_android_abis normalizes ABI tokens (`arm64`, `arm64-v8a`, `x86_64`,
// `all`) into a deduplicated sorted list of canonical ABI names (`arm64`, `x86_64`).
normalize_android_abis :: proc(raw: []string, allocator := context.allocator) -> (abis: [dynamic]string, ok: bool, err_msg: string) {
	out := make([dynamic]string, 0, 2, allocator)
	has_arm64 := false
	has_x86_64 := false
	if len(raw) == 0 {
		append(&out, "arm64", "x86_64")
		return out, true, ""
	}
	for tok in raw {
		for part in strings.split(tok, ",", context.temp_allocator) {
			p := strings.trim_space(part)
			if len(p) == 0 { continue }
			switch p {
			case "arm64", "arm64-v8a": has_arm64 = true
			case "x86_64":             has_x86_64 = true
			case "all":                has_arm64 = true; has_x86_64 = true
			case:
				delete(out)
				return nil, false, fmt.aprintf("unsupported --abi: %s (use arm64, x86_64, arm64,x86_64, or all)", p, allocator = allocator)
			}
		}
	}
	if !has_arm64 && !has_x86_64 {
		has_arm64 = true
		has_x86_64 = true
	}
	if has_arm64 { append(&out, "arm64") }
	if has_x86_64 { append(&out, "x86_64") }
	return out, true, ""
}

// compare_version_segments compares two dot/dash-separated version strings
// numerically segment by segment (like `sort -V`).
compare_version_segments :: proc(a, b: string) -> int {
	pa := strings.fields_proc(a, proc(r: rune) -> bool { return r == '.' || r == '-' || r == '_' }, context.temp_allocator)
	pb := strings.fields_proc(b, proc(r: rune) -> bool { return r == '.' || r == '-' || r == '_' }, context.temp_allocator)
	n := min(len(pa), len(pb))
	for i in 0 ..< n {
		na, aok := strconv.parse_int(pa[i])
		nb, bok := strconv.parse_int(pb[i])
		if aok && bok {
			if na != nb { return na < nb ? -1 : 1 }
		} else if pa[i] != pb[i] {
			return pa[i] < pb[i] ? -1 : 1
		}
	}
	if len(pa) != len(pb) { return len(pa) < len(pb) ? -1 : 1 }
	return 0
}

// select_highest_version_dir returns the highest-versioned child directory in
// `parent` that contains `required_rel` (if non-empty).
select_highest_version_dir :: proc(parent, required_rel: string, allocator := context.allocator) -> (string, bool) {
	f, err := os.open(parent)
	if err != nil { return "", false }
	defer os.close(f)
	entries, rerr := os.read_dir(f, -1, context.temp_allocator)
	if rerr != nil { return "", false }
	best := ""
	for e in entries {
		if e.type != .Directory { continue }
		if len(required_rel) > 0 {
			if !os.exists(fmt.tprintf("%s/%s/%s", parent, e.name, required_rel)) { continue }
		}
		if len(best) == 0 || compare_version_segments(e.name, best) > 0 {
			best = e.name
		}
	}
	if len(best) == 0 { return "", false }
	return fmt.aprintf("%s/%s", parent, best, allocator = allocator), true
}

// validate_elf_needed_libs checks `readelf -d` output for `libchiib_app.so`,
// rejecting any shared library outside the Android NDK public allowlist.
validate_elf_needed_libs :: proc(readelf_out, abi: string, allocator := context.allocator) -> (libs: [dynamic]string, ok: bool, err_msg: string) {
	libs = make([dynamic]string, 0, 8, allocator)
	for line in strings.split_lines(readelf_out, context.temp_allocator) {
		marker := "Shared library: ["
		idx := strings.index(line, marker)
		if idx < 0 { continue }
		rest := line[idx + len(marker):]
		end := strings.index_byte(rest, ']')
		if end <= 0 { continue }
		lib := rest[:end]
		switch lib {
		case "libandroid.so", "libjnigraphics.so", "libnativewindow.so",
		     "liblog.so", "libdl.so", "libm.so", "libc.so", "libz.so":
			append(&libs, strings.clone(lib, allocator))
		case:
			for s in libs { delete(s, allocator) }
			delete(libs)
			return nil, false, fmt.aprintf("unexpected NEEDED library in %s libchiib_app.so: %s", abi, lib, allocator = allocator)
		}
	}
	return libs, true, ""
}

@(private = "file")
collect_files_with_ext :: proc(dir, ext: string, out: ^[dynamic]string) {
	f, err := os.open(dir)
	if err != nil { return }
	defer os.close(f)
	entries, rerr := os.read_dir(f, -1, context.temp_allocator)
	if rerr != nil { return }
	for e in entries {
		full := fmt.tprintf("%s/%s", dir, e.name)
		if e.type == .Directory {
			collect_files_with_ext(full, ext, out)
		} else if strings.has_suffix(e.name, ext) {
			append(out, strings.clone(full, context.temp_allocator))
		}
	}
}

@(private = "file")
exec_step :: proc(argv: []string, env: []string, step_name: string, allocator := context.allocator) -> (stdout_s: string, ok: bool, err_msg: string) {
	st, out, err_b, perr := os.process_exec(os.Process_Desc{
		command = argv,
		env     = env,
	}, context.temp_allocator)
	if perr != nil {
		return "", false, fmt.aprintf("%s failed to launch: %v", step_name, perr, allocator = allocator)
	}
	if st.exit_code != 0 {
		msg := len(err_b) > 0 ? string(err_b) : string(out)
		return "", false, fmt.aprintf("%s failed (exit %d): %s", step_name, st.exit_code, strings.trim_space(msg), allocator = allocator)
	}
	return strings.clone(string(out), context.temp_allocator), true, ""
}

// build_android_apk_native builds, aligns, and signs an Android APK natively in
// Odin without invoking `scripts/build-android-apk.sh`.
build_android_apk_native :: proc(
	opts: Apk_Build_Opts,
	allocator := context.allocator,
) -> (apk_path: string, ok: bool, err_msg: string) {
	if len(opts.app_dir) == 0 {
		return "", false, strings.clone("app_dir is required", allocator)
	}
	app_dir := opts.app_dir
	if !filepath.is_abs(app_dir) {
		if abs, aerr := os.get_absolute_path(app_dir, context.temp_allocator); aerr == nil {
			app_dir = abs
		}
	}
	if !os.exists(app_dir) {
		return "", false, fmt.aprintf("app dir not found: %s", app_dir, allocator = allocator)
	}
	if bok, berr := ensure_project_scripts_bundle(app_dir); !bok {
		return "", false, strings.clone(berr, allocator)
	}
	root, rok := find_chiib_root(app_dir, context.temp_allocator)
	if !rok {
		return "", false, strings.clone("could not locate chiib root (vendor/chiib or CHIIB_ROOT)", allocator)
	}

	// Load optional chiib.json manifest for ABI / SDK / version / manifest defaults.
	m: Manifest
	has_m := false
	proj_dir := ""
	if mp, pdir, found := find_manifest(app_dir, context.temp_allocator); found {
		if loaded, lok := load_manifest(mp, context.temp_allocator); lok {
			m = loaded
			has_m = true
			proj_dir = pdir
		}
	}

	raw_abis := opts.abis
	if len(raw_abis) == 0 && has_m && len(m.android.abis) > 0 {
		raw_abis = m.android.abis
	}
	abis, aok, aerr := normalize_android_abis(raw_abis, context.temp_allocator)
	if !aok { return "", false, strings.clone(aerr, allocator) }

	if sok, serr := ensure_android_shims(root, abis[:], detect_app_uses_luau(app_dir), allocator); !sok {
		return "", false, serr
	}

	sdk, has_sdk := find_android_sdk(context.temp_allocator)
	if !has_sdk {
		return "", false, strings.clone("Android SDK not found (install via Android Studio or set ANDROID_HOME)", allocator)
	}
	ndk, has_ndk := find_android_ndk(context.temp_allocator)
	if !has_ndk {
		return "", false, fmt.aprintf("Android NDK not found under %s/ndk (install NDK in SDK Manager or set ANDROID_NDK_HOME)", sdk, allocator = allocator)
	}
	jdk, has_jdk := find_java_home(context.temp_allocator)
	if !has_jdk {
		return "", false, strings.clone("javac not found (install JDK 17/21 or set JAVA_HOME / chiib config --java-home)", allocator)
	}

	plat_dir, has_plat := select_highest_version_dir(fmt.tprintf("%s/platforms", sdk), "android.jar", context.temp_allocator)
	if !has_plat {
		return "", false, fmt.aprintf("no Android platform jar under %s/platforms", sdk, allocator = allocator)
	}
	android_jar := fmt.tprintf("%s/android.jar", plat_dir)

	build_tools, has_bt := select_highest_version_dir(fmt.tprintf("%s/build-tools", sdk), "aapt2", context.temp_allocator)
	if !has_bt {
		return "", false, fmt.aprintf("no Android build-tools under %s/build-tools", sdk, allocator = allocator)
	}

	ft_libs := fmt.tprintf("%s/.android-deps", root)
	if env_ft, ok_ft := os.lookup_env("ODIN_ANDROID_FT_LIBS", context.temp_allocator); ok_ft && len(env_ft) > 0 {
		ft_libs = env_ft
	}
	for abi in abis {
		libdir := fmt.tprintf("%s/%s", ft_libs, abi)
		if !os.exists(fmt.tprintf("%s/libfreetype.a", libdir)) || !os.exists(fmt.tprintf("%s/libharfbuzz.a", libdir)) {
			return "", false, fmt.aprintf(
				"missing Android FreeType/HarfBuzz archives in %s (run: ODIN_ANDROID_NDK=%s sh scripts/build-android-deps.sh)",
				libdir, ndk, allocator = allocator,
			)
		}
	}

	out_apk := opts.out_apk
	if len(out_apk) == 0 {
		out_apk = fmt.tprintf("%s/build/%s.apk", root, filepath.base(app_dir))
	} else if !filepath.is_abs(out_apk) {
		if abs, err := os.get_absolute_path(out_apk, context.temp_allocator); err == nil {
			out_apk = abs
		}
	}
	_ = os.make_directory_all(filepath.dir(out_apk))

	// Build child environment with ODIN_ANDROID_NDK, JAVA_HOME, and build-tools on PATH.
	env_base, _ := os.environ(context.temp_allocator)
	env := make([dynamic]string, 0, len(env_base) + 4, context.temp_allocator)
	old_path := ""
	for kv in env_base {
		if strings.has_prefix(kv, "ODIN_ANDROID_NDK=") ||
		   strings.has_prefix(kv, "ANDROID_HOME=") ||
		   strings.has_prefix(kv, "JAVA_HOME=") {
			continue
		}
		if strings.has_prefix(kv, "PATH=") {
			old_path = kv[5:]
			continue
		}
		append(&env, kv)
	}
	append(&env, fmt.tprintf("ODIN_ANDROID_NDK=%s", ndk))
	append(&env, fmt.tprintf("ANDROID_HOME=%s", sdk))
	append(&env, fmt.tprintf("JAVA_HOME=%s", jdk))
	append(&env, fmt.tprintf("PATH=%s/bin:%s:%s/platform-tools:%s", jdk, build_tools, sdk, old_path))

	tmp := fmt.tprintf("/tmp/chiib-apk-%d", os.get_pid())
	_ = os.make_directory_all(fmt.tprintf("%s/classes", tmp))
	_ = os.make_directory_all(fmt.tprintf("%s/dex", tmp))
	_ = os.make_directory_all(fmt.tprintf("%s/lib", tmp))
	defer _ = os.remove_all(tmp)

	// 1. Java host -> classes.dex
	java_files := make([dynamic]string, 0, 16, context.temp_allocator)
	collect_files_with_ext(fmt.tprintf("%s/platform/android/java", root), ".java", &java_files)
	slice.sort(java_files[:])
	javac_argv := make([dynamic]string, 0, 6 + len(java_files), context.temp_allocator)
	append(&javac_argv, fmt.tprintf("%s/bin/javac", jdk), "--release", "11", "-classpath", android_jar, "-d", fmt.tprintf("%s/classes", tmp))
	for jf in java_files { append(&javac_argv, jf) }
	if _, jok, jerr := exec_step(javac_argv[:], env[:], "javac", allocator); !jok { return "", false, jerr }

	class_files := make([dynamic]string, 0, 32, context.temp_allocator)
	collect_files_with_ext(fmt.tprintf("%s/classes", tmp), ".class", &class_files)
	slice.sort(class_files[:])
	d8_argv := make([dynamic]string, 0, 8 + len(class_files), context.temp_allocator)
	append(&d8_argv, fmt.tprintf("%s/d8", build_tools), "--min-api", "34", "--lib", android_jar, "--output", fmt.tprintf("%s/dex", tmp))
	for cf in class_files { append(&d8_argv, cf) }
	if _, dok, derr := exec_step(d8_argv[:], env[:], "d8", allocator); !dok { return "", false, derr }

	// 2. Cross-compile libchiib_app.so per ABI & verify NEEDED libs
	odin_bin, has_odin := find_tool_binary("odin", context.temp_allocator)
	if !has_odin { odin_bin = "odin" }
	readelf_bin, has_readelf := find_tool_binary("readelf", context.temp_allocator)

	for abi in abis {
		target := abi == "arm64" ? "linux_arm64" : "linux_amd64"
		abi_dir := abi == "arm64" ? "arm64-v8a" : "x86_64"
		libdir := fmt.tprintf("%s/%s", ft_libs, abi)
		outdir := fmt.tprintf("%s/lib/%s", tmp, abi_dir)
		_ = os.make_directory_all(outdir)
		so := fmt.tprintf("%s/libchiib_app.so", outdir)

		odin_argv := make([dynamic]string, 0, 14, context.temp_allocator)
		append(&odin_argv,
			odin_bin, "build", app_dir,
			fmt.tprintf("-collection:chiib=%s", root),
			fmt.tprintf("-target:%s", target),
			"-subtarget:android",
			"-minimum-os-version:34",
			"-build-mode:shared",
			"-no-entry-point",
		)
		if opts.validation { append(&odin_argv, "-define:CHIIB_ANDROID_VALIDATION=true") }
		if opts.inspect { append(&odin_argv, "-define:CHIIB_INSPECT=true") }
		append(&odin_argv, fmt.tprintf("-extra-linker-flags:-L%s -lz", libdir), fmt.tprintf("-out:%s", so))
		if _, ook, oerr := exec_step(odin_argv[:], env[:], fmt.tprintf("odin build (%s)", abi), allocator); !ook {
			return "", false, oerr
		}

		if has_readelf {
			re_out, rok2, rerr2 := exec_step({readelf_bin, "-d", so}, env[:], "readelf", allocator)
			if !rok2 { return "", false, rerr2 }
			_, vok, verr := validate_elf_needed_libs(re_out, abi, allocator)
			if !vok { return "", false, verr }
		}

		if opts.validation {
			layer_dir, has_ld := os.lookup_env("ODIN_ANDROID_VK_VALIDATION_LAYER", context.temp_allocator)
			layer := ""
			if has_ld && len(layer_dir) > 0 {
				for cand in ([?]string{
					fmt.tprintf("%s/%s/libVkLayer_khronos_validation.so", layer_dir, abi),
					fmt.tprintf("%s/%s/libVkLayer_khronos_validation.so", layer_dir, abi_dir),
					fmt.tprintf("%s/libVkLayer_khronos_validation.so", layer_dir),
				}) {
					if os.exists(cand) { layer = cand; break }
				}
			}
			if len(layer) == 0 {
				return "", false, fmt.aprintf("validation layer not found for %s; set ODIN_ANDROID_VK_VALIDATION_LAYER", abi, allocator = allocator)
			}
			if data, derr := os.read_entire_file_from_path(layer, context.temp_allocator); derr == nil {
				_ = os.write_entire_file(fmt.tprintf("%s/libVkLayer_khronos_validation.so", outdir), data)
			}
		}
	}

	// 3. Resolve AndroidManifest.xml + aapt2 link
	min_sdk := (has_m && m.android.min_sdk > 0) ? m.android.min_sdk : 34
	target_sdk := (has_m && m.android.target_sdk > 0) ? m.android.target_sdk : 34
	ver_code := (has_m && m.android.version_code > 0) ? m.android.version_code : 1
	ver_name := (has_m && len(m.android.version_name) > 0) ? m.android.version_name : "1.0"

	manifest := ""
	if len(opts.manifest_path) > 0 && os.exists(opts.manifest_path) {
		manifest = opts.manifest_path
	} else if has_m && len(m.android.manifest) > 0 {
		cand := filepath.is_abs(m.android.manifest) ? m.android.manifest : fmt.tprintf("%s/%s", proj_dir, m.android.manifest)
		if os.exists(cand) { manifest = cand }
	}
	if len(manifest) == 0 && os.exists(fmt.tprintf("%s/AndroidManifest.xml", app_dir)) {
		manifest = fmt.tprintf("%s/AndroidManifest.xml", app_dir)
	}
	if len(manifest) == 0 && os.exists(fmt.tprintf("%s/android/AndroidManifest.xml", filepath.dir(app_dir))) {
		manifest = fmt.tprintf("%s/android/AndroidManifest.xml", filepath.dir(app_dir))
	}
	if len(manifest) == 0 {
		manifest = fmt.tprintf("%s/AndroidManifest.xml", tmp)
		_ = os.write_entire_file(manifest, transmute([]u8)string(DEFAULT_ANDROID_MANIFEST))
	}

	// Resolve optional res/ directory and compile with aapt2 compile when present.
	res_dir := ""
	if len(opts.res_dir) > 0 && os.is_dir(opts.res_dir) {
		res_dir = opts.res_dir
	} else if has_m && len(m.android.res) > 0 {
		cand := filepath.is_abs(m.android.res) ? m.android.res : fmt.tprintf("%s/%s", proj_dir, m.android.res)
		if os.is_dir(cand) { res_dir = cand }
	}
	if len(res_dir) == 0 && os.is_dir(fmt.tprintf("%s/res", app_dir)) {
		res_dir = fmt.tprintf("%s/res", app_dir)
	}
	if len(res_dir) == 0 && os.is_dir(fmt.tprintf("%s/android/res", filepath.dir(app_dir))) {
		res_dir = fmt.tprintf("%s/android/res", filepath.dir(app_dir))
	}

	compiled_res := ""
	if len(res_dir) > 0 {
		compiled_res = fmt.tprintf("%s/compiled_res.zip", tmp)
		if _, cok, cerr := exec_step({
			fmt.tprintf("%s/aapt2", build_tools), "compile",
			"--dir", res_dir, "-o", compiled_res,
		}, env[:], "aapt2 compile", allocator); !cok {
			return "", false, cerr
		}
	}

	base_apk := fmt.tprintf("%s/base.apk", tmp)
	link_argv := make([dynamic]string, 0, 16, context.temp_allocator)
	append(&link_argv,
		fmt.tprintf("%s/aapt2", build_tools), "link",
		"-o", base_apk, "-I", android_jar, "--manifest", manifest,
		"--min-sdk-version", fmt.tprintf("%d", min_sdk),
		"--target-sdk-version", fmt.tprintf("%d", target_sdk),
		"--version-code", fmt.tprintf("%d", ver_code),
		"--version-name", ver_name,
	)
	if len(compiled_res) > 0 {
		append(&link_argv, compiled_res)
	}
	if _, a2ok, a2err := exec_step(link_argv[:], env[:], "aapt2 link", allocator); !a2ok {
		return "", false, a2err
	}

	// 4. Append classes.dex, lib/<abi>/*.so, and assets/ to base.apk
	py_script := `
import os, sys, zipfile
apk, dex, libroot, assets = sys.argv[1], sys.argv[2], sys.argv[3], sys.argv[4]
abis = sys.argv[5:]
with zipfile.ZipFile(apk, "a", zipfile.ZIP_DEFLATED) as z:
    z.write(dex, "classes.dex")
    for abi in abis:
        abi_dir = "arm64-v8a" if abi == "arm64" else "x86_64"
        d = os.path.join(libroot, abi_dir)
        for name in sorted(os.listdir(d)):
            if name.endswith(".so"):
                z.write(os.path.join(d, name), "lib/" + abi_dir + "/" + name)
    if os.path.isdir(assets):
        for r, _dirs, files in os.walk(assets):
            for name in sorted(files):
                full = os.path.join(r, name)
                rel = os.path.relpath(full, assets)
                arc = "assets/" + rel.replace(os.sep, "/")
                stored = os.path.splitext(name)[1].lower() in (".webm", ".mp4", ".mkv")
                z.write(full, arc, compress_type=zipfile.ZIP_STORED if stored else zipfile.ZIP_DEFLATED)
`
	py_argv := make([dynamic]string, 0, 10, context.temp_allocator)
	append(&py_argv, "python3", "-c", py_script, base_apk, fmt.tprintf("%s/dex/classes.dex", tmp), fmt.tprintf("%s/lib", tmp), fmt.tprintf("%s/assets", app_dir))
	for abi in abis { append(&py_argv, abi) }
	if _, pok, perr := exec_step(py_argv[:], env[:], "apk zip packaging", allocator); !pok { return "", false, perr }

	// 5. zipalign + debug keystore + apksigner
	unaligned := fmt.tprintf("%s/unaligned.apk", tmp)
	if _, zok, zerr := exec_step({
		fmt.tprintf("%s/zipalign", build_tools), "-p", "-f", "4", base_apk, unaligned,
	}, env[:], "zipalign", allocator); !zok {
		return "", false, zerr
	}

	keystore := fmt.tprintf("%s/debug.keystore", ft_libs)
	if !os.exists(keystore) {
		_ = os.make_directory_all(filepath.dir(keystore))
		if _, kok, kerr := exec_step({
			fmt.tprintf("%s/bin/keytool", jdk), "-genkeypair",
			"-keystore", keystore, "-alias", "androiddebugkey",
			"-storepass", "android", "-keypass", "android",
			"-dname", "CN=Android Debug,O=Android,C=US",
			"-keyalg", "RSA", "-keysize", "2048", "-validity", "10000",
		}, env[:], "keytool", allocator); !kok {
			return "", false, kerr
		}
	}

	if _, sok2, serr2 := exec_step({
		fmt.tprintf("%s/apksigner", build_tools), "sign",
		"--ks", keystore, "--ks-key-alias", "androiddebugkey",
		"--ks-pass", "pass:android", "--key-pass", "pass:android",
		"--min-sdk-version", "34", "--out", out_apk, unaligned,
	}, env[:], "apksigner", allocator); !sok2 {
		return "", false, serr2
	}

	return strings.clone(out_apk, allocator), true, ""
}
