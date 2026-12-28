package dev

// Android remote-inspector discovery: structured logcat announcements,
// per-device adb forwarding, and host-side forward records used by session
// discovery.

import "core:encoding/json"
import "core:fmt"
import "core:net"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:sys/posix"
import "core:time"
import remote "chiib:inspect/remote"

// Inspect_Announcement is emitted by `chiib:inspect/remote` on Android as
// `CHIIB_INSPECT {json}` in logcat when the remote inspector server starts.
Inspect_Announcement :: struct {
	app:   string,
	token: string,
	pid:   int,
	port:  int,
}

// destroy_inspect_announcement frees heap strings owned by `a`.
destroy_inspect_announcement :: proc(a: ^Inspect_Announcement, allocator := context.allocator) {
	if a == nil { return }
	delete(a.app, allocator)
	delete(a.token, allocator)
	a^ = {}
}

// parse_inspect_announcement extracts the structured JSON announcement from
// one logcat line (or any line containing the `CHIIB_INSPECT ` marker).
parse_inspect_announcement :: proc(
	line: string,
	allocator := context.allocator,
) -> (Inspect_Announcement, bool) {
	marker := "CHIIB_INSPECT "
	idx := strings.index(line, marker)
	if idx < 0 { return {}, false }
	payload := strings.trim_space(line[idx + len(marker):])
	Dto :: struct {
		app:   string `json:"app"`,
		pid:   int    `json:"pid"`,
		port:  int    `json:"port"`,
		token: string `json:"token"`,
	}
	dto: Dto
	if uerr := json.unmarshal(transmute([]u8)payload, &dto, allocator = context.temp_allocator); uerr != nil {
		return {}, false
	}
	if dto.port <= 0 || dto.port > 65535 || len(dto.token) == 0 { return {}, false }
	return Inspect_Announcement{
		app   = strings.clone(dto.app, allocator),
		token = strings.clone(dto.token, allocator),
		pid   = dto.pid,
		port  = dto.port,
	}, true
}

// parse_latest_inspect_announcement scans logcat text and returns the newest
// announcement. When `pid_filter` is non-zero only that process is matched;
// when `app_hint` is non-empty, matching apps win over non-matching ones.
parse_latest_inspect_announcement :: proc(
	logcat: string,
	app_hint := "",
	pid_filter := 0,
	allocator := context.allocator,
) -> (Inspect_Announcement, bool) {
	match: Inspect_Announcement
	has_match := false
	latest: Inspect_Announcement
	has_latest := false
	hint_lo := len(app_hint) > 0 ? strings.to_lower(app_hint, context.temp_allocator) : ""
	for raw_line in strings.split_lines(logcat, context.temp_allocator) {
		a, parsed := parse_inspect_announcement(raw_line, allocator)
		if !parsed { continue }
		if pid_filter > 0 && a.pid != pid_filter {
			destroy_inspect_announcement(&a, allocator)
			continue
		}
		if len(hint_lo) > 0 && strings.contains(strings.to_lower(a.app, context.temp_allocator), hint_lo) {
			if has_match { destroy_inspect_announcement(&match, allocator) }
			match = a
			has_match = true
			continue
		}
		if has_latest { destroy_inspect_announcement(&latest, allocator) }
		latest = a
		has_latest = true
	}
	if has_match {
		if has_latest { destroy_inspect_announcement(&latest, allocator) }
		return match, true
	}
	if has_latest { return latest, true }
	return {}, false
}

// adb_logcat_read returns the current `Chiib`-tagged logcat buffer for serial.
adb_logcat_read :: proc(serial: string, allocator := context.allocator) -> (out: string, ok: bool) {
	adb_bin, found := find_tool_binary("adb", context.temp_allocator)
	if !found { return "", false }
	st, stdout, _, perr := os.process_exec(os.Process_Desc{
		command = {adb_bin, "-s", serial, "logcat", "-d", "-s", "Chiib:*"},
	}, context.temp_allocator)
	if perr != nil || st.exit_code != 0 { return "", false }
	return strings.clone(string(stdout), allocator), true
}

// adb_pidof returns the current process id for Android package `pkg` on
// `serial`, or 0 when the package is not running or adb is unavailable.
adb_pidof :: proc(serial, pkg: string) -> int {
	if len(serial) == 0 || len(pkg) == 0 { return 0 }
	adb_bin, found := find_tool_binary("adb", context.temp_allocator)
	if !found { return 0 }
	st, stdout, _, perr := os.process_exec(os.Process_Desc{
		command = {adb_bin, "-s", serial, "shell", "pidof", pkg},
	}, context.temp_allocator)
	if perr != nil || st.exit_code != 0 { return 0 }
	fields := strings.fields(string(stdout), context.temp_allocator)
	if len(fields) == 0 { return 0 }
	pid, ok := strconv.parse_int(fields[0])
	if !ok || pid <= 0 { return 0 }
	return pid
}

