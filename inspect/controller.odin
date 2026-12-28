package inspect

// Inspector controller, configurable hotkeys, shell Frame_Hook integration,
// playback pacing, and public state-visualization registration API.

import "base:runtime"
import "core:mem"
import ui "chiib:ui"
import r "chiib:render"
import wdg "chiib:widgets"
import sh "chiib:shell"

Inspector_Position :: enum u8 {
	Right,  // default
	Bottom,
	Left,
}

Inspector_Panel_Config :: struct {
	position: Inspector_Position, // zero = .Right
	size:     ui.Px,              // side width (0 = default ~420dp) or bottom height (0 = default ~380dp)
	margin:   ui.Px,              // 0 = flush to edge
}

Hotkey :: struct {
	chord:    ui.Chord_Spec,
	disabled: bool,
}

// Inspector_Hotkeys configures optional global key chords for the overlay.
// In dev builds (`CHIIB_INSPECT=true`) an unset chord uses the defaults (F12
// toggle, Ctrl+Shift+C pick, Ctrl+Shift+F freeze); set `disabled = true` to opt
// out. Release builds leave unset chords unbound.
Inspector_Hotkeys :: struct {
	toggle_inspector: Hotkey,
	toggle_pick:      Hotkey,
	toggle_freeze:    Hotkey,
	toggle_capture:   Hotkey,
}

Inspector_Tab :: enum i32 {
	Tree    = 0,
	Details = 1,
	Profile = 2,
	Input   = 3,
	State   = 4,
	Logs    = 5,
	Capture = 6,
}

@(private = "file")
HOTKEY_ACTION_TOGGLE_INSPECTOR :: u32(1)
@(private = "file")
HOTKEY_ACTION_TOGGLE_PICK      :: u32(2)
@(private = "file")
HOTKEY_ACTION_TOGGLE_FREEZE    :: u32(3)
@(private = "file")
HOTKEY_ACTION_TOGGLE_CAPTURE   :: u32(4)

// Controller owns the inspector's separate overlay ui.Context, capture ring,
// state-visualization registry, panel configuration, and UI state.
Controller :: struct {
	allocator:       mem.Allocator,
	shell:           ^sh.Shell,
	attached:        bool,
	open:            bool,
	collapsed:       bool,
	settings_open:   bool,
	frozen:          bool,
	pick_armed:      bool,
	include_layout:  bool,
	active_tab:      i32,
	panel_cfg:       Inspector_Panel_Config,
	hotkeys_cfg:     Inspector_Hotkeys,
	shell_hotkeys:   [4]sh.Shell_Hotkey,
	shell_hk_len:    int,

	// Separate overlay ui.Context (initialized lazily when attached/opened):
	overlay_ctx:     ui.Context,
	overlay_inited:  bool,
	overlay_dirty:   bool,

	// Node picking & tree selection:
	hover_node:      i32,
	tree_hover_node: i32,
	pinned_node:     i32,
	pinned_key:      u64,
	pick_serial:     u64, // increments on each completed pick (local or remote)
	last_wake:       ui.Wake_Reason,

	// Optional per-step UI-thread callback (remote inspector polling while
	// the app frame is frozen/parked).
	tick_cb:         proc(ctx: ^ui.Context, user: rawptr),
	tick_user:       rawptr,

	// Capture, playback & decoded scrub frame:
	capture:            Frame_Capture,
	scrub_index:        i32, // -1 = live; >= 0 = scrubbed slot index
	decoded:            Decoded_Frame,
	decoded_slot:       i32, // which slot is currently decoded in `decoded` (-1 = none)
	hover_decoded:       Decoded_Frame,
	hover_decoded_slot:  i32, // which slot is decoded in `hover_decoded` (-1 = none)
	hover_timeline_slot: i32, // which slot is currently hovered on the timeline (-1 = none)
	playing:            bool,
	was_playing:        bool,
	play_speed:         f32, // 0.25, 0.5, 1.0
	play_accum_ms:      f64,
	last_step_ms:       i64,

	// State visualization & diff:
	state_reg:       State_Registry,
	live_state:      State_Snapshot,
	prev_state:      State_Snapshot,
	state_diff:      [dynamic]State_Diff_Kind,

	// Panel widget states:
	tree_state:          wdg.Tree_State,
	tree_expanded:       [dynamic]i32,
	tree_search:         wdg.Text_Input_State,
	tree_reveal_pending: bool,
	flame_state:     wdg.Flame_Graph_State,
	flame_filter:    wdg.Text_Input_State,
	selected_span:   i32,
	profile_scroll:  ui.Scroll_State,
	state_tree_st:   wdg.Tree_State,
	state_expanded:  [dynamic]i32,
	log_state:       wdg.Log_View_State,
	log_filter:      wdg.Log_Filter_State,
	log_ring:        Log_Ring,
	log_ring_external: ^Log_Ring, // optional shared ring (e.g. chiib:logging app service)
	logs:            []wdg.Log_Line, // optional caller-supplied log slice (overrides log_ring when non-empty)
	remote_active:   bool, // remote.Server is attached (keeps instrumentation enabled)
	log_tags:        []string,
	extensions:      [dynamic]Extension,
	timeline_state:   Timeline_State,
	capture_scroll:   ui.Scroll_State,
	settings_scroll:  ui.Scroll_State,
	settings_section: i32, // 0 = All, 1 = General, 2 = Capture, 3+ = extensions
	thumb_preview:    Thumb_Preview_Cache,
	tooltip_state:   wdg.Tooltip_State,
	tip_pending:     wdg.Tip,
	has_tip_pending: bool,
}

