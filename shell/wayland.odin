#+build linux:default
package shell

// Wayland windowing host: window lifecycle driven by the platform
// dispatcher, with synchronous present and per-window input queues
// independent of render slots (ui.Context owns them).
//
// Loop contract: pump events (prepare_read discipline in platform)
// -> translate to ui events (scale applied, strings borrowed until
// end_frame) -> build -> end_frame (walk) -> marshal geometry ->
// render+present. Resize recreates the swapchain (bucketing is a
// later optimization); geometry is marshaled only at present.

import "core:mem"
import "core:fmt"
import "core:time"
import "core:sync"
import "core:strings"
import ui "chiib:ui"
import sw "chiib:backends/software"
import vk_backend "chiib:backends/vulkan"
import plat "chiib:platform"
import pl "chiib:platform/wayland"
import t "chiib:text"
import r "chiib:render"

@(private = "file")
wl_disp :: proc(s: ^Shell) -> ^pl.Display { return cast(^pl.Display)s.disp }

@(private = "file")
wl_win :: proc(s: ^Shell) -> ^pl.Window { return cast(^pl.Window)s.win }

@(private = "file")
entry_win :: proc(e: ^Window_Entry) -> ^pl.Window { return cast(^pl.Window)e.win }

@(private = "file")
shell_uses_frame_pacing :: proc(s: ^Shell) -> bool {
	if s == nil { return false }
	if s.active_backend == .Software { return true }
	return s.backend.present_mode == .Fifo
}

@(private = "file")
wayland_before_present :: proc(s: ^Shell, entry: ^Window_Entry) {
	if s == nil || s.disp == nil { return }
	ctx: ^ui.Context
	win: ^pl.Window
	if entry != nil {
		ctx = &entry.ctx
		win = entry_win(entry)
	} else {
		ctx = &s.ctx
		win = wl_win(s)
	}
	if win == nil || ctx == nil { return }
	if service_clipboard_requests(s, ctx, entry != nil ? &entry.clip_pushed : &s.clip_pushed) {
		if entry != nil { entry.sched.dirty = true } else { s.single_sched.dirty = true }
	}
	if entry != nil {
		sync_clipboard_out_ctx(s, ctx, &entry.clip_pushed, &entry.primary_pushed)
	} else {
		sync_clipboard_out_ctx(s, ctx, &s.clip_pushed, &s.primary_pushed)
	}
	if wl_disp(s).pointer_focus == win {
		cursor_ctx := ctx
		key := entry != nil ? entry.key : Window_Key(1)
		if s.frame_hook.overlay.get_ctx != nil {
			if ov_ctx := s.frame_hook.overlay.get_ctx(s, key, s.frame_hook.user); ov_ctx != nil {
				ptr_in := entry != nil ? entry.overlay_ptr_inside : s.single_overlay_ptr_inside
				frozen := s.frame_hook.overlay.frozen != nil && s.frame_hook.overlay.frozen(s, key, s.frame_hook.user)
				pick := s.frame_hook.overlay.pick_armed != nil && s.frame_hook.overlay.pick_armed(s, key, s.frame_hook.user)
				if ptr_in || frozen || pick || ov_ctx.grab_active || ov_ctx.cursor_requested {
					cursor_ctx = ov_ctx
				}
			}
		}
		locked := pl.window_set_pointer_lock(win, cursor_ctx.pointer_lock_requested)
		if !locked {
			shape := ui.Cursor_Shape.Arrow
			if cursor_ctx.cursor_requested { shape = cursor_ctx.cursor_shape }
			if u8(shape) != wl_disp(s).cursor_shape || wl_disp(s).cursor_dirty {
				pl.apply_cursor(wl_disp(s), u8(shape))
			}
		}
	} else if pl.window_is_pointer_locked(win) && !ctx.pointer_lock_requested {
		_ = pl.window_set_pointer_lock(win, false)
	}
	if entry != nil {
		start_subsurface_geometry_sync(s, entry)
		pl.atspi_sync(wl_disp(s), u64(entry.key), entry.title, ui.sem_entries(&entry.ctx), &entry.ctx)
	}
	pl.marshal_pending_geometry(win)
	if s.active_backend == .Software {
		_ = pl.window_set_tearing_hint(win, s.backend.present_mode == .Immediate)
	}
	if shell_uses_frame_pacing(s) {
		pl.window_request_frame_callback(win)
	}
}

@(private = "file")
wayland_window_key_for :: proc(s: ^Shell, win: ^pl.Window) -> Window_Key {
	if s == nil || win == nil { return 0 }
	for e in s.windows {
		if e != nil && e.alive && entry_win(e) == win {
			return e.key
		}
	}
	return 0
}

@(private)
wayland_raw_pointer_trampoline :: proc(win: ^pl.Window, ev: pl.Platform_Event, user: rawptr) -> bool {
	s := cast(^Shell)user
	if s == nil || s.on_raw_pointer == nil || win == nil { return false }
	scale := pl.scale_f32(win)
	raw := Raw_Pointer_Event{
		window       = wayland_window_key_for(s, win),
		pointer_kind = ev.pointer_kind,
		pos          = {ui.Px(ev.x * scale), ui.Px(ev.y * scale)},
		pressure     = ev.pressure,
		tilt_x       = ev.tilt_x,
		tilt_y       = ev.tilt_y,
		mods         = ev.mods,
		time_ns      = i64(ev.time_ms) * 1_000_000,
	}
	#partial switch ev.kind {
	case .Pointer_Move:
		raw.kind = .Move
	case .Pointer_Relative_Move:
		raw.kind = .Relative_Move
	case .Pointer_Button:
		btn, ok := translate_button(ev.button)
		if !ok { return false }
		raw.kind = ev.pressed ? .Down : .Up
		raw.button = btn
	case:
		return false
	}
	return s.on_raw_pointer(s, raw, s.on_raw_pointer_user)
}

@(private = "file")
wayland_after_present :: proc(s: ^Shell, entry: ^Window_Entry) {
	if s != nil && entry != nil { end_subsurface_geometry_sync(s, entry) }
}

// Sw_Window_Target owns per-window software rendering state (own Backend
// with Dirty_Grid, persistent Pixmap, and double-buffered Wayland SHM
// presenter) so multi-window dirty tracking stays independent.
@(private = "file")
Sw_Window_Target :: struct {
	backend: sw.Backend,
	pixmap:  sw.Pixmap,
	shm:     pl.Shm_Presenter,
}

@(private = "file")
sw_window_target_create :: proc(allocator: mem.Allocator) -> ^Sw_Window_Target {
	wt := new(Sw_Window_Target, allocator)
	sw.backend_init(&wt.backend, allocator)
	return wt
}

@(private = "file")
sw_window_target_destroy :: proc(wt: ^Sw_Window_Target, allocator: mem.Allocator) {
	if wt == nil { return }
	pl.shm_presenter_destroy(&wt.shm)
	sw.pixmap_free(&wt.pixmap, &wt.backend)
	sw.backend_deinit(&wt.backend)
	free(wt, allocator)
}

