package shell

// Public Frame_Hook, compositor-style separate overlay routing, global hotkey
// interception, and non-stalling pre-overlay thumbnail capture seam.
//
// `shell` never imports `inspect`; hosts/inspect register proc pointers via
// `shell_set_frame_hook`.

import ui "chiib:ui"
import r "chiib:render"
import img "chiib:images"

// Frame_Observation carries post-present telemetry for one app-built frame.
Frame_Observation :: struct {
	ctx:       ^ui.Context,
	cmds:      ^r.CmdList, // app frame only, before inspector overlay
	frame_seq: u64,        // monotonic app-frame id (matches async thumbnail completion)
	w, h:      i32,
	scale:     f32,
	now_ms:    i64,
	wake:      ui.Wake_Reason,
	timings:   ui.Pass_Timings_Us,
	arena:     ui.Arena_Stats,
}

Frame_Hook_Proc :: #type proc(s: ^Shell, key: Window_Key, obs: Frame_Observation, user: rawptr)

// Frame_Start_Proc fires right before an app frame's ui.begin_frame (while
// queued ui.Events are still intact before finish_events_frame compaction).
Frame_Start_Proc :: #type proc(s: ^Shell, key: Window_Key, ctx: ^ui.Context, frame_seq: u64, now_ms: i64, user: rawptr)

// Shell_Hotkey binds a key chord to an opaque action id handled by Frame_Hook.
Shell_Hotkey :: struct {
	chord:  ui.Chord_Spec,
	action: u32,
}

Frame_Hotkey_Proc :: #type proc(s: ^Shell, key: Window_Key, action: u32, user: rawptr)

// Overlay_Hook connects an independent overlay ui.Context (e.g. chiib:inspect)
// to Shell with compositor-style exclusive event routing and optional freeze.
Overlay_Hook :: struct {
	// Returns the hook-owned overlay ui.Context for `key`, or nil when closed.
	get_ctx:     proc(s: ^Shell, key: Window_Key, user: rawptr) -> ^ui.Context,
	// True = freeze this window: shell skips app begin_frame/build/end_frame.
	frozen:      proc(s: ^Shell, key: Window_Key, user: rawptr) -> bool,
	// True while an explicit canvas pick tool is armed: canvas pointer events
	// route exclusively to overlay_ctx so a click pins without clicking the app.
	pick_armed:  proc(s: ^Shell, key: Window_Key, user: rawptr) -> bool,
	// Declares overlay UI between shell-owned begin_frame/end_frame on overlay_ctx.
	build:       proc(s: ^Shell, key: Window_Key, overlay_ctx: ^ui.Context, app_ctx: ^ui.Context, user: rawptr),
	// Optional: returns a replacement app CmdList (e.g. scrubbed/replayed frame)
	// to composite beneath overlay_ctx.cmds instead of app_ctx.cmds. Nil = use live/frozen app_ctx.cmds.
	replay_cmds: proc(s: ^Shell, key: Window_Key, user: rawptr) -> ^r.CmdList,
	// True while the overlay wants a frame even if app is parked/idle/frozen.
	wants_frame: proc(s: ^Shell, key: Window_Key, now_ms: i64, user: rawptr) -> bool,
}

// Frame_Tick_Proc runs on the UI thread once per shell step, even when the app
// frame itself is frozen or skipped (before freeze/overlay gating). Hosts use
// it to pump remote inspector/RPC work while frozen or parked.
Frame_Tick_Proc :: #type proc(s: ^Shell, key: Window_Key, ctx: ^ui.Context, now_ms: i64, user: rawptr)

// Frame_Hook registers optional overlay, frame-start/post-present observation,
// tick, and global hotkey interception callbacks on a Shell.
Frame_Hook :: struct {
	overlay:        Overlay_Hook,
	on_frame_start: Frame_Start_Proc,
	on_frame:       Frame_Hook_Proc,
	on_tick:        Frame_Tick_Proc,
	hotkeys:        []Shell_Hotkey,
	on_hotkey:      Frame_Hotkey_Proc,
	user:           rawptr,
}

