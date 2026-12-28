package shell

// Non-blocking frame stepping and platform-neutral surface lifecycle.
// OS hosts (Wayland desktop loops, Android ALooper/Choreographer in A2)
// call these instead of owning a poll loop; VkDevice, ui.Context, and app
// state stay alive across surface detach/reattach.

import "core:time"
import ui "chiib:ui"
import r "chiib:render"
import vk_backend "chiib:backends/vulkan"
import plat "chiib:platform"

// Step_Status is the outcome of one non-blocking frame-step call.
Step_Status :: enum u8 { Idle, Rendered, Skipped, Out_Of_Date, Device_Lost }

@(private = "file")
Step_Build_Adapter :: struct {
	build_multi:   Multi_Build_Proc,
	build_single:  Build_Proc,
	state:         rawptr,
	overlay_multi: Multi_Build_Proc,
	overlay_state: rawptr,
}

@(private = "file")
step_build_call :: proc(user: rawptr, s: ^Shell, key: Window_Key, ctx: ^ui.Context) {
	a := cast(^Step_Build_Adapter)user
	if a.build_multi != nil {
		a.build_multi(s, key, ctx, a.state)
	} else if a.build_single != nil {
		a.build_single(ctx, a.state)
	}
}

@(private = "file")
Step_Frame :: struct {
	key:              Window_Key,
	entry:            ^Window_Entry,
	ctx:              ^ui.Context,
	target:           ^vk_backend.Target_Handle,
	sched:            ^Frame_Schedule,
	surface_attached: bool,
	configured:       bool,
	resized:          ^bool,
	w, h:             i32,
	scale:            f32,
	transparent:      bool,
}

