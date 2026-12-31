package dev

import "core:fmt"
import "core:mem"
import "core:os"
import "core:strings"
import "core:sync"
import "core:testing"
import "core:thread"
import "core:time"
import remote "chiib:inspect/remote"

@(test)
test_parse_adb_devices_output :: proc(t: ^testing.T) {
	sample := `List of devices attached
* daemon started successfully
R5CR123456A            device usb:1-2 product:panther model:Pixel_7 device:panther transport_id:1
emulator-5554          device product:sdk_gphone64_x86_64 model:sdk_gphone64_x86_64 device:emu64xa transport_id:2
ABCDEF9999             unauthorized transport_id:3
`
	list := parse_adb_devices_output(sample)
	defer targets_destroy(&list)

	testing.expect_value(t, len(list), 3)
	testing.expect_value(t, list[0].id, "R5CR123456A")
	testing.expect_value(t, list[0].kind, Target_Kind.Android_Device)
	testing.expect_value(t, list[0].name, "Pixel_7")
	testing.expect_value(t, list[0].state, "device")
	testing.expect_value(t, list[0].abi, "arm64")

	testing.expect_value(t, list[1].id, "emulator-5554")
	testing.expect_value(t, list[1].kind, Target_Kind.Android_Emulator)
	testing.expect_value(t, list[1].abi, "x86_64")

	testing.expect_value(t, list[2].state, "unauthorized")
}

@(test)
test_resolve_session :: proc(t: ^testing.T) {
	sessions := []Session{
		{id = "hot:1001", kind = .Hot_Host, pid = 1001, app = "workbench", port = 40001},
		{id = "inspect:2002:9229", kind = .Remote_Inspect, pid = 2002, app = "mobile_demo", port = 9229},
	}

	// Empty selector without prefer_kind is ambiguous (2 sessions).
	_, ambig := resolve_session(sessions, "")
	testing.expect(t, !ambig)

	// Empty selector WITH prefer_kind resolves uniquely.
	s1, ok1 := resolve_session(sessions, "", .Hot_Host)
	testing.expect(t, ok1 && s1.pid == 1001)

	s2, ok2 := resolve_session(sessions, "", .Remote_Inspect)
	testing.expect(t, ok2 && s2.port == 9229)

	// Exact ID, PID, and app-name substring.
	s3, ok3 := resolve_session(sessions, "inspect:2002:9229")
	testing.expect(t, ok3 && s3.pid == 2002)

	s4, ok4 := resolve_session(sessions, "1001")
	testing.expect(t, ok4 && s4.id == "hot:1001")

	s5, ok5 := resolve_session(sessions, "mobile")
	testing.expect(t, ok5 && s5.id == "inspect:2002:9229")
}

@(test)
test_build_desktop_run_command :: proc(t: ^testing.T) {
	hot_cmd, ok1, err1 := build_desktop_run_command(
		{app_dir = "examples/workbench", use_hot = true, backend = "vulkan"},
		"/repo/chiib", "/usr/bin/chiib-hot", "/usr/bin/odin",
	)
	defer free_argv(&hot_cmd)
	defer delete(err1)
	testing.expect(t, ok1 && len(hot_cmd) >= 6)
	testing.expect_value(t, hot_cmd[0], "/usr/bin/chiib-hot")
	testing.expect_value(t, hot_cmd[1], "examples/workbench")

	odin_cmd, ok2, err2 := build_desktop_run_command(
		{app_dir = "examples/mobile_demo", use_hot = false, inspect = true, backend = "software"},
		"/repo/chiib", "/usr/bin/chiib-hot", "/usr/bin/odin",
	)
	defer free_argv(&odin_cmd)
	defer delete(err2)
	testing.expect(t, ok2 && len(odin_cmd) >= 7)
	testing.expect_value(t, odin_cmd[0], "/usr/bin/odin")
	testing.expect_value(t, odin_cmd[1], "run")
	testing.expect_value(t, odin_cmd[4], "-define:CHIIB_INSPECT=true")
}

