package main

// chiib-rpc — query and control live chiib-hot hosts and remote inspector
// targets. Every successful response is JSON on stdout; errors are JSON on
// stdout with --json and plain text on stderr otherwise.

import "core:encoding/json"
import "core:fmt"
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
  hello | tree | state | profile    Query live remote target
  logs [--limit N] [--tag T]        Fetch structured logs
  freeze | unfreeze | pick <x> <y>  Control remote target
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
	case "hello":    return cmd_remote_rpc(&o, {method = "hello"})
	case "tree":     return cmd_remote_rpc(&o, {method = "tree.get"})
	case "state":    return cmd_remote_rpc(&o, {method = "state.get"})
	case "logs":     return cmd_remote_rpc(&o, {method = "logs.query", limit = o.limit > 0 ? o.limit : 200, tag = o.tag})
	case "profile":  return cmd_remote_rpc(&o, {method = "profile.get"})
	case "freeze":   return cmd_remote_rpc(&o, {method = "control.freeze"})
	case "unfreeze": return cmd_remote_rpc(&o, {method = "control.unfreeze"})
	case "pick":
		x, y: f32 = 0, 0
		if len(o.pos) >= 2 {
			if v, ok := strconv.parse_f32(o.pos[0]); ok { x = v }
			if v, ok := strconv.parse_f32(o.pos[1]); ok { y = v }
		}
		return cmd_remote_rpc(&o, {method = "control.pick_at", x = x, y = y})
	case:
		return fail(&o, fmt.tprintf("unknown command '%s'", o.cmd))
	}
}

main :: proc() {
	os.exit(run())
}
