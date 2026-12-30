package shell

// Offscreen CPU rasterization of a `render.CmdList` using a Shell's glyph
// atlas (for inspector thumbnails and remote frame previews). Keeps callers
// decoupled from concrete rendering backends (`backends/software`,
// `backends/vulkan`).

import "core:mem"
import r "chiib:render"
import sw "chiib:backends/software"
import vk_backend "chiib:backends/vulkan"

// Tex_Handle aliases the active backend's registered texture handle so callers
// using `shell_texture_register` / `shell_texture_unregister` do not import a
// concrete backend package.
Tex_Handle :: vk_backend.Tex_Handle

// shell_has_renderer reports whether `s` has an initialized rendering backend
// (Vulkan device or CPU software backend) capable of registering textures.
shell_has_renderer :: proc(s: ^Shell) -> bool {
	if s == nil { return false }
	return s.active_backend == .Software || s.backend.device != nil
}

// Cmd_Rasterizer owns reusable CPU rasterizer scratch buffers for repeated
// offscreen `render.CmdList` snapshots (e.g. inspector capture thumbnails).
Cmd_Rasterizer :: struct {
	allocator:   mem.Allocator,
	sw_be:       sw.Backend,
	sw_inited:   bool,
	pix:         sw.Pixmap,
	scaled_cmds: r.CmdList,
}

// cmd_rasterizer_destroy frees all buffers owned by `rast`.
cmd_rasterizer_destroy :: proc(rast: ^Cmd_Rasterizer) {
	if rast == nil { return }
	if rast.sw_inited {
		sw.pixmap_free(&rast.pix, &rast.sw_be)
		sw.backend_deinit(&rast.sw_be)
		rast.sw_inited = false
	}
	r.cmdlist_free(&rast.scaled_cmds)
	rast^ = {}
}

// shell_rasterize_cmds_rgba rasterizes `cmds` (authored at `src_w × src_h`)
// into `dst` (resized to `tw * th * 4` straight sRGB RGBA8 bytes) using `s`'s
// glyph atlas and the reusable scratch state in `rast`.
shell_rasterize_cmds_rgba :: proc(
	s: ^Shell,
	rast: ^Cmd_Rasterizer,
	cmds: ^r.CmdList,
	src_w, src_h: f32,
	tw, th: i32,
	dst: ^[dynamic]u8,
	clear_color := r.Color{0.03, 0.035, 0.05, 1.0},
) -> bool {
	if s == nil || rast == nil || cmds == nil || dst == nil || src_w <= 0 || src_h <= 0 || tw <= 0 || th <= 0 {
		return false
	}
	al := rast.allocator
	if al.procedure == nil { al = context.allocator }
	if !rast.sw_inited {
		sw.backend_init(&rast.sw_be, al)
		rast.sw_inited = true
	}
	if rast.pix.w != tw || rast.pix.h != th {
		sw.pixmap_free(&rast.pix, &rast.sw_be)
		rast.pix = sw.pixmap_new(&rast.sw_be, tw, th)
	}

	r.cmdlist_reset(&rast.scaled_cmds)
	r.cmdlist_append(&rast.scaled_cmds, cmds)

	sx := f32(tw) / src_w
	sy := f32(th) / src_h
	if abs(sx - 1.0) > 1e-3 || abs(sy - 1.0) > 1e-3 {
		scale_xf := r.Xform{a = sx, d = sy}
		for &cl in rast.scaled_cmds.clips {
			cl.rect[0] *= sx
			cl.rect[1] *= sy
			cl.rect[2] *= sx
			cl.rect[3] *= sy
			s_min := min(sx, sy)
			for k in 0 ..< 4 { cl.radii[k] *= s_min }
			if cl.kind == .Path && cl.path_cnt > 0 {
				p0 := int(cl.path_off)
				p1 := min(p0 + int(cl.path_cnt), len(rast.scaled_cmds.path_pts))
				for pi := p0; pi < p1; pi += 1 {
					rast.scaled_cmds.path_pts[pi].x *= sx
					rast.scaled_cmds.path_pts[pi].y *= sy
				}
			}
		}
		for &xf in rast.scaled_cmds.xforms {
			xf = r.xform_compose(scale_xf, xf)
		}
		scale_xf_idx := i32(len(rast.scaled_cmds.xforms))
		append(&rast.scaled_cmds.xforms, scale_xf)
		for &c in rast.scaled_cmds.cmds {
			if r.cmd_xform_idx(&c) == r.NO_XFORM {
				r.cmd_set_xform(&c, scale_xf_idx)
			}
		}
	}

	sw.pixmap_clear(&rast.pix, clear_color)
	atlas := sw.Glyph_Atlas{
		alpha = s.tcache.atlas_alpha,
		color = s.tcache.atlas_color,
		w     = s.tcache.atlas_w,
		h     = s.tcache.atlas_h,
	}
	sw.render(&rast.sw_be, &rast.pix, &rast.scaled_cmds, atlas, nil, nil)

	n_px := int(tw) * int(th)
	resize(dst, n_px * 4)
	src := rast.pix.px
	out := dst[:]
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
		out[pi + 0] = u8(clamp(sr * 255.0 + 0.5, 0, 255))
		out[pi + 1] = u8(clamp(sg * 255.0 + 0.5, 0, 255))
		out[pi + 2] = u8(clamp(sb * 255.0 + 0.5, 0, 255))
		out[pi + 3] = u8(clamp(a * 255.0 + 0.5, 0, 255))
	}
	return true
}

// shell_rasterize_cmds_rgba_alloc performs a one-shot offscreen rasterization
// of `cmds` and returns a caller-owned sRGB RGBA8 slice allocated with `allocator`.
shell_rasterize_cmds_rgba_alloc :: proc(
	s: ^Shell,
	cmds: ^r.CmdList,
	src_w, src_h: f32,
	tw, th: i32,
	allocator := context.allocator,
) -> (rgba: []u8, ok: bool) {
	rast := Cmd_Rasterizer{allocator = allocator}
	defer cmd_rasterizer_destroy(&rast)
	buf := make([dynamic]u8, 0, int(tw) * int(th) * 4, allocator)
	if !shell_rasterize_cmds_rgba(s, &rast, cmds, src_w, src_h, tw, th, &buf) {
		delete(buf)
		return nil, false
	}
	return buf[:], true
}
