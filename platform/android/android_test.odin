package androidhost

import "core:testing"
import r "chiib:render"
import ui "chiib:ui"

@(test)
test_android_keycode_ime_tool_translation :: proc(t: ^testing.T) {
	testing.expect(t, android_keycode_to_ui(ANDROID_KEYCODE_DEL) == .Backspace, "DEL -> Backspace")
	testing.expect(t, android_keycode_to_ui(ANDROID_KEYCODE_FORWARD_DEL) == .Delete, "FORWARD_DEL -> Delete")
	testing.expect(t, android_keycode_to_ui(ANDROID_KEYCODE_ENTER) == .Enter, "ENTER -> Enter")
	testing.expect(t, android_keycode_to_ui(ANDROID_KEYCODE_TAB) == .Tab, "TAB -> Tab")
	testing.expect(t, android_keycode_to_ui(ANDROID_KEYCODE_ESCAPE) == .Escape, "ESCAPE -> Escape")
	testing.expect(t, android_keycode_to_ui(ANDROID_KEYCODE_DPAD_LEFT) == .Left, "DPAD_LEFT -> Left")
	testing.expect(t, android_keycode_to_ui(ANDROID_KEYCODE_DPAD_RIGHT) == .Right, "DPAD_RIGHT -> Right")
	testing.expect(t, android_keycode_to_ui(ANDROID_KEYCODE_DPAD_UP) == .Up, "DPAD_UP -> Up")
	testing.expect(t, android_keycode_to_ui(ANDROID_KEYCODE_DPAD_DOWN) == .Down, "DPAD_DOWN -> Down")
	testing.expect(t, android_keycode_to_ui(ANDROID_KEYCODE_MOVE_HOME) == .Home, "MOVE_HOME -> Home")
	testing.expect(t, android_keycode_to_ui(ANDROID_KEYCODE_MOVE_END) == .End, "MOVE_END -> End")
	testing.expect(t, android_keycode_to_ui(ANDROID_KEYCODE_PAGE_UP) == .Page_Up, "PAGE_UP -> Page_Up")
	testing.expect(t, android_keycode_to_ui(ANDROID_KEYCODE_PAGE_DOWN) == .Page_Down, "PAGE_DOWN -> Page_Down")
	testing.expect(t, android_keycode_to_ui(29) == .Unknown, "letter keycodes travel as text")

	testing.expect(t, android_ime_action_to_ui(ANDROID_IME_ACTION_DONE) == .Done, "IME done")
	testing.expect(t, android_ime_action_to_ui(ANDROID_IME_ACTION_GO) == .Go, "IME go")
	testing.expect(t, android_ime_action_to_ui(ANDROID_IME_ACTION_SEARCH) == .Search, "IME search")
	testing.expect(t, android_ime_action_to_ui(ANDROID_IME_ACTION_SEND) == .Send, "IME send")
	testing.expect(t, android_ime_action_to_ui(ANDROID_IME_ACTION_NEXT) == .Next, "IME next")
	testing.expect(t, android_ime_action_to_ui(ANDROID_IME_ACTION_PREVIOUS) == .None, "IME previous -> none")
	testing.expect(t, android_ime_action_to_ui(ANDROID_IME_ACTION_NONE) == .None, "IME none")

	testing.expect(t, android_tool_type_to_pointer(ANDROID_TOOL_TYPE_FINGER) == .Touch, "finger -> Touch")
	testing.expect(t, android_tool_type_to_pointer(ANDROID_TOOL_TYPE_STYLUS) == .Pen, "stylus -> Pen")
	testing.expect(t, android_tool_type_to_pointer(ANDROID_TOOL_TYPE_ERASER) == .Pen, "eraser -> Pen")
	testing.expect(t, android_tool_type_to_pointer(ANDROID_TOOL_TYPE_MOUSE) == .Mouse, "mouse -> Mouse")
	testing.expect(t, android_tool_type_to_pointer(ANDROID_TOOL_TYPE_UNKNOWN) == .Touch, "unknown -> Touch")

	testing.expect(t, android_touch_action(ANDROID_ACTION_DOWN) == .Down, "DOWN")
	testing.expect(t, android_touch_action(ANDROID_ACTION_POINTER_DOWN) == .Down, "POINTER_DOWN")
	testing.expect(t, android_touch_action(ANDROID_ACTION_MOVE) == .Move, "MOVE")
	testing.expect(t, android_touch_action(ANDROID_ACTION_UP) == .Up, "UP")
	testing.expect(t, android_touch_action(ANDROID_ACTION_POINTER_UP) == .Up, "POINTER_UP")
	testing.expect(t, android_touch_action(ANDROID_ACTION_CANCEL) == .Cancel, "CANCEL")
	testing.expect(t, android_touch_action(7) == .None, "HOVER_MOVE ignored")
}

