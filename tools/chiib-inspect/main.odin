package main

// chiib-inspect — native DevTools Companion & Remote Inspector window.
//
// Embeds `chiib:dev` directly so developers get an Android-Studio-style
// Target Picker + Run/Stop/Detach/Reload bar above the shared inspector
// workspace (same Tree/Box/Profile/Input/State/Logs/Capture/extension tabs as
// the in-app overlay), including direct pick and capture/replay over
// `chiib:inspect/remote` for desktop and Android targets.
//
// Usage:
//   chiib-inspect [--app <dir>] [--session <id>] [--host <h> --port <p> --token <t>]

import "core:encoding/base64"
import "core:fmt"
import "core:mem"
import "core:os"
import "core:strconv"
import "core:strings"
import vk_backend "chiib:backends/vulkan"
import dev "chiib:dev"
import http_inspect "chiib:http/inspect"
import img "chiib:images"
import inspect "chiib:inspect"
import remote "chiib:inspect/remote"
import sh "chiib:shell"
import ui "chiib:ui"
import wdg "chiib:widgets"

Preview_Entry :: struct {
	frame_seq: u64,
	tex:       vk_backend.Tex_Handle,
	w, h:      i32,
	last_used: i64,
}

// Remote_Ext_Adapter is the companion-side view contract for one built-in
// extension id. Target providers advertise metadata + RPC commands; the
// companion compiles matching view procs and renders the same widgets as the
// overlay. `user` is forwarded to every proc.
Remote_Ext_Adapter :: struct {
	id:       u64,
	rpc_name: string,
	user:     rawptr,
	ensure:   proc(user: rawptr),
	draw:     proc(ctx: ^ui.Context, key: u64, user: rawptr),
	badge:    proc(user: rawptr) -> (int, ui.Packed_Color),
	settings: proc(ctx: ^ui.Context, key: u64, user: rawptr),
	apply:    proc(user: rawptr, json_str: string, allocator: mem.Allocator) -> bool,
}

Viewer_State :: struct {
	shell:          ^sh.Shell,
	preview_cache:  [dynamic]Preview_Entry,
	preview_busy:   bool,
	preview_seq:    u64,
	// Direct connection intent (owned strings; resolved by the worker thread).
	host:           string,
	port:           int,
	token:          string,
	explicit_conn:  bool,
	auto_attach:    bool,
	preferred_sess: string,

	worker:          Worker,
	conn_gen:        u64,
	connected:       bool,
	connecting:      bool,
	disc_in_flight:  bool,
	poll_in_flight:  bool,
	run_in_flight:   bool,
	stop_in_flight:  bool,
	last_disc_ms:    i64,
	last_poll_ms:    i64,
	last_connect_ms: i64,

	// Dev orchestration state (`chiib:dev`).
	targets:         [dynamic]dev.Target,
	selected_target: i32,
	target_combo:    wdg.Combo_State,
	sessions:        [dynamic]dev.Session,
	selected_sess:   i32,
	sess_combo:      wdg.Combo_State,
	app_input:       wdg.Text_Input_State,
	managed_running: bool,
	dev_status:      string,

	// Remote inspector snapshot state + shared inspector workspace.
	auto_poll:       bool,
	snapshot:        remote.Rpc_Response,
	data:            Remote_Data,
	inspector:       inspect.Controller,
	pick_serial:     u64,
	pick_serial_set: bool,
	capture_seen:    bool,
	// Remote extension views.
	net_ni:          http_inspect.Network_Inspector,
	net_inited:      bool,
	ext_adapters:    [dynamic]Remote_Ext_Adapter,
	ext_registered:  [dynamic]u64,
	ext_in_flight:   bool,
	ext_in_flight_id: u64,
}

set_dev_status :: proc(st: ^Viewer_State, msg: string) {
	delete(st.dev_status)
	st.dev_status = strings.clone(msg)
}

@(private = "file")
set_preferred_sess :: proc(st: ^Viewer_State, id: string) {
	delete(st.preferred_sess)
	st.preferred_sess = len(id) > 0 ? strings.clone(id) : ""
}

viewer_release_previews :: proc(st: ^Viewer_State) {
	if st == nil { return }
	if st.shell != nil {
		for ent in st.preview_cache {
			if ent.tex.idx != 0 || ent.tex.gen != 0 {
				sh.shell_texture_unregister(st.shell, ent.tex)
			}
		}
	}
	clear(&st.preview_cache)
}

viewer_destroy :: proc(st: ^Viewer_State) {
	worker_stop(&st.worker)
	delete(st.preview_cache)
	dev.targets_destroy(&st.targets)
	dev.sessions_destroy(&st.sessions)
	delete(st.dev_status)
	delete(st.host)
	delete(st.token)
	delete(st.preferred_sess)
	remote.response_destroy(&st.snapshot)
	remote_data_destroy(&st.data)
	if st.net_inited {
		http_inspect.network_view_destroy(&st.net_ni)
		st.net_inited = false
	}
	delete(st.ext_adapters)
	delete(st.ext_registered)
	wdg.text_input_state_destroy(&st.app_input)
	wdg.combo_state_destroy(&st.target_combo)
	wdg.combo_state_destroy(&st.sess_combo)
}

set_target :: proc(st: ^Viewer_State, host: string, port: int, token: string) {
	if st.host != host {
		delete(st.host)
		st.host = strings.clone(host)
	}
	if st.token != token {
		delete(st.token)
		st.token = strings.clone(token)
	}
	st.port = port
}

