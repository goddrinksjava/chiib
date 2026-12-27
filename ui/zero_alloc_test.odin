package ui

import "core:mem"
import "core:testing"
import t "chiib:text"
import r "chiib:render"

walk_build :: proc(ctx: ^Context, face: t.Font_Id) {
	begin_frame(ctx, {480, 320}, 1, 0)
	row(ctx, {width = sizing_fixed(480), height = sizing_fixed(320)})
	selection_area_begin(ctx, {key = u64(0xAAA00001), width = sizing_fixed(460), height = sizing_fixed(80)})
	label(ctx, "hello world", {key = u64(0xAAA00002), font = face, font_size = 16, width = sizing_fixed(400), height = sizing_fixed(20)})
	mark_text(ctx, u64(0xAAA00002), 0, 5, {1.0, 0.2, 0.1, 0.6})
	text_set_selection(ctx, u64(0xAAA00002), 0, 5)
	selection_area_end(ctx)
	end(ctx)
	_ = end_frame(ctx)
}

@(test)
test_walk_area_steady_zero_alloc :: proc(tst: ^testing.T) {
	cache, face := t.for_tests(context.allocator)
	defer t.deinit(&cache)
	ctx := new_test_context()
	defer destroy_context(&ctx)
	ctx.text_cache = &cache
	for _ in 0..<4 { walk_build(&ctx, face) }
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	old := context.allocator
	context.allocator = mem.tracking_allocator(&track)
	walk_build(&ctx, face)
	context.allocator = old
	testing.expectf(tst, track.total_allocation_count == 0, "walk/area steady allocs %d", track.total_allocation_count)
}

subsurface_walk_build :: proc(ctx: ^Context) {
	begin_frame(ctx, {480, 320}, 1, 0)
	row(ctx, {width = sizing_fixed(480), height = sizing_fixed(320)})
	column(ctx, {key = 0x5AB0001, width = sizing_fixed(200), height = sizing_fixed(120),
		radius = 8, border = pack_srgb8(255, 255, 255, 255), border_w = 2})
	subsurface(ctx, r.Subsurface_Id(42), Subsurface_Opts{layer = .Underlay})
	box(ctx, {key = 0x5AB0002, width = sizing_fixed(40), height = sizing_fixed(40),
		bg = pack_srgb8(255, 0, 0, 255)})
	end(ctx)
	end(ctx)
	_ = end_frame(ctx)
}

@(test)
test_subsurface_steady_zero_alloc :: proc(tst: ^testing.T) {
	ctx := new_test_context()
	defer destroy_context(&ctx)
	for _ in 0..<4 { subsurface_walk_build(&ctx) }
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	old := context.allocator
	context.allocator = mem.tracking_allocator(&track)
	subsurface_walk_build(&ctx)
	context.allocator = old
	testing.expectf(tst, track.total_allocation_count == 0, "subsurface walk steady allocs %d", track.total_allocation_count)
}