@(test)
test_android_utf16_utf8_conversion :: proc(t: ^testing.T) {
	units := []u16{0x0041, 0x03A9, 0x65E5, 0xD83D, 0xDE80} // "AΩ日🚀"
	need := utf16_utf8_bytes(units)
	testing.expect(t, need == 1 + 2 + 3 + 4, "UTF-16 -> UTF-8 byte count")
	testing.expect(t, utf16_prefix_utf8_bytes(units, 3) == 6, "prefix count stops before surrogate pair")
	testing.expect(t, utf16_prefix_utf8_bytes(units, 99) == need, "prefix clamp")

	buf: [32]u8
	n := utf16_to_utf8(units, buf[:])
	testing.expect(t, n == need, "encode bytes")
	testing.expect(t, string(buf[:n]) == "AΩ日🚀", "encoded UTF-8")
	testing.expect(t, utf16_to_utf8(units, buf[:3]) == 0, "undersized dst writes nothing")

	// Unpaired surrogate becomes replacement rune U+FFFD (3 bytes).
	bad := []u16{0xD800, 0x0041}
	testing.expect(t, utf16_utf8_bytes(bad) == 4, "unpaired surrogate counts replacement")
	n_bad := utf16_to_utf8(bad, buf[:])
	testing.expect(t, n_bad == 4 && buf[0] == 0xEF && buf[1] == 0xBF && buf[2] == 0xBD && buf[3] == 'A', "unpaired surrogate -> U+FFFD")

	// Reverse conversion round-trips.
	text := "AΩ日🚀"
	testing.expect(t, utf8_utf16_units(text) == len(units), "UTF-8 -> UTF-16 unit count")
	u16buf: [16]u16
	un := utf8_to_utf16(text, u16buf[:])
	testing.expect(t, un == len(units), "encode units")
	for i in 0..<len(units) {
		testing.expect(t, u16buf[i] == units[i], "round-trip code unit")
	}
	testing.expect(t, utf8_to_utf16(text, u16buf[:2]) == 0, "undersized UTF-16 dst writes nothing")
}

@(test)
test_android_next_wake_delay :: proc(t: ^testing.T) {
	testing.expect(t, next_wake_delay_ms(true, -1, 100) == 0, "pending frame is immediate")
	testing.expect(t, next_wake_delay_ms(false, -1, 100) == -1, "no wake park")
	testing.expect(t, next_wake_delay_ms(false, 250, 100) == 150, "future wake delay")
	testing.expect(t, next_wake_delay_ms(false, 100, 100) == 0, "due wake immediate")
	testing.expect(t, next_wake_delay_ms(false, 90, 100) == 0, "past wake immediate")
}

@(test)
test_subsurface_geom_z_order_and_crop :: proc(t: ^testing.T) {
	p := r.Subsurface_Placement{
		id = 7, layer = .Underlay,
		content_rect = {100, 200, 400, 200},
		clip_rect = {140, 220, 300, 160},
		z_order = 2, visible = true,
	}
	g := map_subsurface_geom(p, 0, 1080, 2400, 800, 400)
	testing.expect(t, g.visible, "visible placement")
	testing.expect(t, g.z_order == -3, "underlay z = -(1+z)")
	testing.expect(t, g.transform == 0, "identity transform")
	testing.expect(t, g.dst == [4]i32{140, 220, 440, 380}, "clipped logical dst")
	// src crop: visible x 40..340 / 400 -> 80..680 in 800 px; y 20..180 / 200 -> 40..360 in 400 px
	testing.expect(t, g.src == [4]i32{80, 40, 680, 360}, "crop proportional to content rect")
	ov := p
	ov.layer = .Overlay
	ov.z_order = 4
	og := map_subsurface_geom(ov, 0, 1080, 2400, 800, 400)
	testing.expect(t, og.z_order == 5, "overlay z = +(1+z)")
	// hidden or empty intersection
	hg := map_subsurface_geom(p, 0, 1080, 2400, 800, 400)
	_ = hg
	hidden := p
	hidden.visible = false
	testing.expect(t, !map_subsurface_geom(hidden, 0, 1080, 2400, 800, 400).visible, "hidden placement")
	empty := p
	empty.clip_rect = {0, 0, 10, 10}
	testing.expect(t, !map_subsurface_geom(empty, 0, 1080, 2400, 800, 400).visible, "empty intersection hidden")
}

