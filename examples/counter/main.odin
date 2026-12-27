package main

// counter — minimal hello-world example: a button that increments a counter
// rendered through the full Wayland + Vulkan + layout/walk stack.

import "core:fmt"
import "core:os"
import ui "chiib:ui"
import sh "chiib:shell"

State :: struct {
	count: int,
	label: [32]byte,
}

build :: proc(ctx: ^ui.Context, state_raw: rawptr) {
	st := cast(^State)state_raw
	root := ui.key_from(0, "counter")
	btn_key := ui.key_from(root, "increment")
	label_key := ui.key_from(root, "label")
	if ui.row_scope(ctx, ui.Options{key = root, width = ui.fill(), height = ui.fill(), bg = ui.rgb(32, 34, 40)}) {
		if ui.column_scope(ctx, ui.Options{
			key = ui.key_from(root, "panel"), width = ui.fixed(ui.dp(ctx, 320)), height = ui.fit(),
			pad = ui.pad_all(ui.dp(ctx, 16)), gap = ui.dp(ctx, 12), font_size = ui.dp(ctx, 16), text_color = ui.rgb(230, 230, 235),
		}) {
			ui.label(ctx, "counter", ui.Options{key = label_key, font_size = ui.dp(ctx, 20), text_color = ui.rgb(230, 230, 235)})
			n := fmt.bprintf(st.label[:], "Count: %d", st.count)
			bg := ui.rgb(70, 90, 180)
			if ui.hovered(ctx, btn_key) {
				bg = ui.rgb(95, 120, 215)
			}
			sig := ui.signal(ctx, btn_key)
			if sig.left_clicked {
				st.count += 1
			}
			if ui.row_scope(ctx, ui.Options{
				key = btn_key, width = ui.fixed(ui.dp(ctx, 180)), height = ui.fixed(ui.dp(ctx, 44)),
				bg = bg, clickable = true, focusable = true, radius = ui.dp(ctx, 6), pad = ui.dp_inset(ctx, 12, 10, 12, 10), cross = .Center,
			}) {
				ui.label(ctx, "Increment")
			}
			ui.label(ctx, n)
		}
	}
}

main :: proc() {
	font_path := "" // empty = shell default resolution (candidates, then embedded)
	if env := os.get_env_alloc("CHIIB_FONT", context.allocator); env != "" {
		font_path = env
	}
	pref, ok_pref := sh.backend_from_args(os.args)
	if !ok_pref {
		fmt.eprintln("counter: invalid --backend (expected auto|vulkan|software)")
		os.exit(1)
	}
	s: sh.Shell
	if err := sh.shell_init_with_config(&s, context.allocator, font_path, sh.Shell_Config{backend = pref}); err != .None {
		fmt.eprintf("counter: shell init failed (%v) — check font path %s\n", err, font_path)
		os.exit(1)
	}
	defer sh.shell_deinit(&s)
	if err := sh.open_window(&s, "chiib counter", "chiib-counter", 480, 320); err != .None {
		fmt.eprintf("counter: window failed (%v)\n", err)
		os.exit(1)
	}
	st: State
	if err := sh.run(&s, build, &st); err != .None {
		fmt.eprintf("counter: run failed (%v)\n", err)
		os.exit(1)
	}
}
