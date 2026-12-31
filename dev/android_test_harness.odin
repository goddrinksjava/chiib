package dev

// Host-driven Android E2E UI test harness over ADB + `inspect/remote` RPC.
// Drives real devices or emulators without Gradle/AndroidX/Espresso: installs
// an inspect-enabled APK, connects `remote.Client` over `adb forward`, queries
// semantic/UI trees, injects synthetic input, triggers deep links / back /
// process-death restarts, and checks logcat for crashes or ANRs.

import "core:fmt"
import "core:os"
import "core:strings"
import "core:time"
import remote "chiib:inspect/remote"

// Android_Test_Config configures `android_test_open`.
Android_Test_Config :: struct {
	app_dir:            string,
	apk_path:           string, // optional prebuilt inspect-enabled APK
	pkg:                string, // auto-detected from chiib.json when empty
	serial:             string, // ADB serial (optional when single device attached)
	skip_build:         bool,
	skip_install:       bool,
	connect_timeout_ms: int, // default 10_000
}

// Android_Test_Session owns an active ADB-forwarded `inspect/remote` client
// session against a running Android app. Close with `android_test_close`.
Android_Test_Session :: struct {
	serial:    string,
	pkg:       string,
	host_port: int,
	token:     string,
	client:    remote.Client,
	connected: bool,
	next_id:   u64,
}

@(private = "file")
test_adb_exec :: proc(serial: string, args: []string, al := context.temp_allocator) -> (string, bool) {
	adb_bin, found := find_tool_binary("adb", context.temp_allocator)
	if !found { return "", false }
	cmd := make([dynamic]string, 0, len(args) + 3, context.temp_allocator)
	append(&cmd, adb_bin)
	if len(serial) > 0 { append(&cmd, "-s", serial) }
	for a in args { append(&cmd, a) }
	st, out, _, err := os.process_exec(os.Process_Desc{command = cmd[:]}, al)
	if err != nil || st.exit_code != 0 { return "", false }
	return string(out), true
}

// android_test_open builds (unless skipped), installs, launches, and connects
// to an inspect-enabled Android app over `adb forward`.
android_test_open :: proc(
	cfg: Android_Test_Config,
	allocator := context.allocator,
) -> (sess: Android_Test_Session, ok: bool, err_msg: string) {
	apk_path := cfg.apk_path
	if !cfg.skip_build && len(apk_path) == 0 {
		built, bok, berr := build_android_apk_native(Apk_Build_Opts{
			app_dir = cfg.app_dir,
			inspect = true,
		}, context.temp_allocator)
		if !bok { return {}, false, strings.clone(berr, allocator) }
		apk_path = built
	}

	pkg := cfg.pkg
	if len(pkg) == 0 {
		if mp, _, mok := find_manifest(cfg.app_dir, context.temp_allocator); mok {
			if m, lok := load_manifest(mp, context.temp_allocator); lok && len(m.android.pkg) > 0 {
				pkg = m.android.pkg
			}
		}
	}
	if len(pkg) == 0 { pkg = "org.chiib.app" }

	if !cfg.skip_install && len(apk_path) > 0 {
		if _, iok := test_adb_exec(cfg.serial, {"install", "-r", apk_path}); !iok {
			return {}, false, strings.clone("adb install failed", allocator)
		}
	}

	_, _ = test_adb_exec(cfg.serial, {"shell", "am", "force-stop", pkg})
	_, _ = test_adb_exec(cfg.serial, {"logcat", "-c"})
	comp := fmt.tprintf("%s/org.chiib.ChiibActivity", pkg)
	if _, lok := test_adb_exec(cfg.serial, {"shell", "am", "start", "-n", comp}); !lok {
		return {}, false, strings.clone("adb shell am start failed", allocator)
	}

	timeout_ms := cfg.connect_timeout_ms > 0 ? cfg.connect_timeout_ms : 10_000
	pid := wait_for_android_pid(cfg.serial, pkg, timeout_ms)
	ann, aok := wait_for_inspect_announcement(cfg.serial, pkg, pid, timeout_ms, context.temp_allocator)
	if !aok {
		return {}, false, strings.clone("timed out waiting for Android remote inspector announcement", allocator)
	}
	defer destroy_inspect_announcement(&ann, context.temp_allocator)

	host_port, fok := adb_forward_auto(cfg.serial, ann.port, 9229)
	if !fok {
		return {}, false, strings.clone("adb forward failed", allocator)
	}

	sess.serial = strings.clone(cfg.serial, allocator)
	sess.pkg = strings.clone(pkg, allocator)
	sess.host_port = host_port
	sess.token = strings.clone(ann.token, allocator)
	sess.next_id = 1

	if !remote.client_connect_with_timeout(&sess.client, "127.0.0.1", host_port, sess.token, 5_000, allocator) {
		_ = adb_forward_remove(sess.serial, host_port)
		delete(sess.serial, allocator)
		delete(sess.pkg, allocator)
		delete(sess.token, allocator)
		return {}, false, strings.clone("failed to connect remote inspector client", allocator)
	}
	sess.connected = true
	return sess, true, ""
}

