package wayland

// Pointer lock (zwp_pointer_constraints_v1) and relative pointer motion
// (zwp_relative_pointer_manager_v1). Both globals are optional: when absent
// on a compositor, window_set_pointer_lock returns false and callers fall
// back to normal absolute pointer deltas.

import "base:runtime"

// relative_pointer_setup binds zwp_relative_pointer_v1 once both the
// manager global and wl_pointer have arrived. Idempotent.
@(private)
relative_pointer_setup :: proc(disp: ^Display) {
	if disp == nil || disp.rel_pointer != nil { return }
	if disp.rel_ptr_mgr == nil || disp.pointer == nil { return }
	disp.rel_pointer = zwp_relative_pointer_manager_v1_get_relative_pointer(disp.rel_ptr_mgr, disp.pointer)
	if disp.rel_pointer != nil {
		wl_proxy_add_listener(disp.rel_pointer, &relative_pointer_listener, disp)
	}
}

// pointer_lock_supported reports whether the compositor advertised both
// zwp_pointer_constraints_v1 and zwp_relative_pointer_manager_v1.
pointer_lock_supported :: proc(disp: ^Display) -> bool {
	if disp == nil { return false }
	return disp.ptr_constraints_mgr != nil && disp.rel_ptr_mgr != nil && disp.pointer != nil
}

// window_is_pointer_locked reports whether the compositor currently holds
// an active pointer lock on `win`.
window_is_pointer_locked :: proc(win: ^Window) -> bool {
	if win == nil || win.disp == nil { return false }
	return win.disp.pointer_locked && win.disp.locked_window == win
}

// window_set_pointer_lock requests or releases a pointer lock on `win`.
// Returns true when locked (or lock requested) and false when unlocked or
// unsupported by the compositor. Hides the OS cursor while locked and
// restores cursor_dirty on unlock.
window_set_pointer_lock :: proc(win: ^Window, lock: bool) -> bool {
	if win == nil || win.disp == nil { return false }
	disp := win.disp
	if !lock {
		if disp.locked_window == win {
			pointer_lock_release(disp)
		}
		return false
	}
	if !pointer_lock_supported(disp) || win.surface == nil {
		return false
	}
	if disp.locked_pointer != nil && disp.locked_window == win {
		return true
	}
	if disp.locked_pointer != nil {
		pointer_lock_release(disp)
	}
	lp := zwp_pointer_constraints_v1_lock_pointer(
		disp.ptr_constraints_mgr,
		win.surface,
		disp.pointer,
		nil,
		ZWP_POINTER_CONSTRAINTS_LIFETIME_ONESHOT,
	)
	if lp == nil { return false }
	disp.locked_pointer = lp
	disp.locked_window = win
	disp.pointer_locked = false
	wl_proxy_add_listener(lp, &locked_pointer_listener, disp)
	if disp.pointer != nil && disp.pointer_focus == win {
		wl_pointer_set_cursor(disp.pointer, disp.ptr_enter_serial, nil, 0, 0)
	}
	return true
}

@(private)
pointer_lock_release :: proc(disp: ^Display) {
	if disp == nil { return }
	was_locked := disp.locked_pointer != nil || disp.pointer_locked
	if disp.locked_pointer != nil {
		zwp_locked_pointer_v1_destroy(disp.locked_pointer)
		disp.locked_pointer = nil
	}
	disp.locked_window = nil
	disp.pointer_locked = false
	if was_locked {
		disp.cursor_dirty = true
	}
}

@(private)
pointer_lock_forget_window :: proc(disp: ^Display, win: ^Window) {
	if disp == nil || win == nil { return }
	if disp.locked_window == win {
		pointer_lock_release(disp)
	}
}

@(private)
pointer_lock_disconnect :: proc(disp: ^Display) {
	if disp == nil { return }
	pointer_lock_release(disp)
	if disp.rel_pointer != nil {
		zwp_relative_pointer_v1_destroy(disp.rel_pointer)
		disp.rel_pointer = nil
	}
	if disp.rel_ptr_mgr != nil {
		zwp_relative_pointer_manager_v1_destroy(disp.rel_ptr_mgr)
		disp.rel_ptr_mgr = nil
	}
	if disp.ptr_constraints_mgr != nil {
		zwp_pointer_constraints_v1_destroy(disp.ptr_constraints_mgr)
		disp.ptr_constraints_mgr = nil
	}
}