@(test)
test_discover_and_push_luau_end_to_end :: proc(t: ^testing.T) {
	srv: remote.Server
	testing.expect(t, remote.server_start(&srv, {app_name = "dev-test-luau", port = 0}))
	defer remote.server_stop(&srv)

	Got :: struct {
		ok:   bool,
		name: string,
		src:  string,
	}
	got: Got
	remote.server_set_script_reloader(&srv, proc(namespace, entry: string, scripts: []remote.Script_File_Dto, reset_state: bool, user: rawptr, al: mem.Allocator) -> (bool, string) {
		_ = namespace; _ = entry
		g := cast(^Got)user
		g.ok = true
		if len(scripts) > 0 { g.name = scripts[0].name; g.src = scripts[0].source }
		return true, ""
	}, &got)

	Poller :: struct {
		srv:  ^remote.Server,
		stop: bool,
	}
	p := Poller{srv = &srv}
	th := thread.create_and_start_with_poly_data(&p, proc(pl: ^Poller) {
		for !sync.atomic_load(&pl.stop) {
			_ = remote.server_poll(pl.srv, nil)
			time.sleep(1 * time.Millisecond)
		}
	})
	defer {
		sync.atomic_store(&p.stop, true)
		thread.destroy(th)
	}

	sessions := discover_sessions()
	defer sessions_destroy(&sessions)
	sess, found := resolve_session(sessions[:], "dev-test-luau", .Remote_Inspect)
	testing.expect(t, found && sess.port == srv.port)

	ok, err_msg := push_luau_source(sess, "applet.luau", "return { frame = function() end }")
	defer delete(err_msg)
	testing.expect(t, ok && got.ok)
}

@(test)
test_doctor_and_hot_detect :: proc(t: ^testing.T) {
	checks := run_doctor()
	defer doctor_destroy(&checks)
	testing.expect(t, len(checks) >= 5)

	// When run from repo root, workbench uses chiib:hot and mobile_demo does not.
	if root, ok := find_chiib_root(); ok {
		defer delete(root)
		testing.expect(t, detect_app_uses_hot("examples/workbench"))
		testing.expect(t, !detect_app_uses_hot("examples/mobile_demo"))

		// Relative start_dir (like `chiib run src`) must still walk up to root.
		rel_root, rel_ok := find_chiib_root("dev")
		defer delete(rel_root)
		testing.expect(t, rel_ok && rel_root == root)
	}
}

