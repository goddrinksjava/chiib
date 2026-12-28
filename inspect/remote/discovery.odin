package inspect_remote

// Session discovery files for `chiib:inspect/remote` servers.
// Mirrors `hot/ipc.odin`: writes `<runtime_dir>/chiib-inspect-<pid>-<port>.json`
// with mode 0600 on `server_start` and removes it on `server_stop`, so
// `chiib`, `chiib-rpc`, and `chiib-inspect` find live local targets automatically with
// zero manual port/token copying.

import "core:encoding/json"
import "core:fmt"
import "core:os"
import "core:strings"
import "core:sys/posix"

// Remote_Discovery is the JSON record written by `server_start` for automatic
// session discovery by `chiib:dev`, `chiib`, `chiib-rpc`, and `chiib-inspect`.
Remote_Discovery :: struct {
	pid:      int    `json:"pid"`,
	port:     int    `json:"port"`,
	token:    string `json:"token"`,
	app:      string `json:"app"`,
	platform: string `json:"platform"`,
}

// discovery_dir returns `$XDG_RUNTIME_DIR` when set, else `"/tmp"`.
discovery_dir :: proc(allocator := context.allocator) -> string {
	if dir, ok := os.lookup_env("XDG_RUNTIME_DIR", allocator); ok && len(dir) > 0 {
		return dir
	}
	return strings.clone("/tmp", allocator)
}

// discovery_path returns `<runtime_dir>/chiib-inspect-<pid>-<port>.json`.
discovery_path :: proc(pid, port: int, allocator := context.allocator) -> string {
	dir := discovery_dir(context.temp_allocator)
	return fmt.aprintf("%s/chiib-inspect-%d-%d.json", dir, pid, port, allocator = allocator)
}

// discovery_pid_alive reports whether process `pid` currently exists.
discovery_pid_alive :: proc(pid: int) -> bool {
	if pid <= 0 { return false }
	when ODIN_OS == .Linux || ODIN_OS == .Darwin {
		if posix.kill(posix.pid_t(pid), posix.Signal(0)) == .OK {
			return true
		}
		return posix.errno() == .EPERM
	} else {
		return true
	}
}

// write_discovery writes `disc` to `path` with mode 0600 on POSIX systems.
write_discovery :: proc(path: string, disc: Remote_Discovery) -> bool {
	data, merr := json.marshal(disc, {}, context.temp_allocator)
	if merr != nil { return false }
	if werr := os.write_entire_file(path, data); werr != nil { return false }
	when ODIN_OS == .Linux || ODIN_OS == .Darwin {
		cpath := strings.clone_to_cstring(path, context.temp_allocator)
		_ = posix.chmod(cpath, {.IRUSR, .IWUSR})
	}
	return true
}

// read_discovery parses a `Remote_Discovery` JSON file at `path`.
read_discovery :: proc(path: string, allocator := context.allocator) -> (Remote_Discovery, bool) {
	data, rerr := os.read_entire_file(path, context.temp_allocator)
	if rerr != nil { return {}, false }
	disc: Remote_Discovery
	if uerr := json.unmarshal(data, &disc, allocator = allocator); uerr != nil {
		return {}, false
	}
	return disc, true
}

// destroy_discovery frees heap strings owned by `disc`.
destroy_discovery :: proc(disc: ^Remote_Discovery, allocator := context.allocator) {
	if disc == nil { return }
	delete(disc.token, allocator)
	delete(disc.app, allocator)
	delete(disc.platform, allocator)
	disc^ = {}
}

// remove_discovery deletes `path` (best-effort).
remove_discovery :: proc(path: string) {
	if len(path) == 0 { return }
	_ = os.remove(path)
}

// find_live_discoveries scans the runtime discovery directory for all live
// `chiib-inspect-*.json` records. Caller frees each entry with
// `destroy_discovery` and deletes the returned dynamic array.
find_live_discoveries :: proc(allocator := context.allocator) -> [dynamic]Remote_Discovery {
	out := make([dynamic]Remote_Discovery, 0, 4, allocator)
	dir := discovery_dir(context.temp_allocator)
	f, oerr := os.open(dir)
	if oerr != nil { return out }
	defer os.close(f)
	entries, rerr := os.read_dir(f, -1, context.temp_allocator)
	if rerr != nil { return out }
	for e in entries {
		if !strings.has_prefix(e.name, "chiib-inspect-") || !strings.has_suffix(e.name, ".json") {
			continue
		}
		full := fmt.aprintf("%s/%s", dir, e.name, allocator = context.temp_allocator)
		disc, ok := read_discovery(full, allocator)
		if !ok { continue }
		if !discovery_pid_alive(disc.pid) {
			destroy_discovery(&disc, allocator)
			continue
		}
		append(&out, disc)
	}
	return out
}
