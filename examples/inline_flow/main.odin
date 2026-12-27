package main

// inline_flow — inline text layout showcase: styled inline runs, wrapped
// links with focus/activation, Sem_Role.Link, inline SVG atoms, nested
// inline groups, inline-box containers, underline decoration, and selection.

import "core:fmt"
import "core:os"
import r "chiib:render"
import ui "chiib:ui"
import img "chiib:images"
import sh "chiib:shell"
import t "chiib:text"

STAR_SVG :: #load("assets/star.svg", []u8)

State :: struct {
	shell:      ^sh.Shell,
	icon:       img.Svg,
	rich:       ui.Rich_Text,
	status:     [256]u8,
	status_len: int,
}

@(private = "file")
set_status :: proc(st: ^State, msg: string) {
	n := min(len(msg), len(st.status))
	for i in 0..<n { st.status[i] = msg[i] }
	st.status_len = n
}

@(private = "file")
link_style :: proc(key: u64, focused: bool, base: ui.Packed_Color) -> ui.Options {
	return ui.Options{
		key = key,
		clickable = true,
		focusable = true,
		text_color = focused ? ui.rgb(255, 220, 150) : base,
		underline = true,
		sem = ui.Sem_Opts{role = .Link, label = "link"},
	}
}

@(private = "file")
draw_star :: proc(ctx: ^ui.Context, st: ^State, w_logical, h_logical: f32, tint: r.Color, key: u64) {
	_, _ = sh.shell_svg(ctx, st.shell, &st.icon, w_logical, h_logical,
		sh.svg_paint_tint(tint), ui.Options{key = key})
}

