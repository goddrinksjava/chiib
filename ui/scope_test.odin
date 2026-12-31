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
	testing.expect(t, ctx.mods == Mods_Alt, "ctx.mods tracks live modifier mask")
	pointer_lock_request(&ctx)
	testing.expect(t, ctx.pointer_lock_requested, "pointer_lock_request sets flag")
	testing.expect(t, end_frame(&ctx) == .None, "frame ends cleanly")

	begin_frame(&ctx, {200, 200}, 1, 16)
	testing.expect(t, !ctx.pointer_lock_requested, "begin_frame resets pointer_lock_requested")
	rel2 := pointer_relative_delta(&ctx)
	testing.expect(t, rel2.x == 0 && rel2.y == 0, "begin_frame resets relative delta")
	testing.expect(t, end_frame(&ctx) == .None, "second frame ends cleanly")
}

@(test)
test_enter_activation_fires_once_not_twice :: proc(t: ^testing.T) {
	ctx := new_test_context()
	defer destroy_context(&ctx)

	btn_key := key(&ctx, "btn")

	// Frame 1: declare focusable button and focus it.
	begin_frame(&ctx, {200, 100}, 1, 0)
	box(&ctx, Options{key = btn_key, width = fixed(80), height = fixed(30), clickable = true, focusable = true})
	set_focus(&ctx, btn_key)
	testing.expect(t, end_frame(&ctx) == .None)

	// Frame 2: single Enter key press activates button.
	push_event(&ctx, Event{kind = .Key, code = .Enter})
	begin_frame(&ctx, {200, 100}, 1, 16)
	s1 := signal(&ctx, btn_key)
	box(&ctx, Options{key = btn_key, width = fixed(80), height = fixed(30), clickable = true, focusable = true})
	testing.expect(t, s1.activated, "Enter activates focused widget on press frame")
	testing.expect(t, end_frame(&ctx) == .None)

	// Frame 3: no new input; Enter must NOT re-activate on the settle frame.
	begin_frame(&ctx, {200, 100}, 1, 32)
	s2 := signal(&ctx, btn_key)
	box(&ctx, Options{key = btn_key, width = fixed(80), height = fixed(30), clickable = true, focusable = true})
	testing.expect(t, !s2.activated, "Enter must not double-activate on the next frame")
	testing.expect(t, end_frame(&ctx) == .None)
}

@(test)
test_tab_skip_scope_and_option :: proc(t: ^testing.T) {
	ctx := new_test_context()
	defer destroy_context(&ctx)

	k_a := key(&ctx, "a")
	k_skip_opt := key(&ctx, "skip_opt")
	k_skip_scope := key(&ctx, "skip_scope")
	k_reinclude := key(&ctx, "reinclude")
	k_b := key(&ctx, "b")

	declare := proc(ctx: ^Context, ka, kso, kss, kr, kb: u64) {
		box(ctx, Options{key = ka, width = fixed(40), height = fixed(20), focusable = true})
		box(ctx, Options{key = kso, width = fixed(40), height = fixed(20), focusable = true, tab_skip = true})
		if tab_skip_scope(ctx, true) {
			box(ctx, Options{key = kss, width = fixed(40), height = fixed(20), focusable = true})
			if tab_skip_scope(ctx, false) {
				box(ctx, Options{key = kr, width = fixed(40), height = fixed(20), focusable = true})
			}
		}
		box(ctx, Options{key = kb, width = fixed(40), height = fixed(20), focusable = true})
	}

	// Frame 1: establish tree and focus k_a.
	begin_frame(&ctx, {200, 100}, 1, 0)
	declare(&ctx, k_a, k_skip_opt, k_skip_scope, k_reinclude, k_b)
	set_focus(&ctx, k_a)
	testing.expect(t, end_frame(&ctx) == .None)

	// Frame 2: Tab (and focus_next) from k_a skips k_skip_opt and k_skip_scope, landing on k_reinclude.
	begin_frame(&ctx, {200, 100}, 1, 16)
	focus_next(&ctx, 1)
	testing.expect(t, ctx.focus_id == k_reinclude, "Tab skips both Options.tab_skip and tab_skip_scope nodes")
	focus_next(&ctx, 1)
	testing.expect(t, ctx.focus_id == k_b, "Tab advances to k_b")
	focus_next(&ctx, 1)
	testing.expect(t, ctx.focus_id == k_a, "Tab wraps to k_a")
	declare(&ctx, k_a, k_skip_opt, k_skip_scope, k_reinclude, k_b)
	testing.expect(t, end_frame(&ctx) == .None)

	// Frame 3: skipped nodes remain programmatically focusable, and scope_unwind restores tab_skip.
	begin_frame(&ctx, {200, 100}, 1, 32)
	mark := scope_mark(&ctx)
	push_tab_skip(&ctx, true)
	testing.expect(t, scope_tab_skip(&ctx), "push_tab_skip sets scope_tab_skip")
	_ = scope_unwind(&ctx, mark)
	testing.expect(t, !scope_tab_skip(&ctx), "scope_unwind restores tab_skip")
	declare(&ctx, k_a, k_skip_opt, k_skip_scope, k_reinclude, k_b)
	set_focus(&ctx, k_skip_scope)
	testing.expect(t, end_frame(&ctx) == .None)
	testing.expect(t, ctx.focus_id == k_skip_scope, "tab-skipped node remains focusable via set_focus")
}

