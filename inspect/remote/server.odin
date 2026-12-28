package inspect_remote

import "core:encoding/base64"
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
import logging "chiib:logging"
import ui "chiib:ui"

// Ext_Handler handles a remote `ext.call` command registered by an extension.
Ext_Handler :: proc(cmd, arg: string, user: rawptr, allocator: mem.Allocator) -> (string, bool)

// Script_Reload_Handler handles a remote `script.reload` push carrying a full
// namespace script set (e.g. live Luau hot reload from `chiib push`).
// `reset_state` requests discarding entry module state instead of migrating it.
Script_Reload_Handler :: proc(namespace, entry: string, scripts: []Script_File_Dto, reset_state: bool, user: rawptr, allocator: mem.Allocator) -> (ok: bool, err: string)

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
	remote_exts:        [dynamic]Extension_Info_Dto,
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
	delete(r.script_namespace, al)
	delete(r.script_entry, al)
	for s in r.scripts {
		delete(s.name, al)
		delete(s.source, al)
	}
	delete(r.scripts, al)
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
// inspector connections in a background thread. Guard calls with
// `when ui.CHIIB_INSPECT` in apps so release builds do not expose a dev RPC
// listener or discovery file.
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
	srv.remote_exts = make([dynamic]Extension_Info_Dto, 0, 4, allocator)
	srv.wake = cfg.wake
	srv.wake_user = cfg.wake_user

	ep := net.Endpoint{address = net.IP4_Loopback, port = cfg.port}
	sock, err := net.listen_tcp(ep)
	if err != nil {
		delete(srv.app_name, allocator)
		delete(srv.token, allocator)
		delete(srv.inbox)
		delete(srv.exts)
		delete(srv.remote_exts)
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
	when ODIN_PLATFORM_SUBTARGET == .Android {
		Announce :: struct {
			app:   string `json:"app"`,
			pid:   int    `json:"pid"`,
			port:  int    `json:"port"`,
			token: string `json:"token"`,
		}
		if payload, merr := json.marshal(Announce{
			app   = srv.app_name,
			pid   = os.get_pid(),
			port  = srv.port,
			token = srv.token,
		}, {}, context.temp_allocator); merr == nil {
			announce_android_inspect(string(payload))
		}
	}
	if !cfg.no_discovery {
		pid := os.get_pid()
		dp := discovery_path(pid, srv.port, allocator)
		if write_discovery(dp, Remote_Discovery{
			pid      = pid,
			port     = srv.port,
			token    = srv.token,
			app      = srv.app_name,
			platform = platform_name(),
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
	for e in srv.remote_exts {
		delete(e.name, srv.allocator)
		delete(e.tab_label, srv.allocator)
		delete(e.tab_tooltip, srv.allocator)
	}
	delete(srv.remote_exts)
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

// server_register_ext_info advertises a remote extension tab in snapshots and
// `ext.list`. Replaces any existing advertisement with the same id.
server_register_ext_info :: proc(srv: ^Server, info: Extension_Info_Dto, allocator := context.allocator) {
	if srv == nil || info.id == 0 { return }
	sync.mutex_lock(&srv.mu)
	defer sync.mutex_unlock(&srv.mu)
	al := srv.allocator.procedure != nil ? srv.allocator : allocator
	for &e, i in srv.remote_exts {
		if e.id == info.id {
			delete(e.name, al); delete(e.tab_label, al); delete(e.tab_tooltip, al)
			e = info
			e.name = strings.clone(info.name, al)
			e.tab_label = strings.clone(info.tab_label, al)
			e.tab_tooltip = strings.clone(info.tab_tooltip, al)
			return
		}
	}
	cloned := info
	cloned.name = strings.clone(info.name, al)
	cloned.tab_label = strings.clone(info.tab_label, al)
	cloned.tab_tooltip = strings.clone(info.tab_tooltip, al)
	append(&srv.remote_exts, cloned)
}

// server_unregister_ext_info removes a previously advertised remote extension.
server_unregister_ext_info :: proc(srv: ^Server, id: u64) {
	if srv == nil || id == 0 { return }
	sync.mutex_lock(&srv.mu)
	defer sync.mutex_unlock(&srv.mu)
	al := srv.allocator
	for &e, i in srv.remote_exts {
		if e.id == id {
			delete(e.name, al); delete(e.tab_label, al); delete(e.tab_tooltip, al)
			ordered_remove(&srv.remote_exts, i)
			return
		}
	}
}

// server_unregister_ext removes an ext.call handler by name.
server_unregister_ext :: proc(srv: ^Server, name: string) {
	if srv == nil || len(name) == 0 { return }
	sync.mutex_lock(&srv.mu)
	defer sync.mutex_unlock(&srv.mu)
	for k in srv.exts {
		if k == name {
			delete_key(&srv.exts, k)
			delete(k, srv.allocator)
			break
		}
	}
}

// server_set_script_reloader registers the callback invoked on `script.reload`
// RPC calls (e.g., `chiib push <file.luau>`).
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
remote_tree :: proc(ctx: ^ui.Context) -> ^ui.Frame_Tree {
	if ctx == nil { return nil }
	// Apps normally call server_poll at the top of build while the current
	// tree is still empty; serve the last completed frame instead.
	if ctx.in_frame { return ui.prev_tree(ctx) }
	return ui.cur_tree(ctx)
}

@(private = "file")
remote_frame_no :: proc(ctx: ^ui.Context) -> u64 {
	if ctx == nil { return 0 }
	if ctx.in_frame && ctx.frame_no > 0 { return ctx.frame_no - 1 }
	return ctx.frame_no
}

@(private = "file")
remote_pass_timings :: proc(ctx: ^ui.Context) -> ui.Pass_Timings_Us {
	if ctx == nil { return {} }
	if ctx.in_frame { return ctx.last_pass_timings }
	return ctx.pass_timings
}

@(private = "file")
tree_container_params :: proc(tr: ^ui.Frame_Tree, node: i32) -> (ui.Container_Params, bool) {
	if tr == nil || node < 0 { return {}, false }
	for c in tr.containers {
		if c.node == node { return c.params, true }
	}
	return {}, false
}

@(private = "file")
build_tree_dtos :: proc(ctx: ^ui.Context, al: mem.Allocator) -> []Tree_Node_Dto {
	tr := remote_tree(ctx)
	if tr == nil { return nil }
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
			idx         = i32(i),
			parent      = p,
			depth       = d,
			first       = nd.first,
			next        = nd.next,
			key         = nd.key,
			flags       = nd.flags,
			decl_header = decl.header,
			x           = f32(rect.x),
			y           = f32(rect.y),
			w           = f32(rect.w),
			h           = f32(rect.h),
			z           = z,
			clickable   = (decl.header & (1 << 12)) != 0,
			focusable   = (nd.flags & (1 << u32(ui.Node_Flag.Focusable))) != 0,
		}
		if nd.extra_idx >= 0 && int(nd.extra_idx) < len(tr.extras) {
			ex := &tr.extras[nd.extra_idx]
			dto.extra_kind = u8(ex.kind)
			if ex.kind == .Text {
				if te, ok := &ex.data.(ui.Text_Extra); ok {
					dto.text = ui.extra_text(tr, te)
				}
			}
		}
		if dbg, ok := ui.debug_node_find(tr, i32(i)); ok {
			dto.debug_name = ui.debug_node_name(tr, dbg)
			dto.file = dbg.loc.file_path
			dto.line = dbg.loc.line
			dto.column = dbg.loc.column
		}
		if cp, has := tree_container_params(tr, i32(i)); has {
			dto.has_container = true
			dto.pad_top = f32(cp.pad_top)
			dto.pad_left = f32(cp.pad_left)
			dto.pad_bottom = f32(cp.pad_bottom)
			dto.pad_right = f32(cp.pad_right)
			dto.gap = f32(cp.gap)
			dto.child_count = cp.child_count
		}
		if wd := ui.node_walk_decor(tr, i32(i)); wd != nil {
			dto.border_w = f32(wd.border_w)
		}
		out[i] = dto
	}
	return out
}

@(private = "file")
build_profile_spans :: proc(ctx: ^ui.Context, al: mem.Allocator) -> []Profile_Span_Dto {
	tr := remote_tree(ctx)
	if tr == nil || len(tr.profile_spans) == 0 { return nil }
	spans := make([]Profile_Span_Dto, len(tr.profile_spans), al)
	for &sp, i in tr.profile_spans {
		spans[i] = Profile_Span_Dto{
			parent   = sp.parent,
			name     = ui.profile_span_name(tr, &sp),
			pass     = u8(sp.pass),
			depth    = u8(min(sp.depth, 255)),
			start_us = sp.start_us,
			dur_us   = sp.dur_us,
			file     = sp.loc.file_path,
			line     = sp.loc.line,
			column   = sp.loc.column,
		}
	}
	return spans
}

@(private = "file")
remote_pass_timings_dto :: proc(ctx: ^ui.Context) -> Pass_Timings_Dto {
	pt := remote_pass_timings(ctx)
	return Pass_Timings_Dto{
		build_us   = pt.build_us,
		measure_us = pt.measure_us,
		solve_us   = pt.solve_us,
		emit_us    = pt.emit_us,
		render_us  = pt.render_us,
		present_us = pt.present_us,
	}
}

@(private = "file")
build_profile_dto :: proc(ctx: ^ui.Context, al: mem.Allocator) -> Profile_Dto {
	if ctx == nil { return {} }
	pt := remote_pass_timings(ctx)
	layout_us := pt.measure_us + pt.solve_us
	return Profile_Dto{
		frame_no  = remote_frame_no(ctx),
		build_us  = pt.build_us,
		layout_us = layout_us,
		walk_us   = pt.emit_us,
		render_us = pt.render_us,
		total_us  = pt.build_us + layout_us + pt.emit_us + pt.render_us + pt.present_us,
		timings   = remote_pass_timings_dto(ctx),
		spans     = build_profile_spans(ctx, al),
	}
}

@(private = "file")
remote_ensure_state :: proc(ctrl: ^inspect.Controller) {
	if ctrl == nil || len(ctrl.state_reg.roots) == 0 { return }
	inspect.state_snapshot_copy(&ctrl.prev_state, &ctrl.live_state)
	inspect.state_capture_all(&ctrl.state_reg, &ctrl.live_state)
	inspect.state_snapshot_diff(&ctrl.live_state, &ctrl.prev_state, &ctrl.state_diff)
}

@(private = "file")
build_state_dtos :: proc(ctrl: ^inspect.Controller, al: mem.Allocator) -> []State_Node_Dto {
	if ctrl == nil { return nil }
	remote_ensure_state(ctrl)
	snap := &ctrl.live_state
	n := len(snap.nodes)
	if n == 0 { return nil }
	arr := make([]State_Node_Dto, n, al)
	depths := make([]i32, n, context.temp_allocator)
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
			kind      = u8(sn.kind),
			flags     = transmute(u8)sn.flags,
			aux       = sn.aux,
		}
	}
	return arr
}