@(private = "file")
on_locked_pointer_locked :: proc "c" (data: rawptr, lp: ^zwp_locked_pointer_v1) {
	context = runtime.default_context()
	disp := cast(^Display)data
	if disp == nil || disp.locked_pointer != lp { return }
	disp.pointer_locked = true
	if disp.pointer != nil && disp.locked_window != nil && disp.pointer_focus == disp.locked_window {
		wl_pointer_set_cursor(disp.pointer, disp.ptr_enter_serial, nil, 0, 0)
	}
}

@(private = "file")
on_locked_pointer_unlocked :: proc "c" (data: rawptr, lp: ^zwp_locked_pointer_v1) {
	context = runtime.default_context()
	disp := cast(^Display)data
	if disp == nil || disp.locked_pointer != lp { return }
	// Oneshot lock is defunct once unlocked; destroy proxy cleanly.
	pointer_lock_release(disp)
}

@(private = "file")
locked_pointer_listener := Locked_Pointer_Listener{
	locked   = on_locked_pointer_locked,
	unlocked = on_locked_pointer_unlocked,
}

@(private = "file")
on_rel_ptr_motion :: proc "c" (
	data: rawptr,
	rp: ^zwp_relative_pointer_v1,
	utime_hi, utime_lo: u32,
	dx, dy, dx_unaccel, dy_unaccel: wl_fixed,
) {
	context = runtime.default_context()
	_, _, _, _, _ = rp, utime_hi, utime_lo, dx_unaccel, dy_unaccel
	disp := cast(^Display)data
	if disp == nil { return }
	win := disp.locked_window
	if win == nil { win = disp.pointer_focus }
	if win == nil || !disp.pointer_locked { return }
	ev := Platform_Event{
		kind    = .Pointer_Relative_Move,
		x       = wl_fixed_to_f32(dx),
		y       = wl_fixed_to_f32(dy),
		mods    = disp.mods,
		time_ms = u32((u64(utime_hi) << 32 | u64(utime_lo)) / 1000),
		frame   = disp.ptr_frame_no,
	}
	dispatch_raw_or_queue(disp, win, ev)
}

// display_set_raw_pointer_hook installs an optional synchronous pre-UI hook
// invoked from pump() on pointer, relative-pointer, and tablet events.
display_set_raw_pointer_hook :: proc(disp: ^Display, cb: Raw_Pointer_Hook, user: rawptr) {
	if disp == nil { return }
	disp.raw_pointer_cb = cb
	disp.raw_pointer_user = user
}

@(private)
dispatch_raw_or_queue :: proc(disp: ^Display, win: ^Window, ev: Platform_Event) {
	if disp == nil || win == nil { return }
	if disp.raw_pointer_cb != nil && disp.raw_pointer_cb(win, ev, disp.raw_pointer_user) {
		return
	}
	append(&win.events, ev)
}

// window_set_tearing_hint attaches or updates wp_tearing_control_v1 on `win`.
// INVARIANT (tearing-control-v1 spec): ONLY call this on surfaces whose
// commits are managed directly by the client (e.g. wl_shm software targets).
// Never call on Vulkan WSI surfaces: Mesa WSI creates wp_tearing_control_v1
// internally for VK_PRESENT_MODE_IMMEDIATE_KHR, and a duplicate object raises
// tearing_control_exists.
window_set_tearing_hint :: proc(win: ^Window, async_present: bool) -> bool {
	if win == nil || win.disp == nil || win.surface == nil { return false }
	if win.disp.tearing_mgr == nil { return false }
	if win.tearing_ctrl == nil {
		if !async_present { return true }
		win.tearing_ctrl = wp_tearing_control_manager_v1_get_tearing_control(win.disp.tearing_mgr, win.surface)
		if win.tearing_ctrl == nil { return false }
	}
	if win.tearing_async != async_present {
		win.tearing_async = async_present
		hint := async_present ? WP_TEARING_HINT_ASYNC : WP_TEARING_HINT_VSYNC
		wp_tearing_control_v1_set_presentation_hint(win.tearing_ctrl, hint)
	}
	return true
}

@(private = "file")
relative_pointer_listener := Relative_Pointer_Listener{
	relative_motion = on_rel_ptr_motion,
}
