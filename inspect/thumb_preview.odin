package inspect

// True-image frame thumbnail rasterizer and mipmapped GPU texture cache.
// Renders captured app CmdLists via `shell.shell_rasterize_cmds_rgba` into a
// full-mip GPU texture registered through Shell (`shell_texture_register`
// builds a linear-space mipmap chain so thumbnails stay crisp at every panel
// width with zero minification aliasing and zero Vulkan readback stalls).

import "core:mem"
import ui "chiib:ui"
import r "chiib:render"
import img "chiib:images"
import sh "chiib:shell"

// Thumb_Preview_Cache owns the reusable offscreen rasterizer and single
// mipmapped GPU texture for the Capture tab's live thumbnail preview.
Thumb_Preview_Cache :: struct {
	allocator:          mem.Allocator,
	rast:               sh.Cmd_Rasterizer,
	srgb8_buf:          [dynamic]u8,
	tex:                sh.Tex_Handle,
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
	sh.cmd_rasterizer_destroy(&tc.rast)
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
	if !sh.shell_has_renderer(s) {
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

	if tc.rast.allocator.procedure == nil {
		tc.rast.allocator = tc.allocator.procedure != nil ? tc.allocator : context.allocator
	}
	if !sh.shell_rasterize_cmds_rgba(s, &tc.rast, cmds, src_w, src_h, tw, th, &tc.srgb8_buf) {
		return {}, 0, 0, false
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
		pixels = tc.srgb8_buf[:],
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
