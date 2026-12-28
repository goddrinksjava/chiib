package shell

// Shared, platform-neutral shell state and helpers. OS hosts (Wayland for
// desktop; Android in android.odin) own event pumps and surface lifetime, while
// this file and step.odin stay free of OS imports.

import "core:fmt"
import "core:log"
import "core:math"
import "core:mem"
import "core:strings"
import ui "chiib:ui"
import img "chiib:images"
import vk_backend "chiib:backends/vulkan"
import plat "chiib:platform"
import t "chiib:text"
import r "chiib:render"

Error :: enum { None, Connect_Failed, Device_Failed, Surface_Failed, No_Font, Display_Lost }

// Backend_Preference selects which rendering backend shell_init_with_config
// initializes. Zero value (.Auto) tries Vulkan first and falls back to the
// CPU software backend when no Vulkan instance/device is available.
Backend_Preference :: enum u8 {
	Auto,
	Vulkan,
	Software,
}

// Active_Backend reports which rendering backend is currently active on a
// Shell instance.
Active_Backend :: enum u8 {
	None,
	Vulkan,
	Software,
}

// Frame_Rate_Hint advises the host display on desired presentation
// cadence (used by Android Surface.setFrameRate on LTPO displays; clean
// no-op on Wayland). hz == 0 selects automatic pacing (0 Hz in idle so
// LTPO drops, active refresh rate during animations/flings); hz > 0
// requests an explicit rate (set fixed_source = true for video playback).
Frame_Rate_Hint :: struct {
	hz:           f32,
	fixed_source: bool,
}

// UI_SCALE_MIN / UI_SCALE_MAX bound the user interface zoom multiplier
// composed on top of the OS/compositor DPI scale.
UI_SCALE_MIN :: f32(0.25)
UI_SCALE_MAX :: f32(4.0)

// Shell_Config configures shell initialization.
//   - `backend`: .Auto (Vulkan with Software fallback), .Vulkan, or .Software.
//   - `vk_config`: Vulkan device options, including `present_mode` (.Fifo
//     default, .Mailbox opt-in) and `scene_format` (.Auto = 4 B/px SDR on
//     windowed targets, .Rgba16_Float opt-in).
//   - `motion_scale`: nil for Auto (Software -> 0, Vulkan -> OS reduced-motion
//     scale) or an explicit animation duration multiplier.
//   - `ui_scale`: user interface zoom multiplier composed with OS DPI scale
//     (`effective_scale = os_scale * ui_scale`). Zero or <= 0 selects 1.0;
//     positive values clamp to [UI_SCALE_MIN, UI_SCALE_MAX].
//   - `keep_alive_without_windows`: when true, `shell_run_multi` stays alive
//     after the last window closes (close-to-tray mode) until `shell_quit` or
//     `handle_quit` is called.
Shell_Config :: struct {
	backend:                    Backend_Preference,
	vk_config:                  vk_backend.Device_Config,
	motion_scale:               Maybe(f32),
	ui_scale:                   f32,
	keep_alive_without_windows: bool,
}

// Sw_Tex_Entry is one texture registered in Shell's software texture table
// (active when active_backend == .Software).
Sw_Tex_Entry :: struct {
	chain:         img.Mip_Chain,
	gen:           u32,
	alive:         bool,
	is_streaming:  bool,
	content_epoch: u64,
}

// Build_Proc declares one frame. `state` is app-owned (shell never
// touches it). Called between begin_frame/end_frame.
Build_Proc :: proc(ctx: ^ui.Context, state: rawptr)

// Window_Key identifies a window owned by a multi-window shell (never
// 0 for a live window).
Window_Key :: distinct u64

// Shell_Handle is the thread-safe control handle passed to worker threads:
// `handle_request_frame` and `handle_quit` set atomic flags and wake the host
// loop (eventfd on Wayland/Android); `handle_tray_active` and
// `handle_window_count` read live atomic state without locking.
Shell_Handle :: struct {
	disp:              rawptr, // Wayland wl_display*; nil on Android
	wake_flag:         ^u32,
	quit_flag:         ^u32,
	tray_active_flag:  ^u32,
	live_window_count: ^u32,
}

// Close_Action is the close-veto answer: Close tears the window down;
// Dismiss keeps it open (the app may show a confirmation dialog).
Close_Action :: enum u8 { Close, Dismiss }

// Multi_Build_Proc declares one window's frame. `key` names the window
// being built; `state` is app-owned.
Multi_Build_Proc :: proc(s: ^Shell, key: Window_Key, ctx: ^ui.Context, state: rawptr)

