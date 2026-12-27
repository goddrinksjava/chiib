package ui

// One-shot timing helpers over the frame clock (plan §2.7). The zero
// value is idle: `active` distinguishes a timer started at now_ms == 0
// from an unset one. All deadlines use Context.now_ms, the same domain
// as wake().

Timer :: struct {
	t0:     i64,
	active: bool,
}

// timer_running reports whether the timer was started and not stopped.
timer_running :: proc(t: ^Timer) -> bool {
	return t.active
}

// timer_stop clears the timer (idempotent).
timer_stop :: proc(t: ^Timer) {
	t.active = false
}

// timer_start starts the timer at the current frame's now_ms only when
// it is not already running (idempotent start edge).
timer_start :: proc(ctx: ^Context, t: ^Timer) {
	if !t.active {
		t.t0 = ctx.now_ms
		t.active = true
	}
}

// timer_restart resets the timer to the current frame's now_ms whether
// or not it was running.
timer_restart :: proc(ctx: ^Context, t: ^Timer) {
	t.t0 = ctx.now_ms
	t.active = true
}

// timer_elapsed returns the ms since the timer started, clamped to >= 0
// (a clock that moved backwards reads as 0). ok is false when idle.
timer_elapsed :: proc(ctx: ^Context, t: ^Timer) -> (elapsed: i64, ok: bool) {
	if !t.active { return 0, false }
	e := ctx.now_ms - t.t0
	if e < 0 { e = 0 }
	return e, true
}

// timer_wake schedules a frame at t0 + delay_ms when the timer is
// running and that deadline is still in the future.
timer_wake :: proc(ctx: ^Context, t: ^Timer, delay_ms: i64) {
	if !t.active { return }
	deadline := t.t0 + delay_ms
	if ctx.now_ms < deadline { wake(ctx, deadline) }
}

// timer_window reports whether the timer is inside the shown window
// [delay_ms, until_ms); before delay_ms it schedules a wake at both
// boundaries that are still ahead, and at or after until_ms it stops
// the timer (auto-stop) and returns false.
timer_window :: proc(ctx: ^Context, t: ^Timer, delay_ms, until_ms: i64) -> bool {
	e, ok := timer_elapsed(ctx, t)
	if !ok { return false }
	if e >= until_ms {
		timer_stop(t)
		return false
	}
	start_at := t.t0 + delay_ms
	if ctx.now_ms < start_at { wake(ctx, start_at) }
	end_at := t.t0 + until_ms
	if ctx.now_ms < end_at { wake(ctx, end_at) }
	return e >= delay_ms
}