inspect_init :: proc(
	ctrl: ^Controller,
	capture_cfg: Capture_Config = {},
	panel_cfg: Inspector_Panel_Config = {},
	hotkeys: Inspector_Hotkeys = {},
	allocator := context.allocator,
) {
	ctrl.allocator = allocator
	ctrl.include_layout = true
	ctrl.hover_node = -1
	ctrl.tree_hover_node = -1
	ctrl.pinned_node = -1
	ctrl.scrub_index = -1
	ctrl.decoded_slot = -1
	ctrl.hover_decoded_slot = -1
	ctrl.hover_timeline_slot = -1
	ctrl.selected_span = -1
	ctrl.play_speed = 1.0
	ctrl.panel_cfg = panel_cfg
	ctrl.hotkeys_cfg = hotkeys
	ctrl.thumb_preview.allocator = allocator
	capture_init(&ctrl.capture, capture_cfg, allocator)
	state_registry_init(&ctrl.state_reg, allocator)
	log_ring_init(&ctrl.log_ring, DEFAULT_LOG_RING_CAP, allocator)
	ctrl.extensions = make([dynamic]Extension, 0, 4, allocator)
	wdg.log_view_state_init(&ctrl.log_state)
	wdg.log_filter_state_init(&ctrl.log_filter)
	resolve_hotkeys(ctrl)
}

inspect_destroy :: proc(ctrl: ^Controller) {
	if ctrl == nil { return }
	thumb_preview_destroy(&ctrl.thumb_preview, ctrl.shell)
	inspect_detach(ctrl)
	for &ext in ctrl.extensions {
		if ext.on_destroy != nil {
			ext.on_destroy(ext.user)
		}
	}
	delete(ctrl.extensions)
	log_ring_destroy(&ctrl.log_ring)
	if ctrl.overlay_inited {
		ui.destroy_context(&ctrl.overlay_ctx)
		ctrl.overlay_inited = false
	}
	capture_destroy(&ctrl.capture)
	decoded_frame_destroy(&ctrl.decoded)
	decoded_frame_destroy(&ctrl.hover_decoded)
	state_registry_destroy(&ctrl.state_reg)
	state_snapshot_destroy(&ctrl.live_state)
	state_snapshot_destroy(&ctrl.prev_state)
	delete(ctrl.state_diff)
	wdg.tree_state_destroy(&ctrl.tree_state)
	delete(ctrl.tree_expanded)
	delete(ctrl.tree_search.text)
	delete(ctrl.flame_filter.text)
	wdg.tree_state_destroy(&ctrl.state_tree_st)
	delete(ctrl.state_expanded)
	wdg.log_view_state_destroy(&ctrl.log_state)
	wdg.log_filter_state_destroy(&ctrl.log_filter)
	wdg.tooltip_destroy(&ctrl.tooltip_state)
	ctrl^ = {}
}