@(private = "file")
wayland_present_software :: proc(
	s: ^Shell,
	entry: ^Window_Entry,
	cl: ^r.CmdList,
	w, h: i32,
	transparent: bool,
) -> vk_backend.Frame_Result {
	if s == nil || s.disp == nil || w <= 0 || h <= 0 { return .Skipped }
	wt: ^Sw_Window_Target
	win: ^pl.Window
	if entry != nil {
		wt = cast(^Sw_Window_Target)entry.sw_target
		win = entry_win(entry)
	} else {
		wt = cast(^Sw_Window_Target)s.single_sw
		win = wl_win(s)
	}
	if wt == nil || win == nil || win.surface == nil { return .Skipped }

	if wt.pixmap.px == nil || wt.pixmap.w != w || wt.pixmap.h != h {
		sw.pixmap_free(&wt.pixmap, &wt.backend)
		wt.pixmap = sw.pixmap_new(&wt.backend, w, h)
		sw.dirty_invalidate(&wt.backend)
	}
	opaque := !transparent
	wt.backend.clear_color = {0, 0, 0, opaque ? 1 : 0}

	// Track glyph atlas mutations so Dirty_Grid invalidates .Text cells.
	if s.sw_glyph_uploaded_count != len(s.tcache.glyphs) ||
		s.sw_alpha_reset_gen != s.tcache.alpha_reset_gen ||
		s.sw_color_reset_gen != s.tcache.color_reset_gen {
		s.sw_glyph_uploaded_count = len(s.tcache.glyphs)
		s.sw_alpha_reset_gen = s.tcache.alpha_reset_gen
		s.sw_color_reset_gen = s.tcache.color_reset_gen
		s.sw_glyph_atlas_epoch += 1
	}
	atlas := sw.Glyph_Atlas{
		alpha = s.tcache.atlas_alpha,
		color = s.tcache.atlas_color,
		w = s.tcache.atlas_w,
		h = s.tcache.atlas_h,
	}

	eval_outcome, dirty_rects, dirty_cnt := r.dirty_grid_evaluate(
		&wt.backend.dirty, cl, w, h, r.color_hash(wt.backend.clear_color),
		s.sw_glyph_atlas_epoch, sw_texture_epoch, s,
	)
	if eval_outcome == .Skip && !wt.backend.hash_skip_disabled {
		wt.backend.frames_skipped += 1
		return .Skipped
	}

	slot_idx, ok := pl.shm_presenter_acquire(&wt.shm, wl_disp(s), w, h, opaque)
	if !ok {
		return .Out_Of_Date
	}
	slot := &wt.shm.slots[slot_idx]
	comp_full, comp_rects, comp_cnt := r.dirty_grid_union_since(
		&wt.backend.dirty, slot.last_seq, eval_outcome, dirty_rects[:dirty_cnt],
	)

	eff := sw.render_dirty_rects(
		&wt.backend, &wt.pixmap, cl, atlas, sw_texture_resolve, s,
		eval_outcome, dirty_rects[:dirty_cnt],
	)
	if eff == .Full {
		comp_full = true
	}

	if comp_full || comp_cnt == 0 {
		full_dr := [1]r.Dirty_Rect{{0, 0, w, h}}
		sw.composite_rect_to_bgra8_premult(&wt.pixmap, full_dr[0], slot.data, slot.stride, opaque)
		pl.shm_presenter_commit(&wt.shm, win, slot_idx, full_dr[:])
	} else {
		for i in 0 ..< comp_cnt {
			sw.composite_rect_to_bgra8_premult(&wt.pixmap, comp_rects[i], slot.data, slot.stride, opaque)
		}
		pl.shm_presenter_commit(&wt.shm, win, slot_idx, comp_rects[:comp_cnt])
	}
	slot.last_seq = wt.backend.dirty.frame_seq
	return .Ok
}

// App_Event_Kind names shell-level events delivered to the app hook.
App_Event_Kind :: enum u8 {
	Tray_Activate,
	Tray_Menu_Item,
	Tray_Menu_Requested,
	Shortcut_Activated,
	Drag_Enter,
	Drag_Motion,
	Drag_Leave,
	Drag_Drop,
	Drag_Drop_Failed,
	Drag_Out_Ended,
	Color_Scheme_Changed,
}

// App_Event carries one shell-level event. Strings and `mimes` are borrowed
// for the callback only; Drag_* coordinates are window-local physical px.
App_Event :: struct {
	kind:         App_Event_Kind,
	x, y:         f32,
	item_id:      i32, // Tray_Menu_Item
	shortcut_id:  string, // Shortcut_Activated
	text:         string, // Drag_Drop payload
	mime:         string, // Drag_Drop / Drag_Drop_Failed negotiated MIME
	mimes:        []string, // Drag_Enter / Drag_Motion offered MIMEs
	drop_target:  u64, // Drag_Enter / Drag_Motion / Drag_Drop hit-tested ui drop target key
	accepted:     bool, // Drag_Out_Ended
	color_scheme: pl.Color_Scheme, // Color_Scheme_Changed
}

// Drag_Answer is the app's hit-test answer for Drag_Enter/Motion.
Drag_Answer_Kind :: enum u8 { None, Take, Reject }
Drag_Answer :: struct {
	kind: Drag_Answer_Kind,
	mime: string, // optional preferred mime (empty = platform preference)
}

// App_Event_Proc receives shell-level events; key is 0 for app-global
// events and the target window for Drag_* events. Drag_Enter/Motion return
// whether the window takes the drop.
App_Event_Proc :: proc(s: ^Shell, key: Window_Key, ev: App_Event, state: rawptr) -> Drag_Answer

shell_init :: proc(s: ^Shell, allocator: mem.Allocator, font_path: string) -> Error {
	return shell_init_with_config(s, allocator, font_path, {})
}

// shell_init_with_config initializes the shell using `cfg` to choose the
// rendering backend (.Auto tries Vulkan and falls back to Software when no
// Vulkan instance/device is available).
shell_init_with_config :: proc(s: ^Shell, allocator: mem.Allocator, font_path: string, cfg: Shell_Config = {}) -> Error {
	s.allocator = allocator
	s.windows.allocator = allocator
	s.clip_pushed.allocator = allocator
	s.primary_pushed.allocator = allocator
	s.sw_texs.allocator = allocator
	s.sw_tex_free.allocator = allocator
	s.wake_flag = 0
	s.quit_flag = 0
	s.tray_active_flag = 0
	s.live_window_count = 0
	s.keep_alive_without_windows = cfg.keep_alive_without_windows
	s.next_window_key = 0
	s.next_subsurface_id = 0
	s.frame_clock = 0
	s.svg_cache = {}
	s.active_backend = .None
	s.motion_override = cfg.motion_scale
	s.os_motion_scale = 1.0
	s.ui_scale = sanitize_ui_scale(cfg.ui_scale)
	s.before_present = wayland_before_present
	s.after_present = wayland_after_present
	s.present_software = wayland_present_software
	disp, derr := pl.display_connect(allocator)
	if derr != .None { return .Connect_Failed }
	s.disp = disp
	pl.display_set_raw_pointer_hook(disp, wayland_raw_pointer_trampoline, s)
	if terr := t.init(&s.tcache, allocator); terr != .None {
		s.disp = nil
		pl.display_disconnect(disp)
		return .Device_Failed
	}
	if ferr := shell_load_font(s, font_path); ferr != .None {
		t.deinit(&s.tcache)
		s.disp = nil
		pl.display_disconnect(disp)
		return ferr
	}
	ui.init(&s.ctx, allocator)
	s.ctx.measure_proc = shell_measure
	s.ctx.measure_font_size = 16
	s.ctx.text_cache = &s.tcache
	s.ctx.default_font = s.font_body

	switch cfg.backend {
	case .Software:
		s.active_backend = .Software
	case .Vulkan:
		if berr := vk_backend.device_create_with_config(&s.backend, allocator, true, cfg.vk_config); berr != .None {
			ui.destroy_context(&s.ctx)
			r.cmdlist_free(&s.single_present_cmds)
			delete(s.single_thumb_scratch)
			t.deinit(&s.tcache)
			s.disp = nil
			pl.display_disconnect(disp)
			return .Device_Failed
		}
		s.active_backend = .Vulkan
	case .Auto:
		berr := vk_backend.device_create_with_config(&s.backend, allocator, true, cfg.vk_config)
		if berr == .None {
			s.active_backend = .Vulkan
		} else if berr == .No_Instance || berr == .No_Device {
			s.backend = {}
			s.active_backend = .Software
		} else {
			ui.destroy_context(&s.ctx)
			r.cmdlist_free(&s.single_present_cmds)
			delete(s.single_thumb_scratch)
			t.deinit(&s.tcache)
			s.disp = nil
			pl.display_disconnect(disp)
			return .Device_Failed
		}
	}
	s.os_motion_scale = 1.0
	if pl.appearance_reduced_motion(wl_disp(s)) == .Reduced {
		s.os_motion_scale = 0.0
	}
	shell_apply_motion_scale(s)
	return .None
}


// open_window creates the Wayland window and attaches the active backend target.
open_window :: proc(s: ^Shell, title: cstring, app_id: cstring, w, h: i32) -> Error {
	win := pl.window_create(wl_disp(s), title, app_id, w, h)
	if win == nil { return .Surface_Failed }
	s.win = win
	surf := pl.window_native_surface(win)
	if s.active_backend == .Software {
		s.single_sw = sw_window_target_create(s.allocator)
	} else {
		if err := vk_backend.window_attach(&s.backend, surf, true); err != .None {
			return .Surface_Failed
		}
		vk_backend.target_set_opaque_clear(&s.backend, s.backend.default_target, true)
	}
	bw, bh := pl.buffer_size(win)
	win.bufs_w = bw
	win.bufs_h = bh
	s.single_surface = surf
	s.single_surface_attached = true
	s.single_surface_configured = win.configured
	s.single_surface_w = bw
	s.single_surface_h = bh
	s.single_surface_scale = pl.scale_f32(win)
	return .None
}

