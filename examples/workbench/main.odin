package main

// workbench — full desktop IDE/workbench shell example with hot-reload
// support: rail/status strip with count pills, animated sidebar and bottom
// drawer with sashes, tabs (middle-click close, right-click menu), editor +
// find bar + selection area, drag-and-drop, tray/global shortcut/OS
// color-scheme status, command palette, HTTP inspector extension, and overlay
// stacking tests.

import "core:fmt"
import "core:log"
import "core:os"
import ui "chiib:ui"
import buf "chiib:buffer"
import wdg "chiib:widgets"
import sh "chiib:shell"
import pl "chiib:platform/wayland"
import t "chiib:text"
import hot "chiib:hot"
import http "chiib:http"
import ins "chiib:inspect"
import remote "chiib:inspect/remote"
import http_ins "chiib:http/inspect"

TAB_TITLES := [?]string{"schema.sql", "notes.md", "queries.sql", "scratch.txt"}

FILE_CONTENTS := [4]string{
	`select c.id_contrato, c.sucursal, s.nombre
from contratos c
join suscriptores s on s.id = c.id_suscriptor
where c.tipo = 11 and c.estatus in ('CON', 'ACT')
order by c.id_contrato
go
-- workbench editor: try Ctrl+K, drag text here, or toggle Overlap stress
`,
	`# Workbench Notes

- Click files in the Explorer to open or focus them.
- Close tabs with the x button, middle-click, or right-click menu.
- Drop files or text onto the drop zone above the editor.
- Drag the "Drag me out" chip out of the window to start an OS drag.
- Toggle "Overlap stress" to test inert suppression under the modal.
`,
	`-- Active contracts grouped by branch
select
	c.sucursal,
	count(*) as total_active,
	min(c.fecha_alta) as oldest_alta
from contratos c
where c.estatus = 'ACT'
group by c.sucursal
having count(*) > 5
order by total_active desc
go
	-- tab-indented note: toggle visible tabs from the palette (Ctrl+K)
`,
	`Scratch buffer — free-form edits stay per file while switching tabs.

Unicode / UAX #14 wrapping + font fallback check:
日本語テキストの自動折り返しと Latin words mixed together on one line.
Emoji fallback check: 🚀 🎉 ✨
`,
}

MAX_TABS :: 8
DRAG_OUT_TOKEN :: u64(1)

State :: struct {
	inited:        bool,
	layout_inited: bool,
	main_key:      sh.Window_Key,
	root_key:      u64,
	editor_key:    u64,

	sidebar_open:   bool,
	sidebar_w:      ui.Px,
	side_sash:      wdg.Sash_State,
	side_sash_base: ui.Px,
	drawer_open:    bool,
	drawer_h:       ui.Px,
	drawer_sash:    wdg.Sash_State,
	drawer_sash_base: ui.Px,

	tabs:          [MAX_TABS]int,
	tab_count:     i32,
	active_tab:    i32,

	menu_open:       bool,
	menu_anchor_key: u64,
	menu_tab_index:  i32,
	menu_anim:       wdg.Menu_Anim,

	docs:          [4]wdg.Editor_State,
	docs_inited:   bool,
	find_st:       wdg.Text_Input_State,
	query:         [dynamic]u8,
	matches:       [dynamic]ui.Find_Match,
	match_i:       i32,

	palette_open:  bool,
	palette_st:    wdg.Palette_State,

	modal_st:      wdg.Modal_State,
	tip_st:        wdg.Tooltip_State,

	tray_on:       bool,
	tray_icon:     [16 * 16 * 4]u8,
	tray_status:   pl.Tray_Status,
	drag_icon:     [16 * 16 * 4]u8,

	shortcut_bounds: []pl.Shortcut_Bound,

	drop_text:     [256]u8,
	drop_text_len: int,
	note:          [128]u8,
	note_len:      int,

	color_scheme:  pl.Color_Scheme,
	overlap:       bool,
	rich_text:     ui.Rich_Text,

	http_client:      http.Client,
	http_inited:      bool,
	net_remote:       ^remote.Server,
	active_calls:     [dynamic]^http.Call,
	last_http_status: [96]u8,
	last_http_len:    int,
}

@(private = "file")
make_icon :: proc(pix: []u8, w, h: i32, r, g, b: u8) {
	cx := f32(w) * 0.5
	cy := f32(h) * 0.5
	for y in 0..<int(h) {
		for x in 0..<int(w) {
			dx := f32(x) - cx + 0.5
			dy := f32(y) - cy + 0.5
			dist := dx * dx + dy * dy
			alpha: u8 = 0
			if dist <= f32(w * w) * 0.25 { alpha = 255 }
			if dist > f32(w * w) * 0.18 && dist <= f32(w * w) * 0.25 { alpha = 180 }
			i := (y * int(w) + x) * 4
			pix[i + 0] = r
			pix[i + 1] = g
			pix[i + 2] = b
			pix[i + 3] = alpha
		}
	}
}

@(private = "file")
set_http_status :: proc(st: ^State, text: string) {
	n := min(len(text), len(st.last_http_status) - 1)
	for i in 0 ..< n { st.last_http_status[i] = text[i] }
	st.last_http_len = n
}

@(private = "file")
workbench_http_init :: proc(st: ^State, al := context.allocator) {
	if st.http_inited { return }
	http.client_init(&st.http_client, http.Client_Config{timeout_ms = 12_000}, al)
	st.active_calls = make([dynamic]^http.Call, 0, 8, al)
	st.http_inited = true
	when ui.CHIIB_INSPECT {
		if ctrl := ins.inspect_from_hot(); ctrl != nil {
			ni := http_ins.attach(&st.http_client, ctrl, owner_gen = hot.generation(), allocator = al)
			if rs := cast(^remote.Server)hot.remote_server(); rs != nil {
				http_ins.attach_remote_bridge(ni, rs)
				st.net_remote = rs
			}
		}
	}
}

@(private = "file")
workbench_http_shutdown :: proc(st: ^State) {
	when ui.CHIIB_INSPECT {
		if st.net_remote != nil {
			http_ins.detach_remote_bridge(st.net_remote)
			st.net_remote = nil
		}
	}
	if !st.http_inited { return }
	for c in st.active_calls { http.call_destroy(c) }
	delete(st.active_calls)
	http.client_destroy(&st.http_client)
	st.http_inited = false
}

@(private = "file")
fire_public_request :: proc(st: ^State, req: http.Request, label: string) {
	if !st.http_inited { workbench_http_init(st, hot.allocator()) }
	al := st.http_client.allocator.procedure != nil ? st.http_client.allocator : context.allocator
	call := http.call_start(&st.http_client, req, al)
	append(&st.active_calls, call)
	set_http_status(st, fmt.tprintf("Sending %s…", label))
	log.infof("[workbench] dispatched %s", label)
}

