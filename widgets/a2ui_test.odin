package widgets

import "core:testing"
import ui "chiib:ui"

@(test)
test_a2ui_surface_data_and_custom_render :: proc(t: ^testing.T) {
	s: A2UI_Surface
	a2ui_surface_init(&s, "review-1", "root")
	defer a2ui_surface_destroy(&s)

	root_children := [?]string{"hdr", "body_txt", "custom_diff", "reason", "actions"}
	hdr_children := [?]string{"title", "badge"}
	act_children := [?]string{"approve", "reject"}

	a2ui_upsert_component(&s, {id = "root", kind = .Card, children = root_children[:]})
	a2ui_upsert_component(&s, {id = "hdr", kind = .Row, children = hdr_children[:]})
	a2ui_upsert_component(&s, {id = "title", kind = .Text, text = "SP Change", text_role = .Title})
	a2ui_upsert_component(&s, {id = "badge", kind = .Badge, bind_key = "risk", tone = .Warn})
	a2ui_upsert_component(&s, {id = "body_txt", kind = .Text, bind_key = "summary", text_role = .Small})
	a2ui_upsert_component(&s, {id = "custom_diff", kind = .Custom, secondary = "DiffReview"})
	a2ui_upsert_component(&s, {id = "reason", kind = .Text_Field, bind_key = "note", secondary = "Add review note..."})
	a2ui_upsert_component(&s, {id = "actions", kind = .Row, children = act_children[:]})
	a2ui_upsert_component(&s, {id = "approve", kind = .Button, text = "Approve", action = "approve_sp", tone = .Ok})
	a2ui_upsert_component(&s, {id = "reject", kind = .Button, text = "Reject", action = "reject_sp", tone = .Error})

	ok := a2ui_apply_data_json(&s, transmute([]u8)string(`{"risk":"PROD WRITE","summary":"Adds SET NOCOUNT ON","note":"Looks safe"}`))
	testing.expect(t, ok, "a2ui_apply_data_json should succeed")
	testing.expect_value(t, a2ui_get_string(&s, "risk"), "PROD WRITE")
	testing.expect_value(t, a2ui_get_string(&s, "note"), "Looks safe")

	ctx := wctx()
	defer ui.destroy_context(&ctx)

	custom_called := false
	ui.begin_frame(&ctx, {900, 600}, 1, 0)
	ui.column(&ctx, ui.Options{width = ui.sizing_fixed(900), height = ui.sizing_fixed(600)})
	_ = a2ui_surface(&ctx, u64(0xA20101), &s, {
		on_custom = proc(ctx: ^ui.Context, surface: ^A2UI_Surface, comp: ^A2UI_Component, user: rawptr) {
			_ = ctx
			_ = surface
			if comp.secondary == "DiffReview" {
				(cast(^bool)user)^ = true
			}
		},
		user = &custom_called,
	})
	ui.end(&ctx)
	_ = ui.end_frame(&ctx)
	testing.expect(t, custom_called, "custom A2UI component callback should fire")
}
