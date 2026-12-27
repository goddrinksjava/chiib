package main

// svg_demo — vector pipeline example exercising the ThorVG static shim
// (SVG + Lottie), per-physical-size rasterization, Mask + draw-time tint and
// Color modes, shell-owned lazy Svg_Cache, streaming Lottie_Player, and cache
// trimming.

import "core:fmt"
import "core:os"
import ui "chiib:ui"
import r "chiib:render"
import img "chiib:images"
import sh "chiib:shell"

ICON_MASK_SVG :: #load("assets/icon_mask.svg", []u8)
ICON_COLOR_SVG :: #load("assets/icon_color.svg", []u8)

// Minimal pulsing + rotating Lottie JSON animation (64x64, 60 frames @ 30fps = 2s).
DEMO_LOTTIE_JSON :: `{"v":"5.7.4","fr":30,"ip":0,"op":60,"w":64,"h":64,"nm":"pulse","ddd":0,"assets":[],"layers":[{"ddd":0,"ind":1,"ty":4,"nm":"orb","sr":1,"ks":{"o":{"a":0,"k":100},"r":{"a":1,"k":[{"t":0,"s":[0],"e":[360]},{"t":60,"s":[360]}]},"p":{"a":0,"k":[32,32,0]},"a":{"a":0,"k":[0,0,0]},"s":{"a":1,"k":[{"t":0,"s":[75,75,100],"e":[110,110,100]},{"t":30,"s":[110,110,100],"e":[75,75,100]},{"t":60,"s":[75,75,100]}]}},"ao":0,"shapes":[{"ty":"rc","d":1,"s":{"a":0,"k":[32,32]},"p":{"a":0,"k":[0,0]},"r":{"a":0,"k":8},"nm":"rect"},{"ty":"fl","c":{"a":0,"k":[0.38,0.65,0.98,1]},"o":{"a":0,"k":100},"r":1,"nm":"fill"}],"ip":0,"op":60,"st":0},{"ddd":0,"ind":2,"ty":4,"nm":"dot","sr":1,"ks":{"o":{"a":0,"k":100},"r":{"a":0,"k":0},"p":{"a":1,"k":[{"t":0,"s":[16,32,0],"e":[48,32,0]},{"t":30,"s":[48,32,0],"e":[16,32,0]},{"t":60,"s":[16,32,0]}]},"a":{"a":0,"k":[0,0,0]},"s":{"a":0,"k":[100,100,100]}},"ao":0,"shapes":[{"ty":"el","d":1,"s":{"a":0,"k":[12,12]},"p":{"a":0,"k":[0,0]},"nm":"circle"},{"ty":"fl","c":{"a":0,"k":[0.96,0.45,0.71,1]},"o":{"a":0,"k":100},"r":1,"nm":"fill"}],"ip":0,"op":60,"st":0}]}`

State :: struct {
	shell:              ^sh.Shell,
	mask_svg:           img.Svg,
	color_svg:          img.Svg,
	lottie:             img.Lottie,
	lottie_player:      sh.Lottie_Player,
	orig_after_present: proc(s: ^sh.Shell, entry: ^sh.Window_Entry),
	show_extras:        bool,
	trim_requested:     bool,
	trim_count:         int,
	last_trim_evicted:  int,
	last_error:         img.Svg_Error,
	status_buf:         [256]byte,
}

@(private = "file")
g_demo: ^State

@(private = "file")
svg_demo_after_present :: proc(s: ^sh.Shell, entry: ^sh.Window_Entry) {
	st := g_demo
	if st != nil && st.orig_after_present != nil {
		st.orig_after_present(s, entry)
	}
	if st == nil || !st.trim_requested { return }
	st.trim_requested = false
	before := len(s.svg_cache.entries)
	sh.shell_trim_caches(s)
	after := len(s.svg_cache.entries)
	st.last_trim_evicted = before - after
	st.trim_count += 1
	// Redraw: the next frame re-creates any evicted icon on demand.
	ui.wake_next_frame(&s.ctx)
}