@(private = "file")
poll_public_requests :: proc(st: ^State, ctx: ^ui.Context) {
	if !st.http_inited || len(st.active_calls) == 0 { return }
	i := 0
	for i < len(st.active_calls) {
		res, err, ready := http.call_poll(st.active_calls[i])
		if !ready {
			i += 1
			continue
		}
		if err != .None {
			set_http_status(st, fmt.tprintf("ERR: %s", http.error_string(err)))
		} else {
			set_http_status(st, fmt.tprintf("%d · %.0fms · %dB", res.status, f64(res.timings.total_us) / 1000.0, len(res.body)))
			http.response_destroy(&res)
		}
		http.call_destroy(st.active_calls[i])
		ordered_remove(&st.active_calls, i)
	}
	if len(st.active_calls) > 0 {
		ui.wake(ctx, ctx.now_ms + 32)
	}
}

@(private = "file")
set_note :: proc(st: ^State, text: string) {
	n := min(len(text), len(st.note) - 1)
	for i in 0..<n { st.note[i] = text[i] }
	st.note_len = n
}

@(private = "file")
set_drop_text :: proc(st: ^State, text: string) {
	n := min(len(text), len(st.drop_text) - 1)
	for i in 0..<n { st.drop_text[i] = text[i] }
	st.drop_text_len = n
}

@(private = "file")
status_text :: proc(status: pl.Shortcut_Status) -> string {
	switch status {
	case .Bound: return "Bound"
	case .Pending: return "Pending"
	case .Denied: return "Denied"
	case .Unavailable: return "Unavailable"
	}
	return "?"
}

@(private = "file")
tray_status_text :: proc(status: pl.Tray_Status) -> string {
	switch status {
	case .Active: return "Active"
	case .Pending: return "Pending"
	case .Unavailable: return "Unavailable"
	case .Invalid: return "Invalid"
	}
	return "?"
}

@(private = "file")
scheme_text :: proc(scheme: pl.Color_Scheme) -> string {
	switch scheme {
	case .Light: return "Light"
	case .Dark: return "Dark"
	case .Unknown: return "Unknown"
	}
	return "Unknown"
}

@(private = "file")
drop_zone_key :: proc(key: sh.Window_Key) -> u64 {
	return ui.key_from(ui.key_from(u64(key), "workbench"), "drop")
}

@(private = "file")
active_doc :: proc(st: ^State) -> ^wdg.Editor_State {
	if !st.docs_inited || st.tab_count <= 0 || st.active_tab < 0 || st.active_tab >= st.tab_count {
		return nil
	}
	file_idx := st.tabs[st.active_tab]
	if file_idx < 0 || file_idx >= len(st.docs) { return nil }
	return &st.docs[file_idx]
}

@(private = "file")
refind :: proc(st: ^State, move_selection: bool) {
	clear(&st.matches)
	ed := active_doc(st)
	if ed == nil {
		st.match_i = 0
		return
	}
	q := string(st.query[:])
	if len(q) == 0 {
		wdg.editor_set_marks(ed, nil)
		st.match_i = 0
		return
	}
	ui.find_in_document(&ed.doc, st.editor_key, q, &st.matches)
	marks := make([dynamic]wdg.Editor_Mark, 0, len(st.matches))
	defer delete(marks)
	for m in st.matches {
		append(&marks, wdg.Editor_Mark{lo = m.start.byte, hi = m.end.byte})
	}
	wdg.editor_set_marks(ed, marks[:])
	st.match_i = 0
	if move_selection && len(st.matches) > 0 {
		m := st.matches[0]
		buf.document_set_selection(&ed.doc, int(m.start.byte), int(m.end.byte))
		wdg.editor_reveal_selection(ed)
	}
}

@(private = "file")
goto_next_match :: proc(st: ^State) {
	ed := active_doc(st)
	if ed == nil || len(st.matches) == 0 { return }
	st.match_i = (st.match_i + 1) % i32(len(st.matches))
	m := st.matches[st.match_i]
	buf.document_set_selection(&ed.doc, int(m.start.byte), int(m.end.byte))
	wdg.editor_reveal_selection(ed)
}

@(private = "file")
open_palette_choose :: proc(st: ^State) {
	if st.palette_open { wdg.palette_state_destroy(&st.palette_st) }
	st.palette_st = {}
	st.palette_open = true
}

@(private = "file")
apply_tray :: proc(s: ^sh.Shell, st: ^State, on: bool) {
	if !on {
		st.tray_status = sh.shell_set_tray(s, pl.Tray_Wish{})
		return
	}
	items := [?]pl.Tray_Item{
		{id = 1, label = "Activate window", enabled = true},
		{id = 2, label = "Toggle drawer", enabled = true},
		{id = 3, label = "", enabled = false, separator = true},
	}
	wish := pl.Tray_Wish{
		title = "Workbench",
		icon_rgba = st.tray_icon[:],
		icon_w = 16,
		icon_h = 16,
		items = items[:],
	}
	st.tray_status = sh.shell_set_tray(s, wish)
}

@(private = "file")
bind_shortcuts :: proc(s: ^sh.Shell, st: ^State) {
	wishes := [?]pl.Shortcut_Wish{
		{id = "show-window", description = "Show Workbench", preferred_trigger = "Ctrl+Shift+Space"},
		{id = "toggle-drawer", description = "Toggle drawer", preferred_trigger = ""},
	}
	st.shortcut_bounds = sh.shell_set_shortcuts(s, wishes[:])
}

@(private = "file")
open_file :: proc(st: ^State, file_idx: int) {
	if file_idx < 0 || file_idx >= len(TAB_TITLES) { return }
	for i in 0..<int(st.tab_count) {
		if st.tabs[i] == file_idx {
			st.active_tab = i32(i)
			refind(st, false)
			return
		}
	}
	if int(st.tab_count) >= len(st.tabs) { return }
	st.tabs[st.tab_count] = file_idx
	st.active_tab = st.tab_count
	st.tab_count += 1
	refind(st, false)
}

@(private = "file")
close_tab :: proc(st: ^State, idx: i32) {
	if st.tab_count <= 0 || idx < 0 || idx >= st.tab_count { return }
	for i := int(idx); i < int(st.tab_count) - 1; i += 1 {
		st.tabs[i] = st.tabs[i + 1]
	}
	st.tab_count -= 1
	if st.tab_count == 0 {
		st.active_tab = -1
	} else {
		if st.active_tab >= st.tab_count { st.active_tab = st.tab_count - 1 }
		if st.active_tab > idx { st.active_tab -= 1 }
	}
	st.menu_open = false
	refind(st, false)
}

@(private = "file")
duplicate_tab :: proc(st: ^State, idx: i32) {
	if int(st.tab_count) >= len(st.tabs) || idx < 0 || idx >= st.tab_count { return }
	for i := int(st.tab_count); i > int(idx) + 1; i -= 1 {
		st.tabs[i] = st.tabs[i - 1]
	}
	st.tabs[idx + 1] = st.tabs[idx]
	st.tab_count += 1
	st.active_tab = idx + 1
	st.menu_open = false
	refind(st, false)
}

