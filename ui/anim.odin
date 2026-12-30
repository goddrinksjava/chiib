package ui

import "core:math"

// Animation store + wakes.
//
// Lifetime is forget-if-unqueried-one-frame, deliberately: a key not
// queried during a frame is forgotten (swept at next begin_frame) and
// a re-queried key is born fresh at target/from. No grace semantics
// for values — widgets that must survive fade-outs keep declaring
// (popups do exactly this).

// anim_step advances `current` toward `target` with half-life decay:
// current += (target-current) * (1 - 2^(-dt/half_life)); snaps to
// target within eps. Pure: exposed for app-owned state too.
anim_step :: proc(current, target, half_life_ms, eps, dt_ms: f32) -> f32 {
	if half_life_ms <= 0 { return target }
	if dt_ms <= 0 { return current }
	diff := target - current
	if diff <= eps && diff >= -eps { return target }
	k := 1.0 - exp2_neg(dt_ms / half_life_ms)
	next := current + diff * k
	nd := target - next
	if nd <= eps && nd >= -eps { return target }
	return next
}

exp2_neg :: proc(x: f32) -> f32 {
	// 2^-x for x >= 0 via exp2/log2-free polynomial on frac + ldexp
	if x <= 0 { return 1 }
	if x > 126.0 { return 0 }
	if !(x >= 0) { return 0 } // NaN
	i := int(x)
	frac := x - f32(i)
	p := 1.0 + frac * (-0.69314718 + frac * (0.24022651 - frac * (0.05550411 -
		frac * (0.00961813 - frac * 0.00133336))))
	return p * ldexp_neg(i)
}

ldexp_neg :: proc(i: int) -> f32 {
	// 2^-i via exponent bits
	bits := u32(127 - i) << 23
	return transmute(f32)bits
}

// anim returns the animated value for `key`, born at `target` on
// first query (no initial jump) and stepped toward it since.
anim :: proc(ctx: ^Context, key: u64, target: f32, half_life_ms: f32, eps: f32) -> f32 {
	return anim_from(ctx, key, target, target, half_life_ms, eps)
}

// anim_from is anim() born at `from` (entrance animations).
anim_from :: proc(ctx: ^Context, key: u64, from: f32, target: f32, half_life_ms: f32, eps: f32) -> f32 {
	e := anim_entry(ctx, key)
	e.half_life_ms = half_life_ms
	e.eps = eps
	scale := ctx.motion_scale
	if !(scale > 0) {
		e.current = target
		e.touched = ctx.frame_no
		e.just_born = false
		return target
	}
	if e.just_born {
		e.current = from
		e.just_born = false
	}
	if e.touched != ctx.frame_no {
		e.current = anim_step(e.current, target, half_life_ms * scale, eps, f32(ctx.dt_ms))
		e.touched = ctx.frame_no
	}
	if e.current != target { wake_next_frame(ctx) }
	return e.current
}

Anim_Entry_Ex :: struct {
	key:          u64,
	current:      f32,
	half_life_ms: f32,
	eps:          f32,
	touched:      u64,
	just_born:    bool,
}

Spring_Entry_Ex :: struct {
	key:       u64,
	current:   f32,
	velocity:  f32,
	touched:   u64,
	just_born: bool,
}

// spring_step advances a damped harmonic oscillator (unit mass) from
// `(current, velocity)` toward `target` over `dt_ms` using the exact
// analytical solution (unconditionally stable for any `dt_ms`). Snaps to
// `(target, 0)` once within `eps`.
spring_step :: proc(
	current, velocity, target, stiffness, damping_ratio, eps, dt_ms: f32,
) -> (next_val, next_vel: f32) {
	if !(stiffness > 0) { return target, 0 }
	if dt_ms <= 0 { return current, velocity }
	x0 := current - target
	v0 := velocity
	if abs(x0) <= eps && abs(v0) <= eps * 10.0 {
		return target, 0
	}
	dt := dt_ms * 0.001
	omega := math.sqrt_f32(stiffness)
	zeta := max(damping_ratio, f32(0.001))

	x, v: f32
	if zeta < 0.9999 {
		// Underdamped
		omega_d := omega * math.sqrt_f32(1.0 - zeta * zeta)
		decay := math.exp_f32(-zeta * omega * dt)
		cos_t := math.cos_f32(omega_d * dt)
		sin_t := math.sin_f32(omega_d * dt)
		a := x0
		b := (v0 + zeta * omega * x0) / omega_d
		x = decay * (a * cos_t + b * sin_t)
		v = decay * ((b * omega_d - a * zeta * omega) * cos_t - (a * omega_d + b * zeta * omega) * sin_t)
	} else if zeta <= 1.0001 {
		// Critically damped
		decay := math.exp_f32(-omega * dt)
		a := x0
		b := v0 + omega * x0
		x = decay * (a + b * dt)
		v = decay * (b - omega * (a + b * dt))
	} else {
		// Overdamped
		sq := math.sqrt_f32(zeta * zeta - 1.0)
		r1 := -omega * (zeta - sq)
		r2 := -omega * (zeta + sq)
		c2 := (v0 - r1 * x0) / (r2 - r1)
		c1 := x0 - c2
		e1 := math.exp_f32(r1 * dt)
		e2 := math.exp_f32(r2 * dt)
		x = c1 * e1 + c2 * e2
		v = c1 * r1 * e1 + c2 * r2 * e2
	}

	if abs(x) <= eps && abs(v) <= eps * 10.0 {
		return target, 0
	}
	return target + x, v
}