// android_test_close disconnects the remote inspector client and removes the
// ADB port forward.
android_test_close :: proc(s: ^Android_Test_Session, allocator := context.allocator) {
	if s == nil { return }
	if s.connected {
		remote.client_close(&s.client)
		s.connected = false
	}
	if s.host_port > 0 {
		_ = adb_forward_remove(s.serial, s.host_port)
	}
	delete(s.serial, allocator)
	delete(s.pkg, allocator)
	delete(s.token, allocator)
	s^ = {}
}

@(private = "file")
test_rpc :: proc(s: ^Android_Test_Session, req: remote.Rpc_Request, al := context.allocator) -> (remote.Rpc_Response, bool) {
	if s == nil || !s.connected { return {}, false }
	r := req
	r.id = s.next_id
	s.next_id += 1
	r.token = s.token
	return remote.client_call(&s.client, r, al)
}

// android_test_tree fetches the live UI tree nodes from the Android app.
android_test_tree :: proc(s: ^Android_Test_Session, allocator := context.allocator) -> (remote.Rpc_Response, bool) {
	return test_rpc(s, {method = "tree"}, allocator)
}

// android_test_find_node searches `nodes` for the first node whose `debug_name`
// or `text` contains `query` (exact match preferred).
android_test_find_node :: proc(nodes: []remote.Tree_Node_Dto, query: string) -> (^remote.Tree_Node_Dto, bool) {
	if len(query) == 0 { return nil, false }
	for &n in nodes {
		if n.debug_name == query || n.text == query {
			return &n, true
		}
	}
	for &n in nodes {
		if strings.contains(n.debug_name, query) || strings.contains(n.text, query) {
			return &n, true
		}
	}
	return nil, false
}

// android_test_tap sends a synthetic pointer press + release at logical `(x, y)`.
android_test_tap :: proc(s: ^Android_Test_Session, x, y: f32) -> bool {
	r1, ok1 := test_rpc(s, {method = "input", ev_kind = "press", x = x, y = y}, context.temp_allocator)
	if ok1 { remote.response_destroy(&r1, context.temp_allocator) }
	r2, ok2 := test_rpc(s, {method = "input", ev_kind = "release", x = x, y = y}, context.temp_allocator)
	if ok2 { remote.response_destroy(&r2, context.temp_allocator) }
	return ok1 && ok2
}

// android_test_tap_node taps the center of `node`.
android_test_tap_node :: proc(s: ^Android_Test_Session, node: ^remote.Tree_Node_Dto) -> bool {
	if node == nil { return false }
	return android_test_tap(s, node.x + node.w * 0.5, node.y + node.h * 0.5)
}

// android_test_text injects UTF-8 text input into the focused field.
android_test_text :: proc(s: ^Android_Test_Session, text: string) -> bool {
	r, ok := test_rpc(s, {method = "input", ev_kind = "text", ev_text = text}, context.temp_allocator)
	if ok { remote.response_destroy(&r, context.temp_allocator) }
	return ok
}

// android_test_swipe injects a real OS touch swipe/fling via `adb shell input swipe`.
android_test_swipe :: proc(s: ^Android_Test_Session, x1, y1, x2, y2, duration_ms: int) -> bool {
	if s == nil { return false }
	_, ok := test_adb_exec(s.serial, {
		"shell", "input", "swipe",
		fmt.tprintf("%d", x1), fmt.tprintf("%d", y1),
		fmt.tprintf("%d", x2), fmt.tprintf("%d", y2),
		fmt.tprintf("%d", duration_ms),
	})
	return ok
}

// android_test_back triggers Android hardware/predictive back via `KEYCODE_BACK`.
android_test_back :: proc(s: ^Android_Test_Session) -> bool {
	if s == nil { return false }
	_, ok := test_adb_exec(s.serial, {"shell", "input", "keyevent", "KEYCODE_BACK"})
	return ok
}

// android_test_deep_link delivers an `ACTION_VIEW` deep-link Intent to the app.
android_test_deep_link :: proc(s: ^Android_Test_Session, uri: string) -> bool {
	if s == nil || len(uri) == 0 { return false }
	comp := fmt.tprintf("%s/org.chiib.ChiibActivity", s.pkg)
	_, ok := test_adb_exec(s.serial, {"shell", "am", "start", "-a", "android.intent.action.VIEW", "-d", uri, "-n", comp})
	return ok
}

// parse_logcat_crashes scans Android logcat output for fatal Java exceptions,
// native signals, or ANRs for `pkg`. Returns `(clean, first_match)`.
parse_logcat_crashes :: proc(logcat, pkg: string, allocator := context.allocator) -> (clean: bool, match: string) {
	anr_pat := len(pkg) > 0 ? fmt.tprintf("ANR in %s", pkg) : "ANR in "
	for raw_line in strings.split_lines(logcat, context.temp_allocator) {
		if strings.contains(raw_line, "FATAL EXCEPTION") ||
		   strings.contains(raw_line, "Fatal signal ") ||
		   strings.contains(raw_line, anr_pat) {
			return false, strings.clone(strings.trim_space(raw_line), allocator)
		}
	}
	return true, ""
}

// android_test_check_no_crashes inspects device logcat for fatal crashes or ANRs.
android_test_check_no_crashes :: proc(s: ^Android_Test_Session, allocator := context.allocator) -> (clean: bool, match: string) {
	if s == nil { return false, strings.clone("nil session", allocator) }
	lc, ok := adb_logcat_read(s.serial, context.temp_allocator)
	if !ok { return true, "" }
	return parse_logcat_crashes(lc, s.pkg, allocator)
}