// wait_for_android_pid polls `adb shell pidof <pkg>` until the package process
// appears or `timeout_ms` elapses; returns 0 when unavailable.
wait_for_android_pid :: proc(serial, pkg: string, timeout_ms := 2_000) -> int {
	start := time.tick_now()
	limit := time.Duration(timeout_ms) * time.Millisecond
	for {
		if pid := adb_pidof(serial, pkg); pid > 0 { return pid }
		if time.tick_since(start) >= limit { break }
		time.sleep(50 * time.Millisecond)
	}
	return 0
}

// adb_discover_inspect_announcement reads logcat for serial and parses the
// latest structured remote-inspector announcement.
adb_discover_inspect_announcement :: proc(
	serial: string,
	app_hint := "",
	pid_filter := 0,
	allocator := context.allocator,
) -> (Inspect_Announcement, bool) {
	logcat, ok := adb_logcat_read(serial, context.temp_allocator)
	if !ok { return {}, false }
	return parse_latest_inspect_announcement(logcat, app_hint, pid_filter, allocator)
}

// wait_for_inspect_announcement polls logcat for a structured announcement,
// optionally restricted to process `pid_filter`. Caller frees the result with
// `destroy_inspect_announcement(ann, allocator)`.
wait_for_inspect_announcement :: proc(
	serial: string,
	app_hint := "",
	pid_filter := 0,
	timeout_ms := 5_000,
	allocator := context.allocator,
) -> (Inspect_Announcement, bool) {
	start := time.tick_now()
	limit := time.Duration(timeout_ms) * time.Millisecond
	for {
		if a, ok := adb_discover_inspect_announcement(serial, app_hint, pid_filter, allocator); ok {
			return a, true
		}
		if time.tick_since(start) >= limit { break }
		time.sleep(100 * time.Millisecond)
	}
	return {}, false
}

// Adb_Forward is one `adb forward --list` entry.
Adb_Forward :: struct {
	serial:      string,
	local_port:  int,
	remote_port: int,
}

// parse_adb_forward_list parses `adb forward --list` output lines of the form
// `serial tcp:<local> tcp:<remote>`.
parse_adb_forward_list :: proc(text: string, allocator := context.allocator) -> [dynamic]Adb_Forward {
	out := make([dynamic]Adb_Forward, 0, 4, allocator)
	for raw_line in strings.split_lines(text, context.temp_allocator) {
		line := strings.trim_space(raw_line)
		if len(line) == 0 { continue }
		fields := strings.fields(line, context.temp_allocator)
		if len(fields) < 3 { continue }
		lp, lok := parse_tcp_port(fields[1])
		rp, rok := parse_tcp_port(fields[2])
		if !lok || !rok { continue }
		append(&out, Adb_Forward{
			serial      = strings.clone(fields[0], allocator),
			local_port  = lp,
			remote_port = rp,
		})
	}
	return out
}

@(private = "file")
parse_tcp_port :: proc(s: string) -> (int, bool) {
	if !strings.has_prefix(s, "tcp:") { return 0, false }
	n, ok := strconv.parse_int(s[4:])
	if !ok || n <= 0 || n > 65535 { return 0, false }
	return n, true
}

// adb_forward_list returns all active adb port forwards.
adb_forward_list :: proc(allocator := context.allocator) -> [dynamic]Adb_Forward {
	adb_bin, found := find_tool_binary("adb", context.temp_allocator)
	if !found { return make([dynamic]Adb_Forward, 0, 0, allocator) }
	st, stdout, _, perr := os.process_exec(os.Process_Desc{
		command = {adb_bin, "forward", "--list"},
	}, context.temp_allocator)
	if perr != nil || st.exit_code != 0 {
		return make([dynamic]Adb_Forward, 0, 0, allocator)
	}
	return parse_adb_forward_list(string(stdout), allocator)
}

// adb_forwards_destroy frees all entries returned by adb_forward_list.
adb_forwards_destroy :: proc(list: ^[dynamic]Adb_Forward, allocator := context.allocator) {
	if list == nil { return }
	for &f in list^ { delete(f.serial, allocator) }
	delete(list^)
	list^ = nil
}

@(private = "file")
find_free_local_port :: proc() -> int {
	sock, err := net.listen_tcp({address = net.IP4_Loopback, port = 0})
	if err != nil { return 0 }
	defer net.close(sock)
	ep, berr := net.bound_endpoint(sock)
	if berr != nil { return 0 }
	return ep.port
}

// adb_forward_auto forwards device-side `remote_port` to a host loopback port.
// It reuses `preferred_local` when free or already owned by `serial` (rebinding
// it); otherwise it picks a free loopback port so multiple devices/apps can be
// inspected concurrently.
adb_forward_auto :: proc(
	serial: string,
	remote_port: int,
	preferred_local := 9229,
) -> (local_port: int, ok: bool) {
	if len(serial) == 0 || remote_port <= 0 || remote_port > 65535 { return 0, false }
	forwards := adb_forward_list(context.temp_allocator)
	defer adb_forwards_destroy(&forwards, context.temp_allocator)
	blocked := false
	if preferred_local > 0 {
		for f in forwards {
			if f.local_port != preferred_local { continue }
			if f.serial == serial {
				if !adb_forward_remove(serial, preferred_local) { blocked = true }
			} else {
				blocked = true
			}
			break
		}
	}
	if preferred_local > 0 && !blocked {
		if adb_forward(serial, preferred_local, remote_port) {
			return preferred_local, true
		}
	}
	for _ in 0 ..< 8 {
		free_port := find_free_local_port()
		if free_port <= 0 { break }
		if adb_forward(serial, free_port, remote_port) {
			return free_port, true
		}
	}
	return 0, false
}