@(private = "package")
resolve_hotkeys :: proc(ctrl: ^Controller) {
	ctrl.shell_hk_len = 0
	add :: proc(ctrl: ^Controller, hk: Hotkey, action: u32) {
		if hk.disabled { return }
		ch := hk.chord
		if ch.code == .Unknown && ch.base == 0 { return }
		if ctrl.shell_hk_len < len(ctrl.shell_hotkeys) {
			ctrl.shell_hotkeys[ctrl.shell_hk_len] = sh.Shell_Hotkey{chord = ch, action = action}
			ctrl.shell_hk_len += 1
		}
	}
	// Explicit chords work in any build. Unset chords get dev defaults only
	// when CHIIB_INSPECT is enabled; a caller can disable defaults per chord.
	when ui.CHIIB_INSPECT {
		if !ctrl.hotkeys_cfg.toggle_inspector.disabled {
			hk := ctrl.hotkeys_cfg.toggle_inspector
			if hk.chord.code == .Unknown && hk.chord.base == 0 {
				hk.chord = ui.Chord_Spec{code = .F12, exact_mods = true}
			}
			add(ctrl, hk, HOTKEY_ACTION_TOGGLE_INSPECTOR)
		}
		if !ctrl.hotkeys_cfg.toggle_pick.disabled {
			hk := ctrl.hotkeys_cfg.toggle_pick
			if hk.chord.code == .Unknown && hk.chord.base == 0 {
				hk.chord = ui.Chord_Spec{base = 'c', mods = ui.Mods_Ctrl | ui.Mods_Shift, exact_mods = true}
			}
			add(ctrl, hk, HOTKEY_ACTION_TOGGLE_PICK)
		}
		if !ctrl.hotkeys_cfg.toggle_freeze.disabled {
			hk := ctrl.hotkeys_cfg.toggle_freeze
			if hk.chord.code == .Unknown && hk.chord.base == 0 {
				hk.chord = ui.Chord_Spec{base = 'f', mods = ui.Mods_Ctrl | ui.Mods_Shift, exact_mods = true}
			}
			add(ctrl, hk, HOTKEY_ACTION_TOGGLE_FREEZE)
		}
	} else {
		add(ctrl, ctrl.hotkeys_cfg.toggle_inspector, HOTKEY_ACTION_TOGGLE_INSPECTOR)
		add(ctrl, ctrl.hotkeys_cfg.toggle_pick, HOTKEY_ACTION_TOGGLE_PICK)
		add(ctrl, ctrl.hotkeys_cfg.toggle_freeze, HOTKEY_ACTION_TOGGLE_FREEZE)
	}
	add(ctrl, ctrl.hotkeys_cfg.toggle_capture, HOTKEY_ACTION_TOGGLE_CAPTURE)
}

// inspect_set_tick_callback registers a UI-thread callback invoked once per
// shell step while a host is attached, including frozen/skipped frames.
inspect_set_tick_callback :: proc(
	ctrl: ^Controller,
	cb: proc(ctx: ^ui.Context, user: rawptr),
	user: rawptr = nil,
) {
	if ctrl == nil { return }
	ctrl.tick_cb = cb
	ctrl.tick_user = user
}

