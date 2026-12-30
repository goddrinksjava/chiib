package inspect

// On-demand capture-slot rasterization for remote/companion previews.
// Uses the target's own text atlas (glyph indices in captured CmdLists are
// target-local) via `shell.shell_rasterize_cmds_rgba_alloc` and returns
// straight sRGB RGBA8 pixels.

import sh "chiib:shell"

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

	rgba, ok = sh.shell_rasterize_cmds_rgba_alloc(shell, &dec.cmds, src_w, src_h, tw, th, allocator)
	if !ok { return nil, 0, 0, false }
	return rgba, tw, th, true
}