// adb_forward_remove removes one adb forward mapping for serial/local_port and
// deletes its host-side forward record (best effort).
adb_forward_remove :: proc(serial: string, local_port: int) -> bool {
	if len(serial) == 0 || local_port <= 0 { return false }
	adb_bin, found := find_tool_binary("adb", context.temp_allocator)
	if !found { return false }
	local_s := fmt.tprintf("tcp:%d", local_port)
	st, _, _, err := os.process_exec(os.Process_Desc{
		command = {adb_bin, "-s", serial, "forward", "--remove", local_s},
	}, context.temp_allocator)
	ok := err == nil && st.exit_code == 0
	if ok { remove_forward_record(serial, local_port) }
	return ok
}

// Forward_Record stores host-side metadata for an Android forwarded inspector
// session so companion/CLI discovery knows its token/app without re-reading
// logcat.
Forward_Record :: struct {
	serial:      string `json:"serial"`,
	host_port:   int    `json:"host_port"`,
	device_port: int    `json:"device_port"`,
	token:       string `json:"token"`,
	app:         string `json:"app"`,
}

@(private = "file")
sanitize_component :: proc(s: string, allocator := context.temp_allocator) -> string {
	b := strings.builder_make(allocator)
	for i in 0 ..< len(s) {
		ch := s[i]
		if (ch >= 'a' && ch <= 'z') || (ch >= 'A' && ch <= 'Z') ||
		   (ch >= '0' && ch <= '9') || ch == '_' || ch == '-' {
			strings.write_byte(&b, ch)
		} else {
			strings.write_byte(&b, '_')
		}
	}
	return strings.to_string(b)
}

@(private = "file")
forward_record_path :: proc(serial: string, host_port: int, allocator := context.allocator) -> string {
	dir := remote.discovery_dir(context.temp_allocator)
	key := sanitize_component(serial, context.temp_allocator)
	return fmt.aprintf("%s/chiib-forward-%s-%d.json", dir, key, host_port, allocator = allocator)
}

// write_forward_record persists host-side metadata for a forwarded Android
// inspector session (mode 0600 on POSIX).
write_forward_record :: proc(rec: Forward_Record) -> bool {
	if len(rec.serial) == 0 || rec.host_port <= 0 { return false }
	path := forward_record_path(rec.serial, rec.host_port, context.temp_allocator)
	data, merr := json.marshal(rec, {}, context.temp_allocator)
	if merr != nil { return false }
	if werr := os.write_entire_file(path, data); werr != nil { return false }
	when ODIN_OS == .Linux || ODIN_OS == .Darwin {
		cpath := strings.clone_to_cstring(path, context.temp_allocator)
		_ = posix.chmod(cpath, {.IRUSR, .IWUSR})
	}
	return true
}

// remove_forward_record deletes the host-side forward record (best effort).
remove_forward_record :: proc(serial: string, host_port: int) {
	if len(serial) == 0 || host_port <= 0 { return }
	path := forward_record_path(serial, host_port, context.temp_allocator)
	_ = os.remove(path)
}

// forward_record_destroy frees strings owned by `rec`.
forward_record_destroy :: proc(rec: ^Forward_Record, allocator := context.allocator) {
	if rec == nil { return }
	delete(rec.serial, allocator)
	delete(rec.token, allocator)
	delete(rec.app, allocator)
	rec^ = {}
}

// find_forward_records scans the runtime discovery directory for host-side
// Android forward records. Caller frees entries with forward_record_destroy.
find_forward_records :: proc(allocator := context.allocator) -> [dynamic]Forward_Record {
	out := make([dynamic]Forward_Record, 0, 4, allocator)
	dir := remote.discovery_dir(context.temp_allocator)
	f, oerr := os.open(dir)
	if oerr != nil { return out }
	defer os.close(f)
	entries, rerr := os.read_dir(f, -1, context.temp_allocator)
	if rerr != nil { return out }
	for e in entries {
		if !strings.has_prefix(e.name, "chiib-forward-") || !strings.has_suffix(e.name, ".json") { continue }
		full := fmt.tprintf("%s/%s", dir, e.name)
		data, derr := os.read_entire_file_from_path(full, context.temp_allocator)
		if derr != nil { continue }
		rec: Forward_Record
		if uerr := json.unmarshal(data, &rec, allocator = allocator); uerr != nil { continue }
		if len(rec.serial) == 0 || rec.host_port <= 0 || len(rec.token) == 0 {
			forward_record_destroy(&rec, allocator)
			continue
		}
		append(&out, rec)
	}
	return out
}
