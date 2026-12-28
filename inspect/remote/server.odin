package inspect_remote

import "core:crypto"
import "core:encoding/hex"
import "core:encoding/json"
import "core:fmt"
import "core:log"
import "core:mem"
import "core:net"
import "core:os"
import "core:strings"
import "core:sync"
import "core:thread"
import "core:time"
import inspect "chiib:inspect"
import ui "chiib:ui"

// Ext_Handler handles a remote `ext.call` command registered by an extension.
Ext_Handler :: proc(cmd, arg: string, user: rawptr, allocator: mem.Allocator) -> (string, bool)

// Script_Reload_Handler handles a remote `script.reload` push (e.g. live Luau
// hot reload from `chiib-ctl push`).
Script_Reload_Handler :: proc(name, source: string, user: rawptr, allocator: mem.Allocator) -> (ok: bool, err: string)

// Wake_Proc wakes the target UI thread when an RPC request arrives so a
// parked (0 Hz) app renders a frame and drains queued requests via
// `server_poll`. Must be safe to call from a non-UI thread.
Wake_Proc :: proc(user: rawptr)

// Debug_Hooks connects a scripting VM debugger (such as `chiib:luau`) to
// `debug.*` remote RPC calls without coupling `inspect/remote` to any VM.
Debug_Hooks :: struct {
	user:            rawptr,
	set_breakpoints: proc(source: string, lines: []i32, user: rawptr),
	resume:          proc(mode: int, user: rawptr),
	is_paused:       proc(user: rawptr, allocator: mem.Allocator) -> (paused: bool, source: string, line: i32),
	get_stack_json:  proc(user: rawptr, allocator: mem.Allocator) -> string,
	get_locals_json: proc(level: i32, user: rawptr, allocator: mem.Allocator) -> string,
}

@(private = "file")
Pending_Rpc :: struct {
	req:       Rpc_Request,
	raw_body:  []u8,
	resp_json: []u8,
	done:      bool,
	cond:      sync.Cond,
	mu:        sync.Mutex,
}

@(private = "file")
Ext_Entry :: struct {
	handler: Ext_Handler,
	user:    rawptr,
}

// DEV_TOKEN is used when `Server_Config.dev_mode` is true and no custom token
// is supplied, enabling zero-ceremony discovery over `adb forward tcp:9229`.
DEV_TOKEN :: "chiib-dev"

// Server_Config configures a Remote Inspector target `Server`.
Server_Config :: struct {
	app_name:     string,
	port:         int,    // 0 = ephemeral 127.0.0.1 port
	token:        string, // empty = generate random 32-char hex token (or DEV_TOKEN when dev_mode=true)
	dev_mode:     bool,   // true uses DEV_TOKEN when token is empty (convenient for Android adb forward)
	no_discovery: bool,   // true suppresses writing `<runtime_dir>/chiib-inspect-*.json`
	wake:         Wake_Proc, // optional UI-thread wake callback for parked targets
	wake_user:    rawptr,
}

// Server listens on loopback TCP (`127.0.0.1:<port>`) and queues incoming
// JSON-RPC requests for safe UI-thread dispatch via `server_poll`.
Server :: struct {
	allocator: mem.Allocator,
	app_name:  string,
	token:     string,
	port:      int,
	disc_path: string,
	listener:  net.TCP_Socket,
	running:   bool,
	accept_th: ^thread.Thread,

	mu:                 sync.Mutex,
	inbox:              [dynamic]^Pending_Rpc,
	exts:               map[string]Ext_Entry,
	script_reload:      Script_Reload_Handler,
	script_reload_user: rawptr,
	debugger:           Debug_Hooks,
	wake:               Wake_Proc,
	wake_user:          rawptr,
	frozen:             bool,
}

@(private = "file")
generate_token :: proc(allocator: mem.Allocator) -> string {
	raw: [16]u8
	crypto.rand_bytes(raw[:])
	return string(hex.encode(raw[:], allocator))
}

