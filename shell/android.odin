#+build linux:android
package shell

// Android shell host. Owns a single primary Window_Entry driven
// by the Java UI thread (Choreographer via platform/android JNI) while the
// VkDevice, text cache, and ui.Context survive surface detach/reattach.
// The @(init) hook below registers callbacks with the platform/android JNI
// bridge (JNI_OnLoad + exported Java_* entry points).

import "core:log"
import "core:mem"
import "core:sync"
import "core:time"
import ui "chiib:ui"
import vk_backend "chiib:backends/vulkan"
import plat "chiib:platform"
import t "chiib:text"
import and "chiib:platform/android"

// Android_App_Config carries the callbacks an Android app registers with
// the Java host. All callbacks run on the UI thread; on_pause/on_resume are
// optional lifecycle hooks for parking media playback. The primary
// SurfaceView is translucent by default so .Underlay subsurfaces can punch
// through; set opaque_surface = true for opaque-only apps to avoid alpha
// composition overhead.
Android_App_Config :: struct {
	build:     and.Build_Proc,
	init:      and.Init_Proc,
	deinit:    and.Deinit_Proc,
	on_pause:  and.Lifecycle_Proc,
	on_resume: and.Lifecycle_Proc,
	on_surface_destroyed:     and.Lifecycle_Proc,
	on_configuration_changed: and.Lifecycle_Proc,
	on_deep_link:             and.Deep_Link_Proc,
	on_save_state:            and.Save_State_Proc,
	on_restore_state:         and.Restore_State_Proc,
	state:                    rawptr,
	opaque_surface:           bool,
}

// android_register_app_config registers the app callback table including
// optional on_pause/on_resume lifecycle hooks, deep-link/state-restoration
// callbacks, and surface format policy.
android_register_app_config :: proc "contextless" (cfg: Android_App_Config) {
	and.android_register_app(cfg.build, cfg.init, cfg.deinit, cfg.state,
		cfg.on_pause, cfg.on_resume, cfg.on_surface_destroyed, cfg.opaque_surface,
		cfg.on_configuration_changed, cfg.on_deep_link, cfg.on_save_state, cfg.on_restore_state)
}

// shell_handle returns a thread-safe wake handle for worker threads.
shell_handle :: proc(s: ^Shell) -> Shell_Handle {
	return Shell_Handle{wake_flag = &s.wake_flag}
}

// handle_request_frame requests a frame from any thread via the Android
// ALooper eventfd (no JNI attachment required).
handle_request_frame :: proc(h: Shell_Handle) {
	if h.wake_flag != nil { sync.atomic_store(h.wake_flag, u32(1)) }
	and.android_request_frame_any_thread()
}

// shell_mark_all_dirty wakes the Android render loop for the next frame.
shell_mark_all_dirty :: proc(s: ^Shell) {
	if s == nil { return }
	handle_request_frame(shell_handle(s))
}

@(private = "file")
ANDROID_WINDOW_KEY :: Window_Key(1)

@(private = "file")
Android_Host_State :: struct {
	shell:                Shell,
	entry:                ^Window_Entry,
	allocator:            mem.Allocator,
	logger:               log.Logger,
	build:                and.Build_Proc,
	app_state:            rawptr,
	app_deinit:           and.Deinit_Proc,
	app_pause:            and.Lifecycle_Proc,
	app_resume:           and.Lifecycle_Proc,
	app_surface_destroyed:     and.Lifecycle_Proc,
	app_configuration_changed: and.Lifecycle_Proc,
	app_deep_link:             and.Deep_Link_Proc,
	app_save_state:            and.Save_State_Proc,
	app_restore_state:         and.Restore_State_Proc,
	resumed:              bool,
	initialized:          bool,
	insets:               plat.Safe_Insets,
	has_insets:           bool,
	prev_ime_key:         u64,
	surface_w:            i32,
	surface_h:            i32,
	idle_logged:          bool,
	frames_since_idle:    u64,
	total_frames:         u64,
	create_tick:          time.Tick,
	logged_swap:          bool,
	logged_target:        vk_backend.Target_Handle,
	logged_pre_transform: u32,
	logged_logical_w:     i32,
	logged_logical_h:     i32,
	logged_color_emoji:   bool,
	last_vote_hz:         f32,
	last_vote_fixed:      bool,
	vote_sent:            bool,
	last_timeout_ms:      i32,
}