// Thumb_Ready carries one completed pre-overlay downsampled thumbnail ready
// for inspect to LZ4-compress and store. `desc.pixels` is borrowed until the
// next shell_thumb_poll or frame start.
Thumb_Ready :: struct {
	frame_seq: u64,
	desc:      img.Tex_Desc,
}

// Thumb_Request is a pending pre-overlay thumbnail request for one window.
Thumb_Request :: struct {
	pending:     bool,
	frame_seq:   u64,
	max_side_px: i32,
}

// shell_set_frame_hook installs (or clears when zero) the Shell's Frame_Hook.
shell_set_frame_hook :: proc(s: ^Shell, hook: Frame_Hook) {
	if s == nil { return }
	s.frame_hook = hook
}

// frame_hook_overlay_needs_frame reports whether the registered overlay has
// queued events, a due wake deadline, or explicitly wants a frame. Pure query.
frame_hook_overlay_needs_frame :: proc(s: ^Shell, key: Window_Key, now_ms: i64) -> bool {
	if s == nil || s.frame_hook.overlay.get_ctx == nil { return false }
	overlay_ctx := s.frame_hook.overlay.get_ctx(s, key, s.frame_hook.user)
	if overlay_ctx == nil { return false }
	if s.frame_hook.overlay.wants_frame != nil &&
	   s.frame_hook.overlay.wants_frame(s, key, now_ms, s.frame_hook.user) {
		return true
	}
	return len(overlay_ctx.events) > 0 || ui.wake_due(overlay_ctx, now_ms)
}

// frame_hook_overlay_timeout_ms returns the overlay's pump timeout (0/remaining
// ms/-1 idle), for combining with the app schedule timeout.
frame_hook_overlay_timeout_ms :: proc(s: ^Shell, key: Window_Key, now_ms: i64) -> i32 {
	if s == nil || s.frame_hook.overlay.get_ctx == nil { return -1 }
	overlay_ctx := s.frame_hook.overlay.get_ctx(s, key, s.frame_hook.user)
	if overlay_ctx == nil { return -1 }
	if frame_hook_overlay_needs_frame(s, key, now_ms) { return 0 }
	return ui.poll_timeout_ms_at(overlay_ctx, now_ms)
}

// shell_init_overlay_context seeds a hook-owned overlay ui.Context with the
// shell's text cache, default font, measure proc, and motion scale.
shell_init_overlay_context :: proc(s: ^Shell, ctx: ^ui.Context) {
	if s == nil || ctx == nil { return }
	ui.init(ctx, shell_effective_allocator(s))
	ctx.measure_proc = shell_measure
	ctx.measure_font_size = 16
	if s.font_body != 0 {
		ctx.text_cache = &s.tcache
		ctx.default_font = s.font_body
	}
	ctx.motion_scale = shell_effective_motion_scale(s)
}

// shell_thumb_request schedules a non-stalling pre-overlay downsampled
// thumbnail for `frame_seq` on window `key`.
shell_thumb_request :: proc(s: ^Shell, key: Window_Key, frame_seq: u64, max_side_px: i32) {
	if s == nil { return }
	side := clamp(max_side_px > 0 ? max_side_px : 160, 32, 512)
	if entry := find_window_entry(s, key); entry != nil {
		entry.thumb_req = Thumb_Request{pending = true, frame_seq = frame_seq, max_side_px = side}
	} else {
		s.single_thumb_req = Thumb_Request{pending = true, frame_seq = frame_seq, max_side_px = side}
	}
}

// shell_thumb_poll harvests one completed thumbnail for `key` (non-blocking).
shell_thumb_poll :: proc(s: ^Shell, key: Window_Key) -> (ready: Thumb_Ready, ok: bool) {
	if s == nil { return {}, false }
	if entry := find_window_entry(s, key); entry != nil {
		if !entry.thumb_ready_valid { return {}, false }
		entry.thumb_ready_valid = false
		return entry.thumb_ready, true
	}
	if !s.single_thumb_ready_valid { return {}, false }
	s.single_thumb_ready_valid = false
	return s.single_thumb_ready, true
}