@(private = "file")
step_frame :: proc(s: ^Shell, f: Step_Frame, adapter: ^Step_Build_Adapter, now_ms: i64) -> Step_Status {
	if s == nil || f.ctx == nil || f.target == nil || f.sched == nil { return .Idle }
	if !f.surface_attached || !f.configured { return .Idle }
	resized := f.resized != nil && f.resized^

	hook := &s.frame_hook
	if hook.on_tick != nil {
		hook.on_tick(s, f.key, f.ctx, now_ms, hook.user)
	}
	overlay_ctx: ^ui.Context
	if hook.overlay.get_ctx != nil {
		overlay_ctx = hook.overlay.get_ctx(s, f.key, hook.user)
	}
	is_frozen := overlay_ctx != nil && hook.overlay.frozen != nil && hook.overlay.frozen(s, f.key, hook.user)
	app_needs_build := !is_frozen && schedule_should_build(f.sched^, true, resized, false, f.ctx, now_ms)
	overlay_wants := overlay_ctx != nil && (
		(hook.overlay.wants_frame != nil && hook.overlay.wants_frame(s, f.key, now_ms, hook.user)) ||
		len(overlay_ctx.events) > 0 ||
		ui.wake_due(overlay_ctx, now_ms) ||
		resized
	)
	if !app_needs_build && !overlay_wants { return .Idle }

	wake_reason: ui.Wake_Reason = .Inspect_Overlay
	if app_needs_build {
		wake_reason = schedule_wake_reason(f.sched^, true, resized, false, f.ctx, now_ms)
	}
	when ui.CHIIB_INSPECT {
		alloc_before := s.alloc_counter.alloc_count
	}
	if app_needs_build {
		f.sched.dirty = false
	}
	if f.resized != nil { f.resized^ = false }

	can_render := true
	if s.active_backend != .Software && f.target^ != vk_backend.INVALID_TARGET {
		if resized || !vk_backend.target_ready(&s.backend, f.target^) {
			if err := vk_backend.target_recreate(&s.backend, f.target^, f.w, f.h, f.transparent); err != .None {
				can_render = false
				shell_report(s, "swapchain recreate failed")
			}
		}
	}
	if f.w <= 0 || f.h <= 0 { return .Skipped }
	frame_w, frame_h := f.w, f.h
	if s.active_backend != .Software && f.target^ != vk_backend.INVALID_TARGET {
		if lw, lh := vk_backend.target_logical_size(&s.backend, f.target^); lw > 0 && lh > 0 {
			frame_w, frame_h = lw, lh
		}
	}

	effective_scale := shell_compose_scale(f.scale, s.ui_scale)
	build_us: u32 = 0
	frame_seq := s.frame_seq
	if app_needs_build {
		s.frame_seq += 1
		frame_seq = s.frame_seq
		if hook.on_frame_start != nil {
			hook.on_frame_start(s, f.key, f.ctx, frame_seq, now_ms, hook.user)
		}
		ui.begin_frame(f.ctx, {ui.Px(f32(frame_w)), ui.Px(f32(frame_h))}, effective_scale, now_ms)
		s.frame_clock += 1
		s.tcache.frame_no = s.frame_clock
		prev_building := s.building_entry
		if f.entry != nil { s.building_entry = f.entry }
		when ui.CHIIB_INSPECT {
			build_tok := ui.profile_pass_begin(f.ctx, .Build, "build")
			build_t0 := time.tick_now()
		}
		step_build_call(adapter, s, f.key, f.ctx)
		if !(f.entry != nil && f.entry.close_after_build) && adapter.overlay_multi != nil {
			adapter.overlay_multi(s, f.key, f.ctx, adapter.overlay_state)
		}
		when ui.CHIIB_INSPECT {
			build_us = u32(max(i64(time.tick_since(build_t0)) / i64(time.Microsecond), 0))
			ui.profile_span_end(f.ctx, build_tok)
		}
		s.building_entry = prev_building
		if f.entry != nil && f.entry.close_after_build { return .Skipped }
		_ = ui.end_frame(f.ctx)
		report_frame_diagnostics(s, f.ctx)
	}

	// Build separate overlay context (natural app-first order; idle-preserving when
	// only overlay_wants is true while app is idle or frozen).
	submit_cmds := &f.ctx.cmds
	if overlay_ctx != nil && hook.overlay.build != nil {
		when ui.CHIIB_INSPECT {
			ov_t0 := time.tick_now()
		}
		ui.begin_frame(overlay_ctx, {ui.Px(f32(frame_w)), ui.Px(f32(frame_h))}, effective_scale, now_ms)
		hook.overlay.build(s, f.key, overlay_ctx, f.ctx, hook.user)
		_ = ui.end_frame(overlay_ctx)

		present_cl := f.entry != nil ? &f.entry.present_cmds : &s.single_present_cmds
		r.cmdlist_reset(present_cl)
		base_cmds := &f.ctx.cmds
		if hook.overlay.replay_cmds != nil {
			if rc := hook.overlay.replay_cmds(s, f.key, hook.user); rc != nil {
				base_cmds = rc
			}
		}
		r.cmdlist_append(present_cl, base_cmds)
		r.cmdlist_append(present_cl, &overlay_ctx.cmds)
		submit_cmds = present_cl
		when ui.CHIIB_INSPECT {
			if app_needs_build {
				ov_us := u32(max(i64(time.tick_since(ov_t0)) / i64(time.Microsecond), 0))
				ui.profile_add_pause_us(f.ctx, ov_us)
			}
		}
	}

	status: Step_Status = .Skipped
	render_us: u32 = 0
	if can_render {
		if s.before_present != nil { s.before_present(s, f.entry) }
		when ui.CHIIB_INSPECT {
			render_tok: ui.Profile_Span_Token
			render_t0: time.Tick
			if app_needs_build {
				render_tok = ui.profile_pass_begin(f.ctx, .Render, "render")
				render_t0 = time.tick_now()
			}
		}
		res: vk_backend.Frame_Result
		if s.active_backend == .Software {
			if s.present_software != nil {
				res = s.present_software(s, f.entry, submit_cmds, frame_w, frame_h, f.transparent)
			} else {
				res = .Ok
			}
		} else {
			res = vk_backend.render_frame_to(&s.backend, f.target^, submit_cmds, &s.tcache)
		}
		when ui.CHIIB_INSPECT {
			if app_needs_build {
				render_us = u32(max(i64(time.tick_since(render_t0)) / i64(time.Microsecond), 0))
				ui.profile_span_end(f.ctx, render_tok)
			}
		}
		if s.after_present != nil { s.after_present(s, f.entry) }
		status = apply_render_frame_result(f.sched, f.resized, res)
	}

	if app_needs_build {
		timings := f.ctx.pass_timings
		timings.build_us = build_us
		timings.render_us = render_us
		f.ctx.pass_timings = timings
		alloc_delta: u32 = 0
		when ui.CHIIB_INSPECT {
			alloc_delta = u32(s.alloc_counter.alloc_count - alloc_before)
		}
		stats := ui.arena_stats(f.ctx, alloc_delta)
		if f.entry != nil {
			f.entry.last_wake_reason = wake_reason
			f.entry.last_timings = timings
			f.entry.last_arena_stats = stats
		} else {
			s.single_wake_reason = wake_reason
			s.single_timings = timings
			s.single_arena_stats = stats
		}
		if hook.on_frame != nil {
			hook.on_frame(s, f.key, Frame_Observation{
				ctx       = f.ctx,
				cmds      = &f.ctx.cmds,
				frame_seq = frame_seq,
				w         = frame_w,
				h         = frame_h,
				scale     = effective_scale,
				now_ms    = now_ms,
				wake      = wake_reason,
				timings   = timings,
				arena     = stats,
			}, hook.user)
		}
	}
	return status
}