@(private = "file")
g_android_host: Android_Host_State

@(private = "file")
android_logger_proc :: proc(data: rawptr, level: log.Level, text: string, options: log.Options, location := #caller_location) {
	_, _, _ = data, options, location
	switch level {
	case .Error, .Fatal:
		and.android_log_error(text)
	case .Warning:
		and.android_log_warn(text)
	case .Info, .Debug:
		and.android_log_info(text)
	}
}

// android_log_logger returns a core:log.Logger forwarding to Android logcat.
android_log_logger :: proc(lowest := log.Level.Info) -> log.Logger {
	return log.Logger{
		procedure    = android_logger_proc,
		lowest_level = lowest,
	}
}

// shell_android_set_logger overrides the logger used across Android JNI host
// callbacks (default: android_log_logger()).
shell_android_set_logger :: proc(logger: log.Logger) {
	g_android_host.logger = logger
}

@(private = "file")
host_logger :: proc(host: ^Android_Host_State) -> log.Logger {
	if host != nil && host.logger.procedure != nil {
		return host.logger
	}
	return android_log_logger()
}

// shell_android_init initializes the shared text cache, Android system-font
// roles, ui.Context, and the Vulkan 1.3 device once per activity/process.
// It logs the mobile GPU capability banner to logcat.
@(private = "file")
android_before_present :: proc(s: ^Shell, entry: ^Window_Entry) {
	start_subsurface_geometry_sync(s, entry)
}

@(private = "file")
host_sync_frame_rate :: proc(host: ^Android_Host_State, timeout_ms: i32) {
	if host == nil || host.entry == nil { return }
	host.last_timeout_ms = timeout_ms
	hz, fixed := effective_frame_rate_vote(host.entry.frame_rate_hint, timeout_ms)
	if !host.vote_sent || hz != host.last_vote_hz || fixed != host.last_vote_fixed {
		host.vote_sent = true
		host.last_vote_hz = hz
		host.last_vote_fixed = fixed
		and.android_activity_set_frame_rate(hz, fixed)
	}
}

@(private = "file")
android_on_frame_rate_hint :: proc(s: ^Shell, entry: ^Window_Entry) {
	_ = s
	if !g_android_host.initialized || g_android_host.entry != entry { return }
	host_sync_frame_rate(&g_android_host, g_android_host.last_timeout_ms)
}

@(private = "file")
android_after_present :: proc(s: ^Shell, entry: ^Window_Entry) {
	end_subsurface_geometry_sync(s, entry)
}

shell_android_init :: proc(s: ^Shell, allocator: mem.Allocator) -> Error {
	if s == nil { return .Device_Failed }
	alloc := allocator
	if alloc.procedure == nil { alloc = context.allocator }
	s.allocator = alloc
	s.windows.allocator = alloc
	s.clip_pushed.allocator = alloc
	s.primary_pushed.allocator = alloc
	s.wake_flag = 0
	s.next_window_key = 0
	s.next_subsurface_id = 0
	s.frame_clock = 0
	s.svg_cache = {}
	s.motion_override = nil
	s.os_motion_scale = 1.0
	s.ui_scale = 1.0
	s.before_present = android_before_present
	s.after_present = android_after_present
	s.on_frame_rate_hint = android_on_frame_rate_hint
	if context.logger.procedure == nil || context.logger.procedure == log.nil_logger_proc {
		context.logger = android_log_logger()
	}

	if terr := t.init(&s.tcache, alloc); terr != .None {
		return .Device_Failed
	}
	if ferr := shell_load_font(s, ""); ferr != .None {
		t.deinit(&s.tcache)
		return ferr
	}
	ui.init(&s.ctx, alloc)
	s.ctx.measure_proc = shell_measure
	s.ctx.measure_font_size = 16
	s.ctx.text_cache = &s.tcache
	s.ctx.default_font = s.font_body

	validation := #config(CHIIB_ANDROID_VALIDATION, false)
	if berr := vk_backend.device_create(&s.backend, alloc, true, validation); berr != .None {
		log.errorf("[chiib/shell] vk_backend.device_create failed: %v", berr)
		ui.destroy_context(&s.ctx)
		t.deinit(&s.tcache)
		return .Device_Failed
	}
	s.active_backend = .Vulkan
	shell_apply_motion_scale(s)

	b := &s.backend
	major := b.api_version >> 22
	minor := (b.api_version >> 12) & 0x3FF
	log.infof(
		"[chiib/shell] Vulkan device: %s api=%d.%d tex_limit=%d tex_capacity=%d dualSrcBlend=%v anisotropy=%v dynamicRendering=%v synchronization2=%v updateAfterBind=%v validation=%v",
		vk_backend.device_name(b), major, minor, b.tex_limit, b.tex_capacity,
		b.has_dual_src_blend, b.has_anisotropy, b.has_dynamic_rendering,
		b.has_synchronization2, b.has_update_after_bind, b.validation_enabled)
	log.infof("[chiib/shell] fonts: body=%v mono=%v", s.font_body, s.font_mono)
	return .None
}