enqueue_command :: proc(st: ^Viewer_State, method: string, armed := false, max_bytes := 0, window_ms: i64 = 0) {
	if st == nil || !st.connected { return }
	worker_enqueue(&st.worker, Worker_Job{
		kind      = .Command,
		gen       = st.conn_gen,
		method    = strings.clone(method),
		armed     = armed,
		max_bytes = max_bytes,
		window_ms = window_ms,
	})
	force_poll(st)
}

apply_remote_snapshot :: proc(st: ^Viewer_State) {
	if st == nil { return }
	if st.connected {
		st.inspector.pick_armed = st.snapshot.pick.armed
		st.inspector.frozen = st.snapshot.frozen
		st.inspector.capture.enabled = st.snapshot.capture.enabled
		if st.snapshot.capture.max_bytes > 0 { st.inspector.capture.cfg.max_bytes = st.snapshot.capture.max_bytes }
		if st.snapshot.capture.window_ms != 0 { st.inspector.capture.cfg.window_ms = st.snapshot.capture.window_ms }
		fc := &st.inspector.capture
		fc.ring.used = st.snapshot.capture.ring_used
		clear(&fc.slots)
		for sl in st.snapshot.capture.slots {
			append(&fc.slots, inspect.Capture_Slot_Meta{
				frame_seq   = sl.frame_seq,
				now_ms      = sl.now_ms,
				frame_dt_ms = sl.frame_dt_ms,
				timings     = ui.Pass_Timings_Us{
					build_us   = sl.timings.build_us,
					measure_us = sl.timings.measure_us,
					solve_us   = sl.timings.solve_us,
					emit_us    = sl.timings.emit_us,
					render_us  = sl.timings.render_us,
					present_us = sl.timings.present_us,
				},
				wake        = ui.Wake_Reason(sl.wake),
				event_flags = transmute(bit_set[inspect.Capture_Event_Flag; u8])sl.event_flags,
				blob_off    = 0,
				blob_len    = sl.blob_len,
				raw_len     = sl.raw_len,
				has_thumb   = sl.has_thumb,
				thumb_w     = sl.thumb_w,
				thumb_h     = sl.thumb_h,
			})
		}
		// Remote extension advertisements: show tabs for which the companion
		// has a compiled view adapter and request their snapshots.
		advertised := make([dynamic]u64, 0, len(st.snapshot.extensions), context.temp_allocator)
		for info in st.snapshot.extensions {
			adapter := viewer_ext_find(st, info.id)
			if adapter == nil { continue } // no companion view compiled in
			append(&advertised, info.id)
			adapter.ensure(adapter.user)
			if !viewer_ext_registered(st, info.id) {
				inspect.inspect_register_extension(&st.inspector, inspect.Extension{
					id            = info.id,
					name          = len(info.name) > 0 ? info.name : "Extension",
					user          = adapter.user,
					tab           = inspect.Extension_Tab{
						label    = len(info.tab_label) > 0 ? info.tab_label : info.name,
						tooltip  = len(info.tab_tooltip) > 0 ? info.tab_tooltip : info.name,
						icon     = inspect.Icon_Kind(info.icon),
						draw     = adapter.draw,
						badge    = adapter.badge,
					},
					draw_settings = adapter.settings,
				})
				append(&st.ext_registered, info.id)
			}
			if !st.ext_in_flight {
				st.ext_in_flight = true
				st.ext_in_flight_id = info.id
				enqueue_ext_call(st, adapter.id, adapter.rpc_name, "snapshot", "")
			}
		}
		// Unregister extensions no longer advertised by the target.
		i := 0
		for i < len(st.ext_registered) {
			id := st.ext_registered[i]
			still := false
			for a in advertised { if a == id { still = true; break } }
			if !still {
				inspect.inspect_unregister_extension(&st.inspector, id)
				ordered_remove(&st.ext_registered, i)
			} else {
				i += 1
			}
		}
		if len(st.ext_registered) == 0 { st.ext_in_flight = false }
		// Pick completion: target increments serial when a pick press resolves
		// (or misses) and disarms.
		serial := st.snapshot.pick.serial
		if !st.pick_serial_set {
			st.pick_serial_set = true
			st.pick_serial = serial
		} else if serial != st.pick_serial {
			st.pick_serial = serial
			if st.snapshot.pick.idx >= 0 {
				st.inspector.pinned_node = st.snapshot.pick.idx
				st.inspector.pinned_key = st.snapshot.pick.key
				st.inspector.active_tab = i32(inspect.Inspector_Tab.Tree)
				clear(&st.inspector.tree_search.text)
				st.inspector.tree_reveal_pending = true
				set_dev_status(st, "Picked node in target app")
			} else {
				st.inspector.pinned_node = -1
				st.inspector.pinned_key = 0
				set_dev_status(st, "Pick missed — tap/click a node in the app")
			}
		}
	}
}

@(private = "file")
viewer_preview_find :: proc(st: ^Viewer_State, frame_seq: u64) -> (ui.Texture_Id, i32, i32, bool) {
	for &ent in st.preview_cache {
		if ent.frame_seq == frame_seq {
			ent.last_used = st.shell != nil ? i64(st.shell.frame_clock) : 0
			return ui.Texture_Id{idx = ent.tex.idx, gen = ent.tex.gen}, ent.w, ent.h, true
		}
	}
	return {}, 0, 0, false
}

