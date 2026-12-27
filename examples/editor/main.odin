package main

// editor — multi-line SQL code editor over a sample schema script with
// keyword highlighting, find bar (ui.find feeding editor marks + reveal),
// and line-wrap / read-only toggles using widgets.editor and buffer.Document.

import "core:fmt"
import "core:os"
import ui "chiib:ui"
import wdg "chiib:widgets"
import buf "chiib:buffer"
import sh "chiib:shell"

SQL :: `select c.id_contrato, c.sucursal, s.nombre
from contratos c
join suscriptores s on s.id = c.id_suscriptor
where c.tipo = 11 and c.estatus in ('CON', 'ACT')
  and s.nombre like '%perez%'
order by c.id_contrato
go
update contratos set estatus = 'POR'
where id_contrato = 42
select * from movimientos where id_contrato = 42
`

KEYWORDS := [?]string{
	"select", "from", "where", "join", "on", "and", "or", "in", "like",
	"order", "by", "update", "set", "go", "insert", "into", "values",
	"delete", "as", "not", "null",
}

State :: struct {
	ed:       wdg.Editor_State,
	find_st:  wdg.Text_Input_State,
	query:    [dynamic]u8,
	matches:  [dynamic]ui.Find_Match,
	match_i:  i32,
	ro_on:    bool,
	inited:   bool,
	root_key: u64,
	status:   [128]byte,
}



is_word_char :: proc(b: u8) -> bool {
	return (b >= 'a' && b <= 'z') || (b >= 'A' && b <= 'Z') ||
		(b >= '0' && b <= '9') || b == '_'
}

is_keyword :: proc(word: string) -> bool {
	for kw in KEYWORDS {
		if len(word) != len(kw) { continue }
		same := true
		for i in 0..<len(word) {
			a := word[i]
			b := kw[i]
			if a >= 'A' && a <= 'Z' { a += 32 }
			if b >= 'A' && b <= 'Z' { b += 32 }
			if a != b { same = false; break }
		}
		if same { return true }
	}
	return false
}

// recolor scans the document for keywords and sets highlight spans
// (sorted, apart — the scan emits them in order). Strings get a
// dimmer tint. Runs on init and after each edit settles.
recolor :: proc(st: ^State) -> bool {
	doc := &st.ed.doc
	text := buf.document_text(doc)
	defer delete(text)
	spans := make([dynamic]wdg.Editor_Highlight)
	defer delete(spans)
	kw_col := ui.pack_srgb8(140, 190, 255, 255)
	str_col := ui.pack_srgb8(170, 210, 160, 255)
	i := 0
	for i < len(text) {
		b := text[i]
		if b == '\'' {
			j := i + 1
			for j < len(text) && text[j] != '\'' && text[j] != '\n' { j += 1 }
			if j < len(text) && text[j] == '\'' { j += 1 }
			if j > i { append(&spans, wdg.Editor_Highlight{lo = i32(i), hi = i32(j), color = str_col}) }
			i = j
			continue
		}
		if is_word_char(b) && (i == 0 || !is_word_char(text[i-1])) {
			j := i
			for j < len(text) && is_word_char(text[j]) { j += 1 }
			if is_keyword(text[i:j]) {
				append(&spans, wdg.Editor_Highlight{lo = i32(i), hi = i32(j), color = kw_col})
			}
			i = j
			continue
		}
		i += 1
	}
	if len(spans) == 0 {
		wdg.editor_set_highlights(&st.ed, nil)
		return false
	}
	wdg.editor_set_highlights(&st.ed, spans[:])
	return true
}

refind :: proc(st: ^State, move_selection := true) {
	clear(&st.matches)
	q := string(st.query[:])
	if len(q) == 0 {
		wdg.editor_set_marks(&st.ed, nil)
		st.match_i = 0
		return
	}
	ui.find_in_document(&st.ed.doc, st.root_key, q, &st.matches)
	marks := make([dynamic]wdg.Editor_Mark, 0, len(st.matches))
	defer delete(marks)
	for m in st.matches {
		append(&marks, wdg.Editor_Mark{lo = m.start.byte, hi = m.end.byte})
	}
	wdg.editor_set_marks(&st.ed, marks[:])
	st.match_i = 0
	if move_selection && len(st.matches) > 0 {
		m := st.matches[0]
		buf.document_set_selection(&st.ed.doc, int(m.start.byte), int(m.end.byte))
		wdg.editor_reveal_selection(&st.ed)
	}
}

goto_next :: proc(st: ^State) {
	if len(st.matches) == 0 { return }
	st.match_i = (st.match_i + 1) % i32(len(st.matches))
	m := st.matches[st.match_i]
	buf.document_set_selection(&st.ed.doc, int(m.start.byte), int(m.end.byte))
	wdg.editor_reveal_selection(&st.ed)
}

toggle_button :: proc(ctx: ^ui.Context, key: u64, label: string, on: bool, w: ui.Px) -> bool {
	bg := ui.pack_srgb8(52, 58, 70, 255)
	if on { bg = ui.pack_srgb8(70, 95, 150, 255) }
	if ui.hovered(ctx, key) {
		bg = ui.pack_srgb8(70, 78, 96, 255)
		ui.cursor_request(ctx, .Hand)
	}
	clicked := ui.signal(ctx, key).left_clicked
	if ui.row_scope(ctx, ui.Options{
		key = key, width = ui.fixed(w), height = ui.fixed(ui.dp(ctx, 28)),
		bg = bg, clickable = true, focusable = true, radius = ui.dp(ctx, 5),
		pad = ui.dp_inset(ctx, 10, 4, 10, 4), cross = .Center,
	}) {
		ui.label(ctx, label, ui.Options{font_size = ui.dp(ctx, 13), text_color = ui.rgb(225, 228, 235), wrap = .None, no_select = true})
	}
	return clicked
}