@(test)
test_manifest_and_android_xml_and_scaffold :: proc(t: ^testing.T) {
	tmp := fmt.tprintf("/tmp/chiib-dev-scaffold-%d", os.get_pid())
	defer _ = os.remove_all(tmp)

	ok, err_msg := scaffold_project({
		dir         = tmp,
		name        = "My Cool App",
		android_pkg = "com.example.cool",
		chiib_root  = "/opt/chiib",
		lang        = .Luau,
		platform    = .Both,
	})
	defer delete(err_msg)
	testing.expect(t, ok)

	// Manifest exists, loads cleanly, has abis list & android.manifest.
	mp, pdir, found := find_manifest(fmt.tprintf("%s/scripts", tmp))
	defer delete(mp)
	defer delete(pdir)
	testing.expect(t, found && pdir == tmp)

	m, mok := load_manifest(mp)
	defer manifest_destroy(&m)
	testing.expect(t, mok)
	testing.expect_value(t, m.schema, DEFAULT_SCHEMA_URL)
	testing.expect_value(t, m.name, "My Cool App")
	testing.expect_value(t, m.lang, "luau")
	testing.expect_value(t, manifest_project_lang(&m), Project_Lang.Luau)
	testing.expect_value(t, detect_app_project_lang(fmt.tprintf("%s/src", tmp)), Project_Lang.Luau)
	testing.expect_value(t, m.entry, "src")
	testing.expect_value(t, m.luau_entry, "scripts/app.luau")
	testing.expect_value(t, m.android.pkg, "com.example.cool")
	testing.expect_value(t, m.android.manifest, "android/AndroidManifest.xml")
	testing.expect_value(t, len(m.android.abis), 2)

	// Verify scaffolded editable AndroidManifest.xml exists with sane defaults.
	xml_bytes, xerr := os.read_entire_file_from_path(fmt.tprintf("%s/android/AndroidManifest.xml", tmp), context.allocator)
	defer delete(xml_bytes)
	testing.expect(t, xerr == nil)
	xml := string(xml_bytes)
	testing.expect(t, strings.contains(xml, `package="com.example.cool"`))
	testing.expect(t, strings.contains(xml, `android:label="My Cool App"`))
	testing.expect(t, strings.contains(xml, `<uses-permission android:name="android.permission.INTERNET"/>`))
	testing.expect(t, strings.contains(xml, `android:name="org.chiib.ChiibActivity"`))

	// Scaffolded Luau files must use a typed State + Schema<State> (bare field
	// tables yield a nil state) and wire Luau errors/logs to core:log (logcat).
	luau_bytes, luau_err := os.read_entire_file_from_path(fmt.tprintf("%s/scripts/app.luau", tmp), context.allocator)
	defer delete(luau_bytes)
	testing.expect(t, luau_err == nil)
	luau_src := string(luau_bytes)
	testing.expect(t, strings.contains(luau_src, "type State = {\n\tcount: number,\n}"))
	testing.expect(t, strings.contains(luau_src, "local function init(): State"))
	testing.expect(t, strings.contains(luau_src, "local function frame(state: State)"))
	testing.expect(t, strings.contains(luau_src, "init = init,"))

	main_bytes, main_err := os.read_entire_file_from_path(fmt.tprintf("%s/src/main.odin", tmp), context.allocator)
	defer delete(main_bytes)
	testing.expect(t, main_err == nil)
	main_src := string(main_bytes)
	testing.expect(t, strings.contains(main_src, "on_log"))
	testing.expect(t, strings.contains(main_src, "log.errorf"))
	testing.expect(t, strings.contains(main_src, "luau.install"))
	testing.expect(t, strings.contains(main_src, "scripts = SCRIPTS"))
	testing.expect(t, strings.contains(main_src, "remote.install"))
	testing.expect(t, strings.contains(main_src, "app.build_trampoline"))
	testing.expect(t, strings.contains(main_src, "when ui.CHIIB_INSPECT"))
	// Luau app host is thin: no Odin app State struct or Odin host toolbar.
	testing.expect(t, !strings.contains(main_src, "State :: struct"))
	testing.expect(t, !strings.contains(main_src, "ODIN + LUAU"))

	// Pure desktop Odin project should NOT create an android/ folder.
	tmp_desk := fmt.tprintf("/tmp/chiib-dev-desk-%d", os.get_pid())
	defer _ = os.remove_all(tmp_desk)
	ok_d, err_d := scaffold_project({dir = tmp_desk, name = "DeskApp", lang = .Odin, platform = .Desktop})
	defer delete(err_d)
	testing.expect(t, ok_d)
	testing.expect(t, !os.exists(fmt.tprintf("%s/android", tmp_desk)))
	desk_main, desk_err := os.read_entire_file_from_path(fmt.tprintf("%s/src/main.odin", tmp_desk), context.allocator)
	defer delete(desk_main)
	testing.expect(t, desk_err == nil)
	testing.expect(t, strings.contains(string(desk_main), "chiib:hot"))
	desk_manifest, desk_mpath, desk_ok := find_manifest(tmp_desk, context.temp_allocator)
	testing.expect(t, desk_ok)
	dm, dmok := load_manifest(desk_manifest, context.allocator)
	defer manifest_destroy(&dm)
	_ = desk_mpath
	testing.expect(t, dmok)
	testing.expect_value(t, dm.lang, "odin")
	testing.expect_value(t, manifest_project_lang(&dm), Project_Lang.Odin)
}


@(test)
test_project_lang_detection_and_fallback :: proc(t: ^testing.T) {
	// Explicit lang wins even if legacy luau_entry is present.
	m := Manifest{lang = "odin", luau_entry = "scripts/app.luau"}
	testing.expect_value(t, manifest_project_lang(&m), Project_Lang.Odin)
	m2 := Manifest{lang = "luau"}
	testing.expect_value(t, manifest_project_lang(&m2), Project_Lang.Luau)
	m3 := Manifest{luau_entry = "scripts/app.luau"}
	testing.expect_value(t, manifest_project_lang(&m3), Project_Lang.Luau)
	testing.expect_value(t, manifest_project_lang(&Manifest{}), Project_Lang.Unknown)

	tmp := fmt.tprintf("/tmp/chiib-lang-fallback-%d", os.get_pid())
	defer _ = os.remove_all(tmp)
	testing.expect(t, os.make_directory_all(fmt.tprintf("%s/src", tmp)) == nil)
	content := `{"name":"legacy","entry":"src","luau_entry":"scripts/app.luau"}`
	_ = os.write_entire_file(fmt.tprintf("%s/chiib.json", tmp), transmute([]u8)content)
	testing.expect_value(t, detect_app_project_lang(fmt.tprintf("%s/src", tmp)), Project_Lang.Luau)
}