@(private = "file")
viewer_preview_store :: proc(st: ^Viewer_State, frame_seq: u64, pixels: []u8, w, h: i32) -> bool {
	if st == nil || st.shell == nil || len(pixels) != int(w) * int(h) * 4 || w <= 0 || h <= 0 { return false }
	// Replace an existing entry for the same frame.
	for &ent, idx in st.preview_cache {
		if ent.frame_seq == frame_seq {
			sh.shell_texture_unregister(st.shell, ent.tex)
			handle, err := sh.shell_texture_register(st.shell, img.Tex_Desc{
				format = .Rgba8_Srgb, w = w, h = h, pixels = pixels,
			})
			if err != .None {
				ordered_remove(&st.preview_cache, idx)
				return false
			}
			ent.tex = handle
			ent.w = w; ent.h = h
			return true
		}
	}
	if len(st.preview_cache) >= 8 {
		oldest := 0
		for ent, i in st.preview_cache {
			if ent.last_used < st.preview_cache[oldest].last_used { oldest = i }
		}
		sh.shell_texture_unregister(st.shell, st.preview_cache[oldest].tex)
		ordered_remove(&st.preview_cache, oldest)
	}
	handle, err := sh.shell_texture_register(st.shell, img.Tex_Desc{
		format = .Rgba8_Srgb, w = w, h = h, pixels = pixels,
	})
	if err != .None { return false }
	append(&st.preview_cache, Preview_Entry{
		frame_seq = frame_seq, tex = handle, w = w, h = h,
		last_used = i64(st.shell.frame_clock),
	})
	return true
}

viewer_capture_preview_slot :: proc(user: rawptr, slot: i32) -> (tex: ui.Texture_Id, tw, th: i32, ok: bool) {
	st := cast(^Viewer_State)user
	if st == nil { return {}, 0, 0, false }
	fc := &st.inspector.capture
	if slot < 0 || int(slot) >= len(fc.slots) { return {}, 0, 0, false }
	seq := fc.slots[slot].frame_seq
	if t, w, h, found := viewer_preview_find(st, seq); found { return t, w, h, true }
	if st.connected && !st.preview_busy {
		st.preview_busy = true
		st.preview_seq = seq
		worker_enqueue(&st.worker, Worker_Job{
			kind     = .Capture_Frame,
			gen      = st.conn_gen,
			slot     = slot,
			max_side = 640,
		})
	}
	return {}, 0, 0, false
}

enqueue_ext_call :: proc(st: ^Viewer_State, ext_id: u64, ext_name, cmd, arg: string) {
	if st == nil || !st.connected { return }
	worker_enqueue(&st.worker, Worker_Job{
		kind     = .Ext_Call,
		gen      = st.conn_gen,
		ext_id   = ext_id,
		ext_name = strings.clone(ext_name),
		ext_cmd  = strings.clone(cmd),
		ext_arg  = strings.clone(arg),
	})
}

viewer_ext_find :: proc(st: ^Viewer_State, id: u64) -> ^Remote_Ext_Adapter {
	for &a in st.ext_adapters {
		if a.id == id { return &a }
	}
	return nil
}

viewer_ext_registered :: proc(st: ^Viewer_State, id: u64) -> bool {
	for x in st.ext_registered { if x == id { return true } }
	return false
}

viewer_net_ensure :: proc(user: rawptr) {
	st := cast(^Viewer_State)user
	if st == nil || st.net_inited { return }
	http_inspect.network_view_init(&st.net_ni, context.allocator)
	http_inspect.network_view_set_hooks(&st.net_ni, st, viewer_net_clear, viewer_net_config)
	st.net_inited = true
}

viewer_net_clear :: proc(user: rawptr) {
	st := cast(^Viewer_State)user
	if st == nil { return }
	enqueue_ext_call(st, http_inspect.NETWORK_EXT_ID, "net", "clear", "")
}

viewer_net_config :: proc(user: rawptr, retain_details: bool, max_entries: int) {
	st := cast(^Viewer_State)user
	if st == nil { return }
	arg := fmt.tprintf("{\"retain_details\":%v,\"max_entries\":%d}", retain_details, max_entries)
	enqueue_ext_call(st, http_inspect.NETWORK_EXT_ID, "net", "config", arg)
}

companion_net_draw :: proc(ctx: ^ui.Context, key: u64, user: rawptr) {
	st := cast(^Viewer_State)user
	if st == nil { return }
	http_inspect.network_view_draw(ctx, key, &st.net_ni)
}

companion_net_badge :: proc(user: rawptr) -> (int, ui.Packed_Color) {
	st := cast(^Viewer_State)user
	if st == nil { return 0, 0 }
	return http_inspect.network_view_badge(&st.net_ni)
}

companion_net_settings :: proc(ctx: ^ui.Context, key: u64, user: rawptr) {
	st := cast(^Viewer_State)user
	if st == nil { return }
	http_inspect.network_view_settings(ctx, key, &st.net_ni)
}

viewer_net_apply :: proc(user: rawptr, json_str: string, allocator: mem.Allocator) -> bool {
	st := cast(^Viewer_State)user
	if st == nil { return false }
	return http_inspect.network_view_apply_json(&st.net_ni, json_str, allocator)
}

viewer_init_ext_adapters :: proc(st: ^Viewer_State) {
	append(&st.ext_adapters, Remote_Ext_Adapter{
		id       = http_inspect.NETWORK_EXT_ID,
		rpc_name = "net",
		user     = st,
		ensure   = viewer_net_ensure,
		draw     = companion_net_draw,
		badge    = companion_net_badge,
		settings = companion_net_settings,
		apply    = viewer_net_apply,
	})
}