// shell_android_deinit tears down all entry GPU targets before their
// contexts, then releases the backend, text cache, and shell contexts.
shell_android_deinit :: proc(s: ^Shell) {
	if s == nil { return }
	for e in s.windows {
		if e == nil { continue }
		shell_android_teardown_subsurfaces(e)
		if e.target != vk_backend.INVALID_TARGET {
			vk_backend.target_detach(&s.backend, e.target)
			e.target = vk_backend.INVALID_TARGET
		}
		e.surface_attached = false
		ui.destroy_context(&e.ctx)
		delete(e.clip_pushed)
		delete(e.primary_pushed)
		delete(e.subsurfaces)
		delete(e.hole_scratch)
		delete(e.sync_ids)
		free(e, s.allocator)
	}
	delete(s.windows)
	s.windows = {}
	svg_cache_destroy(&s.svg_cache, s)
	vk_backend.backend_deinit(&s.backend)
	t.deinit(&s.tcache)
	ui.destroy_context(&s.ctx)
	delete(s.clip_pushed)
	delete(s.primary_pushed)
}

// shell_android_shell returns the process-wide Android shell instance
// (nil before create/after destroy). UI-thread only.
shell_android_shell :: proc() -> ^Shell {
	if g_android_host.shell.allocator.procedure == nil { return nil }
	return &g_android_host.shell
}

// shell_android_window_key returns the Android host's single primary
// window key (valid while the shell is initialized).
shell_android_window_key :: proc() -> Window_Key {
	return ANDROID_WINDOW_KEY
}

// shell_android_display_size reports the current target's physical
// swapchain extent and upright logical size (0,0 before the first
// swapchain creation).
shell_android_display_size :: proc() -> (physical_w, physical_h, logical_w, logical_h: i32) {
	h := &g_android_host
	if !h.initialized || h.entry == nil || h.entry.target == vk_backend.INVALID_TARGET {
		return 0, 0, 0, 0
	}
	idx := int(h.entry.target)
	if idx < 0 || idx >= len(h.shell.backend.targets) { return 0, 0, 0, 0 }
	tg := &h.shell.backend.targets[idx]
	if !tg.alive { return 0, 0, 0, 0 }
	return i32(tg.swap_extent.width), i32(tg.swap_extent.height), tg.logical_w, tg.logical_h
}

@(private = "file")
host_attach_surface :: proc(win: rawptr, w, h: i32, density: f32) {
	host := &g_android_host
	context.logger = host_logger(host)
	if !host.initialized || win == nil || w <= 0 || h <= 0 { return }
	host.surface_w = w
	host.surface_h = h
	surf := plat.Native_Surface{
		backend = .Android,
		surface = win,
		translucent = and.android_native_window_translucent(win),
	}
	if !shell_window_attach_surface(&host.shell, ANDROID_WINDOW_KEY, surf, w, h, density) {
		log.error("[chiib/shell] android host: shell_window_attach_surface failed")
		return
	}
	host.entry = find_window_entry(&host.shell, ANDROID_WINDOW_KEY)
	if host.entry != nil {
		if host.entry.target != vk_backend.INVALID_TARGET {
			vk_backend.target_set_opaque_clear(&host.shell.backend, host.entry.target, true)
		}
		if host.has_insets {
			shell_window_set_safe_insets(&host.shell, ANDROID_WINDOW_KEY, host.insets)
		}
		host.entry.sched.dirty = true
	}
	host.idle_logged = false
	log.infof("[chiib/shell] surface attach %dx%d scale=%.2f translucent=%v", w, h, density,
		surf.translucent)
	and.android_activity_schedule_frame(0)
}