shell_deinit :: proc(s: ^Shell) {
	// Targets before OS windows (teardown order): every
	// multi-window entry detaches its target before its OS window dies.
	for len(s.windows) > 0 {
		key := s.windows[len(s.windows)-1].key
		shell_close_window(s, key)
	}
	svg_cache_destroy(&s.svg_cache, s)
	if s.active_backend == .Software {
		sw_window_target_destroy(cast(^Sw_Window_Target)s.single_sw, s.allocator)
		s.single_sw = nil
		sw_textures_deinit(s)
	} else {
		vk_backend.backend_deinit(&s.backend)
	}
	if s.win != nil { pl.window_destroy(wl_win(s)) }
	t.deinit(&s.tcache)
	ui.destroy_context(&s.ctx)
	r.cmdlist_free(&s.single_present_cmds)
	delete(s.single_thumb_scratch)
	if s.disp != nil {
		pl.display_set_raw_pointer_hook(wl_disp(s), nil, nil)
		pl.display_disconnect(wl_disp(s))
	}
	delete(s.windows)
	s.windows = {}
	delete(s.clip_pushed)
	delete(s.primary_pushed)
	s.active_backend = .None
}


// hidden_window_should_park reports whether a hidden window has had its one
// build and can park, unless a non-zero resize arrived while hidden.
@(private)
hidden_window_should_park :: proc(hidden, hidden_built: bool, win: ^pl.Window) -> bool {
	if !hidden || !hidden_built { return false }
	if win != nil && win.resized && win.w > 0 && win.h > 0 { return false }
	return true
}

@(private = "file")
sync_window_resize :: proc(win: ^pl.Window, surf_w, surf_h: ^i32, surf_scale: ^f32, surf_resized: ^bool, sched: ^Frame_Schedule, cancel_before_present: bool) {
	if !win.resized { return }
	win.resized = false
	bw, bh := pl.buffer_size(win)
	win.bufs_w, win.bufs_h = bw, bh
	surf_w^, surf_h^ = bw, bh
	surf_scale^ = pl.scale_f32(win)
	surf_resized^ = true
	sched.dirty = true
	if cancel_before_present && !sched.presented_once {
		pl.window_cancel_frame_callback(win)
	}
}

@(private = "file")
handle_step_status :: proc(status: Step_Status, win: ^pl.Window, surf_w, surf_h: ^i32) -> bool {
	switch status {
	case .Out_Of_Date:
		pl.window_cancel_frame_callback(win)
		bw, bh := pl.buffer_size(win)
		win.bufs_w, win.bufs_h = bw, bh
		surf_w^, surf_h^ = bw, bh
	case .Device_Lost:
		pl.window_cancel_frame_callback(win)
		return false
	case .Skipped:
		pl.window_cancel_frame_callback(win)
	case .Idle, .Rendered:
	}
	return true
}

// take_cross_thread_wake drains pending worker wake signals (Wayland eventfd
// and atomic flag); host loops mark their window schedule dirty when true.
@(private = "package")
take_cross_thread_wake :: proc(s: ^Shell) -> bool {
	if s == nil { return false }
	woken := false
	if s.disp != nil && pl.display_take_woken(wl_disp(s)) { woken = true }
	if sync.atomic_exchange(&s.wake_flag, u32(0)) != 0 { woken = true }
	return woken
}

// run drives the loop until close. build declares frames. The loop is
// event-driven: it rebuilds and presents only when input, resize, wake
// deadlines, or pending paint state require a frame; an idle window
// parks in pump with no timeout. Cross-thread wakes mark the single
// schedule dirty before the next shell_step so parked apps rebuild.
run :: proc(s: ^Shell, build: Build_Proc, state: rawptr) -> Error {
	win := wl_win(s)
	ctx := &s.ctx
	start := time.now()
	s.single_sched = Frame_Schedule{dirty = true, presented_once = false}
	hidden_built := false
	for !win.close_requested {
		if sync.atomic_exchange(&s.wake_flag, u32(0)) != 0 {
			s.single_sched.dirty = true
		}
		sync_window_resize(win, &s.single_surface_w, &s.single_surface_h, &s.single_surface_scale, &s.single_surface_resized, &s.single_sched, false)
		s.single_surface_configured = win.configured
		s.single_surface_attached = win.surface != nil
		s.single_surface = pl.window_native_surface(win)
		now_ms := i64(time.duration_milliseconds(time.diff(start, time.now())))
		timeout_ms: i32 = -1
		parked := (win.suspended && hidden_built && hidden_window_should_park(win.suspended, hidden_built, win)) ||
			(win.frame_pending && s.single_sched.presented_once)
		if !parked {
			timeout_ms = schedule_poll_timeout_ms(s.single_sched, win.configured, s.single_surface_resized, ctx, now_ms)
			ov_timeout := frame_hook_overlay_timeout_ms(s, Window_Key(1), now_ms)
			if ov_timeout >= 0 && (timeout_ms < 0 || ov_timeout < timeout_ms) { timeout_ms = ov_timeout }
		}
		nd := pl.pump(wl_disp(s), timeout_ms)
		if nd < 0 { return .Display_Lost } // protocol/display error: surface lost (v1 exits typed)
		if s.disp != nil {
			_ = pl.dbus_pump(wl_disp(s))
		}
		if take_cross_thread_wake(s) {
			s.single_sched.dirty = true
		}
		if win.close_requested { break }
		was_suspended := win.suspended
		had_events := translate_events(s, win)
		sync_window_resize(win, &s.single_surface_w, &s.single_surface_h, &s.single_surface_scale, &s.single_surface_resized, &s.single_sched, true)
		if was_suspended && !win.suspended {
			pl.window_cancel_frame_callback(win)
		}
		if had_events && len(ctx.events) > 0 { s.single_sched.dirty = true }
		if win.suspended && hidden_built && hidden_window_should_park(win.suspended, hidden_built, win) {
			sync_ime_focus(s)
			continue
		}
		if win.frame_pending && s.single_sched.presented_once {
			sync_ime_focus(s)
			continue
		}

		s.single_surface_configured = win.configured
		s.single_surface_scale = pl.scale_f32(win)
		now_ms = i64(time.duration_milliseconds(time.diff(start, time.now())))
		status := shell_step(s, build, state, now_ms)
		if !handle_step_status(status, win, &s.single_surface_w, &s.single_surface_h) {
			return .Device_Failed
		}
		if status != .Idle { hidden_built = win.suspended }
		sync_ime_focus(s)
	}
	return .None
}