// inspect_bind_shell attaches `ctrl` to a shell without installing a
// Frame_Hook (chiib:app composes hooks and owns the shell hook).
@(private = "package")
inspect_bind_shell :: proc(ctrl: ^Controller, s: ^sh.Shell) {
	if ctrl == nil || s == nil { return }
	ctrl.shell = s
	ctrl.attached = true
	if !ctrl.overlay_inited {
		sh.shell_init_overlay_context(s, &ctrl.overlay_ctx)
		ctrl.overlay_inited = true
	}
}

// inspect_attach registers `ctrl` with `s` via the public shell.Frame_Hook seam.
inspect_attach :: proc(ctrl: ^Controller, s: ^sh.Shell) {
	if ctrl == nil || s == nil { return }
	inspect_bind_shell(ctrl, s)
	sh.shell_set_frame_hook(s, sh.Frame_Hook{
		overlay = sh.Overlay_Hook{
			get_ctx     = hook_get_ctx,
			frozen      = hook_frozen,
			pick_armed  = hook_pick_armed,
			build       = hook_overlay_build,
			replay_cmds = hook_replay_cmds,
			wants_frame = hook_wants_frame,
		},
		on_frame_start = hook_on_frame_start,
		on_frame       = hook_on_frame,
		on_tick        = hook_on_tick,
		hotkeys        = ctrl.shell_hotkeys[:ctrl.shell_hk_len],
		on_hotkey      = hook_on_hotkey,
		user           = ctrl,
	})
}

inspect_detach :: proc(ctrl: ^Controller) {
	if ctrl == nil || !ctrl.attached { return }
	thumb_preview_destroy(&ctrl.thumb_preview, ctrl.shell)
	if ctrl.shell != nil && ctrl.shell.frame_hook.user == rawptr(ctrl) {
		sh.shell_set_frame_hook(ctrl.shell, {})
	}
	ctrl.shell = nil
	ctrl.attached = false
}

// inspect_set_remote_active marks that a remote Server is attached so frame
// instrumentation stays enabled while the overlay is closed.
inspect_set_remote_active :: proc(ctrl: ^Controller, active: bool) {
	if ctrl == nil { return }
	ctrl.remote_active = active
}

// inspect_controller_frame_hook returns the shell overlay hook provided by
// `ctrl` (for chiib:app.set_overlay composition).
@(private = "package")
inspect_controller_overlay_hook :: proc() -> sh.Overlay_Hook {
	return sh.Overlay_Hook{
		get_ctx     = hook_get_ctx,
		frozen      = hook_frozen,
		pick_armed  = hook_pick_armed,
		build       = hook_overlay_build,
		replay_cmds = hook_replay_cmds,
		wants_frame = hook_wants_frame,
	}
}

@(private = "package")
controller_tip_hover :: proc(ctrl: ^Controller, anchor_key: u64, text: string, side: wdg.Menu_Side = .Below) {
	if ctrl == nil || anchor_key == 0 || len(text) == 0 { return }
	ctrl.tip_pending = wdg.Tip{
		at   = wdg.Menu_At{anchor = anchor_key, side = side, align = .Start},
		text = text,
	}
	ctrl.has_tip_pending = true
}

@(private = "package")
controller_mark_dirty :: proc(ctrl: ^Controller) {
	if ctrl == nil { return }
	ctrl.overlay_dirty = true
	if ctrl.shell != nil {
		sh.shell_mark_all_dirty(ctrl.shell)
	}
}

inspect_set_panel_config :: proc(ctrl: ^Controller, cfg: Inspector_Panel_Config) {
	if ctrl == nil { return }
	ctrl.panel_cfg = cfg
	ctrl.overlay_dirty = true
}

inspect_set_capture_enabled :: proc(ctrl: ^Controller, enabled: bool) {
	if ctrl == nil { return }
	capture_set_enabled(&ctrl.capture, enabled)
	controller_mark_dirty(ctrl)
}

inspect_set_logs :: proc(ctrl: ^Controller, lines: []wdg.Log_Line, tags: []string = nil) {
	if ctrl == nil { return }
	ctrl.logs = lines
	ctrl.log_tags = tags
}