// Close_Proc answers a window's close request (Close_Request).
Close_Proc :: proc(s: ^Shell, key: Window_Key, state: rawptr) -> Close_Action

// Raw_Pointer_Kind classifies an immediate pre-UI pointer or stylus sample.
Raw_Pointer_Kind :: enum u8 { Move, Down, Up, Relative_Move }

// Raw_Pointer_Event is delivered synchronously from the platform event pump
// before ui.begin_frame so low-latency canvases and desync subsurfaces can
// ingest high-rate pointer/pen samples without waiting for a UI frame.
Raw_Pointer_Event :: struct {
	window:       Window_Key,
	kind:         Raw_Pointer_Kind,
	pointer_kind: plat.Pointer_Kind,
	pointer_id:   u32,
	pos:          ui.Vec2, // physical Px (or relative delta for .Relative_Move)
	button:       ui.Button,
	pressure:     f32,
	tilt_x:       f32,
	tilt_y:       f32,
	mods:         u32,
	time_ns:      i64,
}

// Raw_Pointer_Proc receives pre-UI pointer/stylus samples directly from the
// platform event pump. Returning true consumes the sample so it is not queued
// into ui.Context.events.
Raw_Pointer_Proc :: #type proc(s: ^Shell, ev: Raw_Pointer_Event, user: rawptr) -> bool

// Shell_Alloc_Counter wraps Shell.allocator at init time when CHIIB_INSPECT is
// enabled so per-frame heap allocations (including retained [dynamic] growths)
// are counted accurately. Zero overhead when CHIIB_INSPECT is false.
Shell_Alloc_Counter :: struct {
	backing:     mem.Allocator,
	alloc_count: u64,
}

@(private = "file")
shell_counting_alloc_proc :: proc(
	allocator_data: rawptr,
	mode: mem.Allocator_Mode,
	size, alignment: int,
	old_memory: rawptr,
	old_size: int,
	loc := #caller_location,
) -> ([]byte, mem.Allocator_Error) {
	c := cast(^Shell_Alloc_Counter)allocator_data
	if mode == .Alloc || mode == .Alloc_Non_Zeroed || mode == .Resize || mode == .Resize_Non_Zeroed {
		c.alloc_count += 1
	}
	return c.backing.procedure(c.backing.data, mode, size, alignment, old_memory, old_size, loc)
}

// shell_effective_allocator returns the Shell's backing allocator wrapped by
// `s.alloc_counter` when CHIIB_INSPECT is true, or the raw allocator otherwise.
@(private)
shell_effective_allocator :: proc(s: ^Shell) -> mem.Allocator {
	base := s.allocator
	if base.procedure == nil { base = context.allocator }
	when ui.CHIIB_INSPECT {
		if s.alloc_counter.backing.procedure == nil {
			s.alloc_counter.backing = base
		}
		return mem.Allocator{
			procedure = shell_counting_alloc_proc,
			data      = &s.alloc_counter,
		}
	} else {
		return base
	}
}

