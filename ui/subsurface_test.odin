package ui

import "core:testing"
import r "chiib:render"

@(test)
test_subsurface_sizes :: proc(tst: ^testing.T) {
	testing.expect(tst, size_of(Node) == 32, "Node stays 32 bytes")
	testing.expect(tst, size_of(Decl) == 32, "Decl stays 32 bytes")
	testing.expect(tst, size_of(r.Cmd) == 32, "Cmd stays 32 bytes")
}

@(test)
test_subsurface_underlay_emission_and_raster :: proc(tst: ^testing.T) {
	ctx := walk_ctx()
	defer destroy_context(&ctx)
	begin_frame(&ctx, Vec2{200, 120}, 1, 0)
	absolute(&ctx, Options{
		width = sizing_fixed(200), height = sizing_fixed(120),
		bg = pack_srgb8(20, 30, 40, 255),
	})
	// card: transparent bg, border, rounded corners, shadow, underlay hole
	column(&ctx, Options{
		key = 0xCA4D,
		width = sizing_fixed(80), height = sizing_fixed(80),
		fixed_pos = {10, 10},
		radius = 8,
		border = pack_srgb8(255, 255, 255, 255), border_w = 2,
		shadow = pack_srgb8(0, 0, 0, 160), shadow_blur = 8, shadow_dy = 4,
	})
	subsurface(&ctx, r.Subsurface_Id(7), Subsurface_Opts{layer = .Underlay})
	box(&ctx, Options{key = 0xCA4E, width = sizing_fixed(20), height = sizing_fixed(20), bg = pack_srgb8(255, 0, 0, 255)})
	end(&ctx)
	// floating popup over the hole (also drawn after children by z)
	box(&ctx, Options{
		key = 0xCA4F, width = sizing_fixed(20), height = sizing_fixed(20),
		fixed_pos = {30, 30}, z = 5,
		bg = pack_srgb8(0, 200, 0, 255),
	})
	end(&ctx)
	testing.expect(tst, end_frame(&ctx) == .None)

	cl := &ctx.cmds
	testing.expect(tst, len(cl.subsurfaces) == 1, "one placement recorded")
	if len(cl.subsurfaces) != 1 { return }
	pl := cl.subsurfaces[0]
	testing.expect(tst, pl.id == r.Subsurface_Id(7) && pl.layer == .Underlay, "id/layer")
	testing.expect(tst, pl.content_rect == [4]f32{10, 10, 80, 80}, "content rect unclipped")
	testing.expect(tst, pl.clip_rect == [4]f32{10, 10, 80, 80}, "clip rect equals content when unclipped")
	testing.expect(tst, pl.visible && !pl.has_non_aligned, "visible/aligned")
	testing.expect(tst, pl.radii == [4]f32{8, 8, 8, 8}, "radii recorded")

	// emission order: shadow -> erase -> own border -> child -> popup
	shadow_i, erase_i, own_i, child_i, popup_i := -1, -1, -1, -1, -1
	for i in 0..<len(cl.cmds) {
		c := cl.cmds[i]
		if c.tag != .Rect { continue }
		p := cl.rects[c.payload]
		switch {
		case c.blend == .Erase:
			erase_i = i
			testing.expect(tst, p.fill == r.Color{0, 0, 0, 1}, "hole fill is opaque black (coverage-only erase)")
		case p.shadow.a > 0 && p.shadow_blur > 0:
			shadow_i = i
		case c.rect == [4]f32{10, 10, 80, 80} && p.fill.a == 0 && p.border.a > 0:
			own_i = i
			testing.expect(tst, p.shadow.a == 0, "box own bg/border split has no shadow")
		case c.rect == [4]f32{10, 10, 20, 20}:
			child_i = i
		case c.rect == [4]f32{30, 30, 20, 20}:
			popup_i = i
		}
	}
	testing.expect(tst, shadow_i >= 0 && erase_i >= 0 && own_i >= 0 && child_i >= 0 && popup_i >= 0, "all split records emitted")
	testing.expect(tst, shadow_i < erase_i && erase_i < own_i && own_i < child_i && child_i < popup_i,
		"order shadow -> erase -> own -> child -> popup")

}

