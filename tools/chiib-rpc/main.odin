package main

// chiib-rpc — query and control live chiib-hot hosts and remote inspector
// targets. Every successful response is JSON on stdout; errors are JSON on
// stdout with --json and plain text on stderr otherwise.

import "core:encoding/base64"
import "core:encoding/json"
import "core:fmt"
import "core:image"
import png "core:image/png"
import "core:os"
import "core:strconv"
import "core:strings"
import dev "chiib:dev"
import hot "chiib:hot"
import remote "chiib:inspect/remote"

Ipc_Ok_Check :: struct {
	ok: bool `json:"ok"`,
}

Opts :: struct {
	as_json:   bool,
	session:   string,
	pid:       int,
	disc_file: string,
	host:      string,
	port:      int,
	token:     string,
	so_path:   string,
	mode:      string,
	limit:     int,
	tag:       string,
	cmd:       string,
	slot:      int,
	max_side:  int,
	max_bytes: int,
	window_ms: i64,
	out_path:  string,
	pos:       [dynamic]string,
}

usage :: proc() {
	fmt.eprintln(`chiib-rpc — query and control live chiib sessions

Usage:
  chiib-rpc [global flags] <command> [args...]

Hot-reload host (chiib-hot):
  hot reload [--so <path>]          Rebuild/swap DLL in live chiib-hot
  hot rollback | reset-state | wake Control live chiib-hot host
  hot info | stats | quit           Inspect or stop live chiib-hot host
  hot inspect <toggle|on|off|freeze|unfreeze|pick|capture>

Remote inspector (desktop & Android):
  snapshot [--limit N]              Fetch full inspector snapshot (tree/profile/state/logs/capture)
  hello | tree | state | profile    Query live remote target
  logs [--limit N] [--tag T]        Fetch structured logs
  logs clear                        Clear the target's log ring
  freeze | unfreeze                 Freeze/resume target frame updates
  pick <x> <y>                      Hit-test the last completed frame at coordinates
  pick begin | cancel | state       Arm/cancel/query direct in-app picking
  capture start|stop|clear|info|config [--max-bytes N] [--window-ms N]
  capture frame <slot> [--out f.png] [--max-side N]
                                    Render a captured frame (saves sRGB PNG)
  ext list                          List advertised extensions
  ext call <name> <cmd> [arg]       Invoke a remote extension command
  input move|press|release <x> <y> | key <code> | text <s>
  version                           Print chiib-rpc version (--version / -v)

Global flags:
  --json                            JSON error envelope on stdout
  --session <id|pid|app>            Select live session
  --pid <pid> | --file <path>       Target specific chiib-hot discovery
  --host <h> --port <p> --token <t> Connect directly to a remote inspector`)
}

print_json :: proc(v: any) {
	b, err := json.marshal(v, {pretty = true, use_enum_names = true}, context.temp_allocator)
	if err != nil {
		fmt.println(`{"ok":false,"error":"json marshal failed"}`)
		return
	}
	fmt.println(string(b))
}

fail :: proc(o: ^Opts, message: string) -> int {
	if o.as_json {
		Out :: struct {
			ok:    bool   `json:"ok"`,
			error: string `json:"error"`,
		}
		print_json(Out{ok = false, error = message})
	} else {
		fmt.eprintf("chiib-rpc: %s\n", message)
	}
	return 1
}

resolve_hot_session :: proc(o: ^Opts) -> (dev.Session, bool) {
	if len(o.disc_file) > 0 {
		if d, ok := hot.ipc_read_discovery(o.disc_file, context.temp_allocator); ok {
			return dev.Session{
				id = "file", kind = .Hot_Host, pid = d.pid, app = d.app,
				host = "127.0.0.1", port = d.port, token = d.token,
			}, true
		}
		return {}, false
	}
	if o.pid > 0 {
		p := hot.ipc_discovery_path(o.pid, context.temp_allocator)
		if d, ok := hot.ipc_read_discovery(p, context.temp_allocator); ok {
			return dev.Session{
				id = fmt.tprintf("hot:%d", d.pid), kind = .Hot_Host, pid = d.pid, app = d.app,
				host = "127.0.0.1", port = d.port, token = d.token,
			}, true
		}
		return {}, false
	}
	sessions := dev.discover_sessions(context.temp_allocator)
	if s, ok := dev.resolve_session(sessions[:], o.session, .Hot_Host); ok {
		return s, true
	}
	return {}, false
}

