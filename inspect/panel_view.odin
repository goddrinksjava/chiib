package inspect

// Shared inspector panel view model and action hooks.
//
// The overlay (local target context) and the DevTools Companion (remote
// snapshots) render the same panel tabs through Panel_View. Callbacks in
// Panel_Actions let the remote host forward pick/freeze/capture/log-clear
// controls to the target; nil callbacks perform local Controller mutations.

import ui "chiib:ui"
import wdg "chiib:widgets"

// Panel_Mode selects overlay chrome (floating, closable, dockable) vs the
// companion workspace chrome (full-area inspector panel).
Panel_Mode :: enum u8 {
	Overlay,
	Workspace,
}

// Panel_Input is the per-frame input/focus snapshot used by the Input tab.
Panel_Input :: struct {
	mods:            u32,
	mouse:           ui.Vec2,
	cursor_shape:    ui.Cursor_Shape,
	grab_active:     bool,
	pointer_locked:  bool,
	focus_id:        u64,
	focus_id_prev:   u64,
	claimant_key:    u64,
	claimant_seq:    u32,
}

// Panel_View is the frame snapshot consumed by the shared tab renderers.
// Strings/snapshots are borrowed for the duration of the build call.
Panel_View :: struct {
	tree:          ^ui.Frame_Tree,
	timings:       ui.Pass_Timings_Us,
	scale:         f32,
	state:         ^State_Snapshot,
	state_diff:    []State_Diff_Kind,
	state_hint:    string,
	logs:          []wdg.Log_Line,
	log_tags:      []string,
	log_ring:      ^Log_Ring,
	input:         Panel_Input,
	wake:          ui.Wake_Reason,
	is_replay:     bool,
	target_frozen: bool,
	capture_w:     f32,
	capture_h:     f32,
}

// Panel_Actions forwards user actions to a remote host. Unset callbacks use
// local Controller behavior.
Panel_Actions :: struct {
	user:                rawptr,
	pick_set:            proc(user: rawptr, armed: bool),
	freeze_set:          proc(user: rawptr, frozen: bool),
	capture_set_enabled: proc(user: rawptr, enabled: bool),
	capture_clear:       proc(user: rawptr),
	capture_reconfigure: proc(user: rawptr, max_bytes: int, window_ms: i64),
	capture_preview_slot: proc(user: rawptr, slot: i32) -> (tex: ui.Texture_Id, tw: i32, th: i32, ok: bool),
	log_clear:           proc(user: rawptr),
	open_source:         proc(user: rawptr, file: string, line: i32),
	close:               proc(user: rawptr),
}

@(private = "package")
panel_action_pick :: proc(ctrl: ^Controller, armed: bool, actions: Panel_Actions) {
	ctrl.pick_armed = armed
	if !armed {
		ctrl.hover_node = -1
	}
	ctrl.overlay_dirty = true
	if actions.pick_set != nil {
		actions.pick_set(actions.user, armed)
	}
}

@(private = "package")
panel_action_freeze :: proc(ctrl: ^Controller, frozen: bool, actions: Panel_Actions) {
	ctrl.frozen = frozen
	if !frozen {
		ctrl.scrub_index = -1
		ctrl.playing = false
	}
	ctrl.overlay_dirty = true
	if actions.freeze_set != nil {
		actions.freeze_set(actions.user, frozen)
	}
}

@(private = "package")
panel_action_capture_enabled :: proc(ctrl: ^Controller, enabled: bool, actions: Panel_Actions) {
	ctrl.capture.enabled = enabled
	ctrl.overlay_dirty = true
	if actions.capture_set_enabled != nil {
		actions.capture_set_enabled(actions.user, enabled)
	} else {
		capture_set_enabled(&ctrl.capture, enabled)
		controller_mark_dirty(ctrl)
	}
}

@(private = "package")
panel_action_capture_clear :: proc(ctrl: ^Controller, actions: Panel_Actions) {
	capture_clear(&ctrl.capture)
	ctrl.scrub_index = -1
	ctrl.decoded_slot = -1
	ctrl.hover_decoded_slot = -1
	ctrl.hover_timeline_slot = -1
	ctrl.playing = false
	thumb_preview_invalidate(&ctrl.thumb_preview)
	ctrl.overlay_dirty = true
	if actions.capture_clear != nil {
		actions.capture_clear(actions.user)
	} else {
		controller_mark_dirty(ctrl)
	}
}

@(private = "package")
panel_action_capture_reconfigure :: proc(ctrl: ^Controller, max_bytes: int, window_ms: i64, actions: Panel_Actions) {
	capture_reconfigure(&ctrl.capture, max_bytes, window_ms)
	ctrl.overlay_dirty = true
	if actions.capture_reconfigure != nil {
		actions.capture_reconfigure(actions.user, max_bytes, window_ms)
	} else {
		controller_mark_dirty(ctrl)
	}
}

// panel_view_from_context builds the local overlay snapshot from app_ctx.
panel_view_from_context :: proc(
	ctrl: ^Controller,
	app_ctx: ^ui.Context,
	tree: ^ui.Frame_Tree,
	timings: ui.Pass_Timings_Us,
	state: ^State_Snapshot,
	is_replay: bool,
) -> Panel_View {
	v: Panel_View
	v.tree = tree
	v.timings = timings
	v.scale = app_ctx != nil ? app_ctx.scale : 1.0
	v.state = state
	v.state_diff = ctrl != nil ? ctrl.state_diff[:] : nil
	v.logs = ctrl != nil ? ctrl.logs : nil
	v.log_tags = ctrl != nil ? ctrl.log_tags : nil
	v.log_ring = ctrl != nil ? inspect_log_ring(ctrl) : nil
	v.is_replay = is_replay
	v.target_frozen = ctrl != nil && ctrl.frozen
	v.capture_w = app_ctx != nil && app_ctx.avail.x > 0 ? f32(app_ctx.avail.x) : 800
	v.capture_h = app_ctx != nil && app_ctx.avail.y > 0 ? f32(app_ctx.avail.y) : 600
	if app_ctx != nil {
		v.input = Panel_Input{
			mods           = app_ctx.mods,
			mouse          = app_ctx.mouse,
			cursor_shape   = app_ctx.cursor_shape,
			grab_active    = app_ctx.grab_active,
			pointer_locked = app_ctx.pointer_locked,
			focus_id       = app_ctx.focus_id,
			focus_id_prev  = app_ctx.focus_id_prev,
			claimant_key   = app_ctx.claimant_key,
			claimant_seq   = app_ctx.claimant_seq,
		}
	}
	return v
}