// spring returns the spring-animated value for `key`, born at `target` on
// first query (no initial jump) and stepped toward it since. Respects
// `ctx.motion_scale`.
spring :: proc(ctx: ^Context, key: u64, target, stiffness, damping_ratio, eps: f32) -> f32 {
	return spring_from(ctx, key, target, target, stiffness, damping_ratio, eps)
}

// spring_from is spring() born at `from` (entrance animations).
spring_from :: proc(ctx: ^Context, key: u64, from, target, stiffness, damping_ratio, eps: f32) -> f32 {
	e, _ := store_get_or_insert(&ctx.spring_table, &ctx.springs, key, Spring_Entry_Ex{key = key, just_born = true, touched = 0})
	scale := ctx.motion_scale
	if !(scale > 0) {
		e.current = target
		e.velocity = 0
		e.touched = ctx.frame_no
		e.just_born = false
		return target
	}
	if e.just_born {
		e.current = from
		e.velocity = 0
		e.just_born = false
	}
	if e.touched != ctx.frame_no {
		e.current, e.velocity = spring_step(e.current, e.velocity, target, stiffness, damping_ratio, eps, f32(ctx.dt_ms) / scale)
		e.touched = ctx.frame_no
	}
	if e.current != target || e.velocity != 0 { wake_next_frame(ctx) }
	return e.current
}

// Tween is an app-owned linear progress clock in [0, 1] for duration-based
// transitions. Feed `t` through an easing proc (e.g. `m3.ease_standard`) or
// use directly. Reversing `target` (1 -> 0) supports predictive-back cancel.
Tween :: struct {
	t:           f32,
	target:      f32,
	duration_ms: f32,
	active:      bool,
}

// tween_start begins a tween from `from` to `to` over `duration_ms`.
tween_start :: proc(tw: ^Tween, duration_ms: f32, from: f32 = 0, to: f32 = 1) {
	if tw == nil { return }
	tw.t = clamp(from, 0, 1)
	tw.target = clamp(to, 0, 1)
	tw.duration_ms = duration_ms
	tw.active = tw.t != tw.target
}

// tween_reverse redirects a tween from its current `t` toward `target` over
// `duration_ms` (full-range duration; remaining time scales with distance).
tween_reverse :: proc(tw: ^Tween, target: f32, duration_ms: f32) {
	if tw == nil { return }
	tw.target = clamp(target, 0, 1)
	tw.duration_ms = duration_ms
	tw.active = tw.t != tw.target
}

// tween_step advances `tw` using `ctx.dt_ms` and `ctx.motion_scale`, scheduling
// `wake_next_frame` only while active. Snaps immediately to `target` when
// `ctx.motion_scale <= 0` or `duration_ms <= 0`.
tween_step :: proc(ctx: ^Context, tw: ^Tween) -> (t: f32, active: bool) {
	if tw == nil { return 0, false }
	if !tw.active { return tw.t, false }
	scale := ctx != nil ? ctx.motion_scale : 1.0
	if !(scale > 0) || !(tw.duration_ms > 0) {
		tw.t = tw.target
		tw.active = false
		return tw.t, false
	}
	dt := ctx != nil ? f32(ctx.dt_ms) : 0
	if dt > 0 {
		step := dt / (tw.duration_ms * scale)
		if tw.target > tw.t {
			tw.t = min(tw.t + step, tw.target)
		} else {
			tw.t = max(tw.t - step, tw.target)
		}
	}
	if tw.t == tw.target {
		tw.active = false
	} else if ctx != nil {
		wake_next_frame(ctx)
	}
	return tw.t, tw.active
}

// Shared open-addressed keyed store helpers used by both anims and ix_state.
@(private)
store_hash :: proc(key: u64) -> u64 {
	h := key ~ (key >> 29)
	h *= 0xBF58476D1CE4E5B9
	h ~= h >> 32
	return h
}