resolve_remote_session :: proc(o: ^Opts) -> (dev.Session, bool) {
	if o.port > 0 {
		return dev.Session{
			id    = fmt.tprintf("direct:%d", o.port),
			kind  = .Remote_Inspect,
			host  = len(o.host) > 0 ? o.host : "127.0.0.1",
			port  = o.port,
			token = o.token,
		}, true
	}
	sessions := dev.discover_sessions(context.temp_allocator)
	if s, ok := dev.resolve_session(sessions[:], o.session, .Remote_Inspect); ok {
		return s, true
	}
	return {}, false
}

is_hot_inspect_mode :: proc(s: string) -> bool {
	switch s {
	case "toggle", "on", "off", "freeze", "unfreeze", "pick", "capture":
		return true
	}
	return false
}

cmd_hot :: proc(o: ^Opts, hot_cmd: string, mode := "") -> int {
	if len(hot_cmd) == 0 {
		return fail(o, "missing hot command (reload|rollback|reset-state|wake|info|stats|quit|inspect)")
	}
	if hot_cmd == "inspect" && len(mode) == 0 {
		return fail(o, "hot inspect requires a mode (toggle|on|off|freeze|unfreeze|pick|capture)")
	}
	if hot_cmd == "inspect" && !is_hot_inspect_mode(mode) {
		return fail(o, fmt.tprintf("unknown hot inspect mode '%s'", mode))
	}
	sess, ok := resolve_hot_session(o)
	if !ok {
		return fail(o, "no live chiib-hot instance found (or ambiguous; pass --pid or --session)")
	}
	rep, rok := dev.hot_ipc_call(sess, hot_cmd, o.so_path, mode, context.temp_allocator)
	if !rok { return fail(o, "chiib-hot IPC call failed") }
	fmt.println(strings.trim_space(string(rep)))
	chk: Ipc_Ok_Check
	if uerr := json.unmarshal(rep, &chk); uerr == nil && chk.ok { return 0 }
	return 1
}

cmd_remote_rpc :: proc(o: ^Opts, req: remote.Rpc_Request) -> int {
	sess, ok := resolve_remote_session(o)
	if !ok {
		return fail(o, "no live remote inspector session found (pass --session or --port/--token)")
	}
	raw, rok := dev.remote_rpc_call(sess, req, context.temp_allocator)
	if !rok { return fail(o, "remote inspector RPC failed") }
	fmt.println(strings.trim_space(string(raw)))
	chk: Ipc_Ok_Check
	if uerr := json.unmarshal(raw, &chk); uerr == nil && chk.ok { return 0 }
	return 1
}

cmd_version :: proc(o: ^Opts) -> int {
	if o.as_json {
		Ver :: struct {
			name:    string `json:"name"`,
			version: string `json:"version"`,
		}
		print_json(Ver{name = "chiib-rpc", version = dev.CHIIB_VERSION})
		return 0
	}
	fmt.printf("chiib-rpc %s\n", dev.CHIIB_VERSION)
	return 0
}

