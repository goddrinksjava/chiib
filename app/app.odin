package app

// App-scoped runtime context: typed services, state-root registry, shell
// binding/hook composition, and ordered lifecycle hooks. One Context belongs
// to one running app (not one window); ui.Context.host points back to it.

import "base:runtime"
import "core:log"
import "core:mem"
import "core:strings"
import ui "chiib:ui"
import sh "chiib:shell"
import r "chiib:render"

// State_Handle identifies a registered state root in app.Context.
State_Handle :: distinct u32

// Hotkey_Id identifies a registered global hotkey in app.Context.
Hotkey_Id :: distinct u32

// State_Root describes one named, typed app-state root registered for
// inspection and future scripting views. The pointer stays owned by the app.
State_Root :: struct {
	handle: State_Handle,
	name:   string,
	ptr:    rawptr,
	ti:     ^runtime.Type_Info,
}

// Setup_Proc initializes installed services before the shell starts running.
Setup_Proc :: proc(a: ^Context)

// Build_Proc declares one UI frame; `a` is the app context and `ctx` the
// window's UI context (already linked via ctx.host).
Build_Proc :: proc(a: ^Context, ctx: ^ui.Context)

// Hook_Proc runs on a Context lifecycle event (deinit, shell attach/detach).
Hook_Proc :: proc(a: ^Context, user: rawptr)

// State_Root_Proc observes a registered state root.
State_Root_Proc :: proc(a: ^Context, root: State_Root, user: rawptr)

// Tick_Proc runs once per shell step, including frozen/parked frames.
Tick_Proc :: proc(
	a: ^Context,
	s: ^sh.Shell,
	key: sh.Window_Key,
	ctx: ^ui.Context,
	now_ms: i64,
	user: rawptr,
)

// Frame_Start_Proc runs immediately before an app frame's ui.begin_frame.
Frame_Start_Proc :: proc(
	a: ^Context,
	s: ^sh.Shell,
	key: sh.Window_Key,
	ctx: ^ui.Context,
	frame_seq: u64,
	now_ms: i64,
	user: rawptr,
)

// Frame_Proc runs after a frame is built and presented.
Frame_Proc :: proc(
	a: ^Context,
	s: ^sh.Shell,
	key: sh.Window_Key,
	obs: sh.Frame_Observation,
	user: rawptr,
)

// Hotkey_Proc handles one registered global key chord.
Hotkey_Proc :: proc(a: ^Context, s: ^sh.Shell, key: sh.Window_Key, user: rawptr)

// Init_Config configures app.init.
Init_Config :: struct {
	allocator: mem.Allocator,
	setup:     Setup_Proc,
	build:     Build_Proc,
}

// Run_Config configures app.run (single-window desktop helper).
Run_Config :: struct {
	shell:     sh.Shell_Config,
	font_path: string,
	title:     cstring,
	app_id:    cstring,
	width:     i32,
	height:    i32,
}

@(private = "file")
Service_Entry :: struct {
	ti:   ^runtime.Type_Info,
	name: string,
	ptr:  rawptr,
}

@(private = "file")
Hook_Callback :: struct {
	fn:   Hook_Proc,
	user: rawptr,
}

@(private = "file")
State_Root_Callback :: struct {
	fn:   State_Root_Proc,
	user: rawptr,
}

@(private = "file")
Tick_Callback :: struct {
	fn:   Tick_Proc,
	user: rawptr,
}

@(private = "file")
Frame_Start_Callback :: struct {
	fn:   Frame_Start_Proc,
	user: rawptr,
}

@(private = "file")
Frame_Callback :: struct {
	fn:   Frame_Proc,
	user: rawptr,
}

@(private = "file")
Hotkey_Entry :: struct {
	id:     Hotkey_Id,
	action: u32,
	chord:  ui.Chord_Spec,
	fn:     Hotkey_Proc,
	user:   rawptr,
}