@(private = "file")
close_other_tabs :: proc(st: ^State, idx: i32) {
	if idx < 0 || idx >= st.tab_count { return }
	st.tabs[0] = st.tabs[idx]
	st.tab_count = 1
	st.active_tab = 0
	st.menu_open = false
	refind(st, false)
}

@(private = "file")
open_palette_text :: proc(st: ^State, placeholder, action: string) {
	if st.palette_open { wdg.palette_state_destroy(&st.palette_st) }
	st.palette_st = wdg.palette_state_text(placeholder, action)
	st.palette_open = true
}

@(private = "file")
on_app_event :: proc(s: ^sh.Shell, key: sh.Window_Key, ev: sh.App_Event, state: rawptr) -> sh.Drag_Answer {
	st := cast(^State)state
	if st == nil { return {} }
	switch ev.kind {
	case .Drag_Enter, .Drag_Motion:
		ctx := sh.shell_window_ctx(s, key)
		target, ok := ui.drop_target_at(ctx, ev.x, ev.y)
		if ok && target == drop_zone_key(key) {
			set_note(st, "drag over drop zone")
			return sh.Drag_Answer{kind = .Take}
		}
		return sh.Drag_Answer{kind = .Reject}
	case .Drag_Leave:
		// The shell clears ctx.drop_hover when the drag leaves.
	case .Drag_Drop:
		ctx := sh.shell_window_ctx(s, key)
		target, ok := ui.drop_target_at(ctx, ev.x, ev.y)
		if ok && target == drop_zone_key(key) {
			set_drop_text(st, ev.text)
			set_note(st, "dropped payload")
		} else {
			set_note(st, "drop outside target ignored")
		}
	case .Drag_Drop_Failed:
		set_note(st, "drop read failed")
	case .Drag_Out_Ended:
		set_note(st, ev.accepted ? "drag out accepted" : "drag out cancelled")
	case .Tray_Activate:
		_ = sh.shell_request_activation(s, st.main_key)
		set_note(st, "tray activated")
	case .Tray_Menu_Item:
		if ev.item_id == 1 {
			_ = sh.shell_request_activation(s, st.main_key)
			set_note(st, "tray: activate")
		} else if ev.item_id == 2 {
			st.drawer_open = !st.drawer_open
			set_note(st, "tray: toggle drawer")
		}
	case .Tray_Menu_Requested:
	case .Shortcut_Activated:
		if ev.shortcut_id == "show-window" {
			_ = sh.shell_request_activation(s, st.main_key)
			set_note(st, "shortcut: show window")
		} else if ev.shortcut_id == "toggle-drawer" {
			st.drawer_open = !st.drawer_open
			set_note(st, "shortcut: toggle drawer")
		}
	case .Color_Scheme_Changed:
		st.color_scheme = ev.color_scheme
		set_note(st, "OS color scheme changed")
	}
	return {}
}

@(private = "file")
status_pill :: proc(ctx: ^ui.Context, theme: ^wdg.Theme, text: string) {
	if ui.row_scope(ctx, ui.Options{
		width = ui.sizing_fit(), height = ui.sizing_fit(),
		bg = theme.colors.surface_raised,
		radius = ui.dp(ctx, theme.shapes.radius_s),
		pad = ui.dp_inset(ctx, 6, 1, 6, 1), cross = .Center,
	}) {
		ui.label(ctx, text, ui.Options{
			font_size = ui.dp(ctx, theme.text.caption),
			text_color = theme.colors.on_surface_dim,
			wrap = .None,
			no_select = true, hit = .Ignore,
		})
	}
}