cmd_capture :: proc(o: ^Opts) -> int {
	sub := len(o.pos) > 0 ? o.pos[0] : "info"
	args := o.pos[1:]
	switch sub {
	case "start":
		return cmd_remote_rpc(o, {method = "capture.start"})
	case "stop":
		return cmd_remote_rpc(o, {method = "capture.stop"})
	case "clear":
		return cmd_remote_rpc(o, {method = "capture.clear"})
	case "info":
		return cmd_remote_rpc(o, {method = "capture.info"})
	case "config":
		return cmd_remote_rpc(o, {method = "capture.config", max_bytes = o.max_bytes, window_ms = o.window_ms})
	case "frame":
		slot := o.slot
		if len(args) > 0 {
			if n, ok := strconv.parse_int(args[0]); ok { slot = n }
		}
		sess, ok := resolve_remote_session(o)
		if !ok { return fail(o, "no live remote inspector session found (pass --session or --port/--token)") }
		raw, rok := dev.remote_rpc_call(sess, {
			method   = "capture.frame",
			slot     = i32(slot),
			max_side = o.max_side > 0 ? i32(o.max_side) : i32(640),
		}, context.temp_allocator)
		if !rok { return fail(o, "remote inspector RPC failed") }
		resp: remote.Rpc_Response
		if uerr := json.unmarshal(raw, &resp, allocator = context.temp_allocator); uerr != nil {
			return fail(o, "capture frame: invalid response")
		}
		if !resp.ok {
			return fail(o, fmt.tprintf("capture frame: %s", len(resp.error) > 0 ? resp.error : "failed"))
		}
		if len(o.out_path) == 0 {
			fmt.println(fmt.tprintf("frame_seq=%d width=%d height=%d (use --out <file.png> to save)", resp.capture_frame_seq, resp.capture_w, resp.capture_h))
			return 0
		}
		pixels, derr := base64.decode(resp.capture_rgba, allocator = context.allocator)
		if (derr != nil && pixels == nil) || len(pixels) != int(resp.capture_w) * int(resp.capture_h) * 4 {
			return fail(o, "capture frame: bad RGBA payload")
		}
		defer delete(pixels, context.allocator)
		img := image.Image{
			width    = int(resp.capture_w),
			height   = int(resp.capture_h),
			channels = 4,
			depth    = 8,
		}
		img.pixels = make([dynamic]byte, len(pixels), context.allocator)
		copy(img.pixels[:], pixels)
		defer delete(img.pixels)
		if werr := png.save_to_file(o.out_path, &img); werr != nil {
			return fail(o, fmt.tprintf("capture frame: save failed: %v", werr))
		}
		if o.as_json {
			Out :: struct {
				ok:        bool   `json:"ok"`,
				path:      string `json:"path"`,
				width:     i32    `json:"width"`,
				height:    i32    `json:"height"`,
				frame_seq: u64    `json:"frame_seq"`,
			}
			print_json(Out{ok = true, path = o.out_path, width = resp.capture_w, height = resp.capture_h, frame_seq = resp.capture_frame_seq})
		} else {
			fmt.printf("saved %s (%dx%d, frame %d)\n", o.out_path, resp.capture_w, resp.capture_h, resp.capture_frame_seq)
		}
		return 0
	}
	return fail(o, "capture: usage: start|stop|clear|info|config|frame")
}

cmd_pick :: proc(o: ^Opts) -> int {
	if len(o.pos) > 0 {
		switch o.pos[0] {
		case "begin":
			return cmd_remote_rpc(o, {method = "control.pick_begin"})
		case "cancel":
			return cmd_remote_rpc(o, {method = "control.pick_cancel"})
		case "state":
			return cmd_remote_rpc(o, {method = "control.pick_state"})
		}
	}
	x, y: f32 = 0, 0
	if len(o.pos) >= 2 {
		if v, ok := strconv.parse_f32(o.pos[0]); ok { x = v }
		if v, ok := strconv.parse_f32(o.pos[1]); ok { y = v }
	}
	return cmd_remote_rpc(o, {method = "control.pick_at", x = x, y = y})
}

cmd_ext :: proc(o: ^Opts) -> int {
	if len(o.pos) == 0 {
		return cmd_remote_rpc(o, {method = "ext.list"})
	}
	switch o.pos[0] {
	case "list":
		return cmd_remote_rpc(o, {method = "ext.list"})
	case "call":
		if len(o.pos) < 3 { return fail(o, "ext call: usage: chiib-rpc ext call <name> <cmd> [arg]") }
		arg := len(o.pos) > 3 ? o.pos[3] : ""
		return cmd_remote_rpc(o, {method = "ext.call", ext_name = o.pos[1], ext_cmd = o.pos[2], ext_arg = arg})
	}
	return fail(o, "ext: usage: list | call <name> <cmd> [arg]")
}

cmd_input :: proc(o: ^Opts) -> int {
	sub := len(o.pos) > 0 ? o.pos[0] : ""
	args := o.pos[1:]
	coord :: proc(args: []string) -> (f32, f32) {
		x, y: f32 = 0, 0
		if len(args) > 0 { if v, ok := strconv.parse_f32(args[0]); ok { x = v } }
		if len(args) > 1 { if v, ok := strconv.parse_f32(args[1]); ok { y = v } }
		return x, y
	}
	switch sub {
	case "move", "press", "release":
		x, y := coord(args)
		return cmd_remote_rpc(o, {method = "input.inject", ev_kind = sub, x = x, y = y, ev_btn = 0})
	case "key":
		if len(args) < 1 { return fail(o, "input key: missing code") }
		n, _ := strconv.parse_int(args[0])
		return cmd_remote_rpc(o, {method = "input.inject", ev_kind = "key", ev_key = n})
	case "text":
		if len(args) < 1 { return fail(o, "input text: missing text") }
		return cmd_remote_rpc(o, {method = "input.inject", ev_kind = "text", ev_text = args[0]})
	}
	return fail(o, "input: usage: move|press|release <x> <y> | key <code> | text <text>")
}