build :: proc(ctx: ^ui.Context, state_raw: rawptr) {
	st := cast(^State)state_raw
	if !st.inited {
		st.root_key = ui.key_from(0, "editor")
		st.ed = wdg.editor_state_new(SQL)
		st.inited = true
		_ = recolor(st)
	}

	root := st.root_key
	ed_key := ui.key_from(root, "edit")
	find_key := ui.key_from(root, "find")
	wrap_key := ui.key_from(root, "wrap")
	ro_key := ui.key_from(root, "ro")
	if ui.column_scope(ctx, ui.Options{key = root, width = ui.fill(), height = ui.fill(),
		bg = ui.rgb(28, 30, 36), pad = ui.pad_all(ui.dp(ctx, 12)), gap = ui.dp(ctx, 8),
		font_size = ui.dp(ctx, 14), text_color = ui.rgb(220, 224, 232)}) {

		// find bar row
		if ui.row_scope(ctx, ui.Options{key = ui.key_from(root, "findbar"), width = ui.fill(), height = ui.fixed(ui.dp(ctx, 30)), gap = ui.dp(ctx, 8), cross = .Center}) {
			ui.label(ctx, "Find:", ui.Options{text_color = ui.rgb(200, 205, 215), wrap = .None})
			fopts := wdg.text_input_default()
			fopts.placeholder = "type to search the document"
			fres := wdg.text_input(ctx, find_key, ui.Options{
				width = ui.fixed(ui.dp(ctx, 240)), height = ui.fixed(ui.dp(ctx, 28)), radius = ui.dp(ctx, 5),
				bg = ui.rgb(20, 22, 28), text_color = ui.rgb(220, 224, 232),
			}, fopts, &st.find_st)
			query_now := string(st.find_st.text[:])
			if query_now != string(st.query[:]) {
				clear(&st.query)
				for i in 0..<len(query_now) { append(&st.query, query_now[i]) }
				refind(st)
			}
			if fres.committed { goto_next(st) }
			ui.label(ctx, fmt.bprintf(st.status[:], "matches: %d", len(st.matches)),
				ui.Options{font_size = ui.dp(ctx, 13), text_color = ui.rgb(150, 158, 170), wrap = .None})
			wrap_lbl := "wrap: off"
			switch st.ed.wrap {
			case .None: wrap_lbl = "wrap: off"
			case .Word: wrap_lbl = "wrap: word"
			case .Char: wrap_lbl = "wrap: char"
			}
			if toggle_button(ctx, wrap_key, wrap_lbl, st.ed.wrap != .None, ui.dp(ctx, 96)) {
				switch st.ed.wrap {
				case .None: st.ed.wrap = .Word
				case .Word: st.ed.wrap = .Char
				case .Char: st.ed.wrap = .None
				}
			}
			if toggle_button(ctx, ro_key, "read-only", st.ro_on, ui.dp(ctx, 92)) {
				st.ro_on = !st.ro_on
				st.ed.read_only = st.ro_on
			}
		}

		eo := wdg.Editor_Style{
			plain_bg = ui.pack_srgb8(18, 20, 26, 255),
			text_color = ui.pack_srgb8(215, 220, 230, 255),
			selection = ui.pack_srgb8(55, 95, 180, 170),
			mark = ui.pack_srgb8(205, 180, 70, 110),
			selection_text = ui.pack_srgb8(255, 255, 255, 255),
			caret = ui.pack_srgb8(130, 195, 255, 255),
		}
		res := wdg.editor(ctx, ed_key, ui.Options{
			width = ui.fill(), height = ui.fill(),
			bg = ui.rgb(18, 20, 26), radius = ui.dp(ctx, 6), font_size = ui.dp(ctx, 15),
		}, eo, &st.ed)
		if res.changed {
			// highlights/marks pause on edit (version gate); recolor now,
			// re-run find marks against the new version
			_ = recolor(st)
			if len(st.query) > 0 { refind(st, false) }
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
		fmt.eprintln("editor: invalid --backend (expected auto|vulkan|software)")
		os.exit(1)
	}
	s: sh.Shell
	if err := sh.shell_init_with_config(&s, context.allocator, font_path, sh.Shell_Config{backend = pref}); err != .None {
		fmt.eprintf("editor: shell init failed (%v) — check font path %s\n", err, font_path)
		os.exit(1)
	}
	defer sh.shell_deinit(&s)
	if err := sh.open_window(&s, "chiib editor", "chiib-editor", 820, 520); err != .None {
		fmt.eprintf("editor: window failed (%v)\n", err)
		os.exit(1)
	}
	st: State
	defer {
		if st.inited { wdg.editor_state_destroy(&st.ed) }
		delete(st.find_st.text)
		delete(st.query)
		delete(st.matches)
	}
	if err := sh.run(&s, build, &st); err != .None {
		fmt.eprintf("editor: run failed (%v)\n", err)
		os.exit(1)
	}
}