@(private = "file")
host_create :: proc(user: rawptr) -> bool {
	host := cast(^Android_Host_State)user
	if host == nil { return false }
	context.logger = host_logger(host)
	host.allocator = context.allocator
	if err := shell_android_init(&host.shell, host.allocator); err != .None {
		log.errorf("[chiib/shell] shell_android_init failed: %v", err)
		return false
	}
	app := and.android_app()
	host.build = app.build
	host.app_state = app.state
	host.app_deinit = app.deinit
	host.app_pause = app.on_pause
	host.app_resume = app.on_resume
	host.app_surface_destroyed = app.on_surface_destroyed
	host.app_configuration_changed = app.on_configuration_changed
	host.app_deep_link = app.on_deep_link
	host.app_save_state = app.on_save_state
	host.app_restore_state = app.on_restore_state
	host.resumed = false
	if app.init != nil { app.init(app.state) }
	host.initialized = true
	host.idle_logged = false
	host.prev_ime_key = 0
	host.total_frames = 0
	host.create_tick = time.tick_now()
	if host.entry != nil {
		host.entry.ctx.trace_begin = proc(name: string, user: rawptr) {
			_ = user
			and.trace_begin(name)
		}
		host.entry.ctx.trace_end = proc(user: rawptr) {
			_ = user
			and.trace_end()
		}
	}
	host.frames_since_idle = 0
	host.logged_swap = false
	host.logged_target = vk_backend.INVALID_TARGET
	host.logged_color_emoji = false
	log.info("[chiib/shell] android host: ready")
	return true
}

@(private = "file")
host_surface_created :: proc(user: rawptr, native_window: rawptr, w, h: i32, density: f32) {
	_ = user
	host_attach_surface(native_window, w, h, density)
}

@(private = "file")
host_surface_changed :: proc(user: rawptr, native_window: rawptr, w, h: i32, density: f32) {
	_ = user
	host_attach_surface(native_window, w, h, density)
}

@(private = "file")
host_surface_redraw :: proc(user: rawptr) {
	_ = user
	host := &g_android_host
	if !host.initialized || host.entry == nil || !host.entry.surface_attached { return }
	host.entry.sched.dirty = true
	host.idle_logged = false
	and.android_activity_schedule_frame(0)
}

@(private = "file")
host_surface_destroyed :: proc(user: rawptr) {
	_ = user
	host := &g_android_host
	context.logger = host_logger(host)
	if !host.initialized { return }
	// Give the app a chance to stop producer threads before child
	// ASurfaceControls are destroyed (avoid stale presenter pointers).
	if host.app_surface_destroyed != nil {
		host.app_surface_destroyed(host.app_state)
	}
	if host.entry != nil {
		shell_android_teardown_subsurfaces(host.entry)
		shell_window_detach_surface(&host.shell, ANDROID_WINDOW_KEY)
	}
	and.android_activity_schedule_frame(-1)
	log.info("[chiib/shell] surface destroyed: target detached, device preserved")
}