viewer_clear_remote_extension :: proc(st: ^Viewer_State) {
	if st == nil { return }
	for id in st.ext_registered {
		inspect.inspect_unregister_extension(&st.inspector, id)
	}
	clear(&st.ext_registered)
	st.ext_in_flight = false
	st.ext_in_flight_id = 0
}

viewer_pick_set :: proc(user: rawptr, armed: bool) {
	st := cast(^Viewer_State)user
	if st == nil { return }
	if !st.connected {
		st.inspector.pick_armed = false
		set_dev_status(st, "Not connected to a target")
		return
	}
	st.inspector.pick_armed = armed
	enqueue_command(st, armed ? "control.pick_begin" : "control.pick_cancel")
	set_dev_status(st, armed ? "Pick armed — tap/click the target app" : "Pick cancelled")
}

viewer_freeze_set :: proc(user: rawptr, frozen: bool) {
	st := cast(^Viewer_State)user
	if st == nil { return }
	if !st.connected {
		st.inspector.frozen = false
		set_dev_status(st, "Not connected to a target")
		return
	}
	st.inspector.frozen = frozen
	enqueue_command(st, frozen ? "control.freeze" : "control.unfreeze")
}

viewer_capture_set_enabled :: proc(user: rawptr, enabled: bool) {
	st := cast(^Viewer_State)user
	if st == nil { return }
	if !st.connected {
		st.inspector.capture.enabled = false
		set_dev_status(st, "Not connected to a target")
		return
	}
	st.inspector.capture.enabled = enabled
	enqueue_command(st, enabled ? "capture.start" : "capture.stop")
}

viewer_capture_clear :: proc(user: rawptr) {
	st := cast(^Viewer_State)user
	if st == nil { return }
	enqueue_command(st, "capture.clear")
}

viewer_capture_reconfigure :: proc(user: rawptr, max_bytes: int, window_ms: i64) {
	st := cast(^Viewer_State)user
	if st == nil { return }
	enqueue_command(st, "capture.config", max_bytes = max_bytes, window_ms = window_ms)
}

viewer_log_clear :: proc(user: rawptr) {
	st := cast(^Viewer_State)user
	if st == nil { return }
	enqueue_command(st, "logs.clear")
}

viewer_open_source :: proc(user: rawptr, file: string, line: i32) {
	st := cast(^Viewer_State)user
	if st == nil { return }
	if dev.open_in_editor(file, int(line)) {
		set_dev_status(st, fmt.tprintf("Opened %s:%d", file, line))
	} else {
		set_dev_status(st, "No editor found (set CHIIB_EDITOR or install code/zed)")
	}
}

viewer_panel_actions :: proc(st: ^Viewer_State) -> inspect.Panel_Actions {
	return inspect.Panel_Actions{
		user                = st,
		pick_set            = viewer_pick_set,
		freeze_set          = viewer_freeze_set,
		capture_set_enabled = viewer_capture_set_enabled,
		capture_clear       = viewer_capture_clear,
		capture_reconfigure = viewer_capture_reconfigure,
		capture_preview_slot = viewer_capture_preview_slot,
		log_clear           = viewer_log_clear,
		open_source         = viewer_open_source,
	}
}

request_connect :: proc(st: ^Viewer_State, host: string, port: int, token: string) {
	st.conn_gen += 1
	set_target(st, host, port, token)
	st.connecting = true
	st.connected = false
	st.poll_in_flight = false
	st.preview_busy = false
	st.ext_in_flight = false
	st.ext_in_flight_id = 0
	st.pick_serial_set = false
	st.inspector.pinned_node = -1
	st.inspector.pinned_key = 0
	st.inspector.pick_armed = false
	st.inspector.frozen = false
	worker_enqueue(&st.worker, Worker_Job{
		kind  = .Connect,
		gen   = st.conn_gen,
		host  = strings.clone(host),
		port  = port,
		token = strings.clone(token),
	})
}

request_disconnect :: proc(st: ^Viewer_State) {
	if st.connected {
		if st.inspector.pick_armed {
			worker_enqueue(&st.worker, Worker_Job{
				kind = .Command, gen = st.conn_gen, method = strings.clone("control.pick_cancel"),
			})
		}
		if st.inspector.frozen {
			worker_enqueue(&st.worker, Worker_Job{
				kind = .Command, gen = st.conn_gen, method = strings.clone("control.unfreeze"),
			})
		}
	}
	st.conn_gen += 1
	st.connected = false
	st.connecting = false
	st.poll_in_flight = false
	st.preview_busy = false
	st.ext_in_flight = false
	viewer_clear_remote_extension(st)
	st.explicit_conn = false
	st.auto_attach = false
	st.selected_sess = -1
	set_target(st, "", 0, "")
	worker_enqueue(&st.worker, Worker_Job{kind = .Disconnect, gen = st.conn_gen})
}

request_poll :: proc(st: ^Viewer_State, now_ms: i64) {
	if st.connected && !st.poll_in_flight {
		st.poll_in_flight = true
		st.last_poll_ms = now_ms
		worker_enqueue(&st.worker, Worker_Job{
			kind       = .Poll,
			gen        = st.conn_gen,
			active_tab = st.inspector.active_tab,
			limit      = 250,
		})
	}
}

