package render

import "core:testing"

approx :: proc(a, b, tol: f32) -> bool {
	d := a - b
	if d < 0 { d = -d }
	return d <= tol
}

@(test)
test_wire_sizes :: proc(t: ^testing.T) {
	// slice-1/3 freeze gate: the 32-byte record must never widen
	testing.expect(t, size_of(Cmd) == 32, "Cmd must be 32 bytes")
	testing.expect(t, size_of(Color) == 16, "Color is [4]f32")
	testing.expect(t, size_of(Glyph_Inst) == 44, "Glyph_Inst layout")
	testing.expect(t, size_of(Rect_Payload) == 80, "Rect_Payload layout")
	testing.expect(t, size_of(ClipEntry) == 48, "ClipEntry layout")
}

@(test)
test_cmdlist_custom_data_alignment_reset :: proc(t: ^testing.T) {
	cl: CmdList
	defer cmdlist_free(&cl)
	d0 := []u8{1, 2, 3}
	o0, l0 := cmdlist_push_custom_data(&cl, d0)
	testing.expect(t, o0 == 0 && l0 == 3, "first blob at offset 0")
	d1 := []u8{9, 9}
	o1, l1 := cmdlist_push_custom_data(&cl, d1)
	testing.expect(t, o1 == 256 && o1 % 256 == 0 && l1 == 2, "second blob 256-byte aligned")
	testing.expect(t, len(cl.custom_data) == 258)
	for i in 3..<256 {
		if cl.custom_data[i] != 0 { testing.expectf(t, false, "padding byte %d must be zero", i) }
	}
	testing.expect(t, cl.custom_data[o1] == 9 && cl.custom_data[o1+1] == 9)
	cap_before := cap(cl.custom_data)
	cmdlist_reset(&cl)
	testing.expect(t, len(cl.custom_data) == 0)
	o2, l2 := cmdlist_push_custom_data(&cl, []u8{7})
	testing.expect(t, o2 == 0 && l2 == 1, "reset restarts at aligned 0")
	testing.expect(t, cap(cl.custom_data) >= cap_before, "capacity retained across reset")
	// empty blob still returns an aligned offset and appends nothing
	o3, l3 := cmdlist_push_custom_data(&cl, nil)
	testing.expect(t, o3 == 256 && l3 == 0 && len(cl.custom_data) == 256)
}

@(test)
test_srgb_decode :: proc(t: ^testing.T) {
	testing.expect(t, approx(srgb_to_linear(0), 0, 1e-6))
	testing.expect(t, approx(srgb_to_linear(1), 1, 1e-6))
	// known vector: 0.5 sRGB -> 0.21404114 linear (IEC 61966-2-1 EOTF)
	testing.expect(t, approx(srgb_to_linear(0.5), 0.21404114, 1e-5), "sRGB 0.5 midpoint")
	// seam region 0.04045..0.099: piecewise linear below, power above
	testing.expect(t, approx(srgb_to_linear(0.04045), 0.04045 / 12.92, 1e-6))
	testing.expect(t, approx(srgb_to_linear(0.07), 0.00598106, 1e-5), "sRGB seam region")
	testing.expect(t, approx(srgb_to_linear(0.099), 0.00986833, 1e-5), "sRGB seam region high")
	// shoulder region
	testing.expect(t, approx(srgb_to_linear(0.04), 0.04 / 12.92, 1e-6))
	// negative encoded inputs clamp to zero; linear negatives clamp too
	testing.expect(t, srgb_to_linear(-0.5) == 0, "encoded negative clamps")
	testing.expect(t, linear_to_srgb(-0.5) == 0, "linear negative clamps")
	// monotonic across the whole range
	prev: f32 = -1
	for i in 0..=1000 {
		v := f32(i) / 1000.0
		l := srgb_to_linear(v)
		testing.expect(t, l >= prev, "srgb decode monotonic")
		prev = l
	}
	// round-trip across the whole range (<1e-5)
	for i in 0..=1000 {
		v := f32(i) / 1000.0
		rt := linear_to_srgb(srgb_to_linear(v))
		testing.expect(t, approx(rt, v, 1e-5), "srgb round-trip")
	}
	// packed decode: exact-zero stays zero (alpha bit-exact contract)
	testing.expect(t, packed_srgb(0) == Color{})
	red := packed_srgb(0xFF0000FF) // r=255,g=0,b=0,a=255 in pack layout
	testing.expect(t, approx(red.r, 1, 1e-6) && approx(red.a, 1, 1e-6))
	testing.expect(t, srgb8(255, 0, 0, 255) == packed_srgb(0xFF0000FF))
}