@(private = "file")
host_map_logical_pos :: proc(host: ^Android_Host_State, pos: ui.Vec2) -> ui.Vec2 {
	entry := host.entry
	if entry == nil || entry.target == vk_backend.INVALID_TARGET { return pos }
	idx := int(entry.target)
	if idx < 0 || idx >= len(host.shell.backend.targets) { return pos }
	tg := &host.shell.backend.targets[idx]
	if !tg.alive { return pos }
	// MotionEvent coordinates are in display/view orientation; logical UI is
	// rendered in that same display orientation (the swapchain image itself
	// stays in identity orientation under pre-rotation). Scale only if the
	// surface view size and target logical extent differ.
	wp := f32(entry.surface_w)
	hp := f32(entry.surface_h)
	wl := f32(tg.logical_w)
	hl := f32(tg.logical_h)
	if wp <= 0 || hp <= 0 || wl <= 0 || hl <= 0 { return pos }
	u := f32(pos.x) / wp
	v := f32(pos.y) / hp
	return ui.Vec2{ui.Px(u * wl), ui.Px(v * hl)}
}

@(private = "file")
host_event :: proc(user: rawptr, ev: ui.Event, history: []ui.Pointer_Sample) {
	_ = user
	host := &g_android_host
	if !host.initialized || host.entry == nil { return }
	ctx := &host.entry.ctx
	e := ev
	e.pos = host_map_logical_pos(host, ev.pos)
	if host.shell.on_raw_pointer != nil && (e.kind == .Move || e.kind == .Press || e.kind == .Release) {
		consumed := false
		if len(history) > 0 && e.kind == .Move {
			for sample in history {
				raw := Raw_Pointer_Event{
					window       = ANDROID_WINDOW_KEY,
					kind         = .Move,
					pointer_kind = plat.Pointer_Kind(e.pointer_kind),
					pointer_id   = e.pointer_id,
					pos          = host_map_logical_pos(host, sample.pos),
					pressure     = sample.pressure,
					tilt_x       = sample.tilt_x,
					tilt_y       = sample.tilt_y,
					mods         = e.mods,
					time_ns      = sample.time_ns,
				}
				if host.shell.on_raw_pointer(&host.shell, raw, host.shell.on_raw_pointer_user) {
					consumed = true
				}
			}
		}
		raw_kind := Raw_Pointer_Kind.Move
		if e.kind == .Press { raw_kind = .Down } else if e.kind == .Release { raw_kind = .Up }
		raw := Raw_Pointer_Event{
			window       = ANDROID_WINDOW_KEY,
			kind         = raw_kind,
			pointer_kind = plat.Pointer_Kind(e.pointer_kind),
			pointer_id   = e.pointer_id,
			pos          = e.pos,
			button       = e.button,
			pressure     = e.pressure,
			tilt_x       = e.tilt_x,
			tilt_y       = e.tilt_y,
			mods         = e.mods,
		}
		if host.shell.on_raw_pointer(&host.shell, raw, host.shell.on_raw_pointer_user) {
			consumed = true
		}
		if consumed && e.kind == .Move { return }
	}
	// Route through the shell event ingress when a frame-hook overlay is
	// active (e.g. remote pick gate) so pointer/touch events are intercepted
	// before reaching the app context.
	if host.shell.frame_hook.overlay.get_ctx != nil {
		if ov := host.shell.frame_hook.overlay.get_ctx(&host.shell, ANDROID_WINDOW_KEY, host.shell.frame_hook.user); ov != nil {
			shell_push_event(&host.shell, ANDROID_WINDOW_KEY, e)
			host.idle_logged = false
			and.android_activity_schedule_frame(0)
			return
		}
	}
	if len(history) > 0 {
		hist: [64]ui.Pointer_Sample
		n := min(len(history), len(hist))
		for i in 0..<n {
			hist[i] = history[i]
			hist[i].pos = host_map_logical_pos(host, history[i].pos)
		}
		ui.push_event_with_history(ctx, e, hist[:n])
	} else {
		ui.push_event(ctx, e)
	}
	// len(ctx.events) > 0 makes the next step run one build frame for this
	// event. Do not mark sched.dirty here: Bucket B events (Move, resting
	// finger, Back_Progress) must park at 0% idle after that frame unless a
	// discrete edge or a real scroll-offset change called wake_next_frame.
	host.idle_logged = false
	and.android_activity_schedule_frame(0)
}