// Shell is one host instance: shared text/UI/GPU state plus the window
// table. Platform host handles stay opaque (`disp`/`win` rawptr) so this
// struct compiles on every OS.
Shell :: struct {
	disp:   rawptr, // platform display handle (Wayland wl_display* in desktop host)
	win:    rawptr, // single-window platform handle (Wayland wl_window*)
	on_raw_pointer:      Raw_Pointer_Proc,
	on_raw_pointer_user: rawptr,
	active_backend: Active_Backend,
	motion_override: Maybe(f32),
	os_motion_scale: f32,
	ui_scale:        f32,
	backend: vk_backend.Backend,
	// Software backend state (used when active_backend == .Software)
	sw_texs:                 [dynamic]Sw_Tex_Entry,
	sw_tex_free:             [dynamic]u32,
	sw_glyph_atlas_epoch:    u64,
	sw_glyph_uploaded_count: int,
	sw_alpha_reset_gen:      u64,
	sw_color_reset_gen:      u64,
	single_sw:               rawptr, // Wayland ^Sw_Window_Target for single-window mode
	present_software: proc(s: ^Shell, entry: ^Window_Entry, cl: ^r.CmdList, w, h: i32, transparent: bool) -> vk_backend.Frame_Result,
	ctx:    ui.Context,
	tcache:    t.Cache,
	svg_cache: Svg_Cache,
	font:      t.Font_Id, // default body font role (alias of font_body)
	font_body: t.Font_Id, // body UI role ("sans-serif")
	font_mono: t.Font_Id, // monospace/code role ("monospace")
	allocator: mem.Allocator,
	last_glyph_dropped: u64,
	last_backend_errors: u64,
	last_clip_miss: u64,
	last_tex_miss:  u64,
	diag_in_streak:  bool,
	diag_streak:     u32,
	ime_preedit_shown: bool, // single-window empty-preedit suppression
	// multi-window
	windows:                    [dynamic]^Window_Entry,
	next_window_key:            u64,
	next_subsurface_id:         u32,
	wake_flag:                  u32, // atomic cross-thread frame request
	quit_flag:                  u32, // atomic cross-thread / app quit request
	tray_active_flag:           u32, // atomic mirror of tray_status == .Active
	live_window_count:          u32, // atomic count of alive windows
	keep_alive_without_windows: bool,
	building_entry:             ^Window_Entry,
	frame_clock:     u64, // monotonic text-cache frame stamp shared by all windows
	// single-window run clipboard publication mirror
	clip_pushed:    [dynamic]u8,
	primary_pushed: [dynamic]u8,
	// platform hooks around present (Wayland: geometry marshal + subsurface
	// sync; Android uses none). Called from shell_step_window/shell_step.
	before_present:     proc(s: ^Shell, entry: ^Window_Entry),
	after_present:      proc(s: ^Shell, entry: ^Window_Entry),
	on_frame_rate_hint: proc(s: ^Shell, entry: ^Window_Entry),
	// single-window step state (non-blocking shell_step)
	single_sched: Frame_Schedule,
	single_surface: plat.Native_Surface,
	single_surface_attached: bool,
	single_surface_configured: bool,
	single_surface_resized: bool,
	single_surface_w: i32,
	single_surface_h: i32,
	single_surface_scale: f32,
	// dev diagnostics telemetry (unconditional fields; populated under CHIIB_INSPECT)
	alloc_counter:            Shell_Alloc_Counter,
	frame_hook:               Frame_Hook,
	frame_seq:                u64,
	single_present_cmds:      r.CmdList,
	single_overlay_has_focus: bool,
	single_overlay_ptr_inside: bool,
	single_pointer_pos:       ui.Vec2,
	single_thumb_req:         Thumb_Request,
	single_thumb_ready:       Thumb_Ready,
	single_thumb_ready_valid: bool,
	single_thumb_scratch:     [dynamic]u8,
	single_wake_reason:       ui.Wake_Reason,
	single_timings:           ui.Pass_Timings_Us,
	single_arena_stats:       ui.Arena_Stats,
}

// Embedded fallback face (Liberation Sans, OFL — the same bytes the
// text tests compile in). Used only when no system font resolves, so
// examples run on a bare host without a distro-specific font path.
embedded_font := #load("../text/testdata/fonts/LiberationSans-Regular.ttf", []u8)

// default_font_candidates are tried in order when `font_path` does not
// read or parse (empty path tries only these). The embedded face is
// the final fallback and always succeeds.
default_font_candidates := [?]string{
	"/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf",
	"/usr/share/fonts/truetype/noto/NotoSans-Regular.ttf",
	"/usr/share/fonts/truetype/ubuntu/Ubuntu-R.ttf",
	"/usr/share/fonts/liberation-sans-fonts/LiberationSans-Regular.ttf",
	"/usr/share/fonts/truetype/liberation/LiberationSans-Regular.ttf",
	"/usr/share/fonts/TTF/DejaVuSans.ttf",
}

default_mono_candidates := [?]string{
	"/usr/share/fonts/truetype/dejavu/DejaVuSansMono.ttf",
	"/usr/share/fonts/truetype/noto/NotoSansMono-Regular.ttf",
	"/usr/share/fonts/liberation-mono-fonts/LiberationMono-Regular.ttf",
	"/usr/share/fonts/truetype/liberation/LiberationMono-Regular.ttf",
	"/usr/share/fonts/TTF/DejaVuSansMono.ttf",
}

