package ui

import "core:mem"
import "core:testing"
import r "chiib:render"

@(test)
test_transition_settled_vs_active_and_sem_hidden :: proc(t: ^testing.T) {
	ctx: Context
	init(&ctx)
	defer destroy_context(&ctx)

	spec := Transition_Spec{
		outgoing = pose_fade(0.5),
		incoming = pose_fade(0.5),
		order    = .Incoming_Above,
	}

	// Active transition: both layers render, both inert, outgoing hidden from semantics.
	begin_frame(&ctx, {400, 300}, 1, 100)
	if transition_scope(&ctx) {
		for side in transition_sides(spec.order) {
			if transition_layer(&ctx, side, spec, active = true) {
				if side == .Outgoing {
					if key_scope(&ctx, "home") {
						box(&ctx, {
							key       = key(&ctx, "btn"),
							width     = fixed(100),
							height    = fixed(40),
							clickable = true,
							bg        = rgb(200, 0, 0),
							sem       = {role = .Button, label = "Home"},
						})
					}
				} else {
					if key_scope(&ctx, "detail") {
						box(&ctx, {
							key       = key(&ctx, "btn"),
							width     = fixed(100),
							height    = fixed(40),
							clickable = true,
							bg        = rgb(0, 200, 0),
							sem       = {role = .Button, label = "Detail"},
						})
					}
				}
			}
		}
	}
	err := end_frame(&ctx)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, ctx.wake_at_ms, i64(-1)) // host does not schedule wakes

	// Outgoing is hidden from semantics; incoming is visible.
	sems := sem_entries(&ctx)
	testing.expect_value(t, len(sems), 1)
	if len(sems) == 1 {
		testing.expect_value(t, sem_label(&ctx, sems[0]), "Detail")
	}

	// Pointer press while active must NOT hit either layer (both inert).
	push_event(&ctx, Event{kind = .Press, pos = {20, 20}, button = .Left})
	begin_frame(&ctx, {400, 300}, 1, 116)
	testing.expect_value(t, ctx.claimant_key, u64(0))
	// Now settle (active = false): incoming becomes interactive, same key.
	in_key: u64 = 0
	if transition_scope(&ctx) {
		if transition_layer(&ctx, .Incoming, spec, active = false) {
			if key_scope(&ctx, "detail") {
				in_key = key(&ctx, "btn")
				box(&ctx, {
					key       = in_key,
					width     = fixed(100),
					height    = fixed(40),
					clickable = true,
					bg        = rgb(0, 200, 0),
					sem       = {role = .Button, label = "Detail"},
				})
			}
		}
	}
	testing.expect_value(t, end_frame(&ctx), Error.None)
	// Next frame press hits the settled incoming button.
	push_event(&ctx, Event{kind = .Press, pos = {20, 20}, button = .Left})
	begin_frame(&ctx, {400, 300}, 1, 132)
	testing.expect_value(t, ctx.claimant_key, in_key)
	_ = end_frame(&ctx)
}

@(test)
test_isolate_z_prevents_layer_bleed_paint_and_hit :: proc(t: ^testing.T) {
	ctx: Context
	init(&ctx)
	defer destroy_context(&ctx)

	// Two sibling isolated containers at z = 0:
	// First has a Layer.Raised child (z = 32, red); second has a normal child (z = 0, blue).
	// Because both containers set isolate_z, blue MUST paint after red and win hit-testing.
	begin_frame(&ctx, {200, 200}, 1, 100)
	overlay(&ctx, {width = fill(), height = fill()})
	{
		overlay(&ctx, {width = fill(), height = fill(), isolate_z = true})
		box(&ctx, {
			key       = key(&ctx, "raised_in_a"),
			width     = fixed(100),
			height    = fixed(100),
			layer     = .Raised,
			clickable = true,
			bg        = rgb(255, 0, 0),
		})
		end(&ctx)

		overlay(&ctx, {width = fill(), height = fill(), isolate_z = true})
		box(&ctx, {
			key       = key(&ctx, "base_in_b"),
			width     = fixed(100),
			height    = fixed(100),
			clickable = true,
			bg        = rgb(0, 0, 255),
		})
		end(&ctx)
	}
	end(&ctx)
	testing.expect_value(t, end_frame(&ctx), Error.None)

	// Verify paint order: red rect emitted before blue rect.
	cl := &ctx.cmds
	red_idx := -1
	blue_idx := -1
	for ci in 0..<len(cl.cmds) {
		c := cl.cmds[ci]
		if c.tag != .Rect { continue }
		p := cl.rects[c.payload]
		if p.fill.r > 0.5 && p.fill.b < 0.1 { red_idx = ci }
		if p.fill.b > 0.5 && p.fill.r < 0.1 { blue_idx = ci }
	}
	testing.expect(t, red_idx >= 0 && blue_idx >= 0, "both rects should be emitted")
	testing.expect(t, red_idx < blue_idx, "isolated bottom layer's Raised child must paint before top layer")

	// Verify hit-testing: pointer at (50, 50) hits base_in_b, not raised_in_a.
	push_event(&ctx, Event{kind = .Press, pos = {50, 50}, button = .Left})
	begin_frame(&ctx, {200, 200}, 1, 116)
	testing.expect_value(t, ctx.claimant_key, key(&ctx, "base_in_b"))
	_ = end_frame(&ctx)
}

