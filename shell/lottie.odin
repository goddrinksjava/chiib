package shell

// Shell-owned streaming Lottie player helper. Rasterizes frames through
// images.lottie_rasterize_into, converts premultiplied sRGB RGBA8 to linear
// RGBA16F in-place, and updates a single streaming texture with zero
// steady-state heap allocations.

import "core:math"
import "core:mem"
import ui "chiib:ui"
import img "chiib:images"
import vk_backend "chiib:backends/vulkan"
import r "chiib:render"

// Lottie_Player holds playback state and reusable streaming buffers for one
// animated Lottie instance. Zero-value-valid once `anim` is assigned; call
// `lottie_player_destroy` before shell teardown to release the streaming
// texture and scratch buffers.
Lottie_Player :: struct {
	anim:             ^img.Lottie, // borrowed; caller owns lifetime
	playing:          bool,
	loop:             bool,
	speed:            f32,         // 0 defaults to 1.0
	elapsed_s:        f32,

	// Internal streaming texture and scratch buffers (lazily allocated).
	tex:              vk_backend.Tex_Handle,
	w_px:             i32,
	h_px:             i32,
	last_anim_id:     u64,
	last_frame_quant: i32,
	rgba8_buf:        []byte,
	rgba16f_buf:      []byte,
	allocator:        mem.Allocator,
}

// lottie_player_init initializes a Lottie_Player for `anim` with playing=true,
// loop=true, speed=1.0.
lottie_player_init :: proc(anim: ^img.Lottie, playing := true, loop := true, speed: f32 = 1.0) -> Lottie_Player {
	return Lottie_Player{
		anim = anim,
		playing = playing,
		loop = loop,
		speed = speed,
		last_frame_quant = -1,
	}
}

// lottie_player_destroy releases the player's streaming texture and scratch
// buffers. Does not destroy `player.anim`. Nil-safe and idempotent.
lottie_player_destroy :: proc(player: ^Lottie_Player, sh: ^Shell) {
	if player == nil { return }
	if player.tex.gen != 0 && sh != nil {
		shell_texture_unregister(sh, player.tex)
	}
	player.tex = {}
	alloc := player.allocator
	if alloc.procedure == nil { alloc = context.allocator }
	if player.rgba8_buf != nil {
		delete(player.rgba8_buf, alloc)
		player.rgba8_buf = nil
	}
	if player.rgba16f_buf != nil {
		delete(player.rgba16f_buf, alloc)
		player.rgba16f_buf = nil
	}
	player.w_px = 0
	player.h_px = 0
	player.last_anim_id = 0
	player.last_frame_quant = -1
	player.allocator = {}
}

// shell_lottie advances `player` by `ui.dt_ms(ctx)` when playing, rasterizes
// and uploads the current frame to a streaming texture only when the quantized
// frame or physical size changes, schedules the next frame while playing, and
// declares the textured UI box at `w_logical` x `h_logical`.
shell_lottie :: proc(
	ctx: ^ui.Context,
	sh: ^Shell,
	player: ^Lottie_Player,
	w_logical, h_logical: f32,
	opts: ui.Options = {},
) -> (idx: i32, err: img.Lottie_Error) {
	if ctx == nil || sh == nil || player == nil || player.anim == nil ||
	   player.anim.id == 0 || player.anim.handle == nil {
		return -1, .Parse_Failed
	}

	scale := ctx.scale
	if !(scale > 0) { scale = 1 }
	w_px := i32(math.round(w_logical * scale))
	h_px := i32(math.round(h_logical * scale))
	if w_px < 1 { w_px = 1 }
	if h_px < 1 { h_px = 1 }

	info := img.lottie_info(player.anim)
	if player.playing && info.duration_s > 0 {
		speed := player.speed
		if speed == 0 { speed = 1.0 }
		dt_s := f32(ui.dt_ms(ctx)) / 1000.0
		if dt_s > 0 {
			player.elapsed_s += dt_s * speed
		}
		if !player.loop {
			if speed > 0 && player.elapsed_s >= info.duration_s {
				player.elapsed_s = info.duration_s
				player.playing = false
			} else if speed < 0 && player.elapsed_s <= 0 {
				player.elapsed_s = 0
				player.playing = false
			}
		}
		if player.playing {
			ui.wake_next_frame(ctx)
		}
	}

	// Ensure streaming texture and scratch buffers match physical size.
	if player.tex.gen == 0 || player.w_px != w_px || player.h_px != h_px {
		alloc := sh.allocator
		if alloc.procedure == nil { alloc = context.allocator }
		if player.allocator.procedure == nil { player.allocator = alloc }

		new_tex, terr := shell_texture_create_streaming(sh, w_px, h_px)
		if terr != .None {
			return -1, lottie_error_from_tex(terr)
		}
		need8 := int(w_px) * int(h_px) * 4
		need16 := int(w_px) * int(h_px) * 8
		buf8 := make([]byte, need8, player.allocator)
		buf16 := make([]byte, need16, player.allocator)
		if buf8 == nil || buf16 == nil {
			if buf8 != nil { delete(buf8, player.allocator) }
			if buf16 != nil { delete(buf16, player.allocator) }
			shell_texture_unregister(sh, new_tex)
			return -1, .Alloc_Failed
		}

		if player.tex.gen != 0 {
			shell_texture_unregister(sh, player.tex)
		}
		if player.rgba8_buf != nil { delete(player.rgba8_buf, player.allocator) }
		if player.rgba16f_buf != nil { delete(player.rgba16f_buf, player.allocator) }

		player.tex = new_tex
		player.rgba8_buf = buf8
		player.rgba16f_buf = buf16
		player.w_px = w_px
		player.h_px = h_px
		player.last_frame_quant = -1
	}

	frame := img.lottie_frame_for_time(info, player.elapsed_s, player.loop)
	frame_quant := i32(math.round(frame * 100.0))

	if frame_quant != player.last_frame_quant || player.last_anim_id != player.anim.id {
		_, rerr := img.lottie_rasterize_into(player.anim, frame, w_px, h_px, player.rgba8_buf)
		if rerr != .None { return -1, rerr }
		cerr := img.convert_rgba8_srgb_premul_to_linear_into(player.rgba8_buf, player.rgba16f_buf, w_px, h_px)
		if cerr != .None { return -1, lottie_error_from_tex(cerr) }
		uerr := shell_texture_update_linear(sh, player.tex, player.rgba16f_buf)
		if uerr != .None { return -1, lottie_error_from_tex(uerr) }
		player.last_frame_quant = frame_quant
		player.last_anim_id = player.anim.id
	}

	params := ui.Texture_Params{
		tint = r.Color{1, 1, 1, 1},
		fit = .Fit,
		filter = .Linear,
		address = .Clamp_To_Edge,
	}
	o := opts
	o.width = ui.sizing_fixed(ui.Px(w_px))
	o.height = ui.sizing_fixed(ui.Px(h_px))
	return ui.texture(ctx, o, player.tex.idx, player.tex.gen, ui.Px(w_px), ui.Px(h_px), params), .None
}

@(private = "file")
lottie_error_from_tex :: proc(e: img.Tex_Error) -> img.Lottie_Error {
	switch e {
	case .None: return .None
	case .Alloc_Failed: return .Alloc_Failed
	case .Unsupported: return .Unsupported
	case .Too_Large, .Bad_Desc: return .Size
	case .Decode_Failed: return .Parse_Failed
	}
	return .Parse_Failed
}