@(test)
test_tab_order_scope_and_index :: proc(t: ^testing.T) {
	ctx := new_test_context()
	defer destroy_context(&ctx)

	k_late1 := key(&ctx, "late1")
	k_late2 := key(&ctx, "late2")
	k_def   := key(&ctx, "def")
	k_first := key(&ctx, "first")
	k_mid   := key(&ctx, "mid")

	declare := proc(ctx: ^Context, kl1, kl2, kd, kf, km: u64) {
		if tab_order_scope(ctx, 10) {
			box(ctx, Options{key = kl1, width = fixed(40), height = fixed(20), focusable = true})
			box(ctx, Options{key = kl2, width = fixed(40), height = fixed(20), focusable = true})
			if tab_order_scope(ctx, 0) {
				box(ctx, Options{key = kd, width = fixed(40), height = fixed(20), focusable = true})
			}
		}
		box(ctx, Options{key = kf, width = fixed(40), height = fixed(20), focusable = true, tab_index = -5})
		box(ctx, Options{key = km, width = fixed(40), height = fixed(20), focusable = true, tab_index = 5})
	}

	// Frame 1: declare out of order; expected Tab order: kf(-5) -> kd(0) -> km(5) -> kl1(10) -> kl2(10).
	begin_frame(&ctx, {200, 100}, 1, 0)
	declare(&ctx, k_late1, k_late2, k_def, k_first, k_mid)
	testing.expect(t, end_frame(&ctx) == .None)

	// Frame 2: verify forward and backward traversal + scope_unwind.
	begin_frame(&ctx, {200, 100}, 1, 16)
	focus_next(&ctx, 1)
	testing.expect(t, ctx.focus_id == k_first, "first Tab lands on lowest tab_index (-5)")
	focus_next(&ctx, 1)
	testing.expect(t, ctx.focus_id == k_def, "next Tab lands on default (0)")
	focus_next(&ctx, 1)
	testing.expect(t, ctx.focus_id == k_mid, "next Tab lands on +5")
	focus_next(&ctx, 1)
	testing.expect(t, ctx.focus_id == k_late1, "next Tab lands on first +10 in declaration order")
	focus_next(&ctx, 1)
	testing.expect(t, ctx.focus_id == k_late2, "next Tab lands on second +10 in declaration order")
	focus_next(&ctx, -1)
	testing.expect(t, ctx.focus_id == k_late1, "Shift+Tab steps backward in custom order")

	mark := scope_mark(&ctx)
	push_tab_order(&ctx, 42)
	testing.expect(t, scope_tab_order(&ctx) == 42, "push_tab_order sets scope_tab_order")
	_ = scope_unwind(&ctx, mark)
	testing.expect(t, scope_tab_order(&ctx) == 0, "scope_unwind restores tab_order")

	declare(&ctx, k_late1, k_late2, k_def, k_first, k_mid)
	testing.expect(t, end_frame(&ctx) == .None)
}