// shell_load_font resolves the shell's body ("sans-serif") and mono
// ("monospace") font roles: explicit `font_path` first (when non-empty),
// then OS role resolution, then candidate paths, then embedded Liberation
// Sans. File-backed faces stream lazily via FT_New_Face.
shell_load_font :: proc(s: ^Shell, font_path: string) -> Error {
	body_id := t.FONT_NONE
	if font_path != "" {
		if fid, err := t.load_face_file(&s.tcache, font_path); err == .None {
			body_id = t.declare_font_from_face(&s.tcache, fid, nil, "sans-serif", 400, .Upright)
		}
	}
	if body_id == t.FONT_NONE {
		if id, err := t.declare_font(&s.tcache, t.Font_Spec{families = {"sans-serif"}, weight = 400}); err == .None {
			body_id = id
		}
	}
	if body_id == t.FONT_NONE {
		for cand in default_font_candidates {
			if cand == font_path { continue }
			if fid, err := t.load_face_file(&s.tcache, cand); err == .None {
				body_id = t.declare_font_from_face(&s.tcache, fid, nil, "sans-serif", 400, .Upright)
				break
			}
		}
	}
	if body_id == t.FONT_NONE {
		if fid, err := t.load_face_copy(&s.tcache, embedded_font); err == .None {
			body_id = t.declare_font_from_face(&s.tcache, fid, nil, "sans-serif", 400, .Upright)
		}
	}
	if body_id == t.FONT_NONE { return .No_Font }

	mono_id := t.FONT_NONE
	if id, err := t.declare_font(&s.tcache, t.Font_Spec{families = {"monospace"}, weight = 400}); err == .None {
		mono_id = id
	}
	if mono_id == t.FONT_NONE {
		for cand in default_mono_candidates {
			if fid, err := t.load_face_file(&s.tcache, cand); err == .None {
				mono_id = t.declare_font_from_face(&s.tcache, fid, nil, "monospace", 400, .Upright)
				break
			}
		}
	}
	if mono_id == t.FONT_NONE {
		mono_id = body_id
	}

	s.font = body_id
	s.font_body = body_id
	s.font_mono = mono_id
	return .None
}

shell_measure :: proc(text: string, font_size: ui.Px, max_w: ui.Px) -> ui.Vec2 {
	// fallback when no text cache attached (should not happen in shell)
	return {ui.Px(len(text)) * 8, ui.Px(16)}
}

shell_report :: proc(s: ^Shell, message: string, loc := #caller_location) {
	_ = s
	log.warnf("[chiib/shell] %s", message, location = loc)
}

// shell_trim_caches trims reconstructible caches (text shaping, path
// tessellation) and releases cached SVG textures not used in the last
// completed frame. Called by Android onTrimMemory; desktop apps may call it
// explicitly between frames.
shell_trim_caches :: proc(s: ^Shell) {
	if s == nil { return }
	t.trim_caches(&s.tcache)
	if s.active_backend != .Software {
		vk_backend.backend_trim_caches(&s.backend)
	}
	svg_cache_trim(&s.svg_cache, s)
}

// shell_active_backend returns the active rendering backend for `s`.
shell_active_backend :: proc(s: ^Shell) -> Active_Backend {
	if s == nil { return .None }
	return s.active_backend
}

// shell_set_raw_pointer_hook installs (or clears when cb == nil) a
// synchronous pre-UI pointer/stylus callback invoked directly from the
// platform event pump before ui.begin_frame.
shell_set_raw_pointer_hook :: proc(s: ^Shell, cb: Raw_Pointer_Proc, user: rawptr = nil) {
	if s == nil { return }
	s.on_raw_pointer = cb
	s.on_raw_pointer_user = user
}

// shell_set_present_mode switches the preferred swapchain present mode at
// runtime and marks all live windows for swapchain recreation on the next
// frame.
shell_set_present_mode :: proc(s: ^Shell, pref: vk_backend.Present_Mode_Preference) {
	if s == nil { return }
	if s.backend.present_mode == pref { return }
	s.backend.present_mode = pref
	s.single_surface_resized = true
	s.single_sched.dirty = true
	for e in s.windows {
		if e == nil || !e.alive { continue }
		e.surface_resized = true
		e.sched.dirty = true
	}
}

// shell_resolve_motion_scale resolves the effective animation duration
// multiplier from the active backend, explicit override (nil = Auto), and OS
// motion scale. Non-positive values clamp to 0; Auto on Software is always 0.
shell_resolve_motion_scale :: proc(active: Active_Backend, override: Maybe(f32), os_scale: f32) -> f32 {
	if v, ok := override.?; ok {
		return v > 0 ? v : 0
	}
	if active == .Software { return 0.0 }
	return os_scale > 0 ? os_scale : 0
}

// shell_effective_motion_scale returns the multiplier currently resolved for
// `s`.
shell_effective_motion_scale :: proc(s: ^Shell) -> f32 {
	if s == nil { return 0 }
	return shell_resolve_motion_scale(s.active_backend, s.motion_override, s.os_motion_scale)
}

// shell_apply_motion_scale pushes the resolved effective multiplier to the
// single-window context and every live window context.
shell_apply_motion_scale :: proc(s: ^Shell) {
	if s == nil { return }
	eff := shell_effective_motion_scale(s)
	s.ctx.motion_scale = eff
	for e in s.windows {
		if e != nil && e.alive {
			e.ctx.motion_scale = eff
		}
	}
}