force_poll :: proc(st: ^Viewer_State) {
	if st.connected && !st.poll_in_flight {
		st.poll_in_flight = true
		st.last_poll_ms = -1_000_000
		worker_enqueue(&st.worker, Worker_Job{
			kind       = .Poll,
			gen        = st.conn_gen,
			active_tab = st.inspector.active_tab,
			limit      = 250,
		})
	}
}

request_discovery :: proc(st: ^Viewer_State, now_ms: i64) {
	if !st.disc_in_flight {
		st.disc_in_flight = true
		st.last_disc_ms = now_ms
		worker_enqueue(&st.worker, Worker_Job{kind = .Discover})
	}
}

force_discovery :: proc(st: ^Viewer_State) {
	if !st.disc_in_flight {
		st.disc_in_flight = true
		st.last_disc_ms = -1_000_000
		worker_enqueue(&st.worker, Worker_Job{kind = .Discover})
	}
}

apply_discovery :: proc(st: ^Viewer_State, res: ^Worker_Result) {
	dev.targets_destroy(&st.targets)
	st.targets = res.targets
	res.targets = {}
	dev.sessions_destroy(&st.sessions)
	st.sessions = res.sessions
	res.sessions = {}
	if int(st.selected_target) >= len(st.targets) { st.selected_target = 0 }
	if int(st.selected_sess) >= len(st.sessions) { st.selected_sess = -1 }

	// Auto-attach when not pinned to a manual session and not detached.
	if st.auto_attach && !st.explicit_conn && !st.connected && !st.connecting {
		target: dev.Session
		found := false
		if len(st.preferred_sess) > 0 {
			target, found = dev.resolve_session(st.sessions[:], st.preferred_sess, .Remote_Inspect)
		} else {
			for cand, idx in st.sessions {
				if cand.kind == .Remote_Inspect {
					target = cand
					found = true
					st.selected_sess = i32(idx)
					break
				}
			}
		}
		if found {
			for cand, idx in st.sessions {
				if cand.id == target.id {
					st.selected_sess = i32(idx)
					break
				}
			}
			request_connect(st, target.host, target.port, target.token)
			set_preferred_sess(st, "")
		}
	}
	st.disc_in_flight = false
}

apply_worker_results :: proc(st: ^Viewer_State, now_ms: i64) {
	results := make([dynamic]Worker_Result, 0, 8, context.temp_allocator)
	defer delete(results)
	worker_drain(&st.worker, &results)

	for &r in results {
		stale_conn := r.gen != st.conn_gen
		switch r.kind {
		case .Discover:
			apply_discovery(st, &r)

		case .Connect:
			if stale_conn { break }
			st.connecting = false
			st.last_connect_ms = now_ms
			st.connected = r.connected
			if r.connected {
				st.last_poll_ms = -1_000_000
			} else if len(r.error_msg) > 0 {
				set_dev_status(st, r.error_msg)
			}

		case .Disconnect:
			if stale_conn { break }
			st.connected = false
			st.connecting = false
			st.poll_in_flight = false
			st.last_connect_ms = now_ms

		case .Poll:
			if stale_conn { break }
			was_connected := st.connected
			st.poll_in_flight = false
			st.connected = r.connected
			if r.snapshot.ok {
				remote.response_destroy(&st.snapshot)
				st.snapshot = r.snapshot
				r.snapshot = {}
				remote_data_build(&st.data, &st.snapshot)
				apply_remote_snapshot(st)
				// Reset poll backoff after a successful snapshot.
				st.last_poll_ms = now_ms
			}
			if !st.connected {
				st.last_connect_ms = now_ms
				if was_connected {
					set_dev_status(st, (st.explicit_conn || st.auto_attach) ? "Disconnected — reconnecting..." : "Disconnected")
				}
			} else if !was_connected {
				if st.managed_running {
					set_dev_status(st, "Running on desktop (inspector connected)")
				} else {
					set_dev_status(st, "Attached to external app — Detach to run another")
				}
			} else if len(r.error_msg) > 0 {
				set_dev_status(st, r.error_msg)
			}

		case .Command:
			if stale_conn { break }
			if !r.connected {
				st.connected = false
				st.last_connect_ms = now_ms
			}
			if r.has_frozen {
				st.inspector.frozen = r.frozen
				st.snapshot.frozen = r.frozen
			}
			if len(r.error_msg) > 0 { set_dev_status(st, r.error_msg) }

		case .Ext_Call:
			if stale_conn {
				st.ext_in_flight = false
				st.ext_in_flight_id = 0
				break
			}
			st.ext_in_flight = false
			if r.tab_resp.ok && len(r.tab_resp.ext_out) > 0 {
				if adapter := viewer_ext_find(st, r.ext_id); adapter != nil {
					_ = adapter.apply(adapter.user, r.tab_resp.ext_out, context.allocator)
				}
			} else if len(r.error_msg) > 0 {
				set_dev_status(st, r.error_msg)
			}
			st.ext_in_flight_id = 0

		case .Capture_Frame:
			if stale_conn {
				st.preview_busy = false
				break
			}
			st.preview_busy = false
			if r.tab_resp.ok && len(r.tab_resp.capture_rgba) > 0 && st.shell != nil {
				pixels, derr := base64.decode(r.tab_resp.capture_rgba, allocator = context.temp_allocator)
				if derr == nil || pixels != nil {
					_ = viewer_preview_store(st, r.tab_resp.capture_frame_seq, pixels, r.tab_resp.capture_w, r.tab_resp.capture_h)
				}
			}
			if len(r.error_msg) > 0 { set_dev_status(st, r.error_msg) }

		case .Run_App:
			st.run_in_flight = false
			if r.run_ok {
				if r.run_android {
					st.managed_running = false
					st.explicit_conn = false
					st.auto_attach = true
					st.connected = false
					st.connecting = false
					st.poll_in_flight = false
					st.selected_sess = -1
					if r.run_host_port > 0 && len(r.run_target_id) > 0 {
						set_preferred_sess(st, fmt.tprintf("inspect:android:%s:%d", r.run_target_id, r.run_host_port))
						set_dev_status(st, fmt.tprintf("Deployed to Android (forwarded :%d; waiting for inspector...)", r.run_host_port))
					} else {
						set_preferred_sess(st, "")
						set_dev_status(st, "Deployed to Android (waiting for inspector...)")
					}
					request_discovery(st, now_ms)
				} else {
					st.managed_running = true
					st.explicit_conn = false
					st.auto_attach = true
					st.connected = false
					st.connecting = false
					st.poll_in_flight = false
					st.selected_sess = -1
					set_preferred_sess(st, "")
					set_dev_status(st, "Running on desktop (waiting for inspector...)")
					request_discovery(st, now_ms)
				}
			} else if len(r.error_msg) > 0 {
				st.managed_running = false
				set_dev_status(st, r.error_msg)
			}

		case .Stop_App:
			st.stop_in_flight = false
			st.managed_running = false
			st.connected = false
			st.connecting = false
			st.poll_in_flight = false
			st.explicit_conn = false
			st.auto_attach = false
			st.selected_sess = -1
			set_target(st, "", 0, "")
			set_dev_status(st, "Stopped app")
		}
		worker_result_destroy(&r, st.worker.allocator)
	}
}