// translate_ui_event translates one platform input event into `ctx.events`.
// Returns handled=true for input kinds handled here (and had_event=true when
// an event was pushed into `ctx`). Lifecycle/DnD kinds return handled=false
// so single- and multi-window callers apply their own policy.
@(private = "file")
translate_ui_event :: proc(
	s: ^Shell,
	key: Window_Key,
	events: []pl.Platform_Event,
	idx: int,
	scale: f32,
	ptr_pos: ^ui.Vec2,
	ime_preedit_shown: ^bool,
) -> (handled: bool, had_event: bool) {
	ev := &events[idx]
	#partial switch ev.kind {
	case .Pointer_Move:
		ptr_pos^ = {ui.Px(ev.x * scale), ui.Px(ev.y * scale)}
		shell_push_event(s, key, ui.Event{
			kind         = .Move,
			pos          = ptr_pos^,
			mods         = ev.mods,
			pointer_kind = ui.Pointer_Kind(ev.pointer_kind),
			pressure     = ev.pressure,
			tilt_x       = ev.tilt_x,
			tilt_y       = ev.tilt_y,
		})
		return true, true
	case .Pointer_Relative_Move:
		shell_push_event(s, key, ui.Event{
			kind  = .Relative_Move,
			delta = {ui.Px(ev.x * scale), ui.Px(ev.y * scale)},
			mods  = ev.mods,
		})
		return true, true
	case .Pointer_Button:
		btn, ok := translate_button(ev.button)
		if !ok { return true, false }
		kind := ev.pressed ? ui.Event_Kind.Press : ui.Event_Kind.Release
		shell_push_event(s, key, ui.Event{
			kind         = kind,
			button       = btn,
			pos          = ptr_pos^,
			mods         = ev.mods,
			pointer_kind = ui.Pointer_Kind(ev.pointer_kind),
			pressure     = ev.pressure,
			tilt_x       = ev.tilt_x,
			tilt_y       = ev.tilt_y,
		})
		return true, true
	case .Pointer_Axis:
		if !ev.discrete && axis_frame_has_discrete(events, idx, ev.button) { return true, false }
		delta := ui.Vec2{0, 0}
		if ev.discrete {
			if ev.button == 0 {
				delta.y = ui.Px(ev.delta)
			} else {
				delta.x = ui.Px(ev.delta)
			}
		} else {
			px := ui.Px(f32(ev.delta) * scale)
			if ev.button == 0 {
				delta.y = px
			} else {
				delta.x = px
			}
		}
		shell_push_event(s, key, ui.Event{kind = .Wheel, pos = {ui.Px(ev.x * scale), ui.Px(ev.y * scale)}, delta = delta, mods = ev.mods, wheel_pixels = !ev.discrete})
		return true, true
	case .Key_Press:
		base := ev.base
		if base == 0 {
			if ch, ok := pl.evdev_char(ev.code, ev.mods & ui.Mods_Shift != 0); ok {
				base = rune(ch)
			}
		}
		code := ev.ui_code
		if code == .Unknown { code = evdev_to_ui(ev.code) }
		shell_push_event(s, key, ui.Event{kind = .Key, code = code, base = base, mods = ev.mods, repeat = ev.repeat})
		return true, true
	case .Key_Release:
		base := ev.base
		if base == 0 {
			if ch, ok := pl.evdev_char(ev.code, ev.mods & ui.Mods_Shift != 0); ok {
				base = rune(ch)
			}
		}
		code := ev.ui_code
		if code == .Unknown { code = evdev_to_ui(ev.code) }
		shell_push_event(s, key, ui.Event{kind = .Key_Up, code = code, base = base, mods = ev.mods})
		return true, true
	case .Text_Input:
		shell_push_event(s, key, ui.Event{kind = .Text, text = ev.text, mods = ev.mods})
		return true, true
	case .Ime_Preedit:
		if ev.text == "" && !ime_preedit_shown^ { return true, false }
		ime_preedit_shown^ = ev.text != ""
		shell_push_event(s, key, ui.Event{kind = .Ime_Preedit, text = ev.text, ime_cursor = ev.ime_cursor, ime_cursor_end = ev.ime_cursor_end})
		return true, true
	case .Ime_Delete_Surrounding:
		shell_push_event(s, key, ui.Event{kind = .Ime_Delete_Surrounding, before_bytes = ev.before_bytes, after_bytes = ev.after_bytes})
		return true, true
	case .Focus_In:
		shell_push_event(s, key, ui.Event{kind = .Focus_Gained})
		return true, true
	case .Focus_Out:
		shell_push_event(s, key, ui.Event{kind = .Focus_Lost})
		return true, true
	case .Pointer_Leave:
		shell_push_event(s, key, ui.Event{kind = .Pointer_Left})
		return true, true
	}
	return false, false
}

// translate_events moves queued platform events into ctx.events. Text
// bytes are copied by ui.push_event, so platform event storage is
// released immediately; discrete events stay queued in ctx.events
// across skipped builds. Returns whether any platform event was queued.
translate_events :: proc(s: ^Shell, win: ^pl.Window) -> bool {
	ctx := &s.ctx
	had_events := false
	scale := pl.scale_f32(win)
	ptr_pos := s.single_pointer_pos
	ctx.pointer_locked = pl.window_is_pointer_locked(win)
	for i := 0; i < len(win.events); i += 1 {
		if handled, queued := translate_ui_event(s, Window_Key(1), win.events[:], i, scale, &ptr_pos, &s.ime_preedit_shown); handled {
			if queued { had_events = true }
			continue
		}
		ev := &win.events[i]
		#partial switch ev.kind {
		case .Visibility_Changed, .Configure, .Close_Request:
			// lifecycle handled by pump/window state
		case .Drag_Enter, .Drag_Motion, .Drag_Leave, .Drag_Drop, .Drag_Drop_Failed:
			// single-window run has no app_event hook; refuse incoming drags
			if s.disp != nil && (ev.kind == .Drag_Enter || ev.kind == .Drag_Motion) {
				_ = pl.dnd_answer(wl_disp(s), false)
			}
			had_events = true
		case .Drag_Out_Ended:
			had_events = true
		}
	}
	s.single_pointer_pos = ptr_pos
	// NOTE: ui.push_event owns its own copies of text bytes; release
	// borrowed platform strings immediately so discrete events survive
	// skipped builds in ctx.events without duplication.
	if s.disp != nil {
		for i in 0..<len(win.events) {
			pl.free_event_text(wl_disp(s), &win.events[i])
		}
	}
	clear(&win.events)
	return had_events
}

// axis_frame_has_discrete reports whether the same wl_pointer frame carries a
// discrete axis event for this axis (the discrete detent wins over the
// compositor's continuous companion on the same frame).
@(private)
axis_frame_has_discrete :: proc(events: []pl.Platform_Event, idx: int, axis: i32) -> bool {
	ev := events[idx]
	j := idx - 1
	for j >= 0 && events[j].frame == ev.frame {
		if events[j].kind == .Pointer_Axis && events[j].discrete && events[j].button == axis { return true }
		j -= 1
	}
	j = idx + 1
	for j < len(events) && events[j].frame == ev.frame {
		if events[j].kind == .Pointer_Axis && events[j].discrete && events[j].button == axis { return true }
		j += 1
	}
	return false
}

translate_button :: proc(code: i32) -> (ui.Button, bool) {
	switch code {
	case 0x110: return .Left, true
	case 0x111: return .Right, true
	case 0x112: return .Middle, true
	case 0x113: return .Back, true
	case 0x114: return .Forward, true
	}
	return .Left, false
}

evdev_to_ui :: proc(code: u32) -> ui.Key_Code {
	switch code {
	case 1: return .Escape
	case 14: return .Backspace
	case 15: return .Tab
	case 28: return .Enter
	case 57: return .Space
	case 102: return .Home
	case 107: return .End
	case 104: return .Page_Up
	case 109: return .Page_Down
	case 111: return .Delete
	case 105: return .Left
	case 106: return .Right
	case 103: return .Up
	case 108: return .Down
	case 110: return .Insert
	case 127, 139: return .Menu
	case 99: return .Print_Screen
	case 119: return .Pause
	case 70: return .Scroll_Lock
	case 69: return .Num_Lock
	case 58: return .Caps_Lock
	case 59: return .F1
	case 60: return .F2
	case 61: return .F3
	case 62: return .F4
	case 63: return .F5
	case 64: return .F6
	case 65: return .F7
	case 66: return .F8
	case 67: return .F9
	case 68: return .F10
	case 87: return .F11
	case 88: return .F12
	}
	return .Unknown
}

// --- multi-window lifecycle --------------------------------------------------

// shell_handle returns a thread-safe control handle for worker threads.
shell_handle :: proc(s: ^Shell) -> Shell_Handle {
	return Shell_Handle{
		disp = s.disp,
		wake_flag = &s.wake_flag,
		quit_flag = &s.quit_flag,
		tray_active_flag = &s.tray_active_flag,
		live_window_count = &s.live_window_count,
	}
}

// handle_request_frame requests a frame from any thread: stores an
// atomic flag and wakes the shell pump through the display eventfd.
handle_request_frame :: proc(h: Shell_Handle) {
	if h.wake_flag != nil { sync.atomic_store(h.wake_flag, u32(1)) }
	if h.disp != nil { pl.display_wake(cast(^pl.Display)h.disp) }
}

// handle_quit asks the host loop to exit cleanly; safe from any thread.
handle_quit :: proc(h: Shell_Handle) {
	if h.quit_flag != nil { sync.atomic_store(h.quit_flag, u32(1)) }
	if h.disp != nil { pl.display_wake(cast(^pl.Display)h.disp) }
}

// handle_tray_active reports whether the system tray icon is currently
// registered and active; safe from any thread.
handle_tray_active :: proc(h: Shell_Handle) -> bool {
	if h.tray_active_flag == nil { return false }
	return sync.atomic_load(h.tray_active_flag) != 0
}

// handle_window_count reports the number of currently alive windows; safe
// from any thread.
handle_window_count :: proc(h: Shell_Handle) -> u32 {
	if h.live_window_count == nil { return 0 }
	return sync.atomic_load(h.live_window_count)
}

// shell_quit requests `shell_run_multi` to exit cleanly on the next turn.
shell_quit :: proc(s: ^Shell) {
	if s == nil { return }
	sync.atomic_store(&s.quit_flag, u32(1))
	if s.disp != nil { pl.display_wake(wl_disp(s)) }
}

// shell_set_keep_alive_without_windows toggles whether `shell_run_multi`
// stays running after the last window closes (close-to-tray mode).
shell_set_keep_alive_without_windows :: proc(s: ^Shell, keep_alive: bool) {
	if s == nil { return }
	s.keep_alive_without_windows = keep_alive
}

