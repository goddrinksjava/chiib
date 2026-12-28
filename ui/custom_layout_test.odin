package ui

import "core:testing"

CL_User :: struct {
	phase_mask:     u32,
	width_calls:    i32,
	height_calls:   i32,
	place_calls:    i32,
	repeat_ok:      bool,
	forced_kid:     i32,
	force_x:        Px,
	force_y:        Px,
	attempt_bad:    bool,
	bad_grandchild: i32,
	bad_sibling:    i32,
	bad_child:      i32,
	mutate_attempt: bool,
	place_early:    bool,
	skip_place:     bool,
	content_override: Vec2,
}

// cl_reverse_layout measures kids in reverse order (twice per pass to
// exercise memoization), lays them out left-to-right, and optionally
// forces a kid's size, attempts invalid measure/place calls, etc.
cl_reverse_layout :: proc(ctx: ^Context, node: i32, kids: []i32, space: Space,
	pass: Layout_Pass, user: rawptr,
	measure: proc(ctx: ^Context, kid: i32, space: Space) -> Vec2,
	place: proc(ctx: ^Context, kid: i32, pos: Vec2)) -> Layout_Result {
	u := cast(^CL_User)user
	switch pass {
	case .Width:
		u.width_calls += 1
		if u.mutate_attempt {
			set_focus(ctx, 0xBADF00D)
			box(ctx, Options{width = sizing_fixed(10), height = sizing_fixed(10)})
		}
		if u.place_early && len(kids) > 0 {
			place(ctx, kids[0], {10, 10})
		}
		if u.attempt_bad {
			a := measure(ctx, u.bad_grandchild, Space{avail = space.avail})
			b := measure(ctx, u.bad_sibling, Space{avail = space.avail})
			u.repeat_ok = a == Vec2{} && b == Vec2{}
			return {size = {1, 1}, content = {1, 1}}
		}
		tw: f32 = 0
		mh: f32 = 0
		for i := len(kids) - 1; i >= 0; i -= 1 {
			k := kids[i]
			sz := measure(ctx, k, Space{avail = space.avail})
			sz2 := measure(ctx, k, Space{avail = space.avail})
			if sz != sz2 { u.repeat_ok = false }
			if k == u.forced_kid {
				sz = measure(ctx, k, Space{avail = space.avail, has_forced_x = true, has_forced_y = true, forced = {u.force_x, u.force_y}})
				sz2 = measure(ctx, k, Space{avail = space.avail, has_forced_x = true, has_forced_y = true, forced = {u.force_x, u.force_y}})
				if sz != sz2 { u.repeat_ok = false }
			}
			tw += f32(sz.x)
			if f32(sz.y) > mh { mh = f32(sz.y) }
		}
		return {size = {Px(tw), Px(mh)}, content = {Px(tw), Px(mh)}}
	case .Height:
		u.height_calls += 1
		if u.attempt_bad {
			return {size = {1, 1}, content = {1, 1}}
		}
		tw: f32 = 0
		mh: f32 = 0
		for i := len(kids) - 1; i >= 0; i -= 1 {
			k := kids[i]
			sz := measure(ctx, k, Space{avail = space.avail})
			tw += f32(sz.x)
			if f32(sz.y) > mh { mh = f32(sz.y) }
		}
		// unaffected by forced measure during Height: force was recorded
		// during Width; measure here is memoized against the Height space
		return {size = {Px(tw), Px(mh)}, content = {Px(tw), Px(mh)}}
	case .Place:
		u.place_calls += 1
		x: Px = 0
		for i in 0 ..< len(kids) {
			if u.skip_place && i == len(kids)-1 { continue }
			k := kids[i]
			sz := measure(ctx, k, Space{avail = space.avail})
			place(ctx, k, {x, 0})
			x += sz.x
		}
		co := u.content_override
		if co.x == 0 && co.y == 0 { co = {x, space.avail.y} }
		return {size = space.avail, content = co}
	}
	return {}
}

