package capabilities

import "core:hash"
import "core:sync"
import plug "chiib:plugin"

// Job_Network constrains which network type must be active before the OS
// runs a scheduled background job.
Job_Network :: enum u8 {
	Any,       // no network required
	Connected, // any internet-capable network (Wi-Fi, cellular, ethernet)
	Unmetered, // unmetered network only (typically Wi-Fi)
}

// Job_Policy controls conflict resolution when scheduling a job whose `id`
// is already pending.
Job_Policy :: enum u8 {
	Keep,    // keep the existing scheduled job; ignore the new request
	Replace, // cancel and replace the existing scheduled job
}

// Job_Backoff selects retry delay growth when a job returns `.Retry`.
Job_Backoff :: enum u8 {
	Exponential,
	Linear,
}

// Job_Outcome is returned by a `Job_Handler` to tell the OS scheduler whether
// the job completed or should be retried with backoff.
Job_Outcome :: enum i32 {
	Success = 0,
	Retry   = 1,
	Failure = 2,
}

// Job_Spec configures a persistent OS-scheduled background job (mobile only;
// desktop returns `plug.Error{kind = .Unsupported_Platform}`).
Job_Spec :: struct {
	id:               string,      // unique stable job key (required)
	periodic_ms:      i64,         // 0 = one-shot; >0 = periodic (Android minimum 15 min)
	initial_delay_ms: i64,         // minimum delay before first run (one-shot only)
	network:          Job_Network,
	charging:         bool,        // require device to be charging
	battery_not_low:  bool,        // require battery not low
	expedited:        bool,        // run as expedited job (one-shot, Android API 31+)
	persisted:        bool,        // survive device reboot (needs RECEIVE_BOOT_COMPLETED)
	policy:           Job_Policy,  // .Keep (default) or .Replace
	backoff:          Job_Backoff, // .Exponential (default) or .Linear
	backoff_ms:       i64,         // initial retry backoff in ms (0 = OS default, 30s)
	payload:          string,      // small UTF-8/JSON string persisted with the job
}

// Job_Context is passed to the registered `Job_Handler` when the OS wakes
// the process to execute a scheduled job.
Job_Context :: struct {
	id:        string,
	payload:   string,
	cancelled: ^bool, // atomic flag set true if the OS preempts the job (check via job_is_cancelled)
}

// Job_Handler executes a background job on a worker thread. Must be safe to
// run in a headless cold-started process (no UI / Activity).
Job_Handler :: proc(ctx: Job_Context, user: rawptr) -> Job_Outcome

@(private = "file")
g_job_mu: sync.Mutex
@(private = "file")
g_job_handler: Job_Handler
@(private = "file")
g_job_user: rawptr

// job_set_handler installs the process-wide background job dispatcher. Call
// once from `@(init)` so cold-started mobile background services (with no UI
// Activity) can dispatch directly into Odin or proxy to Luau.
job_set_handler :: proc(handler: Job_Handler, user: rawptr = nil) {
	sync.mutex_lock(&g_job_mu)
	g_job_handler = handler
	g_job_user = user
	sync.mutex_unlock(&g_job_mu)
}

// job_is_cancelled reports whether the OS has requested preemption of `ctx`.
job_is_cancelled :: proc(ctx: Job_Context) -> bool {
	if ctx.cancelled == nil { return false }
	return sync.atomic_load_explicit(ctx.cancelled, .Acquire)
}

// job_dispatch invokes the registered process-wide `Job_Handler` for
// `(id, payload)`. Returns `.Failure` when no handler is installed.
job_dispatch :: proc(id, payload: string, cancelled: ^bool = nil) -> Job_Outcome {
	sync.mutex_lock(&g_job_mu)
	fn := g_job_handler
	user := g_job_user
	sync.mutex_unlock(&g_job_mu)
	if fn == nil { return .Failure }
	return fn(Job_Context{id = id, payload = payload, cancelled = cancelled}, user)
}

// job_id_to_i32 deterministically maps a string job ID to a non-zero positive
// 32-bit integer suitable for Android `JobScheduler`.
job_id_to_i32 :: proc(id: string) -> i32 {
	if len(id) == 0 { return 1 }
	v := i32(hash.fnv32a(transmute([]u8)id) & 0x7FFFFFFF)
	return v == 0 ? 1 : v
}

// job_schedule enqueues a persistent OS background job on mobile platforms.
// Returns `.Unsupported_Platform` on desktop hosts.
job_schedule :: proc(h: ^Host, spec: Job_Spec) -> plug.Error {
	if len(spec.id) == 0 {
		return plug.Error{kind = .Invalid_Args, message = "job id required"}
	}
	if h == nil || h.hooks.job_schedule == nil {
		return plug.Error{kind = .Unsupported_Platform, message = "background jobs are unsupported on this platform"}
	}
	return h.hooks.job_schedule(h.hooks.user, spec)
}

// job_cancel cancels a scheduled background job by `id`. Returns
// `.Unsupported_Platform` on desktop hosts.
job_cancel :: proc(h: ^Host, id: string) -> plug.Error {
	if len(id) == 0 {
		return plug.Error{kind = .Invalid_Args, message = "job id required"}
	}
	if h == nil || h.hooks.job_cancel == nil {
		return plug.Error{kind = .Unsupported_Platform, message = "background jobs are unsupported on this platform"}
	}
	return h.hooks.job_cancel(h.hooks.user, id)
}

// job_cancel_all cancels every background job scheduled by this app. Returns
// `.Unsupported_Platform` on desktop hosts.
job_cancel_all :: proc(h: ^Host) -> plug.Error {
	if h == nil || h.hooks.job_cancel_all == nil {
		return plug.Error{kind = .Unsupported_Platform, message = "background jobs are unsupported on this platform"}
	}
	return h.hooks.job_cancel_all(h.hooks.user)
}

// job_is_scheduled reports whether a job with `id` is currently pending in
// the OS scheduler. Returns `.Unsupported_Platform` on desktop hosts.
job_is_scheduled :: proc(h: ^Host, id: string) -> (bool, plug.Error) {
	if len(id) == 0 {
		return false, plug.Error{kind = .Invalid_Args, message = "job id required"}
	}
	if h == nil || h.hooks.job_is_scheduled == nil {
		return false, plug.Error{kind = .Unsupported_Platform, message = "background jobs are unsupported on this platform"}
	}
	return h.hooks.job_is_scheduled(h.hooks.user, id)
}