@(test)
test_paint_offset_frac_scale_and_clip_under_transform :: proc(t: ^testing.T) {
	ctx: Context
	init(&ctx)
	defer destroy_context(&ctx)

	// Layer slides right by 50% of 400px (+200px) and contains a clipped child at (0,0,100,100).
	// The child's effective clip must translate to x=200..300 (not stay frozen at 0..100).
	spec := Transition_Spec{
		outgoing = POSE_IDENTITY,
		incoming = pose_combine(pose_slide_frac({0.5, 0}), pose_scale(1.0)),
		order    = .Incoming_Above,
	}

	begin_frame(&ctx, {400, 300}, 1, 100)
	if transition_scope(&ctx, {width = fixed(400), height = fixed(300)}) {
		if transition_layer(&ctx, .Incoming, spec, active = true) {
			overlay(&ctx, {width = fixed(100), height = fixed(100), clip = .Local})
			box(&ctx, {width = fixed(80), height = fixed(80), bg = rgb(0, 255, 0)})
			end(&ctx)
		}
	}
	testing.expect_value(t, end_frame(&ctx), Error.None)

	cl := &ctx.cmds
	found_green := false
	for &c in cl.cmds {
		if c.tag != .Rect { continue }
		p := cl.rects[c.payload]
		if p.fill.g > 0.5 {
			found_green = true
			xf_idx := r.cmd_xform_idx(&c)
			testing.expect(t, xf_idx != r.NO_XFORM, "sliding child must carry paint xform")
			if xf_idx != r.NO_XFORM {
				xf := cl.xforms[xf_idx]
				testing.expect(t, abs(xf.tx - 200) < 0.01, "expected +200px translation from offset_frac=0.5")
			}
			testing.expect(t, c.clip_idx != r.NO_CLIP, "clipped child must have a clip")
			if c.clip_idx != r.NO_CLIP {
				cr := cl.clips[c.clip_idx].rect
				testing.expect(t, abs(cr[0] - 200) < 0.01, "child clip x must translate with paint_offset")
				testing.expect(t, abs(cr[2] - 100) < 0.01, "child clip width must remain 100")
			}
		}
	}
	testing.expect(t, found_green, "green rect should not be culled")
}

@(test)
test_tween_step_reverse_and_motion_scale_zero :: proc(t: ^testing.T) {
	ctx: Context
	init(&ctx)
	defer destroy_context(&ctx)

	tw: Tween
	tween_start(&tw, 200) // 0 -> 1 over 200ms

	// Frame 1: dt = 0 (first frame), still active and schedules wake.
	begin_frame(&ctx, {200, 200}, 1, 1000)
	v, act := tween_step(&ctx, &tw)
	testing.expect(t, act)
	testing.expect_value(t, v, f32(0))
	testing.expect(t, ctx.wake_at_ms >= 0, "active tween must wake next frame")
	_ = end_frame(&ctx)

	// Advance 50ms -> t = 0.25.
	begin_frame(&ctx, {200, 200}, 1, 1050)
	v, act = tween_step(&ctx, &tw)
	testing.expect(t, act)
	testing.expect(t, abs(v - 0.25) < 0.001)
	_ = end_frame(&ctx)

	// Reverse toward 0 (predictive-back cancel).
	tween_reverse(&tw, 0, 200)
	begin_frame(&ctx, {200, 200}, 1, 1100) // +50ms -> t = 0.0, settles.
	v, act = tween_step(&ctx, &tw)
	testing.expect(t, !act)
	testing.expect_value(t, v, f32(0))
	testing.expect_value(t, ctx.wake_at_ms, i64(-1)) // settled: 0 Hz
	_ = end_frame(&ctx)

	// motion_scale == 0 snaps immediately on first step.
	ctx.motion_scale = 0
	tween_start(&tw, 300)
	begin_frame(&ctx, {200, 200}, 1, 1116)
	v, act = tween_step(&ctx, &tw)
	testing.expect(t, !act)
	testing.expect_value(t, v, f32(1))
	testing.expect_value(t, ctx.wake_at_ms, i64(-1))
	_ = end_frame(&ctx)
}

@(test)
test_transition_steady_state_zero_alloc :: proc(t: ^testing.T) {
	ta: mem.Tracking_Allocator
	mem.tracking_allocator_init(&ta, context.allocator)
	defer mem.tracking_allocator_destroy(&ta)
	context.allocator = mem.tracking_allocator(&ta)

	ctx: Context
	init(&ctx)
	defer destroy_context(&ctx)

	run_frame :: proc(ctx: ^Context, now: i64, p: f32) {
		spec := Transition_Spec{
			outgoing = pose_combine(pose_fade(1 - p), pose_slide({Px(-30 * p), 0})),
			incoming = pose_combine(pose_fade(p), pose_slide({Px(30 * (1 - p)), 0})),
			order    = .Incoming_Above,
		}
		begin_frame(ctx, {400, 300}, 1, now)
		if transition_scope(ctx) {
			for side in transition_sides(spec.order) {
				if transition_layer(ctx, side, spec, active = true) {
					if side == .Outgoing {
						if key_scope(ctx, "a") {
							box(ctx, {key = key(ctx, "b"), width = fixed(80), height = fixed(40), bg = rgb(100, 100, 100), sem = {role = .Button, label = "A"}})
						}
					} else {
						if key_scope(ctx, "b") {
							box(ctx, {key = key(ctx, "b"), width = fixed(80), height = fixed(40), bg = rgb(120, 120, 120), sem = {role = .Button, label = "B"}})
						}
					}
				}
			}
		}
		_ = end_frame(ctx)
	}

	// Warmup frames.
	for i in 0..<5 {
		run_frame(&ctx, i64(100 + i * 16), f32(i) * 0.1)
	}
	base_allocs := ta.total_allocation_count
	for i in 0..<10 {
		run_frame(&ctx, i64(200 + i * 16), 0.1 + f32(i) * 0.08)
	}
	testing.expect_value(t, ta.total_allocation_count, base_allocs)
}