// --- Public state visualization wrappers on Controller ----------------------

inspect_state_register :: proc(ctrl: ^Controller, name: string, ptr: ^$T) -> State_Handle {
	if ctrl == nil { return 0 }
	return registry_register_root(&ctrl.state_reg, name, ptr)
}

inspect_state_register_raw :: proc(ctrl: ^Controller, name: string, ptr: rawptr, ti: ^runtime.Type_Info) -> State_Handle {
	if ctrl == nil { return 0 }
	return registry_register_root_raw(&ctrl.state_reg, name, ptr, ti)
}

inspect_state_unregister :: proc(ctrl: ^Controller, handle: State_Handle) {
	if ctrl == nil { return }
	registry_unregister_root(&ctrl.state_reg, handle)
}

inspect_type_omit :: proc(ctrl: ^Controller, $T: typeid, fields: []string) {
	if ctrl == nil { return }
	registry_type_omit(&ctrl.state_reg, T, fields)
}

inspect_type_only :: proc(ctrl: ^Controller, $T: typeid, fields: []string) {
	if ctrl == nil { return }
	registry_type_only(&ctrl.state_reg, T, fields)
}

inspect_type_field_fmt :: proc(ctrl: ^Controller, $T: typeid, field: string, f: State_Field_Fmt) {
	if ctrl == nil { return }
	registry_type_field_fmt(&ctrl.state_reg, T, field, f)
}

inspect_type_view_fmt :: proc(ctrl: ^Controller, $T: typeid, f: State_Field_Fmt) {
	if ctrl == nil { return }
	registry_type_view_fmt(&ctrl.state_reg, T, f)
}

inspect_type_view :: proc(
	ctrl: ^Controller,
	$T: typeid,
	fn: proc(w: ^State_Writer, val: ^T, user: rawptr),
	user: rawptr = nil,
	is_dll := false,
) {
	if ctrl == nil { return }
	registry_type_view(&ctrl.state_reg, T, fn, user, is_dll)
}

inspect_clear_dll_views :: proc(ctrl: ^Controller) {
	if ctrl == nil { return }
	state_registry_clear_dll_views(&ctrl.state_reg)
}

// --- Shell Frame_Hook callbacks ---------------------------------------------

@(private = "package")
hook_get_ctx :: proc(s: ^sh.Shell, key: sh.Window_Key, user: rawptr) -> ^ui.Context {
	_ = s; _ = key
	ctrl := cast(^Controller)user
	if ctrl == nil || !ctrl.overlay_inited { return nil }
	// A hidden controller still owns an overlay context while armed for a
	// remote pick so target pointer events can be intercepted without drawing
	// the overlay panel.
	if ctrl.open || ctrl.pick_armed { return &ctrl.overlay_ctx }
	return nil
}

@(private = "package")
hook_frozen :: proc(s: ^sh.Shell, key: sh.Window_Key, user: rawptr) -> bool {
	_ = s; _ = key
	ctrl := cast(^Controller)user
	return ctrl != nil && (ctrl.frozen || ctrl.scrub_index >= 0)
}

@(private = "package")
hook_pick_armed :: proc(s: ^sh.Shell, key: sh.Window_Key, user: rawptr) -> bool {
	_ = s; _ = key
	ctrl := cast(^Controller)user
	return ctrl != nil && ctrl.pick_armed
}

@(private = "package")
hook_replay_cmds :: proc(s: ^sh.Shell, key: sh.Window_Key, user: rawptr) -> ^r.CmdList {
	_ = s; _ = key
	ctrl := cast(^Controller)user
	if ctrl == nil || !ctrl.open { return nil }
	if ctrl.scrub_index >= 0 && ctrl.decoded_slot == ctrl.scrub_index {
		return &ctrl.decoded.cmds
	}
	return nil
}

