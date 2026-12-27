package inspect

// True-image frame thumbnail rasterizer and mipmapped GPU texture cache.
// Renders captured app CmdLists via chiib:backends/software into a full-mip
// GPU texture registered through Shell (`shell_texture_register` builds a
// linear-space mipmap chain so thumbnails stay crisp at every panel width
// with zero minification aliasing and zero Vulkan readback stalls).

import "core:mem"
import "core:slice"
import ui "chiib:ui"
import r "chiib:render"
import img "chiib:images"
import sh "chiib:shell"
import sw "chiib:backends/software"
import vk_backend "chiib:backends/vulkan"

// Thumb_Preview_Cache owns the reusable CPU rasterizer, scaled CmdList scratch,
// and single mipmapped GPU texture for the Capture tab's live thumbnail preview.
Thumb_Preview_Cache :: struct {
	allocator:          mem.Allocator,
	sw_be:              sw.Backend,
	sw_inited:          bool,
	pix:                sw.Pixmap,
	scaled_cmds:        r.CmdList,
	srgb8_buf:          [dynamic]u8,
	tex:                vk_backend.Tex_Handle,
	tex_valid:          bool,
	tex_w, tex_h:       i32,
	rendered_frame_seq: u64,
	has_rendered:       bool,
}

thumb_preview_destroy :: proc(tc: ^Thumb_Preview_Cache, s: ^sh.Shell) {
	if tc == nil { return }
	if tc.tex_valid && s != nil {
		sh.shell_texture_unregister(s, tc.tex)
	}
	tc.tex = {}
	tc.tex_valid = false
	if tc.sw_inited {
		sw.pixmap_free(&tc.pix, &tc.sw_be)
		sw.backend_deinit(&tc.sw_be)
		tc.sw_inited = false
	}
	r.cmdlist_free(&tc.scaled_cmds)
	delete(tc.srgb8_buf)
	tc^ = {}
}

thumb_preview_invalidate :: proc(tc: ^Thumb_Preview_Cache) {
	if tc == nil { return }
	tc.has_rendered = false
	tc.rendered_frame_seq = 0
}