// Context is the app-scoped runtime shared by all windows and overlays.
// Services and state roots are owned by the app; deinit hooks run LIFO.
Context :: struct {
	allocator: mem.Allocator,
	user:      rawptr, // primary app-state pointer (opaque to the runtime)
	shell:     ^sh.Shell,
	handle:    sh.Shell_Handle,

	services:           [dynamic]Service_Entry,
	state_roots:        [dynamic]State_Root,
	next_state_handle:  State_Handle,
	deinit_hooks:       [dynamic]Hook_Callback,
	attach_hooks:       [dynamic]Hook_Callback,
	detach_hooks:       [dynamic]Hook_Callback,
	state_hooks:        [dynamic]State_Root_Callback,
	tick_hooks:         [dynamic]Tick_Callback,
	frame_start_hooks:  [dynamic]Frame_Start_Callback,
	frame_hooks:        [dynamic]Frame_Callback,
	hotkeys:            [dynamic]Hotkey_Entry,
	next_hotkey_id:     Hotkey_Id,
	shell_hotkeys:      [dynamic]sh.Shell_Hotkey,
	overlay_hook:       sh.Overlay_Hook,
	overlay_user:       rawptr,

	setup_cb: Setup_Proc,
	build_cb: Build_Proc,
	initialized: bool,
	started:     bool,
}

// init prepares an empty Context with empty service, state-root, and hook
// tables. `cfg.setup`/`cfg.build` are stored for start/run and trampolines.
init :: proc(a: ^Context, cfg: Init_Config = {}) {
	if a == nil { return }
	a^ = {}
	a.allocator = cfg.allocator.procedure != nil ? cfg.allocator : context.allocator
	a.services = make([dynamic]Service_Entry, 0, 8, a.allocator)
	a.state_roots = make([dynamic]State_Root, 0, 4, a.allocator)
	a.deinit_hooks = make([dynamic]Hook_Callback, 0, 8, a.allocator)
	a.attach_hooks = make([dynamic]Hook_Callback, 0, 4, a.allocator)
	a.detach_hooks = make([dynamic]Hook_Callback, 0, 4, a.allocator)
	a.state_hooks = make([dynamic]State_Root_Callback, 0, 4, a.allocator)
	a.tick_hooks = make([dynamic]Tick_Callback, 0, 4, a.allocator)
	a.frame_start_hooks = make([dynamic]Frame_Start_Callback, 0, 4, a.allocator)
	a.frame_hooks = make([dynamic]Frame_Callback, 0, 4, a.allocator)
	a.hotkeys = make([dynamic]Hotkey_Entry, 0, 4, a.allocator)
	a.shell_hotkeys = make([dynamic]sh.Shell_Hotkey, 0, 4, a.allocator)
	a.setup_cb = cfg.setup
	a.build_cb = cfg.build
	a.initialized = true
}

// set_state stores the primary app-state pointer and registers it as a named
// state root for inspector/script views. Returns the root handle (0 on error).
set_state :: proc(a: ^Context, state: ^$T, name := "app") -> State_Handle {
	if a == nil { return 0 }
	a.user = rawptr(state)
	return state_register_root(a, name, state)
}

// state returns the primary app-state pointer cast to ^T (nil if unset).
state :: proc(a: ^Context, $T: typeid) -> ^T {
	if a == nil || a.user == nil { return nil }
	return cast(^T)a.user
}

// from_ctx returns the app Context linked to a UI context (nil if none).
from_ctx :: proc(ctx: ^ui.Context) -> ^Context {
	if ctx == nil { return nil }
	return cast(^Context)ctx.host
}

// state_of returns the primary app state for a UI context cast to ^T.
state_of :: proc(ctx: ^ui.Context, $T: typeid) -> ^T {
	a := from_ctx(ctx)
	if a == nil || a.user == nil { return nil }
	return cast(^T)a.user
}

// service_set registers a typed singleton service pointer, replacing any
// existing entry of the same type. Returns `ptr`.
service_set :: proc(a: ^Context, ptr: ^$T) -> ^T {
	return service_set_named(a, "", ptr)
}

// service_set_named registers a typed service under a secondary name.
service_set_named :: proc(a: ^Context, name: string, ptr: ^$T) -> ^T {
	if a == nil || ptr == nil { return nil }
	ti := type_info_of(T)
	for i in 0 ..< len(a.services) {
		e := &a.services[i]
		if e.ti == ti && e.name == name {
			e.ptr = rawptr(ptr)
			return ptr
		}
	}
	key := len(name) > 0 ? strings.clone(name, a.allocator) : ""
	append(&a.services, Service_Entry{ti = ti, name = key, ptr = rawptr(ptr)})
	return ptr
}