@(private = "file")
hotkey_matches :: proc(chord: ui.Chord_Spec, ev: ui.Event) -> bool {
	if ev.kind != .Key || ev.repeat { return false }
	if chord.code != .Unknown {
		if ev.code != chord.code { return false }
	} else if chord.base != 0 {
		b := ev.base
		if b >= 'A' && b <= 'Z' { b += 'a' - 'A' }
		cb := chord.base
		if cb >= 'A' && cb <= 'Z' { cb += 'a' - 'A' }
		if b != cb { return false }
	} else {
		return false
	}
	if chord.exact_mods {
		return ev.mods == chord.mods
	}
	return (ev.mods & chord.mods) == chord.mods
}

@(private = "file")
is_pointer_event :: proc(k: ui.Event_Kind) -> bool {
	#partial switch k {
	case .Press, .Release, .Move, .Relative_Move, .Wheel, .Pointer_Left, .Pointer_Cancel:
		return true
	}
	return false
}

@(private = "file")
is_keyboard_event :: proc(k: ui.Event_Kind) -> bool {
	#partial switch k {
	case .Key, .Key_Up, .Text, .Ime_Preedit, .Ime_Delete_Surrounding, .Ime_Action:
		return true
	}
	return false
}

// shell_push_event is the unified event ingress for platform hosts and tests.
// Matches global Frame_Hook.hotkeys first, then routes exclusively between
// `overlay_ctx` and `app_ctx` using compositor-style pointer/focus ownership.
shell_push_event :: proc(s: ^Shell, key: Window_Key, ev: ui.Event) {
	if s == nil { return }
	hook := &s.frame_hook

	// 1. Global hotkeys take priority before either context sees the event.
	if hook.on_hotkey != nil && len(hook.hotkeys) > 0 && ev.kind == .Key && !ev.repeat {
		for hk in hook.hotkeys {
			if hotkey_matches(hk.chord, ev) {
				hook.on_hotkey(s, key, hk.action, hook.user)
				return
			}
		}
	}

	app_ctx: ^ui.Context
	overlay_focus: ^bool
	overlay_ptr_inside: ^bool
	if entry := find_window_entry(s, key); entry != nil {
		app_ctx = &entry.ctx
		overlay_focus = &entry.overlay_has_focus
		overlay_ptr_inside = &entry.overlay_ptr_inside
	} else {
		app_ctx = &s.ctx
		overlay_focus = &s.single_overlay_has_focus
		overlay_ptr_inside = &s.single_overlay_ptr_inside
	}

	overlay_ctx: ^ui.Context
	if hook.overlay.get_ctx != nil {
		overlay_ctx = hook.overlay.get_ctx(s, key, hook.user)
	}
	if overlay_ctx == nil {
		overlay_focus^ = false
		overlay_ptr_inside^ = false
		ui.push_event(app_ctx, ev)
		return
	}

	// 2. Frozen mode: 100% of events route exclusively to overlay_ctx.
	is_frozen := hook.overlay.frozen != nil && hook.overlay.frozen(s, key, hook.user)
	if is_frozen {
		overlay_focus^ = true
		ui.push_event(overlay_ctx, ev)
		return
	}

	// 3. Live mode: exclusive pointer ownership + window-style focus routing.
	if is_pointer_event(ev.kind) {
		pick_armed := hook.overlay.pick_armed != nil && hook.overlay.pick_armed(s, key, hook.user)
		over_overlay := overlay_ctx.grab_active || pick_armed || ui.overlay_pointer_hit(overlay_ctx, ev.pos)
		if over_overlay {
			if !overlay_ptr_inside^ {
				overlay_ptr_inside^ = true
				ui.push_event(app_ctx, ui.Event{kind = .Pointer_Left})
			}
			if ev.kind == .Press {
				overlay_focus^ = true
			}
			ui.push_event(overlay_ctx, ev)
		} else {
			if overlay_ptr_inside^ {
				overlay_ptr_inside^ = false
				ui.push_event(overlay_ctx, ui.Event{kind = .Pointer_Left})
			}
			if ev.kind == .Press {
				overlay_focus^ = false
			}
			ui.push_event(app_ctx, ev)
		}
		return
	}

	if is_keyboard_event(ev.kind) {
		if overlay_focus^ {
			ui.push_event(overlay_ctx, ev)
		} else {
			ui.push_event(app_ctx, ev)
		}
		return
	}

	// Window focus / back gestures: forward to the focused context (or app).
	if overlay_focus^ {
		ui.push_event(overlay_ctx, ev)
	} else {
		ui.push_event(app_ctx, ev)
	}
}

