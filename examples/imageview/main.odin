package main

// imageview — image pipeline showcase exercising two generated textures
// through conversion, mip-chain generation, and GPU upload:
//   left:  RGBA8 sRGB checker (smooth downscaling without shimmer)
//   right: RGBA16F P3 gradient with HDR values > 1.0 (tone-mapped to SDR)

import "core:fmt"
import "core:os"
import ui "chiib:ui"
import sh "chiib:shell"
import vk_backend "chiib:backends/vulkan"
import img "chiib:images"

State :: struct {
	tex_a: vk_backend.Tex_Handle,
	tex_b: vk_backend.Tex_Handle,
}

build :: proc(ctx: ^ui.Context, state_raw: rawptr) {
	st := cast(^State)state_raw
	root := ui.key_from(0, "imageview")
	if ui.row_scope(ctx, ui.Options{key = root, width = ui.fill(), height = ui.fill(), bg = ui.rgb(24, 24, 28), pad = ui.pad_all(ui.dp(ctx, 8)), gap = ui.dp(ctx, 8)}) {
		ui.texture(ctx, ui.Options{key = ui.key_from(root, "left"), width = ui.fill(), height = ui.fill()}, st.tex_a.idx, st.tex_a.gen, 256, 256)
		ui.texture(ctx, ui.Options{key = ui.key_from(root, "right"), width = ui.fill(), height = ui.fill()}, st.tex_b.idx, st.tex_b.gen, 256, 256)
	}
}

make_checker :: proc(allocator := context.allocator) -> (img.Tex_Desc, img.Tex_Error) {
	px := make([]u8, 256 * 256 * 4, allocator)
	for y in 0..<256 {
		for x in 0..<256 {
			i := (y * 256 + x) * 4
			if ((x / 16) + (y / 16)) % 2 == 0 {
				px[i], px[i+1], px[i+2], px[i+3] = 220, 60, 40, 255
			} else {
				px[i], px[i+1], px[i+2], px[i+3] = 40, 80, 220, 255
			}
		}
	}
	return img.Tex_Desc{format = .Rgba8_Srgb, primaries = .Bt709, trc = .Srgb, w = 256, h = 256, pixels = px}, .None
}

make_hdr_gradient :: proc(allocator := context.allocator) -> (img.Tex_Desc, img.Tex_Error) {
	// RGBA16F linear-light P3: horizontal gradient 0..4.0 (HDR > 1)
	px := make([]u8, 256 * 256 * 8, allocator)
	for y in 0..<256 {
		for x in 0..<256 {
			i := (y * 256 + x) * 8
			fx := f32(x) / 255.0
			vals := [4]f32{fx * 4.0, fx * fx * 2.0, 0.25, 1.0}
			for c in 0..<4 {
				h := img.f32_to_half(vals[c])
				px[i + c*2] = u8(h)
				px[i + c*2 + 1] = u8(h >> 8)
			}
		}
	}
	return img.Tex_Desc{format = .Rgba16_Float, primaries = .P3, trc = .Linear, w = 256, h = 256, pixels = px}, .None
}

main :: proc() {
	font_path := "" // empty = shell default resolution (candidates, then embedded)
	if env := os.get_env_alloc("CHIIB_FONT", context.allocator); env != "" {
		font_path = env
	}
	pref, ok_pref := sh.backend_from_args(os.args)
	if !ok_pref {
		fmt.eprintln("imageview: invalid --backend (expected auto|vulkan|software)")
		os.exit(1)
	}
	s: sh.Shell
	if err := sh.shell_init_with_config(&s, context.allocator, font_path, sh.Shell_Config{backend = pref}); err != .None {
		fmt.eprintf("imageview: shell init failed (%v)\n", err)
		os.exit(1)
	}
	defer sh.shell_deinit(&s)
	if err := sh.open_window(&s, "chiib imageview", "chiib-imageview", 560, 320); err != .None {
		fmt.eprintf("imageview: window failed (%v)\n", err)
		os.exit(1)
	}
	st: State
	da, ea := make_checker()
	if ea != .None { fmt.eprintln("imageview: checker failed"); os.exit(1) }
	defer delete(da.pixels)
	db, eb := make_hdr_gradient()
	if eb != .None { fmt.eprintln("imageview: gradient failed"); os.exit(1) }
	defer delete(db.pixels)
	ha, ra := sh.shell_texture_register(&s, da)
	hb, rb := sh.shell_texture_register(&s, db)
	if ra != .None || rb != .None {
		fmt.eprintf("imageview: register failed (%v / %v)\n", ra, rb)
		os.exit(1)
	}
	st.tex_a = ha
	st.tex_b = hb
	defer sh.shell_texture_unregister(&s, ha)
	defer sh.shell_texture_unregister(&s, hb)
	if err := sh.run(&s, build, &st); err != .None {
		fmt.eprintf("imageview: run failed (%v)\n", err)
		os.exit(1)
	}
}