build :: proc(ctx: ^ui.Context, state_raw: rawptr) {
	st := cast(^State)state_raw
	root := ui.key_from(0, "inline_flow")
	area_key := ui.key_from(root, "area")
	para_key := ui.key_from(root, "para")
	link_key := ui.key_from(root, "link")
	group_key := ui.key_from(root, "group")
	group_text_key := ui.key_from(root, "group_text")
	group_icon_key := ui.key_from(root, "group_icon")
	icon_key := ui.key_from(root, "icon")
	chip_key := ui.key_from(root, "chip")
	chip_icon_key := ui.key_from(root, "chip_icon")
	rich_key := ui.key_from(root, "rich")
	p1_a := ui.key_from(root, "p1_a")
	p1_b := ui.key_from(root, "p1_b")
	p1_c := ui.key_from(root, "p1_c")
	p1_d := ui.key_from(root, "p1_d")
	p2_pre := ui.key_from(root, "p2_pre")
	p2_post := ui.key_from(root, "p2_post")
	p3_pre := ui.key_from(root, "p3_pre")
	p3_post := ui.key_from(root, "p3_post")
	p4_pre := ui.key_from(root, "p4_pre")
	p4_under := ui.key_from(root, "p4_under")
	p4_post := ui.key_from(root, "p4_post")
	chip_label_key := ui.key_from(root, "chip_label")
	align_a := ui.key_from(root, "align_a")
	align_b := ui.key_from(root, "align_b")
	align_c := ui.key_from(root, "align_c")
	align_d := ui.key_from(root, "align_d")
	align_e := ui.key_from(root, "align_e")
	align_f := ui.key_from(root, "align_f")
	trunc_key := ui.key_from(root, "trunc")
	trunc_a := ui.key_from(root, "trunc_a")
	trunc_icon := ui.key_from(root, "trunc_icon")
	trunc_b := ui.key_from(root, "trunc_b")

	accent := ui.rgb(90, 193, 254)
	on_surface := ui.rgb(232, 236, 244)
	dim := ui.rgb(160, 170, 190)
	link_focused := ctx.focus_id_prev == link_key
	group_focused := ctx.focus_id_prev == group_key

	if ui.column_scope(ctx, ui.Options{
		key = root, width = ui.fill(), height = ui.fill(),
		bg = ui.rgb(22, 24, 31),
		pad = ui.pad_all(ui.dp(ctx, 20)), gap = ui.dp(ctx, 12),
		font_size = ui.dp(ctx, 16), text_color = on_surface,
	}) {
		ui.label(ctx, "Inline layout — runs, links, icons, groups, boxes", ui.Options{
			font_size = ui.dp(ctx, 20), text_color = ui.rgb(245, 247, 252),
			wrap = .None, no_select = true, hit = .Ignore,
		})

		sel, has_sel := ui.selection_text(ctx)
		status_text: string
		if has_sel && len(sel) > 0 {
			status_text = fmt.tprintf("selected: %s", sel)
		} else if st.status_len > 0 {
			status_text = string(st.status[:st.status_len])
		} else {
			status_text = "click, Tab/Enter, or drag-select across the paragraphs"
		}
		ui.label(ctx, status_text, ui.Options{
			font_size = ui.dp(ctx, 13), text_color = dim,
			wrap = .Word, no_select = true, hit = .Ignore,
		})

		if ui.selection_area_scope(ctx, ui.Options{
			key = area_key, width = ui.fill(1), height = ui.fit(),
		}) {
			if ui.column_scope(ctx, ui.Options{
				width = ui.fill(1), height = ui.fit(), gap = ui.dp(ctx, 14),
				font_size = ui.dp(ctx, 16), text_color = on_surface,
			}) {
				if ui.inline_scope(ctx, ui.Options{
					key = para_key, width = ui.fill(1), height = ui.fit(),
					wrap = .Word,
				}) {
					ui.label(ctx, "This paragraph blends ", ui.Options{key = p1_a})
					ui.label_rich(ctx, &st.rich, ui.Options{key = rich_key})
					ui.label(ctx, " with an inline ", ui.Options{key = p1_b})
					draw_star(ctx, st, 14, 14, r.srgb8(248, 196, 92, 255), icon_key)
					ui.label(ctx, " icon and a ", ui.Options{key = p1_c})
					ui.label(ctx, "wrapped link that keeps one key, one focus stop, and clickable fragments across line breaks",
						link_style(link_key, link_focused, accent))
					ui.label(ctx, ". Everything here is selectable inline text; the icon is skipped.", ui.Options{key = p1_d})
				}

				if ui.inline_scope(ctx, ui.Options{
					width = ui.sizing_fixed(ui.dp(ctx, 360)), height = ui.fit(), wrap = .Word,
				}) {
					ui.label(ctx, "Nested inline group: ", ui.Options{key = p2_pre})
					if ui.inline_scope(ctx, ui.Options{
						key = group_key, clickable = true, focusable = true,
						sem = ui.Sem_Opts{role = .Link, label = "grouped link with icon"},
					}) {
						ui.label(ctx, "grouped multi-line link with an inline icon",
							ui.Options{key = group_text_key, text_color = group_focused ? ui.rgb(255, 220, 150) : accent, underline = true})
						draw_star(ctx, st, 13, 13, r.srgb8(167, 220, 255, 255), group_icon_key)
					}
					ui.label(ctx, " that wraps as one interactive group.", ui.Options{key = p2_post})
				}

				if ui.inline_scope(ctx, ui.Options{
					width = ui.fill(1), height = ui.fit(), wrap = .Word,
				}) {
					ui.label(ctx, "Inline box container: status ", ui.Options{key = p3_pre})
					if ui.row_scope(ctx, ui.Options{
						key = chip_key, width = ui.fit(), height = ui.fit(),
						bg = ui.rgb(44, 72, 110), border = ui.rgb(90, 150, 220), border_w = ui.dp(ctx, 1),
						radius = ui.dp(ctx, 9), pad = ui.dp_inset(ctx, 8, 3, 8, 3),
						gap = ui.dp(ctx, 4), cross = .Center,
						clickable = true, focusable = true,
						sem = ui.Sem_Opts{role = .Button, label = "Ready chip"},
					}) {
						draw_star(ctx, st, 11, 11, r.srgb8(160, 220, 255, 255), chip_icon_key)
						ui.label(ctx, "Ready", ui.Options{key = chip_label_key})
					}
					ui.label(ctx, " is an atomic subtree with padding, border, radius, icon, and children.", ui.Options{key = p3_post})
				}

				if ui.inline_scope(ctx, ui.Options{
					width = ui.fill(1), height = ui.fit(), wrap = .Word,
				}) {
					ui.label(ctx, "Underline is general decoration: ", ui.Options{key = p4_pre})
					ui.label(ctx, "underlined note", ui.Options{key = p4_under, underline = true, text_color = ui.rgb(196, 224, 160)})
					ui.label(ctx, ", not automatic link styling.", ui.Options{key = p4_post})
				}
				if ui.inline_scope(ctx, ui.Options{
					width = ui.fill(1), height = ui.fit(), wrap = .None,
				}) {
					ui.label(ctx, "Alignment: line-top ", ui.Options{key = align_e})
					ui.box(ctx, ui.Options{width = ui.fixed(ui.dp(ctx, 12)), height = ui.fixed(ui.dp(ctx, 32)), bg = ui.rgb(120, 132, 150), inline_align = .Line_Top})
					ui.label(ctx, " / baseline ", ui.Options{key = align_a})
					ui.box(ctx, ui.Options{width = ui.fixed(ui.dp(ctx, 12)), height = ui.fixed(ui.dp(ctx, 22)), bg = ui.rgb(248, 196, 92), inline_align = .Baseline})
					ui.label(ctx, " / text-top ", ui.Options{key = align_b})
					ui.box(ctx, ui.Options{width = ui.fixed(ui.dp(ctx, 12)), height = ui.fixed(ui.dp(ctx, 14)), bg = ui.rgb(90, 193, 254), inline_align = .Text_Top})
					ui.label(ctx, " / text-center ", ui.Options{key = align_f})
					ui.box(ctx, ui.Options{width = ui.fixed(ui.dp(ctx, 12)), height = ui.fixed(ui.dp(ctx, 14)), bg = ui.rgb(248, 150, 190), inline_align = .Text_Center})
					ui.label(ctx, " / line-center ", ui.Options{key = align_c})
					ui.box(ctx, ui.Options{width = ui.fixed(ui.dp(ctx, 12)), height = ui.fixed(ui.dp(ctx, 14)), bg = ui.rgb(160, 220, 160), inline_align = .Line_Center})
					ui.label(ctx, " / line-bottom ", ui.Options{key = align_d})
					ui.box(ctx, ui.Options{width = ui.fixed(ui.dp(ctx, 12)), height = ui.fixed(ui.dp(ctx, 14)), bg = ui.rgb(190, 150, 240), inline_align = .Line_Bottom})
				}

				if ui.inline_scope(ctx, ui.Options{
					key = trunc_key, width = ui.sizing_fixed(ui.dp(ctx, 520)), height = ui.fit(),
					wrap = .Word, max_lines = 1, ellipsize = true,
				}) {
					ui.label(ctx, "Single-line preview: mixed runs ", ui.Options{key = trunc_a})
					draw_star(ctx, st, 13, 13, r.srgb8(248, 196, 92, 255), trunc_icon)
					ui.label(ctx, " followed by a hidden tail that cannot be selected or focused", ui.Options{key = trunc_b})
				}
			}
		}

		// Link/group/chip interaction uses ordinary node keys and signals.
		link_sig := ui.signal(ctx, link_key)
		if link_sig.hovering { ui.cursor_request(ctx, .Hand) }
		if link_sig.left_clicked || link_sig.activated { set_status(st, "text link activated") }

		group_sig := ui.signal(ctx, group_key)
		if group_sig.hovering { ui.cursor_request(ctx, .Hand) }
		if group_sig.left_clicked || group_sig.activated { set_status(st, "grouped link activated") }

		chip_sig := ui.signal(ctx, chip_key)
		if chip_sig.hovering { ui.cursor_request(ctx, .Hand) }
		if chip_sig.left_clicked || chip_sig.activated { set_status(st, "inline box chip activated") }
	}
}