handle_run_clicked :: proc(st: ^Viewer_State) {
	if st.run_in_flight { return }
	if (st.connected || st.connecting) && !st.managed_running {
		set_dev_status(st, "Attached to an external app — Detach before launching another")
		return
	}
	app_dir := strings.trim_space(string(st.app_input.text[:]))
	if len(app_dir) == 0 {
		set_dev_status(st, "Enter an app directory to run (e.g. examples/mobile_demo)")
		return
	}
	target_id := "desktop"
	target_abi := ""
	if st.selected_target >= 0 && int(st.selected_target) < len(st.targets) {
		target_id = st.targets[st.selected_target].id
		target_abi = st.targets[st.selected_target].abi
	}
	st.run_in_flight = true
	st.conn_gen += 1
	worker_enqueue(&st.worker, Worker_Job{
		kind       = .Run_App,
		app_dir    = strings.clone(app_dir),
		target_id  = strings.clone(target_id),
		target_abi = strings.clone(target_abi),
	})
	set_dev_status(st, fmt.tprintf("Running %s on %s...", app_dir, target_id))
}

handle_stop_clicked :: proc(st: ^Viewer_State) {
	if st.stop_in_flight { return }
	st.stop_in_flight = true
	st.conn_gen += 1
	worker_enqueue(&st.worker, Worker_Job{kind = .Stop_App})
	set_dev_status(st, "Stopping app...")
}

handle_detach_clicked :: proc(st: ^Viewer_State) {
	request_disconnect(st)
	set_dev_status(st, "Detached (select a session or Run an app)")
}

handle_reload_clicked :: proc(st: ^Viewer_State) {
	if s, ok := dev.resolve_session(st.sessions[:], "", .Hot_Host); ok {
		rep, rok := dev.hot_ipc_call(s, "reload", "", "", context.temp_allocator)
		if rok {
			set_dev_status(st, fmt.tprintf("Hot reload: %s", string(rep)))
		} else {
			set_dev_status(st, "Hot reload IPC failed")
		}
		return
	}
	force_discovery(st)
	force_poll(st)
	set_dev_status(st, "Refreshed inspector state (no chiib-hot host active)")
}