@(private = "package")
hook_wants_frame :: proc(s: ^sh.Shell, key: sh.Window_Key, now_ms: i64, user: rawptr) -> bool {
	_ = s; _ = key; _ = now_ms
	ctrl := cast(^Controller)user
	if ctrl == nil || !ctrl.open { return false }
	return ctrl.overlay_dirty || ctrl.playing
}

// controller_step_playback advances `ctrl.scrub_index` while `ctrl.playing` is
// active, paced by recorded slot timestamps scaled by `ctrl.play_speed`.
@(private = "package")
controller_step_playback :: proc(ctrl: ^Controller, now_ms: i64) {
	if ctrl == nil || !ctrl.playing {
		if ctrl != nil {
			ctrl.last_step_ms = now_ms
			ctrl.play_accum_ms = 0
		}
		return
	}
	n := i32(len(ctrl.capture.slots))
	if n == 0 {
		ctrl.playing = false
		return
	}
	if ctrl.scrub_index < 0 || ctrl.scrub_index >= n {
		ctrl.scrub_index = 0
		ctrl.last_step_ms = now_ms
		ctrl.play_accum_ms = 0
		return
	}
	if ctrl.last_step_ms == 0 || now_ms < ctrl.last_step_ms {
		ctrl.last_step_ms = now_ms
		return
	}
	dt := min(now_ms - ctrl.last_step_ms, 100)
	ctrl.last_step_ms = now_ms
	speed := ctrl.play_speed > 0 ? ctrl.play_speed : 1.0
	ctrl.play_accum_ms += f64(dt) * f64(speed)
	for ctrl.scrub_index + 1 < n {
		cur_t := ctrl.capture.slots[ctrl.scrub_index].now_ms
		nxt_t := ctrl.capture.slots[ctrl.scrub_index + 1].now_ms
		step_ms := f64(clamp(nxt_t - cur_t, 16, 250))
		if ctrl.play_accum_ms < step_ms { break }
		ctrl.play_accum_ms -= step_ms
		ctrl.scrub_index += 1
	}
	if ctrl.scrub_index >= n - 1 {
		ctrl.playing = false
		ctrl.play_accum_ms = 0
	}
}

@(private = "package")
hook_on_hotkey :: proc(s: ^sh.Shell, key: sh.Window_Key, action: u32, user: rawptr) {
	_ = s; _ = key
	ctrl := cast(^Controller)user
	if ctrl == nil { return }
	switch action {
	case HOTKEY_ACTION_TOGGLE_INSPECTOR:
		ctrl.open = !ctrl.open
		if !ctrl.open {
			ctrl.frozen = false
			ctrl.pick_armed = false
			ctrl.hover_node = -1
			ctrl.tree_hover_node = -1
			ctrl.scrub_index = -1
			ctrl.playing = false
		}
		ctrl.overlay_dirty = true
	case HOTKEY_ACTION_TOGGLE_PICK:
		ctrl.open = true
		ctrl.pick_armed = !ctrl.pick_armed
		if !ctrl.pick_armed { ctrl.hover_node = -1 }
		ctrl.overlay_dirty = true
	case HOTKEY_ACTION_TOGGLE_FREEZE:
		ctrl.open = true
		ctrl.frozen = !ctrl.frozen
		if !ctrl.frozen {
			ctrl.scrub_index = -1
			ctrl.playing = false
		}
		ctrl.overlay_dirty = true
	case HOTKEY_ACTION_TOGGLE_CAPTURE:
		capture_set_enabled(&ctrl.capture, !ctrl.capture.enabled)
		ctrl.overlay_dirty = true
	}
}

@(private = "package")
hook_on_tick :: proc(s: ^sh.Shell, key: sh.Window_Key, ctx: ^ui.Context, now_ms: i64, user: rawptr) {
	_ = s; _ = key; _ = now_ms
	ctrl := cast(^Controller)user
	if ctrl != nil && ctrl.tick_cb != nil {
		ctrl.tick_cb(ctx, ctrl.tick_user)
	}
}