// shell_set_motion_scale updates the runtime motion override (nil = Auto) and
// applies the resolved effective multiplier to all window contexts.
shell_set_motion_scale :: proc(s: ^Shell, scale: Maybe(f32)) {
	if s == nil { return }
	s.motion_override = scale
	shell_apply_motion_scale(s)
}

// sanitize_ui_scale normalizes a user interface zoom multiplier: non-positive,
// NaN, or infinite values resolve to 1.0; finite positive values clamp to
// [UI_SCALE_MIN, UI_SCALE_MAX].
sanitize_ui_scale :: proc(scale: f32) -> f32 {
	if math.is_nan(scale) || math.is_inf(scale) || scale <= 0 { return 1.0 }
	return clamp(scale, UI_SCALE_MIN, UI_SCALE_MAX)
}

// shell_compose_scale composes an OS/compositor DPI scale with the user
// interface zoom multiplier into the effective `ui.Context.scale`.
shell_compose_scale :: proc(os_scale, ui_scale: f32) -> f32 {
	base := (math.is_nan(os_scale) || math.is_inf(os_scale) || os_scale <= 0) ? f32(1.0) : max(os_scale, UI_SCALE_MIN)
	return base * sanitize_ui_scale(ui_scale)
}

// shell_ui_scale returns the current user interface zoom multiplier on `s`
// (always finite and in [UI_SCALE_MIN, UI_SCALE_MAX]; 1.0 when unset).
shell_ui_scale :: proc(s: ^Shell) -> f32 {
	if s == nil { return 1.0 }
	return sanitize_ui_scale(s.ui_scale)
}

// shell_set_ui_scale updates the user interface zoom multiplier at runtime
// and marks the single-window context and all live windows dirty so the next
// frame rebuilds at the new composed scale.
shell_set_ui_scale :: proc(s: ^Shell, scale: f32) {
	if s == nil { return }
	next := sanitize_ui_scale(scale)
	if s.ui_scale == next { return }
	s.ui_scale = next
	s.single_sched.dirty = true
	for e in s.windows {
		if e != nil && e.alive {
			e.sched.dirty = true
		}
	}
}

// backend_from_args parses `--backend=auto|vulkan|software` (or
// `--backend <val>`) from CLI arguments. Returns (.Auto, true) when the
// flag is absent, and (.Auto, false) when an unknown value is passed.
backend_from_args :: proc(args: []string) -> (pref: Backend_Preference, ok: bool) {
	parse_val :: proc(v: string) -> (Backend_Preference, bool) {
		switch strings.to_lower(v, context.temp_allocator) {
		case "auto": return .Auto, true
		case "vulkan", "vk": return .Vulkan, true
		case "software", "sw", "cpu": return .Software, true
		}
		return .Auto, false
	}
	if len(args) <= 1 { return .Auto, true }
	i := 1
	for i < len(args) {
		arg := args[i]
		if strings.has_prefix(arg, "--backend=") {
			return parse_val(arg[len("--backend="):])
		}
		if arg == "--backend" {
			if i + 1 >= len(args) { return .Auto, false }
			return parse_val(args[i + 1])
		}
		i += 1
	}
	return .Auto, true
}

// --- backend-agnostic shell texture registry --------------------------------

shell_texture_register :: proc(s: ^Shell, desc: img.Tex_Desc) -> (vk_backend.Tex_Handle, img.Tex_Error) {
	if s == nil { return {}, .Bad_Desc }
	if s.active_backend != .Software {
		return vk_backend.texture_register(&s.backend, desc)
	}
	alloc := s.allocator
	if alloc.procedure == nil { alloc = context.allocator }
	lim := img.Limits{max_dim = 16384, max_total_bytes = 0}
	if verr := img.validate(desc, lim); verr != .None { return {}, verr }
	l0, cerr := img.convert(desc, alloc)
	if cerr != .None { return {}, cerr }
	chain, merr := img.mip_chain(l0, desc.w, desc.h, alloc)
	delete(l0, alloc)
	if merr != .None { return {}, merr }

	if s.sw_texs.allocator.procedure == nil { s.sw_texs.allocator = alloc }
	if s.sw_tex_free.allocator.procedure == nil { s.sw_tex_free.allocator = alloc }
	idx: u32
	if len(s.sw_tex_free) > 0 {
		idx = pop(&s.sw_tex_free)
	} else {
		idx = u32(len(s.sw_texs))
		append(&s.sw_texs, Sw_Tex_Entry{})
	}
	e := &s.sw_texs[idx]
	gen := e.gen + 1
	if gen == 0 { gen = 1 }
	e.gen = gen
	e.chain = chain
	e.alive = true
	e.is_streaming = false
	e.content_epoch += 1
	return vk_backend.Tex_Handle{idx = idx, gen = gen}, .None
}