@(private = "file")
host_insets :: proc(user: rawptr, top, right, bottom, left: f32) {
	_ = user
	host := &g_android_host
	context.logger = host_logger(host)
	host.insets = plat.Safe_Insets{top = top, right = right, bottom = bottom, left = left}
	host.has_insets = true
	if !host.initialized || host.entry == nil { return }
	shell_window_set_safe_insets(&host.shell, ANDROID_WINDOW_KEY, host.insets)
	host.entry.sched.dirty = true
	host.idle_logged = false
	log.infof("[chiib/shell] insets t=%.0f r=%.0f b=%.0f l=%.0f",
		host.insets.top, host.insets.right, host.insets.bottom, host.insets.left)
	and.android_activity_schedule_frame(0)
}

@(private = "file")
host_multi_build :: proc(s: ^Shell, key: Window_Key, ctx: ^ui.Context, state: rawptr) {
	_ = s
	_ = key
	host := cast(^Android_Host_State)state
	if host == nil || host.build == nil { return }
	host.build(ctx, host.app_state)
}

@(private = "file")
host_mirror_clipboard_string :: proc(ctx: ^ui.Context, text: string) {
	clear(&ctx.clipboard)
	for i in 0..<len(text) { append(&ctx.clipboard, text[i]) }
}

@(private = "file")
host_sync_after_frame :: proc(host: ^Android_Host_State, now_ms: i64) -> i32 {
	entry := host.entry
	ctx := &entry.ctx
	if ctx.ime_key != host.prev_ime_key {
		if host.prev_ime_key == 0 && ctx.ime_key != 0 {
			and.android_activity_show_keyboard(true)
		} else if host.prev_ime_key != 0 && ctx.ime_key == 0 {
			and.android_activity_show_keyboard(false)
		}
		host.prev_ime_key = ctx.ime_key
	}
	if ctx.clipboard_dirty {
		and.android_activity_set_clipboard(string(ctx.clipboard[:]))
		ctx.clipboard_dirty = false
		log.infof("[chiib/shell] clipboard: set %d bytes", len(ctx.clipboard))
	}
	if ctx.clipboard_paste_req {
		ctx.clipboard_paste_req = false
		text, ok := and.android_activity_get_clipboard(host.allocator)
		if ok {
			log.infof("[chiib/shell] clipboard: read %d bytes", len(text))
			if len(text) > 0 {
				host_mirror_clipboard_string(ctx, text)
				ui.push_event(ctx, ui.Event{kind = .Text, text = text})
				delete(transmute([]u8)text, host.allocator)
			}
			entry.sched.dirty = true
		} else {
			log.error("[chiib/shell] clipboard: read failed")
		}
	}
	t := schedule_poll_timeout_ms(entry.sched, entry.surface_configured, entry.surface_resized, ctx, now_ms)
	ov_t := frame_hook_overlay_timeout_ms(&host.shell, entry.key, now_ms)
	if ov_t >= 0 && (t < 0 || ov_t < t) { t = ov_t }
	return t
}

@(private = "file")
host_log_swapchain_if_changed :: proc(host: ^Android_Host_State, status: Step_Status) {
	if status != .Rendered || host.entry == nil || host.entry.target == vk_backend.INVALID_TARGET { return }
	idx := int(host.entry.target)
	if idx < 0 || idx >= len(host.shell.backend.targets) { return }
	tg := &host.shell.backend.targets[idx]
	if !tg.alive { return }
	changed: bool = !host.logged_swap ||
		host.entry.target != host.logged_target ||
		transmute(u32)tg.pre_transform != host.logged_pre_transform ||
		tg.logical_w != host.logged_logical_w ||
		tg.logical_h != host.logged_logical_h
	if !changed { return }
	host.logged_swap = true
	host.logged_target = host.entry.target
	host.logged_pre_transform = transmute(u32)tg.pre_transform
	host.logged_logical_w = tg.logical_w
	host.logged_logical_h = tg.logical_h
	log.infof(
		"[chiib/shell] swapchain physical=%dx%d logical=%dx%d preTransform=%v compositeAlpha=%v presentMode=%v transparent=%v",
		tg.swap_extent.width, tg.swap_extent.height, tg.logical_w, tg.logical_h,
		tg.pre_transform, tg.composite_alpha, tg.present_mode, tg.transparent)
}