@(private)
store_find_slot :: proc(tbl: []i32, items: []$T, key: u64) -> int {
	if len(tbl) == 0 { return -1 }
	mask := u64(len(tbl) - 1)
	slot := store_hash(key) & mask
	for probe in 0..<len(tbl) {
		s := int((slot + u64(probe)) & mask)
		v := tbl[s]
		if v == 0 { return -1 }
		if v > 0 && int(v - 1) < len(items) && items[v - 1].key == key { return s }
	}
	return -1
}

@(private)
store_place :: proc(tbl: ^[]i32, key: u64, idx: int) {
	if len(tbl^) == 0 { tbl^ = make([]i32, 64) }
	mask := u64(len(tbl^) - 1)
	slot := store_hash(key) & mask
	for probe in 0..<len(tbl^) {
		s := int((slot + u64(probe)) & mask)
		if tbl^[s] == 0 { tbl^[s] = i32(idx) + 1; return }
	}
}

@(private)
store_grow :: proc(tbl: ^[]i32, items: []$T) {
	old := tbl^
	bigger := make([]i32, len(old) * 2)
	tbl^ = bigger
	mask := u64(len(bigger) - 1)
	for i in 0..<len(items) {
		slot := store_hash(items[i].key) & mask
		for probe in 0..<len(bigger) {
			s := int((slot + u64(probe)) & mask)
			if bigger[s] == 0 { bigger[s] = i32(i) + 1; break }
		}
	}
	delete(old)
}

@(private)
store_remove_at :: proc(tbl: ^[]i32, items: ^[dynamic]$T, i: int) {
	key := items[i].key
	last := len(items) - 1
	if len(tbl^) > 0 {
		mask := u64(len(tbl^) - 1)
		if s := store_find_slot(tbl^, items[:], key); s >= 0 {
			tbl^[s] = 0
			j := (u64(s) + 1) & mask
			for tbl^[j] != 0 {
				v := tbl^[j]
				natural := store_hash(items[v - 1].key) & mask
				if ((u64(s) - natural) & mask) < ((j - natural) & mask) {
					tbl^[s] = v
					tbl^[j] = 0
					s = int(j)
				}
				j = (j + 1) & mask
			}
		}
	}
	if i != last {
		items[i] = items[last]
		if slot := store_find_slot(tbl^, items[:], items[i].key); slot >= 0 {
			tbl^[slot] = i32(i) + 1
		}
	}
	resize(items, last)
}

@(private)
store_get_or_insert :: proc(tbl: ^[]i32, items: ^[dynamic]$T, key: u64, init_val: T) -> (^T, bool) {
	if slot := store_find_slot(tbl^, items[:], key); slot >= 0 {
		return &items[int(tbl^[slot] - 1)], false
	}
	if len(tbl^) == 0 { tbl^ = make([]i32, 64) }
	if (len(items) + 1) * 10 >= len(tbl^) * 7 { store_grow(tbl, items[:]) }
	append(items, init_val)
	store_place(tbl, key, len(items) - 1)
	for len(items) > 4096 {
		cold := 0
		for i in 1..<len(items) {
			if items[i].touched < items[cold].touched { cold = i }
		}
		store_remove_at(tbl, items, cold)
	}
	if slot2 := store_find_slot(tbl^, items[:], key); slot2 >= 0 {
		return &items[int(tbl^[slot2] - 1)], true
	}
	return &items[len(items)-1], true
}

@(private)
store_sweep_forgotten :: proc(tbl: ^[]i32, items: ^[dynamic]$T, frame_no: u64) {
	i := 0
	for i < len(items) {
		if items[i].touched + 1 < frame_no {
			store_remove_at(tbl, items, i)
		} else {
			i += 1
		}
	}
}

// anim_entry finds/creates the store slot (born flag distinguishes
// first query this lifetime from continued stepping).
anim_entry :: proc(ctx: ^Context, key: u64) -> ^Anim_Entry_Ex {
	assert(key != 0, "anim with anonymous key")
	e, _ := store_get_or_insert(&ctx.anim_table, &ctx.anims, key, Anim_Entry_Ex{key = key, just_born = true, touched = 0})
	return e
}

anim_sweep_forgotten :: proc(ctx: ^Context) {
	store_sweep_forgotten(&ctx.anim_table, &ctx.anims, ctx.frame_no)
	store_sweep_forgotten(&ctx.spring_table, &ctx.springs, ctx.frame_no)
}

