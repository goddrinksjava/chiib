package main

// dataview — virtualized data table over a synthetic 50k-row model using
// ui.vlist, scroll, keyboard navigation with reveal, and click selection.
// Only the visible ~300 rows are declared per frame while the 50k-row model
// stays in flat arrays.

import "core:fmt"
import "core:os"
import ui "chiib:ui"
import sh "chiib:shell"

ROWS :: 50000

State :: struct {
	names:    [dynamic]string,
	vl:       ui.VList_State,
	sc:       ui.Scroll_State,
	selected: i32,
	prev_sel: i32,
	gen:      u64,
}

id_of :: proc(i: i32, user: rawptr) -> u64 {
	return ui.key_from_i(0, "dataview_row", u64(i))
}

build :: proc(ctx: ^ui.Context, state_raw: rawptr) {
	st := cast(^State)state_raw
	root := ui.key_from(0, "dataview")
	scroll_key := ui.key_from(root, "scroll")
	if ui.column_scope(ctx, ui.Options{key = root, width = ui.fill(), height = ui.fill(), bg = ui.rgb(30, 32, 38), pad = ui.pad_all(ui.dp(ctx, 12)), gap = ui.dp(ctx, 8), font_size = ui.dp(ctx, 14), text_color = ui.rgb(220, 224, 232)}) {
		ui.label(ctx, "dataview — 50,000 rows (arrows navigate, click select)", ui.Options{font_size = ui.dp(ctx, 18), text_color = ui.rgb(230, 230, 235)})

		sopts := ui.Scroll_Opts{
			key = scroll_key, width = ui.fixed(ui.dp(ctx, 560)), height = ui.fill(),
			bg = ui.rgb(22, 24, 30), axes = {.Y},
		}
		if ui.scroll_scope(ctx, sopts, &st.sc) {
			vp_h: ui.Px = ui.dp(ctx, 420)
			if r, ok := ui.last_rect(ctx, scroll_key); ok { vp_h = r.h }
			if first, last, ok := ui.vlist_scope(ctx, &st.vl, &st.sc, vp_h, ROWS, id_of, st.gen, 24, nil); ok {
				for i in first..<last {
					bg := ui.rgb(38, 42, 52)
					if i == st.selected { bg = ui.rgb(56, 86, 150) }
					if ui.signal(ctx, id_of(i, nil)).left_clicked {
						st.selected = i
					}
					// clicked row may have left the window between press & release
					// (scroll-then-click): route via claimant identity
					if i == first {
						ck := ui.claimant_key(ctx)
						if ck != 0 {
							if cs := ui.signal(ctx, ck); cs.released && cs.left_clicked {
								for j in 0..<ROWS {
									if id_of(i32(j), nil) == ck { st.selected = i32(j); break }
								}
							}
						}
					}
					if ui.row_scope(ctx, ui.Options{
						key = id_of(i, nil), width = ui.fixed(ui.dp(ctx, 520)), height = ui.fixed(ui.dp(ctx, 24)),
						bg = bg, clickable = true, focusable = true, radius = ui.dp(ctx, 3), pad = ui.dp_inset(ctx, 8, 3, 8, 3), clip = .Local,
					}) {
						ui.label(ctx, st.names[i], ui.Options{wrap = .None})
					}
				}
			}
		}

		// keyboard navigation: framework arrow nav moves FOCUS row-to-row
		// (§2.6 step 3 — arrows are framework-consumed when focus isn't
		// text); selection follows focus, reveal keeps it visible.
		if fk := ctx.focus_id; fk != 0 {
			for i in st.vl.first..<st.vl.last {
				if id_of(i, nil) == fk { st.selected = i; break }
			}
		}
		// reveal only when selection CHANGED — revealing merely for being
		// off-window pins scroll to the selection and fights wheel scrolling
		if st.selected != st.prev_sel {
			ui.vlist_reveal(&st.vl, &st.sc, st.selected)
		}
		st.prev_sel = st.selected

	}
}

main :: proc() {
	font_path := "" // empty = shell default resolution (candidates, then embedded)
	if env := os.get_env_alloc("CHIIB_FONT", context.allocator); env != "" {
		font_path = env
	}
	pref, ok_pref := sh.backend_from_args(os.args)
	if !ok_pref {
		fmt.eprintln("dataview: invalid --backend (expected auto|vulkan|software)")
		os.exit(1)
	}
	s: sh.Shell
	if err := sh.shell_init_with_config(&s, context.allocator, font_path, sh.Shell_Config{backend = pref}); err != .None {
		fmt.eprintf("dataview: shell init failed (%v)\n", err)
		os.exit(1)
	}
	defer sh.shell_deinit(&s)
	if err := sh.open_window(&s, "chiib dataview", "chiib-dataview", 640, 520); err != .None {
		fmt.eprintf("dataview: window failed (%v)\n", err)
		os.exit(1)
	}
	st: State
	st.names = make([dynamic]string, ROWS, context.allocator)
	for i in 0..<ROWS {
		st.names[i] = fmt.aprintf("row %05d · value %d", i, (i * 2654435761) % 100000, allocator = context.allocator)
	}
	defer {
		for n in st.names { delete(n) }
		delete(st.names)
		ui.vlist_free(&st.vl)
	}
	if err := sh.run(&s, build, &st); err != .None {
		fmt.eprintf("dataview: run failed (%v)\n", err)
		os.exit(1)
	}
}
