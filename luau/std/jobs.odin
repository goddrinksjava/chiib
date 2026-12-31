package luau_std

// Luau bindings for persistent mobile background jobs (`chiib:capabilities`)
// plus a headless Luau background job runner (`run_bg_job`) that executes a
// Luau script's `on_job(job)` coroutine after process death with no UI.

import "core:c"
import "core:mem"
import "core:strings"
import "core:time"
import cap "chiib:capabilities"
import luau "chiib:luau"
import plug "chiib:plugin"

@(private = "file")
plug_err_code :: proc(err: plug.Error) -> string {
	switch err.kind {
	case .None:                 return ""
	case .Unsupported_Platform: return "unsupported_platform"
	case .Permission_Denied:    return "permission_denied"
	case .Policy_Denied:        return "policy_denied"
	case .Invalid_Args:         return "invalid_arg"
	case .Unknown_Channel:      return "unknown_channel"
	case .Unknown_Method:       return "unknown_method"
	case .Failed:               return len(err.message) > 0 ? err.message : "failed"
	}
	return "failed"
}

@(private = "file")
field_str :: proc(L: ^luau.Lua_State, idx: c.int, key: cstring) -> string {
	luau.getfield(L, idx, key)
	defer luau.pop(L, 1)
	if luau.type(L, -1) == luau.LUA_TSTRING {
		return luau.stack_string(L, -1)
	}
	return ""
}

@(private = "file")
field_i64 :: proc(L: ^luau.Lua_State, idx: c.int, key: cstring) -> i64 {
	luau.getfield(L, idx, key)
	defer luau.pop(L, 1)
	if luau.type(L, -1) == luau.LUA_TNUMBER {
		return i64(luau.tonumber(L, -1))
	}
	return 0
}

@(private = "file")
field_bool :: proc(L: ^luau.Lua_State, idx: c.int, key: cstring) -> bool {
	luau.getfield(L, idx, key)
	defer luau.pop(L, 1)
	if luau.type(L, -1) == luau.LUA_TBOOLEAN {
		return luau.toboolean(L, -1) != 0
	}
	return false
}

@(private = "file")
l_jobs_schedule :: proc "c" (L: ^luau.Lua_State) -> c.int {
	context = luau.odin_context(L)
	h := cast(^cap.Host)luau.touserdata(L, luau.upvalueindex(1))
	if luau.type(L, 1) != luau.LUA_TTABLE {
		luau.pushboolean(L, 0)
		luau.push_string(L, "invalid_arg")
		return 2
	}
	spec := cap.Job_Spec{
		id               = field_str(L, 1, "id"),
		periodic_ms      = field_i64(L, 1, "periodic_ms"),
		initial_delay_ms = field_i64(L, 1, "initial_delay_ms"),
		charging         = field_bool(L, 1, "charging"),
		battery_not_low  = field_bool(L, 1, "battery_not_low"),
		expedited        = field_bool(L, 1, "expedited"),
		persisted        = field_bool(L, 1, "persisted"),
		backoff_ms       = field_i64(L, 1, "backoff_ms"),
		payload          = field_str(L, 1, "payload"),
	}
	switch field_str(L, 1, "network") {
	case "connected": spec.network = .Connected
	case "unmetered": spec.network = .Unmetered
	case:             spec.network = .Any
	}
	switch field_str(L, 1, "policy") {
	case "replace": spec.policy = .Replace
	case:           spec.policy = .Keep
	}
	switch field_str(L, 1, "backoff") {
	case "linear": spec.backoff = .Linear
	case:          spec.backoff = .Exponential
	}

	err := cap.job_schedule(h, spec)
	if err.kind != .None {
		luau.pushboolean(L, 0)
		luau.push_string(L, plug_err_code(err))
		return 2
	}
	luau.pushboolean(L, 1)
	luau.pushnil(L)
	return 2
}

@(private = "file")
l_jobs_cancel :: proc "c" (L: ^luau.Lua_State) -> c.int {
	context = luau.odin_context(L)
	h := cast(^cap.Host)luau.touserdata(L, luau.upvalueindex(1))
	id := luau.type(L, 1) == luau.LUA_TSTRING ? luau.stack_string(L, 1) : ""
	err := cap.job_cancel(h, id)
	if err.kind != .None {
		luau.pushboolean(L, 0)
		luau.push_string(L, plug_err_code(err))
		return 2
	}
	luau.pushboolean(L, 1)
	luau.pushnil(L)
	return 2
}

@(private = "file")
l_jobs_cancel_all :: proc "c" (L: ^luau.Lua_State) -> c.int {
	context = luau.odin_context(L)
	h := cast(^cap.Host)luau.touserdata(L, luau.upvalueindex(1))
	err := cap.job_cancel_all(h)
	if err.kind != .None {
		luau.pushboolean(L, 0)
		luau.push_string(L, plug_err_code(err))
		return 2
	}
	luau.pushboolean(L, 1)
	luau.pushnil(L)
	return 2
}