@(private)
shell_sync_window_count :: proc(s: ^Shell) -> u32 {
	if s == nil { return 0 }
	alive: u32 = 0
	for e in s.windows {
		if e != nil && e.alive { alive += 1 }
	}
	sync.atomic_store(&s.live_window_count, alive)
	return alive
}

@(private = "file")
shell_sync_tray_active :: proc(s: ^Shell) {
	if s == nil { return }
	active: u32 = (s.disp != nil && pl.tray_status(wl_disp(s)) == .Active) ? 1 : 0
	sync.atomic_store(&s.tray_active_flag, active)
}

// Window_Spec configures a window opened via `shell_open_window_spec`.
// Zero values for min/max sizes mean unconstrained (logical px).
// `decorations` defaults to `.Server` (native SSD or libdecor fallback);
// set `.Client` for an app-drawn CSD titlebar.
Window_Spec :: struct {
	title:       cstring,
	app_id:      cstring,
	w, h:        i32,
	min_w, min_h: i32,
	max_w, max_h: i32,
	decorations: pl.Decoration_Mode,
	backdrop:    pl.Window_Backdrop,
	icon_rgba:   []u8,
	icon_w:      i32,
	icon_h:      i32,
	parent:      Window_Key,
}

// Window_State reports factual compositor state and capabilities for a live
// window (used by CSD chrome and app layout).
Window_State :: struct {
	active:          bool,
	maximized:       bool,
	fullscreen:      bool,
	resizing:        bool,
	tiled:           bit_set[pl.Window_Tile_Edge],
	decorations:     pl.Decoration_Mode,
	wm_capabilities: bit_set[pl.Wm_Capability],
}

// shell_open_window creates a Wayland window, attaches its active backend
// target, and registers a per-window ui.Context. Thin wrapper over
// `shell_open_window_spec`.
shell_open_window :: proc(s: ^Shell, title, app_id: cstring, w, h: i32, backdrop := pl.Window_Backdrop.Opaque) -> (Window_Key, Error) {
	return shell_open_window_spec(s, Window_Spec{
		title = title,
		app_id = app_id,
		w = w,
		h = h,
		backdrop = backdrop,
	})
}

// shell_open_window_spec creates a Wayland window from `spec`, applies
// initial size limits, decoration mode, parent, icon, and backdrop, and
// registers a per-window ui.Context.
shell_open_window_spec :: proc(s: ^Shell, spec: Window_Spec) -> (Window_Key, Error) {
	win := pl.window_create(wl_disp(s), spec.title, spec.app_id, spec.w, spec.h, spec.decorations)
	if win == nil { return Window_Key(0), .Surface_Failed }
	if spec.min_w > 0 || spec.min_h > 0 {
		pl.window_set_min_size(win, spec.min_w, spec.min_h)
	}
	if spec.max_w > 0 || spec.max_h > 0 {
		pl.window_set_max_size(win, spec.max_w, spec.max_h)
	}
	if spec.parent != Window_Key(0) {
		if pe := find_window_entry(s, spec.parent); pe != nil && pe.alive {
			pl.window_set_parent(win, entry_win(pe))
		}
	}
	if len(spec.icon_rgba) > 0 && spec.icon_w > 0 && spec.icon_h > 0 {
		_ = pl.window_set_icon(win, spec.icon_rgba, spec.icon_w, spec.icon_h)
	}
	eff := pl.window_set_backdrop(win, pl.Window_Backdrop_Desc{kind = spec.backdrop})
	surf := pl.window_native_surface(win)
	th := vk_backend.INVALID_TARGET
	sw_tgt: rawptr = nil
	if s.active_backend == .Software {
		sw_tgt = sw_window_target_create(s.allocator)
	} else {
		terr: vk_backend.Error
		th, terr = vk_backend.target_attach(&s.backend, surf, true)
		if terr != .None {
			pl.window_destroy(win)
			return Window_Key(0), .Surface_Failed
		}
		vk_backend.target_set_opaque_clear(&s.backend, th, eff == .Opaque)
	}
	bw, bh := pl.buffer_size(win)
	win.bufs_w, win.bufs_h = bw, bh

	entry := new(Window_Entry, s.allocator)
	s.next_window_key += 1
	init_window_entry(s, entry, Window_Key(s.next_window_key))
	entry.win = win
	entry.native_surface = surf
	entry.surface_attached = true
	entry.surface_configured = false
	entry.surface_w = bw
	entry.surface_h = bh
	entry.surface_scale = pl.scale_f32(win)
	entry.target = th
	entry.sw_target = sw_tgt
	entry.backdrop = eff
	entry.title = spec.title != nil ? strings.clone_from_cstring(spec.title, s.allocator) : ""
	append(&s.windows, entry)
	shell_sync_window_count(s)
	return entry.key, .None
}

// shell_window_set_title updates a live window's title.
shell_window_set_title :: proc(s: ^Shell, key: Window_Key, title: cstring) {
	entry := find_window_entry(s, key)
	if entry == nil || !entry.alive { return }
	pl.window_set_title(entry_win(entry), title)
	delete(entry.title, s.allocator)
	entry.title = title != nil ? strings.clone_from_cstring(title, s.allocator) : ""
}

// shell_window_set_min_size sets a live window's minimum content size
// (logical px; 0 clears the constraint).
shell_window_set_min_size :: proc(s: ^Shell, key: Window_Key, w, h: i32) {
	entry := find_window_entry(s, key)
	if entry == nil || !entry.alive { return }
	pl.window_set_min_size(entry_win(entry), w, h)
}

// shell_window_set_max_size sets a live window's maximum content size
// (logical px; 0 clears the constraint).
shell_window_set_max_size :: proc(s: ^Shell, key: Window_Key, w, h: i32) {
	entry := find_window_entry(s, key)
	if entry == nil || !entry.alive { return }
	pl.window_set_max_size(entry_win(entry), w, h)
}

// shell_window_set_minimized minimizes a live window.
shell_window_set_minimized :: proc(s: ^Shell, key: Window_Key) {
	entry := find_window_entry(s, key)
	if entry == nil || !entry.alive { return }
	pl.window_set_minimized(entry_win(entry))
}

// shell_window_set_maximized maximizes or restores a live window.
shell_window_set_maximized :: proc(s: ^Shell, key: Window_Key, maximized: bool = true) {
	entry := find_window_entry(s, key)
	if entry == nil || !entry.alive { return }
	pl.window_set_maximized(entry_win(entry), maximized)
}

// shell_window_set_fullscreen enters or leaves fullscreen on a live window.
shell_window_set_fullscreen :: proc(s: ^Shell, key: Window_Key, fullscreen: bool = true) {
	entry := find_window_entry(s, key)
	if entry == nil || !entry.alive { return }
	pl.window_set_fullscreen(entry_win(entry), fullscreen)
}

// shell_window_set_decorations switches a live window between server-side
// and client-side decorations.
shell_window_set_decorations :: proc(s: ^Shell, key: Window_Key, mode: pl.Decoration_Mode) {
	entry := find_window_entry(s, key)
	if entry == nil || !entry.alive { return }
	pl.window_set_decorations(entry_win(entry), mode)
}

// shell_window_set_icon sets a live window's toplevel icon from straight-alpha
// RGBA pixels (w == h, len(rgba) >= w*h*4).
shell_window_set_icon :: proc(s: ^Shell, key: Window_Key, rgba: []u8, w, h: i32) -> bool {
	entry := find_window_entry(s, key)
	if entry == nil || !entry.alive { return false }
	return pl.window_set_icon(entry_win(entry), rgba, w, h)
}

// shell_window_start_move begins an interactive compositor move on `key` using
// the most recent input serial (call from a CSD titlebar press/drag).
shell_window_start_move :: proc(s: ^Shell, key: Window_Key) -> bool {
	entry := find_window_entry(s, key)
	if entry == nil || !entry.alive { return false }
	return pl.window_start_move(entry_win(entry))
}

// shell_window_start_resize begins an interactive compositor resize on `edge`
// using the most recent input serial.
shell_window_start_resize :: proc(s: ^Shell, key: Window_Key, edge: pl.Window_Resize_Edge) -> bool {
	entry := find_window_entry(s, key)
	if entry == nil || !entry.alive { return false }
	return pl.window_start_resize(entry_win(entry), edge)
}

// shell_window_show_menu opens the compositor's window menu at physical
// window-local coordinates `(x, y)`.
shell_window_show_menu :: proc(s: ^Shell, key: Window_Key, x, y: f32) -> bool {
	entry := find_window_entry(s, key)
	if entry == nil || !entry.alive { return false }
	win := entry_win(entry)
	scale := pl.scale_f32(win)
	if scale <= 0 { scale = 1 }
	return pl.window_show_menu(win, i32(x / scale), i32(y / scale))
}