// service_get returns the typed singleton service pointer, or nil if absent.
service_get :: proc(a: ^Context, $T: typeid) -> ^T {
	return service_get_named(a, T, "")
}

// service_get_named returns a named typed service pointer, or nil if absent.
service_get_named :: proc(a: ^Context, $T: typeid, name: string) -> ^T {
	if a == nil { return nil }
	ti := type_info_of(T)
	for e in a.services {
		if e.ti == ti && e.name == name {
			return cast(^T)e.ptr
		}
	}
	return nil
}

// service_require returns a typed service or logs an error naming the missing
// type and returns nil. Installers use this to report dependency-order errors.
service_require :: proc(a: ^Context, $T: typeid, requester: string) -> ^T {
	v := service_get(a, T)
	if v == nil {
		log.errorf("%s requires a %v service (install its provider first)", requester, typeid_of(T))
	}
	return v
}

// state_register_root registers a typed state root and notifies all
// on_state_root observers immediately.
state_register_root :: proc(a: ^Context, name: string, ptr: ^$T) -> State_Handle {
	return state_register_root_raw(a, name, rawptr(ptr), type_info_of(T))
}

// state_register_root_raw registers a raw typed state root.
state_register_root_raw :: proc(
	a: ^Context,
	name: string,
	ptr: rawptr,
	ti: ^runtime.Type_Info,
) -> State_Handle {
	if a == nil || ptr == nil || ti == nil { return 0 }
	a.next_state_handle += 1
	handle := a.next_state_handle
	root := State_Root{
		handle = handle,
		name   = len(name) > 0 ? strings.clone(name, a.allocator) : "",
		ptr    = ptr,
		ti     = ti,
	}
	append(&a.state_roots, root)
	for h in a.state_hooks {
		if h.fn != nil { h.fn(a, root, h.user) }
	}
	return handle
}

// state_roots returns a slice of the currently registered state roots.
state_roots :: proc(a: ^Context) -> []State_Root {
	if a == nil { return nil }
	return a.state_roots[:]
}

// on_state_root registers a state-root observer. Existing roots are delivered
// immediately before this call returns.
on_state_root :: proc(a: ^Context, fn: State_Root_Proc, user: rawptr = nil) {
	if a == nil || fn == nil { return }
	append(&a.state_hooks, State_Root_Callback{fn = fn, user = user})
	for root in a.state_roots {
		fn(a, root, user)
	}
}

// on_deinit registers a cleanup callback run in reverse registration order by
// shutdown. The shell (if bound) and services remain valid during the call.
on_deinit :: proc(a: ^Context, fn: Hook_Proc, user: rawptr = nil) {
	if a == nil || fn == nil { return }
	append(&a.deinit_hooks, Hook_Callback{fn = fn, user = user})
}

// on_shell_attach registers a callback for shell binding; it runs immediately
// when a shell is already bound and again on future rebinds.
on_shell_attach :: proc(a: ^Context, fn: Hook_Proc, user: rawptr = nil) {
	if a == nil || fn == nil { return }
	append(&a.attach_hooks, Hook_Callback{fn = fn, user = user})
	if a.shell != nil { fn(a, user) }
}

// on_shell_detach registers a callback for explicit shell unbinding.
on_shell_detach :: proc(a: ^Context, fn: Hook_Proc, user: rawptr = nil) {
	if a == nil || fn == nil { return }
	append(&a.detach_hooks, Hook_Callback{fn = fn, user = user})
}

// on_tick registers a per-shell-step callback (forward registration order).
on_tick :: proc(a: ^Context, fn: Tick_Proc, user: rawptr = nil) {
	if a == nil || fn == nil { return }
	append(&a.tick_hooks, Tick_Callback{fn = fn, user = user})
}

// on_frame_start registers a pre-build frame callback.
on_frame_start :: proc(a: ^Context, fn: Frame_Start_Proc, user: rawptr = nil) {
	if a == nil || fn == nil { return }
	append(&a.frame_start_hooks, Frame_Start_Callback{fn = fn, user = user})
}