@(test)
test_focus_visible_keyboard_vs_pointer :: proc(t: ^testing.T) {
	ctx := new_test_context()
	defer destroy_context(&ctx)

	ka := key(&ctx, "btn_a")
	kb := key(&ctx, "btn_b")

	draw := proc(ctx: ^Context, a, b: u64) {
		if row_scope(ctx, Options{width = fill(), height = fill(), gap = 8}) {
			box(ctx, Options{key = a, width = fixed(60), height = fixed(30), clickable = true, focusable = true})
			box(ctx, Options{key = b, width = fixed(60), height = fixed(30), clickable = true, focusable = true})
		}
	}

	// Frame 1: lay out both buttons.
	begin_frame(&ctx, {200, 100}, 1, 0)
	draw(&ctx, ka, kb)
	testing.expect(t, end_frame(&ctx) == .None)

	// Frame 2: pointer click on btn_a focuses it without focus_visible.
	push_event(&ctx, Event{kind = .Move, pos = {20, 15}})
	push_event(&ctx, Event{kind = .Press, pos = {20, 15}, button = .Left})
	push_event(&ctx, Event{kind = .Release, pos = {20, 15}, button = .Left})
	begin_frame(&ctx, {200, 100}, 1, 16)
	draw(&ctx, ka, kb)
	testing.expect(t, end_frame(&ctx) == .None)
	testing.expect(t, ctx.focus_id_prev == ka, "pointer click focuses btn_a")
	testing.expect(t, !focus_visible(&ctx, ka), "pointer click does not set focus_visible")

	// Frame 3: Tab moves focus to btn_b with focus_visible == true.
	push_event(&ctx, Event{kind = .Key, code = .Tab})
	begin_frame(&ctx, {200, 100}, 1, 32)
	draw(&ctx, ka, kb)
	testing.expect(t, end_frame(&ctx) == .None)
	testing.expect(t, ctx.focus_id_prev == kb, "Tab advances focus from clicked btn_a to btn_b")
	testing.expect(t, focus_visible(&ctx, kb), "Tab sets focus_visible on btn_b")

	// Frame 4: pointer click on btn_b clears focus_visible while keeping focus.
	push_event(&ctx, Event{kind = .Move, pos = {85, 15}})
	push_event(&ctx, Event{kind = .Press, pos = {85, 15}, button = .Left})
	push_event(&ctx, Event{kind = .Release, pos = {85, 15}, button = .Left})
	begin_frame(&ctx, {200, 100}, 1, 48)
	draw(&ctx, ka, kb)
	testing.expect(t, end_frame(&ctx) == .None)
	testing.expect(t, ctx.focus_id_prev == kb, "btn_b remains focused")
	testing.expect(t, !focus_visible(&ctx, kb), "pointer click suppresses focus_visible")

	// Frame 5: Tab re-enables focus_visible on btn_a, then Escape dismisses it.
	push_event(&ctx, Event{kind = .Key, code = .Tab})
	begin_frame(&ctx, {200, 100}, 1, 64)
	draw(&ctx, ka, kb)
	testing.expect(t, end_frame(&ctx) == .None)
	testing.expect(t, focus_visible(&ctx, ka), "Tab shows focus_visible on btn_a")

	push_event(&ctx, Event{kind = .Key, code = .Escape})
	begin_frame(&ctx, {200, 100}, 1, 80)
	draw(&ctx, ka, kb)
	testing.expect(t, end_frame(&ctx) == .None)
	testing.expect(t, ctx.focus_id_prev == 0, "unconsumed Escape clears non-text keyboard focus")
	testing.expect(t, !focus_visible(&ctx, ka), "Escape dismisses focus_visible")
}