@(private = "file")
build_log_dtos :: proc(logs: ^logging.Log_Ring, ctrl: ^inspect.Controller, limit := 200, tag_filter := "", al: mem.Allocator) -> (lines: []Log_Line_Dto, tags: []string) {
	ring := logs != nil ? logs : (ctrl != nil ? &ctrl.log_ring : nil)
	if ring == nil { return nil, nil }
	sync.mutex_lock(&ring.mu)
	defer sync.mutex_unlock(&ring.mu)
	lim := limit > 0 ? limit : 200
	total := len(ring.lines)
	start := max(0, total - lim)
	out := make([dynamic]Log_Line_Dto, 0, total - start, al)
	for i in start ..< total {
		ln := ring.lines[i]
		if len(tag_filter) > 0 && ln.tag != tag_filter { continue }
		append(&out, Log_Line_Dto{
			level  = level_name(ln.level),
			tag    = strings.clone(ln.tag, al),
			text   = strings.clone(ln.text, al),
			detail = strings.clone(ln.detail, al),
		})
	}
	tag_out := make([]string, len(ring.tags), al)
	for t, i in ring.tags { tag_out[i] = strings.clone(t, al) }
	return out[:], tag_out
}

@(private = "file")
build_input_dto :: proc(ctx: ^ui.Context, ctrl: ^inspect.Controller) -> Input_Dto {
	if ctx == nil { return {} }
	return Input_Dto{
		mods           = ctx.mods,
		mouse_x        = f32(ctx.mouse.x),
		mouse_y        = f32(ctx.mouse.y),
		cursor_shape   = u8(ctx.cursor_shape),
		grab_active    = ctx.grab_active,
		pointer_locked = ctx.pointer_locked,
		focus_id       = ctx.focus_id,
		focus_id_prev  = ctx.focus_id_prev,
		claimant_key   = ctx.claimant_key,
		claimant_seq   = ctx.claimant_seq,
		wake           = ctrl != nil ? u8(ctrl.last_wake) : 0,
	}
}