shell_texture_create_streaming :: proc(s: ^Shell, w, h: i32) -> (vk_backend.Tex_Handle, img.Tex_Error) {
	if s == nil { return {}, .Bad_Desc }
	if s.active_backend != .Software {
		return vk_backend.texture_create_streaming(&s.backend, w, h)
	}
	if w <= 0 || h <= 0 { return {}, .Bad_Desc }
	if w > 16384 || h > 16384 { return {}, .Too_Large }
	alloc := s.allocator
	if alloc.procedure == nil { alloc = context.allocator }
	buf := make([]byte, int(w) * int(h) * 8, alloc)
	if buf == nil { return {}, .Alloc_Failed }

	if s.sw_texs.allocator.procedure == nil { s.sw_texs.allocator = alloc }
	if s.sw_tex_free.allocator.procedure == nil { s.sw_tex_free.allocator = alloc }
	idx: u32
	if len(s.sw_tex_free) > 0 {
		idx = pop(&s.sw_tex_free)
	} else {
		idx = u32(len(s.sw_texs))
		append(&s.sw_texs, Sw_Tex_Entry{})
	}
	e := &s.sw_texs[idx]
	gen := e.gen + 1
	if gen == 0 { gen = 1 }
	e.gen = gen
	e.chain = img.Mip_Chain{w = w, h = h, levels = 1, data = buf}
	e.alive = true
	e.is_streaming = true
	e.content_epoch += 1
	return vk_backend.Tex_Handle{idx = idx, gen = gen}, .None
}

shell_texture_update_linear :: proc(s: ^Shell, h: vk_backend.Tex_Handle, rgba16f: []byte) -> img.Tex_Error {
	if s == nil { return .Bad_Desc }
	if s.active_backend != .Software {
		return vk_backend.texture_update_linear(&s.backend, h, rgba16f)
	}
	if int(h.idx) >= len(s.sw_texs) { return .Bad_Desc }
	e := &s.sw_texs[h.idx]
	if !e.alive || e.gen != h.gen || !e.is_streaming { return .Bad_Desc }
	if len(rgba16f) != len(e.chain.data) { return .Bad_Desc }
	copy(e.chain.data, rgba16f)
	e.content_epoch += 1
	return .None
}

shell_texture_unregister :: proc(s: ^Shell, h: vk_backend.Tex_Handle) {
	if s == nil { return }
	if s.active_backend != .Software {
		vk_backend.texture_unregister(&s.backend, h)
		return
	}
	if int(h.idx) >= len(s.sw_texs) { return }
	e := &s.sw_texs[h.idx]
	if !e.alive || e.gen != h.gen { return }
	alloc := s.allocator
	if alloc.procedure == nil { alloc = context.allocator }
	if e.chain.data != nil {
		delete(e.chain.data, alloc)
		e.chain.data = nil
	}
	e.alive = false
	e.is_streaming = false
	append(&s.sw_tex_free, h.idx)
}

shell_texture_reclaim :: proc(s: ^Shell) {
	if s == nil { return }
	if s.active_backend != .Software {
		vk_backend.texture_registry_reclaim(&s.backend)
	}
}

@(private)
sw_texture_resolve :: proc(idx, gen: u32, user: rawptr) -> ^img.Mip_Chain {
	s := cast(^Shell)user
	if s == nil || int(idx) >= len(s.sw_texs) { return nil }
	e := &s.sw_texs[idx]
	if !e.alive || e.gen != gen { return nil }
	return &e.chain
}

@(private)
sw_texture_epoch :: proc(idx, gen: u32, user: rawptr) -> u64 {
	s := cast(^Shell)user
	if s == nil || int(idx) >= len(s.sw_texs) { return 0 }
	e := &s.sw_texs[idx]
	if !e.alive || e.gen != gen { return 0 }
	return e.content_epoch
}

@(private)
sw_textures_deinit :: proc(s: ^Shell) {
	if s == nil { return }
	alloc := s.allocator
	if alloc.procedure == nil { alloc = context.allocator }
	for &e in s.sw_texs {
		if e.chain.data != nil {
			delete(e.chain.data, alloc)
			e.chain.data = nil
		}
		e.alive = false
	}
	delete(s.sw_texs)
	delete(s.sw_tex_free)
	s.sw_texs = {}
	s.sw_tex_free = {}
}

// Frame_Schedule tracks whether the shell still owes a build/present.
Frame_Schedule :: struct {
	dirty:          bool,
	presented_once: bool,
}

