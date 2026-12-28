package dev

import "core:crypto"
import "core:fmt"
import "core:os"
import "core:strings"

// Qr_Pair_Info holds the ADB wireless-debugging QR pairing credentials and
// the ADB pairing QR payload derived from them.
Qr_Pair_Info :: struct {
	service:  string,
	password: string,
	payload:  string,
}

// qr_pair_info_destroy frees the strings owned by `info`.
qr_pair_info_destroy :: proc(info: ^Qr_Pair_Info, allocator := context.allocator) {
	if info == nil { return }
	delete(info.service, allocator)
	delete(info.password, allocator)
	delete(info.payload, allocator)
	info^ = {}
}

@(private = "file")
random_alnum :: proc(n: int, allocator := context.allocator) -> string {
	chars := "abcdefghijklmnopqrstuvwxyz0123456789"
	raw := make([]u8, n, context.temp_allocator)
	defer delete(raw, context.temp_allocator)
	crypto.rand_bytes(raw)
	out := make([]u8, n, allocator)
	for i in 0 ..< n {
		out[i] = chars[int(raw[i]) % len(chars)]
	}
	return string(out)
}

// qr_pair_info_start creates a fresh ADB QR pairing service name, password,
// and `WIFI:T:ADB;S:...;P:...;;` payload.
qr_pair_info_start :: proc(allocator := context.allocator) -> Qr_Pair_Info {
	service := fmt.aprintf("chiib-%s", random_alnum(8, context.temp_allocator), allocator = allocator)
	password := random_alnum(8, allocator)
	payload := fmt.aprintf("WIFI:T:ADB;S:%s;P:%s;;", service, password, allocator = allocator)
	return Qr_Pair_Info{service = service, password = password, payload = payload}
}

// parse_mdns_service finds the endpoint address matching `service_name` and
// `service_type` in `adb mdns services` output.
parse_mdns_service :: proc(
	stdout: string,
	service_name: string,
	service_type: string,
	allocator := context.allocator,
) -> (string, bool) {
	for raw_line in strings.split_lines(stdout, context.temp_allocator) {
		line := strings.trim_space(raw_line)
		if len(line) == 0 { continue }
		fields := strings.fields(line, context.temp_allocator)
		if len(fields) >= 3 && fields[0] == service_name && strings.contains(fields[1], service_type) {
			return strings.clone(fields[2], allocator), true
		}
	}
	return "", false
}

// adb_mdns_services returns the stdout of `adb mdns services`.
adb_mdns_services :: proc(allocator := context.allocator) -> (string, bool) {
	adb_bin, ok := find_tool_binary("adb", context.temp_allocator)
	if !ok { return "", false }
	st, out, _, err := os.process_exec(os.Process_Desc{
		command = {adb_bin, "mdns", "services"},
	}, context.temp_allocator)
	if err != nil || st.exit_code != 0 { return "", false }
	return strings.clone(string(out), allocator), true
}

// adb_mdns_find_pairing looks up the wireless-debugging pairing endpoint for
// a QR service name. Returns ("", false) when the service is not advertised yet.
adb_mdns_find_pairing :: proc(service_name: string, allocator := context.allocator) -> (string, bool) {
	out, ok := adb_mdns_services(context.temp_allocator)
	if !ok { return "", false }
	return parse_mdns_service(out, service_name, "_adb-tls-pairing._tcp", allocator)
}

// adb_pair runs `adb pair <address> <code>`. Returns the trimmed adb output.
adb_pair :: proc(address, code: string, allocator := context.allocator) -> (ok: bool, message: string) {
	adb_bin, found := find_tool_binary("adb", context.temp_allocator)
	if !found { return false, strings.clone("adb not found on PATH", allocator) }
	st, out, err_b, perr := os.process_exec(os.Process_Desc{
		command = {adb_bin, "pair", address, code},
	}, context.temp_allocator)
	msg := len(out) > 0 ? string(out) : string(err_b)
	if len(err_b) > 0 && len(out) > 0 {
		msg = fmt.tprintf("%s %s", string(out), string(err_b))
	}
	if perr != nil { return false, fmt.aprintf("adb pair failed: %v", perr, allocator = allocator) }
	return st.exit_code == 0, strings.clone(strings.trim_space(msg), allocator)
}