// on_frame registers a post-present frame callback.
on_frame :: proc(a: ^Context, fn: Frame_Proc, user: rawptr = nil) {
	if a == nil || fn == nil { return }
	append(&a.frame_hooks, Frame_Callback{fn = fn, user = user})
}

// on_hotkey registers a global key chord handled before app/overlay events.
on_hotkey :: proc(
	a: ^Context,
	chord: ui.Chord_Spec,
	fn: Hotkey_Proc,
	user: rawptr = nil,
) -> Hotkey_Id {
	if a == nil || fn == nil { return 0 }
	a.next_hotkey_id += 1
	id := a.next_hotkey_id
	append(&a.hotkeys, Hotkey_Entry{
		id     = id,
		action = u32(id),
		chord  = chord,
		fn     = fn,
		user   = user,
	})
	refresh_frame_hook(a)
	return id
}

// remove_hotkey unregisters a chord previously returned by on_hotkey.
remove_hotkey :: proc(a: ^Context, id: Hotkey_Id) -> bool {
	if a == nil || id == 0 { return false }
	for i in 0 ..< len(a.hotkeys) {
		if a.hotkeys[i].id == id {
			ordered_remove(&a.hotkeys, i)
			refresh_frame_hook(a)
			return true
		}
	}
	return false
}

// set_overlay installs the single overlay hook provider (nil-safe callbacks).
// `user` is forwarded to the provider callbacks.
set_overlay :: proc(a: ^Context, hook: sh.Overlay_Hook, user: rawptr = nil) {
	if a == nil { return }
	a.overlay_hook = hook
	a.overlay_user = user
}

// clear_overlay removes the overlay hook provider.
clear_overlay :: proc(a: ^Context) {
	if a == nil { return }
	a.overlay_hook = {}
	a.overlay_user = nil
}

// bind_shell attaches a shell: stores its handle, installs the composed
// frame hook, and runs shell-attach hooks (including future reattachments).
bind_shell :: proc(a: ^Context, s: ^sh.Shell) {
	if a == nil || s == nil || a.shell == s { return }
	if a.shell != nil { unbind_shell(a) }
	a.shell = s
	a.handle = sh.shell_handle(s)
	refresh_frame_hook(a)
	n := len(a.attach_hooks)
	for i in 0 ..< n {
		h := a.attach_hooks[i]
		if h.fn != nil { h.fn(a, h.user) }
	}
}

// unbind_shell runs shell-detach hooks in reverse order and clears the app's
// frame hook when it is still the installed hook.
unbind_shell :: proc(a: ^Context) {
	if a == nil || a.shell == nil { return }
	for i := len(a.detach_hooks) - 1; i >= 0; i -= 1 {
		h := a.detach_hooks[i]
		if h.fn != nil { h.fn(a, h.user) }
	}
	if a.shell.frame_hook.user == rawptr(a) {
		sh.shell_set_frame_hook(a.shell, {})
	}
	a.shell = nil
	a.handle = {}
}

// wake requests a frame on the bound shell from any thread.
wake :: proc(a: ^Context) {
	if a == nil || a.handle.wake_flag == nil { return }
	sh.handle_request_frame(a.handle)
}

// start runs the configured setup callback once.
start :: proc(a: ^Context) {
	if a == nil || a.started { return }
	a.started = true
	if a.setup_cb != nil { a.setup_cb(a) }
}

