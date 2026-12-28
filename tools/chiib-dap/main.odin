package main

// chiib-dap — standard Debug Adapter Protocol (DAP) bridge for Luau remote
// debugging over `chiib:inspect/remote` (desktop loopback or Android
// `adb forward`). Speaks Content-Length framed JSON on stdin/stdout so editors
// get native breakpoints, stepping, call stack, and local variable inspection.
//
// Usage:
//   chiib-dap [--target desktop|<adb_serial>] [--host h] [--port p] [--token t]

import "core:encoding/json"
import "core:fmt"
import "core:os"
import "core:path/filepath"
import "core:strconv"
import "core:strings"
import "core:sync"
import "core:thread"
import "core:time"
import dev "chiib:dev"
import remote "chiib:inspect/remote"

@(private = "file")
Dap_State :: struct {
	mu:           sync.Mutex,
	out_mu:       sync.Mutex,
	seq:          int,
	client:       remote.Client,
	running:      bool,
	was_paused:   bool,
	workspace:    string,
	source_paths: map[string]string, // basename -> full workspace path
}

@(private = "file")
dap_write_raw :: proc(st: ^Dap_State, json_body: string) {
	sync.mutex_lock(&st.out_mu)
	defer sync.mutex_unlock(&st.out_mu)
	hdr := fmt.tprintf("Content-Length: %d\r\n\r\n", len(json_body))
	_, _ = os.write(os.stdout, transmute([]u8)hdr)
	_, _ = os.write(os.stdout, transmute([]u8)json_body)
}

@(private = "file")
dap_next_seq :: proc(st: ^Dap_State) -> int {
	sync.mutex_lock(&st.out_mu)
	st.seq += 1
	s := st.seq
	sync.mutex_unlock(&st.out_mu)
	return s
}

@(private = "file")
dap_send_response :: proc(st: ^Dap_State, req_seq: int, command: string, ok := true, body_json := "", err_msg := "") {
	seq := dap_next_seq(st)
	if !ok {
		msg := fmt.tprintf(`{"seq":%d,"type":"response","request_seq":%d,"success":false,"command":%q,"message":%q}`,
			seq, req_seq, command, err_msg)
		dap_write_raw(st, msg)
		return
	}
	if len(body_json) > 0 {
		msg := fmt.tprintf(`{"seq":%d,"type":"response","request_seq":%d,"success":true,"command":%q,"body":%s}`,
			seq, req_seq, command, body_json)
		dap_write_raw(st, msg)
	} else {
		msg := fmt.tprintf(`{"seq":%d,"type":"response","request_seq":%d,"success":true,"command":%q}`,
			seq, req_seq, command)
		dap_write_raw(st, msg)
	}
}

@(private = "file")
dap_send_event :: proc(st: ^Dap_State, event: string, body_json := "") {
	seq := dap_next_seq(st)
	if len(body_json) > 0 {
		msg := fmt.tprintf(`{"seq":%d,"type":"event","event":%q,"body":%s}`, seq, event, body_json)
		dap_write_raw(st, msg)
	} else {
		msg := fmt.tprintf(`{"seq":%d,"type":"event","event":%q}`, seq, event)
		dap_write_raw(st, msg)
	}
}

@(private = "file")
dap_read_message :: proc(allocator := context.temp_allocator) -> ([]u8, bool) {
	// Read headers byte-by-byte until "\r\n\r\n".
	hdr := make([dynamic]u8, 0, 128, allocator)
	b: [1]u8
	for {
		n, err := os.read(os.stdin, b[:])
		if err != nil || n <= 0 { return nil, false }
		append(&hdr, b[0])
		if len(hdr) >= 4 &&
		   hdr[len(hdr)-4] == '\r' && hdr[len(hdr)-3] == '\n' &&
		   hdr[len(hdr)-2] == '\r' && hdr[len(hdr)-1] == '\n' {
			break
		}
		if len(hdr) > 4096 { return nil, false }
	}
	content_len := 0
	for line in strings.split_lines(string(hdr[:]), allocator) {
		lo := strings.to_lower(strings.trim_space(line), allocator)
		if strings.has_prefix(lo, "content-length:") {
			val := strings.trim_space(lo[len("content-length:"):])
			if n, ok := strconv.parse_int(val); ok { content_len = n }
		}
	}
	if content_len <= 0 || content_len > 8 * 1024 * 1024 { return nil, false }

	body := make([]u8, content_len, allocator)
	got := 0
	for got < content_len {
		n, err := os.read(os.stdin, body[got:])
		if err != nil || n <= 0 { return nil, false }
		got += n
	}
	return body, true
}