@(private = "file")
draw_svg :: proc(
	ctx: ^ui.Context,
	st: ^State,
	svg: ^img.Svg,
	w_logical, h_logical: f32,
	paint: sh.Svg_Paint,
	key: u64,
) {
	_, err := sh.shell_svg(ctx, st.shell, svg, w_logical, h_logical, paint, ui.Options{key = key})
	if err != .None { st.last_error = err }
}

@(private = "file")
section_label :: proc(ctx: ^ui.Context, text: string) {
	ui.label(ctx, text, ui.Options{
		font_size = ui.dp(ctx, 13),
		text_color = ui.rgb(174, 184, 204),
	})
}

build :: proc(ctx: ^ui.Context, state_raw: rawptr) {
	st := cast(^State)state_raw
	st.last_error = .None

	root := ui.key_from(0, "svg_demo")
	trim_key := ui.key_from(root, "trim")
	extras_key := ui.key_from(root, "extras_toggle")
	lottie_toggle_key := ui.key_from(root, "lottie_toggle")
	trim_clicked := ui.signal(ctx, trim_key).left_clicked
	extras_clicked := ui.signal(ctx, extras_key).left_clicked
	lottie_clicked := ui.signal(ctx, lottie_toggle_key).left_clicked
	if trim_clicked {
		st.trim_requested = true
	}
	if extras_clicked {
		st.show_extras = !st.show_extras
	}
	if lottie_clicked {
		st.lottie_player.playing = !st.lottie_player.playing
	}

	if ui.column_scope(ctx, ui.Options{
		key = root,
		width = ui.fill(),
		height = ui.fill(),
		bg = ui.rgb(22, 24, 31),
		pad = ui.pad_all(ui.dp(ctx, 20)),
		gap = ui.dp(ctx, 12),
		cross = .Start,
	}) {

		ui.label(ctx, "SVG & Lottie — ThorVG static shim + shell Svg_Cache / Lottie_Player", ui.Options{
			key = ui.key_from(root, "title"),
			font_size = ui.dp(ctx, 20),
			text_color = ui.rgb(240, 243, 250),
		})

		section_label(ctx, "Mask mode + draw-time tint (one physical raster per size; tint is not cached)")

		// Size row: same icon and tint at 16/24/32/48 logical px.
		if ui.row_scope(ctx, ui.Options{
			key = ui.key_from(root, "sizes"),
			width = ui.fit(), height = ui.fit(),
			gap = ui.dp(ctx, 18), cross = .Center,
		}) {
			sizes := [4]f32{16, 24, 32, 48}
			for size, i in sizes {
				draw_svg(ctx, st, &st.mask_svg, size, size,
					sh.svg_paint_tint(r.srgb8(224, 230, 245, 255)),
					ui.key_from_i(root, "mask_size", u64(i)))
				ui.label(ctx, fmt.tprintf("%dpx", int(size)), ui.Options{
					font_size = ui.dp(ctx, 11), text_color = ui.rgb(150, 160, 180),
				})
			}
		}

		// Tint row: identical 32px mask key, four draw-time colors.
		if ui.row_scope(ctx, ui.Options{
			key = ui.key_from(root, "tints"),
			width = ui.fit(), height = ui.fit(),
			gap = ui.dp(ctx, 22), cross = .Center,
		}) {
			tints := [4]r.Color{
				r.srgb8(96, 165, 250, 255),
				r.srgb8(52, 211, 153, 255),
				r.srgb8(251, 191, 36, 255),
				r.srgb8(244, 114, 182, 255),
			}
			for tint, i in tints {
				draw_svg(ctx, st, &st.mask_svg, 32, 32,
					sh.svg_paint_tint(tint),
					ui.key_from_i(root, "mask_tint", u64(i)))
			}
		}

		section_label(ctx, "Color mode (original SVG colors, gradient)")
		if ui.row_scope(ctx, ui.Options{
			key = ui.key_from(root, "color_row"),
			width = ui.fit(), height = ui.fit(),
			gap = ui.dp(ctx, 20), cross = .Center,
		}) {
			draw_svg(ctx, st, &st.color_svg, 48, 48, sh.svg_paint_original(), ui.key_from(root, "color_48"))
			draw_svg(ctx, st, &st.color_svg, 80, 80, sh.svg_paint_original(), ui.key_from(root, "color_80"))
			draw_svg(ctx, st, &st.color_svg, 112, 112, sh.svg_paint_original(), ui.key_from(root, "color_112"))
		}

		if st.show_extras {
			section_label(ctx, "Extras (hide them, trim caches, then show again to re-create on demand)")
			if ui.row_scope(ctx, ui.Options{
				key = ui.key_from(root, "extras"),
				width = ui.fit(), height = ui.fit(),
				gap = ui.dp(ctx, 18), cross = .Center,
			}) {
				draw_svg(ctx, st, &st.mask_svg, 40, 40, sh.svg_paint_tint(r.srgb8(167, 139, 250, 255)), ui.key_from(root, "extra_40"))
				draw_svg(ctx, st, &st.mask_svg, 56, 56, sh.svg_paint_tint(r.srgb8(45, 212, 191, 255)), ui.key_from(root, "extra_56"))
				draw_svg(ctx, st, &st.mask_svg, 64, 64, sh.svg_paint_tint(r.srgb8(248, 113, 113, 255)), ui.key_from(root, "extra_64"))
				draw_svg(ctx, st, &st.color_svg, 64, 64, sh.svg_paint_original(), ui.key_from(root, "extra_color_64"))
			}
		}

		section_label(ctx, "Animated Lottie (streaming texture, zero steady-state allocs)")
		if ui.row_scope(ctx, ui.Options{
			key = ui.key_from(root, "lottie_row"),
			width = ui.fit(), height = ui.fit(),
			gap = ui.dp(ctx, 18), cross = .Center,
		}) {
			_, _ = sh.shell_lottie(ctx, st.shell, &st.lottie_player, 64, 64, ui.Options{key = ui.key_from(root, "lottie_anim")})
			if ui.row_scope(ctx, ui.Options{
				key = lottie_toggle_key,
				width = ui.fixed(ui.dp(ctx, 130)),
				height = ui.fixed(ui.dp(ctx, 34)),
				bg = lottie_clicked ? ui.rgb(82, 116, 205) : ui.rgb(56, 68, 96),
				clickable = true, focusable = true,
				radius = ui.dp(ctx, 6),
				pad = ui.dp_inset(ctx, 10, 6, 10, 6),
				cross = .Center, justify = .Center,
			}) {
				ui.label(ctx, st.lottie_player.playing ? "Pause Lottie" : "Play Lottie", ui.Options{
					font_size = ui.dp(ctx, 13),
					text_color = ui.rgb(230, 235, 245),
				})
			}
		}

		// Explicit desktop trim hook. The actual call runs in after_present,
		// between completed frames, so entries used this frame are protected;
		// hidden extras stay cached until this evicts them.
		if ui.row_scope(ctx, ui.Options{
			key = ui.key_from(root, "actions"),
			width = ui.fit(), height = ui.fit(),
			gap = ui.dp(ctx, 12), cross = .Center,
		}) {
			if ui.row_scope(ctx, ui.Options{
				key = trim_key,
				width = ui.fixed(ui.dp(ctx, 190)),
				height = ui.fixed(ui.dp(ctx, 36)),
				bg = trim_clicked ? ui.rgb(82, 116, 205) : ui.rgb(64, 88, 160),
				clickable = true, focusable = true,
				radius = ui.dp(ctx, 6),
				pad = ui.dp_inset(ctx, 12, 8, 12, 8),
				cross = .Center, justify = .Center,
			}) {
				ui.label(ctx, "Trim caches", ui.Options{
					font_size = ui.dp(ctx, 13),
					text_color = ui.rgb(240, 244, 255),
				})
			}
			if ui.row_scope(ctx, ui.Options{
				key = extras_key,
				width = ui.fixed(ui.dp(ctx, 170)),
				height = ui.fixed(ui.dp(ctx, 36)),
				bg = extras_clicked ? ui.rgb(74, 92, 132) : ui.rgb(56, 68, 96),
				clickable = true, focusable = true,
				radius = ui.dp(ctx, 6),
				pad = ui.dp_inset(ctx, 12, 8, 12, 8),
				cross = .Center, justify = .Center,
			}) {
				ui.label(ctx, st.show_extras ? "Hide extras" : "Show extras", ui.Options{
					font_size = ui.dp(ctx, 13),
					text_color = ui.rgb(230, 235, 245),
				})
			}
		}

		status := fmt.bprintf(st.status_buf[:],
			"cache: %d entries, %.1f KiB | scale %.2f | trims %d (last evicted %d) | %s",
			len(st.shell.svg_cache.entries),
			f32(st.shell.svg_cache.total_bytes) / 1024.0,
			ctx.scale, st.trim_count, st.last_trim_evicted,
			st.last_error == .None ? "ok" : fmt.tprintf("error %v", st.last_error))
		ui.label(ctx, status, ui.Options{
			font_size = ui.dp(ctx, 12),
			text_color = st.last_error == .None ? ui.rgb(148, 163, 184) : ui.rgb(248, 113, 113),
		})

	}
}