@(private = "file")
client_worker :: proc(srv: ^Server, sock: net.TCP_Socket) {
	defer net.close(sock)
	al := srv.allocator
	for sync.atomic_load(&srv.running) {
		body, ok := recv_frame(sock, al)
		if !ok { break }

		req: Rpc_Request
		if uerr := json.unmarshal(body, &req, allocator = al); uerr != nil {
			delete(body, al)
			err_resp := Rpc_Response{ok = false, error = "invalid JSON request"}
			if jb, merr := json.marshal(err_resp, allocator = al); merr == nil {
				_ = send_frame(sock, jb)
				delete(jb, al)
			}
			continue
		}

		// Authenticate before touching UI-thread inbox.
		if req.token != srv.token {
			free_rpc_request(&req, al)
			delete(body, al)
			err_resp := Rpc_Response{id = req.id, ok = false, error = "unauthorized"}
			if jb, merr := json.marshal(err_resp, allocator = al); merr == nil {
				_ = send_frame(sock, jb)
				delete(jb, al)
			}
			continue
		}

		job := new(Pending_Rpc, al)
		job.req = req
		job.raw_body = body

		sync.mutex_lock(&srv.mu)
		append(&srv.inbox, job)
		wake := srv.wake
		wake_user := srv.wake_user
		sync.mutex_unlock(&srv.mu)
		if wake != nil { wake(wake_user) }

		// Wait until UI thread fulfills job (or server shuts down).
		sync.mutex_lock(&job.mu)
		for !job.done && sync.atomic_load(&srv.running) {
			sync.cond_wait(&job.cond, &job.mu)
		}
		resp_bytes := job.resp_json
		sync.mutex_unlock(&job.mu)

		if len(resp_bytes) > 0 {
			_ = send_frame(sock, resp_bytes)
			delete(resp_bytes, al)
		}
		free_rpc_request(&job.req, al)
		delete(job.raw_body, al)
		free(job, al)
	}
}

@(private = "file")
free_rpc_request :: proc(r: ^Rpc_Request, al: mem.Allocator) {
	delete(r.token, al)
	delete(r.method, al)
	delete(r.tag, al)
	delete(r.ext_name, al)
	delete(r.ext_cmd, al)
	delete(r.ext_arg, al)
	delete(r.ev_kind, al)
	delete(r.ev_text, al)
	delete(r.script_name, al)
	delete(r.script_source, al)
	delete(r.bp_lines, al)
}

@(private = "file")
Client_Thread_Arg :: struct {
	srv:  ^Server,
	sock: net.TCP_Socket,
}

@(private = "file")
accept_loop :: proc(srv: ^Server) {
	for sync.atomic_load(&srv.running) {
		client_sock, _, err := net.accept_tcp(srv.listener)
		if err != nil {
			if !sync.atomic_load(&srv.running) { break }
			time.sleep(5 * time.Millisecond)
			continue
		}
		_ = net.set_blocking(client_sock, true)
		arg := new(Client_Thread_Arg, srv.allocator)
		arg^ = {srv = srv, sock = client_sock}
		thread.create_and_start_with_poly_data(arg, proc(a: ^Client_Thread_Arg) {
			srv_ref := a.srv
			sock_ref := a.sock
			free(a, srv_ref.allocator)
			client_worker(srv_ref, sock_ref)
		}, self_cleanup = true)
	}
}

