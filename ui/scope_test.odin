package ui

import "core:testing"

scope_test_layout :: proc(
	ctx: ^Context,
	node: i32,
	kids: []i32,
	space: Space,
	pass: Layout_Pass,
	user: rawptr,
	measure: proc(ctx: ^Context, kid: i32, space: Space) -> Vec2,
	place: proc(ctx: ^Context, kid: i32, pos: Vec2),
) -> Layout_Result {
	return Layout_Result{size = {Px(30), Px(20)}}
}

scope_test_container_early :: proc(ctx: ^Context) {
	if wrap_row_scope(ctx, {width = sizing_fixed(100), height = sizing_fixed(20)}) {
		box(ctx, {width = sizing_fixed(10), height = sizing_fixed(10)})
		return
	}
	if wrap_column_scope(ctx, {width = sizing_fixed(100), height = sizing_fixed(20)}) {
		return
	}
	if custom_layout_scope(ctx, {width = sizing_fixed(100), height = sizing_fixed(20)}, scope_test_layout) {
		return
	}
}

@(test)
test_container_scope_helpers_close_on_early_return :: proc(t: ^testing.T) {
	ctx := new_test_context()
	defer destroy_context(&ctx)
	begin_frame(&ctx, {200, 200}, 1, 0)
	scope_test_container_early(&ctx)
	testing.expect(t, len(ctx.open) == 0, "container scope helpers close on early return")
	testing.expect(t, end_frame(&ctx) == .None, "container scope frame balanced")
}

@(test)
test_stack_scope_helpers_restore_on_block_exit :: proc(t: ^testing.T) {
	ctx := new_test_context()
	defer destroy_context(&ctx)
	begin_frame(&ctx, {200, 200}, 1, 0)
	if row_scope(&ctx, {width = sizing_fixed(200), height = sizing_fixed(200)}) {
		if alpha_scope(&ctx, 0.5) {
			testing.expect(t, scope_alpha(&ctx) == 0.5, "alpha scope active inside block")
		}
		testing.expect(t, scope_alpha(&ctx) == 1.0, "alpha scope restored at block exit")
		if disabled_scope(&ctx, true) {
			testing.expect(t, scope_disabled(&ctx), "disabled scope active inside block")
		}
		testing.expect(t, !scope_disabled(&ctx), "disabled scope restored at block exit")
		if inert_scope(&ctx, true, {.Pointer}) {
			testing.expect(t, inert_has(&ctx, .Pointer), "inert scope active inside block")
		}
		testing.expect(t, !inert_has(&ctx, .Pointer), "inert scope restored at block exit")
		if selection_group_scope(&ctx, 77) {
			label(&ctx, "selected group", {key = key(&ctx, "selected")})
			te, ok := typo_te(&ctx, key(&ctx, "selected"))
			testing.expect(t, ok && te.sel_group == 77, "selection group scope applies inside block")
		}
		testing.expect(t, ctx.select_group == 0, "selection group restored at block exit")
	}
	testing.expect(t, len(ctx.open) == 0, "row scope closed")
	testing.expect(t, end_frame(&ctx) == .None, "stack scope frame balanced")
}

scope_test_selection_early :: proc(ctx: ^Context) {
	if selection_area_scope(ctx, {key = u64(0xA11CE001), width = sizing_fixed(100), height = sizing_fixed(40)}) {
		label(ctx, "selectable", {key = u64(0xA11CE002)})
		return
	}
}

@(test)
test_selection_area_scope_closes_and_records_span :: proc(t: ^testing.T) {
	ctx := new_test_context()
	defer destroy_context(&ctx)
	begin_frame(&ctx, {200, 200}, 1, 0)
	scope_test_selection_early(&ctx)
	testing.expect(t, len(ctx.open) == 0, "selection area scope closes on early return")
	testing.expect(t, len(ctx.area_spans_rec) == 1, "selection area scope records its span")
	testing.expect(t, end_frame(&ctx) == .None, "selection area scope frame balanced")
}

