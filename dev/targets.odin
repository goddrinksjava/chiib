package dev

import "core:fmt"
import "core:os"
import "core:strings"

// Target_Kind identifies whether a run/inspect target is the local desktop or
// an attached Android device/emulator.
Target_Kind :: enum {
	Desktop,
	Android_Device,
	Android_Emulator,
}

// Target describes one selectable deployment target (local desktop or ADB
// Android device/emulator).
Target :: struct {
	id:    string      `json:"id"`,
	kind:  Target_Kind `json:"kind"`,
	name:  string      `json:"name"`,
	model: string      `json:"model,omitempty"`,
	state: string      `json:"state"`,
	abi:   string      `json:"abi,omitempty"`,
}

// target_destroy frees heap strings owned by `t`.
target_destroy :: proc(t: ^Target, allocator := context.allocator) {
	if t == nil { return }
	delete(t.id, allocator)
	delete(t.name, allocator)
	delete(t.model, allocator)
	delete(t.state, allocator)
	delete(t.abi, allocator)
	t^ = {}
}

// targets_destroy frees every `Target` in `list` and deletes the dynamic array.
targets_destroy :: proc(list: ^[dynamic]Target, allocator := context.allocator) {
	if list == nil { return }
	for &t in list { target_destroy(&t, allocator) }
	delete(list^)
	list^ = nil
}

// parse_adb_devices_output parses the stdout of `adb devices -l` into a list
// of Android `Target` records. Pure function suitable for headless unit tests.
parse_adb_devices_output :: proc(text: string, allocator := context.allocator) -> [dynamic]Target {
	out := make([dynamic]Target, 0, 4, allocator)
	lines := strings.split_lines(text, context.temp_allocator)
	for raw_line in lines {
		line := strings.trim_space(raw_line)
		if len(line) == 0 || strings.has_prefix(line, "List of devices") || strings.has_prefix(line, "*") {
			continue
		}
		fields := strings.fields(line, context.temp_allocator)
		if len(fields) < 2 { continue }
		serial := fields[0]
		state := fields[1]
		model := ""
		product := ""
		for f in fields[2:] {
			if strings.has_prefix(f, "model:") {
				model = strings.trim_prefix(f, "model:")
			} else if strings.has_prefix(f, "product:") {
				product = strings.trim_prefix(f, "product:")
			}
		}
		is_emu := strings.has_prefix(serial, "emulator-")
		kind := is_emu ? Target_Kind.Android_Emulator : Target_Kind.Android_Device
		display := len(model) > 0 ? strings.clone(model, allocator) : strings.clone(serial, allocator)
		abi := "arm64"
		if strings.contains(product, "x86_64") || strings.contains(model, "x86_64") {
			abi = "x86_64"
		}
		append(&out, Target{
			id    = strings.clone(serial, allocator),
			kind  = kind,
			name  = display,
			model = strings.clone(model, allocator),
			state = strings.clone(state, allocator),
			abi   = strings.clone(abi, allocator),
		})
	}
	return out
}

// discover_targets returns the local desktop target followed by any Android
// devices/emulators reported by `adb devices -l`.
discover_targets :: proc(allocator := context.allocator) -> [dynamic]Target {
	out := make([dynamic]Target, 0, 4, allocator)
	plat_name := "Linux Desktop"
	plat_abi := "x86_64"
	when ODIN_OS == .Darwin  { plat_name = "macOS Desktop" }
	when ODIN_OS == .Windows { plat_name = "Windows Desktop" }
	when ODIN_ARCH == .arm64 { plat_abi = "arm64" }

	append(&out, Target{
		id    = strings.clone("desktop", allocator),
		kind  = .Desktop,
		name  = strings.clone(plat_name, allocator),
		model = strings.clone("local", allocator),
		state = strings.clone("ready", allocator),
		abi   = strings.clone(plat_abi, allocator),
	})

	if adb_bin, ok := find_tool_binary("adb", context.temp_allocator); ok {
		st, stdout, _, err := os.process_exec(os.Process_Desc{
			command = {adb_bin, "devices", "-l"},
		}, context.temp_allocator)
		if err == nil && st.exit_code == 0 {
			android_targets := parse_adb_devices_output(string(stdout), allocator)
			defer delete(android_targets)
			for t in android_targets {
				append(&out, t)
			}
		}
	}
	return out
}

// adb_forward forwards `tcp:<local_port>` on the host to `tcp:<remote_port>` on
// Android device `serial` so `chiib-ctl` and `chiib-inspect` can connect over
// loopback.
adb_forward :: proc(serial: string, local_port, remote_port: int) -> bool {
	adb_bin, ok := find_tool_binary("adb", context.temp_allocator)
	if !ok { return false }
	local_s := fmt.tprintf("tcp:%d", local_port)
	remote_s := fmt.tprintf("tcp:%d", remote_port)
	cmd := [?]string{adb_bin, "-s", serial, "forward", local_s, remote_s}
	st, _, _, err := os.process_exec(os.Process_Desc{command = cmd[:]}, context.temp_allocator)
	return err == nil && st.exit_code == 0
}

// adb_install_and_launch installs `apk_path` onto `serial` and starts its main
// activity (`pkg_name/activity`).
adb_install_and_launch :: proc(
	serial, apk_path, pkg_name, activity: string,
	allocator := context.allocator,
) -> (ok: bool, err_msg: string) {
	adb_bin, found := find_tool_binary("adb", context.temp_allocator)
	if !found { return false, strings.clone("adb not found on PATH", allocator) }

	st1, out1, err1, perr1 := os.process_exec(os.Process_Desc{
		command = {adb_bin, "-s", serial, "install", "-r", apk_path},
	}, context.temp_allocator)
	if perr1 != nil || st1.exit_code != 0 {
		msg := len(err1) > 0 ? string(err1) : string(out1)
		return false, fmt.aprintf("adb install failed: %s", strings.trim_space(msg), allocator = allocator)
	}

	comp := fmt.tprintf("%s/%s", pkg_name, activity)
	st2, out2, err2, perr2 := os.process_exec(os.Process_Desc{
		command = {adb_bin, "-s", serial, "shell", "am", "start", "-n", comp},
	}, context.temp_allocator)
	if perr2 != nil || st2.exit_code != 0 {
		msg := len(err2) > 0 ? string(err2) : string(out2)
		return false, fmt.aprintf("adb am start failed: %s", strings.trim_space(msg), allocator = allocator)
	}
	return true, ""
}