@(test)
test_custom_layout_basic_reverse_memo :: proc(t: ^testing.T) {
	ctx := new_test_context()
	defer destroy_context(&ctx)
	u := CL_User{repeat_ok = true}
	K_ROOT :: u64(0xC10001)
	K_A :: u64(0xC10002)
	K_B :: u64(0xC10003)
	declare :: proc(ctx: ^Context, u: ^CL_User, kr, ka, kb: u64) {
		begin_frame(ctx, {400, 300}, 1, 0)
		overlay(ctx, Options{key = kr, width = sizing_fixed(400), height = sizing_fixed(300)})
		custom_layout(ctx, Options{key = 0xC1AA00, width = sizing_fit(), height = sizing_fit()}, cl_reverse_layout, u)
		box(ctx, Options{key = ka, width = sizing_fixed(50), height = sizing_fixed(20)})
		box(ctx, Options{key = kb, width = sizing_fixed(30), height = sizing_fixed(10)})
		end(ctx)
		end(ctx)
	}
	declare(&ctx, &u, K_ROOT, K_A, K_B)
	testing.expect(t, end_frame(&ctx) == .None)
	testing.expect(t, u.width_calls == 1 && u.height_calls == 1 && u.place_calls == 1)
	testing.expect(t, u.repeat_ok, "repeated measure(kid, same space) identical")
	tt := cur_tree(&ctx)
	custom_idx := find_node_index(&ctx, 0xC1AA00)
	ai := find_node_index(&ctx, K_A)
	bi := find_node_index(&ctx, K_B)
	testing.expect(t, custom_idx >= 0 && ai >= 0 && bi >= 0)
	testing.expect(t, tt.rects[custom_idx].w == 80 && tt.rects[custom_idx].h == 20, "Fit container sized from Layout_Result.size")
	testing.expect(t, tt.rects[ai].x == 0 && tt.rects[ai].y == 0 && tt.rects[ai].w == 50 && tt.rects[ai].h == 20)
	testing.expect(t, tt.rects[bi].x == 50 && tt.rects[bi].y == 0 && tt.rects[bi].w == 30 && tt.rects[bi].h == 10)
	// content from Place
	testing.expect(t, tt.content[custom_idx].x >= 80 && tt.content[custom_idx].y > 0)
}

@(test)
test_custom_layout_forced_overrides :: proc(t: ^testing.T) {
	ctx := new_test_context()
	defer destroy_context(&ctx)
	u := CL_User{repeat_ok = true}
	K_A :: u64(0xC20001)
	K_B :: u64(0xC20002)
	begin_frame(&ctx, {400, 300}, 1, 0)
	overlay(&ctx, Options{width = sizing_fixed(400), height = sizing_fixed(300)})
	custom_layout(&ctx, Options{width = sizing_fit(), height = sizing_fit()}, cl_reverse_layout, &u)
	box(&ctx, Options{key = K_A, width = sizing_fixed(50), height = sizing_fixed(20)})
	label(&ctx, "hi", Options{key = K_B, width = sizing_fit(), height = sizing_fit()})
	end(&ctx)
	end(&ctx)
	// know indices before end_frame, configure forced kid
	u.forced_kid = find_node_index(&ctx, K_A)
	u.force_x = 120
	u.force_y = 40
	testing.expect(t, u.forced_kid >= 0)
	testing.expect(t, end_frame(&ctx) == .None)
	tt := cur_tree(&ctx)
	ai := find_node_index(&ctx, K_A)
	bi := find_node_index(&ctx, K_B)
	testing.expect(t, tt.sizes[ai].x == 120 && tt.sizes[ai].y == 40, "forced wins over Fixed")
	testing.expect(t, tt.rects[bi].x == 120, "placement used forced size")
	testing.expect(t, tt.sizes[bi].x == 16 || tt.sizes[bi].x > 0, "unforced kid keeps measured size")
}

@(test)
test_custom_layout_fixed_container_content :: proc(t: ^testing.T) {
	ctx := new_test_context()
	defer destroy_context(&ctx)
	u := CL_User{repeat_ok = true, content_override = {350, 250}}
	K_A :: u64(0xC30001)
	begin_frame(&ctx, {400, 300}, 1, 0)
	overlay(&ctx, Options{width = sizing_fixed(400), height = sizing_fixed(300)})
	custom_layout(&ctx, Options{key = 0xC3AA00, width = sizing_fixed(200), height = sizing_fixed(100)}, cl_reverse_layout, &u)
	box(&ctx, Options{key = K_A, width = sizing_fixed(50), height = sizing_fixed(20)})
	end(&ctx)
	end(&ctx)
	testing.expect(t, end_frame(&ctx) == .None)
	tt := cur_tree(&ctx)
	ci := find_node_index(&ctx, 0xC3AA00)
	testing.expect(t, tt.rects[ci].w == 200 && tt.rects[ci].h == 100, "Fixed container ignores proc size")
	testing.expect(t, tt.content[ci].x == 350 && tt.content[ci].y == 250, "content honors Place result")
}