// shutdown runs deinit hooks in reverse order while the shell and services are
// still valid, then clears hooks, services, state roots, and shell binding.
// Safe to call more than once.
shutdown :: proc(a: ^Context) {
	if a == nil { return }
	for i := len(a.deinit_hooks) - 1; i >= 0; i -= 1 {
		h := a.deinit_hooks[i]
		if h.fn != nil { h.fn(a, h.user) }
	}
	clear(&a.deinit_hooks)
	clear(&a.attach_hooks)
	clear(&a.detach_hooks)
	clear(&a.state_hooks)
	clear(&a.tick_hooks)
	clear(&a.frame_start_hooks)
	clear(&a.frame_hooks)
	clear(&a.hotkeys)
	clear(&a.shell_hotkeys)
	a.overlay_hook = {}
	a.overlay_user = nil
	if a.shell != nil {
		if a.shell.frame_hook.user == rawptr(a) {
			sh.shell_set_frame_hook(a.shell, {})
		}
		a.shell = nil
		a.handle = {}
	}
	al := a.allocator.procedure != nil ? a.allocator : context.allocator
	for root in a.state_roots {
		if len(root.name) > 0 { delete(root.name, al) }
	}
	for e in a.services {
		if len(e.name) > 0 { delete(e.name, al) }
	}
	delete(a.services); a.services = nil
	delete(a.state_roots); a.state_roots = nil
	delete(a.deinit_hooks); a.deinit_hooks = nil
	delete(a.attach_hooks); a.attach_hooks = nil
	delete(a.detach_hooks); a.detach_hooks = nil
	delete(a.state_hooks); a.state_hooks = nil
	delete(a.tick_hooks); a.tick_hooks = nil
	delete(a.frame_start_hooks); a.frame_start_hooks = nil
	delete(a.frame_hooks); a.frame_hooks = nil
	delete(a.hotkeys); a.hotkeys = nil
	delete(a.shell_hotkeys); a.shell_hotkeys = nil
	a.user = nil
	a.setup_cb = nil
	a.build_cb = nil
	a.started = false
	a.initialized = false
}

// build_trampoline links ctx.host and invokes the configured Build_Proc. Use
// as sh.Build_Proc with the app Context as state.
build_trampoline :: proc(ctx: ^ui.Context, raw: rawptr) {
	a := cast(^Context)raw
	if a == nil || a.build_cb == nil { return }
	ctx.host = rawptr(a)
	a.build_cb(a, ctx)
}

// multi_build_trampoline links ctx.host and invokes the configured Build_Proc
// for multi-window shells. Use as sh.Multi_Build_Proc with Context as state.
multi_build_trampoline :: proc(s: ^sh.Shell, key: sh.Window_Key, ctx: ^ui.Context, raw: rawptr) {
	_ = s; _ = key
	build_trampoline(ctx, raw)
}

// bind_android_shell binds the process-wide Android shell when present.
bind_android_shell :: proc(a: ^Context) -> bool {
	when ODIN_PLATFORM_SUBTARGET == .Android {
		if s := sh.shell_android_shell(); s != nil {
			bind_shell(a, s)
			return true
		}
	}
	return false
}

when ODIN_OS == .Linux && ODIN_PLATFORM_SUBTARGET != .Android {
// run owns the single-window desktop lifecycle: starts setup, initializes the
// shell, binds it, opens a window, runs the loop, then shuts down (deinit hooks
// before shell_deinit) and returns the shell error.
run :: proc(a: ^Context, cfg: Run_Config) -> sh.Error {
	if a == nil { return .Surface_Failed }
	start(a)
	s: sh.Shell
	if err := sh.shell_init_with_config(&s, a.allocator, cfg.font_path, cfg.shell); err != .None {
		shutdown(a)
		return err
	}
	bind_shell(a, &s)
	if err := sh.open_window(&s, cfg.title, cfg.app_id, cfg.width, cfg.height); err != .None {
		shutdown(a)
		sh.shell_deinit(&s)
		return err
	}
	rerr := sh.run(&s, build_trampoline, a)
	shutdown(a)
	sh.shell_deinit(&s)
	return rerr
}
}

// --- shell Frame_Hook composition ------------------------------------------

@(private = "file")
refresh_frame_hook :: proc(a: ^Context) {
	if a == nil || a.shell == nil { return }
	clear(&a.shell_hotkeys)
	for hk in a.hotkeys {
		append(&a.shell_hotkeys, sh.Shell_Hotkey{chord = hk.chord, action = hk.action})
	}
	sh.shell_set_frame_hook(a.shell, sh.Frame_Hook{
		overlay = sh.Overlay_Hook{
			get_ctx     = hook_overlay_get_ctx,
			frozen      = hook_overlay_frozen,
			pick_armed  = hook_overlay_pick_armed,
			build       = hook_overlay_build,
			replay_cmds = hook_overlay_replay_cmds,
			wants_frame = hook_overlay_wants_frame,
		},
		on_frame_start = hook_frame_start,
		on_frame       = hook_frame,
		on_tick        = hook_tick,
		hotkeys        = a.shell_hotkeys[:],
		on_hotkey      = hook_hotkey,
		user           = a,
	})
}