main :: proc() {
	font_path := ""
	if env := os.get_env_alloc("CHIIB_FONT", context.allocator); env != "" {
		font_path = env
	}
	pref, ok_pref := sh.backend_from_args(os.args)
	if !ok_pref {
		fmt.eprintln("inline_flow: invalid --backend (expected auto|vulkan|software)")
		os.exit(1)
	}
	s: sh.Shell
	if err := sh.shell_init_with_config(&s, context.allocator, font_path, sh.Shell_Config{backend = pref}); err != .None {
		fmt.eprintf("inline_flow: shell init failed (%v) — check font path %s\n", err, font_path)
		os.exit(1)
	}
	defer sh.shell_deinit(&s)
	if err := sh.open_window(&s, "chiib inline flow", "chiib-inline-flow", 780, 760); err != .None {
		fmt.eprintf("inline_flow: window failed (%v)\n", err)
		os.exit(1)
	}
	st := State{shell = &s}
	icon, ierr := img.svg_parse(STAR_SVG)
	if ierr != .None {
		fmt.eprintf("inline_flow: SVG parse failed (%v)\n", ierr)
		os.exit(1)
	}
	st.icon = icon
	defer img.svg_destroy(&st.icon)
	ui.rich_text_init(&st.rich, context.allocator)
	defer ui.rich_text_destroy(&st.rich)
	ui.rich_text_add(&st.rich, "styled ")
	ui.rich_text_add(&st.rich, "color", ui.Span_Style{color = ui.rgb(90, 193, 254)})
	ui.rich_text_add(&st.rich, " / ")
	ui.rich_text_add(&st.rich, "large", ui.Span_Style{font_size = ui.dp(&s.ctx, 20)})
	ui.rich_text_add(&st.rich, " / ")
	ui.rich_text_add(&st.rich, "bold", ui.Span_Style{weight = 700})
	ui.rich_text_add(&st.rich, " / ")
	ui.rich_text_add(&st.rich, "italic", ui.Span_Style{slant = Maybe(t.Font_Slant)(t.Font_Slant.Italic)})
	ui.rich_text_add(&st.rich, " / ")
	ui.rich_text_add(&st.rich, "underlined", ui.Span_Style{underline = true})
	if err := sh.run(&s, build, &st); err != .None {
		fmt.eprintf("inline_flow: run failed (%v)\n", err)
		os.exit(1)
	}
}