@(private = "file")
host_frame :: proc(user: rawptr, now_ms: i64) {
	_ = user
	host := &g_android_host
	context.logger = host_logger(host)
	if !host.initialized { return }
	entry := host.entry
	if entry == nil || !entry.surface_attached {
		and.android_activity_schedule_frame(-1)
		return
	}
	status := shell_step_window(&host.shell, entry, host_multi_build, host, now_ms)
	// On .Out_Of_Date, apply_render_frame_result latches surface_resized and
	// dirty; host_sync_after_frame returns 0 so the next Choreographer tick
	// recreates the swapchain before build without double-running build().
	if status == .Device_Lost {
		log.error("[chiib/shell] Vulkan device lost")
		and.android_activity_schedule_frame(-1)
		return
	}
	if status == .Rendered {
		host.total_frames += 1
		host.frames_since_idle += 1
		if host.total_frames == 1 {
			ttfd_ms := f64(time.tick_since(host.create_tick)) / f64(time.Millisecond)
			log.infof("[chiib/shell] first frame rendered (total logical %dx%d)",
				entry.surface_w, entry.surface_h)
			log.infof("[chiib/bench] ttfd_ms=%.2f", ttfd_ms)
		}
		if !host.logged_color_emoji {
			color_count := 0
			max_w, max_h: i32 = 0, 0
			for g in host.shell.tcache.glyphs {
				if !g.color || g.rect.w <= 0 || g.rect.h <= 0 { continue }
				color_count += 1
				if g.rect.w > max_w { max_w = g.rect.w }
				if g.rect.h > max_h { max_h = g.rect.h }
			}
			if color_count > 0 {
				host.logged_color_emoji = true
				log.infof("[chiib/shell] color glyphs rasterized: count=%d max=%dx%d", color_count, max_w, max_h)
			}
		}
		host_log_swapchain_if_changed(host, status)
	}

	timeout := host_sync_after_frame(host, now_ms)
	if timeout < 0 {
		if !host.idle_logged {
			log.infof("[chiib/shell] idle: parked after %d frame(s)", host.frames_since_idle)
			host.idle_logged = true
			host.frames_since_idle = 0
		}
	} else {
		host.idle_logged = false
	}
	and.android_activity_schedule_frame(i64(timeout))
	host_sync_frame_rate(host, timeout)
}

@(private = "file")
host_wake :: proc(user: rawptr) {
	_ = user
	host := &g_android_host
	if !host.initialized || host.entry == nil { return }
	host.entry.sched.dirty = true
	host.idle_logged = false
	if host.resumed && host.entry.surface_attached {
		and.android_activity_schedule_frame(0)
	}
}

@(private = "file")
host_on_motion_scale :: proc(user: rawptr, scale: f32) {
	_ = user
	host := &g_android_host
	s := scale
	if !(s >= 0) { s = 0 }
	host.shell.os_motion_scale = s
	if host.initialized {
		shell_apply_motion_scale(&host.shell)
	}
}

@(private = "file")
host_resume :: proc(user: rawptr) {
	_ = user
	host := &g_android_host
	context.logger = host_logger(host)
	if !host.initialized { return }
	host.resumed = true
	log.info("[chiib/shell] lifecycle: resume")
	if host.app_resume != nil { host.app_resume(host.app_state) }
	if host.entry != nil && host.entry.surface_attached {
		host.entry.sched.dirty = true
		host.idle_logged = false
		if host.entry.ctx.ime_key != 0 {
			and.android_activity_show_keyboard(true)
		}
		and.android_activity_schedule_frame(0)
	} else {
		and.android_activity_schedule_frame(-1)
	}
}

@(private = "file")
host_pause :: proc(user: rawptr) {
	_ = user
	host := &g_android_host
	context.logger = host_logger(host)
	if !host.initialized { return }
	host.resumed = false
	log.info("[chiib/shell] lifecycle: pause")
	if host.app_pause != nil { host.app_pause(host.app_state) }
	if host.entry != nil && host.entry.ctx.ime_key != 0 {
		and.android_activity_show_keyboard(false)
	}
	and.android_activity_schedule_frame(-1)
}