@(test)
test_shim_archive_url_uses_release_tag :: proc(t: ^testing.T) {
	if v, ok := os.lookup_env("CHIIB_SHIMS_URL", context.temp_allocator); ok && len(v) > 0 {
		return // explicit environment override takes precedence
	}
	url := shim_archive_url("0.13.0", context.temp_allocator)
	testing.expect(t, strings.contains(url, "/releases/download/v0.13.0/chiib-shims-linux-x86_64.tar.gz"))
	url_v := shim_archive_url("v0.13.0", context.temp_allocator)
	testing.expect(t, strings.contains(url_v, "/releases/download/v0.13.0/"))
}

@(test)
test_normalize_android_abis :: proc(t: ^testing.T) {
	a1, ok1, _ := normalize_android_abis([]string{"arm64-v8a", "x86_64", "arm64"}, context.temp_allocator)
	testing.expect(t, ok1 && len(a1) == 2 && a1[0] == "arm64" && a1[1] == "x86_64")

	a2, ok2, _ := normalize_android_abis(nil, context.temp_allocator)
	testing.expect(t, ok2 && len(a2) == 2)

	_, ok3, _ := normalize_android_abis([]string{"mips"}, context.temp_allocator)
	testing.expect(t, !ok3)
}

@(test)
test_validate_elf_needed_libs :: proc(t: ^testing.T) {
	good := `
 0x0000000000000001 (NEEDED)             Shared library: [libandroid.so]
 0x0000000000000001 (NEEDED)             Shared library: [libc.so]
 0x0000000000000001 (NEEDED)             Shared library: [libz.so]
`
	libs, ok, _ := validate_elf_needed_libs(good, "arm64", context.temp_allocator)
	testing.expect(t, ok && len(libs) == 3)

	bad := ` 0x0000000000000001 (NEEDED)             Shared library: [libstdc++.so.6]`
	_, ok_bad, msg := validate_elf_needed_libs(bad, "arm64", context.temp_allocator)
	testing.expect(t, !ok_bad && strings.contains(msg, "libstdc++.so.6"))
}

@(test)
test_compare_version_segments :: proc(t: ^testing.T) {
	testing.expect(t, compare_version_segments("android-35", "android-34") > 0)
	testing.expect(t, compare_version_segments("34.0.0", "35.0.0") < 0)
	testing.expect(t, compare_version_segments("27.2.12479018", "27.1.12297006") > 0)
}

@(test)
test_user_config_roundtrip :: proc(t: ^testing.T) {
	tmp := fmt.tprintf("/tmp/chiib-dev-cfg-%d/config.json", os.get_pid())
	defer _ = os.remove_all(fmt.tprintf("/tmp/chiib-dev-cfg-%d", os.get_pid()))

	testing.expect(t, save_user_config_to(tmp, {
		android_sdk = "/opt/android/sdk",
		android_ndk = "/opt/android/sdk/ndk/27.0.0",
	}))
	loaded := load_user_config_from(tmp)
	defer user_config_destroy(&loaded)
	testing.expect_value(t, loaded.android_sdk, "/opt/android/sdk")
	testing.expect_value(t, loaded.android_ndk, "/opt/android/sdk/ndk/27.0.0")
}