// thumb_preview_ensure rasterizes `cmds` (authored at `src_w × src_h`) into a
// crisp mipmapped GPU texture (up to `max_side_px`, preserving aspect ratio)
// and caches it by `frame_seq`. Returns (tex_id, tw, th, ok).
thumb_preview_ensure :: proc(
	tc: ^Thumb_Preview_Cache,
	s: ^sh.Shell,
	cmds: ^r.CmdList,
	frame_seq: u64,
	src_w, src_h: f32,
	max_side_px: i32 = 1024,
) -> (tex_id: ui.Texture_Id, tw: i32, th: i32, ok: bool) {
	if tc == nil || s == nil || cmds == nil || src_w <= 0 || src_h <= 0 || len(cmds.cmds) == 0 {
		return {}, 0, 0, false
	}
	// Headless tests may pass a zero-initialized Shell with no active backend device.
	if s.active_backend != .Software && s.backend.device == nil {
		return {}, 0, 0, false
	}

	ms := clamp(max_side_px > 0 ? max_side_px : 1920, 128, 2048)
	if src_w >= src_h {
		tw = min(i32(src_w + 0.5), ms)
		th = max(i32(src_h * f32(tw) / src_w + 0.5), 1)
	} else {
		th = min(i32(src_h + 0.5), ms)
		tw = max(i32(src_w * f32(th) / src_h + 0.5), 1)
	}
	tw = max(tw, 2)
	th = max(th, 2)

	if tc.has_rendered && tc.tex_valid && tc.rendered_frame_seq == frame_seq && tc.tex_w == tw && tc.tex_h == th {
		return ui.Texture_Id{idx = tc.tex.idx, gen = tc.tex.gen}, tc.tex_w, tc.tex_h, true
	}

	al := tc.allocator
	if al.procedure == nil { al = context.allocator }
	if !tc.sw_inited {
		sw.backend_init(&tc.sw_be, al)
		tc.sw_inited = true
	}
	if tc.pix.w != tw || tc.pix.h != th {
		sw.pixmap_free(&tc.pix, &tc.sw_be)
		tc.pix = sw.pixmap_new(&tc.sw_be, tw, th)
	}

	// Rasterize at (tw, th) (1:1 native when window <= max_side_px; scaled when larger).
	r.cmdlist_reset(&tc.scaled_cmds)
	r.cmdlist_append(&tc.scaled_cmds, cmds)

	sx := f32(tw) / src_w
	sy := f32(th) / src_h
	need_scale := abs(sx - 1.0) > 1e-3 || abs(sy - 1.0) > 1e-3
	if need_scale {
		scale_xf := r.Xform{a = sx, d = sy}
		for &cl in tc.scaled_cmds.clips {
			cl.rect[0] *= sx
			cl.rect[1] *= sy
			cl.rect[2] *= sx
			cl.rect[3] *= sy
			s_min := min(sx, sy)
			for k in 0 ..< 4 { cl.radii[k] *= s_min }
			if cl.kind == .Path && cl.path_cnt > 0 {
				p0 := int(cl.path_off)
				p1 := min(p0 + int(cl.path_cnt), len(tc.scaled_cmds.path_pts))
				for pi := p0; pi < p1; pi += 1 {
					tc.scaled_cmds.path_pts[pi].x *= sx
					tc.scaled_cmds.path_pts[pi].y *= sy
				}
			}
		}
		for &xf in tc.scaled_cmds.xforms {
			xf = r.xform_compose(scale_xf, xf)
		}
		scale_xf_idx := i32(len(tc.scaled_cmds.xforms))
		append(&tc.scaled_cmds.xforms, scale_xf)
		for &c in tc.scaled_cmds.cmds {
			if r.cmd_xform_idx(&c) == r.NO_XFORM {
				r.cmd_set_xform(&c, scale_xf_idx)
			}
		}
	}

	sw.pixmap_clear(&tc.pix, r.Color{0.03, 0.035, 0.05, 1.0})
	atlas := sw.Glyph_Atlas{
		alpha = s.tcache.atlas_alpha,
		color = s.tcache.atlas_color,
		w     = s.tcache.atlas_w,
		h     = s.tcache.atlas_h,
	}
	sw.render(&tc.sw_be, &tc.pix, &tc.scaled_cmds, atlas, nil, nil)

	// Encode premultiplied linear f32 -> straight sRGB RGBA8 so shell_texture_register
	// builds a full linear-space GPU mipmap chain (crisp trilinear minification at any size).
	n_px := int(tw) * int(th)
	resize(&tc.srgb8_buf, n_px * 4)
	src := tc.pix.px
	dst := tc.srgb8_buf[:]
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
		dst[pi + 0] = u8(clamp(sr * 255.0 + 0.5, 0, 255))
		dst[pi + 1] = u8(clamp(sg * 255.0 + 0.5, 0, 255))
		dst[pi + 2] = u8(clamp(sb * 255.0 + 0.5, 0, 255))
		dst[pi + 3] = u8(clamp(a * 255.0 + 0.5, 0, 255))
	}

	if tc.tex_valid {
		sh.shell_texture_unregister(s, tc.tex)
		tc.tex = {}
		tc.tex_valid = false
	}
	h, err := sh.shell_texture_register(s, img.Tex_Desc{
		format = .Rgba8_Srgb,
		w      = tw,
		h      = th,
		pixels = dst,
	})
	if err != .None { return {}, 0, 0, false }
	tc.tex = h
	tc.tex_valid = true
	tc.tex_w = tw
	tc.tex_h = th
	tc.rendered_frame_seq = frame_seq
	tc.has_rendered = true
	return ui.Texture_Id{idx = tc.tex.idx, gen = tc.tex.gen}, tc.tex_w, tc.tex_h, true
}