// shell_window_state returns the compositor's current state and capabilities
// for `key`, or (zero, false) when `key` is not a live window.
shell_window_state :: proc(s: ^Shell, key: Window_Key) -> (Window_State, bool) {
	entry := find_window_entry(s, key)
	if entry == nil || !entry.alive { return {}, false }
	win := entry_win(entry)
	if win == nil { return {}, false }
	return Window_State{
		active          = win.activated,
		maximized       = win.maximized,
		fullscreen      = win.fullscreen,
		resizing        = win.resizing,
		tiled           = win.tiled,
		decorations     = win.deco_mode,
		wm_capabilities = win.wm_capabilities,
	}, true
}

// csd_resize_edge_at hit-tests `(mouse_x, mouse_y)` against an inset
// `border_px` band around a `(view_w, view_h)` viewport and returns the
// matching 8-way resize edge (`.None` when inside the content area or outside
// the viewport).
csd_resize_edge_at :: proc(mouse_x, mouse_y, view_w, view_h, border_px: f32) -> pl.Window_Resize_Edge {
	if border_px <= 0 || view_w <= 0 || view_h <= 0 { return .None }
	if mouse_x < 0 || mouse_y < 0 || mouse_x >= view_w || mouse_y >= view_h { return .None }
	left   := mouse_x < border_px
	right  := mouse_x >= view_w - border_px
	top    := mouse_y < border_px
	bottom := mouse_y >= view_h - border_px
	if top && left { return .Top_Left }
	if top && right { return .Top_Right }
	if bottom && left { return .Bottom_Left }
	if bottom && right { return .Bottom_Right }
	if top { return .Top }
	if bottom { return .Bottom }
	if left { return .Left }
	if right { return .Right }
	return .None
}

// csd_resize_cursor maps an 8-way resize edge to its matching cursor shape.
csd_resize_cursor :: proc(edge: pl.Window_Resize_Edge) -> ui.Cursor_Shape {
	switch edge {
	case .Left, .Right:            return .Resize_EW
	case .Top, .Bottom:            return .Resize_NS
	case .Top_Left, .Bottom_Right: return .Resize_NWSE
	case .Top_Right, .Bottom_Left: return .Resize_NESW
	case .None:                    return .Arrow
	}
	return .Arrow
}

// shell_window_csd_resize_border handles 8-way resize hit-testing, cursor
// shape requests, and interactive resize initiation on press for a
// client-decorated (`.Client`) window. Returns `.None` (no-op) when the
// window is server-decorated, maximized, or fullscreen.
shell_window_csd_resize_border :: proc(s: ^Shell, key: Window_Key, ctx: ^ui.Context, border_dp: f32 = 6) -> pl.Window_Resize_Edge {
	if s == nil || ctx == nil { return .None }
	st, ok := shell_window_state(s, key)
	if !ok || st.decorations != .Client || st.maximized || st.fullscreen { return .None }
	edge := csd_resize_edge_at(
		f32(ctx.mouse.x), f32(ctx.mouse.y),
		f32(ctx.avail.x), f32(ctx.avail.y),
		f32(ui.dp(ctx, border_dp)),
	)
	if edge != .None {
		ui.cursor_request(ctx, csd_resize_cursor(edge))
		if ctx.press_this_frame && ctx.press_button == .Left {
			_ = shell_window_start_resize(s, key, edge)
		}
	}
	return edge
}

// shell_close_window tears a window down GPU-before-OS: target_detach
// runs before ui.destroy_context and pl.window_destroy. Called during
// the window's own build defers teardown until the build returns.
shell_close_window :: proc(s: ^Shell, key: Window_Key) {
	entry := find_window_entry(s, key)
	if entry == nil { return }
	if s.building_entry == entry {
		entry.close_after_build = true
		return
	}
	entry.alive = false
	shell_sync_window_count(s)
	for &se in entry.subsurfaces {
		if !se.alive { continue }
		se.alive = false
		if se.sub != nil { pl.subsurface_set_mapped(cast(^pl.Subsurface)se.sub, false) }
		vk_backend.subsurface_target_detach(&s.backend, se.target)
		if se.sub != nil { pl.subsurface_destroy(cast(^pl.Subsurface)se.sub); se.sub = nil }
	}
	delete(entry.subsurfaces)
	delete(entry.hole_scratch)
	delete(entry.sync_ids)
	if s.active_backend == .Software {
		sw_window_target_destroy(cast(^Sw_Window_Target)entry.sw_target, s.allocator)
		entry.sw_target = nil
	} else {
		vk_backend.target_detach(&s.backend, entry.target)
	}
	if s.disp != nil { pl.atspi_remove_window(wl_disp(s), u64(key)) }
	ui.destroy_context(&entry.ctx)
	r.cmdlist_free(&entry.present_cmds)
	delete(entry.thumb_scratch)
	pl.window_destroy(entry_win(entry))
	if len(entry.title) > 0 { delete(transmute([]u8)entry.title, s.allocator) }
	delete(entry.clip_pushed)
	delete(entry.primary_pushed)
	for i in 0..<len(s.windows) {
		if s.windows[i] == entry {
			ordered_remove(&s.windows, i)
			break
		}
	}
	free(entry, s.allocator)
}

// shell_set_window_backdrop applies a backdrop to a window, recreating
// its swapchain when the alpha mode changes, and returns the effective
// applied mode.
shell_set_window_backdrop :: proc(s: ^Shell, key: Window_Key, desc: pl.Window_Backdrop_Desc) -> pl.Window_Backdrop {
	entry := find_window_entry(s, key)
	if entry == nil { return .Opaque }
	eff := pl.window_set_backdrop(entry_win(entry), desc)
	entry.backdrop = eff
	// Main targets always request PRE_MULTIPLIED when supported, so a
	// backdrop switch only toggles the opaque layer-0 clear color.
	if s.active_backend != .Software {
		vk_backend.target_set_opaque_clear(&s.backend, entry.target, eff == .Opaque)
	}
	entry.sched.dirty = true
	return eff
}

// shell_window_backdrop_capabilities reports the backdrop modes the
// window's compositor supports (Opaque/Transparent always; Blur when
// ext-background-effect-v1 blur is advertised).
shell_window_backdrop_capabilities :: proc(s: ^Shell, key: Window_Key) -> bit_set[pl.Window_Backdrop] {
	entry := find_window_entry(s, key)
	if entry == nil { return {} }
	return pl.window_backdrop_capabilities(entry_win(entry))
}

// multi_poll_timeout_ms aggregates the pump timeout over live, visible
// windows: the minimum non-negative timeout, or -1 when all are idle.
multi_poll_timeout_ms :: proc(s: ^Shell, now_ms: i64) -> i32 {
	best: i32 = -1
	for e in s.windows {
		if e == nil || !e.alive || e.hidden || e.win == nil { continue }
		ew := entry_win(e)
		if ew.frame_pending && e.sched.presented_once { continue }
		t := schedule_poll_timeout_ms(e.sched, ew.configured, ew.resized || e.surface_resized, &e.ctx, now_ms)
		if t < 0 {
			t = frame_hook_overlay_timeout_ms(s, e.key, now_ms)
		} else {
			ov := frame_hook_overlay_timeout_ms(s, e.key, now_ms)
			if ov >= 0 && ov < t { t = ov }
		}
		if t < 0 { continue }
		if best < 0 || t < best { best = t }
	}
	return best
}

// close_request_respond applies a close-veto answer: Dismiss clears
// the request and dirties the window; Close marks it closed and
// returns false (the caller tears it down).
@(private)
close_request_respond :: proc(entry: ^Window_Entry, action: Close_Action) -> bool {
	if action == .Close {
		entry.alive = false
		return false
	}
	entry_win(entry).close_requested = false
	entry.sched.dirty = true
	return true
}