build :: proc(s: ^sh.Shell, key: sh.Window_Key, ctx: ^ui.Context, state: rawptr) {
	st := cast(^State)state
	theme := wdg.theme_dark({body = s.font_body, mono = s.font_mono})
	_ = wdg.theme_scope(ctx, &theme) // default widget styles use this theme for the build
	if !st.inited {
		st.inited = true
		st.main_key = key
		for i in 0..<len(st.docs) {
			st.docs[i] = wdg.editor_state_new(FILE_CONTENTS[i])
		}
		st.docs_inited = true
		st.tabs[0] = 0
		st.tabs[1] = 1
		st.tabs[2] = 2
		st.tab_count = 3
		st.active_tab = 0
		make_icon(st.tray_icon[:], 16, 16, 90, 193, 254)
		make_icon(st.drag_icon[:], 16, 16, 170, 216, 76)
		ui.rich_text_clear(&st.rich_text)
		small_px := ui.dp(ctx, theme.text.small)
		ui.rich_text_add(&st.rich_text, " · ")
		ui.rich_text_add(&st.rich_text, "larger", ui.Span_Style{font_size = small_px * 1.25})
		ui.rich_text_add(&st.rich_text, " · ")
		ui.rich_text_add(&st.rich_text, "bold", ui.Span_Style{weight = 700})
		ui.rich_text_add(&st.rich_text, " · ")
		ui.rich_text_add(&st.rich_text, "italic", ui.Span_Style{slant = Maybe(t.Font_Slant)(t.Font_Slant.Italic)})
	}
	if !st.layout_inited {
		st.layout_inited = true
		st.sidebar_open = true
		st.drawer_open = true
		st.sidebar_w = ui.dp(ctx, 220)
		st.drawer_h = ui.dp(ctx, 210)
	}
	poll_public_requests(st, ctx)

	root := ui.key_from(u64(key), "workbench")
	st.root_key = root
	ed_key := ui.key_from(root, "editor")
	st.editor_key = ed_key
	find_key := ui.key_from(root, "find")
	find_next_key := ui.key_from(root, "find_next")
	sidebar_key := ui.key_from(root, "sidebar")
	side_sash_key := ui.key_from(root, "side_sash")
	main_key := ui.key_from(root, "main")
	drawer_key := ui.key_from(root, "drawer")
	drawer_sash_key := ui.key_from(root, "drawer_sash")
	tab_bar_key := ui.key_from(root, "tabs")
	drop_key := ui.key_from(root, "drop")
	drag_out_key := ui.key_from(root, "drag_out")
	menu_key := ui.key_from(root, "menu")
	pal_key := ui.key_from(root, "palette")
	modal_key := ui.key_from(root, "modal")
	tip_key := ui.key_from(root, "tip")
	stress_key := ui.key_from(root, "stress")
	rail_side_key := ui.key_from(root, "rail_side")
	rail_drawer_key := ui.key_from(root, "rail_drawer")
	rail_pal_key := ui.key_from(root, "rail_pal")
	tray_toggle_key := ui.key_from(root, "tray_toggle")
	shortcut_btn_key := ui.key_from(root, "shortcut_btn")
	scratch_area_key := ui.key_from(root, "scratch_area")
	side_anim_key := ui.key_from(root, "side_anim")
	drawer_anim_key := ui.key_from(root, "drawer_anim")
	drop_anim_key := ui.key_from(root, "drop_anim")
	modal_close_key := ui.key_from(modal_key, "close")

	if ui.inert_scope(ctx, st.modal_st.open) {

		if !st.palette_open && ui.chord(ctx, ui.Chord_Spec{base = 'k', mods = ui.Mods_Ctrl}) {
			open_palette_choose(st)
		}

		side_target: f32 = st.sidebar_open ? 1 : 0
		side_k := ui.anim(ctx, side_anim_key, side_target, 110, 0.001)
		if side_k != side_target { ui.wake_next_frame(ctx) }
		drawer_target: f32 = st.drawer_open ? 1 : 0
		drawer_k := ui.anim(ctx, drawer_anim_key, drawer_target, 110, 0.001)
		if drawer_k != drawer_target { ui.wake_next_frame(ctx) }
		drop_over := ui.signal(ctx, drop_key).drop_hover
		drop_target: f32 = drop_over ? 1 : 0
		drop_k := ui.anim(ctx, drop_anim_key, drop_target, 90, 0.001)
		if drop_k != drop_target { ui.wake_next_frame(ctx) }

		min_side_w := ui.dp(ctx, 120)
		max_side_w := ui.dp(ctx, 360)
		min_drawer_h := ui.dp(ctx, 60)
		max_drawer_h := ui.dp(ctx, 280)
		if st.sidebar_w < min_side_w { st.sidebar_w = min_side_w }
		if st.sidebar_w > max_side_w { st.sidebar_w = max_side_w }
		if st.drawer_h < min_drawer_h { st.drawer_h = min_drawer_h }
		if st.drawer_h > max_drawer_h { st.drawer_h = max_drawer_h }

		if ui.column_scope(ctx, ui.Options{
			key = root, width = ui.fill(), height = ui.fill(),
			bg = theme.colors.background,
			clip = .Bound,
			font = theme.fonts.body,
			font_size = ui.dp(ctx, theme.text.body),
			text_color = theme.colors.on_surface,
		}) {

			if ui.row_scope(ctx, ui.Options{width = ui.fill(1), height = ui.fill(1), gap = 0}) {

				// Merged left rail (full height)
				if ui.column_scope(ctx, ui.Options{
					key = ui.key_from(root, "rail"),
					width = ui.sizing_fixed(ui.dp(ctx, 48)), height = ui.fill(1),
					bg = theme.colors.surface,
					pad = ui.dp_inset(ctx, 5, 8, 5, 8), gap = ui.dp(ctx, 8),
					cross = .Center,
				}) {
					ui.label(ctx, "WB", ui.Options{
						font_size = ui.dp(ctx, theme.text.caption), text_color = theme.colors.accent,
						wrap = .None, no_select = true,
					})
					if wdg.chip(ctx, rail_side_key, "S", st.sidebar_open) { st.sidebar_open = !st.sidebar_open }
					if wdg.chip(ctx, rail_drawer_key, "D", st.drawer_open) { st.drawer_open = !st.drawer_open }
					if wdg.chip(ctx, rail_pal_key, "K", st.palette_open) { open_palette_choose(st) }
				}

				// Right column: content + bottom drawer + status strip
				if ui.column_scope(ctx, ui.Options{width = ui.fill(1), height = ui.fill(1), gap = 0}) {

					if ui.row_scope(ctx, ui.Options{width = ui.fill(1), height = ui.fill(1), gap = 0}) {

						// Collapsible animated sidebar
						if side_k > 0.01 {
							side_full := ui.Px(f32(st.sidebar_w) * side_k)
							if ui.column_scope(ctx, ui.Options{
								key = sidebar_key,
								width = ui.sizing_fixed(side_full), height = ui.fill(1),
								bg = theme.colors.surface,
								clip = .Local,
								pad = ui.dp_inset(ctx, 10, 8, 10, 8), gap = ui.dp(ctx, 6),
							}) {
								if side_k > 0.25 {
									ui.label(ctx, "Explorer", ui.Options{
										font_size = ui.dp(ctx, theme.text.caption), text_color = theme.colors.on_surface_faint,
										wrap = .None, no_select = true,
									})
									active_file := -1
									if st.tab_count > 0 && st.active_tab >= 0 && st.active_tab < st.tab_count {
										active_file = st.tabs[st.active_tab]
									}
									for fi in 0..<len(TAB_TITLES) {
										file_key := ui.key_from_i(root, "explorer", u64(fi))
										sig := ui.signal(ctx, file_key)
										if sig.hovering { ui.cursor_request(ctx, .Hand) }
										is_active := fi == active_file
										row_bg := ui.Packed_Color(0)
										if is_active {
											row_bg = theme.colors.surface_selected
										} else if sig.hovering {
											row_bg = theme.colors.surface_hover
										}
										if ui.row_scope(ctx, ui.Options{
											key = file_key,
											width = ui.fill(1), height = ui.sizing_fit(),
											bg = row_bg,
											radius = ui.dp(ctx, theme.shapes.radius_s),
											clickable = true, focusable = true,
											pad = ui.dp_inset(ctx, 6, 3, 6, 3), cross = .Center,
											sem = ui.Sem_Opts{
												role = .List_Item,
												label = TAB_TITLES[fi],
												states = is_active ? ui.Sem_State{.Selected} : ui.Sem_State{},
											},
										}) {
											ui.label(ctx, TAB_TITLES[fi], ui.Options{
												font_size = ui.dp(ctx, theme.text.small),
												text_color = is_active ? theme.colors.on_surface : theme.colors.on_surface_dim,
												wrap = .None, no_select = true, hit = .Ignore,
											})
										}
										if sig.left_clicked || sig.activated {
											open_file(st, fi)
										}
									}

									wdg.divider(ctx)
									ui.label(ctx, "Network (Public API)", ui.Options{
										font_size = ui.dp(ctx, theme.text.caption), text_color = theme.colors.on_surface_faint,
										wrap = .None, no_select = true,
									})
									if wdg.button(ctx, ui.key_from(root, "net_get"), "GET /todos/1", .Ghost) {
										fire_public_request(st, http.Request{
											method = .Get,
											url    = "https://jsonplaceholder.typicode.com/todos/1",
										}, "GET /todos/1")
									}
									if wdg.button(ctx, ui.key_from(root, "net_post"), "POST /posts (JSON)", .Ghost) {
										Demo_Post :: struct { title: string `json:"title"`, body: string `json:"body"`, userId: int `json:"userId"` }
										p := Demo_Post{title = "chiib", body = "hello from chiib:http", userId = 1}
										fire_public_request(st, http.Request{
											method = .Post,
											url    = "https://jsonplaceholder.typicode.com/posts",
											body   = http.body_json(p),
										}, "POST /posts")
									}
									if wdg.button(ctx, ui.key_from(root, "net_404"), "GET httpbin 404", .Ghost) {
										fire_public_request(st, http.Request{
											method = .Get,
											url    = "https://httpbin.org/status/404",
										}, "GET 404")
									}
									if wdg.button(ctx, ui.key_from(root, "net_500"), "GET httpbin 500", .Ghost) {
										fire_public_request(st, http.Request{
											method = .Get,
											url    = "https://httpbin.org/status/500",
										}, "GET 500")
									}
									if len(st.active_calls) > 0 {
										wdg.text(ctx, fmt.tprintf("%d in flight…", len(st.active_calls)), .Caption)
									} else if st.last_http_len > 0 {
										wdg.text(ctx, string(st.last_http_status[:st.last_http_len]), .Caption)
									}
								}
							}
							so := wdg.sash_style_themed(ctx, &theme)
							so.key = side_sash_key
							so.vertical = true
							so.length = ui.sizing_fill(1)
							sres := wdg.sash(ctx, so, &st.side_sash)
							if sres.started { st.side_sash_base = st.sidebar_w }
							if sres.started || sres.changed || sres.ended {
								st.sidebar_w = clamp(st.side_sash_base + sres.offset, min_side_w, max_side_w)
							}
						}

						// Main pane column
						if ui.column_scope(ctx, ui.Options{key = main_key, width = ui.fill(1), height = ui.fill(1), gap = 0}) {

							// Tab bar
							if ui.row_scope(ctx, ui.Options{
								key = tab_bar_key,
								width = ui.fill(1), height = ui.sizing_fixed(ui.dp(ctx, 34)),
								bg = theme.colors.surface,
								pad = ui.dp_inset(ctx, 8, 4, 8, 4), gap = ui.dp(ctx, 4), cross = .End,
							}) {
								switch_tab := i32(-1)
								close_idx := i32(-1)
								menu_idx := i32(-1)
								menu_anchor_tab: u64
								for i in 0..<int(st.tab_count) {
									tab_key := ui.key_from_i(root, "tab", u64(i))
									tab_close_key := ui.key_from_i(root, "tab_close", u64(i))
									title := TAB_TITLES[st.tabs[i]]
									active := i32(i) == st.active_tab
									if ui.row_scope(ctx, ui.Options{
										key = tab_key, width = ui.sizing_fit(), height = ui.sizing_fit(),
										bg = active ? theme.colors.surface_raised : 0,
										radius = ui.dp(ctx, theme.shapes.radius_s),
										clickable = true, focusable = true,
										pad = ui.dp_inset(ctx, 10, 4, 6, 4), gap = ui.dp(ctx, 6), cross = .Center,
										sem = ui.Sem_Opts{
											role = .Tab,
											label = title,
											states = active ? ui.Sem_State{.Selected} : ui.Sem_State{},
										},
									}) {
										ui.label(ctx, title, ui.Options{
											font_size = ui.dp(ctx, theme.text.small),
											text_color = active ? theme.colors.on_surface : theme.colors.on_surface_dim,
											wrap = .None, no_select = true, hit = .Ignore,
										})
										csig := ui.signal(ctx, tab_close_key)
										if csig.hovering { ui.cursor_request(ctx, .Hand) }
										if ui.row_scope(ctx, ui.Options{
											key = tab_close_key, width = ui.sizing_fit(), height = ui.sizing_fit(),
											bg = csig.hovering ? theme.colors.surface_hover : 0,
											radius = ui.dp(ctx, theme.shapes.radius_s),
											clickable = true,
											pad = ui.dp_inset(ctx, 4, 0, 4, 0), cross = .Center, justify = .Center,
											sem = ui.Sem_Opts{role = .Button, label = "Close tab"},
										}) {
											ui.label(ctx, "×", ui.Options{
												font_size = ui.dp(ctx, theme.text.caption),
												text_color = csig.hovering ? theme.colors.on_surface : theme.colors.on_surface_faint,
												wrap = .None, no_select = true, hit = .Ignore,
											})
										}
										sig := ui.signal(ctx, tab_key)
										if sig.hovering { ui.cursor_request(ctx, .Hand) }
										if csig.left_clicked { close_idx = i32(i) }
										else if sig.left_clicked { switch_tab = i32(i) }
										if sig.middle_clicked { close_idx = i32(i) }
										if sig.right_pressed { menu_idx = i32(i); menu_anchor_tab = tab_key }
									}
								}
								if switch_tab >= 0 && switch_tab != st.active_tab {
									st.active_tab = switch_tab
									refind(st, false)
								}
								if close_idx >= 0 { close_tab(st, close_idx) }
								if menu_idx >= 0 {
									st.menu_open = true
									st.menu_anim = {}
									st.menu_tab_index = menu_idx
									st.menu_anchor_key = menu_anchor_tab
								}
							}

							// Find bar (property size scope drives the field and label)
							if wdg.text_size_scope(ctx, ui.dp(ctx, theme.text.small)) {
								if ui.row_scope(ctx, ui.Options{
									width = ui.fill(1), height = ui.sizing_fixed(ui.dp(ctx, 32)),
									pad = ui.dp_inset(ctx, 8, 2, 8, 2), gap = ui.dp(ctx, 6), cross = .Center,
								}) {
									wdg.text_small(ctx, "Find:", {wrap = .None, no_select = true})
									fo := wdg.text_input_default()
									fo.placeholder = "find in document"
									fres := wdg.text_input(ctx, find_key, ui.Options{
										width = ui.sizing_fixed(ui.dp(ctx, 220)), height = ui.sizing_fixed(ui.dp(ctx, 26)),
										bg = theme.colors.field, radius = ui.dp(ctx, theme.shapes.radius_s),
									}, fo, &st.find_st)
									query_now := string(st.find_st.text[:])
									if query_now != string(st.query[:]) {
										clear(&st.query)
										for i in 0..<len(query_now) { append(&st.query, query_now[i]) }
										refind(st, true)
									}
									if fres.committed { goto_next_match(st) }
									if wdg.chip(ctx, find_next_key, "Next", false) { goto_next_match(st) }
								}
							}

							// Drop target zone + drag-out chip
							if ui.column_scope(ctx, ui.Options{
								key = drop_key,
								width = ui.fill(1), height = ui.sizing_fixed(ui.dp(ctx, 72)),
								drop_target = true,
								bg = drop_over ? theme.colors.surface_selected : theme.colors.surface,
								border = drop_over ? theme.colors.accent : theme.colors.border,
								border_w = ui.dp(ctx, 1) + ui.Px(f32(ui.dp(ctx, 2)) * drop_k),
								radius = ui.dp(ctx, theme.shapes.radius_m),
								pad = ui.dp_inset(ctx, 10, 6, 10, 6), gap = ui.dp(ctx, 4),
							}) {
								if st.drop_text_len > 0 {
									ui.label(ctx, string(st.drop_text[:st.drop_text_len]), ui.Options{
										font_size = ui.dp(ctx, theme.text.small), text_color = theme.colors.on_surface,
									})
								} else {
									ui.label(ctx, "Drop a file or text here (URI list or UTF-8)", ui.Options{
										font_size = ui.dp(ctx, theme.text.small), text_color = theme.colors.on_surface_dim,
									})
								}
								drag_sig := wdg.chip_signal(ctx, drag_out_key, "Drag me out", false)
								ui.drag_source(ctx, drag_out_key, drag_sig, DRAG_OUT_TOKEN)
								if tok, ok := ui.take_drag_start(ctx); ok && tok == DRAG_OUT_TOKEN {
									payload_text := "dragged from chiib workbench"
									payloads := [?]pl.Drag_Payload{
										{mime = "text/plain;charset=utf-8", data = transmute([]u8)payload_text},
									}
									icon := pl.Drag_Icon{
										rgba = st.drag_icon[0:], w = 16, h = 16, hotspot_x = 8, hotspot_y = 8,
									}
									if sh.shell_start_drag(s, key, payloads[:], icon) {
										set_note(st, "drag started")
									} else {
										set_note(st, "drag start failed")
									}
								}
							}

							// Editor (or empty state when all tabs are closed)
							if ed := active_doc(st); ed != nil {
								res := wdg.editor(ctx, ed_key, ui.Options{
									width = ui.fill(1), height = ui.fill(1),
									bg = theme.colors.field, radius = ui.dp(ctx, theme.shapes.radius_s),
									font_size = ui.dp(ctx, theme.text.field),
								}, {}, ed)
								if res.changed && len(st.query) > 0 { refind(st, false) }
							} else {
								if ui.column_scope(ctx, ui.Options{
									width = ui.fill(1), height = ui.fill(1),
									bg = theme.colors.field, radius = ui.dp(ctx, theme.shapes.radius_s),
									justify = .Center, cross = .Center,
								}) {
									wdg.text_small(ctx, "No open tabs — click a file in the Explorer", {
										text_color = theme.colors.on_surface_dim,
										no_select = true,
									})
								}
							}

							// Bottom drawer sash + drawer
							if st.drawer_open || drawer_k > 0.01 {
								if st.drawer_open {
									dso := wdg.sash_style_themed(ctx, &theme)
									dso.key = drawer_sash_key
									dso.vertical = false
									dso.length = ui.sizing_fill(1)
									dres := wdg.sash(ctx, dso, &st.drawer_sash)
									if dres.started { st.drawer_sash_base = st.drawer_h }
									if dres.started || dres.changed || dres.ended {
										st.drawer_h = clamp(st.drawer_sash_base - dres.offset, min_drawer_h, max_drawer_h)
									}
								}
								dh := ui.Px(f32(st.drawer_h) * drawer_k)
								if dh > 1 {
									if ui.column_scope(ctx, ui.Options{
										key = drawer_key,
										width = ui.fill(1), height = ui.sizing_fixed(dh),
										bg = theme.colors.surface, clip = .Local,
										pad = ui.dp_inset(ctx, 10, 6, 10, 6), gap = ui.dp(ctx, 4),
									}) {
										if drawer_k > 0.25 {
											if ui.row_scope(ctx, ui.Options{
												width = ui.fill(1), height = ui.sizing_fit(),
												gap = ui.dp(ctx, 16), cross = .Start,
											}) {
												// Left: selection area sample
												if ui.column_scope(ctx, ui.Options{width = ui.fill(1), height = ui.sizing_fit(), gap = ui.dp(ctx, 3)}) {
													ui.label(ctx, "Selection area (drag to select; Ctrl+C copies):", ui.Options{
														font_size = ui.dp(ctx, theme.text.small), text_color = theme.colors.on_surface_dim,
													})
													if ui.selection_area_scope(ctx, ui.Options{
														key = scratch_area_key, width = ui.fill(1), height = ui.sizing_fit(),
													}) {
														if ui.column_scope(ctx, ui.Options{width = ui.fill(1), height = ui.sizing_fit(), gap = ui.dp(ctx, 2)}) {
															ui.label(ctx, "alpha beta gamma delta epsilon zeta eta theta", ui.Options{key = ui.key_from(root, "scratch_a"),
																font_size = ui.dp(ctx, theme.text.small), text_color = theme.colors.on_surface,
															})
															ui.label(ctx, "second line for cross-box selection", ui.Options{key = ui.key_from(root, "scratch_b"),
																font_size = ui.dp(ctx, theme.text.small), text_color = theme.colors.on_surface,
															})
														}
													}
												}
												// Right: typography showcase — alignment, spacing/line height,
												// hinted vs unhinted, rich text. It is its own selection area so
												// the showcase text and rich-text link are selectable; dragging
												// from a link still selects instead of clicking it.
												if ui.selection_area_scope(ctx, ui.Options{
													key = ui.key_from(root, "typography_area"),
													width = ui.fill(1), height = ui.sizing_fit(),
												}) {
													if ui.column_scope(ctx, ui.Options{width = ui.fill(1), height = ui.sizing_fit(), gap = ui.dp(ctx, 5)}) {
														ui.label(ctx, "Typography — tracking, alignment, hinting & rich text", ui.Options{key = ui.key_from(root, "typo_header"),
															font_size = ui.dp(ctx, theme.text.small), text_color = theme.colors.on_surface_dim,
															letter_spacing = f32(ui.dp(ctx, 1.21)), wrap = .None,
														})
														if ui.row_scope(ctx, ui.Options{
															width = ui.sizing_fit(), height = ui.sizing_fit(),
															gap = ui.dp(ctx, 6), cross = .Center,
														}) {
															ui.label(ctx, "Start", ui.Options{key = ui.key_from(root, "typo_start"),
																width = ui.sizing_fixed(ui.dp(ctx, 96)), height = ui.sizing_fixed(ui.dp(ctx, 24)),
																bg = theme.colors.surface_raised, radius = ui.dp(ctx, theme.shapes.radius_s),
																font_size = ui.dp(ctx, theme.text.small), text_color = theme.colors.on_surface,
																wrap = .None, text_align = ui.Align2{x = .Start, y = .Center},
															})
															ui.label(ctx, "Center", ui.Options{key = ui.key_from(root, "typo_center"),
																width = ui.sizing_fixed(ui.dp(ctx, 96)), height = ui.sizing_fixed(ui.dp(ctx, 24)),
																bg = theme.colors.surface_raised, radius = ui.dp(ctx, theme.shapes.radius_s),
																font_size = ui.dp(ctx, theme.text.small), text_color = theme.colors.on_surface,
																wrap = .None, text_align = ui.Align2{x = .Center, y = .Center},
															})
															ui.label(ctx, "End", ui.Options{key = ui.key_from(root, "typo_end"),
																width = ui.sizing_fixed(ui.dp(ctx, 96)), height = ui.sizing_fixed(ui.dp(ctx, 24)),
																bg = theme.colors.surface_raised, radius = ui.dp(ctx, theme.shapes.radius_s),
																font_size = ui.dp(ctx, theme.text.small), text_color = theme.colors.on_surface,
																wrap = .None, text_align = ui.Align2{x = .End, y = .Center},
															})
														}
														ui.label(ctx, "Wrapped paragraph with letter spacing and an explicit line height so wrapped rows stay evenly spaced across breaks.", ui.Options{key = ui.key_from(root, "typo_wrap"),
															width = ui.fill(1), height = ui.sizing_fit(), wrap = .Word,
															font_size = ui.dp(ctx, theme.text.small), text_color = theme.colors.on_surface_dim,
															letter_spacing = f32(ui.dp(ctx, 0.4)), line_height = ui.dp(ctx, 18),
														})
														hinted_px := ui.Px(f32(ui.dp(ctx, theme.text.body)) * 1.35)
														ui.label(ctx, "hinted: AVAVA 0123", ui.Options{key = ui.key_from(root, "typo_hinted"),
															font_size = hinted_px, text_color = theme.colors.on_surface,
															hinting = .Default, wrap = .None,
														})
														ui.label(ctx, "unhinted: AVAVA 0123", ui.Options{key = ui.key_from(root, "typo_unhinted"),
															font_size = hinted_px, text_color = theme.colors.on_surface,
															hinting = .Off, wrap = .None,
														})
														if ui.inline_scope(ctx, ui.Options{
															key = ui.key_from(root, "rich_text"),
															width = ui.fill(1), height = ui.sizing_fit(), wrap = .None,
															font_size = ui.dp(ctx, theme.text.small), text_color = theme.colors.on_surface,
														}) {
															ui.label(ctx, "Rich text: ", ui.Options{key = ui.key_from(root, "rich_prefix")})
															link_key := ui.key_from(root, "rich_link")
															ui.label(ctx, "accent", ui.Options{
																key = link_key, clickable = true, focusable = true,
																text_color = theme.colors.accent, underline = true,
																sem = ui.Sem_Opts{role = .Link, label = "accent"},
															})
															sig := ui.signal(ctx, link_key)
															if sig.hovering { ui.cursor_request(ctx, .Hand) }
															if sig.left_clicked || sig.activated { set_note(st, "rich link clicked") }
															ui.label_rich(ctx, &st.rich_text, ui.Options{key = ui.key_from(root, "rich_rest")})
														}
													}
												}
											}
										}
									}
								}
							}
						} // main column
					} // content row

					// Status strip with live count pills
					if ui.row_scope(ctx, ui.Options{
						key = ui.key_from(root, "status"),
						width = ui.fill(1), height = ui.sizing_fixed(ui.dp(ctx, 28)),
						bg = theme.colors.surface,
						pad = ui.dp_inset(ctx, 8, 2, 8, 2), gap = ui.dp(ctx, 8), cross = .Center,
					}) {
						tabs_buf: [64]byte
						status_pill(ctx, &theme, fmt.bprintf(tabs_buf[:], "tabs %d", st.tab_count))
						matches_buf: [64]byte
						status_pill(ctx, &theme, fmt.bprintf(matches_buf[:], "matches %d", len(st.matches)))
						if st.tray_on { st.tray_status = sh.shell_tray_status(s) }
						tray_buf: [64]byte
						if st.tray_on {
							status_pill(ctx, &theme, fmt.bprintf(tray_buf[:], "tray %s", tray_status_text(st.tray_status)))
						} else {
							status_pill(ctx, &theme, "tray off")
						}
						if wdg.toggle(ctx, tray_toggle_key, "Register tray", &st.tray_on) {
							apply_tray(s, st, st.tray_on)
						}
						if wdg.chip(ctx, shortcut_btn_key, "Bind shortcut", false) {
							bind_shortcuts(s, st)
						}
						short_buf: [96]byte
						if len(st.shortcut_bounds) > 0 {
							b := st.shortcut_bounds[0]
							if b.status == .Bound && len(b.trigger) > 0 {
								status_pill(ctx, &theme, fmt.bprintf(short_buf[:], "shortcut %s (%s)", status_text(b.status), b.trigger))
							} else {
								status_pill(ctx, &theme, fmt.bprintf(short_buf[:], "shortcut %s", status_text(b.status)))
							}
						} else {
							status_pill(ctx, &theme, "shortcut none")
						}
						scheme := sh.shell_color_scheme(s)
						st.color_scheme = scheme
						scheme_buf: [64]byte
						status_pill(ctx, &theme, fmt.bprintf(scheme_buf[:], "OS %s", scheme_text(scheme)))
						if st.note_len > 0 {
							status_pill(ctx, &theme, string(st.note[:st.note_len]))
						}
						if wdg.chip(ctx, stress_key, "Overlap stress", st.overlap) {
							st.overlap = !st.overlap
							if st.overlap {
								st.menu_open = true
								st.menu_anim = {}
								st.menu_anchor_key = stress_key
								st.menu_tab_index = -1
								if !st.palette_open { open_palette_choose(st) }
								st.modal_st.open = true
								st.tip_st.shown = true
								st.tip_st.over = stress_key
								st.tip_st.shown_at = wdg.Menu_At{anchor = stress_key, side = .Below, align = .Start}
								wdg.tooltip_set_label(&st.tip_st, "Overlap stress tooltip")
							} else {
								st.menu_open = false
								if st.palette_open { st.palette_open = false }
								if st.modal_st.open { wdg.modal_close(ctx, modal_key, &st.modal_st) }
								st.tip_st.shown = false
								set_note(st, "overlap stress off")
							}
						}
					}

				} // right column
			} // root row

			// Context menu (floats over content)
			if st.menu_open {
				mitems: [4]wdg.Menu_Item
				mitems_n := 0
				if st.menu_tab_index >= 0 {
					mitems[0] = wdg.menu_item("Close tab")
					mitems[1] = wdg.menu_item("Close others")
					mitems[2] = wdg.menu_item("Duplicate tab")
					mitems_n = 3
				} else {
					mitems[0] = wdg.menu_item("Open all overlays")
					mitems[1] = wdg.menu_item("Close all overlays")
					mitems_n = 2
				}
				mout := wdg.menu(ctx, menu_key, wdg.Menu_At{anchor = st.menu_anchor_key, side = .Below, align = .Start}, mitems[:mitems_n], {}, &st.menu_anim)
				switch mout.kind {
				case .Chosen:
					if st.menu_tab_index >= 0 {
						switch mout.index {
						case 0: close_tab(st, st.menu_tab_index)
						case 1: close_other_tabs(st, st.menu_tab_index)
						case 2: duplicate_tab(st, st.menu_tab_index)
						}
					} else {
						if mout.index == 0 {
							st.overlap = true
							if !st.palette_open { open_palette_choose(st) }
							st.modal_st.open = true
							set_note(st, "overlays open")
						} else {
							st.overlap = false
							st.palette_open = false
							if st.modal_st.open { wdg.modal_close(ctx, modal_key, &st.modal_st) }
							st.tip_st.shown = false
							set_note(st, "overlays closed")
						}
					}
					st.menu_open = false
				case .Dismissed:
					st.menu_open = false
				case .Open:
				}
			}

			// Palette (choose / text)
			if st.palette_open {
				pout: wdg.Palette_Outcome
				if st.palette_st.purpose.kind == .Text {
					pout = wdg.palette(ctx, pal_key, nil, {}, &st.palette_st)
				} else {
					show_tabs_on := false
					if ed := active_doc(st); ed != nil { show_tabs_on = ed.show_tabs }
					entries := [?]wdg.Palette_Entry{
						{title = "Toggle sidebar", hint = "S", has_toggle = true, on = st.sidebar_open},
						{title = "Toggle bottom drawer", hint = "D", has_toggle = true, on = st.drawer_open},
						{title = "Toggle tray", hint = "T", has_toggle = true, on = st.tray_on},
						{title = "Toggle visible tabs", hint = "Tab", has_toggle = true, on = show_tabs_on},
						{title = "Add note (text prompt)", hint = "Ctrl+K"},
						{title = "Toggle overlap stress", hint = "!"},
					}
					pout = wdg.palette(ctx, pal_key, entries[:], {}, &st.palette_st)
				}
				switch pout.kind {
				case .Chosen:
					switch pout.index {
					case 0: st.sidebar_open = !st.sidebar_open; st.palette_open = false
					case 1: st.drawer_open = !st.drawer_open; st.palette_open = false
					case 2:
						st.tray_on = !st.tray_on
						apply_tray(s, st, st.tray_on)
						st.palette_open = false
					case 3:
						if ed := active_doc(st); ed != nil {
							ed.show_tabs = !ed.show_tabs
							set_note(st, ed.show_tabs ? "visible tabs on" : "visible tabs off")
						}
						st.palette_open = false
					case 4: open_palette_text(st, "note text", "Add note")
					case 5:
						st.overlap = !st.overlap
						if st.overlap { st.modal_st.open = true }
						st.palette_open = false
					}
				case .Submitted:
					set_drop_text(st, pout.text)
					set_note(st, "note submitted")
					st.palette_open = false
				case .Dismissed:
					st.palette_open = false
				case .Open, .Rebind:
				}
			}

			// Tooltip anchored to the stress button (forced while stress is on)
			tip := wdg.Tip{}
			has_tip := ui.hovered(ctx, stress_key)
			if has_tip {
				tip = wdg.Tip{at = wdg.Menu_At{anchor = stress_key, side = .Above, align = .End}, text = "Open editor + menu + palette + tooltip + modal"}
			}
			if st.overlap {
				has_tip = true
				tip = wdg.Tip{at = wdg.Menu_At{anchor = stress_key, side = .Above, align = .End}, text = "Overlap stress (modal may suppress this tip)"}
			}
			wdg.tooltip(ctx, tip_key, &st.tip_st, tip, has_tip)

		}

		// Modal (quit/overlap card)
		close_now := false
		modal_outcome: wdg.Modal_Outcome
		if wdg.modal_scope(ctx, modal_key, &st.modal_st, &modal_outcome) {
			wdg.text_title(ctx, "Workbench modal")
			wdg.text_small(ctx, "Arbitration check: background UI and other overlays are inert while this card is open.", {
				text_color = theme.colors.on_surface_dim,
			})
			if ui.row_scope(ctx, ui.Options{width = ui.sizing_fit(), height = ui.sizing_fit(), gap = ui.dp(ctx, 8), cross = .Center}) {
				close_now = wdg.chip(ctx, modal_close_key, "Close", false)
			}
		}
		if close_now || modal_outcome == .Dismissed {
			wdg.modal_close(ctx, modal_key, &st.modal_st)
			if !st.menu_open && !st.palette_open { st.overlap = false }
			set_note(st, "modal closed")
		}

		if st.overlap && !st.modal_st.open && !st.menu_open && !st.palette_open {
			st.overlap = false
		}

	} // root column
}