// dt_ms is the frame delta in ms (0 on first frame and after idle
// gaps > 250ms — "idle dt ≡ 0": anims pause across idle
// instead of jumping; use `now_ms` / `deadline_reached` for wall-clock delays).
dt_ms :: proc(ctx: ^Context) -> i64 { return ctx.dt_ms }

// deadline_reached tracks a wall-clock delay (`delay_ms`) using `ctx.now_ms`
// (immune to the >250ms idle `dt_ms == 0` reset) and automatically schedules
// `ui.wake` while pending. Initialize `since_ms^ = -1` (or pass `active=false`
// to reset it). Returns true once `ctx.now_ms - since_ms^ >= delay_ms`.
deadline_reached :: proc(ctx: ^Context, since_ms: ^i64, active: bool, delay_ms: i64) -> bool {
	if !active {
		since_ms^ = -1
		return false
	}
	if since_ms^ < 0 {
		since_ms^ = ctx.now_ms
	}
	if ctx.now_ms - since_ms^ >= delay_ms {
		return true
	}
	wake(ctx, since_ms^ + delay_ms)
	return false
}

// wake requests a frame no later than at_ms (shell poll deadline).
wake :: proc(ctx: ^Context, at_ms: i64) {
	if ctx.wake_at_ms < 0 || at_ms < ctx.wake_at_ms {
		ctx.wake_at_ms = at_ms
	}
}

// wake_next_frame requests a build on the next pump iteration.
// Scheduled automatically by discrete interaction queries (signal/
// signal_in action edges, press_outside true, key/text/wheel consumers,
// text_input/editor edits and commit, focus changes, scroll movement)
// and delayed widget outcomes (menu/palette k==0, combo search_due).
// Pointer motion, bare left-press, background/unqueried clicks, and
// peek queries never schedule a wake.
wake_next_frame :: proc(ctx: ^Context) {
	ctx.wake_at_ms = ctx.now_ms
}

// wake_due reports whether a published wake deadline has been reached
// at now_ms.
wake_due :: proc(ctx: ^Context, now_ms: i64) -> bool {
	return ctx.wake_at_ms >= 0 && now_ms >= ctx.wake_at_ms
}

// poll_timeout_ms_at computes the shell poll timeout at now_ms: -1
// blocks until the next platform event when no wake is pending;
// otherwise the unclamped remaining milliseconds to ctx.wake_at_ms
// clamped to [0, max(i32)].
poll_timeout_ms_at :: proc(ctx: ^Context, now_ms: i64) -> i32 {
	if ctx.wake_at_ms < 0 { return -1 }
	d := ctx.wake_at_ms - now_ms
	if d <= 0 { return 0 }
	if d > i64(max(i32)) { return max(i32) }
	return i32(d)
}

// poll_timeout_ms computes the shell poll timeout at ctx.now_ms
// (see poll_timeout_ms_at).
poll_timeout_ms :: proc(ctx: ^Context) -> i32 {
	return poll_timeout_ms_at(ctx, ctx.now_ms)
}

// Cursor shapes (shell maps to platform cursors; last request wins
// per frame, read via cursor_shape()).
Cursor_Shape :: enum u8 {
	Arrow,
	Text,
	Hand,
	Grab,
	Grabbing,
	Resize_EW,
	Resize_NS,
	Resize_NESW,
	Resize_NWSE,
	None,
}

cursor_request :: proc(ctx: ^Context, shape: Cursor_Shape) {
	ctx.cursor_shape = shape
	ctx.cursor_requested = true
}

// pointer_lock_request asks the shell to lock the OS pointer and stream
// relative deltas for this frame (cleared each begin_frame). Call on every
// frame the lock should stay active (e.g. while dragging a scrubbable value
// or rotating a 3D camera). No-op when the platform does not support locking.
pointer_lock_request :: proc(ctx: ^Context) {
	if ctx == nil { return }
	ctx.pointer_lock_requested = true
}

// is_pointer_locked reports whether the platform currently holds an active
// pointer lock on this context's window.
is_pointer_locked :: proc(ctx: ^Context) -> bool {
	if ctx == nil { return false }
	return ctx.pointer_locked
}

// pointer_relative_delta returns the accumulated relative pointer motion
// (in physical Px) received since the previous frame while pointer lock is
// active (zero when unlocked or no relative motion arrived).
pointer_relative_delta :: proc(ctx: ^Context) -> Vec2 {
	if ctx == nil { return {} }
	return ctx.pointer_rel_delta
}

// pointer_mods returns the latest modifier mask (Mods_*) observed on pointer
// or relative-pointer events.
pointer_mods :: proc(ctx: ^Context) -> u32 {
	if ctx == nil { return 0 }
	return ctx.pointer_mods
}