// schedule_poll_timeout_ms computes the pump timeout for one loop turn:
// 0 when any trigger needs a build, else -1 (block until an event) or
// the published wake deadline.
schedule_poll_timeout_ms :: proc(sched: Frame_Schedule, configured, resized: bool, ctx: ^ui.Context, now_ms: i64) -> i32 {
	if !configured { return -1 }
	if sched.dirty || !sched.presented_once || resized || len(ctx.events) > 0 || ui.wake_due(ctx, now_ms) { return 0 }
	return ui.poll_timeout_ms_at(ctx, now_ms)
}

// schedule_should_build reports whether one loop turn runs
// build/end_frame/render_frame.
schedule_should_build :: proc(sched: Frame_Schedule, configured, resized, had_events: bool, ctx: ^ui.Context, now_ms: i64) -> bool {
	if !configured { return false }
	return sched.dirty || !sched.presented_once || resized || had_events || len(ctx.events) > 0 || ui.wake_due(ctx, now_ms)
}

// schedule_wake_reason classifies which schedule gate triggered a frame build.
schedule_wake_reason :: proc(sched: Frame_Schedule, configured, resized, had_events: bool, ctx: ^ui.Context, now_ms: i64) -> ui.Wake_Reason {
	if !configured { return .None }
	if !sched.presented_once { return .Initial }
	if resized { return .Resize }
	if had_events || (ctx != nil && len(ctx.events) > 0) { return .Input }
	if ctx != nil && ui.wake_due(ctx, now_ms) { return .Anim_Wake }
	if sched.dirty { return .Request_Frame }
	return .None
}

// Render_Action is the shell's response to one present attempt.
@(private)
Render_Action :: enum u8 { Continue, Recreate, Device_Failed, Skipped }

@(private)
classify_render_result :: proc(res: vk_backend.Frame_Result, sched: ^Frame_Schedule) -> Render_Action {
	#partial switch res {
	case .Out_Of_Date:
		sched.dirty = true
		return .Recreate
	case .Device_Lost:
		return .Device_Failed
	case .Ok:
		sched.presented_once = true
		return .Continue
	case .Skipped:
		return .Skipped
	}
	return .Continue
}

@(private)
report_frame_diagnostics :: proc(s: ^Shell, ctx: ^ui.Context) {
	has_diag := ctx.first_error != .None || ctx.dup_count > 0 || ctx.sem_anon_ignored > 0
	if has_diag {
		s.diag_streak += 1
		if !s.diag_in_streak || s.diag_streak % 60 == 0 {
			if ctx.first_error != .None {
				loc := ctx.first_error_loc
				if loc.line > 0 {
					shell_report(s, fmt.tprintf("frame error: %v (%s:%d)", ctx.first_error, loc.file_path, loc.line))
				} else {
					shell_report(s, fmt.tprintf("frame error: %v", ctx.first_error))
				}
			}
			if ctx.dup_count > 0 {
				loc := ctx.dup_first_loc
				if loc.line > 0 {
					shell_report(s, fmt.tprintf("duplicate keys: %d (first 0x%x at %s:%d)", ctx.dup_count, ctx.dup_first_key, loc.file_path, loc.line))
				} else {
					shell_report(s, fmt.tprintf("duplicate keys: %d (first 0x%x)", ctx.dup_count, ctx.dup_first_key))
				}
			}
			if ctx.sem_anon_ignored > 0 {
				loc := ctx.sem_anon_first_loc
				if loc.line > 0 {
					shell_report(s, fmt.tprintf("semantic boxes ignored (anonymous): %d (first at %s:%d)", ctx.sem_anon_ignored, loc.file_path, loc.line))
				} else {
					shell_report(s, fmt.tprintf("semantic boxes ignored (anonymous): %d", ctx.sem_anon_ignored))
				}
			}
		}
		s.diag_in_streak = true
	} else {
		s.diag_streak = 0
		s.diag_in_streak = false
	}
	if ctx.glyph_dropped > s.last_glyph_dropped {
		shell_report(s, fmt.tprintf("glyphs dropped: +%d", ctx.glyph_dropped - s.last_glyph_dropped))
		s.last_glyph_dropped = ctx.glyph_dropped
	}
	if s.backend.errors > s.last_backend_errors {
		shell_report(s, fmt.tprintf("backend errors: +%d", s.backend.errors - s.last_backend_errors))
		s.last_backend_errors = s.backend.errors
	}
	if s.backend.clip_miss > s.last_clip_miss {
		shell_report(s, fmt.tprintf("clip misses: +%d", s.backend.clip_miss - s.last_clip_miss))
		s.last_clip_miss = s.backend.clip_miss
	}
	if s.backend.tex_miss > s.last_tex_miss {
		shell_report(s, fmt.tprintf("texture misses: +%d", s.backend.tex_miss - s.last_tex_miss))
		s.last_tex_miss = s.backend.tex_miss
	}
}

