package software

import "core:testing"
import r "chiib:render"
import ui "chiib:ui"

@(test)
test_subsurface_underlay_raster_conformance :: proc(tst: ^testing.T) {
	ctx: ui.Context
	ui.init(&ctx, context.allocator)
	defer ui.destroy_context(&ctx)
	ui.begin_frame(&ctx, {200, 120}, 1, 0)
	ui.absolute(&ctx, ui.Options{
		width = ui.sizing_fixed(200), height = ui.sizing_fixed(120),
		bg = ui.pack_srgb8(20, 30, 40, 255),
	})
	ui.column(&ctx, ui.Options{
		key = 0xCA4D,
		width = ui.sizing_fixed(80), height = ui.sizing_fixed(80),
		fixed_pos = {10, 10},
		radius = 8,
		border = ui.pack_srgb8(255, 255, 255, 255), border_w = 2,
		shadow = ui.pack_srgb8(0, 0, 0, 160), shadow_blur = 8, shadow_dy = 4,
	})
	ui.subsurface(&ctx, r.Subsurface_Id(7), ui.Subsurface_Opts{layer = .Underlay})
	ui.box(&ctx, ui.Options{key = 0xCA4E, width = ui.sizing_fixed(20), height = ui.sizing_fixed(20), bg = ui.pack_srgb8(255, 0, 0, 255)})
	ui.end(&ctx)
	ui.box(&ctx, ui.Options{
		key = 0xCA4F, width = ui.sizing_fixed(20), height = ui.sizing_fixed(20),
		fixed_pos = {30, 30}, z = 5,
		bg = ui.pack_srgb8(0, 200, 0, 255),
	})
	ui.end(&ctx)
	testing.expect(tst, ui.end_frame(&ctx) == .None)

	b: Backend
	backend_init(&b, context.allocator)
	defer backend_deinit(&b)
	pix := pixmap_new(&b, 200, 120)
	defer pixmap_free(&pix, &b)
	pixmap_clear(&pix, {})
	render(&b, &pix, &ctx.cmds, {}, nil, nil)

	alpha_at :: proc(p: ^Pixmap, x, y: int) -> f32 {
		return p.px[(y * int(p.w) + x) * 4 + 3]
	}
	testing.expect(tst, alpha_at(&pix, 80, 80) == 0, "inside underlay hole is (0,0,0,0)")
	ci := (15 * 200 + 15) * 4
	testing.expect(tst, pix.px[ci] > 0.9 && pix.px[ci+3] > 0.9, "opaque child control paints above hole")
	pi := (40 * 200 + 40) * 4
	testing.expect(tst, pix.px[pi+1] > 0.5 && pix.px[pi+3] > 0.9, "floating popup paints above hole")
	bi := (50 * 200 + 11) * 4
	testing.expect(tst, pix.px[bi+3] > 0.5, "box border painted above hole")
	sh := alpha_at(&pix, 50, 95)
	si := (95 * 200 + 50) * 4
	bgi := (50 * 200 + 150) * 4
	testing.expect(tst, sh == 1 && pix.px[si] < pix.px[bgi], "outer shadow darkens background outside hole")
	ca := alpha_at(&pix, 87, 87)
	testing.expect(tst, ca > 0.01 && ca < 0.99, "rounded corner fringe is anti-aliased")
}