@(test)
test_subsurface_geom_pre_transform_rotation :: proc(t: ^testing.T) {
	p := r.Subsurface_Placement{
		layer = .Overlay, z_order = 0, visible = true,
		content_rect = {100, 50, 200, 100},
		clip_rect = {100, 50, 200, 100},
	}
	// rot 90: parent swap extent is Hlog x Wlog; logical rect maps to (H-y, x)
	g90 := map_subsurface_geom(p, 1, 1080, 2400, 200, 100)
	testing.expect(t, g90.transform == 7, "child counter-rotates parent ROTATE_90")
	testing.expect(t, g90.dst == [4]i32{2400 - 150, 100, 2400 - 50, 300}, "90 dst inverse map")
	g180 := map_subsurface_geom(p, 2, 1080, 2400, 200, 100)
	testing.expect(t, g180.transform == 3)
	testing.expect(t, g180.dst == [4]i32{1080 - 300, 2400 - 150, 1080 - 100, 2400 - 50}, "180 dst inverse map")
	g270 := map_subsurface_geom(p, 3, 1080, 2400, 200, 100)
	testing.expect(t, g270.transform == 4)
	testing.expect(t, g270.dst == [4]i32{50, 1080 - 300, 150, 1080 - 100}, "270 dst inverse map")
}


@(test)
test_android_surface_format_policy :: proc(t: ^testing.T) {
	// Translucent is the default; opaque_surface opts out.
	android_register_app(nil)
	testing.expect(t, android_surface_translucent(), "default surface is translucent")
	android_register_app(nil, opaque_surface = true)
	testing.expect(t, !android_surface_translucent(), "opaque_surface opts out")
	testing.expect(t, android_app().opaque_surface, "config flag stored")
	android_register_app(nil)
}

@(test)
test_android_monet_resource_map :: proc(t: ^testing.T) {
	testing.expect_value(t, len(MONET_LIGHT_RESOURCES), 49)
	testing.expect_value(t, len(MONET_DARK_RESOURCES), 49)
	testing.expect(t, MONET_LIGHT_RESOURCES[0] == "system_primary_light", "light primary resource")
	testing.expect(t, MONET_DARK_RESOURCES[0] == "system_primary_dark", "dark primary resource")
	testing.expect(t, MONET_LIGHT_RESOURCES[30] == "system_primary_fixed", "fixed role has no light suffix")
}

@(test)
test_a11y_tree_hit_test_and_actions :: proc(t: ^testing.T) {
	ctx: ui.Context
	ui.init(&ctx, context.allocator)
	defer ui.destroy_context(&ctx)

	ui.begin_frame(&ctx, {400, 300}, 1, 0)
	if ui.column_scope(&ctx, ui.Options{
		key = ui.key(&ctx, "root"),
		width = ui.fill(), height = ui.fill(),
		sem = ui.Sem_Opts{role = .Panel, label = "Root"},
	}) {
		_ = ui.box(&ctx, ui.Options{
			key = ui.key(&ctx, "btn"),
			width = ui.fixed(100), height = ui.fixed(40),
			sem = ui.Sem_Opts{role = .Button, label = "Save"},
		})
		_ = ui.box(&ctx, ui.Options{
			key = ui.key(&ctx, "input"),
			width = ui.fixed(200), height = ui.fixed(40),
			sem = ui.Sem_Opts{role = .Text_Input, label = "Search"},
		})
	}
	ui.end_frame(&ctx)

	roots := a11y_children(&ctx, A11Y_HOST_VIEW_ID)
	defer delete(roots)
	testing.expect_value(t, len(roots), 1)
	testing.expect_value(t, roots[0], i32(0))

	kids := a11y_children(&ctx, 0)
	defer delete(kids)
	testing.expect_value(t, len(kids), 2)

	// Hit test inside button (0..100, 0..40) returns button index 1 (deepest).
	testing.expect_value(t, a11y_hit_test(&ctx, 50, 20), i32(1))
	// Hit test inside input (0..200, 40..80) returns input index 2.
	testing.expect_value(t, a11y_hit_test(&ctx, 50, 60), i32(2))

	// Actions queue sem_actions / events on ctx.
	testing.expect(t, a11y_perform_action(&ctx, 1, .Click))
	testing.expect(t, a11y_perform_action(&ctx, 2, .Set_Text, "hello"))
	testing.expect(t, a11y_perform_action(&ctx, 0, .Scroll_Forward))
	testing.expect(t, !a11y_perform_action(&ctx, 99, .Click))
}