@(private = "file")
l_jobs_is_scheduled :: proc "c" (L: ^luau.Lua_State) -> c.int {
	context = luau.odin_context(L)
	h := cast(^cap.Host)luau.touserdata(L, luau.upvalueindex(1))
	id := luau.type(L, 1) == luau.LUA_TSTRING ? luau.stack_string(L, 1) : ""
	scheduled, err := cap.job_is_scheduled(h, id)
	if err.kind != .None {
		luau.pushboolean(L, 0)
		luau.push_string(L, plug_err_code(err))
		return 2
	}
	luau.pushboolean(L, scheduled ? 1 : 0)
	luau.pushnil(L)
	return 2
}

@(private = "package")
install_jobs :: proc(rt: ^luau.Runtime, user: rawptr) {
	L := rt.L
	luau.createtable(L, 0, 4)
	luau.pushlightuserdata(L, user)
	luau.pushcclosure(L, l_jobs_schedule, "schedule", 1)
	luau.setfield(L, -2, "schedule")

	luau.pushlightuserdata(L, user)
	luau.pushcclosure(L, l_jobs_cancel, "cancel", 1)
	luau.setfield(L, -2, "cancel")

	luau.pushlightuserdata(L, user)
	luau.pushcclosure(L, l_jobs_cancel_all, "cancel_all", 1)
	luau.setfield(L, -2, "cancel_all")

	luau.pushlightuserdata(L, user)
	luau.pushcclosure(L, l_jobs_is_scheduled, "is_scheduled", 1)
	luau.setfield(L, -2, "is_scheduled")

	luau.setglobal(L, "jobs")
}

// jobs returns a Module_Installer that mounts the `jobs` global table
// (`schedule`, `cancel`, `cancel_all`, `is_scheduled`) backed by `host`.
// On desktop hosts, calls return `(false, "unsupported_platform")`.
jobs :: proc(host: ^cap.Host = nil) -> luau.Module_Installer {
	return luau.Module_Installer{
		install = install_jobs,
		user    = host,
	}
}

// --- Headless Luau background job runner ---

// Bg_Job_Config configures `run_bg_job` for headless Luau background execution
// (for example, when Android `ChiibJobService` cold-starts without an Activity).
Bg_Job_Config :: struct {
	// load_script returns the Luau source for the background entry script
	// (allocated with `al`). The script must return a table with
	// `on_job = function(job) ... end` (or `function(job) ... end` directly).
	load_script: proc(user: rawptr, al: mem.Allocator) -> (source: string, ok: bool),
	// modules optionally provides headless-safe `luau.Module_Installer`s
	// (`db`, `http`, `i18n`, `jobs`, etc.) mounted before `_G` is sealed.
	// For dynamic per-run resources (like opening a fresh `db.Worker`), use
	// `prepare` instead.
	modules:     []luau.Module_Installer,
	// prepare optionally opens per-run resources and appends extra
	// `Module_Installer`s into `out_modules` before `luau.init` runs.
	prepare:     proc(user: rawptr, out_modules: ^[dynamic]luau.Module_Installer),
	// teardown optionally closes resources opened during `prepare` (runs right
	// after `luau.destroy`).
	teardown:    proc(user: rawptr),
	user:        rawptr,
	script_name: string,        // chunk name for diagnostics (default "bg.luau")
	timeout_ms:  i64,           // wall-clock cap in ms (0 -> 60_000)
	policy:      plug.Policy,
	on_log:      luau.Log_Proc,
	log_user:    rawptr,
}

@(private = "file")
Bg_Run_State :: struct {
	ctx:     cap.Job_Context,
	done:    bool,
	outcome: cap.Job_Outcome,
}

@(private = "file")
l_bg_is_cancelled :: proc "c" (L: ^luau.Lua_State) -> c.int {
	context = luau.odin_context(L)
	st := cast(^Bg_Run_State)luau.touserdata(L, luau.upvalueindex(1))
	luau.pushboolean(L, (st != nil && cap.job_is_cancelled(st.ctx)) ? 1 : 0)
	return 1
}

@(private = "file")
l_bg_finish :: proc "c" (L: ^luau.Lua_State) -> c.int {
	context = luau.odin_context(L)
	st := cast(^Bg_Run_State)luau.touserdata(L, luau.upvalueindex(1))
	if st == nil { return 0 }
	st.done = true
	switch luau.type(L, 1) {
	case luau.LUA_TNIL:
		st.outcome = .Success
	case luau.LUA_TBOOLEAN:
		st.outcome = luau.toboolean(L, 1) != 0 ? .Success : .Failure
	case luau.LUA_TSTRING:
		s := luau.stack_string(L, 1)
		switch s {
		case "success", "ok": st.outcome = .Success
		case "retry":         st.outcome = .Retry
		case:                 st.outcome = .Failure
		}
	case:
		st.outcome = .Failure
	}
	return 0
}