scope_test_scroll_early :: proc(ctx: ^Context, st: ^Scroll_State) {
	opts := Scroll_Opts{key = u64(0x5C001001), width = sizing_fixed(100), height = sizing_fixed(80)}
	if scroll_scope(ctx, opts, st) {
		label(ctx, "scroll body")
		return
	}
}

@(test)
test_scroll_scope_closes_panel_and_wrapper :: proc(t: ^testing.T) {
	ctx := new_test_context()
	defer destroy_context(&ctx)
	begin_frame(&ctx, {200, 200}, 1, 0)
	st: Scroll_State
	scope_test_scroll_early(&ctx, &st)
	testing.expect(t, len(ctx.open) == 0, "scroll scope closes panel and wrapper")
	testing.expect(t, len(ctx.scroll_panels) == 1, "scroll scope registers panel")
	testing.expect(t, end_frame(&ctx) == .None, "scroll scope frame balanced")
}

@(test)
test_context_extensions_grow_and_reset :: proc(t: ^testing.T) {
	ctx := new_test_context()
	defer destroy_context(&ctx)

	vals: [20]int
	for i in 0..<len(vals) { vals[i] = i + 100 }

	begin_frame(&ctx, {200, 200}, 1, 0)
	for i in 0..<len(vals) {
		id := key_from_i(0, "custom_ext", u64(i))
		context_ext_set(&ctx, id, &vals[i])
	}
	for i in 0..<len(vals) {
		id := key_from_i(0, "custom_ext", u64(i))
		got := cast(^int)context_ext_get(&ctx, id)
		testing.expect(t, got == &vals[i], "extension slot round-trips past 8 slots")
	}
	// Overwrite existing id in place without growing len.
	id0 := key_from_i(0, "custom_ext", 0)
	context_ext_set(&ctx, id0, &vals[19])
	testing.expect(t, len(ctx.extensions) == len(vals), "updating existing extension does not grow slice")
	testing.expect(t, cast(^int)context_ext_get(&ctx, id0) == &vals[19], "updated extension returns new ptr")
	testing.expect(t, end_frame(&ctx) == .None, "frame with >8 extensions ends cleanly")

	// Next frame clears active entries while retaining backing capacity.
	cap_before := cap(ctx.extensions)
	begin_frame(&ctx, {200, 200}, 1, 16)
	testing.expect(t, len(ctx.extensions) == 0, "begin_frame clears extensions")
	testing.expect(t, cap(ctx.extensions) == cap_before, "begin_frame retains extensions capacity")
	testing.expect(t, context_ext_get(&ctx, id0) == nil, "cleared extension returns nil")
	testing.expect(t, end_frame(&ctx) == .None, "second frame ends cleanly")
}

@(test)
test_relative_pointer_coalesce_and_lock_reset :: proc(t: ^testing.T) {
	ctx := new_test_context()
	defer destroy_context(&ctx)

	push_event(&ctx, Event{kind = .Relative_Move, delta = {4, -2}, mods = Mods_Alt})
	push_event(&ctx, Event{kind = .Relative_Move, delta = {6, 5}, mods = Mods_Alt})
	testing.expect(t, len(ctx.events) == 1, "consecutive Relative_Move events coalesce")

	begin_frame(&ctx, {200, 200}, 1, 0)
	rel := pointer_relative_delta(&ctx)
	testing.expect(t, rel.x == 10 && rel.y == 3, "coalesced relative delta sums both events")
	testing.expect(t, pointer_mods(&ctx) == Mods_Alt, "pointer_mods tracks relative event mods")
	pointer_lock_request(&ctx)
	testing.expect(t, ctx.pointer_lock_requested, "pointer_lock_request sets flag")
	testing.expect(t, end_frame(&ctx) == .None, "frame ends cleanly")

	begin_frame(&ctx, {200, 200}, 1, 16)
	testing.expect(t, !ctx.pointer_lock_requested, "begin_frame resets pointer_lock_requested")
	rel2 := pointer_relative_delta(&ctx)
	testing.expect(t, rel2.x == 0 && rel2.y == 0, "begin_frame resets relative delta")
	testing.expect(t, end_frame(&ctx) == .None, "second frame ends cleanly")
}
