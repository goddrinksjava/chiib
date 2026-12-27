package ui

import "core:testing"

@(test)
test_sem_stream_hierarchy_states_rects :: proc(t: ^testing.T) {
	ctx := new_test_context()
	defer destroy_context(&ctx)
	K_ROOT :: u64(0x5E000001)
	K_PANEL :: u64(0x5E000002)
	K_BUTTON :: u64(0x5E000003)
	K_OFF :: u64(0x5E000004)

	begin_frame(&ctx, {300, 200}, 1, 0)
	column(&ctx, Options{
		key = K_ROOT, width = sizing_fixed(300), height = sizing_fixed(200),
		sem = Sem_Opts{role = .Window, label = "App"},
	})
	row(&ctx, Options{
		key = K_PANEL, width = sizing_fixed(300), height = sizing_fixed(40),
		sem = Sem_Opts{role = .Panel, label = "Bar"},
	})
	box(&ctx, Options{
		key = K_BUTTON, width = sizing_fixed(80), height = sizing_fixed(24),
		clickable = true, focusable = true,
		sem = Sem_Opts{role = .Button, label = "Go", value = "go"},
	})
	end(&ctx)
	push_disabled(&ctx, true)
	box(&ctx, Options{
		key = K_OFF, width = sizing_fixed(80), height = sizing_fixed(24),
		clickable = true,
		sem = Sem_Opts{role = .Button, label = "Off"},
	})
	pop_disabled(&ctx)
	end(&ctx)
	set_focus(&ctx, K_BUTTON)
	testing.expect(t, end_frame(&ctx) == .None)

	entries := sem_entries(&ctx)
	testing.expectf(t, len(entries) == 4, "expected 4 semantic entries, got %d", len(entries))
	if len(entries) != 4 { return }
	testing.expect(t, entries[0].key == K_ROOT && entries[0].parent_idx == -1, "root entry first, no parent")
	testing.expect(t, entries[0].role == .Window, "root role")
	testing.expect(t, sem_label(&ctx, entries[0]) == "App", "root label")
	testing.expect(t, entries[1].key == K_PANEL && entries[1].parent_idx == 0, "panel parent is root")
	testing.expect(t, entries[2].key == K_BUTTON && entries[2].parent_idx == 1, "button parent is panel")
	testing.expect(t, entries[2].role == .Button, "button role")
	testing.expect(t, sem_label(&ctx, entries[2]) == "Go", "button label")
	testing.expect(t, sem_value(&ctx, entries[2]) == "go", "button value")
	testing.expect(t, .Focused in entries[2].states, "focused auto-stamped on focus_id")
	testing.expect(t, !(.Focused in entries[0].states), "non-focused root")
	testing.expect(t, entries[3].key == K_OFF && entries[3].parent_idx == 0, "disabled button parent is root")
	testing.expect(t, .Disabled in entries[3].states, "disabled auto-stamped inside disabled scope")

	// solved rects equal the tree's rects
	btn_idx := find_node_index(&ctx, K_BUTTON)
	testing.expect(t, btn_idx >= 0, "button node present")
	if btn_idx >= 0 {
		testing.expect(t, entries[2].rect == cur_tree(&ctx).rects[btn_idx], "entry rect is solved physical rect")
		testing.expect(t, entries[2].rect.w == 80 && entries[2].rect.h == 24, "button rect size")
	}
}

@(test)
test_sem_anonymous_ignored_and_counted :: proc(t: ^testing.T) {
	ctx := new_test_context()
	defer destroy_context(&ctx)
	begin_frame(&ctx, {200, 100}, 1, 0)
	column(&ctx, Options{width = sizing_fixed(200), height = sizing_fixed(100)})
	box(&ctx, Options{
		width = sizing_fixed(40), height = sizing_fixed(20),
		sem = Sem_Opts{role = .Button, label = "anon"},
	})
	end(&ctx)
	testing.expect(t, end_frame(&ctx) == .None)
	testing.expect(t, ctx.sem_anon_ignored == 1, "anonymous semantic box counted once")
	testing.expect(t, ctx.sem_anon_first_loc.line > 0, "anonymous first location recorded")
	testing.expect(t, len(sem_entries(&ctx)) == 0, "anonymous semantic box emits no entry")
	testing.expect(t, len(cur_tree(&ctx).sem_decls) == 0, "no declaration stored for anonymous box")

	// per-frame reset
	begin_frame(&ctx, {200, 100}, 1, 16)
	column(&ctx, Options{width = sizing_fixed(200), height = sizing_fixed(100)})
	end(&ctx)
	testing.expect(t, end_frame(&ctx) == .None)
	testing.expect(t, ctx.sem_anon_ignored == 0, "counter resets per frame")
}

@(test)
test_sem_action_focus_and_press :: proc(t: ^testing.T) {
	ctx := new_test_context()
	defer destroy_context(&ctx)
	K_BTN :: u64(0x5E100001)

	build_frame :: proc(ctx: ^Context, k: u64) {
		begin_frame(ctx, {200, 100}, 1, 0)
		column(ctx, Options{width = sizing_fixed(200), height = sizing_fixed(100)})
		row(ctx, Options{
			key = k, width = sizing_fixed(80), height = sizing_fixed(30),
			clickable = true, focusable = true,
			sem = Sem_Opts{role = .Button, label = "Press"},
		})
		end(ctx)
		end(ctx)
	}

	build_frame(&ctx, K_BTN)
	testing.expect(t, end_frame(&ctx) == .None)

	// Focus action
	push_sem_action(&ctx, K_BTN, .Focus)
	build_frame(&ctx, K_BTN)
	testing.expect(t, ctx.focus_id == K_BTN, "Focus action sets pending focus")
	testing.expect(t, end_frame(&ctx) == .None)
	entries := sem_entries(&ctx)
	testing.expect(t, len(entries) == 1 && .Focused in entries[0].states, "focus persisted into semantic stream")

	// Press action: synthesizes press+release on the solved rect center
	clicked := false
	push_sem_action(&ctx, K_BTN, .Press)
	begin_frame(&ctx, {200, 100}, 1, 16)
	column(&ctx, Options{width = sizing_fixed(200), height = sizing_fixed(100)})
	row(&ctx, Options{
		key = K_BTN, width = sizing_fixed(80), height = sizing_fixed(30),
		clickable = true, focusable = true,
		sem = Sem_Opts{role = .Button, label = "Press"},
	})
	clicked = signal(&ctx, K_BTN).left_clicked
	end(&ctx)
	end(&ctx)
	testing.expect(t, clicked, "Press action clicks the keyed box without pixels")
	testing.expect(t, end_frame(&ctx) == .None)
	testing.expect(t, len(ctx.sem_actions) == 0, "actions consumed at begin_frame")

	// Press action on an unknown key is dropped harmlessly
	push_sem_action(&ctx, 0xDEAD0001, .Press)
	build_frame(&ctx, K_BTN)
	testing.expect(t, end_frame(&ctx) == .None)
}

@(test)
test_sem_core_sizes_unchanged :: proc(t: ^testing.T) {
	testing.expect(t, size_of(Node) == 32, "Node remains 32 B")
	testing.expect(t, size_of(Decl) == 32, "Decl remains 32 B")
}