// adb_connect runs `adb connect <address>`. Returns the trimmed adb output.
adb_connect :: proc(address: string, allocator := context.allocator) -> (ok: bool, message: string) {
	adb_bin, found := find_tool_binary("adb", context.temp_allocator)
	if !found { return false, strings.clone("adb not found on PATH", allocator) }
	st, out, err_b, perr := os.process_exec(os.Process_Desc{
		command = {adb_bin, "connect", address},
	}, context.temp_allocator)
	msg := len(err_b) > 0 ? string(err_b) : string(out)
	if perr != nil { return false, fmt.aprintf("adb connect failed: %v", perr, allocator = allocator) }
	lo := strings.to_lower(strings.trim_space(string(out)), context.temp_allocator)
	ok = st.exit_code == 0 && !strings.contains(lo, "failed") && !strings.contains(lo, "unable")
	return ok, strings.clone(strings.trim_space(msg), allocator)
}

// list_avds returns the Android emulator AVD names reported by `emulator -list-avds`.
list_avds :: proc(allocator := context.allocator) -> [dynamic]string {
	out := make([dynamic]string, 0, 4, allocator)
	emu, found := find_tool_binary("emulator", context.temp_allocator)
	if !found { return out }
	st, stdout, _, err := os.process_exec(os.Process_Desc{
		command = {emu, "-list-avds"},
	}, context.temp_allocator)
	if err != nil || st.exit_code != 0 { return out }
	for raw_line in strings.split_lines(string(stdout), context.temp_allocator) {
		name := strings.trim_space(raw_line)
		if len(name) > 0 { append(&out, strings.clone(name, allocator)) }
	}
	return out
}

// avds_destroy frees every AVD name in `list` and deletes the array.
avds_destroy :: proc(list: ^[dynamic]string, allocator := context.allocator) {
	if list == nil { return }
	for name in list^ { delete(name, allocator) }
	delete(list^)
	list^ = nil
}

// launch_emulator starts the Android emulator for `avd` in the background.
launch_emulator :: proc(avd: string, allocator := context.allocator) -> (ok: bool, err_msg: string) {
	if len(avd) == 0 { return false, strings.clone("AVD name is required", allocator) }
	emu, found := find_tool_binary("emulator", context.temp_allocator)
	if !found { return false, strings.clone("emulator not found on PATH (install Android SDK emulator)", allocator) }
	_, perr := os.process_start(os.Process_Desc{command = {emu, "-avd", avd}})
	if perr != nil { return false, fmt.aprintf("failed to launch emulator: %v", perr, allocator = allocator) }
	return true, ""
}

// adb_force_stop force-stops the Android package `pkg` on `serial`.
adb_force_stop :: proc(serial, pkg: string, allocator := context.allocator) -> (ok: bool, message: string) {
	if len(serial) == 0 || len(pkg) == 0 {
		return false, strings.clone("adb force-stop: missing serial or package", allocator)
	}
	adb_bin, found := find_tool_binary("adb", context.temp_allocator)
	if !found { return false, strings.clone("adb not found on PATH", allocator) }
	st, out, err_b, perr := os.process_exec(os.Process_Desc{
		command = {adb_bin, "-s", serial, "shell", "am", "force-stop", pkg},
	}, context.temp_allocator)
	msg := len(err_b) > 0 ? string(err_b) : string(out)
	if perr != nil {
		return false, fmt.aprintf("adb force-stop failed: %v", perr, allocator = allocator)
	}
	if st.exit_code != 0 {
		return false, fmt.aprintf("adb force-stop failed: %s", strings.trim_space(msg), allocator = allocator)
	}
	return true, fmt.aprintf("stopped %s on %s", pkg, serial, allocator = allocator)
}