@(private = "file")
build_capture_info :: proc(ctrl: ^inspect.Controller, al: mem.Allocator) -> Capture_Info_Dto {
	if ctrl == nil { return {} }
	fc := &ctrl.capture
	info := Capture_Info_Dto{
		enabled   = fc.enabled,
		max_bytes = fc.cfg.max_bytes,
		window_ms = fc.cfg.window_ms,
		ring_used = fc.ring.used,
	}
	if len(fc.slots) == 0 { return info }
	slots := make([]Capture_Slot_Dto, len(fc.slots), al)
	for sl, i in fc.slots {
		slots[i] = Capture_Slot_Dto{
			frame_seq   = sl.frame_seq,
			now_ms      = sl.now_ms,
			frame_dt_ms = sl.frame_dt_ms,
			timings     = Pass_Timings_Dto{
				build_us   = sl.timings.build_us,
				measure_us = sl.timings.measure_us,
				solve_us   = sl.timings.solve_us,
				emit_us    = sl.timings.emit_us,
				render_us  = sl.timings.render_us,
				present_us = sl.timings.present_us,
			},
			wake        = u8(sl.wake),
			event_flags = transmute(u8)sl.event_flags,
			blob_len    = sl.blob_len,
			raw_len     = sl.raw_len,
			has_thumb   = sl.has_thumb,
			thumb_w     = sl.thumb_w,
			thumb_h     = sl.thumb_h,
		}
	}
	info.slots = slots
	return info
}