// shell_downsample_rgba32f_to_srgb8 area-averages a premultiplied linear f32
// pixmap (from Software backend) into a preallocated `dst_rgba8` buffer of
// dimensions `dst_w x dst_h` (encoded sRGB RGBA8, zero heap allocs).
shell_downsample_rgba32f_to_srgb8 :: proc(
	src_f32: []f32, src_w, src_h: i32,
	dst_rgba8: ^[dynamic]u8, max_side_px: i32,
) -> (dst_w, dst_h: i32, ok: bool) {
	if src_w <= 0 || src_h <= 0 || len(src_f32) < int(src_w) * int(src_h) * 4 { return 0, 0, false }
	ms := clamp(max_side_px > 0 ? max_side_px : 160, 32, 512)
	if src_w >= src_h {
		dst_w = min(src_w, ms)
		dst_h = max(i32(f32(src_h) * f32(dst_w) / f32(src_w) + 0.5), 1)
	} else {
		dst_h = min(src_h, ms)
		dst_w = max(i32(f32(src_w) * f32(dst_h) / f32(src_h) + 0.5), 1)
	}
	resize(dst_rgba8, int(dst_w) * int(dst_h) * 4)
	sx_step := f32(src_w) / f32(dst_w)
	sy_step := f32(src_h) / f32(dst_h)
	for dy in 0 ..< int(dst_h) {
		y0 := int(f32(dy) * sy_step)
		y1 := max(int(f32(dy + 1) * sy_step), y0 + 1)
		if y1 > int(src_h) { y1 = int(src_h) }
		for dx in 0 ..< int(dst_w) {
			x0 := int(f32(dx) * sx_step)
			x1 := max(int(f32(dx + 1) * sx_step), x0 + 1)
			if x1 > int(src_w) { x1 = int(src_w) }
			ar, ag, ab, aa: f32
			cnt := f32(0)
			for sy in y0 ..< y1 {
				row := sy * int(src_w)
				for sx in x0 ..< x1 {
					pi := (row + sx) * 4
					ar += src_f32[pi + 0]
					ag += src_f32[pi + 1]
					ab += src_f32[pi + 2]
					aa += src_f32[pi + 3]
					cnt += 1
				}
			}
			inv := cnt > 0 ? 1.0 / cnt : 0
			pr, pg, pb, pa := ar * inv, ag * inv, ab * inv, clamp(aa * inv, 0, 1)
			// Unpremultiply before sRGB encode so opaque/alpha edges match display.
			sr, sg, sb: f32
			if pa > 1e-6 {
				inv_a := 1.0 / pa
				sr = r.linear_to_srgb(pr * inv_a)
				sg = r.linear_to_srgb(pg * inv_a)
				sb = r.linear_to_srgb(pb * inv_a)
			}
			di := (dy * int(dst_w) + dx) * 4
			dst_rgba8[di + 0] = u8(clamp(sr * 255.0 + 0.5, 0, 255))
			dst_rgba8[di + 1] = u8(clamp(sg * 255.0 + 0.5, 0, 255))
			dst_rgba8[di + 2] = u8(clamp(sb * 255.0 + 0.5, 0, 255))
			dst_rgba8[di + 3] = u8(clamp(pa * 255.0 + 0.5, 0, 255))
		}
	}
	return dst_w, dst_h, true
}