@(test)
test_custom_layout_direct_kids_only :: proc(t: ^testing.T) {
	ctx := new_test_context()
	defer destroy_context(&ctx)
	u := CL_User{repeat_ok = true, attempt_bad = true}
	K_GRAND :: u64(0xC40001)
	K_SIBLING :: u64(0xC40002)
	K_CHILD :: u64(0xC40003)
	begin_frame(&ctx, {400, 300}, 1, 0)
	overlay(&ctx, Options{width = sizing_fixed(400), height = sizing_fixed(300)})
	custom_layout(&ctx, Options{key = 0xC4AA00, width = sizing_fit(), height = sizing_fit()}, cl_reverse_layout, &u)
	box(&ctx, Options{key = K_CHILD, width = sizing_fixed(50), height = sizing_fixed(20)})
	column(&ctx, Options{width = sizing_fixed(50), height = sizing_fixed(20)})
	box(&ctx, Options{key = K_GRAND, width = sizing_fixed(10), height = sizing_fixed(10)})
	end(&ctx)
	end(&ctx)
	box(&ctx, Options{key = K_SIBLING, width = sizing_fixed(10), height = sizing_fixed(10)})
	end(&ctx)
	u.bad_grandchild = find_node_index(&ctx, K_GRAND)
	u.bad_sibling = find_node_index(&ctx, K_SIBLING)
	testing.expect(t, end_frame(&ctx) == .Layout_Contract, "non-member measure reports Layout_Contract")
	testing.expect(t, u.repeat_ok, "rejected measure returns zero")
}

@(test)
test_custom_layout_measure_phase_mutation_guard :: proc(t: ^testing.T) {
	ctx := new_test_context()
	defer destroy_context(&ctx)
	u := CL_User{repeat_ok = true, mutate_attempt = true}
	begin_frame(&ctx, {400, 300}, 1, 0)
	overlay(&ctx, Options{width = sizing_fixed(400), height = sizing_fixed(300)})
	custom_layout(&ctx, Options{width = sizing_fit(), height = sizing_fit()}, cl_reverse_layout, &u)
	box(&ctx, Options{width = sizing_fixed(50), height = sizing_fixed(20)})
	end(&ctx)
	end(&ctx)
	nodes_before := node_count(&ctx)
	testing.expect(t, end_frame(&ctx) == .Layout_Contract, "measure-phase mutation reported")
	testing.expect(t, node_count(&ctx) == nodes_before, "box() during measure was a no-op")
	testing.expect(t, ctx.focus_id == 0, "set_focus during measure was a no-op")
}

@(test)
test_custom_layout_place_during_width_rejected :: proc(t: ^testing.T) {
	ctx := new_test_context()
	defer destroy_context(&ctx)
	u := CL_User{repeat_ok = true, place_early = true}
	begin_frame(&ctx, {400, 300}, 1, 0)
	overlay(&ctx, Options{width = sizing_fixed(400), height = sizing_fixed(300)})
	custom_layout(&ctx, Options{width = sizing_fit(), height = sizing_fit()}, cl_reverse_layout, &u)
	box(&ctx, Options{key = 0xC50001, width = sizing_fixed(50), height = sizing_fixed(20)})
	end(&ctx)
	end(&ctx)
	testing.expect(t, end_frame(&ctx) == .Layout_Contract, "place outside Place reported")
	tt := cur_tree(&ctx)
	ki := find_node_index(&ctx, 0xC50001)
	testing.expect(t, tt.rects[ki].x == 0 && tt.rects[ki].y == 0, "early place was a no-op")
}