// server_start binds `127.0.0.1:<cfg.port>` and begins accepting remote
// inspector connections in a background thread.
server_start :: proc(srv: ^Server, cfg: Server_Config = {}, allocator := context.allocator) -> bool {
	srv^ = {}
	srv.allocator = allocator
	srv.app_name = strings.clone(len(cfg.app_name) > 0 ? cfg.app_name : "chiib", allocator)
	if len(cfg.token) > 0 {
		srv.token = strings.clone(cfg.token, allocator)
	} else if cfg.dev_mode {
		srv.token = strings.clone(DEV_TOKEN, allocator)
	} else {
		srv.token = generate_token(allocator)
	}
	srv.inbox = make([dynamic]^Pending_Rpc, 0, 8, allocator)
	srv.exts = make(map[string]Ext_Entry, 4, allocator)
	srv.wake = cfg.wake
	srv.wake_user = cfg.wake_user

	ep := net.Endpoint{address = net.IP4_Loopback, port = cfg.port}
	sock, err := net.listen_tcp(ep)
	if err != nil {
		delete(srv.app_name, allocator)
		delete(srv.token, allocator)
		delete(srv.inbox)
		delete(srv.exts)
		return false
	}
	bound, berr := net.bound_endpoint(sock)
	if berr != nil {
		net.close(sock)
		return false
	}
	_ = net.set_blocking(sock, false)
	srv.listener = sock
	srv.port = bound.port
	if !cfg.no_discovery {
		plat := "linux"
		when ODIN_OS == .Windows { plat = "windows" }
		when ODIN_OS == .Darwin  { plat = "macos" }
		pid := os.get_pid()
		dp := discovery_path(pid, srv.port, allocator)
		if write_discovery(dp, Remote_Discovery{
			pid      = pid,
			port     = srv.port,
			token    = srv.token,
			app      = srv.app_name,
			platform = plat,
		}) {
			srv.disc_path = dp
		} else {
			delete(dp, allocator)
		}
	}
	sync.atomic_store(&srv.running, true)
	srv.accept_th = thread.create_and_start_with_poly_data(srv, accept_loop)
	return true
}

// server_stop shuts down the listener, wakes any blocked RPC workers, and frees
// all server resources.
server_stop :: proc(srv: ^Server) {
	if srv == nil { return }
	sync.atomic_store(&srv.running, false)
	if len(srv.disc_path) > 0 {
		remove_discovery(srv.disc_path)
		delete(srv.disc_path, srv.allocator)
		srv.disc_path = ""
	}
	if srv.listener != {} {
		net.close(srv.listener)
		srv.listener = {}
	}
	// Wake any pending jobs so client threads exit cleanly.
	sync.mutex_lock(&srv.mu)
	for job in srv.inbox {
		sync.mutex_lock(&job.mu)
		job.done = true
		sync.cond_signal(&job.cond)
		sync.mutex_unlock(&job.mu)
	}
	clear(&srv.inbox)
	sync.mutex_unlock(&srv.mu)

	if srv.accept_th != nil {
		thread.destroy(srv.accept_th)
		srv.accept_th = nil
	}
	for k in srv.exts { delete(k, srv.allocator) }
	delete(srv.exts)
	delete(srv.inbox)
	delete(srv.app_name, srv.allocator)
	delete(srv.token, srv.allocator)
}

// server_register_ext registers a named remote extension handler callable via
// `ext.call`.
server_register_ext :: proc(srv: ^Server, name: string, handler: Ext_Handler, user: rawptr = nil) {
	sync.mutex_lock(&srv.mu)
	defer sync.mutex_unlock(&srv.mu)
	if _, exists := srv.exts[name]; exists {
		srv.exts[name] = {handler = handler, user = user}
		return
	}
	srv.exts[strings.clone(name, srv.allocator)] = {handler = handler, user = user}
}

// server_set_script_reloader registers the callback invoked on `script.reload`
// RPC calls (e.g., `chiib-ctl push <file.luau>`).
server_set_script_reloader :: proc(srv: ^Server, handler: Script_Reload_Handler, user: rawptr = nil) {
	if srv == nil { return }
	sync.mutex_lock(&srv.mu)
	srv.script_reload = handler
	srv.script_reload_user = user
	sync.mutex_unlock(&srv.mu)
}

// server_set_debugger attaches scripting debugger callbacks for `debug.*` RPCs.
server_set_debugger :: proc(srv: ^Server, hooks: Debug_Hooks) {
	if srv == nil { return }
	sync.mutex_lock(&srv.mu)
	srv.debugger = hooks
	sync.mutex_unlock(&srv.mu)
}