main :: proc() {
	font_path := ""
	if env := os.get_env_alloc("CHIIB_FONT", context.allocator); env != "" {
		font_path = env
	}
	pref, ok_pref := sh.backend_from_args(os.args)
	if !ok_pref {
		fmt.eprintln("svg_demo: invalid --backend (expected auto|vulkan|software)")
		os.exit(1)
	}
	s: sh.Shell
	if err := sh.shell_init_with_config(&s, context.allocator, font_path, sh.Shell_Config{backend = pref}); err != .None {
		fmt.eprintf("svg_demo: shell init failed (%v)\n", err)
		os.exit(1)
	}
	defer sh.shell_deinit(&s)
	if err := sh.open_window(&s, "chiib svg_demo", "chiib-svg-demo", 800, 600); err != .None {
		fmt.eprintf("svg_demo: window failed (%v)\n", err)
		os.exit(1)
	}

	st := State{shell = &s, show_extras = true}
	mask_svg, mask_err := img.svg_parse(ICON_MASK_SVG)
	if mask_err != .None {
		fmt.eprintf("svg_demo: mask SVG parse failed (%v)\n", mask_err)
		os.exit(1)
	}
	st.mask_svg = mask_svg
	defer img.svg_destroy(&st.mask_svg)
	color_svg, color_err := img.svg_parse(ICON_COLOR_SVG)
	if color_err != .None {
		fmt.eprintf("svg_demo: color SVG parse failed (%v)\n", color_err)
		os.exit(1)
	}
	st.color_svg = color_svg
	defer img.svg_destroy(&st.color_svg)

	lottie, lerr := img.lottie_parse(transmute([]byte)string(DEMO_LOTTIE_JSON))
	if lerr != .None {
		fmt.eprintf("svg_demo: Lottie parse failed (%v)\n", lerr)
		os.exit(1)
	}
	st.lottie = lottie
	defer img.lottie_destroy(&st.lottie)
	st.lottie_player = sh.lottie_player_init(&st.lottie, playing = true, loop = true)
	defer sh.lottie_player_destroy(&st.lottie_player, &s)

	// Trim runs between completed frames via the shell's present hook so
	// the current frame's textures stay protected and the next frame wakes
	// to redraw re-created icons.
	st.orig_after_present = s.after_present
	s.after_present = svg_demo_after_present
	g_demo = &st
	defer {
		s.after_present = st.orig_after_present
		g_demo = nil
	}

	if err := sh.run(&s, build, &st); err != .None {
		fmt.eprintf("svg_demo: run failed (%v)\n", err)
		os.exit(1)
	}
}
