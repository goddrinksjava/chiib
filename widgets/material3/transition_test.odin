package material3

import "core:testing"
import ui "chiib:ui"

@(test)
test_m3_transition_presets_endpoints_and_order :: proc(t: ^testing.T) {
	// Shared Axis X forward
	s0 := transition_shared_axis_x(0, forward = true)
	s1 := transition_shared_axis_x(1, forward = true)
	testing.expect_value(t, s0.order, ui.Transition_Order.Incoming_Above)
	testing.expect_value(t, s0.outgoing.alpha, f32(1))
	testing.expect_value(t, s0.incoming.alpha, f32(0))
	testing.expect_value(t, s1.outgoing.alpha, f32(0))
	testing.expect_value(t, s1.incoming.alpha, f32(1))
	testing.expect_value(t, s1.incoming.offset.x, ui.Px(0))

	// Shared Axis X backward
	sb := transition_shared_axis_x(0.5, forward = false)
	testing.expect_value(t, sb.order, ui.Transition_Order.Outgoing_Above)

	// Fade Through
	ft0 := transition_fade_through(0)
	ft1 := transition_fade_through(1)
	testing.expect_value(t, ft0.outgoing.alpha, f32(1))
	testing.expect_value(t, ft0.incoming.alpha, f32(0))
	testing.expect(t, abs(ft0.incoming.scale - 0.92) < 0.001)
	testing.expect_value(t, ft1.outgoing.alpha, f32(0))
	testing.expect_value(t, ft1.incoming.alpha, f32(1))
	testing.expect(t, abs(ft1.incoming.scale - 1.0) < 0.001)

	// Slide Push / Pop
	sp0 := transition_slide_push(0)
	sp1 := transition_slide_push(1)
	testing.expect_value(t, sp0.order, ui.Transition_Order.Incoming_Above)
	testing.expect_value(t, sp0.incoming.offset_frac.x, ui.Px(1))
	testing.expect_value(t, sp1.incoming.offset_frac.x, ui.Px(0))

	pop0 := transition_slide_pop(0)
	pop1 := transition_slide_pop(1)
	testing.expect_value(t, pop0.order, ui.Transition_Order.Outgoing_Above)
	testing.expect_value(t, pop0.outgoing.offset_frac.x, ui.Px(0))
	testing.expect_value(t, pop1.outgoing.offset_frac.x, ui.Px(1))

	// Predictive Back
	pb0 := transition_predictive_back(0)
	pb1 := transition_predictive_back(1)
	testing.expect_value(t, pb0.order, ui.Transition_Order.Outgoing_Above)
	testing.expect_value(t, pb0.outgoing.scale, f32(1))
	testing.expect(t, abs(pb1.outgoing.scale - 0.9) < 0.001)
	testing.expect_value(t, pb1.outgoing.alpha, f32(0))
	testing.expect_value(t, pb1.incoming.alpha, f32(1))
}
