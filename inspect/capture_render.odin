package inspect

// On-demand capture-slot rasterization for remote/companion previews.
// Uses the target's own text atlas (glyph indices in captured CmdLists are
// target-local) and returns straight sRGB RGBA8 pixels.

import ui "chiib:ui"
import r "chiib:render"
import sh "chiib:shell"
import sw "chiib:backends/software"

capture_render_slot_rgba :: proc(
	fc: ^Frame_Capture,
	idx: int,
	shell: ^sh.Shell,
	max_side: i32 = 640,
	allocator := context.allocator,
) -> (rgba: []u8, tw, th: i32, ok: bool) {
	if fc == nil || shell == nil || idx < 0 || idx >= len(fc.slots) { return nil, 0, 0, false }
	dec: Decoded_Frame
	if !capture_decode_slot(fc, idx, &dec) { return nil, 0, 0, false }
	defer decoded_frame_destroy(&dec)

	src_w := f32(dec.avail.x)
	src_h := f32(dec.avail.y)
	if src_w <= 0 || src_h <= 0 {
		src_w = 800
		src_h = 600
	}
	ms := clamp(max_side > 0 ? max_side : 640, 64, 1024)
	if src_w >= src_h {
		tw = min(i32(src_w + 0.5), ms)
		th = max(i32(src_h * f32(tw) / src_w + 0.5), 1)
	} else {
		th = min(i32(src_h + 0.5), ms)
		tw = max(i32(src_w * f32(th) / src_h + 0.5), 1)
	}
	tw = max(tw, 2)
	th = max(th, 2)

	al := allocator
	be: sw.Backend
	sw.backend_init(&be, al)
	defer sw.backend_deinit(&be)
	pix := sw.pixmap_new(&be, tw, th)
	defer sw.pixmap_free(&pix, &be)

	scaled: r.CmdList
	defer r.cmdlist_free(&scaled)
	r.cmdlist_append(&scaled, &dec.cmds)
	sx := f32(tw) / src_w
	sy := f32(th) / src_h
	if abs(sx - 1.0) > 1e-3 || abs(sy - 1.0) > 1e-3 {
		scale_xf := r.Xform{a = sx, d = sy}
		for &cl in scaled.clips {
			cl.rect[0] *= sx; cl.rect[1] *= sy; cl.rect[2] *= sx; cl.rect[3] *= sy
			s_min := min(sx, sy)
			for k in 0 ..< 4 { cl.radii[k] *= s_min }
			if cl.kind == .Path && cl.path_cnt > 0 {
				p0 := int(cl.path_off)
				p1 := min(p0 + int(cl.path_cnt), len(scaled.path_pts))
				for pi := p0; pi < p1; pi += 1 {
					scaled.path_pts[pi].x *= sx
					scaled.path_pts[pi].y *= sy
				}
			}
		}
		for &xf in scaled.xforms { xf = r.xform_compose(scale_xf, xf) }
		scale_xf_idx := i32(len(scaled.xforms))
		append(&scaled.xforms, scale_xf)
		for &c in scaled.cmds {
			if r.cmd_xform_idx(&c) == r.NO_XFORM { r.cmd_set_xform(&c, scale_xf_idx) }
		}
	}

	sw.pixmap_clear(&pix, r.Color{0.03, 0.035, 0.05, 1.0})
	atlas := sw.Glyph_Atlas{
		alpha = shell.tcache.atlas_alpha,
		color = shell.tcache.atlas_color,
		w     = shell.tcache.atlas_w,
		h     = shell.tcache.atlas_h,
	}
	sw.render(&be, &pix, &scaled, atlas, nil, nil)

	n_px := int(tw) * int(th)
	rgba = make([]u8, n_px * 4, al)
	src := pix.px
	for i in 0 ..< n_px {
		pi := i * 4
		a := clamp(src[pi + 3], 0, 1)
		sr, sg, sb: f32
		if a > 1e-6 {
			inv_a := 1.0 / a
			sr = r.linear_to_srgb(clamp(src[pi + 0] * inv_a, 0, 1))
			sg = r.linear_to_srgb(clamp(src[pi + 1] * inv_a, 0, 1))
			sb = r.linear_to_srgb(clamp(src[pi + 2] * inv_a, 0, 1))
		}
		rgba[pi + 0] = u8(clamp(sr * 255.0 + 0.5, 0, 255))
		rgba[pi + 1] = u8(clamp(sg * 255.0 + 0.5, 0, 255))
		rgba[pi + 2] = u8(clamp(sb * 255.0 + 0.5, 0, 255))
		rgba[pi + 3] = u8(clamp(a * 255.0 + 0.5, 0, 255))
	}
	return rgba, tw, th, true
}