@(test)
test_cmdlist_emit_reset :: proc(t: ^testing.T) {
	cl: CmdList
	defer cmdlist_free(&cl)
	i0 := cmdlist_emit(&cl, Cmd{tag = .Rect, payload = 0})
	i1 := cmdlist_emit(&cl, Cmd{tag = .Text, clip_idx = 3})
	testing.expect(t, i0 == 0 && i1 == 1)
	testing.expect(t, len(cl.cmds) == 2)
	ci := cmdlist_push_clip(&cl, ClipEntry{kind = .Rect, rect = {0, 0, 100, 100}})
	testing.expect(t, ci == 0 && cl.clips[0].gen == 1)
	cmdlist_reset(&cl)
	testing.expect(t, len(cl.cmds) == 0 && len(cl.clips) == 0)
	testing.expect(t, len(cl.xforms) == 0)
	// capacity retained (steady-state zero-alloc contract): re-emit
	// after reset must not need the allocator again in the same sizes
	cap_after := cap(cl.cmds)
	cmdlist_emit(&cl, Cmd{tag = .Rect})
	testing.expect(t, cap(cl.cmds) >= cap_after)
}

@(test)
test_cmd_xform_packing :: proc(t: ^testing.T) {
	// identity by default; set/get round-trips across the 23-bit range
	c: Cmd
	testing.expect(t, cmd_xform_idx(&c) == NO_XFORM)
	for idx: i32 = 0; idx <= 4096; idx += 255 {
		c2 := Cmd{}
		cmd_set_xform(&c2, idx)
		testing.expect(t, cmd_xform_idx(&c2) == idx, "xform index round-trips")
	}
	{
		c2 := Cmd{}
		cmd_set_xform(&c2, 8388607)
		testing.expect(t, cmd_xform_idx(&c2) == 8388607, "xform index max round-trips")
	}
	// rotate_about: pivot fixed, quarter turn maps +x to +y (y-down)
	x := xform_rotate_about(10, 10, 1.5707963)
	px, py := xform_apply(x, 10, 10)
	testing.expect(t, approx(px, 10, 1e-4) && approx(py, 10, 1e-4), "pivot fixed under rotation")
	qx, qy := xform_apply(x, 20, 10)
	testing.expect(t, approx(qx, 10, 1e-4) && approx(qy, 20, 1e-4), "quarter turn y-down")
	// scale_about
	s := xform_scale_about(100, 50, 0.5)
	sx, sy := xform_apply(s, 100, 50)
	testing.expect(t, approx(sx, 100, 1e-6) && approx(sy, 50, 1e-6), "pivot fixed under scale")
}

@(test)
test_xform_compose :: proc(t: ^testing.T) {
	id := xform_identity()
	tr := xform_translate(10, 20)
	c := xform_compose(id, tr)
	testing.expect(t, c == tr)
	c2 := xform_compose(tr, id)
	testing.expect(t, c2 == tr)
	// compose(parent, child): child first, then parent
	parent := Xform{a = 2, b = 0, c = 0, d = 2, tx = 5, ty = 7}
	child := xform_translate(1, 2)
	got := xform_compose(parent, child)
	// child tx=1 -> scaled 2 -> +5 = 7 ; ty: 2*2+7 = 11
	testing.expect(t, approx(got.tx, 7, 1e-6) && approx(got.ty, 11, 1e-6))
	testing.expect(t, approx(got.a, 2, 1e-6) && approx(got.d, 2, 1e-6))
}