when #config(CHIIB_HOT, false) {
	@(private = "file")
	hot_state: State

	@(export)
	chiib_hot_init :: proc(api: ^hot.Host_Api) -> bool {
		if !hot.check_abi(api) { return false }
		hot.bind(api)
		alloc := hot.allocator()
		hot_state.query.allocator = alloc
		hot_state.matches.allocator = alloc
		hot.keep(&hot_state, "state")
		if !hot_state.docs_inited {
			ui.rich_text_init(&hot_state.rich_text, alloc)
		}
		if dl := hot.default_logger(); dl.procedure != nil {
			context.logger = dl
		}
		workbench_http_init(&hot_state, alloc)
		if sh.handle_window_count(sh.shell_handle(api.shell)) == 0 {
			_, err := hot.open_window("chiib workbench (hot)", "chiib-workbench", 1120, 720)
			if err != .None { return false }
		}
		return true
	}

	@(export)
	chiib_hot_frame :: proc(s: ^sh.Shell, key: sh.Window_Key, ctx: ^ui.Context) {
		if dl := hot.default_logger(); dl.procedure != nil {
			context.logger = dl
		}
		build(s, key, ctx, &hot_state)
	}

	@(export)
	chiib_hot_shutdown :: proc() {
		workbench_http_shutdown(&hot_state)
	}
} else {
	main :: proc() {
		font_path := ""
		if env := os.get_env_alloc("CHIIB_FONT", context.allocator); env != "" {
			font_path = env
		}
		pref, ok_pref := sh.backend_from_args(os.args)
		if !ok_pref {
			fmt.eprintln("workbench: invalid --backend (expected auto|vulkan|software)")
			os.exit(1)
		}
		s: sh.Shell
		if err := sh.shell_init_with_config(&s, context.allocator, font_path, sh.Shell_Config{backend = pref}); err != .None {
			fmt.eprintf("workbench: shell init failed (%v)\n", err)
			os.exit(1)
		}
		defer sh.shell_deinit(&s)

		key, err := sh.shell_open_window(&s, "chiib workbench", "chiib-workbench", 1120, 720, .Opaque)
		if err != .None {
			fmt.eprintf("workbench: window failed (%v)\n", err)
			os.exit(1)
		}

		st: State
		st.query.allocator = context.allocator
		st.matches.allocator = context.allocator
		ui.rich_text_init(&st.rich_text, context.allocator)
		workbench_http_init(&st, context.allocator)
		defer {
			workbench_http_shutdown(&st)
			ui.rich_text_destroy(&st.rich_text)
			if st.docs_inited {
				for i in 0..<len(st.docs) {
					wdg.editor_state_destroy(&st.docs[i])
				}
			}
			delete(st.find_st.text)
			delete(st.query)
			delete(st.matches)
			if st.palette_open { wdg.palette_state_destroy(&st.palette_st) }
			wdg.tooltip_destroy(&st.tip_st)
		}

		run_err := sh.shell_run_multi(&s, &st, build, nil, on_app_event)
		if run_err != .None {
			fmt.eprintf("workbench: run failed (%v)\n", run_err)
			os.exit(1)
		}
		_ = key
	}
}