build :: proc(ctx: ^ui.Context, state_raw: rawptr) {
	st := cast(^Viewer_State)state_raw
	now_ms := ctx.now_ms
	apply_worker_results(st, now_ms)

	if now_ms - st.last_disc_ms >= 2000 {
		request_discovery(st, now_ms)
	}
	if st.explicit_conn && st.port > 0 && !st.connected && !st.connecting &&
		now_ms - st.last_connect_ms >= 2000 {
		st.last_connect_ms = now_ms
		request_connect(st, len(st.host) > 0 ? st.host : "127.0.0.1", st.port, st.token)
	}
	if st.auto_poll && st.connected && !st.poll_in_flight && now_ms - st.last_poll_ms >= 250 {
		request_poll(st, now_ms)
	}
	ui.wake(ctx, now_ms + 100)

	root := ui.key_from(0, "chiib_inspect")
	if ui.column_scope(ctx, ui.Options{
		key    = root,
		width  = ui.fill(),
		height = ui.fill(),
		bg     = wdg.current_theme(ctx).colors.background,
	}) {
		// Row 1: Dev Launch & Target Bar (Android Studio / Flutter DevTools style).
		if wdg.toolbar_scope(ctx, ui.key(ctx, "dev_bar")) {
			// Target picker
			t_opts := make([]wdg.Combo_Option, len(st.targets), context.temp_allocator)
			for t, i in st.targets {
				t_opts[i] = {label = fmt.tprintf("%s (%s)", t.name, t.id), detail = t.state}
			}
			if ui.row_scope(ctx, ui.Options{width = ui.fixed(ui.dp(ctx, 230)), height = ui.fit()}) {
				t_opts_def := wdg.combo_opts_default()
				t_opts_def.placeholder = "Select target..."
				t_info := wdg.combo(ctx, ui.key(ctx, "target_cb"), t_opts_def, t_opts, {}, &st.target_combo)
				if t_info.changed && t_info.choice.kind == .Option {
					st.selected_target = t_info.choice.index
				}
			}

			// App directory input
			_ = wdg.text_input(ctx, ui.key(ctx, "app_dir"), {width = ui.fixed(ui.dp(ctx, 230))}, {
				placeholder = "examples/mobile_demo",
			}, &st.app_input)

			if st.managed_running {
				if ui.disabled_scope(ctx, st.stop_in_flight) {
					if wdg.button(ctx, ui.key(ctx, "stop_btn"), "Stop", .Danger) {
						handle_stop_clicked(st)
					}
				}
			} else if st.connected || st.connecting {
				if wdg.button(ctx, ui.key(ctx, "detach_btn"), "Detach", .Secondary) {
					handle_detach_clicked(st)
				}
			} else {
				if ui.disabled_scope(ctx, st.run_in_flight) {
					label := st.run_in_flight ? "Starting..." : "Run"
					if wdg.button(ctx, ui.key(ctx, "run_btn"), label, .Primary) {
						handle_run_clicked(st)
					}
				}
			}
			if wdg.button(ctx, ui.key(ctx, "reload_btn"), "Reload") {
				handle_reload_clicked(st)
			}

			ui.box(ctx, ui.Options{width = ui.grow()})

			// Live remote-inspector session picker (chiib-hot hosts use the
			// in-app overlay, not the remote RPC server).
			rem_idx := make([dynamic]int, 0, len(st.sessions), context.temp_allocator)
			for s, i in st.sessions {
				if s.kind == .Remote_Inspect { append(&rem_idx, i) }
			}
			s_opts := make([]wdg.Combo_Option, len(rem_idx), context.temp_allocator)
			for idx, oi in rem_idx {
				s := st.sessions[idx]
				s_opts[oi] = {
					label  = fmt.tprintf("%s (%s :%d)", s.app, s.platform, s.port),
					detail = s.id,
				}
			}
			if ui.row_scope(ctx, ui.Options{width = ui.fixed(ui.dp(ctx, 250)), height = ui.fit()}) {
				s_opts_def := wdg.combo_opts_default()
				s_opts_def.placeholder = "Attach to session..."
				s_info := wdg.combo(ctx, ui.key(ctx, "sess_cb"), s_opts_def, s_opts, {}, &st.sess_combo)
				if s_info.changed && s_info.choice.kind == .Option && s_info.choice.index >= 0 && int(s_info.choice.index) < len(rem_idx) {
					sess_idx := rem_idx[int(s_info.choice.index)]
					sel := st.sessions[sess_idx]
					st.selected_sess = i32(sess_idx)
					st.explicit_conn = true
					st.auto_attach = false
					request_connect(st, sel.host, sel.port, sel.token)
				}
			}
		}

		// Row 2: Inspector Connection & Controls Bar.
		if wdg.toolbar_scope(ctx, ui.key(ctx, "bar")) {
			if ui.row_scope(ctx, ui.Options{width = ui.grow(), height = ui.fit(), clip = .Local}) {
				if st.connected {
					wdg.badge(ctx, "CONNECTED", .Ok)
					wdg.badge(ctx, st.managed_running ? "MANAGED" : "EXTERNAL", st.managed_running ? .Ok : .Info)
					h := st.snapshot.hello
					wdg.text(ctx, fmt.tprintf("%s (%s)  %.0fx%.0f @%.1fx  frame #%d",
						h.app, h.platform, h.width, h.height, h.scale, h.frame_no), .Caption)
				} else if st.connecting {
					wdg.badge(ctx, "CONNECTING...", .Info)
					if st.port > 0 { wdg.text(ctx, fmt.tprintf("%s:%d", st.host, st.port), .Caption) }
				} else {
					wdg.badge(ctx, "DISCONNECTED", .Error)
					if st.port > 0 {
						wdg.text(ctx, fmt.tprintf("%s:%d", st.host, st.port), .Caption)
					} else {
						wdg.text(ctx, "Waiting for live chiib target...", .Caption)
					}
				}
			}
			_ = wdg.toggle(ctx, ui.key(ctx, "auto"), "Auto", &st.auto_poll)
			if wdg.button(ctx, ui.key(ctx, "refresh"), "Refresh") {
				force_discovery(st)
				force_poll(st)
			}
		}

		// Shared inspector workspace (same chrome/tabs/widgets as the overlay).
		if ui.column_scope(ctx, ui.Options{
			key    = ui.key(ctx, "body"),
			width  = ui.fill(),
			height = ui.grow(),
			pad    = ui.dp_pad(ctx, 6),
		}) {
			timings := ui.Pass_Timings_Us{
				build_us   = st.snapshot.profile.timings.build_us,
				measure_us = st.snapshot.profile.timings.measure_us,
				solve_us   = st.snapshot.profile.timings.solve_us,
				emit_us    = st.snapshot.profile.timings.emit_us,
				render_us  = st.snapshot.profile.timings.render_us,
				present_us = st.snapshot.profile.timings.present_us,
			}
			view := inspect.Panel_View{
				tree       = &st.data.tree,
				timings    = timings,
				scale      = st.snapshot.hello.scale > 0 ? st.snapshot.hello.scale : 1.0,
				state      = &st.data.state,
				state_diff = st.data.diff[:],
				state_hint = st.connected ? "No app state registered on target. Register roots with inspect_state_register and pass the Controller to server_poll." : "Disconnected.",
				logs       = st.data.logs[:],
				log_tags   = st.data.log_tags[:],
				input      = st.data.input,
				wake       = ui.Wake_Reason(st.snapshot.input.wake),
				is_replay  = st.inspector.scrub_index >= 0,
				target_frozen = st.snapshot.frozen,
				capture_w  = st.snapshot.hello.width,
				capture_h  = st.snapshot.hello.height,
			}
			inspect.inspect_build_workspace(&st.inspector, ctx, view, viewer_panel_actions(st))
		}

		wdg.status_bar_begin(ctx, ui.key(ctx, "status_bar"))
		status_txt := len(st.dev_status) > 0 ? st.dev_status : "Ready"
		if len(st.dev_status) == 0 && st.connected {
			status_txt = st.managed_running ? "Running on desktop (connected)" : "Attached to external app — Detach to launch another"
		}
		wdg.text(ctx, status_txt, .Caption, {width = ui.fill(), wrap = .None, ellipsize = true})
		wdg.status_bar_end(ctx)
	}
}