@(private = "package")
hook_on_frame_start :: proc(s: ^sh.Shell, key: sh.Window_Key, ctx: ^ui.Context, frame_seq: u64, now_ms: i64, user: rawptr) {
	ctrl := cast(^Controller)user
	if ctrl == nil { return }
	// Keep instrumentation flags synced with active inspector/capture/remote host.
	remote_on := ctrl.remote_active || ctrl.tick_cb != nil || ctrl.frozen
	ctx.inspect_enabled = ctrl.open || ctrl.capture.enabled || remote_on
	ctx.profile_enabled = ctrl.open || ctrl.capture.enabled || remote_on
	if ctrl.capture.enabled {
		capture_snapshot_early_events(&ctrl.capture, ctx)
		if capture_should_request_thumb(&ctrl.capture, now_ms) {
			sh.shell_thumb_request(s, key, frame_seq, ctrl.capture.cfg.thumbs.max_side_px)
		}
	}
}

@(private = "package")
hook_on_frame :: proc(s: ^sh.Shell, key: sh.Window_Key, obs: sh.Frame_Observation, user: rawptr) {
	ctrl := cast(^Controller)user
	if ctrl == nil { return }
	ctrl.last_wake = obs.wake
	// Harvest any completed pre-overlay thumbnails.
	for {
		ready, ok := sh.shell_thumb_poll(s, key)
		if !ok { break }
		_ = capture_attach_thumb(&ctrl.capture, ready)
	}
	// Capture state snapshot when capture is active or State tab is open.
	if ctrl.capture.enabled || (ctrl.open && Inspector_Tab(ctrl.active_tab) == .State) {
		state_snapshot_copy(&ctrl.prev_state, &ctrl.live_state)
		state_capture_all(&ctrl.state_reg, &ctrl.live_state)
		state_snapshot_diff(&ctrl.live_state, &ctrl.prev_state, &ctrl.state_diff)
	}
	if ctrl.capture.enabled {
		_ = capture_push(&ctrl.capture, obs, &ctrl.live_state, s.sw_alpha_reset_gen, s.sw_color_reset_gen)
	}
}

@(private = "package")
hook_overlay_build :: proc(s: ^sh.Shell, key: sh.Window_Key, overlay_ctx: ^ui.Context, app_ctx: ^ui.Context, user: rawptr) {
	_ = s; _ = key
	ctrl := cast(^Controller)user
	if ctrl == nil { return }
	if !ctrl.open {
		// Hidden remote pick gate: the shell routes the next pointer press here
		// (the app receives only a Pointer_Left notification). Resolve it
		// against the last completed frame and disarm.
		if ctrl.pick_armed {
			tr: ^ui.Frame_Tree = nil
			if app_ctx != nil {
				tr = ui.cur_tree(app_ctx)
				// During an app build the current tree is mid-declaration; the
				// previous buffer is the last completed frame.
				if app_ctx.in_frame { tr = ui.prev_tree(app_ctx) }
			}
			hit := false
			for ev in overlay_ctx.events {
				if ev.kind == .Press {
					idx := ui.inspect_hit_pick(tr, ev.pos, ctrl.include_layout)
					if idx >= 0 && tr != nil && int(idx) < len(tr.nodes) {
						ctrl.pinned_node = idx
						ctrl.pinned_key = tr.nodes[idx].key
						hit = true
					} else {
						ctrl.pinned_node = -1
						ctrl.pinned_key = 0
					}
					ctrl.pick_armed = false
					ctrl.hover_node = -1
					ctrl.overlay_dirty = true
					break
				}
			}
			if !ctrl.pick_armed {
				// Consume all events routed to the hidden pick gate so they cannot
				// leak into a later overlay open.
				for _, ei in overlay_ctx.events {
					overlay_ctx.events[ei].consumed = true
				}
				_ = hit
				ctrl.pick_serial += 1
			}
		}
		return
	}
	ctrl.overlay_dirty = false
	inspector_build_overlay(ctrl, overlay_ctx, app_ctx)
}