@(private = "file")
host_stop :: proc(user: rawptr) {
	_ = user
	host := &g_android_host
	context.logger = host_logger(host)
	if host.initialized { log.info("[chiib/shell] lifecycle: stop") }
}

@(private = "file")
host_destroy :: proc(user: rawptr) {
	_ = user
	host := &g_android_host
	context.logger = host_logger(host)
	if !host.initialized { return }
	log.info("[chiib/shell] lifecycle: destroy")
	host.resumed = false
	if host.app_deinit != nil {
		host.app_deinit(host.app_state)
	}
	host.app_pause = nil
	host.app_resume = nil
	host.app_surface_destroyed = nil
	host.app_configuration_changed = nil
	host.app_deep_link = nil
	host.app_save_state = nil
	host.app_restore_state = nil
	host.app_deinit = nil
	host.entry = nil
	shell_android_deinit(&host.shell)
	host.initialized = false
}


@(private = "file")
host_configuration_changed :: proc(user: rawptr) {
	_ = user
	host := &g_android_host
	context.logger = host_logger(host)
	if !host.initialized { return }
	if host.app_configuration_changed != nil {
		host.app_configuration_changed(host.app_state)
	}
	if host.entry != nil && host.entry.surface_attached {
		host.entry.sched.dirty = true
	}
	and.android_activity_schedule_frame(0)
}

@(private = "file")
host_trim :: proc(user: rawptr, level: i32) {
	_ = user
	host := &g_android_host
	context.logger = host_logger(host)
	if !host.initialized { return }
	// TRIM_MEMORY_RUNNING_LOW (10) and above, including UI_HIDDEN (20).
	if level < 10 { return }
	log.infof("[chiib/shell] onTrimMemory level=%d: trimming caches", level)
	shell_trim_caches(&host.shell)
	if host.entry != nil && host.entry.surface_attached {
		host.entry.sched.dirty = true
		and.android_activity_schedule_frame(0)
	}
}

@(private = "file")
host_deep_link :: proc(user: rawptr, uri: string) {
	_ = user
	host := &g_android_host
	context.logger = host_logger(host)
	if !host.initialized { return }
	if host.app_deep_link != nil {
		host.app_deep_link(uri, host.app_state)
	}
	if host.entry != nil && host.entry.surface_attached {
		host.entry.sched.dirty = true
	}
	and.android_activity_schedule_frame(0)
}

@(private = "file")
host_save_state :: proc(user: rawptr, allocator: mem.Allocator) -> []u8 {
	_ = user
	host := &g_android_host
	context.logger = host_logger(host)
	if !host.initialized || host.app_save_state == nil { return nil }
	return host.app_save_state(host.app_state, allocator)
}

@(private = "file")
host_restore_state :: proc(user: rawptr, data: []u8) {
	_ = user
	host := &g_android_host
	context.logger = host_logger(host)
	if !host.initialized { return }
	if host.app_restore_state != nil {
		host.app_restore_state(data, host.app_state)
	}
	if host.entry != nil && host.entry.surface_attached {
		host.entry.sched.dirty = true
	}
	and.android_activity_schedule_frame(0)
}

@(private = "file")
host_a11y_ctx :: proc(user: rawptr) -> ^ui.Context {
	_ = user
	host := &g_android_host
	if !host.initialized || host.entry == nil { return nil }
	return &host.entry.ctx
}

@(init)
shell_android_install_host :: proc "contextless" () {
	and.android_set_host_hooks(and.Android_Host_Hooks{
		user = &g_android_host,
		create = host_create,
		surface_created = host_surface_created,
		surface_changed = host_surface_changed,
		surface_redraw = host_surface_redraw,
		surface_destroyed = host_surface_destroyed,
		frame = host_frame,
		event = host_event,
		insets = host_insets,
		on_motion_scale = host_on_motion_scale,
		resume = host_resume,
		pause = host_pause,
		stop = host_stop,
		destroy = host_destroy,
		trim = host_trim,
		configuration_changed = host_configuration_changed,
		deep_link = host_deep_link,
		save_state = host_save_state,
		restore_state = host_restore_state,
		a11y_ctx = host_a11y_ctx,
		wake = host_wake,
	})
}
