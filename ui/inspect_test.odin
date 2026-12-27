package ui

import "core:fmt"
import "core:mem"
import "core:testing"

@(test)
test_inspect_node_layout_and_zero_alloc_gate :: proc(tst: ^testing.T) {
	testing.expect_value(tst, size_of(Node), 32)
	testing.expect_value(tst, align_of(Node), 8)

	ctx := new_test_context()
	defer destroy_context(&ctx)
	ctx.inspect_enabled = false
	ctx.profile_enabled = false

	run_frame :: proc(ctx: ^Context) {
		begin_frame(ctx, {400, 300}, 1, 16)
		row(ctx, {key = 0x1001, width = sizing_fixed(400), height = sizing_fixed(300)})
		debug_name_static(ctx, "root")
		profile_scope(ctx, "user_work")
		box(ctx, {key = 0x1002, width = sizing_fixed(100), height = sizing_fixed(40)})
		debug_name_last_copy(ctx, "leaf_box")
		end(ctx)
		_ = end_frame(ctx)
	}

	for _ in 0 ..< 4 { run_frame(&ctx) }

	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	old := context.allocator
	context.allocator = mem.tracking_allocator(&track)
	run_frame(&ctx)
	context.allocator = old

	testing.expectf(tst, track.total_allocation_count == 0, "expected 0 steady allocs when disabled, got %d", track.total_allocation_count)
	testing.expect_value(tst, len(cur_tree(&ctx).debug_nodes), 0)
	testing.expect_value(tst, len(cur_tree(&ctx).profile_spans), 0)
}

@(test)
test_debug_naming_safety_and_ordering :: proc(tst: ^testing.T) {
	// Nil context and empty open stack must be safe no-ops.
	debug_name_static(nil, "nope")
	debug_name_copy(nil, "nope")
	debug_name_last_static(nil, "nope")
	debug_name_last_copy(nil, "nope")

	ctx := new_test_context()
	defer destroy_context(&ctx)
	ctx.inspect_enabled = true

	begin_frame(&ctx, {400, 300}, 1, 0)
	// No open container and no nodes yet -> no-op.
	debug_name_static(&ctx, "ignored")
	debug_name_last_static(&ctx, "ignored")

	root := column(&ctx, {key = 0x2001, width = sizing_fixed(400), height = sizing_fixed(300)})
	debug_name_static(&ctx, "initial_root")
	// Duplicate call on same node overwrites in place.
	debug_name_static(&ctx, "root_col")

	// Leaf named via debug_name_last_copy with dynamic/stack bytes.
	leaf := box(&ctx, {key = 0x2002, width = sizing_fixed(80), height = sizing_fixed(20)})
	{
		buf: [32]u8
		dyn := fmt.bprintf(buf[:], "leaf_%d", 42)
		debug_name_last_copy(&ctx, dyn)
		// Clobber stack buffer to verify copy survived.
		for i in 0 ..< len(buf) { buf[i] = 'X' }
	}

	// Force tree.text_bytes to reallocate after debug_name_copy.
	for i in 0 ..< 64 {
		_ = label(&ctx, "padding label text to trigger text_bytes reallocation growth", {
			width = sizing_fixed(100), height = sizing_fixed(16),
		})
	}

	// Out-of-order parent rename after children were named: must stay sorted and unique.
	debug_name_static(&ctx, "renamed_root", root)
	// Out-of-range explicit node -> safe no-op.
	debug_name_static(&ctx, "bad_node", 99999)

	end(&ctx)
	_ = end_frame(&ctx)

	tr := cur_tree(&ctx)
	when CHIIB_INSPECT {
		testing.expect_value(tst, len(tr.debug_nodes), len(tr.nodes))
		for i in 1 ..< len(tr.debug_nodes) {
			testing.expect(tst, tr.debug_nodes[i-1].node < tr.debug_nodes[i].node, "debug_nodes sorted")
		}

		rinfo, rok := debug_node_find(tr, root)
		testing.expect(tst, rok, "root debug info found")
		testing.expect_value(tst, debug_node_name(tr, rinfo), "renamed_root")
		testing.expect(tst, rinfo.loc.line > 0, "root caller location captured")

		linfo, lok := debug_node_find(tr, leaf)
		testing.expect(tst, lok, "leaf debug info found")
		testing.expect_value(tst, debug_node_name(tr, linfo), "leaf_42")
		testing.expect(tst, linfo.loc.line > 0, "leaf caller location captured")

		// Unnamed boxes also capture their caller file:line when inspect_enabled.
		uinfo, uok := debug_node_find(tr, leaf + 1)
		testing.expect(tst, uok, "unnamed label debug info found")
		testing.expect_value(tst, debug_node_name(tr, uinfo), "")
		testing.expect(tst, uinfo.loc.line > 0, "unnamed label caller location captured")
	} else {
		testing.expect_value(tst, len(tr.debug_nodes), 0)
	}
}