@(private = "file")
install_bg_bridge :: proc(rt: ^luau.Runtime, user: rawptr) {
	run_state := cast(^Bg_Run_State)user
	L := rt.L
	luau.pushlightuserdata(L, run_state)
	luau.pushcclosure(L, l_bg_finish, "_chiib_bg_finish", 1)
	luau.setglobal(L, "_chiib_bg_finish")

	luau.createtable(L, 0, 3)
	luau.push_string(L, run_state.ctx.id)
	luau.setfield(L, -2, "id")
	luau.push_string(L, run_state.ctx.payload)
	luau.setfield(L, -2, "payload")
	luau.pushlightuserdata(L, run_state)
	luau.pushcclosure(L, l_bg_is_cancelled, "is_cancelled", 1)
	luau.setfield(L, -2, "is_cancelled")
	luau.setglobal(L, "_chiib_bg_job")
}

// run_bg_job executes a headless Luau background job using `cfg` and returns
// its `Job_Outcome`. May be called directly from a hybrid Odin `Job_Handler`
// proxy or registered directly via `register_bg_job_runner`.
run_bg_job :: proc(cfg: ^Bg_Job_Config, ctx: cap.Job_Context, allocator := context.allocator) -> cap.Job_Outcome {
	if cfg == nil || cfg.load_script == nil { return .Failure }
	src, ok := cfg.load_script(cfg.user, allocator)
	if !ok || len(src) == 0 { return .Failure }
	defer delete(src, allocator)

	run_state := Bg_Run_State{ctx = ctx, outcome = .Failure}

	mods := make([dynamic]luau.Module_Installer, 0, len(cfg.modules) + 4, allocator)
	defer delete(mods)
	for m in cfg.modules {
		append(&mods, m)
	}
	if cfg.prepare != nil {
		cfg.prepare(cfg.user, &mods)
	}
	append(&mods, luau.Module_Installer{install = install_bg_bridge, user = &run_state})

	rt: luau.Runtime
	if !luau.init(&rt, {
		modules  = mods[:],
		on_log   = cfg.on_log,
		log_user = cfg.log_user,
	}, allocator) {
		if cfg.teardown != nil { cfg.teardown(cfg.user) }
		return .Failure
	}
	defer {
		luau.destroy(&rt)
		if cfg.teardown != nil {
			cfg.teardown(cfg.user)
		}
	}

	// Wrap the user's background script so it runs inside `task.spawn` and
	// reports its return value to `_chiib_bg_finish` while still being a valid
	// module with `init`/`frame` for `luau.load_module` + `step_headless`.
	b: strings.Builder
	strings.builder_init(&b, allocator)
	defer strings.builder_destroy(&b)
	strings.write_string(&b, "local _mod = (function()\n")
	strings.write_string(&b, src)
	strings.write_string(&b, "\nend)()\n")
	strings.write_string(&b, `
local _fn = type(_mod) == "function" and _mod or (type(_mod) == "table" and _mod.on_job or nil)
return {
	init = function()
		if type(_fn) ~= "function" then
			_chiib_bg_finish("failure")
			return {}
		end
		task.spawn(function()
			local ok, res = pcall(_fn, _chiib_bg_job)
			if not ok then
				chiib.log("bg job error: " .. tostring(res))
				_chiib_bg_finish("failure")
			else
				_chiib_bg_finish(res)
			end
		end)
		return {}
	end,
	frame = function(_) end,
}
`)

	name := len(cfg.script_name) > 0 ? cfg.script_name : "bg.luau"
	mod_id, lerr := luau.load_module(&rt, name, strings.to_string(b), cfg.policy)
	if lerr.kind != .None {
		return .Failure
	}

	timeout_ms := cfg.timeout_ms > 0 ? cfg.timeout_ms : 60_000
	start := time.now()
	for !run_state.done {
		if cap.job_is_cancelled(ctx) {
			return .Retry
		}
		elapsed_ms := i64(time.duration_milliseconds(time.since(start)))
		if elapsed_ms >= timeout_ms {
			return .Retry
		}
		serr := luau.step_headless(&rt, mod_id, elapsed_ms)
		if serr.kind != .None {
			return .Failure
		}
		if run_state.done { break }
		time.sleep(2 * time.Millisecond)
	}
	return run_state.outcome
}

@(private = "file")
bg_runner_trampoline :: proc(ctx: cap.Job_Context, user: rawptr) -> cap.Job_Outcome {
	return run_bg_job(cast(^Bg_Job_Config)user, ctx)
}

// register_bg_job_runner installs `run_bg_job` as the process-wide
// `capabilities.job_set_handler` dispatcher. `cfg` must outlive the process
// (e.g. a package-level global).
register_bg_job_runner :: proc(cfg: ^Bg_Job_Config) {
	cap.job_set_handler(bg_runner_trampoline, cfg)
}