@(private = "file")
build_tree_dtos :: proc(ctx: ^ui.Context, al: mem.Allocator) -> []Tree_Node_Dto {
	if ctx == nil { return nil }
	tr := &ctx.trees[ctx.cur]
	n := len(tr.nodes)
	if n == 0 { return nil }
	out := make([]Tree_Node_Dto, n, al)
	depths := make([]i32, n, context.temp_allocator)
	for i in 0 ..< n {
		nd := &tr.nodes[i]
		p := nd.parent
		d: i32 = 0
		if p >= 0 && int(p) < i { d = depths[p] + 1 }
		depths[i] = d
		rect := i < len(tr.rects) ? tr.rects[i] : ui.Rect{}
		z: u8 = i < len(tr.zs) ? tr.zs[i] : 0
		decl := i < len(tr.decl) ? tr.decl[i] : ui.Decl{}
		dto := Tree_Node_Dto{
			idx       = i32(i),
			parent    = p,
			depth     = d,
			key       = nd.key,
			x         = f32(rect.x),
			y         = f32(rect.y),
			w         = f32(rect.w),
			h         = f32(rect.h),
			z         = z,
			clickable = (decl.header & (1 << 12)) != 0,
			focusable = (nd.flags & (1 << u32(ui.Node_Flag.Focusable))) != 0,
		}
		if nd.extra_idx >= 0 && int(nd.extra_idx) < len(tr.extras) {
			ex := &tr.extras[nd.extra_idx]
			if ex.kind == .Text {
				if te, ok := &ex.data.(ui.Text_Extra); ok {
					dto.text = ui.extra_text(tr, te)
				}
			}
		}
		if dbg, ok := ui.debug_node_find(tr, i32(i)); ok {
			dto.file = dbg.loc.file_path
			dto.line = dbg.loc.line
		}
		out[i] = dto
	}
	return out
}

@(private = "file")
pick_node_at :: proc(ctx: ^ui.Context, x, y: f32) -> Pick_Result {
	if ctx == nil { return {idx = -1} }
	tr := &ctx.trees[ctx.cur]
	best_idx: i32 = -1
	best_z: u8 = 0
	for i in 0 ..< len(tr.nodes) {
		if i >= len(tr.rects) { break }
		r := tr.rects[i]
		if x >= f32(r.x) && x <= f32(r.x + r.w) && y >= f32(r.y) && y <= f32(r.y + r.h) {
			z: u8 = i < len(tr.zs) ? tr.zs[i] : 0
			if best_idx < 0 || z >= best_z {
				best_idx = i32(i)
				best_z = z
			}
		}
	}
	if best_idx < 0 { return {idx = -1} }
	return {idx = best_idx, key = tr.nodes[best_idx].key}
}

@(private = "file")
level_name :: proc(lv: log.Level) -> string {
	switch lv {
	case .Debug:   return "debug"
	case .Info:    return "info"
	case .Warning: return "warn"
	case .Error:   return "error"
	case .Fatal:   return "fatal"
	}
	return "info"
}