@(private = "file")
hook_overlay_get_ctx :: proc(s: ^sh.Shell, key: sh.Window_Key, user: rawptr) -> ^ui.Context {
	a := cast(^Context)user
	if a == nil || a.overlay_hook.get_ctx == nil { return nil }
	return a.overlay_hook.get_ctx(s, key, a.overlay_user)
}

@(private = "file")
hook_overlay_frozen :: proc(s: ^sh.Shell, key: sh.Window_Key, user: rawptr) -> bool {
	a := cast(^Context)user
	if a == nil || a.overlay_hook.frozen == nil { return false }
	return a.overlay_hook.frozen(s, key, a.overlay_user)
}

@(private = "file")
hook_overlay_pick_armed :: proc(s: ^sh.Shell, key: sh.Window_Key, user: rawptr) -> bool {
	a := cast(^Context)user
	if a == nil || a.overlay_hook.pick_armed == nil { return false }
	return a.overlay_hook.pick_armed(s, key, a.overlay_user)
}

@(private = "file")
hook_overlay_build :: proc(
	s: ^sh.Shell,
	key: sh.Window_Key,
	overlay_ctx: ^ui.Context,
	app_ctx: ^ui.Context,
	user: rawptr,
) {
	a := cast(^Context)user
	if a == nil || a.overlay_hook.build == nil { return }
	a.overlay_hook.build(s, key, overlay_ctx, app_ctx, a.overlay_user)
}

@(private = "file")
hook_overlay_replay_cmds :: proc(s: ^sh.Shell, key: sh.Window_Key, user: rawptr) -> ^r.CmdList {
	a := cast(^Context)user
	if a == nil || a.overlay_hook.replay_cmds == nil { return nil }
	return a.overlay_hook.replay_cmds(s, key, a.overlay_user)
}

@(private = "file")
hook_overlay_wants_frame :: proc(s: ^sh.Shell, key: sh.Window_Key, now_ms: i64, user: rawptr) -> bool {
	a := cast(^Context)user
	if a == nil || a.overlay_hook.wants_frame == nil { return false }
	return a.overlay_hook.wants_frame(s, key, now_ms, a.overlay_user)
}

@(private = "file")
hook_frame_start :: proc(
	s: ^sh.Shell,
	key: sh.Window_Key,
	ctx: ^ui.Context,
	frame_seq: u64,
	now_ms: i64,
	user: rawptr,
) {
	a := cast(^Context)user
	if a == nil { return }
	n := len(a.frame_start_hooks)
	for i in 0 ..< n {
		h := a.frame_start_hooks[i]
		if h.fn != nil { h.fn(a, s, key, ctx, frame_seq, now_ms, h.user) }
	}
}

@(private = "file")
hook_frame :: proc(s: ^sh.Shell, key: sh.Window_Key, obs: sh.Frame_Observation, user: rawptr) {
	a := cast(^Context)user
	if a == nil { return }
	n := len(a.frame_hooks)
	for i in 0 ..< n {
		h := a.frame_hooks[i]
		if h.fn != nil { h.fn(a, s, key, obs, h.user) }
	}
}

@(private = "file")
hook_tick :: proc(
	s: ^sh.Shell,
	key: sh.Window_Key,
	ctx: ^ui.Context,
	now_ms: i64,
	user: rawptr,
) {
	a := cast(^Context)user
	if a == nil { return }
	n := len(a.tick_hooks)
	for i in 0 ..< n {
		h := a.tick_hooks[i]
		if h.fn != nil { h.fn(a, s, key, ctx, now_ms, h.user) }
	}
}

@(private = "file")
hook_hotkey :: proc(s: ^sh.Shell, key: sh.Window_Key, action: u32, user: rawptr) {
	a := cast(^Context)user
	if a == nil { return }
	for i in 0 ..< len(a.hotkeys) {
		hk := a.hotkeys[i]
		if hk.action == action {
			if hk.fn != nil { hk.fn(a, s, key, hk.user) }
			return
		}
	}
}