// apply_render_frame_result folds one render result into the schedule and
// resize latch. Out_Of_Date (including Android SUBOPTIMAL_KHR rotation)
// latches resized so the next shell_step_window recreates the swapchain
// even when target_ready still reports true.
@(private)
apply_render_frame_result :: proc(sched: ^Frame_Schedule, resized: ^bool, res: vk_backend.Frame_Result) -> Step_Status {
	switch res {
	case .Ok:
		sched.presented_once = true
		return .Rendered
	case .Skipped:
		return .Skipped
	case .Out_Of_Date:
		sched.dirty = true
		if resized != nil { resized^ = true }
		return .Out_Of_Date
	case .Device_Lost:
		return .Device_Lost
	}
	return .Skipped
}

// shell_step_window advances one Window_Entry by at most one frame without
// blocking. It runs the dirty/wake gate, frame build, end_frame, render and
// present, and reports the typed outcome; platform hosts handle timers/pumps
// and Out_Of_Date recreation policy around it.
shell_step_window :: proc(s: ^Shell, entry: ^Window_Entry, build: Multi_Build_Proc, state: rawptr, now_ms: i64, on_overlay: Multi_Build_Proc = nil, overlay_state: rawptr = nil) -> Step_Status {
	if s == nil || entry == nil || !entry.alive { return .Idle }
	adapter := Step_Build_Adapter{
		build_multi   = build,
		state         = state,
		overlay_multi = on_overlay,
		overlay_state = overlay_state,
	}
	f := Step_Frame{
		key = entry.key,
		entry = entry,
		ctx = &entry.ctx,
		target = &entry.target,
		sched = &entry.sched,
		surface_attached = entry.surface_attached,
		configured = entry.surface_configured,
		resized = &entry.surface_resized,
		w = entry.surface_w,
		h = entry.surface_h,
		scale = entry.surface_scale,
		transparent = entry.backdrop != .Opaque,
	}
	return step_frame(s, f, &adapter, now_ms)
}

// shell_step advances the shell's single-window context by at most one
// frame without blocking (for hosts that drive one window).
shell_step :: proc(s: ^Shell, build: Build_Proc, state: rawptr, now_ms: i64) -> Step_Status {
	if s == nil { return .Idle }
	adapter := Step_Build_Adapter{build_single = build, state = state}
	f := Step_Frame{
		key = Window_Key(1),
		ctx = &s.ctx,
		target = &s.backend.default_target,
		sched = &s.single_sched,
		surface_attached = s.single_surface_attached,
		configured = s.single_surface_configured,
		resized = &s.single_surface_resized,
		w = s.single_surface_w,
		h = s.single_surface_h,
		scale = s.single_surface_scale,
	}
	return step_frame(s, f, &adapter, now_ms)
}

// shell_step_multi advances every live visible window once without blocking.
// The aggregate status prioritizes Device_Lost, Out_Of_Date, Rendered,
// Skipped, then Idle. Callers handle close_after_build after the call.
shell_step_multi :: proc(s: ^Shell, build: Multi_Build_Proc, state: rawptr, now_ms: i64) -> Step_Status {
	if s == nil { return .Idle }
	worst: Step_Status = .Idle
	rank :: proc(st: Step_Status) -> int {
		switch st {
		case .Idle: return 0
		case .Skipped: return 1
		case .Rendered: return 2
		case .Out_Of_Date: return 3
		case .Device_Lost: return 4
		}
		return 0
	}
	for e in s.windows {
		if e == nil || !e.alive || e.hidden { continue }
		st := shell_step_window(s, e, build, state, now_ms)
		if rank(st) > rank(worst) { worst = st }
	}
	return worst
}