@(private = "file")
dap_poll_worker :: proc(st: ^Dap_State) {
	for sync.atomic_load(&st.running) {
		time.sleep(50 * time.Millisecond)
		sync.mutex_lock(&st.mu)
		connected := st.client.connected
		if connected {
			r, ok := remote.client_call(&st.client, {method = "debug.status"}, context.temp_allocator)
			if ok && r.ok {
				if r.debug.paused && !st.was_paused {
					st.was_paused = true
					dap_send_event(st, "stopped", `{"reason":"breakpoint","threadId":1,"allThreadsStopped":true}`)
				} else if !r.debug.paused {
					st.was_paused = false
				}
			}
		}
		sync.mutex_unlock(&st.mu)
		free_all(context.temp_allocator)
	}
}

@(private = "file")
dap_connect_session :: proc(st: ^Dap_State, host: string, port: int, token, target: string) -> bool {
	h := len(host) > 0 ? host : "127.0.0.1"
	p := port
	tok := token
	if p <= 0 {
		sessions := dev.discover_sessions(context.temp_allocator)
		found := false
		s: dev.Session
		if len(target) > 0 && target != "desktop" {
			s, found = dev.resolve_android_session(sessions[:], target)
		} else {
			s, found = dev.resolve_session(sessions[:], "", .Remote_Inspect)
		}
		if found {
			h = s.host
			p = s.port
			tok = s.token
		} else {
			if len(target) > 0 && target != "desktop" {
				if ann, aok := dev.adb_discover_inspect_announcement(target, "", 0, context.temp_allocator); aok {
					defer dev.destroy_inspect_announcement(&ann, context.temp_allocator)
					if local, fok := dev.adb_forward_auto(target, ann.port, 9229); fok {
						_ = dev.write_forward_record({
							serial      = target,
							host_port   = local,
							device_port = ann.port,
							token       = ann.token,
							app         = ann.app,
						})
						p = local
						tok = ann.token
					}
				}
				if p <= 0 {
					_ = dev.adb_forward(target, 9229, 9229)
					p = 9229
				}
			} else {
				p = 9229
			}
			if len(tok) == 0 { tok = remote.DEV_TOKEN }
		}
	}
	sync.mutex_lock(&st.mu)
	defer sync.mutex_unlock(&st.mu)
	remote.client_close(&st.client)
	return remote.client_connect(&st.client, h, p, tok)
}