@(private)
translate_entry_events :: proc(s: ^Shell, entry: ^Window_Entry, on_app_event: App_Event_Proc = nil, app_state: rawptr = nil) -> bool {
	ctx := &entry.ctx
	win := entry_win(entry)
	had_events := false
	scale := pl.scale_f32(win)
	ptr_pos := entry.pointer_pos
	ctx.pointer_locked = pl.window_is_pointer_locked(win)
	for i := 0; i < len(win.events); i += 1 {
		if handled, queued := translate_ui_event(s, entry.key, win.events[:], i, scale, &ptr_pos, &entry.ime_preedit_shown); handled {
			if queued { had_events = true }
			continue
		}
		ev := &win.events[i]
		#partial switch ev.kind {
		case .Visibility_Changed:
			entry.hidden = !ev.pressed
			entry.hidden_built = false
			entry.sched.dirty = true
			had_events = true
		case .Drag_Enter, .Drag_Motion, .Drag_Leave, .Drag_Drop, .Drag_Drop_Failed, .Drag_Out_Ended:
			had_events = true
			kind: App_Event_Kind
			#partial switch ev.kind {
			case .Drag_Enter:       kind = .Drag_Enter
			case .Drag_Motion:      kind = .Drag_Motion
			case .Drag_Leave:       kind = .Drag_Leave
			case .Drag_Drop:        kind = .Drag_Drop
			case .Drag_Drop_Failed: kind = .Drag_Drop_Failed
			case .Drag_Out_Ended:   kind = .Drag_Out_Ended
			}
			px, py := ev.x * scale, ev.y * scale
			mime_buf: [5]string
			offered: []string = nil
			if s.disp != nil && (ev.kind == .Drag_Enter || ev.kind == .Drag_Motion) {
				offered = pl.dnd_offered_mimes(wl_disp(s), mime_buf[:])
			}
			drop_target: u64 = 0
			if ev.kind == .Drag_Enter || ev.kind == .Drag_Motion || ev.kind == .Drag_Drop {
				drop_target, _ = ui.drop_target_at(ctx, px, py)
			}
			if on_app_event != nil {
				ans := on_app_event(s, entry.key, App_Event{
					kind = kind,
					x = px, y = py,
					text = ev.text,
					mime = ev.mime,
					mimes = offered,
					drop_target = drop_target,
					accepted = ev.accepted,
				}, app_state)
				if s.disp != nil && (ev.kind == .Drag_Enter || ev.kind == .Drag_Motion) {
					_ = pl.dnd_answer(wl_disp(s), ans.kind == .Take, ans.mime)
				}
				if ev.kind == .Drag_Enter || ev.kind == .Drag_Motion {
					ctx.drop_hover = ans.kind == .Take ? drop_target : 0
				} else if ev.kind == .Drag_Leave || ev.kind == .Drag_Drop || ev.kind == .Drag_Drop_Failed {
					ctx.drop_hover = 0
				}
			} else {
				if s.disp != nil && (ev.kind == .Drag_Enter || ev.kind == .Drag_Motion) {
					_ = pl.dnd_answer(wl_disp(s), false)
				}
				if ev.kind == .Drag_Enter || ev.kind == .Drag_Motion ||
				   ev.kind == .Drag_Leave || ev.kind == .Drag_Drop || ev.kind == .Drag_Drop_Failed {
					ctx.drop_hover = 0
				}
			}
		case .Configure, .Close_Request:
		}
	}
	entry.pointer_pos = ptr_pos
	if s.disp != nil {
		for i in 0..<len(win.events) {
			pl.free_event_text(wl_disp(s), &win.events[i])
		}
	}
	clear(&win.events)
	return had_events
}

@(private = "file")
pushed_set :: proc(dst: ^[dynamic]u8, text: string) {
	clear(dst)
	append(dst, ..transmute([]u8)text)
}

@(private = "file")
bytes_equal_string :: proc(a: []u8, b: string) -> bool {
	return string(a) == b
}

@(private = "file")
service_clipboard_requests :: proc(s: ^Shell, ctx: ^ui.Context, clip_pushed: ^[dynamic]u8) -> bool {
	if s.disp == nil || ctx == nil { return false }
	woke := false
	if ctx.clipboard_paste_req {
		ctx.clipboard_paste_req = false
		if text, err := pl.clipboard_read(wl_disp(s), false, s.allocator); err == .None {
			// mirror the external clipboard without marking the local
			// buffer dirty (reading is not a new copy)
			pushed_set(&ctx.clipboard, text)
			if clip_pushed != nil { pushed_set(clip_pushed, text) }
			if len(text) > 0 {
				ui.push_event(ctx, ui.Event{kind = .Text, text = text})
				delete(transmute([]u8)text, s.allocator)
			}
			woke = true
		} else if err == .Io_Error {
			shell_report(s, "clipboard read failed")
		}
	}
	if ctx.primary_paste_req {
		ctx.primary_paste_req = false
		if text, err := pl.clipboard_read(wl_disp(s), true, s.allocator); err == .None {
			if len(text) > 0 {
				ui.push_event(ctx, ui.Event{kind = .Text, text = text})
				delete(transmute([]u8)text, s.allocator)
			}
			woke = true
		} else if err == .Io_Error {
			shell_report(s, "primary read failed")
		}
	}
	return woke
}

@(private)
sync_clipboard_out_ctx :: proc(s: ^Shell, ctx: ^ui.Context, clip_pushed, primary_pushed: ^[dynamic]u8) {
	disp := wl_disp(s)
	if disp == nil || ctx == nil { return }
	if ctx.clipboard_dirty {
		ctx.clipboard_dirty = false
		cur_clip := string(ctx.clipboard[:])
		if len(cur_clip) > 0 && pl.clipboard_write(disp, cur_clip, false) == .None {
			pushed_set(clip_pushed, cur_clip)
		}
	}
	cur_primary := string(ctx.primary[:])
	if !bytes_equal_string(primary_pushed[:], cur_primary) {
		if len(cur_primary) > 0 && pl.clipboard_write(disp, cur_primary, true) == .None {
			pushed_set(primary_pushed, cur_primary)
		}
	}
}

@(private = "file")
sync_ime_focus :: proc(s: ^Shell) {
	if s.disp == nil || !pl.ime_available(wl_disp(s)) { return }
	kb := wl_disp(s).keyboard_focus
	enabled := false
	rect: [4]i32
	if kb != nil {
		ic: ^ui.Context = nil
		iw: ^pl.Window = nil
		for e in s.windows {
			if e != nil && e.alive && entry_win(e) == kb && !e.hidden {
				ic = &e.ctx
				iw = entry_win(e)
				break
			}
		}
		if ic == nil && s.win != nil && wl_win(s) == kb && !wl_win(s).suspended && s.ctx.ime_key != 0 {
			ic = &s.ctx
			iw = wl_win(s)
		}
		if ic != nil && ic.ime_key != 0 {
			enabled = true
			scale := pl.scale_f32(iw)
			if scale <= 0 { scale = 1 }
			r := ic.ime_caret
			rw := i32(f32(r.w) / scale)
			rh := i32(f32(r.h) / scale)
			if rw < 1 { rw = 1 }
			if rh < 1 { rh = 1 }
			rect = {i32(f32(r.x) / scale), i32(f32(r.y) / scale), rw, rh}
		}
	}
	pl.ime_update(wl_disp(s), enabled, rect)
}

// shell_set_tray replaces the whole tray wish and returns its registration
// status.
shell_set_tray :: proc(s: ^Shell, wish: pl.Tray_Wish) -> pl.Tray_Status {
	if s == nil || s.disp == nil { return .Unavailable }
	st := pl.tray_set(wl_disp(s), wish)
	shell_sync_tray_active(s)
	return st
}

// shell_clear_tray hides and clears the system tray item.
shell_clear_tray :: proc(s: ^Shell) {
	if s == nil || s.disp == nil { return }
	pl.tray_clear(wl_disp(s))
	shell_sync_tray_active(s)
}

// shell_tray_status reports the current tray registration state.
shell_tray_status :: proc(s: ^Shell) -> pl.Tray_Status {
	if s == nil || s.disp == nil { return .Unavailable }
	return pl.tray_status(wl_disp(s))
}

// shell_set_shortcuts replaces the whole global shortcut wish list; the
// returned slice is Display-owned and valid until the next call.
shell_set_shortcuts :: proc(s: ^Shell, wishes: []pl.Shortcut_Wish) -> []pl.Shortcut_Bound {
	if s == nil || s.disp == nil { return nil }
	return pl.shortcuts_set(wl_disp(s), wishes)
}

// shell_start_drag starts an outgoing drag from window `key`.
shell_start_drag :: proc(s: ^Shell, key: Window_Key, payloads: []pl.Drag_Payload, icon: pl.Drag_Icon = {}) -> bool {
	entry := find_window_entry(s, key)
	if entry == nil || !entry.alive { return false }
	return pl.window_start_drag(entry_win(entry), payloads, icon)
}

// shell_window_ctx returns the UI context of a live window (nil if
// absent or closed), for hit-testing previous-frame geometry from
// shell hooks such as on_app_event.
shell_window_ctx :: proc(s: ^Shell, key: Window_Key) -> ^ui.Context {
	if s == nil { return nil }
	entry := find_window_entry(s, key)
	if entry == nil || !entry.alive { return nil }
	return &entry.ctx
}