@(private = "package")
init_window_entry :: proc(s: ^Shell, entry: ^Window_Entry, key: Window_Key) {
	alloc := shell_effective_allocator(s)
	entry.key = key
	entry.alive = true
	entry.target = vk_backend.INVALID_TARGET
	entry.backdrop = .Opaque
	entry.sched = Frame_Schedule{dirty = true, presented_once = false}
	entry.clip_pushed.allocator = alloc
	entry.primary_pushed.allocator = alloc
	entry.subsurfaces.allocator = alloc
	entry.hole_scratch.allocator = alloc
	entry.sync_ids.allocator = alloc
	ui.init(&entry.ctx, alloc)
	entry.ctx.measure_proc = shell_measure
	entry.ctx.measure_font_size = 16
	entry.ctx.text_cache = &s.tcache
	entry.ctx.default_font = s.font_body
	entry.ctx.motion_scale = shell_effective_motion_scale(s)
}

// shell_window_attach_surface attaches or resizes the native surface of
// window `key`, creating a Window_Entry if absent. A Native_Surface with
// backend .None attaches a headless target (no swapchain; offscreen render).
// Existing ui.Context/app state survives reattachment.
shell_window_attach_surface :: proc(s: ^Shell, key: Window_Key, surf: plat.Native_Surface, w, h: i32, scale: f32) -> bool {
	if s == nil || key == 0 { return false }
	entry := find_window_entry(s, key)
	if entry == nil {
		alloc := s.allocator
		if alloc.procedure == nil { alloc = context.allocator }
		entry = new(Window_Entry, alloc)
		init_window_entry(s, entry, key)
		if s.windows.allocator.procedure == nil { s.windows.allocator = alloc }
		if u64(key) > s.next_window_key { s.next_window_key = u64(key) }
		append(&s.windows, entry)
	}
	if entry.surface_attached {
		same := entry.native_surface.backend == surf.backend &&
			entry.native_surface.display == surf.display &&
			entry.native_surface.surface == surf.surface &&
			entry.native_surface.translucent == surf.translucent
		if same {
			if w != entry.surface_w || h != entry.surface_h || scale != entry.surface_scale {
				entry.surface_w = w
				entry.surface_h = h
				entry.surface_scale = scale
				entry.surface_resized = true
				entry.sched.dirty = true
			}
			return true
		}
		shell_window_detach_surface(s, key)
	}
	entry.native_surface = surf
	entry.surface_w = w
	entry.surface_h = h
	entry.surface_scale = scale
	entry.surface_resized = false
	entry.sched.presented_once = false
	if surf.backend == .None || s.active_backend == .Software {
		entry.target = vk_backend.INVALID_TARGET
		entry.surface_attached = true
		entry.surface_configured = true
		entry.sched.dirty = true
		return true
	}
	th, err := vk_backend.target_attach(&s.backend, surf, entry.backdrop != .Opaque || surf.translucent)
	if err != .None {
		entry.native_surface = {}
		entry.surface_attached = false
		entry.surface_configured = false
		return false
	}
	entry.target = th
	entry.surface_attached = true
	entry.surface_configured = true
	entry.sched.dirty = true
	return true
}

// shell_window_detach_surface releases a window's Vulkan surface/swapchain
// while preserving VkDevice, ui.Context, and app state for later reattach.
shell_window_detach_surface :: proc(s: ^Shell, key: Window_Key) {
	entry := find_window_entry(s, key)
	if entry == nil { return }
	if s.active_backend != .Software && entry.target != vk_backend.INVALID_TARGET {
		vk_backend.target_detach(&s.backend, entry.target)
		entry.target = vk_backend.INVALID_TARGET
	}
	entry.native_surface = {}
	entry.surface_attached = false
	entry.surface_configured = false
	entry.surface_resized = false
	entry.sched.presented_once = false
}

// shell_window_set_safe_insets updates a window's OS-reserved content insets
// (physical px) and marks the window dirty (Bucket C; no auto-wake).
shell_window_set_safe_insets :: proc(s: ^Shell, key: Window_Key, insets: plat.Safe_Insets) {
	entry := find_window_entry(s, key)
	if entry == nil { return }
	ui.set_safe_insets(&entry.ctx, ui.Insets{
		top = insets.top,
		right = insets.right,
		bottom = insets.bottom,
		left = insets.left,
	})
	entry.sched.dirty = true
}
