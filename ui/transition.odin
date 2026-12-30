package ui

// Stateless view-transition presentation primitives.
//
// The app owns view snapshots, transition progress `t` in [0, 1], timing
// (e.g. `ui.Tween`, `ui.spring`, or `ui.back_progress`), and view key scopes.
// `transition_scope` and `transition_layer` handle clipping, stacking-context
// isolation (`isolate_z`), input suppression (`inert_scope`), outgoing semantic
// hiding (`sem_hidden_scope`), alpha, and paint-only transforms.

// Transition_Side identifies which snapshot a `transition_layer` presents.
Transition_Side :: enum u8 {
	Outgoing,
	Incoming,
}

// Transition_Order selects which layer paints on top during a transition.
Transition_Order :: enum u8 {
	Incoming_Above, // zero default: push / enter on top
	Outgoing_Above, // pop / reveal beneath outgoing
}

// Transition_Pose holds the evaluated paint-only transform and opacity for
// one transition layer at the current frame's progress `t`.
Transition_Pose :: struct {
	alpha:       f32,       // 0..1 opacity multiplier
	offset:      Vec2,      // paint-only translation in physical px
	offset_frac: Vec2,      // paint-only translation as fraction of layer solved size
	scale:       f32,       // 0 or 1 = identity; >0 scales about `origin`
	origin:      Squish_At, // pivot for `scale` (.Center default)
}

// POSE_IDENTITY is the no-op Transition_Pose (opaque, untranslated, unscaled).
POSE_IDENTITY :: Transition_Pose{alpha = 1, scale = 1}

// Transition_Spec pairs evaluated poses for both layers with their stacking order.
Transition_Spec :: struct {
	outgoing: Transition_Pose,
	incoming: Transition_Pose,
	order:    Transition_Order,
}

// pose_fade returns a pose with only opacity set.
pose_fade :: proc "contextless" (alpha: f32) -> Transition_Pose {
	return {alpha = clamp(alpha, 0, 1), scale = 1}
}

// pose_slide returns a pose translated by `offset` physical pixels.
pose_slide :: proc "contextless" (offset: Vec2) -> Transition_Pose {
	return {alpha = 1, offset = offset, scale = 1}
}

// pose_slide_frac returns a pose translated by `frac` of the layer's solved size.
pose_slide_frac :: proc "contextless" (frac: Vec2) -> Transition_Pose {
	return {alpha = 1, offset_frac = frac, scale = 1}
}

// pose_scale returns a pose scaled uniformly about `origin`.
pose_scale :: proc "contextless" (scale: f32, origin: Squish_At = .Center) -> Transition_Pose {
	return {alpha = 1, scale = scale, origin = origin}
}

// pose_combine composes two poses: alphas and scales multiply, offsets add.
// `b.origin` wins when `b.origin != .Center`, else `a.origin`.
pose_combine :: proc "contextless" (a, b: Transition_Pose) -> Transition_Pose {
	sa := a.scale > 0 ? a.scale : 1
	sb := b.scale > 0 ? b.scale : 1
	orig := b.origin != .Center ? b.origin : a.origin
	return {
		alpha       = clamp(a.alpha * b.alpha, 0, 1),
		offset      = {a.offset.x + b.offset.x, a.offset.y + b.offset.y},
		offset_frac = {a.offset_frac.x + b.offset_frac.x, a.offset_frac.y + b.offset_frac.y},
		scale       = sa * sb,
		origin      = orig,
	}
}

// transition_sides returns the declaration order (bottom first, top second)
// for `order`. Iterate this inside `transition_scope` when `active` is true.
transition_sides :: proc "contextless" (order: Transition_Order) -> [2]Transition_Side {
	if order == .Outgoing_Above {
		return {.Incoming, .Outgoing}
	}
	return {.Outgoing, .Incoming}
}

// transition_scope opens a clipped `.Overlay` container that bounds both
// transition layers. Unset width/height default to `fill()`; unset clip
// defaults to `.Local`.
@(deferred_in = transition_scope_end)
transition_scope :: proc(ctx: ^Context, o: Options = {}, loc := #caller_location) -> bool {
	oo := o
	if oo.width.kind == .Unset { oo.width = fill() }
	if oo.height.kind == .Unset { oo.height = fill() }
	if oo.clip == .None { oo.clip = .Local }
	overlay(ctx, oo, loc)
	return true
}

transition_scope_end :: proc(ctx: ^Context, _: Options = {}, _: = #caller_location) {
	end(ctx)
}

// transition_layer opens one layer inside a `transition_scope`.
//
// When `active` is false, `.Incoming` is a transparent pass-through (no inert,
// no semantic hiding, no transform) and `.Outgoing` returns false without
// declaring a layer.
//
// When `active` is true, both layers are wrapped in `inert_scope(ctx, true)`
// and isolated into their own stacking context (`isolate_z = true`), `.Outgoing`
// is additionally hidden from semantics (`sem_hidden_scope`), and the layer's
// `Transition_Pose` is applied as alpha + paint-only transform.
//
// Key contract: `transition_layer` does NOT inject a synthetic key scope.
// Callers MUST wrap each view in its own `ui.key_scope` / `ui.key_scope_i`
// so outgoing and incoming views never collide and retain `last_rect`, scroll,
// and animation continuity across push, pop, and predictive-back cancel.
@(deferred_in = transition_layer_end)
transition_layer :: proc(
	ctx:    ^Context,
	side:   Transition_Side,
	spec:   Transition_Spec,
	active: bool = true,
	loc := #caller_location,
) -> bool {
	if !active {
		return side == .Incoming
	}
	pose := side == .Outgoing ? spec.outgoing : spec.incoming
	push_inert(ctx, true)
	if side == .Outgoing {
		push_sem_hidden(ctx, true)
	}
	push_alpha(ctx, pose.alpha)
	overlay(ctx, {
		width             = fill(),
		height            = fill(),
		isolate_z         = true,
		paint_offset      = pose.offset,
		paint_offset_frac = pose.offset_frac,
		paint_scale       = pose.scale,
		squish_at         = pose.origin,
	}, loc)
	return true
}

transition_layer_end :: proc(
	ctx:    ^Context,
	side:   Transition_Side,
	_:      Transition_Spec,
	active: bool = true,
	_: = #caller_location,
) {
	if !active { return }
	end(ctx)
	pop_alpha(ctx)
	if side == .Outgoing {
		pop_sem_hidden(ctx)
	}
	pop_inert(ctx)
}