run :: proc() -> int {
	args := os.args[1:]
	if len(args) == 0 {
		usage()
		return 2
	}
	o: Opts
	o.pos = make([dynamic]string, 0, 4, context.temp_allocator)
	for i := 0; i < len(args); {
		a := args[i]
		switch {
		case a == "-h" || a == "--help":
			usage()
			return 0
		case a == "-v" || a == "--version":
			o.cmd = "version"; i += 1
		case a == "--json":
			o.as_json = true; i += 1
		case a == "--session" && i + 1 < len(args):
			o.session = args[i + 1]; i += 2
		case a == "--pid" && i + 1 < len(args):
			if p, ok := strconv.parse_int(args[i + 1]); ok { o.pid = p }
			i += 2
		case a == "--file" && i + 1 < len(args):
			o.disc_file = args[i + 1]; i += 2
		case a == "--host" && i + 1 < len(args):
			o.host = args[i + 1]; i += 2
		case a == "--port" && i + 1 < len(args):
			if p, ok := strconv.parse_int(args[i + 1]); ok { o.port = p }
			i += 2
		case a == "--token" && i + 1 < len(args):
			o.token = args[i + 1]; i += 2
		case a == "--so" && i + 1 < len(args):
			o.so_path = args[i + 1]; i += 2
		case a == "--mode" && i + 1 < len(args):
			o.mode = args[i + 1]; i += 2
		case a == "--limit" && i + 1 < len(args):
			if n, ok := strconv.parse_int(args[i + 1]); ok { o.limit = n }
			i += 2
		case a == "--tag" && i + 1 < len(args):
			o.tag = args[i + 1]; i += 2
		case a == "--slot" && i + 1 < len(args):
			if n, ok := strconv.parse_int(args[i + 1]); ok { o.slot = n }
			i += 2
		case a == "--max-side" && i + 1 < len(args):
			if n, ok := strconv.parse_int(args[i + 1]); ok { o.max_side = n }
			i += 2
		case a == "--max-bytes" && i + 1 < len(args):
			if n, ok := strconv.parse_int(args[i + 1]); ok { o.max_bytes = n }
			i += 2
		case a == "--window-ms" && i + 1 < len(args):
			if n, ok := strconv.parse_int(args[i + 1]); ok { o.window_ms = i64(n) }
			i += 2
		case a == "--out" && i + 1 < len(args):
			o.out_path = args[i + 1]; i += 2
		case len(o.cmd) == 0:
			o.cmd = a; i += 1
		case strings.has_prefix(a, "-"):
			return fail(&o, fmt.tprintf("unknown option '%s'", a))
		case:
			append(&o.pos, a); i += 1
		}
	}

	switch o.cmd {
	case "version": return cmd_version(&o)
	case "hot":
		hot_cmd := len(o.pos) > 0 ? o.pos[0] : ""
		mode := o.mode
		if hot_cmd == "inspect" && len(mode) == 0 && len(o.pos) > 1 { mode = o.pos[1] }
		return cmd_hot(&o, hot_cmd, mode)
	case "snapshot": return cmd_remote_rpc(&o, {method = "snapshot.get", limit = o.limit > 0 ? o.limit : 250})
	case "hello":    return cmd_remote_rpc(&o, {method = "hello"})
	case "tree":     return cmd_remote_rpc(&o, {method = "tree.get"})
	case "state":    return cmd_remote_rpc(&o, {method = "state.get"})
	case "logs":
		if len(o.pos) > 0 && o.pos[0] == "clear" { return cmd_remote_rpc(&o, {method = "logs.clear"}) }
		return cmd_remote_rpc(&o, {method = "logs.query", limit = o.limit > 0 ? o.limit : 200, tag = o.tag})
	case "profile":  return cmd_remote_rpc(&o, {method = "profile.get"})
	case "freeze":   return cmd_remote_rpc(&o, {method = "control.freeze"})
	case "unfreeze": return cmd_remote_rpc(&o, {method = "control.unfreeze"})
	case "pick":     return cmd_pick(&o)
	case "capture":  return cmd_capture(&o)
	case "ext":      return cmd_ext(&o)
	case "input":    return cmd_input(&o)
	case:
		return fail(&o, fmt.tprintf("unknown command '%s'", o.cmd))
	}
}

main :: proc() {
	os.exit(run())
}