// shell_request_activation asks the compositor to activate window `key`.
shell_request_activation :: proc(s: ^Shell, key: Window_Key) -> bool {
	entry := find_window_entry(s, key)
	if entry == nil || !entry.alive { return false }
	return pl.window_request_activation(entry_win(entry))
}

// shell_color_scheme returns the cached OS color scheme, querying the
// portal once on first use.
shell_color_scheme :: proc(s: ^Shell) -> pl.Color_Scheme {
	if s == nil || s.disp == nil { return .Unknown }
	return pl.appearance_color_scheme(wl_disp(s))
}

@(private)
deliver_global_app_events :: proc(s: ^Shell, state: rawptr, on_app_event: App_Event_Proc) -> bool {
	if s == nil || s.disp == nil { return false }
	delivered := false
	if len(wl_disp(s).tray_events) > 0 {
		for i in 0..<len(wl_disp(s).tray_events) {
			te := wl_disp(s).tray_events[i]
			if on_app_event != nil {
				kind := App_Event_Kind.Tray_Activate
				switch te.kind {
				case .Activate:       kind = .Tray_Activate
				case .Menu_Item:      kind = .Tray_Menu_Item
				case .Menu_Requested: kind = .Tray_Menu_Requested
				}
				_ = on_app_event(s, Window_Key(0), App_Event{kind = kind, item_id = te.item_id}, state)
				delivered = true
			}
		}
		clear(&wl_disp(s).tray_events)
	}
	if len(wl_disp(s).shortcut_events) > 0 {
		for i in 0..<len(wl_disp(s).shortcut_events) {
			se := &wl_disp(s).shortcut_events[i]
			if on_app_event != nil {
				_ = on_app_event(s, Window_Key(0), App_Event{kind = .Shortcut_Activated, shortcut_id = se.id}, state)
				delivered = true
			}
			pl.shortcut_event_free(wl_disp(s), se)
		}
		clear(&wl_disp(s).shortcut_events)
	}
	if scheme, changed := pl.appearance_take_change(wl_disp(s)); changed {
		if on_app_event != nil {
			_ = on_app_event(s, Window_Key(0), App_Event{kind = .Color_Scheme_Changed, color_scheme = scheme}, state)
			delivered = true
		}
	}
	if rm, changed := pl.appearance_take_reduced_motion_change(wl_disp(s)); changed {
		s.os_motion_scale = rm == .Reduced ? 0.0 : 1.0
		shell_apply_motion_scale(s)
		delivered = true
	}
	return delivered
}

@(private)
forward_atspi_actions :: proc(s: ^Shell) {
	if s == nil || s.disp == nil || len(wl_disp(s).atspi_actions) == 0 { return }
	for a in wl_disp(s).atspi_actions {
		entry := find_window_entry(s, Window_Key(a.win_key))
		if entry != nil && entry.alive {
			ui.push_sem_action(&entry.ctx, a.key, a.kind)
			entry.sched.dirty = true
		}
	}
	clear(&wl_disp(s).atspi_actions)
}

// shell_mark_all_dirty marks every live visible window dirty so the next
// tick rebuilds and presents all windows.
shell_mark_all_dirty :: proc(s: ^Shell) {
	if s == nil { return }
	s.single_sched.dirty = true
	for e in s.windows {
		if e != nil && e.alive && !e.hidden {
			e.sched.dirty = true
		}
	}
}

// shell_tick_multi runs one poll + dispatch + render iteration of the
// multi-window Wayland loop. Returns running = false when the shell should
// exit cleanly (quit requested or no live windows while not keep-alive).
// Optional `on_overlay` runs inside each window's frame right after `build`.
shell_tick_multi :: proc(
	s: ^Shell,
	start: time.Time,
	state: rawptr,
	build: Multi_Build_Proc,
	on_close: Close_Proc = nil,
	on_app_event: App_Event_Proc = nil,
	on_overlay: Multi_Build_Proc = nil,
	overlay_state: rawptr = nil,
) -> (running: bool, err: Error) {
	if sync.atomic_load(&s.quit_flag) != 0 { return false, .None }
	alive := shell_sync_window_count(s)
	if alive == 0 && !s.keep_alive_without_windows { return false, .None }
	if sync.atomic_exchange(&s.wake_flag, u32(0)) != 0 {
		shell_mark_all_dirty(s)
	}
	now_ms := i64(time.duration_milliseconds(time.diff(start, time.now())))
	timeout_ms := multi_poll_timeout_ms(s, now_ms)
	nd := pl.pump(wl_disp(s), timeout_ms)
	if nd < 0 { return false, .Display_Lost }
	if s.disp != nil {
		_ = pl.dbus_pump(wl_disp(s))
		shell_sync_tray_active(s)
	}
	if sync.atomic_load(&s.quit_flag) != 0 { return false, .None }
	if deliver_global_app_events(s, state, on_app_event) {
		shell_mark_all_dirty(s)
	}
	forward_atspi_actions(s)
	if take_cross_thread_wake(s) {
		shell_mark_all_dirty(s)
	}

	// Snapshot live window keys without per-tick heap allocation in the common <=16 window case.
	stack_keys: [16]Window_Key
	n_keys := 0
	dyn_keys: [dynamic]Window_Key
	defer delete(dyn_keys)
	for e in s.windows {
		if e == nil || !e.alive { continue }
		if len(dyn_keys) == 0 && n_keys < len(stack_keys) {
			stack_keys[n_keys] = e.key
			n_keys += 1
		} else {
			if len(dyn_keys) == 0 {
				dyn_keys = make([dynamic]Window_Key, 0, len(s.windows), s.allocator)
				append(&dyn_keys, ..stack_keys[:n_keys])
			}
			append(&dyn_keys, e.key)
		}
	}
	keys := len(dyn_keys) > 0 ? dyn_keys[:] : stack_keys[:n_keys]

	for key in keys {
		entry := find_window_entry(s, key)
		if entry == nil || !entry.alive { continue }
		win := entry_win(entry)

		if win.close_requested {
			action := Close_Action.Close
			if on_close != nil { action = on_close(s, key, state) }
			if !close_request_respond(entry, action) {
				shell_close_window(s, key)
				continue
			}
		}

		was_hidden := entry.hidden
		had_events := translate_entry_events(s, entry, on_app_event, state)
		sync_window_resize(win, &entry.surface_w, &entry.surface_h, &entry.surface_scale, &entry.surface_resized, &entry.sched, true)
		if was_hidden && !entry.hidden {
			pl.window_cancel_frame_callback(win)
		}
		entry.surface_configured = win.configured
		entry.surface_scale = pl.scale_f32(win)
		if entry.surface_resized || (had_events && len(entry.ctx.events) > 0) { entry.sched.dirty = true }
		if entry.hidden && entry.hidden_built && hidden_window_should_park(entry.hidden, entry.hidden_built, win) {
			continue
		}
		if win.frame_pending && entry.sched.presented_once { continue }

		now_ms = i64(time.duration_milliseconds(time.diff(start, time.now())))
		if !schedule_should_build(entry.sched, win.configured, entry.surface_resized, had_events, &entry.ctx, now_ms) &&
		   !frame_hook_overlay_needs_frame(s, entry.key, now_ms) {
			continue
		}
		status := shell_step_window(s, entry, build, state, now_ms, on_overlay, overlay_state)
		if entry.close_after_build {
			shell_close_window(s, key)
			continue
		}
		if !handle_step_status(status, win, &entry.surface_w, &entry.surface_h) {
			return false, .Device_Failed
		}
		if status != .Idle { entry.hidden_built = entry.hidden }
	}
	sync_ime_focus(s)
	if shell_sync_window_count(s) == 0 && !s.keep_alive_without_windows {
		return false, .None
	}
	return true, .None
}

// shell_run_multi drives all windows until none remain alive. Events
// wake the pump; a cross-thread wake marks visible windows dirty; hidden
// (suspended) windows are parked out of builds and timeout aggregation;
// close requests go through on_close (default Close) for veto handling.
// D-Bus is pumped non-blockingly each turn; tray/shortcut/color-scheme and
// drag events reach on_app_event, and AT-SPI2 actions are forwarded into
// each window's Context.
shell_run_multi :: proc(s: ^Shell, state: rawptr, build: Multi_Build_Proc, on_close: Close_Proc = nil, on_app_event: App_Event_Proc = nil) -> Error {
	start := time.now()
	if s.disp != nil { _ = pl.appearance_color_scheme(wl_disp(s)) }
	for {
		running, err := shell_tick_multi(s, start, state, build, on_close, on_app_event)
		if err != .None { return err }
		if !running { break }
	}
	return .None
}