@(private = "file")
build_ext_infos :: proc(srv: ^Server, ctrl: ^inspect.Controller, al: mem.Allocator) -> []Extension_Info_Dto {
	out := make([dynamic]Extension_Info_Dto, 0, 4, al)
	if ctrl != nil {
		for &ext in ctrl.extensions {
			tb, has := ext.tab.?
			if !has { continue }
			bc := 0
			bcol: ui.Packed_Color = 0
			if tb.badge != nil { bc, bcol = tb.badge(ext.user) }
			append(&out, Extension_Info_Dto{
				id          = ext.id,
				name        = strings.clone(ext.name, al),
				tab_label   = strings.clone(tb.label, al),
				tab_tooltip = strings.clone(tb.tooltip, al),
				icon        = u8(tb.icon),
				badge_count = bc,
				badge_color = u32(bcol),
			})
		}
	}
	if srv != nil {
		sync.mutex_lock(&srv.mu)
		for &e in srv.remote_exts {
			dup := false
			for existing in out { if existing.id == e.id { dup = true; break } }
			if dup { continue }
			append(&out, Extension_Info_Dto{
				id          = e.id,
				name        = strings.clone(e.name, al),
				tab_label   = strings.clone(e.tab_label, al),
				tab_tooltip = strings.clone(e.tab_tooltip, al),
				icon        = e.icon,
				badge_count = e.badge_count,
				badge_color = e.badge_color,
			})
		}
		sync.mutex_unlock(&srv.mu)
	}
	return out[:]
}

