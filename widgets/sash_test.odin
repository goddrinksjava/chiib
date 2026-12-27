package widgets

import "core:testing"
import ui "chiib:ui"

mock_measure :: proc(text: string, font_size: ui.Px, max_w: ui.Px) -> ui.Vec2 {
	return {ui.Px(len(text)) * 8, 16}
}

frame_sash :: proc(ctx: ^ui.Context, sopts: Sash_Opts, st: ^Sash_State) -> Sash_Result {
	ui.begin_frame(ctx, {400, 200}, 1, 0)
	ui.row(ctx, ui.Options{width = ui.sizing_fixed(400), height = ui.sizing_fixed(200)})
	ui.box(ctx, ui.Options{width = ui.sizing_fixed(100), height = ui.sizing_fixed(200)})
	res := sash(ctx, sopts, st)
	ui.box(ctx, ui.Options{width = ui.sizing_fixed(100), height = ui.sizing_fixed(200)})
	ui.end(ctx)
	_ = ui.end_frame(ctx)
	return res
}

@(test)
test_sash_cumulative_drag :: proc(t: ^testing.T) {
	ctx := ui.Context{measure_proc = mock_measure, measure_font_size = 16, scale = 1, motion_scale = 1}
	defer ui.destroy_context(&ctx)
	st: Sash_State
	sopts := sash_style_default(&ctx)
	sopts.key = 0x5A5001
	sopts.vertical = true
	sopts.length = ui.sizing_fixed(200)
	sopts.grab = ui.dp(&ctx, 4)

	// the hairline takes 1 physical px of layout width; the widened grab
	// region is manual and answers after one frame of geometry exists
	frame_sash(&ctx, sopts, &st)
	frame_sash(&ctx, sopts, &st)
	{
		tt := ui.cur_tree(&ctx)
		outer := i32(-1)
		for i in 0..<len(tt.nodes) { if tt.nodes[i].key == sopts.key { outer = i32(i); break } }
		testing.expect(t, outer >= 0)
		if outer >= 0 {
			rc := tt.rects[outer]
			testing.expect(t, rc.x == 100 && rc.w == 1, "hairline layout width is 1 px")
			testing.expect(t, tt.nodes[outer].first == -1, "sash is a single leaf box")
		}
		sem_found := false
		for e in ctx.sem_entries {
			if e.key == sopts.key && e.role == .Slider { sem_found = true }
		}
		testing.expect(t, sem_found, "sash emits a semantic Slider entry")
	}

	ui.push_event(&ctx, ui.Event{kind = .Press, pos = {98, 50}, button = .Left})
	press := frame_sash(&ctx, sopts, &st)
	testing.expect(t, press.started && !press.ended, "press in the widened margin starts the sash")
	testing.expect(t, press.offset == 0 && !press.changed, "press alone reports zero travel")

	ui.push_event(&ctx, ui.Event{kind = .Move, pos = {138, 50}})
	moved := frame_sash(&ctx, sopts, &st)
	testing.expect(t, moved.changed && !moved.started && !moved.ended)
	testing.expect(t, moved.offset == 40, "signed cumulative travel since press (+ right)")
	testing.expect(t, ctx.drag_consumed_key == sopts.key, "sash claims drag ownership")

	ui.push_event(&ctx, ui.Event{kind = .Move, pos = {158, 50}})
	more := frame_sash(&ctx, sopts, &st)
	testing.expect(t, more.changed && more.offset == 60, "continues cumulatively")

	ui.push_event(&ctx, ui.Event{kind = .Move, pos = {78, 50}})
	left := frame_sash(&ctx, sopts, &st)
	testing.expect(t, left.offset == -20, "leftward travel is negative")

	ui.push_event(&ctx, ui.Event{kind = .Release, pos = {78, 50}, button = .Left})
	released := frame_sash(&ctx, sopts, &st)
	testing.expect(t, released.ended && !released.started, "release ends the drag")
	testing.expect(t, released.offset == -20, "release keeps the last travel")

	// horizontal sash: + is downward
	hkey :: u64(0x5A5002)
	sopts.key = hkey
	sopts.vertical = false
	sopts.length = ui.sizing_fixed(200)
	frame_sash(&ctx, sopts, &st)
	frame_sash(&ctx, sopts, &st)
	hrow := ui.cur_tree(&ctx).rects[find_sash_node(&ctx, hkey)]
	hx := hrow.x + hrow.w * 0.5
	ui.push_event(&ctx, ui.Event{kind = .Press, pos = {hx, hrow.y + hrow.h * 0.5}, button = .Left})
	_ = frame_sash(&ctx, sopts, &st)
	ui.push_event(&ctx, ui.Event{kind = .Move, pos = {hx, hrow.y + hrow.h * 0.5 + 24}})
	down := frame_sash(&ctx, sopts, &st)
	testing.expect(t, down.offset == 24, "downward travel on a horizontal sash is positive")
	ui.push_event(&ctx, ui.Event{kind = .Release, pos = {hx, hrow.y + hrow.h * 0.5 + 24}, button = .Left})
	_ = frame_sash(&ctx, sopts, &st)
}

find_sash_node :: proc(ctx: ^ui.Context, key: u64) -> i32 {
	tt := ui.cur_tree(ctx)
	for i in 0..<len(tt.nodes) {
		if tt.nodes[i].key == key { return i32(i) }
	}
	return -1
}