@(test)
test_cmdlist_append_rebases_all_tables :: proc(t: ^testing.T) {
	dst, src: CmdList
	defer cmdlist_free(&dst)
	defer cmdlist_free(&src)

	// Populate dst with one entry in every side table.
	_ = cmdlist_push_clip(&dst, ClipEntry{kind = .Rect, rect = {0, 0, 100, 100}})
	append(&dst.rects, Rect_Payload{fill = {1, 0, 0, 1}})
	append(&dst.glyphs, Glyph_Inst{glyph_index = 1})
	append(&dst.runs, Glyph_Run{inst_off = 0, inst_cnt = 1})
	append(&dst.images, Image_Payload{tex_idx = 1, tex_gen = 1})
	append(&dst.path_pts, Vec2_Like{1, 2})
	append(&dst.paths, Path_Payload{pts_off = 0, pts_cnt = 1})
	append(&dst.xforms, xform_translate(1, 1))
	append(&dst.grad_stops, Gradient_Stop{offset = 0})
	append(&dst.effects, Effect_Payload{kind = .Gradient, stop_off = 0, stop_cnt = 1})
	d0, l0 := cmdlist_push_custom_data(&dst, []u8{1, 2, 3})
	append(&dst.customs, Custom_Payload{shader_id = 1, data_off = d0, data_len = l0})
	c0 := Cmd{tag = .Rect, clip_idx = 0, payload = 0}
	cmd_set_xform(&c0, 0)
	cmdlist_emit(&dst, c0)

	// Populate src with entries referencing its own 0-based indices.
	append(&src.path_pts, Vec2_Like{10, 20}, Vec2_Like{30, 40})
	src_clip := cmdlist_push_clip(&src, ClipEntry{kind = .Path, path_off = 0, path_cnt = 2})
	append(&src.rects, Rect_Payload{fill = {0, 1, 0, 1}})
	append(&src.glyphs, Glyph_Inst{glyph_index = 7}, Glyph_Inst{glyph_index = 8})
	append(&src.runs, Glyph_Run{inst_off = 0, inst_cnt = 2})
	append(&src.images, Image_Payload{tex_idx = 5, tex_gen = 2})
	append(&src.paths, Path_Payload{pts_off = 0, pts_cnt = 2})
	append(&src.xforms, xform_translate(5, 6))
	append(&src.grad_stops, Gradient_Stop{offset = 0.5}, Gradient_Stop{offset = 1})
	append(&src.effects, Effect_Payload{kind = .Gradient, stop_off = 0, stop_cnt = 2})
	sd0, sl0 := cmdlist_push_custom_data(&src, []u8{0xAA, 0xBB})
	append(&src.customs, Custom_Payload{shader_id = 9, data_off = sd0, data_len = sl0})

	tags := [?]Cmd_Tag{.Rect, .Text, .Image, .Path, .Effect, .Custom}
	for tg in tags {
		cm := Cmd{tag = tg, clip_idx = src_clip, payload = 0}
		cmd_set_xform(&cm, 0)
		cmdlist_emit(&src, cm)
	}

	cmdlist_append(&dst, &src)

	testing.expect_value(t, len(dst.cmds), 7)
	testing.expect_value(t, len(dst.clips), 2)
	testing.expect(t, dst.clips[1].gen > dst.clips[0].gen, "clip gen strictly monotonic")
	testing.expect_value(t, dst.clips[1].path_off, i32(1))
	testing.expect_value(t, dst.clips[1].path_cnt, i32(2))
	testing.expect_value(t, dst.runs[1].inst_off, i32(1))
	testing.expect_value(t, dst.paths[1].pts_off, i32(1))
	testing.expect_value(t, dst.effects[1].stop_off, i32(1))
	testing.expect_value(t, dst.customs[1].data_off, i32(256))
	testing.expect(t, dst.customs[1].data_off % 256 == 0, "rebased custom_data 256-byte aligned")
	testing.expect_value(t, dst.custom_data[256], u8(0xAA))
	testing.expect_value(t, dst.custom_data[257], u8(0xBB))

	for i in 1 ..< 7 {
		cm := &dst.cmds[i]
		testing.expect_value(t, cm.clip_idx, i32(1))
		testing.expect_value(t, cm.payload, i32(1))
		testing.expect_value(t, cmd_xform_idx(cm), i32(1))
	}
}