@(private = "file")
remote_pick_result :: proc(ctrl: ^inspect.Controller) -> Pick_Result {
	if ctrl == nil { return {idx = -1} }
	return Pick_Result{
		idx    = ctrl.pinned_node,
		key    = ctrl.pinned_key,
		armed  = ctrl.pick_armed,
		serial = ctrl.pick_serial,
	}
}

@(private = "file")
pick_node_at :: proc(ctx: ^ui.Context, x, y: f32) -> Pick_Result {
	tr := remote_tree(ctx)
	if tr == nil { return {idx = -1} }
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
platform_name :: proc() -> string {
	when ODIN_PLATFORM_SUBTARGET == .Android { return "android" }
	when ODIN_OS == .Windows { return "windows" }
	when ODIN_OS == .Darwin  { return "macos" }
	return "linux"
}

@(private = "file")
fill_hello :: proc(srv: ^Server, ctx: ^ui.Context, ctrl: ^inspect.Controller, logs: ^logging.Log_Ring, resp: ^Rpc_Response) {
	plat := platform_name()
	tr := remote_tree(ctx)
	node_cnt := tr != nil ? len(tr.nodes) : 0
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
		frame_no   = remote_frame_no(ctx),
		width      = ctx != nil ? f32(ctx.avail.x) : 0,
		height     = ctx != nil ? f32(ctx.avail.y) : 0,
		scale      = ctx != nil ? ctx.scale : 1,
		frozen     = ctrl != nil ? ctrl.frozen : srv.frozen,
		node_count = node_cnt,
		log_count  = log_cnt,
	}
}

@(private = "file")
fill_snapshot :: proc(srv: ^Server, ctx: ^ui.Context, ctrl: ^inspect.Controller, logs: ^logging.Log_Ring, req: ^Rpc_Request, resp: ^Rpc_Response) {
	al := context.temp_allocator
	fill_hello(srv, ctx, ctrl, logs, resp)
	resp.tree = build_tree_dtos(ctx, al)
	if ctx != nil { resp.profile = build_profile_dto(ctx, al) }
	resp.state = build_state_dtos(ctrl, al)
	resp.logs, resp.log_tags = build_log_dtos(logs, ctrl, req.limit > 0 ? req.limit : 250, req.tag, al)
	resp.input = build_input_dto(ctx, ctrl)
	resp.capture = build_capture_info(ctrl, al)
	resp.extensions = build_ext_infos(srv, ctrl, al)
	resp.pick = remote_pick_result(ctrl)
	resp.frozen = ctrl != nil ? ctrl.frozen : srv.frozen
}