@(test)
test_subsurface_overlay_has_no_erase :: proc(tst: ^testing.T) {
	ctx := walk_ctx()
	defer destroy_context(&ctx)
	begin_frame(&ctx, Vec2{200, 120}, 1, 0)
	overlay(&ctx, Options{width = sizing_fixed(200), height = sizing_fixed(120)})
	column(&ctx, Options{width = sizing_fixed(60), height = sizing_fixed(60), bg = pack_srgb8(200, 0, 0, 255)})
	subsurface(&ctx, r.Subsurface_Id(9), Subsurface_Opts{layer = .Overlay})
	end(&ctx)
	end(&ctx)
	testing.expect(tst, end_frame(&ctx) == .None)
	testing.expect(tst, len(ctx.cmds.subsurfaces) == 1 && ctx.cmds.subsurfaces[0].layer == .Overlay, "overlay placement recorded")
	for c in ctx.cmds.cmds {
		testing.expect(tst, c.blend != .Erase, "overlay emits no hole-punch erase")
	}
}

@(test)
test_subsurface_clip_crop_and_offscreen :: proc(tst: ^testing.T) {
	ctx := walk_ctx()
	defer destroy_context(&ctx)
	begin_frame(&ctx, Vec2{200, 120}, 1, 0)
	row(&ctx, Options{width = sizing_fixed(200), height = sizing_fixed(120)})
	absolute(&ctx, Options{width = sizing_fixed(40), height = sizing_fixed(60), clip = .Local})
	// partially clipped card: content [-20,60) x [10,50), clip [0,40)
	column(&ctx, Options{width = sizing_fixed(80), height = sizing_fixed(40), fixed_pos = {-20, 10}})
	subsurface(&ctx, r.Subsurface_Id(11))
	end(&ctx)
	// off-screen sibling clipped away
	column(&ctx, Options{width = sizing_fixed(30), height = sizing_fixed(30), fixed_pos = {200, 0}})
	subsurface(&ctx, r.Subsurface_Id(12))
	end(&ctx)
	end(&ctx)
	end(&ctx)
	testing.expect(tst, end_frame(&ctx) == .None)
	testing.expect(tst, len(ctx.cmds.subsurfaces) == 2, "both placements recorded even when hidden")
	if len(ctx.cmds.subsurfaces) != 2 { return }
	p0 := ctx.cmds.subsurfaces[0]
	testing.expect(tst, p0.id == 11 && p0.visible, "partially clipped visible")
	testing.expect(tst, p0.content_rect == [4]f32{-20, 10, 80, 40}, "content rect keeps unclipped bounds")
	testing.expect(tst, p0.clip_rect == [4]f32{0, 10, 40, 40}, "clip rect cropped to ancestor clip")
	p1 := ctx.cmds.subsurfaces[1]
	testing.expect(tst, p1.id == 12 && !p1.visible, "scrolled-off subsurface visible=false")
	testing.expect(tst, p1.clip_rect[2] == 0, "empty clip rect")
}

@(test)
test_subsurface_window_clamp_and_non_aligned :: proc(tst: ^testing.T) {
	ctx := walk_ctx()
	defer destroy_context(&ctx)
	begin_frame(&ctx, Vec2{100, 100}, 1, 0)
	absolute(&ctx, Options{width = sizing_fixed(200), height = sizing_fixed(200)})
	column(&ctx, Options{width = sizing_fixed(80), height = sizing_fixed(80), fixed_pos = {60, 60}, rotation = 0.3})
	subsurface(&ctx, r.Subsurface_Id(21))
	end(&ctx)
	end(&ctx)
	testing.expect(tst, end_frame(&ctx) == .None)
	if len(ctx.cmds.subsurfaces) == 0 { testing.expect(tst, false, "placement emitted"); return }
	p := ctx.cmds.subsurfaces[0]
	testing.expect(tst, p.content_rect == [4]f32{60, 60, 80, 80}, "content rect unclamped")
	testing.expect(tst, p.clip_rect == [4]f32{60, 60, 40, 40}, "clip rect clamped to window bounds")
	testing.expect(tst, p.has_non_aligned, "rotation flags has_non_aligned")
}