cmd_dap :: proc(o: ^Opts) -> int {
	st := Dap_State{
		running      = true,
		source_paths = make(map[string]string, 8),
	}
	defer {
		sync.atomic_store(&st.running, false)
		remote.client_close(&st.client)
		for k, v in st.source_paths { delete(k); delete(v) }
		delete(st.source_paths)
		delete(st.workspace)
	}

	poller := thread.create_and_start_with_poly_data(&st, dap_poll_worker)
	defer {
		sync.atomic_store(&st.running, false)
		thread.destroy(poller)
	}

	Dap_Req :: struct {
		seq:       int             `json:"seq"`,
		command:   string          `json:"command"`,
		arguments: json.Value      `json:"arguments"`,
	}

	for {
		raw, ok := dap_read_message(context.temp_allocator)
		if !ok { break }
		defer free_all(context.temp_allocator)

		req: Dap_Req
		if uerr := json.unmarshal(raw, &req, allocator = context.temp_allocator); uerr != nil {
			continue
		}

		switch req.command {
		case "initialize":
			dap_send_response(&st, req.seq, req.command, true, `{"supportsConfigurationDoneRequest":true}`)
			dap_send_event(&st, "initialized")

		case "attach", "launch":
			host := o.host
			port := o.port
			tok := o.token
			tgt := o.target
			if obj, is_obj := req.arguments.(json.Object); is_obj {
				if v, has := obj["host"].(json.String); has && len(v) > 0 { host = v }
				if v, has := obj["port"].(json.Float); has && v > 0 { port = int(v) }
				if v, has := obj["port"].(json.Integer); has && v > 0 { port = int(v) }
				if v, has := obj["token"].(json.String); has && len(v) > 0 { tok = v }
				if v, has := obj["target"].(json.String); has && len(v) > 0 { tgt = v }
				if v, has := obj["workspace"].(json.String); has && len(v) > 0 {
					delete(st.workspace)
					st.workspace = strings.clone(v)
				}
			}
			if dap_connect_session(&st, host, port, tok, tgt) {
				dap_send_response(&st, req.seq, req.command)
			} else {
				dap_send_response(&st, req.seq, req.command, false, "", "Could not connect to a running chiib Luau session. Run the app first.")
			}

		case "setBreakpoints":
			src_path := ""
			lines := make([dynamic]i32, 0, 8, context.temp_allocator)
			if obj, is_obj := req.arguments.(json.Object); is_obj {
				if sobj, has := obj["source"].(json.Object); has {
					if p, ok_p := sobj["path"].(json.String); ok_p { src_path = p }
				}
				if bps, has := obj["breakpoints"].(json.Array); has {
					for bp in bps {
						if bobj, bok := bp.(json.Object); bok {
							if lf, ok_l := bobj["line"].(json.Float); ok_l { append(&lines, i32(lf)) }
							if li, ok_l := bobj["line"].(json.Integer); ok_l { append(&lines, i32(li)) }
						}
					}
				}
			}
			base := filepath.base(src_path)
			if len(base) > 0 && len(src_path) > 0 {
				if old, exists := st.source_paths[base]; exists { delete(old) }
				st.source_paths[strings.clone(base)] = strings.clone(src_path)
			}
			sync.mutex_lock(&st.mu)
			if st.client.connected && len(base) > 0 {
				_, _ = remote.client_call(&st.client, {
					method      = "debug.set_breakpoints",
					script_name = base,
					bp_lines    = lines[:],
				}, context.temp_allocator)
			}
			sync.mutex_unlock(&st.mu)

			b := strings.builder_make(context.temp_allocator)
			strings.write_string(&b, `{"breakpoints":[`)
			for ln, i in lines {
				if i > 0 { strings.write_byte(&b, ',') }
				fmt.sbprintf(&b, `{"verified":true,"line":%d}`, ln)
			}
			strings.write_string(&b, `]}`)
			dap_send_response(&st, req.seq, req.command, true, strings.to_string(b))

		case "configurationDone":
			dap_send_response(&st, req.seq, req.command)

		case "threads":
			dap_send_response(&st, req.seq, req.command, true, `{"threads":[{"id":1,"name":"Luau UI Thread"}]}`)

		case "stackTrace":
			Frame_Dto :: struct {
				id:     int    `json:"id"`,
				name:   string `json:"name"`,
				source: string `json:"source"`,
				line:   int    `json:"line"`,
			}
			frames_json := "[]"
			sync.mutex_lock(&st.mu)
			if st.client.connected {
				if r, rok := remote.client_call(&st.client, {method = "debug.stack"}, context.temp_allocator); rok && r.ok && len(r.debug_json) > 0 {
					frames_json = r.debug_json
				}
			}
			sync.mutex_unlock(&st.mu)

			parsed: []Frame_Dto
			_ = json.unmarshal(transmute([]u8)frames_json, &parsed, allocator = context.temp_allocator)
			b := strings.builder_make(context.temp_allocator)
			strings.write_string(&b, `{"stackFrames":[`)
			for f, i in parsed {
				if i > 0 { strings.write_byte(&b, ',') }
				full_p := f.source
				if mapped, ok_m := st.source_paths[filepath.base(f.source)]; ok_m {
					full_p = mapped
				} else if len(st.workspace) > 0 && !filepath.is_abs(f.source) {
					cand := fmt.tprintf("%s/scripts/%s", st.workspace, f.source)
					if os.exists(cand) { full_p = cand }
				}
				fmt.sbprintf(&b, `{"id":%d,"name":%q,"source":{"name":%q,"path":%q},"line":%d,"column":1}`,
					f.id, f.name, filepath.base(f.source), full_p, f.line)
			}
			fmt.sbprintf(&b, `],"totalFrames":%d}`, len(parsed))
			dap_send_response(&st, req.seq, req.command, true, strings.to_string(b))

		case "scopes":
			fid := 0
			if obj, is_obj := req.arguments.(json.Object); is_obj {
				if v, has := obj["frameId"].(json.Float); has { fid = int(v) }
				if v, has := obj["frameId"].(json.Integer); has { fid = int(v) }
			}
			body := fmt.tprintf(`{"scopes":[{"name":"Locals","variablesReference":%d,"expensive":false}]}`, fid + 1)
			dap_send_response(&st, req.seq, req.command, true, body)

		case "variables":
			vref := 1
			if obj, is_obj := req.arguments.(json.Object); is_obj {
				if v, has := obj["variablesReference"].(json.Float); has { vref = int(v) }
				if v, has := obj["variablesReference"].(json.Integer); has { vref = int(v) }
			}
			Var_Dto :: struct {
				name:  string `json:"name"`,
				type:  string `json:"type"`,
				value: string `json:"value"`,
			}
			vars_json := "[]"
			sync.mutex_lock(&st.mu)
			if st.client.connected {
				if r, rok := remote.client_call(&st.client, {method = "debug.locals", frame_id = i32(max(vref - 1, 0))}, context.temp_allocator); rok && r.ok && len(r.debug_json) > 0 {
					vars_json = r.debug_json
				}
			}
			sync.mutex_unlock(&st.mu)

			parsed: []Var_Dto
			_ = json.unmarshal(transmute([]u8)vars_json, &parsed, allocator = context.temp_allocator)
			b := strings.builder_make(context.temp_allocator)
			strings.write_string(&b, `{"variables":[`)
			for v, i in parsed {
				if i > 0 { strings.write_byte(&b, ',') }
				fmt.sbprintf(&b, `{"name":%q,"value":%q,"type":%q,"variablesReference":0}`, v.name, v.value, v.type)
			}
			strings.write_string(&b, `]}`)
			dap_send_response(&st, req.seq, req.command, true, strings.to_string(b))

		case "continue", "next", "stepIn", "stepOut":
			method := "debug.continue"
			switch req.command {
			case "next":    method = "debug.step_over"
			case "stepIn":  method = "debug.step_in"
			case "stepOut": method = "debug.step_out"
			}
			sync.mutex_lock(&st.mu)
			if st.client.connected {
				_, _ = remote.client_call(&st.client, {method = method}, context.temp_allocator)
				st.was_paused = false
			}
			sync.mutex_unlock(&st.mu)
			if req.command == "continue" {
				dap_send_response(&st, req.seq, req.command, true, `{"allThreadsContinued":true}`)
			} else {
				dap_send_response(&st, req.seq, req.command)
			}

		case "disconnect", "terminate":
			sync.mutex_lock(&st.mu)
			if st.client.connected {
				for base in st.source_paths {
					_, _ = remote.client_call(&st.client, {method = "debug.set_breakpoints", script_name = base}, context.temp_allocator)
				}
				_, _ = remote.client_call(&st.client, {method = "debug.continue"}, context.temp_allocator)
			}
			sync.mutex_unlock(&st.mu)
			dap_send_response(&st, req.seq, req.command)
			return 0

		case:
			dap_send_response(&st, req.seq, req.command)
		}
	}
	return 0
}

Opts :: struct {
	host:   string,
	port:   int,
	token:  string,
	target: string,
}

main :: proc() {
	o: Opts
	o.target = "desktop"
	args := os.args[1:]
	for i := 0; i < len(args); i += 1 {
		switch {
		case args[i] == "-h" || args[i] == "--help":
			fmt.println("chiib-dap [--target desktop|<adb_serial>] [--host h] [--port p] [--token t]")
			return
		case args[i] == "-v" || args[i] == "--version":
			fmt.printf("chiib-dap %s\n", dev.CHIIB_VERSION)
			return
		case args[i] == "--host" && i + 1 < len(args):
			i += 1; o.host = args[i]
		case args[i] == "--port" && i + 1 < len(args):
			i += 1
			if v, ok := strconv.parse_int(args[i]); ok { o.port = v }
		case args[i] == "--token" && i + 1 < len(args):
			i += 1; o.token = args[i]
		case args[i] == "--target" && i + 1 < len(args):
			i += 1; o.target = args[i]
		}
	}
	os.exit(cmd_dap(&o))
}