@(test)
test_custom_layout_unplaced_kid_fallback :: proc(t: ^testing.T) {
	ctx := new_test_context()
	defer destroy_context(&ctx)
	u := CL_User{repeat_ok = true, skip_place = true}
	K_A :: u64(0xC60001)
	K_B :: u64(0xC60002)
	begin_frame(&ctx, {400, 300}, 1, 0)
	overlay(&ctx, Options{width = sizing_fixed(400), height = sizing_fixed(300)})
	custom_layout(&ctx, Options{width = sizing_fit(), height = sizing_fit()}, cl_reverse_layout, &u)
	box(&ctx, Options{key = K_A, width = sizing_fixed(50), height = sizing_fixed(20)})
	box(&ctx, Options{key = K_B, width = sizing_fixed(30), height = sizing_fixed(10)})
	end(&ctx)
	end(&ctx)
	testing.expect(t, end_frame(&ctx) == .Layout_Contract, "unplaced kid reported")
	tt := cur_tree(&ctx)
	bi := find_node_index(&ctx, K_B)
	testing.expect(t, tt.rects[bi].x == 0 && tt.rects[bi].y == 0, "unplaced kid placed at origin")
}

cl_noop_draw :: proc(dl: ^Draw_List, rect: Rect, user: rawptr) {}

cl_extra_mutation_layout :: proc(ctx: ^Context, node: i32, kids: []i32, space: Space,
	pass: Layout_Pass, user: rawptr,
	measure: proc(ctx: ^Context, kid: i32, space: Space) -> Vec2,
	place: proc(ctx: ^Context, kid: i32, pos: Vec2)) -> Layout_Result {
	if pass == .Width {
		label(ctx, "mutated", Options{})
		pts := []Vec2{{0, 0}, {10, 0}, {0, 10}}
		path(ctx, Options{}, pts, {}, {}, .Nonzero, true)
		texture(ctx, Options{}, 0, 0, 10, 10)
		custom_draw(ctx, Options{}, cl_noop_draw)
	}
	return {size = {10, 10}, content = {10, 10}}
}

@(test)
test_custom_layout_phase_blocks_extra_declarations :: proc(t: ^testing.T) {
	ctx := new_test_context()
	defer destroy_context(&ctx)
	begin_frame(&ctx, {400, 300}, 1, 0)
	overlay(&ctx, Options{width = sizing_fixed(400), height = sizing_fixed(300)})
	custom_layout(&ctx, Options{width = sizing_fit(), height = sizing_fit()}, cl_extra_mutation_layout)
	end(&ctx)
	end(&ctx)
	nodes_before := node_count(&ctx)
	testing.expect(t, end_frame(&ctx) == .Layout_Contract, "extra declaration during measure reported")
	testing.expect(t, node_count(&ctx) == nodes_before, "label/path/texture/custom_draw were no-ops")
}

@(test)
test_custom_layout_place_runs_without_kids :: proc(t: ^testing.T) {
	ctx := new_test_context()
	defer destroy_context(&ctx)
	u := CL_User{repeat_ok = true, content_override = {123, 45}}
	begin_frame(&ctx, {400, 300}, 1, 0)
	overlay(&ctx, Options{width = sizing_fixed(400), height = sizing_fixed(300)})
	custom_layout(&ctx, Options{key = 0xC80001, width = sizing_fit(), height = sizing_fit()}, cl_reverse_layout, &u)
	end(&ctx)
	end(&ctx)
	testing.expect(t, end_frame(&ctx) == .None)
	testing.expect(t, u.place_calls == 1, "Place runs for a kidless custom container")
	tt := cur_tree(&ctx)
	ci := find_node_index(&ctx, 0xC80001)
	testing.expect(t, ci >= 0 && tt.content[ci].x == 123 && tt.content[ci].y == 45, "content from Place honored")
}

cl_force_last_wins :: proc(ctx: ^Context, node: i32, kids: []i32, space: Space,
	pass: Layout_Pass, user: rawptr,
	measure: proc(ctx: ^Context, kid: i32, space: Space) -> Vec2,
	place: proc(ctx: ^Context, kid: i32, pos: Vec2)) -> Layout_Result {
	switch pass {
	case .Width:
		k := kids[0]
		_ = measure(ctx, k, Space{avail = space.avail, has_forced_x = true, has_forced_y = true, forced = {10, 10}})
		_ = measure(ctx, k, Space{avail = space.avail, has_forced_x = true, has_forced_y = true, forced = {30, 30}})
		_ = measure(ctx, k, Space{avail = space.avail, has_forced_x = true, has_forced_y = true, forced = {10, 10}})
	case .Height:
	case .Place:
		place(ctx, kids[0], {0, 0})
	}
	return {size = {40, 40}, content = {40, 40}}
}