@(private = "file")
dispatch_request :: proc(
	srv: ^Server,
	req: ^Rpc_Request,
	ctx: ^ui.Context,
	ctrl: ^inspect.Controller,
	logs: ^logging.Log_Ring,
) -> Rpc_Response {
	resp := Rpc_Response{id = req.id, ok = true}
	al := context.temp_allocator

	switch req.method {
	case "hello":
		fill_hello(srv, ctx, ctrl, logs, &resp)
		resp.frozen = ctrl != nil ? ctrl.frozen : srv.frozen
		resp.pick = remote_pick_result(ctrl)

	case "snapshot.get":
		fill_snapshot(srv, ctx, ctrl, logs, req, &resp)

	case "tree.get":
		resp.tree = build_tree_dtos(ctx, al)

	case "state.get":
		resp.state = build_state_dtos(ctrl, al)

	case "logs.query":
		resp.logs, resp.log_tags = build_log_dtos(logs, ctrl, req.limit > 0 ? req.limit : 200, req.tag, al)

	case "logs.clear":
		ring := logs != nil ? logs : (ctrl != nil ? &ctrl.log_ring : nil)
		if ring != nil { logging.log_ring_clear(ring) }

	case "profile.get":
		if ctx != nil { resp.profile = build_profile_dto(ctx, al) }

	case "control.freeze":
		srv.frozen = true
		if ctrl != nil { ctrl.frozen = true }
		resp.frozen = true

	case "control.unfreeze":
		srv.frozen = false
		if ctrl != nil {
			ctrl.frozen = false
			ctrl.scrub_index = -1
			ctrl.playing = false
		}
		resp.frozen = false

	case "control.pick_begin":
		if ctrl == nil {
			resp.ok = false
			resp.error = "inspector controller not attached to target"
		} else {
			ctrl.pick_armed = true
			ctrl.hover_node = -1
			ctrl.overlay_dirty = true
			resp.pick = remote_pick_result(ctrl)
		}

	case "control.pick_cancel":
		if ctrl != nil {
			ctrl.pick_armed = false
			ctrl.hover_node = -1
		}
		resp.pick = remote_pick_result(ctrl)

	case "control.pick_state":
		resp.pick = remote_pick_result(ctrl)

	case "control.pick_at":
		resp.pick = pick_node_at(ctx, req.x, req.y)

	case "capture.start":
		if ctrl == nil {
			resp.ok = false; resp.error = "inspector controller not attached to target"
		} else {
			inspect.capture_set_enabled(&ctrl.capture, true)
			resp.capture = build_capture_info(ctrl, al)
		}

	case "capture.stop":
		if ctrl != nil { inspect.capture_set_enabled(&ctrl.capture, false) }
		resp.capture = build_capture_info(ctrl, al)

	case "capture.clear":
		if ctrl != nil { inspect.capture_clear(&ctrl.capture) }
		resp.capture = build_capture_info(ctrl, al)

	case "capture.config":
		if ctrl == nil {
			resp.ok = false; resp.error = "inspector controller not attached to target"
		} else {
			mb := req.max_bytes > 0 ? req.max_bytes : ctrl.capture.cfg.max_bytes
			win := req.window_ms != 0 ? req.window_ms : ctrl.capture.cfg.window_ms
			inspect.capture_reconfigure(&ctrl.capture, mb, win)
			resp.capture = build_capture_info(ctrl, al)
		}

	case "capture.info":
		resp.capture = build_capture_info(ctrl, al)

	case "capture.blob":
		if ctrl == nil {
			resp.ok = false; resp.error = "inspector controller not attached to target"
		} else if req.slot < 0 || int(req.slot) >= len(ctrl.capture.slots) {
			resp.ok = false; resp.error = "capture slot out of range"
		} else {
			sl := ctrl.capture.slots[req.slot]
			ring := ctrl.capture.ring.buf
			off := int(sl.blob_off); n := int(sl.blob_len)
			if off < 0 || n <= 0 || off + n > len(ring) {
				resp.ok = false; resp.error = "capture slot blob unavailable"
			} else {
				resp.capture_blob = base64.encode(ring[off:off + n], allocator = al)
			}
		}

	case "capture.frame":
		if ctrl == nil || ctrl.shell == nil {
			resp.ok = false; resp.error = "inspector runtime not attached to target"
		} else if req.slot < 0 || int(req.slot) >= len(ctrl.capture.slots) {
			resp.ok = false; resp.error = "capture slot out of range"
		} else {
			sl := ctrl.capture.slots[req.slot]
			pixels, pw, ph, ok := inspect.capture_render_slot_rgba(&ctrl.capture, int(req.slot), ctrl.shell, req.max_side > 0 ? req.max_side : 640, al)
			if !ok {
				resp.ok = false; resp.error = "capture frame render failed"
			} else {
				resp.capture_rgba = base64.encode(pixels, allocator = al)
				resp.capture_w = pw
				resp.capture_h = ph
				resp.capture_frame_seq = sl.frame_seq
				resp.capture = build_capture_info(ctrl, al)
			}
		}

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
			ok, err_s := fn(req.script_namespace, req.script_entry, req.scripts, req.reset_state, usr, al)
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

	case "ext.list":
		resp.extensions = build_ext_infos(srv, ctrl, al)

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
	logs: ^logging.Log_Ring = nil,
) -> int {
	if srv == nil || !sync.atomic_load(&srv.running) { return 0 }
	when ui.CHIIB_INSPECT {
		// A running dev remote inspector needs debug names/profile spans; keep
		// runtime instrumentation enabled for the UI context it polls.
		if ctx != nil {
			ctx.inspect_enabled = true
			ctx.profile_enabled = true
		}
	}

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