viewer_release_target_controls :: proc(st: ^Viewer_State) {
	if st == nil || !st.connected || st.port <= 0 { return }
	if !st.inspector.pick_armed && !st.inspector.frozen { return }
	sess := dev.Session{
		kind = .Remote_Inspect,
		host = len(st.host) > 0 ? st.host : "127.0.0.1",
		port = st.port,
		token = st.token,
	}
	if st.inspector.pick_armed {
		_, _ = dev.remote_rpc_call(sess, {method = "control.pick_cancel"}, context.temp_allocator)
	}
	if st.inspector.frozen {
		_, _ = dev.remote_rpc_call(sess, {method = "control.unfreeze"}, context.temp_allocator)
	}
}

main :: proc() {
	host := "127.0.0.1"
	port := 0
	token := ""
	app_init := ""
	pref_sess := ""
	explicit := false

	args := os.args[1:]
	for i := 0; i < len(args); i += 1 {
		switch args[i] {
		case "-h", "--help":
			fmt.println("chiib-inspect [--app <dir>] [--session <id>] [--host <h> --port <p> --token <t>] [--backend auto|vulkan|software]")
			return
		case "-v", "--version":
			fmt.printf("chiib-inspect %s\n", dev.CHIIB_VERSION)
			return
		case "--host":
			if i + 1 < len(args) { i += 1; host = args[i]; explicit = true }
		case "--port":
			if i + 1 < len(args) { i += 1; if v, ok := strconv.parse_int(args[i]); ok { port = v; explicit = true } }
		case "--token":
			if i + 1 < len(args) { i += 1; token = args[i]; explicit = true }
		case "--app":
			if i + 1 < len(args) { i += 1; app_init = args[i] }
		case "--session":
			if i + 1 < len(args) { i += 1; pref_sess = args[i] }
		}
	}

	// Auto-populate app_init from chiib.json when --app was not provided.
	if len(app_init) == 0 {
		if mp, pdir, found := dev.find_manifest("", context.temp_allocator); found {
			if m, mok := dev.load_manifest(mp, context.temp_allocator); mok {
				entry := len(m.entry) > 0 ? m.entry : "src"
				app_init = fmt.tprintf("%s/%s", pdir, entry)
			}
		}
		if len(app_init) == 0 { app_init = "examples/mobile_demo" }
	}

	st := Viewer_State{
		explicit_conn  = explicit,
		auto_attach    = !explicit,
		preferred_sess = strings.clone(pref_sess),
		auto_poll      = true,
		selected_sess  = -1,
		last_poll_ms   = -1_000_000,
		last_disc_ms   = -1_000_000,
	}
	append(&st.app_input.text, ..transmute([]u8)app_init)
	remote_data_init(&st.data, context.allocator)
	viewer_init_ext_adapters(&st)
	defer viewer_destroy(&st)
	worker_start(&st.worker, context.allocator)
	if explicit && port > 0 {
		request_connect(&st, len(host) > 0 ? host : "127.0.0.1", port, token)
	}
	force_discovery(&st)

	font_path := ""
	if env := os.get_env_alloc("CHIIB_FONT", context.allocator); env != "" { font_path = env }
	pref, ok_pref := sh.backend_from_args(os.args)
	if !ok_pref {
		fmt.eprintln("chiib-inspect: invalid --backend (expected auto|vulkan|software)")
		os.exit(1)
	}
	s: sh.Shell
	if err := sh.shell_init_with_config(&s, context.allocator, font_path, sh.Shell_Config{backend = pref}); err != .None {
		fmt.eprintf("chiib-inspect: shell init failed (%v)\n", err)
		os.exit(1)
	}
	defer sh.shell_deinit(&s)
	st.shell = &s
	defer viewer_release_previews(&st)
	inspect.inspect_init(&st.inspector, allocator = context.allocator)
	st.inspector.shell = &s
	defer inspect.inspect_destroy(&st.inspector)
	if err := sh.open_window(&s, "chiib DevTools Companion", "chiib-inspect", 1240, 780); err != .None {
		fmt.eprintf("chiib-inspect: window failed (%v)\n", err)
		os.exit(1)
	}
	if err := sh.run(&s, build, &st); err != .None {
		fmt.eprintf("chiib-inspect: run failed (%v)\n", err)
		os.exit(1)
	}
	viewer_release_target_controls(&st)
}