// Subsurface_Entry is one live shell-owned child surface on a window.
// `sub` is the opaque OS object owned by the platform host.
Subsurface_Entry :: struct {
	id:               r.Subsurface_Id,
	sub:              rawptr,
	target:           vk_backend.Subsurface_Target_Handle,
	hooks:            plat.Subsurface_Sync_Hooks,
	layer:            r.Subsurface_Layer,
	seen_this_frame:  bool,
	non_aligned_warned: bool,
	alive:            bool,
}

// Window_Entry is one host-owned window: UI context, GPU target, neutral
// surface state, and platform handle (`win` rawptr, Wayland wl_window*).
Window_Entry :: struct {
	key:                Window_Key,
	win:                rawptr,
	native_surface:     plat.Native_Surface,
	surface_attached:   bool,
	surface_configured: bool,
	surface_resized:    bool,
	surface_w:          i32,
	surface_h:          i32,
	surface_scale:      f32,
	target:             vk_backend.Target_Handle,
	sw_target:          rawptr, // Wayland ^Sw_Window_Target when active_backend == .Software
	frame_rate_hint:    Frame_Rate_Hint,
	ctx:                ui.Context,
	sched:              Frame_Schedule,
	backdrop:           plat.Window_Backdrop,
	hidden:             bool, // parked while suspended/hidden
	hidden_built:       bool, // the one post-hide build already ran
	alive:              bool,
	close_after_build:  bool,
	ime_preedit_shown:  bool,
	title:              string,
	clip_pushed:        [dynamic]u8,
	primary_pushed:     [dynamic]u8,
	subsurfaces:        [dynamic]Subsurface_Entry,
	hole_scratch:       [dynamic][4]i32,
	sync_ids:           [dynamic]r.Subsurface_Id,
	// dev diagnostics telemetry (populated under CHIIB_INSPECT)
	present_cmds:       r.CmdList,
	overlay_has_focus:  bool,
	overlay_ptr_inside: bool,
	pointer_pos:        ui.Vec2,
	thumb_req:          Thumb_Request,
	thumb_ready:        Thumb_Ready,
	thumb_ready_valid:  bool,
	thumb_scratch:      [dynamic]u8,
	last_wake_reason:   ui.Wake_Reason,
	last_timings:       ui.Pass_Timings_Us,
	last_arena_stats:   ui.Arena_Stats,
}

@(private)
find_window_entry :: proc(s: ^Shell, key: Window_Key) -> ^Window_Entry {
	if s == nil { return nil }
	for e in s.windows {
		if e != nil && e.key == key { return e }
	}
	return nil
}

// shell_buffer_size returns the single-window host's current buffer size in
// physical pixels (0, 0 before the first configure/surface).
shell_buffer_size :: proc(s: ^Shell) -> (w, h: i32) {
	if s == nil || s.win == nil { return 0, 0 }
	return s.single_surface_w, s.single_surface_h
}

// shell_set_frame_rate_hint updates a window's frame-rate hint (used by
// Android LTPO Surface.setFrameRate; no-op on Wayland). Non-finite or
// negative hz values normalize to 0 (automatic).
shell_set_frame_rate_hint :: proc(s: ^Shell, key: Window_Key, hint: Frame_Rate_Hint) {
	if s == nil { return }
	entry := find_window_entry(s, key)
	if entry == nil { return }
	clean := hint
	if !(clean.hz > 0) || clean.hz > 1000.0 {
		clean.hz = 0
		clean.fixed_source = false
	}
	if entry.frame_rate_hint == clean { return }
	entry.frame_rate_hint = clean
	if s.on_frame_rate_hint != nil {
		s.on_frame_rate_hint(s, entry)
	}
}

// effective_frame_rate_vote resolves a window's Frame_Rate_Hint and next
// schedule timeout into the surface vote sent to Android Surface.setFrameRate:
//   - explicit hint (hz > 0) -> (hint.hz, hint.fixed_source)
//   - auto + continuous frames (timeout_ms == 0) -> (-1.0, false) (active display rate)
//   - auto + idle or slow timer (timeout_ms != 0, e.g. 500 ms caret blink) -> (0.0, false) (LTPO drop)
effective_frame_rate_vote :: proc(hint: Frame_Rate_Hint, timeout_ms: i32) -> (hz: f32, fixed_source: bool) {
	if hint.hz > 0 {
		return hint.hz, hint.fixed_source
	}
	if timeout_ms == 0 {
		return -1.0, false
	}
	return 0.0, false
}