@(test)
test_android_mdns_parse_and_qr_payload :: proc(t: ^testing.T) {
	sample := `List of discovered services
chiib-test-1234	_adb-tls-pairing._tcp	192.168.1.42:37123
other	_adb-tls-connect._tcp	192.168.1.42:41234`
	ep, ok := parse_mdns_service(sample, "chiib-test-1234", "_adb-tls-pairing._tcp")
	defer delete(ep)
	testing.expect(t, ok && ep == "192.168.1.42:37123")

	_, miss := parse_mdns_service(sample, "missing", "_adb-tls-pairing._tcp")
	testing.expect(t, !miss)

	info := qr_pair_info_start()
	defer qr_pair_info_destroy(&info)
	testing.expect(t, strings.has_prefix(info.service, "chiib-"))
	testing.expect_value(t, len(info.password), 8)
	testing.expect(t, strings.contains(info.payload, fmt.tprintf("WIFI:T:ADB;S:%s;P:%s;;", info.service, info.password)))
}

@(test)
test_parse_inspect_announcement_and_forward_list :: proc(t: ^testing.T) {
	sample_line := `12-28 21:00:00.000  1234  1234 I Chiib   : CHIIB_INSPECT {"app":"My Cool App","pid":1234,"port":45123,"token":"chiib-dev"}`
	a, ok := parse_inspect_announcement(sample_line, context.allocator)
	defer destroy_inspect_announcement(&a, context.allocator)
	testing.expect(t, ok)
	testing.expect_value(t, a.app, "My Cool App")
	testing.expect_value(t, a.pid, 1234)
	testing.expect_value(t, a.port, 45123)
	testing.expect_value(t, a.token, "chiib-dev")

	log_text := strings.concatenate({
		`I Chiib : CHIIB_INSPECT {"app":"app_a","pid":1,"port":1111,"token":"t1"}` + "\n",
		`I Chiib : CHIIB_INSPECT {"app":"app_b","pid":2,"port":2222,"token":"t2"}` + "\n",
		`I Chiib : unrelated line` + "\n",
	})
	defer delete(log_text)
	latest, lok := parse_latest_inspect_announcement(
		logcat = log_text,
		app_hint = "app_a",
		allocator = context.allocator,
	)
	defer destroy_inspect_announcement(&latest, context.allocator)
	testing.expect(t, lok)
	testing.expect_value(t, latest.port, 1111)
	latest_b, _ := parse_latest_inspect_announcement(
		logcat = log_text,
		app_hint = "",
		allocator = context.allocator,
	)
	defer destroy_inspect_announcement(&latest_b, context.allocator)
	testing.expect_value(t, latest_b.port, 2222)
	filtered, fok := parse_latest_inspect_announcement(
		logcat = log_text,
		pid_filter = 2,
		allocator = context.allocator,
	)
	defer destroy_inspect_announcement(&filtered, context.allocator)
	testing.expect(t, fok)
	testing.expect_value(t, filtered.port, 2222)
	_, missing := parse_latest_inspect_announcement(
		logcat = log_text,
		pid_filter = 999,
		allocator = context.allocator,
	)
	testing.expect(t, !missing)

	forwards := parse_adb_forward_list(
		"device-a tcp:9229 tcp:45123\nemulator-5554 tcp:39001 tcp:9229\n",
		context.allocator,
	)
	defer adb_forwards_destroy(&forwards, context.allocator)
	testing.expect_value(t, len(forwards), 2)
	testing.expect_value(t, forwards[0].serial, "device-a")
	testing.expect_value(t, forwards[0].local_port, 9229)
	testing.expect_value(t, forwards[0].remote_port, 45123)
	testing.expect_value(t, forwards[1].local_port, 39001)
}

@(test)
test_resolve_android_session_by_serial :: proc(t: ^testing.T) {
	sessions := []Session{
		{id = "inspect:123:9229", kind = .Remote_Inspect, pid = 123, app = "desktop", port = 9229},
		{id = "inspect:android:emulator-5554:9229", kind = .Remote_Inspect, app = "mobile_demo", port = 9229},
		{id = "inspect:android:R5CR123456A:40001", kind = .Remote_Inspect, app = "mobile_demo", port = 40001},
	}
	s1, ok1 := resolve_android_session(sessions, "emulator-5554")
	testing.expect(t, ok1 && s1.port == 9229)
	s2, ok2 := resolve_android_session(sessions, "R5CR123456A")
	testing.expect(t, ok2 && s2.port == 40001)
	_, miss := resolve_android_session(sessions, "missing")
	testing.expect(t, !miss)
}