@(test)
test_subsurface_rejects_invalid_and_duplicate :: proc(tst: ^testing.T) {
	ctx := walk_ctx()
	defer destroy_context(&ctx)
	// outside an open box
	begin_frame(&ctx, Vec2{100, 100}, 1, 0)
	subsurface(&ctx, r.Subsurface_Id(1))
	testing.expect(tst, end_frame(&ctx) != .None, "outside open box rejected")
	// zero id
	begin_frame(&ctx, Vec2{100, 100}, 1, 0)
	column(&ctx, Options{width = sizing_fixed(20), height = sizing_fixed(20)})
	subsurface(&ctx, r.INVALID_SUBSURFACE)
	end(&ctx)
	testing.expect(tst, end_frame(&ctx) != .None, "zero id rejected")
	// duplicate id within frame
	begin_frame(&ctx, Vec2{100, 100}, 1, 0)
	row(&ctx, Options{width = sizing_fixed(100), height = sizing_fixed(100)})
	column(&ctx, Options{width = sizing_fixed(20), height = sizing_fixed(20)})
	subsurface(&ctx, r.Subsurface_Id(5))
	end(&ctx)
	column(&ctx, Options{width = sizing_fixed(20), height = sizing_fixed(20)})
	subsurface(&ctx, r.Subsurface_Id(5))
	end(&ctx)
	end(&ctx)
	testing.expect(tst, end_frame(&ctx) == .Duplicate_Subsurface, "duplicate id rejected")
	testing.expect(tst, len(ctx.cmds.subsurfaces) == 1, "duplicate skipped")
}


@(test)
test_subsurface_fit_post_solve_same_frame :: proc(tst: ^testing.T) {
	ctx := walk_ctx()
	defer destroy_context(&ctx)
	begin_frame(&ctx, Vec2{200, 120}, 1, 0)
	// Filler parent; the fit box fills it then post-solve centers 100x100
	// to 120x120 at (40, 0) on the very first frame.
	overlay(&ctx, Options{width = sizing_fixed(200), height = sizing_fixed(120)})
	overlay(&ctx, Options{width = sizing_fill(), height = sizing_fill()})
	subsurface_fit(&ctx, r.Subsurface_Id(31), 100, 100, Subsurface_Opts{layer = .Overlay})
	end(&ctx)
	end(&ctx)
	testing.expect(tst, end_frame(&ctx) == .None)
	if len(ctx.cmds.subsurfaces) == 0 { testing.expect(tst, false, "placement emitted"); return }
	pl := ctx.cmds.subsurfaces[0]
	testing.expect(tst, pl.id == r.Subsurface_Id(31), "id")
	expect_rect := [4]f32{40, 0, 120, 120}
	rect_ok := true
	for i in 0..<4 {
		if abs(pl.content_rect[i] - expect_rect[i]) > 0.01 { rect_ok = false }
	}
	testing.expectf(tst, rect_ok, "aspect-fit rect centered inside parent: got %v", pl.content_rect)
	// Invalid natural size records a declaration error.
	begin_frame(&ctx, Vec2{200, 120}, 1, 0)
	overlay(&ctx, Options{width = sizing_fixed(200), height = sizing_fixed(120)})
	subsurface_fit(&ctx, r.Subsurface_Id(32), 0, 100)
	end(&ctx)
	testing.expect(tst, end_frame(&ctx) == .Layout_Contract, "non-positive natural size rejected")
}