@(private = "file")
dispatch_request :: proc(
	srv: ^Server,
	req: ^Rpc_Request,
	ctx: ^ui.Context,
	ctrl: ^inspect.Controller,
	logs: ^inspect.Log_Ring,
) -> Rpc_Response {
	resp := Rpc_Response{id = req.id, ok = true}
	al := context.temp_allocator

	switch req.method {
	case "hello":
		plat := "linux"
		when ODIN_OS == .Windows { plat = "windows" }
		when ODIN_OS == .Darwin  { plat = "macos" }
		node_cnt := ctx != nil ? len(ctx.trees[ctx.cur].nodes) : 0
		log_cnt := 0
		ring := logs != nil ? logs : (ctrl != nil ? &ctrl.log_ring : nil)
		if ring != nil {
			sync.mutex_lock(&ring.mu)
			log_cnt = len(ring.lines)
			sync.mutex_unlock(&ring.mu)
		}
		resp.hello = Hello_Info{
			app        = srv.app_name,
			platform   = plat,
			frame_no   = ctx != nil ? ctx.frame_no : 0,
			width      = ctx != nil ? f32(ctx.avail.x) : 0,
			height     = ctx != nil ? f32(ctx.avail.y) : 0,
			scale      = ctx != nil ? ctx.scale : 1,
			frozen     = ctrl != nil ? ctrl.frozen : srv.frozen,
			node_count = node_cnt,
			log_count  = log_cnt,
		}

	case "tree.get":
		resp.tree = build_tree_dtos(ctx, al)

	case "state.get":
		if ctrl != nil {
			snap := &ctrl.live_state
			n := len(snap.nodes)
			if n > 0 {
				arr := make([]State_Node_Dto, n, al)
				depths := make([]i32, n, al)
				for &sn, i in snap.nodes {
					d: i32 = 0
					if sn.parent >= 0 && int(sn.parent) < i { d = depths[sn.parent] + 1 }
					depths[i] = d
					diff_val: u8 = i < len(ctrl.state_diff) ? u8(ctrl.state_diff[i]) : 0
					arr[i] = State_Node_Dto{
						name      = inspect.state_node_key(snap, &sn),
						type_name = fmt.tprintf("%v", sn.kind),
						value     = inspect.state_node_val(snap, &sn),
						depth     = d,
						parent    = sn.parent,
						diff      = diff_val,
					}
				}
				resp.state = arr
			}
		}

	case "logs.query":
		ring := logs != nil ? logs : (ctrl != nil ? &ctrl.log_ring : nil)
		if ring != nil {
			sync.mutex_lock(&ring.mu)
			limit := req.limit > 0 ? req.limit : 200
			total := len(ring.lines)
			start := max(0, total - limit)
			out := make([dynamic]Log_Line_Dto, 0, total - start, al)
			for i in start ..< total {
				ln := ring.lines[i]
				if len(req.tag) > 0 && ln.tag != req.tag { continue }
				append(&out, Log_Line_Dto{
					level  = level_name(ln.level),
					tag    = strings.clone(ln.tag, al),
					text   = strings.clone(ln.text, al),
					detail = strings.clone(ln.detail, al),
				})
			}
			sync.mutex_unlock(&ring.mu)
			resp.logs = out[:]
		}

	case "profile.get":
		if ctx != nil {
			pt := ctx.pass_timings
			tr := &ctx.trees[ctx.cur]
			spans := make([]Profile_Span_Dto, len(tr.profile_spans), al)
			for &sp, i in tr.profile_spans {
				spans[i] = Profile_Span_Dto{
					name     = ui.profile_span_name(tr, &sp),
					depth    = u8(min(sp.depth, 255)),
					start_us = sp.start_us,
					dur_us   = sp.dur_us,
				}
			}
			layout_us := pt.measure_us + pt.solve_us
			resp.profile = Profile_Dto{
				frame_no  = ctx.frame_no,
				build_us  = pt.build_us,
				layout_us = layout_us,
				walk_us   = pt.emit_us,
				render_us = pt.render_us,
				total_us  = pt.build_us + layout_us + pt.emit_us + pt.render_us + pt.present_us,
				spans     = spans,
			}
		}

	case "control.freeze":
		srv.frozen = true
		if ctrl != nil { ctrl.frozen = true }
		resp.frozen = true

	case "control.unfreeze":
		srv.frozen = false
		if ctrl != nil { ctrl.frozen = false }
		resp.frozen = false

	case "control.pick_at":
		resp.pick = pick_node_at(ctx, req.x, req.y)

	case "input.inject":
		if ctx != nil {
			switch req.ev_kind {
			case "move":
				ui.push_event(ctx, ui.Event{kind = .Move, pos = {ui.Px(req.x), ui.Px(req.y)}})
			case "press":
				ui.push_event(ctx, ui.Event{kind = .Press, pos = {ui.Px(req.x), ui.Px(req.y)}, button = ui.Button(req.ev_btn)})
			case "release":
				ui.push_event(ctx, ui.Event{kind = .Release, pos = {ui.Px(req.x), ui.Px(req.y)}, button = ui.Button(req.ev_btn)})
			case "key":
				ui.push_event(ctx, ui.Event{kind = .Key, code = ui.Key_Code(req.ev_key)})
			case "text":
				ui.push_event(ctx, ui.Event{kind = .Text, text = req.ev_text})
			case:
				resp.ok = false
				resp.error = "unknown ev_kind"
			}
		}

	case "script.reload":
		sync.mutex_lock(&srv.mu)
		fn := srv.script_reload
		usr := srv.script_reload_user
		sync.mutex_unlock(&srv.mu)
		if fn == nil {
			resp.ok = false
			resp.error = "script reload not supported by target"
		} else {
			ok, err_s := fn(req.script_name, req.script_source, usr, al)
			resp.ok = ok
			if !ok {
				resp.error = len(err_s) > 0 ? err_s : "script reload failed"
			}
		}

	case "debug.set_breakpoints":
		sync.mutex_lock(&srv.mu)
		dbg := srv.debugger
		sync.mutex_unlock(&srv.mu)
		if dbg.set_breakpoints == nil {
			resp.ok = false; resp.error = "debugger not attached"
		} else {
			dbg.set_breakpoints(req.script_name, req.bp_lines, dbg.user)
		}

	case "debug.continue", "debug.step_in", "debug.step_over", "debug.step_out":
		sync.mutex_lock(&srv.mu)
		dbg := srv.debugger
		sync.mutex_unlock(&srv.mu)
		if dbg.resume == nil {
			resp.ok = false; resp.error = "debugger not attached"
		} else {
			mode := 0
			switch req.method {
			case "debug.step_in":   mode = 1
			case "debug.step_over": mode = 2
			case "debug.step_out":  mode = 3
			}
			dbg.resume(mode, dbg.user)
		}

	case "debug.status":
		sync.mutex_lock(&srv.mu)
		dbg := srv.debugger
		sync.mutex_unlock(&srv.mu)
		if dbg.is_paused == nil {
			resp.ok = false; resp.error = "debugger not attached"
		} else {
			p, s, l := dbg.is_paused(dbg.user, al)
			resp.debug = {paused = p, source = s, line = l}
		}

	case "debug.stack":
		sync.mutex_lock(&srv.mu)
		dbg := srv.debugger
		sync.mutex_unlock(&srv.mu)
		if dbg.get_stack_json == nil {
			resp.ok = false; resp.error = "debugger not attached"
		} else {
			resp.debug_json = dbg.get_stack_json(dbg.user, al)
		}

	case "debug.locals":
		sync.mutex_lock(&srv.mu)
		dbg := srv.debugger
		sync.mutex_unlock(&srv.mu)
		if dbg.get_locals_json == nil {
			resp.ok = false; resp.error = "debugger not attached"
		} else {
			resp.debug_json = dbg.get_locals_json(req.frame_id, dbg.user, al)
		}

	case "ext.call":
		sync.mutex_lock(&srv.mu)
		entry, found := srv.exts[req.ext_name]
		sync.mutex_unlock(&srv.mu)
		if !found || entry.handler == nil {
			resp.ok = false
			resp.error = "unknown extension"
		} else {
			out, ok := entry.handler(req.ext_cmd, req.ext_arg, entry.user, al)
			resp.ok = ok
			resp.ext_out = out
			if !ok { resp.error = "extension call failed" }
		}

	case:
		resp.ok = false
		resp.error = fmt.tprintf("unknown method: %s", req.method)
	}
	return resp
}

// server_poll drains pending remote inspector RPC requests on the UI thread,
// builds responses safely against `ctx` / `ctrl` / `logs`, and wakes the
// waiting TCP worker threads. Returns the number of requests processed.
server_poll :: proc(
	srv: ^Server,
	ctx: ^ui.Context,
	ctrl: ^inspect.Controller = nil,
	logs: ^inspect.Log_Ring = nil,
) -> int {
	if srv == nil || !sync.atomic_load(&srv.running) { return 0 }

	batch: [dynamic]^Pending_Rpc
	batch.allocator = context.temp_allocator

	sync.mutex_lock(&srv.mu)
	if len(srv.inbox) > 0 {
		for job in srv.inbox { append(&batch, job) }
		clear(&srv.inbox)
	}
	sync.mutex_unlock(&srv.mu)

	for job in batch {
		resp := dispatch_request(srv, &job.req, ctx, ctrl, logs)
		jb, merr := json.marshal(resp, allocator = srv.allocator)
		sync.mutex_lock(&job.mu)
		if merr == nil { job.resp_json = jb }
		job.done = true
		sync.cond_signal(&job.cond)
		sync.mutex_unlock(&job.mu)
	}
	return len(batch)
}