@(test)
test_inspect_hit_pick_rules :: proc(tst: ^testing.T) {
	ctx := new_test_context()
	defer destroy_context(&ctx)

	begin_frame(&ctx, {400, 300}, 1, 0)
	_ = column(&ctx, {key = 0x3001, width = sizing_fixed(400), height = sizing_fixed(300)})

	// Clip container at (0,0,100,100) with child extending outside.
	clip_box := column(&ctx, {key = 0x3002, width = sizing_fixed(100), height = sizing_fixed(100), clip = .Local})
	// Hit_Mode.Ignore wrapper with anonymous child inside.
	ignore_wrap := row(&ctx, {width = sizing_fixed(180), height = sizing_fixed(50), hit = .Ignore})
	anon_leaf := box(&ctx, {width = sizing_fixed(180), height = sizing_fixed(50)})
	end(&ctx)
	end(&ctx)

	// Disabled + Inert_Pointer box at (0,100,100,50).
	push_disabled(&ctx, true)
	push_inert(&ctx, true)
	inert_box := box(&ctx, {key = 0x3003, width = sizing_fixed(100), height = sizing_fixed(50)})
	pop_inert(&ctx)
	pop_disabled(&ctx)

	// Hidden box overlapping (0,100) via z=200 must be skipped.
	hidden_box := box(&ctx, {
		key = 0x3004,
		width = sizing_fixed(100), height = sizing_fixed(50),
		z = 200,
		float = Float_Spec{viewport = true, at = .TopLeft, dx = 0, dy = 100},
	})
	cur_tree(&ctx).nodes[hidden_box].flags |= 1 << u32(Node_Flag.Hidden)

	// Floating box with higher z=50 at (20,20,40,40).
	float_box := box(&ctx, {
		key = 0x3005,
		width = sizing_fixed(40), height = sizing_fixed(40),
		z = 50,
		clickable = true,
		float = Float_Spec{viewport = true, at = .TopLeft, dx = 20, dy = 20},
	})

	end(&ctx)
	_ = end_frame(&ctx)

	tr := cur_tree(&ctx)
	_ = clip_box
	_ = ignore_wrap

	// Inside clip_box and outside float_box: picks anon_leaf inside Hit_Mode.Ignore subtree.
	testing.expect_value(tst, inspect_hit_pick(tr, {80, 25}, true), anon_leaf)
	// With include_layout_boxes=false, .Ignore subtree is skipped -> hits clip_box.
	testing.expect_value(tst, inspect_hit_pick(tr, {80, 25}, false), clip_box)
	// Outside clip_box's 100px width: anon_leaf is clipped -> hits root (node 0).
	testing.expect_value(tst, inspect_hit_pick(tr, {140, 25}, true), i32(0))
	// Over float_box (z=50): wins tie-break over anon_leaf.
	testing.expect_value(tst, inspect_hit_pick(tr, {30, 30}, true), float_box)
	// Over inert/disabled box (hidden_box z=200 is skipped): picks inert_box.
	testing.expect_value(tst, inspect_hit_pick(tr, {50, 120}, true), inert_box)
	// overlay_pointer_hit hits clickable float_box and misses non-clickable root.
	testing.expect(tst, overlay_pointer_hit(&ctx, {30, 30}), "overlay_pointer_hit detects clickable float")
	testing.expect(tst, !overlay_pointer_hit(&ctx, {350, 250}), "overlay_pointer_hit ignores bare root")
}

@(test)
test_profile_spans_nesting_and_overflow :: proc(tst: ^testing.T) {
	ctx := new_test_context()
	defer destroy_context(&ctx)
	ctx.profile_enabled = true

	begin_frame(&ctx, {320, 200}, 1, 0)
	{
		profile_scope(&ctx, "outer")
		buf: [32]u8
		dyn := fmt.bprintf(buf[:], "inner_%d", 7)
		tok := profile_span_begin(&ctx, dyn)
		for i in 0 ..< len(buf) { buf[i] = 'Z' }
		profile_span_end(&ctx, tok)
	}
	row(&ctx, {width = sizing_fixed(320), height = sizing_fixed(200)})
	box(&ctx, {width = sizing_fixed(60), height = sizing_fixed(40)})
	end(&ctx)
	_ = end_frame(&ctx)

	tr := cur_tree(&ctx)
	when CHIIB_INSPECT {
		// Expect outer, inner_7, plus automatic measure, solve, emit spans.
		testing.expect(tst, len(tr.profile_spans) >= 5, "user + auto pass spans recorded")
		if len(tr.profile_spans) >= 5 {
			testing.expect_value(tst, profile_span_name(tr, &tr.profile_spans[0]), "outer")
			testing.expect_value(tst, tr.profile_spans[0].parent, i32(-1))
			testing.expect_value(tst, tr.profile_spans[0].depth, u16(0))
			testing.expect_value(tst, tr.profile_spans[0].pass, Profile_Pass.User)

			testing.expect_value(tst, profile_span_name(tr, &tr.profile_spans[1]), "inner_7")
			testing.expect_value(tst, tr.profile_spans[1].parent, i32(0))
			testing.expect_value(tst, tr.profile_spans[1].depth, u16(1))

			has_measure, has_solve, has_emit := false, false, false
			for &sp in tr.profile_spans {
				if sp.pass == .Measure { has_measure = true }
				if sp.pass == .Solve { has_solve = true }
				if sp.pass == .Emit { has_emit = true }
			}
			testing.expect(tst, has_measure && has_solve && has_emit, "auto Measure/Solve/Emit spans emitted")
		}
		testing.expect_value(tst, tr.profile_overflow, u32(0))

		// Depth overflow test: open PROFILE_MAX_DEPTH + 4 nested spans.
		begin_frame(&ctx, {100, 100}, 1, 16)
		toks: [PROFILE_MAX_DEPTH + 4]Profile_Span_Token
		for i in 0 ..< len(toks) {
			toks[i] = profile_span_begin(&ctx, "d")
		}
		for i := len(toks) - 1; i >= 0; i -= 1 {
			profile_span_end(&ctx, toks[i])
		}
		_ = end_frame(&ctx)
		tr2 := cur_tree(&ctx)
		testing.expect_value(tst, tr2.profile_overflow, u32(4))
		testing.expect_value(tst, len(ctx.profile_stack), 0)
	} else {
		testing.expect_value(tst, len(tr.profile_spans), 0)
	}
}
