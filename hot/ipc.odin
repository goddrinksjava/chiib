package hot

// Framed loopback-TCP IPC and discovery helpers shared by chiib-hot and
// chiib-rpc: ephemeral 127.0.0.1 port + per-session random token written to
// a mode-0600 discovery JSON file, with a fixed 16-byte little-endian header
// framing each JSON body.

import "core:crypto"
import "core:encoding/hex"
import "core:encoding/json"
import "core:fmt"
import "core:mem"
import "core:net"
import "core:os"
import "core:strings"
import "core:sys/posix"

IPC_MAGIC :: [4]u8{'C', 'H', 'O', 'T'}
IPC_VERSION :: u16(1)
IPC_MAX_BODY :: u32(4 * 1024 * 1024)

// Ipc_Header frames every IPC message (16 bytes, little-endian).
Ipc_Header :: struct #packed {
	magic:    [4]u8,
	version:  u16,
	flags:    u16,
	body_len: u32,
	reserved: u32,
}

// Ipc_Discovery is written to `<runtime_dir>/chiib-hot-<pid>.json` by
// chiib-hot and read by chiib/chiib-rpc to locate and authenticate to a live host.
Ipc_Discovery :: struct {
	pid:   int    `json:"pid"`,
	port:  int    `json:"port"`,
	token: string `json:"token"`,
	app:   string `json:"app"`,
}

@(private = "file")
write_exact :: proc(sock: net.TCP_Socket, data: []u8) -> bool {
	sent := 0
	for sent < len(data) {
		n, err := net.send_tcp(sock, data[sent:])
		if err != nil || n <= 0 { return false }
		sent += n
	}
	return true
}

@(private = "file")
read_exact :: proc(sock: net.TCP_Socket, dst: []u8) -> bool {
	got := 0
	for got < len(dst) {
		n, err := net.recv_tcp(sock, dst[got:])
		if err != nil || n <= 0 { return false }
		got += n
	}
	return true
}

// ipc_send_json writes one framed JSON message (16-byte header + body).
ipc_send_json :: proc(sock: net.TCP_Socket, body: []u8) -> bool {
	if u64(len(body)) > u64(IPC_MAX_BODY) { return false }
	hdr := Ipc_Header{
		magic    = IPC_MAGIC,
		version  = IPC_VERSION,
		body_len = u32(len(body)),
	}
	hdr_bytes := mem.ptr_to_bytes(&hdr)
	if !write_exact(sock, hdr_bytes) { return false }
	if len(body) > 0 && !write_exact(sock, body) { return false }
	return true
}

// ipc_recv_json reads one framed JSON message into `allocator`.
ipc_recv_json :: proc(sock: net.TCP_Socket, allocator := context.allocator) -> ([]u8, bool) {
	hdr: Ipc_Header
	if !read_exact(sock, mem.ptr_to_bytes(&hdr)) { return nil, false }
	if hdr.magic != IPC_MAGIC || hdr.version != IPC_VERSION || hdr.body_len > IPC_MAX_BODY {
		return nil, false
	}
	if hdr.body_len == 0 { return nil, true }
	buf, err := make([]u8, int(hdr.body_len), allocator)
	if err != .None { return nil, false }
	if !read_exact(sock, buf) {
		delete(buf, allocator)
		return nil, false
	}
	return buf, true
}

// ipc_generate_token returns a 32-character random hex authentication token.
ipc_generate_token :: proc(allocator := context.allocator) -> string {
	raw: [16]u8
	crypto.rand_bytes(raw[:])
	encoded := hex.encode(raw[:], allocator)
	return string(encoded)
}

// ipc_discovery_dir returns $XDG_RUNTIME_DIR when set, else "/tmp".
ipc_discovery_dir :: proc(allocator := context.allocator) -> string {
	if dir, ok := os.lookup_env("XDG_RUNTIME_DIR", allocator); ok && len(dir) > 0 {
		return dir
	}
	return strings.clone("/tmp", allocator)
}

// ipc_discovery_path returns `<dir>/chiib-hot-<pid>.json`.
ipc_discovery_path :: proc(pid: int, allocator := context.allocator) -> string {
	dir := ipc_discovery_dir(allocator)
	defer delete(dir, allocator)
	return fmt.aprintf("%s/chiib-hot-%d.json", dir, pid, allocator = allocator)
}

// ipc_pid_alive reports whether process `pid` currently exists.
ipc_pid_alive :: proc(pid: int) -> bool {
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

// ipc_write_discovery atomically writes `disc` to `path` with mode 0600.
ipc_write_discovery :: proc(path: string, disc: Ipc_Discovery) -> bool {
	data, merr := json.marshal(disc, {}, context.temp_allocator)
	if merr != nil { return false }
	werr := os.write_entire_file(path, data)
	if werr != nil { return false }
	when ODIN_OS == .Linux || ODIN_OS == .Darwin {
		cpath := strings.clone_to_cstring(path, context.temp_allocator)
		_ = posix.chmod(cpath, {.IRUSR, .IWUSR})
	}
	return true
}

// ipc_read_discovery parses a discovery file from `path`.
ipc_read_discovery :: proc(path: string, allocator := context.allocator) -> (Ipc_Discovery, bool) {
	data, rerr := os.read_entire_file(path, context.temp_allocator)
	if rerr != nil { return {}, false }
	disc: Ipc_Discovery
	if uerr := json.unmarshal(data, &disc, allocator = allocator); uerr != nil {
		return {}, false
	}
	return disc, true
}

// ipc_destroy_discovery frees strings owned by `disc`.
ipc_destroy_discovery :: proc(disc: ^Ipc_Discovery, allocator := context.allocator) {
	delete(disc.token, allocator)
	delete(disc.app, allocator)
	disc^ = {}
}

// ipc_remove_discovery deletes `path` (best-effort).
ipc_remove_discovery :: proc(path: string) {
	if len(path) == 0 { return }
	_ = os.remove(path)
}

// ipc_find_live_discoveries scans the discovery directory for all live
// chiib-hot instances. Caller frees each entry with ipc_destroy_discovery
// and deletes the returned dynamic array.
ipc_find_live_discoveries :: proc(allocator := context.allocator) -> [dynamic]Ipc_Discovery {
	out := make([dynamic]Ipc_Discovery, 0, 4, allocator)
	dir := ipc_discovery_dir(context.temp_allocator)
	f, oerr := os.open(dir)
	if oerr != nil { return out }
	defer os.close(f)
	entries, rerr := os.read_dir(f, -1, context.temp_allocator)
	if rerr != nil { return out }
	for e in entries {
		if !strings.has_prefix(e.name, "chiib-hot-") || !strings.has_suffix(e.name, ".json") {
			continue
		}
		full := fmt.aprintf("%s/%s", dir, e.name, allocator = context.temp_allocator)
		disc, ok := ipc_read_discovery(full, allocator)
		if !ok { continue }
		if !ipc_pid_alive(disc.pid) {
			ipc_destroy_discovery(&disc, allocator)
			continue
		}
		append(&out, disc)
	}
	return out
}