@(test)
test_custom_layout_forced_memo_records_last_request :: proc(t: ^testing.T) {
	ctx := new_test_context()
	defer destroy_context(&ctx)
	begin_frame(&ctx, {400, 300}, 1, 0)
	overlay(&ctx, Options{width = sizing_fixed(400), height = sizing_fixed(300)})
	custom_layout(&ctx, Options{width = sizing_fit(), height = sizing_fit()}, cl_force_last_wins)
	box(&ctx, Options{key = 0xC90001, width = sizing_fixed(50), height = sizing_fixed(20)})
	end(&ctx)
	end(&ctx)
	testing.expect(t, end_frame(&ctx) == .None)
	tt := cur_tree(&ctx)
	ki := find_node_index(&ctx, 0xC90001)
	testing.expect(t, ki >= 0 && tt.sizes[ki].x == 10 && tt.sizes[ki].y == 10, "last forced request wins even on memo hit")
}

@(test)
test_absolute_negative_fixed_pos :: proc(t: ^testing.T) {
	ctx := new_test_context()
	defer destroy_context(&ctx)
	begin_frame(&ctx, {300, 200}, 1, 0)
	absolute(&ctx, Options{width = sizing_fixed(300), height = sizing_fixed(200)})
	box(&ctx, Options{key = 0xC70001, width = sizing_fixed(50), height = sizing_fixed(30), fixed_pos = {-40, -10}})
	box(&ctx, Options{key = 0xC70002, width = sizing_fixed(50), height = sizing_fixed(30), fixed_pos = {100, 100}})
	end(&ctx)
	testing.expect(t, end_frame(&ctx) == .None)
	tt := cur_tree(&ctx)
	a := find_node_index(&ctx, 0xC70001)
	b := find_node_index(&ctx, 0xC70002)
	testing.expect(t, tt.rects[a].x == -40 && tt.rects[a].y == -10, "negative placement legal")
	testing.expect(t, tt.rects[b].x == 100 && tt.rects[b].y == 100)
	root := find_root(tt)
	testing.expect(t, tt.content[root].x >= 150 && tt.content[root].y >= 130, "content extent covers placed extent")
}

@(test)
test_custom_layout_per_axis_forced_and_clamp :: proc(tst: ^testing.T) {
	ctx := new_test_context()
	defer destroy_context(&ctx)

	proc_force_x :: proc(ctx: ^Context, node: i32, kids: []i32, space: Space,
		pass: Layout_Pass, user: rawptr,
		measure: proc(ctx: ^Context, kid: i32, space: Space) -> Vec2,
		place: proc(ctx: ^Context, kid: i32, pos: Vec2)) -> Layout_Result {
		switch pass {
		case .Width:
			sz := measure(ctx, kids[0], Space{avail = space.avail, has_forced_x = true, forced = {5, 999}})
			return {size = sz, content = sz}
		case .Height:
			sz := measure(ctx, kids[0], Space{avail = space.avail})
			return {size = sz, content = sz}
		case .Place:
			place(ctx, kids[0], {0, 0})
			return {size = {100, 100}, content = {100, 100}}
		}
		return {}
	}

	KID :: u64(0x5A9201)
	ws := sizing_fixed(40)
	ws.min = 20
	ws.max = 60
	begin_frame(&ctx, {200, 200}, 1, 0)
	custom_layout(&ctx, {width = sizing_fit(), height = sizing_fit()}, proc_force_x)
	box(&ctx, {key = KID, width = ws, height = sizing_fixed(35)})
	end(&ctx)
	_ = end_frame(&ctx)

	ki := find_node_index(&ctx, KID)
	sz := cur_tree(&ctx).sizes[ki]
	testing.expectf(tst, sz.x == 20 && sz.y == 35, "expected clamped forced x=20 and unforced y=35, got (%v, %v)", sz.x, sz.y)
}
