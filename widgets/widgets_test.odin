package widgets

import "core:mem"
import "core:testing"
import ui "chiib:ui"
import text "chiib:text"

wctx :: proc() -> ui.Context {
	return ui.Context{measure_proc = mock_measure, measure_font_size = 16, scale = 1, motion_scale = 1}
}

ANCHOR :: u64(0xA11C801)
MENU_KEY :: u64(0x3E11)

find_node_index :: proc(ctx: ^ui.Context, key: u64) -> i32 {
	t := ui.cur_tree(ctx)
	for i in 0..<len(t.nodes) {
		if t.nodes[i].key == key { return i32(i) }
	}
	return -1
}

widget_center :: proc(ctx: ^ui.Context, key: u64) -> ui.Vec2 {
	r, ok := ui.last_rect(ctx, key)
	if !ok { return {} }
	return {r.x + r.w * 0.5, r.y + r.h * 0.5}
}

@(test)
test_menu_choice_gated_on_fade :: proc(t: ^testing.T) {
	ctx := wctx()
	defer ui.destroy_context(&ctx)
	style := menu_style_default(&ctx)
	anim: Menu_Anim
	items := []Menu_Item{menu_item("Left"), menu_item("Right")}
	outcome := menu_outcome_open()

	frame :: proc(ctx: ^ui.Context, anim: ^Menu_Anim, style: Menu_Style, items: []Menu_Item, now: i64) -> Menu_Outcome {
		ui.begin_frame(ctx, {400, 300}, 1, now)
		ui.row(ctx, ui.Options{width = ui.sizing_fixed(400), height = ui.sizing_fixed(300)})
		ui.box(ctx, ui.Options{key = ANCHOR, width = ui.sizing_fixed(60), height = ui.sizing_fixed(20), clickable = true})
		out := menu(ctx, MENU_KEY, Menu_At{anchor = ANCHOR, side = .Below, align = .Start}, items, style, anim)
		ui.end(ctx)
		_ = ui.end_frame(ctx)
		return out
	}

	for i in 0..<40 { outcome = frame(&ctx, &anim, style, items, i64(i * 16)) }
	testing.expect(t, outcome.kind == .Open, "still open before any press")
	menu_idx := find_node_index(&ctx, MENU_KEY)
	testing.expect(t, menu_idx >= 0)
	if menu_idx >= 0 {
		testing.expect(t, ctx.walk_alpha[menu_idx] > 0.95, "faded in to full alpha")
	}

	row1_key := ui.key_from_i(MENU_KEY, "row", 1)
	row1_idx := find_node_index(&ctx, row1_key)
	testing.expect(t, row1_idx >= 0)
	if row1_idx < 0 { return }
	r1 := ui.cur_tree(&ctx).rects[row1_idx]
	center := ui.Vec2{r1.x + r1.w * 0.5, r1.y + r1.h * 0.5}
	ui.push_event(&ctx, ui.Event{kind = .Press, pos = center, button = .Left})
	_ = frame(&ctx, &anim, style, items, 700)
	ui.push_event(&ctx, ui.Event{kind = .Release, pos = center, button = .Left})
	outcome = frame(&ctx, &anim, style, items, 716)
	testing.expect(t, outcome.kind == .Open, "choice answers only after fade")
	for i in 0..<40 {
		outcome = frame(&ctx, &anim, style, items, 732 + i64(i * 16))
		if outcome.kind != .Open { break }
	}
	testing.expect(t, outcome.kind == .Chosen, "menu reports Chosen strictly")
	testing.expect(t, outcome.kind == .Chosen && outcome.index == 1, "second row chosen")

	anim2: Menu_Anim
	for i in 0..<10 { _ = frame(&ctx, &anim2, style, items, 1200 + i64(i * 16)) }
	ui.push_event(&ctx, ui.Event{kind = .Key, code = .Escape})
	outcome = frame(&ctx, &anim2, style, items, 1400)
	for i in 0..<40 {
		outcome = frame(&ctx, &anim2, style, items, 1416 + i64(i * 16))
		if outcome.kind != .Open { break }
	}
	testing.expect(t, outcome.kind == .Dismissed, "escape dismisses")
}

@(test)
test_menu_fade_alpha_on_body :: proc(t: ^testing.T) {
	ctx := wctx()
	defer ui.destroy_context(&ctx)
	style := menu_style_default(&ctx)
	anim: Menu_Anim
	items := []Menu_Item{menu_item("A")}
	frame :: proc(ctx: ^ui.Context, anim: ^Menu_Anim, style: Menu_Style, items: []Menu_Item, now: i64) {
		ui.begin_frame(ctx, {400, 300}, 1, now)
		ui.row(ctx, ui.Options{width = ui.sizing_fixed(400), height = ui.sizing_fixed(300)})
		ui.box(ctx, ui.Options{key = ANCHOR, width = ui.sizing_fixed(60), height = ui.sizing_fixed(20), clickable = true})
		_ = menu(ctx, MENU_KEY, Menu_At{anchor = ANCHOR, side = .Below, align = .Start}, items, style, anim)
		ui.end(ctx)
		_ = ui.end_frame(ctx)
	}
	frame(&ctx, &anim, style, items, 0)
	frame(&ctx, &anim, style, items, 16)
	idx := find_node_index(&ctx, MENU_KEY)
	testing.expect(t, idx >= 0)
	if idx >= 0 {
		a := ctx.walk_alpha[idx]
		testing.expect(t, a > 0 && a < 1, "popup body alpha fades with the container")
	}
}

@(test)
test_tooltip_rest_switch_mute :: proc(t: ^testing.T) {
	ctx := wctx()
	defer ui.destroy_context(&ctx)
	style := tooltip_style_default(&ctx)
	st: Tooltip_State
	defer tooltip_destroy(&st)
	K1 :: u64(0x711)
	K2 :: u64(0x712)
	TIP_KEY :: u64(0x71F)

	frame :: proc(ctx: ^ui.Context, st: ^Tooltip_State, style: Tooltip_Style, now: i64) {
		ui.begin_frame(ctx, {400, 300}, 1, now)
		ui.row(ctx, ui.Options{width = ui.sizing_fixed(400), height = ui.sizing_fixed(300)})
		ui.box(ctx, ui.Options{key = 0x711, width = ui.sizing_fixed(30), height = ui.sizing_fixed(20), clickable = true})
		ui.box(ctx, ui.Options{key = 0x712, width = ui.sizing_fixed(30), height = ui.sizing_fixed(20), clickable = true})
		tip := Tip{}
		has := false
		if ui.hovered(ctx, 0x711) { tip = Tip{at = Menu_At{anchor = 0x711, side = .Above, align = .Start}, text = "first"}; has = true }
		if ui.hovered(ctx, 0x712) { tip = Tip{at = Menu_At{anchor = 0x712, side = .Above, align = .Start}, text = "second"}; has = true }
		tooltip(ctx, TIP_KEY, st, tip, has, style)
		ui.end(ctx)
		_ = ui.end_frame(ctx)
	}
	_ = K1; _ = K2

	frame(&ctx, &st, style, 0)
	frame(&ctx, &st, style, 16)
	ui.push_event(&ctx, ui.Event{kind = .Move, pos = {5, 5}})
	for i in 0..<10 { frame(&ctx, &st, style, 32 + i64(i * 16)) }
	testing.expect(t, !tooltip_visible(&st), "nothing before the 400ms rest")
	for i in 0..<40 { frame(&ctx, &st, style, 200 + i64(i * 16)) }
	testing.expect(t, tooltip_visible(&st), "opens after the rest")
	{
		lbl, ok := tooltip_label(&st)
		testing.expect(t, ok && lbl == "first")
	}

	ui.push_event(&ctx, ui.Event{kind = .Move, pos = {35, 5}})
	frame(&ctx, &st, style, 900)
	frame(&ctx, &st, style, 916)
	lbl, ok := tooltip_label(&st)
	testing.expect(t, ok && lbl == "second", "switches without a new rest")

	ui.push_event(&ctx, ui.Event{kind = .Press, pos = {35, 5}, button = .Right})
	frame(&ctx, &st, style, 932)
	for i in 0..<30 { frame(&ctx, &st, style, 948 + i64(i * 16)) }
	testing.expect(t, !tooltip_visible(&st), "press muted it away")
	ui.push_event(&ctx, ui.Event{kind = .Release, pos = {35, 5}, button = .Right})
	ui.push_event(&ctx, ui.Event{kind = .Move, pos = {300, 250}})
	for i in 0..<5 { frame(&ctx, &st, style, 1500 + i64(i * 16)) }
	testing.expect(t, !tooltip_visible(&st), "stays gone off-anchor")
}

@(test)
test_chip_click_and_active :: proc(t: ^testing.T) {
	ctx := wctx()
	defer ui.destroy_context(&ctx)
	now: i64 = 0
	frame_chip :: proc(ctx: ^ui.Context, now: i64, active: bool) -> bool {
		ui.begin_frame(ctx, {400, 200}, 1, now)
		ui.row(ctx, ui.Options{width = ui.sizing_fixed(400), height = ui.sizing_fixed(200)})
		clicked := chip(ctx, 0xC411, "Toggle", active, chip_style_default(ctx))
		ui.end(ctx)
		_ = ui.end_frame(ctx)
		return clicked
	}
	_ = frame_chip(&ctx, now, false)
	ui.push_event(&ctx, ui.Event{kind = .Press, pos = {5, 5}, button = .Left})
	_ = frame_chip(&ctx, 16, false)
	ui.push_event(&ctx, ui.Event{kind = .Release, pos = {5, 5}, button = .Left})
	testing.expect(t, frame_chip(&ctx, 32, false), "click reports true")
	testing.expect(t, !frame_chip(&ctx, 48, true), "no click without press")
}

@(test)
test_chip_hover_requests_hand_cursor :: proc(t: ^testing.T) {
	ctx := wctx()
	defer ui.destroy_context(&ctx)
	frame_chip :: proc(ctx: ^ui.Context, now: i64) {
		ui.begin_frame(ctx, {400, 200}, 1, now)
		ui.row(ctx, ui.Options{width = ui.sizing_fixed(400), height = ui.sizing_fixed(200)})
		_ = chip(ctx, 0xC412, "Toggle", false, chip_style_default(ctx))
		ui.end(ctx)
		_ = ui.end_frame(ctx)
	}
	frame_chip(&ctx, 0)
	ui.push_event(&ctx, ui.Event{kind = .Move, pos = {5, 5}})
	frame_chip(&ctx, 16)
	testing.expect(t, ctx.cursor_requested, "hover requests a cursor")
	testing.expect(t, ctx.cursor_shape == .Hand, "hover requests the hand cursor")
}

@(test)
test_fuzzy_match_scores_and_spans :: proc(t: ^testing.T) {
	spans: [dynamic]ui.Text_Span
	defer delete(spans)

	m := fuzzy_match("", "abc")
	testing.expect(t, m.matched && m.score == 0, "empty query matches with score 0")
	testing.expect(t, len(spans) == 0, "empty query appends no spans")

	lit := ui.rgb(10, 20, 30)
	m = fuzzy_match("dock", "Dock to the left", &spans, lit)
	testing.expect(t, m.matched)
	testing.expect(t, len(spans) == 1, "consecutive letters coalesce into one span")
	if len(spans) == 1 {
		testing.expect(t, spans[0].start == 0 && spans[0].end == 4 && spans[0].color == lit)
	}

	e := fuzzy_match("ab", "ab").score
	p := fuzzy_match("ab", "abcd").score
	w := fuzzy_match("ab", "a b").score
	s := fuzzy_match("ab", "xaxb").score
	testing.expect(t, e > p, "exact beats prefix")
	testing.expect(t, p > w, "prefix beats word-boundary scatter")
	testing.expect(t, w > s, "word-boundary beats interior scatter")

	bad := fuzzy_match("xyz", "abc", &spans, lit)
	testing.expect(t, !bad.matched && len(spans) == 1, "failed match leaves spans untouched")

	clear(&spans)
	u := fuzzy_match("é", "café", &spans, lit)
	testing.expect(t, u.matched)
	testing.expect(t, len(spans) == 1)
	if len(spans) == 1 {
		testing.expect(t, spans[0].start == 3 && spans[0].end == 5, "UTF-8 byte span covers both bytes")
	}
}

PAL_HOST :: u64(0x9A1E770)
PAL_INV :: u64(0x9A1E771)
PAL_KEY :: u64(0x9A1E77E)

palette_frame :: proc(ctx: ^ui.Context, entries: []Palette_Entry, style: Palette_Style, st: ^Palette_State, now: i64) -> Palette_Outcome {
	ui.begin_frame(ctx, {480, 320}, 1, now)
	ui.column(ctx, ui.Options{key = PAL_HOST, width = ui.sizing_fixed(480), height = ui.sizing_fixed(320)})
	ui.box(ctx, ui.Options{key = PAL_INV, width = ui.sizing_fixed(120), height = ui.sizing_fixed(28), clickable = true, focusable = true})
	out := palette(ctx, PAL_KEY, entries, style, st)
	ui.end(ctx)
	_ = ui.end_frame(ctx)
	return out
}

@(test)
test_palette_filter_keyboard_and_spans :: proc(t: ^testing.T) {
	ctx := wctx()
	ui.keymap_init(&ctx)
	defer ui.destroy_context(&ctx)
	style := palette_style_default(&ctx)
	st: Palette_State
	defer palette_state_destroy(&st)
	entries := []Palette_Entry{
		{title = "Close tab"},
		{title = "Toggle panel: Pulsar"},
		{title = "Zoom pane"},
		{title = "Reload"},
	}
	// establish invoker focus first
	ui.begin_frame(&ctx, {480, 320}, 1, 0)
	ui.column(&ctx, ui.Options{key = PAL_HOST, width = ui.sizing_fixed(480), height = ui.sizing_fixed(320)})
	ui.box(&ctx, ui.Options{key = PAL_INV, width = ui.sizing_fixed(120), height = ui.sizing_fixed(28), clickable = true, focusable = true})
	ui.set_focus(&ctx, PAL_INV)
	ui.end(&ctx)
	_ = ui.end_frame(&ctx)

	out := palette_frame(&ctx, entries, style, &st, 16)
	testing.expect(t, out.kind == .Open)
	query_key := palette_query_key(PAL_KEY)
	testing.expect(t, ctx.focus_id_prev == query_key || ctx.focus_id == query_key, "focus pins to query")
	out = palette_frame(&ctx, entries, style, &st, 32)

	// type "pane": Zoom pane should rank first with a highlighted span
	ui.push_event(&ctx, ui.Event{kind = .Text, text = "pane"})
	out = palette_frame(&ctx, entries, style, &st, 48)
	testing.expect(t, out.kind == .Open)
	row_zoom := ui.key_from_i(PAL_KEY, "row", 2)
	row_idx := find_node_index(&ctx, row_zoom)
	testing.expect(t, row_idx >= 0)
	if row_idx >= 0 {
		tt := ui.cur_tree(&ctx)
		title_node := tt.nodes[row_idx].first
		ei := tt.nodes[title_node].extra_idx
		testing.expect(t, ei >= 0)
		if ei >= 0 {
			te := &tt.extras[ei].data.(ui.Text_Extra)
			testing.expect(t, te.spans_cnt == 1, "Zoom pane has one coalesced span")
			if te.spans_cnt == 1 {
				sp := tt.text_spans[te.spans_idx]
				testing.expect(t, sp.start == 5 && sp.end == 9 && sp.color == style.match_text)
			}
		}
	}

	// Down + Enter returns Chosen(2) only after fade, restoring invoker focus
	ui.push_event(&ctx, ui.Event{kind = .Key, code = .Down})
	out = palette_frame(&ctx, entries, style, &st, 64)
	testing.expect(t, out.kind == .Open)
	ui.push_event(&ctx, ui.Event{kind = .Key, code = .Enter})
	out = palette_frame(&ctx, entries, style, &st, 80)
	testing.expect(t, out.kind == .Open, "chosen answers only after closing fade")
	for i in 0..<40 {
		out = palette_frame(&ctx, entries, style, &st, 96 + i64(i * 16))
		if out.kind != .Open { break }
	}
	testing.expect(t, out.kind == .Chosen && out.index == 1, "Down+Enter chooses the second-ranked match")
	testing.expect(t, ctx.focus_id_prev == PAL_INV, "invoker focus restored at finalize")
}

@(test)
test_palette_text_select_on_focus_and_tab_swallow :: proc(t: ^testing.T) {
	ctx := wctx()
	ui.keymap_init(&ctx)
	defer ui.destroy_context(&ctx)
	style := palette_style_default(&ctx)
	st := palette_state_text("New name", "Rename")
	defer palette_state_destroy(&st)
	append(&st.query.text, "old")
	st.query.anchor = 3
	st.query.head = 3
	palette_state_select_on_focus(&st)

	_ = palette_frame(&ctx, nil, style, &st, 0)
	_ = palette_frame(&ctx, nil, style, &st, 8)
	testing.expect(t, st.query.anchor == 0 && st.query.head == 3, "prefill selected on focus")

	ui.push_event(&ctx, ui.Event{kind = .Text, text = "new"})
	_ = palette_frame(&ctx, nil, style, &st, 16)
	testing.expect(t, string(st.query.text[:]) == "new", "typing replaces the selected prefill")

	// Tab is swallowed while open: focus stays on the query field
	ui.push_event(&ctx, ui.Event{kind = .Key, code = .Tab})
	_ = palette_frame(&ctx, nil, style, &st, 32)
	query_key := palette_query_key(PAL_KEY)
	testing.expect(t, ctx.focus_id_prev == query_key, "Tab did not leave the palette")

	ui.push_event(&ctx, ui.Event{kind = .Key, code = .Enter})
	out := palette_frame(&ctx, nil, style, &st, 48)
	testing.expect(t, out.kind == .Open)
	for i in 0..<40 {
		out = palette_frame(&ctx, nil, style, &st, 64 + i64(i * 16))
		if out.kind != .Open { break }
	}
	testing.expect(t, out.kind == .Submitted && out.text == "new", "text palette submits the typed text")
}

C_HOST :: u64(0xC0B0A1)
C_KEY :: u64(0xC0B0A2)
C_OTHER :: u64(0xC0B0A3)

combo_frame :: proc(ctx: ^ui.Context, opts: Combo_Opts, options: []Combo_Option, style: Combo_Style, st: ^Combo_State, now: i64, focus_field: bool = false) -> Combo_Info {
	ui.begin_frame(ctx, {480, 320}, 1, now)
	ui.column(ctx, ui.Options{key = C_HOST, width = ui.sizing_fixed(480), height = ui.sizing_fixed(320)})
	ui.box(ctx, ui.Options{key = C_OTHER, width = ui.sizing_fixed(80), height = ui.sizing_fixed(24), clickable = true, focusable = true})
	if focus_field { ui.set_focus(ctx, ui.key_from(C_KEY, "field")) }
	info := combo(ctx, C_KEY, opts, options, style, st)
	ui.end(ctx)
	_ = ui.end_frame(ctx)
	return info
}

@(test)
test_combo_restricted_filter_enter_and_focus_revert :: proc(t: ^testing.T) {
	ctx := wctx()
	ui.keymap_init(&ctx)
	defer ui.destroy_context(&ctx)
	style := combo_style_default(&ctx)
	st: Combo_State
	defer combo_state_destroy(&st)
	opts := combo_opts_default()
	options := []Combo_Option{
		{label = "Pineapple"},
		{label = "Apple"},
		{label = "App"},
	}
	_ = combo_frame(&ctx, opts, options, style, &st, 0, true)
	_ = combo_frame(&ctx, opts, options, style, &st, 16, true)
	ui.push_event(&ctx, ui.Event{kind = .Text, text = "app"})
	_ = combo_frame(&ctx, opts, options, style, &st, 32, true)
	ui.push_event(&ctx, ui.Event{kind = .Key, code = .Enter})
	info := combo_frame(&ctx, opts, options, style, &st, 48, true)
	testing.expect(t, info.changed && info.choice.kind == .Option && info.choice.index == 2, "Restricted Enter picks best exact match")
	testing.expect(t, string(st.input.text[:]) == "App", "field shows the chosen label")
	testing.expect(t, !info.open, "combo closed on commit")

	// focus loss reverts typed text to the shown value
	combo_state_set_option(&st, 0, "Pineapple")
	ui.push_event(&ctx, ui.Event{kind = .Key, code = .Down})
	_ = combo_frame(&ctx, opts, options, style, &st, 64, false)
	testing.expect(t, st.open, "Down opens the list")
	ui.push_event(&ctx, ui.Event{kind = .Text, text = "zzz"})
	_ = combo_frame(&ctx, opts, options, style, &st, 80, false)
	testing.expect(t, st.typed && string(st.input.text[:]) == "zzz")
	ui.push_event(&ctx, ui.Event{kind = .Key, code = .Tab})
	_ = combo_frame(&ctx, opts, options, style, &st, 96, false)
	info = combo_frame(&ctx, opts, options, style, &st, 112, false)
	if info.open {
		info = combo_frame(&ctx, opts, options, style, &st, 128, false)
	}
	testing.expect(t, !info.open, "focus leaving closes the combo")
	testing.expect(t, string(st.input.text[:]) == "Pineapple", "text reverts to the shown value")
}

@(test)
test_combo_free_custom_and_option :: proc(t: ^testing.T) {
	ctx := wctx()
	ui.keymap_init(&ctx)
	defer ui.destroy_context(&ctx)
	style := combo_style_default(&ctx)
	st: Combo_State
	defer combo_state_destroy(&st)
	opts := combo_opts_default()
	opts.freedom = .Free
	options := []Combo_Option{{label = "Alpha"}, {label = "Beta"}}
	_ = combo_frame(&ctx, opts, options, style, &st, 0, true)
	_ = combo_frame(&ctx, opts, options, style, &st, 16, true)
	ui.push_event(&ctx, ui.Event{kind = .Text, text = "gamma"})
	_ = combo_frame(&ctx, opts, options, style, &st, 32, true)
	ui.push_event(&ctx, ui.Event{kind = .Key, code = .Enter})
	info := combo_frame(&ctx, opts, options, style, &st, 48, true)
	testing.expect(t, info.changed && info.choice.kind == .Custom && info.choice.custom == "gamma", "Free commits unmatched text as Custom")
	testing.expect(t, string(st.input.text[:]) == "gamma" && !info.open)

	ctx2 := wctx()
	ui.keymap_init(&ctx2)
	defer ui.destroy_context(&ctx2)
	style2 := combo_style_default(&ctx2)
	st2: Combo_State
	defer combo_state_destroy(&st2)
	_ = combo_frame(&ctx2, opts, options, style2, &st2, 0, true)
	_ = combo_frame(&ctx2, opts, options, style2, &st2, 16, true)
	ui.push_event(&ctx2, ui.Event{kind = .Text, text = "beta"})
	_ = combo_frame(&ctx2, opts, options, style2, &st2, 32, true)
	ui.push_event(&ctx2, ui.Event{kind = .Key, code = .Enter})
	info2 := combo_frame(&ctx2, opts, options, style2, &st2, 48, true)
	testing.expect(t, info2.changed && info2.choice.kind == .Option && info2.choice.index == 1, "Free exact text highlights and commits the option")
}

@(test)
test_combo_debounced_async_search :: proc(t: ^testing.T) {
	ctx := wctx()
	ui.keymap_init(&ctx)
	defer ui.destroy_context(&ctx)
	style := combo_style_default(&ctx)
	st: Combo_State
	defer combo_state_destroy(&st)
	opts := combo_opts_default()
	opts.filter = .None
	opts.debounce_ms = 150
	options := []Combo_Option{{label = "One"}, {label = "Two"}}
	info := combo_frame(&ctx, opts, options, style, &st, 0, true)
	info = combo_frame(&ctx, opts, options, style, &st, 16, true)
	testing.expect(t, info.search_due && info.search_query == "", "opening reports the empty query once")
	info = combo_frame(&ctx, opts, options, style, &st, 32, true)
	testing.expect(t, !info.search_due, "empty query reported once")

	ui.push_event(&ctx, ui.Event{kind = .Text, text = "be"})
	info = combo_frame(&ctx, opts, options, style, &st, 48, true)
	testing.expect(t, !info.search_due, "typed query waits for the debounce")
	for now := i64(64); now < 208; now += 16 {
		info = combo_frame(&ctx, opts, options, style, &st, now, true)
		testing.expect(t, !info.search_due, "no search before 150 ms")
	}
	info = combo_frame(&ctx, opts, options, style, &st, 208, true)
	testing.expect(t, info.search_due && info.search_query == "be", "typed query emitted after 150 ms")
	info = combo_frame(&ctx, opts, options, style, &st, 224, true)
	testing.expect(t, !info.search_due, "typed query reported once")
}

@(test)
test_combo_list_press_reclaim_and_closing_rows :: proc(t: ^testing.T) {
	ctx := wctx()
	ui.keymap_init(&ctx)
	defer ui.destroy_context(&ctx)
	style := combo_style_default(&ctx)
	st: Combo_State
	defer combo_state_destroy(&st)
	opts := combo_opts_default()
	options := []Combo_Option{{label = "Alpha"}, {label = "Beta"}}
	for i in 0..<4 {
		_ = combo_frame(&ctx, opts, options, style, &st, i64(i * 16), true)
	}
	row_key := ui.key_from_i(C_KEY, "row", 1)
	row_idx := find_node_index(&ctx, row_key)
	testing.expect(t, row_idx >= 0)
	if row_idx < 0 { return }
	rr := ui.cur_tree(&ctx).rects[row_idx]
	center := ui.Vec2{rr.x + rr.w * 0.5, rr.y + rr.h * 0.5}

	ui.push_event(&ctx, ui.Event{kind = .Press, pos = center, button = .Left})
	info := combo_frame(&ctx, opts, options, style, &st, 80, false)
	testing.expect(t, info.open, "press inside the list keeps the combo open")
	field_key := ui.key_from(C_KEY, "field")
	testing.expect(t, ctx.focus_id_prev == field_key, "list press reclaims focus to the field")

	ui.push_event(&ctx, ui.Event{kind = .Release, pos = center, button = .Left})
	info = combo_frame(&ctx, opts, options, style, &st, 96, false)
	testing.expect(t, info.changed && info.choice.kind == .Option && info.choice.index == 1, "released row chooses the option")
	testing.expect(t, !info.open)

	// fading rows are non-clickable / non-focusable
	info = combo_frame(&ctx, opts, options, style, &st, 112, false)
	row_idx2 := find_node_index(&ctx, row_key)
	if row_idx2 >= 0 {
		hdr := ui.cur_tree(&ctx).decl[row_idx2].header
		testing.expect(t, ui.Hit_Mode((hdr >> 13) & 3) == .Ignore, "closing row is hit-ignored")
		testing.expect(t, (hdr & (1 << 12)) == 0, "closing row is not clickable")
	}
	ui.push_event(&ctx, ui.Event{kind = .Press, pos = center, button = .Left})
	ui.push_event(&ctx, ui.Event{kind = .Release, pos = center, button = .Left})
	info = combo_frame(&ctx, opts, options, style, &st, 128, false)
	testing.expect(t, !info.changed && !info.open, "closing rows do not commit")
}

@(test)
test_combo_visible_rows_only :: proc(t: ^testing.T) {
	ctx := wctx()
	ui.keymap_init(&ctx)
	defer ui.destroy_context(&ctx)
	style := combo_style_default(&ctx)
	st: Combo_State
	defer combo_state_destroy(&st)
	opts := combo_opts_default()
	opts.max_visible = 8
	options := make([]Combo_Option, 500)
	defer delete(options)
	for i in 0..<500 { options[i] = Combo_Option{label = "Option"} }
	_ = combo_frame(&ctx, opts, options, style, &st, 0, true)
	_ = combo_frame(&ctx, opts, options, style, &st, 16, true)
	testing.expect(t, st.open)
	testing.expect(t, ctx.peak_nodes < 150, "500-option combo declares only visible rows")
}

// --- nested-overlay matrix ---

@(test)
test_nested_menu_over_editor :: proc(t: ^testing.T) {
	ctx := wctx()
	ui.keymap_init(&ctx)
	defer ui.destroy_context(&ctx)
	ed := editor_state_new("hello\nworld", context.allocator)
	defer editor_state_destroy(&ed)
	style := menu_style_default(&ctx)
	anim: Menu_Anim
	items := []Menu_Item{menu_item("Act"), menu_item("Other")}
	ROOT :: u64(0xE0D170)
	ANCH :: u64(0xE0D171)
	EDIT :: u64(0xE0D172)
	MKEY :: u64(0xE0D173)

	frame :: proc(ctx: ^ui.Context, ed: ^Editor_State, style: Menu_Style, anim: ^Menu_Anim, items: []Menu_Item, now: i64) -> Menu_Outcome {
		ui.begin_frame(ctx, {480, 320}, 1, now)
		ui.column(ctx, ui.Options{key = ROOT, width = ui.sizing_fixed(480), height = ui.sizing_fixed(320)})
		ui.box(ctx, ui.Options{key = ANCH, width = ui.sizing_fixed(100), height = ui.sizing_fixed(24), clickable = true, focusable = true})
		_ = editor(ctx, EDIT, ui.Options{width = ui.sizing_fixed(300), height = ui.sizing_fixed(200)}, Editor_Style{}, ed)
		out := menu(ctx, MKEY, Menu_At{anchor = ANCH, side = .Below, align = .Start}, items, style, anim)
		ui.end(ctx)
		_ = ui.end_frame(ctx)
		return out
	}
	for i in 0..<40 { _ = frame(&ctx, &ed, style, &anim, items, i64(i * 16)) }
	head_before := ed.doc.sel.head
	row_key := ui.key_from_i(MKEY, "row", 0)
	row_idx := find_node_index(&ctx, row_key)
	testing.expect(t, row_idx >= 0)
	if row_idx < 0 { return }
	rr := ui.cur_tree(&ctx).rects[row_idx]
	center := ui.Vec2{rr.x + rr.w * 0.5, rr.y + rr.h * 0.5}
	ui.push_event(&ctx, ui.Event{kind = .Press, pos = center, button = .Left})
	_ = frame(&ctx, &ed, style, &anim, items, 700)
	ui.push_event(&ctx, ui.Event{kind = .Release, pos = center, button = .Left})
	out := frame(&ctx, &ed, style, &anim, items, 716)
	for i in 0..<40 {
		if out.kind != .Open { break }
		out = frame(&ctx, &ed, style, &anim, items, 732 + i64(i * 16))
	}
	testing.expect(t, out.kind == .Chosen && out.index == 0, "menu row over editor is chosen")
	testing.expect(t, ed.doc.sel.head == head_before, "editor caret did not move")
}

@(test)
test_nested_palette_and_menu_single_escape :: proc(t: ^testing.T) {
	ctx := wctx()
	ui.keymap_init(&ctx)
	defer ui.destroy_context(&ctx)
	mstyle := menu_style_default(&ctx)
	anim: Menu_Anim
	items := []Menu_Item{menu_item("A"), menu_item("B")}
	pstyle := palette_style_default(&ctx)
	pst: Palette_State
	defer palette_state_destroy(&pst)
	entries := []Palette_Entry{{title = "One"}, {title = "Two"}}
	ROOT :: u64(0xE0D270)
	ANCH :: u64(0xE0D271)
	MENU_K :: u64(0xE0D272)
	PAL_K :: u64(0xE0D273)

	frame :: proc(ctx: ^ui.Context, anim: ^Menu_Anim, mstyle: Menu_Style, items: []Menu_Item, pst: ^Palette_State, pstyle: Palette_Style, entries: []Palette_Entry, now: i64) -> (Menu_Outcome, Palette_Outcome) {
		ui.begin_frame(ctx, {480, 320}, 1, now)
		ui.column(ctx, ui.Options{key = ROOT, width = ui.sizing_fixed(480), height = ui.sizing_fixed(320)})
		ui.box(ctx, ui.Options{key = ANCH, width = ui.sizing_fixed(80), height = ui.sizing_fixed(24), clickable = true, focusable = true})
		mout := menu(ctx, MENU_K, Menu_At{anchor = ANCH, side = .Below, align = .Start}, items, mstyle, anim)
		pout := palette(ctx, PAL_K, entries, pstyle, pst)
		ui.end(ctx)
		_ = ui.end_frame(ctx)
		return mout, pout
	}
	mout, pout := frame(&ctx, &anim, mstyle, items, &pst, pstyle, entries, 0)
	for i in 1..<20 {
		mout, pout = frame(&ctx, &anim, mstyle, items, &pst, pstyle, entries, i64(i * 16))
	}
	testing.expect(t, pout.kind == .Open && !pst.has_closing)
	ui.push_event(&ctx, ui.Event{kind = .Key, code = .Escape})
	mout, pout = frame(&ctx, &anim, mstyle, items, &pst, pstyle, entries, 400)
	testing.expect(t, anim.has_closing, "menu took the one Escape")
	testing.expect(t, !pst.has_closing && pout.kind == .Open, "palette stayed open")
	for i in 0..<40 {
		mout, pout = frame(&ctx, &anim, mstyle, items, &pst, pstyle, entries, 416 + i64(i * 16))
		if mout.kind != .Open { break }
	}
	testing.expect(t, mout.kind == .Dismissed)
	testing.expect(t, !pst.has_closing && pout.kind == .Open, "palette still open after menu dismissed")
	// a second Escape now dismisses the palette
	ui.push_event(&ctx, ui.Event{kind = .Key, code = .Escape})
	_, pout = frame(&ctx, &anim, mstyle, items, &pst, pstyle, entries, 1100)
	testing.expect(t, pst.has_closing)
	for i in 0..<40 {
		_, pout = frame(&ctx, &anim, mstyle, items, &pst, pstyle, entries, 1116 + i64(i * 16))
		if pout.kind != .Open { break }
	}
	testing.expect(t, pout.kind == .Dismissed)
}

@(test)
test_nested_tooltip_over_menu_and_modal_suppression :: proc(t: ^testing.T) {
	ctx := wctx()
	ui.keymap_init(&ctx)
	defer ui.destroy_context(&ctx)
	mstyle := menu_style_default(&ctx)
	anim: Menu_Anim
	items := []Menu_Item{menu_item("A")}
	tstyle := tooltip_style_default(&ctx)
	tip_st: Tooltip_State
	defer tooltip_destroy(&tip_st)
	modal_st := Modal_State{}
	modal_style := modal_style_default(&ctx)
	ROOT :: u64(0xE0D370)
	ANCH :: u64(0xE0D371)
	ICON :: u64(0xE0D372)
	MENU_K :: u64(0xE0D373)
	TIP_K :: u64(0xE0D374)
	MODAL_K :: u64(0xE0D375)

	frame :: proc(ctx: ^ui.Context, anim: ^Menu_Anim, mstyle: Menu_Style, items: []Menu_Item, tip_st: ^Tooltip_State, tstyle: Tooltip_Style, modal_st: ^Modal_State, modal_style: Modal_Style, now: i64) {
		ui.begin_frame(ctx, {480, 320}, 1, now)
		ui.column(ctx, ui.Options{key = ROOT, width = ui.sizing_fixed(480), height = ui.sizing_fixed(320)})
		ui.push_inert(ctx, modal_st.open)
		ui.box(ctx, ui.Options{key = ANCH, width = ui.sizing_fixed(40), height = ui.sizing_fixed(20)})
		ui.box(ctx, ui.Options{width = ui.sizing_fixed(40), height = ui.sizing_fixed(60)})
		ui.box(ctx, ui.Options{key = ICON, width = ui.sizing_fixed(40), height = ui.sizing_fixed(20), clickable = true})
		_ = menu(ctx, MENU_K, Menu_At{anchor = ANCH, side = .Below, align = .Start}, items, mstyle, anim)
		tip := Tip{at = Menu_At{anchor = ICON, side = .Above, align = .Start}, text = "tip"}
		tooltip(ctx, TIP_K, tip_st, tip, ui.hovered(ctx, ICON), tstyle)
		ui.pop_inert(ctx)
		if modal_st.open {
			if modal_begin(ctx, MODAL_K, modal_st, modal_style) {
				_ = modal_end(ctx, MODAL_K)
			}
		}
		ui.end(ctx)
		_ = ui.end_frame(ctx)
	}
	ui.push_event(&ctx, ui.Event{kind = .Move, pos = {20, 90}})
	for i in 0..<40 { frame(&ctx, &anim, mstyle, items, &tip_st, tstyle, &modal_st, modal_style, i64(i * 16)) }
	testing.expect(t, tooltip_visible(&tip_st), "tooltip shows over menu")
	tip_idx := find_node_index(&ctx, TIP_K)
	menu_idx := find_node_index(&ctx, MENU_K)
	testing.expect(t, tip_idx >= 0 && menu_idx >= 0)
	if tip_idx >= 0 && menu_idx >= 0 {
		tt := ui.cur_tree(&ctx)
		testing.expect(t, tt.zs[tip_idx] == ui.layer_z(.Tooltip) && tt.zs[menu_idx] == ui.layer_z(.Popover) && tt.zs[tip_idx] > tt.zs[menu_idx], "tooltip layer above menu layer")
	}

	// open a modal scrim: tooltips for anchors beneath it are suppressed
	modal_st.open = true
	for i in 0..<50 {
		frame(&ctx, &anim, mstyle, items, &tip_st, tstyle, &modal_st, modal_style, 700 + i64(i * 16))
	}
	testing.expect(t, !tooltip_visible(&tip_st), "modal suppresses tooltip for anchor beneath it")
}

@(test)
test_nested_modal_blocks_wheel_beneath :: proc(t: ^testing.T) {
	ctx := wctx()
	ui.keymap_init(&ctx)
	defer ui.destroy_context(&ctx)
	sc: ui.Scroll_State
	modal_st := Modal_State{open = true}
	modal_style := modal_style_default(&ctx)
	ROOT :: u64(0xE0D470)
	SCROLL_K :: u64(0xE0D471)
	MODAL_K :: u64(0xE0D472)
	sopts := ui.Scroll_Opts{key = SCROLL_K, width = ui.sizing_fixed(300), height = ui.sizing_fixed(200), axes = {.Y}}

	frame :: proc(ctx: ^ui.Context, sc: ^ui.Scroll_State, sopts: ui.Scroll_Opts, modal_st: ^Modal_State, modal_style: Modal_Style, now: i64) {
		sc.content_h = 2000
		ui.begin_frame(ctx, {480, 320}, 1, now)
		ui.column(ctx, ui.Options{key = ROOT, width = ui.sizing_fixed(480), height = ui.sizing_fixed(320)})
		ui.push_inert(ctx, modal_st.open)
		panel := ui.scroll_begin(ctx, sopts, sc)
		ui.box(ctx, ui.Options{width = ui.sizing_fixed(280), height = ui.sizing_fixed(40)})
		ui.scroll_end(ctx, sopts, sc, panel)
		ui.pop_inert(ctx)
		if modal_begin(ctx, MODAL_K, modal_st, modal_style) {
			_ = modal_end(ctx, MODAL_K)
		}
		ui.end(ctx)
		_ = ui.end_frame(ctx)
	}
	// establish geometry + modal scope across two frames
	frame(&ctx, &sc, sopts, &modal_st, modal_style, 0)
	frame(&ctx, &sc, sopts, &modal_st, modal_style, 16)
	ui.push_event(&ctx, ui.Event{kind = .Wheel, pos = {50, 50}, delta = {0, 3}})
	frame(&ctx, &sc, sopts, &modal_st, modal_style, 32)
	testing.expect(t, sc.scroll_y == 0, "wheel over modal scrim does not scroll panel beneath")

	// close the modal; the same wheel now scrolls the panel
	modal_st.open = false
	frame(&ctx, &sc, sopts, &modal_st, modal_style, 48)
	ui.push_event(&ctx, ui.Event{kind = .Wheel, pos = {50, 50}, delta = {0, 3}})
	frame(&ctx, &sc, sopts, &modal_st, modal_style, 64)
	testing.expect(t, sc.scroll_y == 144, "without the modal the panel claims the wheel")
}

@(test)
test_nested_focus_restore_per_popup :: proc(t: ^testing.T) {
	// modal restores its invoker
	ctx := wctx()
	ui.keymap_init(&ctx)
	defer ui.destroy_context(&ctx)
	mstyle := modal_style_default(&ctx)
	modal_st := Modal_State{}
	ROOT :: u64(0xE0D570)
	INV :: u64(0xE0D571)
	MKEY :: u64(0xE0D572)
	MIN :: u64(0xE0D573)
	mframe :: proc(ctx: ^ui.Context, st: ^Modal_State, style: Modal_Style, now: i64, focus_in: bool, close: bool) {
		ui.begin_frame(ctx, {480, 320}, 1, now)
		ui.column(ctx, ui.Options{key = ROOT, width = ui.sizing_fixed(480), height = ui.sizing_fixed(320)})
		ui.box(ctx, ui.Options{key = INV, width = ui.sizing_fixed(80), height = ui.sizing_fixed(24), clickable = true, focusable = true})
		if modal_begin(ctx, MKEY, st, style) {
			ui.box(ctx, ui.Options{key = MIN, width = ui.sizing_fixed(80), height = ui.sizing_fixed(24), clickable = true, focusable = true})
			if focus_in { ui.set_focus(ctx, MIN) }
			_ = modal_end(ctx, MKEY)
		}
		if close {
			modal_close(ctx, MKEY, st)
			st.open = false
		}
		ui.end(ctx)
		_ = ui.end_frame(ctx)
	}
	// invoker focus first
	ui.begin_frame(&ctx, {480, 320}, 1, 0)
	ui.column(&ctx, ui.Options{key = ROOT, width = ui.sizing_fixed(480), height = ui.sizing_fixed(320)})
	ui.box(&ctx, ui.Options{key = INV, width = ui.sizing_fixed(80), height = ui.sizing_fixed(24), clickable = true, focusable = true})
	ui.set_focus(&ctx, INV)
	ui.end(&ctx)
	_ = ui.end_frame(&ctx)
	testing.expect(t, ctx.focus_id_prev == INV)
	modal_st.open = true
	mframe(&ctx, &modal_st, mstyle, 16, true, false)
	testing.expect(t, ctx.focus_id_prev == MIN)
	mframe(&ctx, &modal_st, mstyle, 32, false, true)
	testing.expect(t, ctx.focus_id_prev == INV, "modal restores its invoker")

	// palette restores its invoker
	ctx2 := wctx()
	ui.keymap_init(&ctx2)
	defer ui.destroy_context(&ctx2)
	pstyle := palette_style_default(&ctx2)
	pst: Palette_State
	defer palette_state_destroy(&pst)
	entries := []Palette_Entry{{title = "One"}}
	ui.begin_frame(&ctx2, {480, 320}, 1, 0)
	ui.column(&ctx2, ui.Options{key = PAL_HOST, width = ui.sizing_fixed(480), height = ui.sizing_fixed(320)})
	ui.box(&ctx2, ui.Options{key = PAL_INV, width = ui.sizing_fixed(120), height = ui.sizing_fixed(28), clickable = true, focusable = true})
	ui.set_focus(&ctx2, PAL_INV)
	ui.end(&ctx2)
	_ = ui.end_frame(&ctx2)
	_ = palette_frame(&ctx2, entries, pstyle, &pst, 16)
	ui.push_event(&ctx2, ui.Event{kind = .Key, code = .Escape})
	_ = palette_frame(&ctx2, entries, pstyle, &pst, 32)
	out := Palette_Outcome{kind = .Open}
	for i in 0..<40 {
		out = palette_frame(&ctx2, entries, pstyle, &pst, 48 + i64(i * 16))
		if out.kind != .Open { break }
	}
	testing.expect(t, out.kind == .Dismissed, "palette dismissed")
	testing.expect(t, ctx2.focus_id_prev == PAL_INV, "palette restores its invoker")
}

@(test)
test_modal_scrim_tabtrap_escape_and_focus_restore :: proc(t: ^testing.T) {
	ctx := wctx()
	defer ui.destroy_context(&ctx)
	style := modal_style_default(&ctx)
	st := Modal_State{open = true}
	MKEY :: u64(0x40DA1)
	IN_KEY :: u64(0x40DA2)
	OUT_KEY :: u64(0x40DA3)

	frame_modal :: proc(ctx: ^ui.Context, st: ^Modal_State, style: Modal_Style, now: i64, force_in: bool = false, force_out: bool = false, closing: bool = false) -> bool {
		ui.begin_frame(ctx, {400, 300}, 1, now)
		ui.row(ctx, ui.Options{key = 0x40DA0, width = ui.sizing_fixed(400), height = ui.sizing_fixed(300)})
		ui.push_inert(ctx, st.open)
		ui.box(ctx, ui.Options{key = OUT_KEY, width = ui.sizing_fixed(30), height = ui.sizing_fixed(30), clickable = true, focusable = true})
		if force_out { ui.set_focus(ctx, OUT_KEY) }
		ui.pop_inert(ctx)
		open := modal_begin(ctx, MKEY, st, style)
		dismissed := false
		if open {
			ui.box(ctx, ui.Options{key = IN_KEY, width = ui.sizing_fixed(60), height = ui.sizing_fixed(24), clickable = true, focusable = true})
			if force_in { ui.set_focus(ctx, IN_KEY) }
			if modal_end(ctx, MKEY) == .Dismissed { dismissed = true }
			if closing {
				st.open = false
				modal_close(ctx, MKEY, st)
			}
		}
		ui.end(ctx)
		_ = ui.end_frame(ctx)
		return dismissed
	}

	// invoker focus OUT, open modal (open edge remembers OUT), focus moves
	// inside, close -> restores OUT
	st.open = false
	_ = frame_modal(&ctx, &st, style, 0, force_out = true)
	st.open = true
	_ = frame_modal(&ctx, &st, style, 16, force_in = true)
	testing.expect(t, ctx.focus_id_prev == IN_KEY, "focus moved inside modal")
	_ = frame_modal(&ctx, &st, style, 32, closing = true)
	testing.expect(t, ctx.focus_id_prev == OUT_KEY, "modal_close restores invoker focus from subtree")

	st = Modal_State{open = true}
	_ = frame_modal(&ctx, &st, style, 48)
	_ = frame_modal(&ctx, &st, style, 64)
	ui.push_event(&ctx, ui.Event{kind = .Key, code = .Tab})
	_ = frame_modal(&ctx, &st, style, 80)
	testing.expect(t, ctx.focus_id_prev == 0 || ctx.focus_id_prev == IN_KEY, "tab trapped inside modal scope")

	st.open = true
	st.was_open = false
	st.invoker = 0
	_ = frame_modal(&ctx, &st, style, 96)
	ui.push_event(&ctx, ui.Event{kind = .Press, pos = {390, 290}, button = .Left})
	dismissed := frame_modal(&ctx, &st, style, 112)
	testing.expect(t, !dismissed, "scrim press does not dismiss before release")
	ui.push_event(&ctx, ui.Event{kind = .Release, pos = {390, 290}, button = .Left})
	dismissed = frame_modal(&ctx, &st, style, 128)
	testing.expect(t, dismissed, "scrim click dismisses")
	ui.push_event(&ctx, ui.Event{kind = .Key, code = .Escape})
	dismissed2 := frame_modal(&ctx, &st, style, 144)
	testing.expect(t, dismissed2, "escape dismisses")
}

@(test)
test_modal_click_inside_keeps_inert_palette_open :: proc(t: ^testing.T) {
	ctx := wctx()
	ui.keymap_init(&ctx)
	defer ui.destroy_context(&ctx)
	pstyle := palette_style_default(&ctx)
	mstyle := modal_style_default(&ctx)
	pst: Palette_State
	defer palette_state_destroy(&pst)
	mst := Modal_State{open = true}
	entries := []Palette_Entry{{title = "One"}, {title = "Two"}}
	HOST :: u64(0x1AE27100)
	PKEY :: u64(0x1AE27101)
	MKEY :: u64(0x1AE27102)

	frame :: proc(ctx: ^ui.Context, entries: []Palette_Entry, pstyle: Palette_Style, pst: ^Palette_State, mstyle: Modal_Style, mst: ^Modal_State, now: i64) -> (Palette_Outcome, Modal_Outcome) {
		ui.begin_frame(ctx, {640, 480}, 1, now)
		ui.column(ctx, ui.Options{key = HOST, width = ui.sizing_fixed(640), height = ui.sizing_fixed(480)})
		ui.push_inert(ctx, mst.open)
		pout := palette(ctx, PKEY, entries, pstyle, pst)
		ui.pop_inert(ctx)
		mout := Modal_Outcome.Open
		if modal_begin(ctx, MKEY, mst, mstyle) {
			ui.box(ctx, ui.Options{width = ui.sizing_fixed(200), height = ui.sizing_fixed(80)})
			mout = modal_end(ctx, MKEY)
		}
		ui.end(ctx)
		_ = ui.end_frame(ctx)
		return pout, mout
	}

	// Open palette first, then open modal above it
	mst.open = false
	for i in 0..<5 { _, _ = frame(&ctx, entries, pstyle, &pst, mstyle, &mst, i64(i * 16)) }
	mst.open = true
	_, _ = frame(&ctx, entries, pstyle, &pst, mstyle, &mst, 100)
	_, _ = frame(&ctx, entries, pstyle, &pst, mstyle, &mst, 116)

	// Click inside the modal card: palette must NOT begin closing
	mr, mok := ui.last_rect(&ctx, MKEY)
	testing.expect(t, mok, "modal rect available")
	ui.push_event(&ctx, ui.Event{kind = .Press, pos = {mr.x + 20, mr.y + 20}, button = .Left})
	ui.push_event(&ctx, ui.Event{kind = .Release, pos = {mr.x + 20, mr.y + 20}, button = .Left})
	pout, mout := frame(&ctx, entries, pstyle, &pst, mstyle, &mst, 132)
	testing.expect(t, mout == .Open, "clicking inside modal keeps modal open")
	testing.expect(t, !pst.has_closing && pout.kind == .Open, "clicking inside modal does not dismiss inert palette")

	// Escape hits the modal, NOT the inert palette declared before it
	ui.push_event(&ctx, ui.Event{kind = .Key, code = .Escape})
	pout2, mout2 := frame(&ctx, entries, pstyle, &pst, mstyle, &mst, 148)
	testing.expect(t, mout2 == .Dismissed, "Escape dismisses modal")
	testing.expect(t, !pst.has_closing && pout2.kind == .Open, "Escape did not dismiss inert palette behind modal")
}

TOGGLE_KEY :: u64(0x70991E)

@(test)
test_toggle_click_toggles_value :: proc(t: ^testing.T) {
	ctx := wctx()
	defer ui.destroy_context(&ctx)
	style := toggle_style_default(&ctx)
	value := false
	frame :: proc(ctx: ^ui.Context, value: ^bool, style: Toggle_Style) -> bool {
		ui.begin_frame(ctx, {400, 200}, 1, 0)
		ui.row(ctx, ui.Options{width = ui.sizing_fixed(400), height = ui.sizing_fixed(200)})
		changed := toggle(ctx, TOGGLE_KEY, "Veto close", value, style)
		ui.end(ctx)
		_ = ui.end_frame(ctx)
		return changed
	}
	_ = frame(&ctx, &value, style)
	ui.push_event(&ctx, ui.Event{kind = .Press, pos = {5, 5}, button = .Left})
	_ = frame(&ctx, &value, style)
	ui.push_event(&ctx, ui.Event{kind = .Release, pos = {5, 5}, button = .Left})
	changed := frame(&ctx, &value, style)
	testing.expect(t, changed && value, "click flips false -> true")
	changed = frame(&ctx, &value, style)
	testing.expect(t, !changed && value, "no flip without a press")
}

@(test)
test_toggle_keyboard_activation :: proc(t: ^testing.T) {
	ctx := wctx()
	defer ui.destroy_context(&ctx)
	style := toggle_style_default(&ctx)
	value := false
	frame :: proc(ctx: ^ui.Context, value: ^bool, style: Toggle_Style, focus_key: u64) -> bool {
		ui.begin_frame(ctx, {400, 200}, 1, 16)
		ui.row(ctx, ui.Options{width = ui.sizing_fixed(400), height = ui.sizing_fixed(200)})
		changed := toggle(ctx, TOGGLE_KEY, "Veto close", value, style)
		ui.end(ctx)
		if focus_key != 0 { ui.set_focus(ctx, focus_key) }
		_ = ui.end_frame(ctx)
		return changed
	}
	_ = frame(&ctx, &value, style, TOGGLE_KEY) // focus arbitrates in
	testing.expect(t, ctx.focus_id_prev == TOGGLE_KEY, "toggle focused")
	ui.push_event(&ctx, ui.Event{kind = .Key, code = .Space})
	changed := frame(&ctx, &value, style, 0)
	testing.expect(t, changed && value, "Space toggles while focused")
	ui.push_event(&ctx, ui.Event{kind = .Key, code = .Enter})
	changed = frame(&ctx, &value, style, 0)
	testing.expect(t, changed && !value, "Enter toggles while focused")
}

TOGGLE_FIELD :: u64(0x7099F1)

toggle_field_frame :: proc(ctx: ^ui.Context, st: ^Text_Input_State, style: Toggle_Style, value: ^bool, now: i64, focus_field, toggle_first: bool) {
	ui.begin_frame(ctx, {400, 200}, 1, now)
	ui.column(ctx, ui.Options{width = ui.sizing_fixed(400), height = ui.sizing_fixed(200)})
	if focus_field { ui.set_focus(ctx, TOGGLE_FIELD) }
	opts := text_input_default()
	if toggle_first {
		_ = toggle(ctx, TOGGLE_KEY, "Veto", value, style)
		_ = text_input(ctx, TOGGLE_FIELD, ui.Options{width = ui.sizing_fixed(150), height = ui.sizing_fixed(24)}, opts, st)
	} else {
		_ = text_input(ctx, TOGGLE_FIELD, ui.Options{width = ui.sizing_fixed(150), height = ui.sizing_fixed(24)}, opts, st)
		_ = toggle(ctx, TOGGLE_KEY, "Veto", value, style)
	}
	ui.end(ctx)
	_ = ui.end_frame(ctx)
}

@(test)
test_click_toggle_focuses_over_text_input_either_order :: proc(t: ^testing.T) {
	run :: proc(t: ^testing.T, toggle_first: bool) {
		ctx := wctx()
		defer ui.destroy_context(&ctx)
		style := toggle_style_default(&ctx)
		st: Text_Input_State
		defer delete(st.text)
		value := false
		toggle_field_frame(&ctx, &st, style, &value, 0, false, toggle_first)
		toggle_field_frame(&ctx, &st, style, &value, 16, true, toggle_first)
		toggle_field_frame(&ctx, &st, style, &value, 32, false, toggle_first)
		testing.expect(t, ctx.focus_id_prev == TOGGLE_FIELD, "text field focused")
		ti := find_node_index(&ctx, TOGGLE_KEY)
		r := ui.cur_tree(&ctx).rects[ti]
		center := ui.Vec2{r.x + r.w * 0.5, r.y + r.h * 0.5}
		ui.push_event(&ctx, ui.Event{kind = .Press, pos = center, button = .Left})
		toggle_field_frame(&ctx, &st, style, &value, 48, false, toggle_first)
		testing.expect(t, ctx.focus_id_prev == TOGGLE_KEY, "clicking the toggle focuses it")
		ui.push_event(&ctx, ui.Event{kind = .Release, pos = center, button = .Left})
		toggle_field_frame(&ctx, &st, style, &value, 64, false, toggle_first)
		testing.expect(t, value, "toggle still receives its click")
		testing.expect(t, ctx.focus_id_prev == TOGGLE_KEY, "toggle retains focus")
	}
	run(t, true)
	run(t, false)
}

@(test)
test_toggle_disabled_blocks_activation :: proc(t: ^testing.T) {
	ctx := wctx()
	defer ui.destroy_context(&ctx)
	style := toggle_style_default(&ctx)
	value := false
	frame :: proc(ctx: ^ui.Context, value: ^bool, style: Toggle_Style, disabled: bool) -> bool {
		ui.begin_frame(ctx, {400, 200}, 1, 0)
		ui.row(ctx, ui.Options{width = ui.sizing_fixed(400), height = ui.sizing_fixed(200)})
		ui.push_disabled(ctx, disabled)
		changed := toggle(ctx, TOGGLE_KEY, "Veto close", value, style)
		ui.pop_disabled(ctx)
		ui.end(ctx)
		_ = ui.end_frame(ctx)
		return changed
	}
	_ = frame(&ctx, &value, style, true)
	ui.push_event(&ctx, ui.Event{kind = .Press, pos = {5, 5}, button = .Left})
	_ = frame(&ctx, &value, style, true)
	ui.push_event(&ctx, ui.Event{kind = .Release, pos = {5, 5}, button = .Left})
	changed := frame(&ctx, &value, style, true)
	testing.expect(t, !changed && !value, "disabled toggle ignores clicks")
}

@(test)
test_menu_long_item_widens_and_fade_blocks_clicks :: proc(t: ^testing.T) {
	ctx := wctx()
	defer ui.destroy_context(&ctx)
	style := menu_style_default(&ctx)
	anim: Menu_Anim
	items := []Menu_Item{
		menu_item("A very long menu item label that widens the popup past the minimum width"),
		menu_item("Short"),
	}
	frame :: proc(ctx: ^ui.Context, anim: ^Menu_Anim, style: Menu_Style, items: []Menu_Item, now: i64) -> Menu_Outcome {
		ui.begin_frame(ctx, {600, 300}, 1, now)
		ui.row(ctx, ui.Options{width = ui.sizing_fixed(600), height = ui.sizing_fixed(300)})
		ui.box(ctx, ui.Options{key = ANCHOR, width = ui.sizing_fixed(60), height = ui.sizing_fixed(20), clickable = true})
		out := menu(ctx, MENU_KEY, Menu_At{anchor = ANCHOR, side = .Below, align = .Start}, items, style, anim)
		ui.end(ctx)
		_ = ui.end_frame(ctx)
		return out
	}
	out := menu_outcome_open()
	for i in 0..<40 { out = frame(&ctx, &anim, style, items, i64(i * 16)) }
	mi := find_node_index(&ctx, MENU_KEY)
	testing.expect(t, mi >= 0)
	if mi >= 0 {
		testing.expect(t, ui.cur_tree(&ctx).rects[mi].w > style.min_width + 1, "long label widens the menu past min_width")
	}

	ui.push_event(&ctx, ui.Event{kind = .Key, code = .Escape})
	_ = frame(&ctx, &anim, style, items, 700)
	testing.expect(t, anim.has_closing, "escape starts the fade")
	_ = frame(&ctx, &anim, style, items, 716)
	mi = find_node_index(&ctx, MENU_KEY)
	testing.expect(t, mi >= 0)
	tt := ui.cur_tree(&ctx)
	row_key := ui.key_from_i(MENU_KEY, "row", 0)
	row_idx := find_node_index(&ctx, row_key)
	if mi >= 0 {
		hit_mode := ui.Hit_Mode((tt.decl[mi].header >> 13) & 3)
		testing.expect(t, hit_mode == .Ignore, "fading body ignores hits")
	}
	if row_idx >= 0 {
		testing.expect(t, (tt.decl[row_idx].header & (1 << 12)) == 0, "fading row is not clickable")
		rr := tt.rects[row_idx]
		center := ui.Vec2{rr.x + rr.w * 0.5, rr.y + rr.h * 0.5}
		ui.push_event(&ctx, ui.Event{kind = .Press, pos = center, button = .Left})
		_ = frame(&ctx, &anim, style, items, 732)
		ui.push_event(&ctx, ui.Event{kind = .Release, pos = center, button = .Left})
		out = frame(&ctx, &anim, style, items, 748)
		testing.expect(t, out.kind == .Open, "press during fade does not choose")
	}
	for i in 0..<40 {
		out = frame(&ctx, &anim, style, items, 764 + i64(i * 16))
		if out.kind != .Open { break }
	}
	testing.expect(t, out.kind == .Dismissed, "menu finishes as dismissed")
}

@(test)
test_combo_fit_row_truncates_label_and_detail :: proc(t: ^testing.T) {
	ctx := wctx()
	ui.keymap_init(&ctx)
	defer ui.destroy_context(&ctx)
	style := combo_style_default(&ctx)
	st: Combo_State
	defer combo_state_destroy(&st)
	opts := combo_opts_default()
	options := []Combo_Option{
		{label = "This option label is far too long to fit inside one combo row at all", detail = "detail is dropped"},
		{label = "Medium", detail = "This detail is also far too long to fit beside the label in the row"},
	}
	for i in 0..<4 {
		_ = combo_frame(&ctx, opts, options, style, &st, i64(i * 16), true)
	}
	testing.expect(t, st.open)
	tt := ui.cur_tree(&ctx)
	row_inner := ui.Px(0)
	row0 := find_node_index(&ctx, ui.key_from_i(C_KEY, "row", 0))
	testing.expect(t, row0 >= 0)
	if row0 >= 0 {
		row_rect := tt.rects[row0]
		row_inner = row_rect.w - 2 * style.row_pad_x
		label_idx := tt.nodes[row0].first
		testing.expect(t, label_idx >= 0 && tt.nodes[label_idx].next == -1, "overlong label drops the detail")
		if label_idx >= 0 {
			testing.expect(t, ui.node_flag(&tt.nodes[label_idx], .Ellipsize), "overlong label ellipsizes")
			testing.expect(t, tt.rects[label_idx].w <= row_inner + 0.5, "label stays inside the row")
		}
	}
	row1 := find_node_index(&ctx, ui.key_from_i(C_KEY, "row", 1))
	testing.expect(t, row1 >= 0)
	if row1 >= 0 && row_inner > 0 {
		label_idx := tt.nodes[row1].first
		detail_idx := label_idx >= 0 ? tt.nodes[label_idx].next : -1
		testing.expect(t, label_idx >= 0 && detail_idx >= 0, "fitting label keeps its detail")
		if label_idx >= 0 && detail_idx >= 0 {
			testing.expect(t, !ui.node_flag(&tt.nodes[label_idx], .Ellipsize), "fitting label is not cut")
			testing.expect(t, ui.node_flag(&tt.nodes[detail_idx], .Ellipsize), "cut detail ellipsizes")
			total := tt.rects[label_idx].w + style.row_gap + tt.rects[detail_idx].w
			testing.expect(t, total <= row_inner + 0.5, "label and detail share the row without colliding")
		}
	}
}

@(test)
test_combo_click_closed_selects_all_and_closed_typing_reports_now :: proc(t: ^testing.T) {
	ctx := wctx()
	ui.keymap_init(&ctx)
	defer ui.destroy_context(&ctx)
	style := combo_style_default(&ctx)
	st: Combo_State
	defer combo_state_destroy(&st)
	opts := combo_opts_default()
	opts.filter = .None
	opts.debounce_ms = 150
	options := []Combo_Option{{label = "Alpha"}, {label = "Beta"}}
	combo_state_set_option(&st, 0, "Alpha")
	for i in 0..<4 {
		_ = combo_frame(&ctx, opts, options, style, &st, i64(i * 16), true)
	}
	testing.expect(t, st.open)
	// close with Escape; focus stays on the field
	ui.push_event(&ctx, ui.Event{kind = .Key, code = .Escape})
	_ = combo_frame(&ctx, opts, options, style, &st, 64, false)
	testing.expect(t, !st.open)
	_ = combo_frame(&ctx, opts, options, style, &st, 80, false)

	field_idx := find_node_index(&ctx, ui.key_from(C_KEY, "field"))
	testing.expect(t, field_idx >= 0)
	if field_idx >= 0 {
		fr := ui.cur_tree(&ctx).rects[field_idx]
		center := ui.Vec2{fr.x + fr.w * 0.5, fr.y + fr.h * 0.5}
		ui.push_event(&ctx, ui.Event{kind = .Press, pos = center, button = .Left})
		info := combo_frame(&ctx, opts, options, style, &st, 96, false)
		testing.expect(t, st.open && info.open, "clicking the closed focused combo opens it")
		testing.expect(t, st.input.anchor == 0 && st.input.head == 5, "click-to-open selects the whole value")
		ui.push_event(&ctx, ui.Event{kind = .Release, pos = center, button = .Left})
		_ = combo_frame(&ctx, opts, options, style, &st, 112, false)
	}

	// closed, focused, async: typing is a query and reports immediately
	ctx2 := wctx()
	ui.keymap_init(&ctx2)
	defer ui.destroy_context(&ctx2)
	style2 := combo_style_default(&ctx2)
	st2: Combo_State
	defer combo_state_destroy(&st2)
	opts2 := combo_opts_default()
	opts2.filter = .None
	opts2.debounce_ms = 150
	options2 := []Combo_Option{{label = "Alpha"}, {label = "Beta"}}
	_ = combo_frame(&ctx2, opts2, options2, style2, &st2, 0, true)
	_ = combo_frame(&ctx2, opts2, options2, style2, &st2, 16, true)
	testing.expect(t, st2.open)
	ui.push_event(&ctx2, ui.Event{kind = .Key, code = .Escape})
	_ = combo_frame(&ctx2, opts2, options2, style2, &st2, 32, false)
	testing.expect(t, !st2.open)
	ui.push_event(&ctx2, ui.Event{kind = .Text, text = "x"})
	info2 := combo_frame(&ctx2, opts2, options2, style2, &st2, 48, false)
	testing.expect(t, st2.open && info2.open, "typing into a closed combo opens it")
	testing.expect(t, info2.search_due && info2.search_query == "x", "closed typing reports the query without debounce")
}

@(test)
test_combo_free_empty_prompt_names_query :: proc(t: ^testing.T) {
	ctx := wctx()
	ui.keymap_init(&ctx)
	defer ui.destroy_context(&ctx)
	style := combo_style_default(&ctx)
	st: Combo_State
	defer combo_state_destroy(&st)
	opts := combo_opts_default()
	opts.freedom = .Free
	options := []Combo_Option{{label = "Alpha"}}
	_ = combo_frame(&ctx, opts, options, style, &st, 0, true)
	_ = combo_frame(&ctx, opts, options, style, &st, 16, true)
	ui.push_event(&ctx, ui.Event{kind = .Text, text = "zzz"})
	_ = combo_frame(&ctx, opts, options, style, &st, 32, true)
	testing.expect(t, st.open)
	note_idx := find_node_index(&ctx, ui.key_from_i(C_KEY, "note", 0))
	testing.expect(t, note_idx >= 0)
	if note_idx >= 0 {
		tt := ui.cur_tree(&ctx)
		child := tt.nodes[note_idx].first
		testing.expect(t, child >= 0)
		if child >= 0 {
			ei := tt.nodes[child].extra_idx
			testing.expect(t, ei >= 0)
			if ei >= 0 {
				te := &tt.extras[ei].data.(ui.Text_Extra)
				got := ui.extra_text(tt, te)
				testing.expectf(t, got == "No match — Enter uses “zzz”", "free empty prompt: %s", got)
			}
		}
	}
}

@(test)
test_palette_text_submit_trim_and_reject_blank :: proc(t: ^testing.T) {
	ctx := wctx()
	ui.keymap_init(&ctx)
	defer ui.destroy_context(&ctx)
	style := palette_style_default(&ctx)
	st := palette_state_text("Name", "Save")
	defer palette_state_destroy(&st)
	_ = palette_frame(&ctx, nil, style, &st, 0)
	_ = palette_frame(&ctx, nil, style, &st, 8)
	ui.push_event(&ctx, ui.Event{kind = .Text, text = "   "})
	_ = palette_frame(&ctx, nil, style, &st, 16)
	ui.push_event(&ctx, ui.Event{kind = .Key, code = .Enter})
	out := palette_frame(&ctx, nil, style, &st, 32)
	testing.expect(t, out.kind == .Open && !st.has_closing, "whitespace-only text submit is rejected")

	ctx2 := wctx()
	ui.keymap_init(&ctx2)
	defer ui.destroy_context(&ctx2)
	style2 := palette_style_default(&ctx2)
	st2 := palette_state_text("Name", "Save")
	defer palette_state_destroy(&st2)
	_ = palette_frame(&ctx2, nil, style2, &st2, 0)
	_ = palette_frame(&ctx2, nil, style2, &st2, 8)
	ui.push_event(&ctx2, ui.Event{kind = .Text, text = "  foo  "})
	_ = palette_frame(&ctx2, nil, style2, &st2, 16)
	ui.push_event(&ctx2, ui.Event{kind = .Key, code = .Enter})
	out2 := palette_frame(&ctx2, nil, style2, &st2, 32)
	testing.expect(t, out2.kind == .Open && st2.has_closing, "trimmed text submit starts closing")
	for i in 0..<40 {
		out2 = palette_frame(&ctx2, nil, style2, &st2, 48 + i64(i * 16))
		if out2.kind != .Open { break }
	}
	testing.expect(t, out2.kind == .Submitted && out2.text == "foo", "text submit trims whitespace")
}

@(test)
test_fuzzy_unicode_fold_whitespace_and_trim :: proc(t: ^testing.T) {
	spans: [dynamic]ui.Text_Span
	defer delete(spans)
	lit := ui.rgb(10, 20, 30)
	m := fuzzy_match("CAFE", "Café", &spans, lit)
	testing.expect(t, m.matched, "folded query matches accented target")
	testing.expect(t, len(spans) == 1 && spans[0].start == 0 && spans[0].end == 5, "accented span covers the full word")
	clear(&spans)
	m2 := fuzzy_match("  z p  ", "  Zoom pane  ", &spans, lit)
	testing.expect(t, m2.matched && len(spans) == 2, "query whitespace stripped and target trimmed")
	testing.expect(t, fuzzy_match("uber", "Über").matched, "diacritics fold")
	testing.expect(t, folded_text_equal("  Café  ", "cafe"), "exact fold trims and folds")
}

@(test)
test_tooltip_birth_frame_holds_zero_alpha :: proc(t: ^testing.T) {
	ctx := wctx()
	ui.keymap_init(&ctx)
	defer ui.destroy_context(&ctx)
	style := tooltip_style_default(&ctx)
	st: Tooltip_State
	defer tooltip_destroy(&st)
	TIP_KEY :: u64(0x7A1F)
	ANCH :: u64(0x7A1E)
	frame :: proc(ctx: ^ui.Context, st: ^Tooltip_State, style: Tooltip_Style, now: i64) {
		ui.begin_frame(ctx, {400, 200}, 1, now)
		ui.row(ctx, ui.Options{width = ui.sizing_fixed(400), height = ui.sizing_fixed(200)})
		ui.box(ctx, ui.Options{key = ANCH, width = ui.sizing_fixed(40), height = ui.sizing_fixed(20)})
		tip := Tip{at = Menu_At{anchor = ANCH, side = .Above, align = .Start}, text = "tip"}
		tooltip(ctx, TIP_KEY, st, tip, true, style)
		ui.end(ctx)
		_ = ui.end_frame(ctx)
	}
	frame(&ctx, &st, style, 0)
	for i in 1..=24 {
		frame(&ctx, &st, style, i64(i * 16))
	}
	testing.expect(t, !tooltip_visible(&st), "not shown before the rest completes")
	frame(&ctx, &st, style, 400)
	testing.expect(t, tooltip_visible(&st), "opens at the rest threshold")
	idx := find_node_index(&ctx, TIP_KEY)
	testing.expect(t, idx >= 0)
	if idx >= 0 {
		testing.expect(t, ctx.walk_alpha[idx] == 0, "birth frame stays at alpha 0 with nonzero dt")
	}
	frame(&ctx, &st, style, 416)
	idx = find_node_index(&ctx, TIP_KEY)
	testing.expect(t, idx >= 0)
	if idx >= 0 {
		testing.expect(t, ctx.walk_alpha[idx] > 0, "alpha advances the following frame")
	}
}

@(test)
test_chip_signal_disabled_and_layer_merge :: proc(t: ^testing.T) {
	ctx := wctx()
	defer ui.destroy_context(&ctx)
	style := chip_style_default(&ctx)
	style.active.has_radius = true
	style.active.radius = 9
	style.active.has_border = true
	style.active.border = ui.rgb(1, 2, 3)
	style.active.has_border_w = true
	style.active.border_w = 2
	frame :: proc(ctx: ^ui.Context, style: Chip_Style, disabled: bool) -> ui.Signal {
		ui.begin_frame(ctx, {400, 200}, 1, 0)
		ui.row(ctx, ui.Options{width = ui.sizing_fixed(400), height = ui.sizing_fixed(200)})
		if disabled { ui.push_disabled(ctx, true) }
		sig := chip_signal(ctx, 0xC4119, "Toggle", true, style)
		if disabled { ui.pop_disabled(ctx) }
		ui.end(ctx)
		_ = ui.end_frame(ctx)
		return sig
	}
	_ = frame(&ctx, style, false)
	idx := find_node_index(&ctx, 0xC4119)
	testing.expect(t, idx >= 0)
	if idx >= 0 {
		tt := ui.cur_tree(&ctx)
		dec := ui.node_walk_decor(tt, idx)
		testing.expect(t, dec != nil)
		if dec != nil {
			testing.expect(t, dec.radii[0] == 9, "active layer merges radius")
			testing.expect(t, dec.border_color == ui.rgb(1, 2, 3) && dec.border_w == 2, "active layer merges border")
		}
	}
	_ = frame(&ctx, style, true)
	ui.push_event(&ctx, ui.Event{kind = .Press, pos = {5, 5}, button = .Left})
	_ = frame(&ctx, style, true)
	ui.push_event(&ctx, ui.Event{kind = .Release, pos = {5, 5}, button = .Left})
	sig := frame(&ctx, style, true)
	testing.expect(t, !sig.left_clicked && !sig.hovering, "disabled chip suppresses clicks and hover")
}

@(test)
test_delayed_widget_outcomes_wake_next_frame :: proc(t: ^testing.T) {
	// 1. menu returning Chosen at k == 0 wakes next frame
	{
		ctx := wctx()
		defer ui.destroy_context(&ctx)
		style := menu_style_default(&ctx)
		anim: Menu_Anim
		items := []Menu_Item{menu_item("Close"), menu_item("Dup")}
		mframe :: proc(ctx: ^ui.Context, anim: ^Menu_Anim, style: Menu_Style, items: []Menu_Item, now: i64) -> Menu_Outcome {
			ui.begin_frame(ctx, {400, 300}, 1, now)
			ui.row(ctx, ui.Options{width = ui.sizing_fixed(400), height = ui.sizing_fixed(300)})
			ui.box(ctx, ui.Options{key = ANCHOR, width = ui.sizing_fixed(60), height = ui.sizing_fixed(20), clickable = true})
			out := menu(ctx, MENU_KEY, Menu_At{anchor = ANCHOR, side = .Below, align = .Start}, items, style, anim)
			ui.end(ctx)
			_ = ui.end_frame(ctx)
			return out
		}
		for i in 0..<40 { _ = mframe(&ctx, &anim, style, items, i64(i * 16)) }
		row0 := find_node_index(&ctx, ui.key_from_i(MENU_KEY, "row", 0))
		testing.expect(t, row0 >= 0)
		if row0 >= 0 {
			r0 := ui.cur_tree(&ctx).rects[row0]
			c := ui.Vec2{r0.x + r0.w * 0.5, r0.y + r0.h * 0.5}
			ui.push_event(&ctx, ui.Event{kind = .Press, pos = c, button = .Left})
			_ = mframe(&ctx, &anim, style, items, 700)
			ui.push_event(&ctx, ui.Event{kind = .Release, pos = c, button = .Left})
			_ = mframe(&ctx, &anim, style, items, 716)
			out := menu_outcome_open()
			final_now: i64 = 0
			for i in 0..<40 {
				final_now = 732 + i64(i * 16)
				out = mframe(&ctx, &anim, style, items, final_now)
				if out.kind != .Open { break }
			}
			testing.expect(t, out.kind == .Chosen && out.index == 0)
			testing.expect(t, ctx.wake_at_ms == final_now, "menu final Chosen frame wakes next frame")
		}
	}

	// 2. palette returning Chosen at k == 0 with invoker == 0 wakes next frame
	{
		ctx := wctx()
		ui.keymap_init(&ctx)
		defer ui.destroy_context(&ctx)
		style := palette_style_default(&ctx)
		st: Palette_State
		defer palette_state_destroy(&st)
		entries := []Palette_Entry{{title = "Toggle sidebar"}}
		for i in 0..<40 { _ = palette_frame(&ctx, entries, style, &st, i64(i * 16)) }
		testing.expect(t, st.invoker == 0, "opened with no prior focus")
		ui.push_event(&ctx, ui.Event{kind = .Key, code = .Enter})
		_ = palette_frame(&ctx, entries, style, &st, 700)
		out := Palette_Outcome{kind = .Open}
		final_now: i64 = 0
		for i in 0..<40 {
			final_now = 716 + i64(i * 16)
			out = palette_frame(&ctx, entries, style, &st, final_now)
			if out.kind != .Open { break }
		}
		testing.expect(t, out.kind == .Chosen && out.index == 0)
		testing.expect(t, ctx.wake_at_ms == final_now, "palette final Chosen frame wakes next frame")
	}

	// 3. modal_end scrim press (invoker == 0) wakes next frame
	{
		ctx := wctx()
		ui.keymap_init(&ctx)
		defer ui.destroy_context(&ctx)
		style := modal_style_default(&ctx)
		st := Modal_State{open = true}
		M_HOST :: u64(0x90DA1001)
		M_KEY :: u64(0x90DA1002)
		mod_frame :: proc(ctx: ^ui.Context, st: ^Modal_State, style: Modal_Style, now: i64) -> Modal_Outcome {
			ui.begin_frame(ctx, {400, 300}, 1, now)
			ui.column(ctx, ui.Options{key = M_HOST, width = ui.sizing_fixed(400), height = ui.sizing_fixed(300)})
			out := Modal_Outcome.Open
			if modal_begin(ctx, M_KEY, st, style) {
				ui.box(ctx, ui.Options{width = ui.sizing_fixed(40), height = ui.sizing_fixed(20)})
				out = modal_end(ctx, M_KEY)
				if out == .Dismissed { modal_close(ctx, M_KEY, st) }
			}
			ui.end(ctx)
			_ = ui.end_frame(ctx)
			return out
		}
		_ = mod_frame(&ctx, &st, style, 0)
		_ = mod_frame(&ctx, &st, style, 16)
		ui.push_event(&ctx, ui.Event{kind = .Press, pos = {2, 2}, button = .Left})
		out := mod_frame(&ctx, &st, style, 32)
		testing.expect(t, out == .Open && st.open, "scrim press keeps modal open")
		ui.push_event(&ctx, ui.Event{kind = .Release, pos = {2, 2}, button = .Left})
		out = mod_frame(&ctx, &st, style, 48)
		testing.expect(t, out == .Dismissed && !st.open)
		testing.expect(t, ctx.wake_at_ms == 48, "modal scrim dismiss wakes next frame")
	}

	// 4. combo debounce expiry emitting search_due on an idle timer frame wakes next frame
	{
		ctx := wctx()
		ui.keymap_init(&ctx)
		defer ui.destroy_context(&ctx)
		style := combo_style_default(&ctx)
		st: Combo_State
		defer combo_state_destroy(&st)
		opts := combo_opts_default()
		opts.filter = .None
		opts.debounce_ms = 150
		options := []Combo_Option{{label = "Alpha"}, {label = "Beta"}}
		for i in 0..<40 { _ = combo_frame(&ctx, opts, options, style, &st, i64(i * 16), true) }
		testing.expect(t, st.open)
		ui.push_event(&ctx, ui.Event{kind = .Text, text = "b"})
		_ = combo_frame(&ctx, opts, options, style, &st, 700, false)
		// advance past 150 ms debounce with no input event
		info := combo_frame(&ctx, opts, options, style, &st, 860, false)
		testing.expect(t, info.search_due && info.search_query == "b")
		testing.expect(t, ctx.wake_at_ms == 860, "combo debounce search_due wakes next frame")
	}
}

@(test)
test_combo_debounce_zero_local_trims_unicode_resyncs_and_label_prefix :: proc(t: ^testing.T) {
	// debounce_ms == 0 reports async search immediately under Filter.Local
	{
		ctx := wctx()
		ui.keymap_init(&ctx)
		defer ui.destroy_context(&ctx)
		style := combo_style_default(&ctx)
		st: Combo_State
		defer combo_state_destroy(&st)
		opts := combo_opts_default()
		opts.filter = .Local
		opts.debounce_ms = 0
		options := []Combo_Option{{label = "Alpha"}, {label = "Beta"}}
		_ = combo_frame(&ctx, opts, options, style, &st, 0, true)
		_ = combo_frame(&ctx, opts, options, style, &st, 16, true)
		testing.expect(t, st.open)
		ui.push_event(&ctx, ui.Event{kind = .Text, text = "al"})
		info := combo_frame(&ctx, opts, options, style, &st, 32, true)
		testing.expect(t, info.search_due && info.search_query == "al", "local filter debounce 0 reports immediately")
	}

	// Unicode whitespace is trimmed (NBSP-only query is empty)
	{
		ctx := wctx()
		ui.keymap_init(&ctx)
		defer ui.destroy_context(&ctx)
		style := combo_style_default(&ctx)
		st: Combo_State
		defer combo_state_destroy(&st)
		opts := combo_opts_default()
		opts.freedom = .Free
		options: []Combo_Option
		_ = combo_frame(&ctx, opts, options, style, &st, 0, true)
		_ = combo_frame(&ctx, opts, options, style, &st, 16, true)
		ui.push_event(&ctx, ui.Event{kind = .Text, text = "\u00A0"})
		_ = combo_frame(&ctx, opts, options, style, &st, 32, true)
		testing.expect(t, st.open)
		note_idx := find_node_index(&ctx, ui.key_from_i(C_KEY, "note", 0))
		testing.expect(t, note_idx >= 0)
		if note_idx >= 0 {
			tt := ui.cur_tree(&ctx)
			child := tt.nodes[note_idx].first
			got := ""
			if child >= 0 && tt.nodes[child].extra_idx >= 0 {
				te := &tt.extras[tt.nodes[child].extra_idx].data.(ui.Text_Extra)
				got = ui.extra_text(tt, te)
			}
			testing.expect(t, got == "No matches", "Unicode whitespace-only query is trimmed")
		}
	}

	// closed + unfocused field resyncs displayed text from st.shown
	{
		ctx := wctx()
		ui.keymap_init(&ctx)
		defer ui.destroy_context(&ctx)
		style := combo_style_default(&ctx)
		st: Combo_State
		defer combo_state_destroy(&st)
		opts := combo_opts_default()
		options := []Combo_Option{{label = "Alpha"}}
		combo_state_set_option(&st, 0, "Alpha")
		append(&st.input.text, 'X')
		st.input.anchor = i32(len(st.input.text))
		st.input.head = st.input.anchor
		_ = combo_frame(&ctx, opts, options, style, &st, 0, false)
		testing.expect(t, string(st.input.text[:]) == "Alpha", "closed unfocused field reverts to shown value")
	}

	// prefix bonus applies to label only, not detail/keywords
	{
		ctx := wctx()
		ui.keymap_init(&ctx)
		defer ui.destroy_context(&ctx)
		style := combo_style_default(&ctx)
		st: Combo_State
		defer combo_state_destroy(&st)
		opts := combo_opts_default()
		options := []Combo_Option{
			{label = "a-l"},
			{label = "zzz", detail = "alpha"},
		}
		_ = combo_frame(&ctx, opts, options, style, &st, 0, true)
		_ = combo_frame(&ctx, opts, options, style, &st, 16, true)
		ui.push_event(&ctx, ui.Event{kind = .Text, text = "al"})
		_ = combo_frame(&ctx, opts, options, style, &st, 32, true)
		ui.push_event(&ctx, ui.Event{kind = .Key, code = .Enter})
		info := combo_frame(&ctx, opts, options, style, &st, 48, true)
		testing.expect(t, info.changed && info.choice.kind == .Option && info.choice.index == 0, "label match ranks above detail prefix")
	}
}

@(test)
test_tooltip_wake_deadline_and_style_border_widths :: proc(t: ^testing.T) {
	ctx := wctx()
	defer ui.destroy_context(&ctx)
	style := tooltip_style_default(&ctx)
	st: Tooltip_State
	defer tooltip_destroy(&st)
	frame :: proc(ctx: ^ui.Context, st: ^Tooltip_State, style: Tooltip_Style, now: i64) {
		ui.begin_frame(ctx, {400, 300}, 1, now)
		ui.row(ctx, ui.Options{width = ui.sizing_fixed(400), height = ui.sizing_fixed(300)})
		ui.box(ctx, ui.Options{key = 0x711, width = ui.sizing_fixed(30), height = ui.sizing_fixed(20), clickable = true})
		tip := Tip{at = Menu_At{anchor = 0x711, side = .Above, align = .Start}, text = "first"}
		tooltip(ctx, 0x71F, st, tip, ui.hovered(ctx, 0x711), style)
		ui.end(ctx)
		_ = ui.end_frame(ctx)
	}
	frame(&ctx, &st, style, 0)
	frame(&ctx, &st, style, 16)
	ui.push_event(&ctx, ui.Event{kind = .Move, pos = {5, 5}})
	frame(&ctx, &st, style, 32)
	testing.expect(t, !tooltip_visible(&st), "rest still pending")
	testing.expect(t, ctx.wake_at_ms > ctx.now_ms && ctx.wake_at_ms <= ctx.now_ms + 400, "rest delay schedules a deadline wake, not a spin")

	// Jumping directly to the scheduled idle wake deadline (gap = 400ms > 250ms idle rule)
	// must still open the tooltip even though ui.begin_frame resets dt_ms to 0 after idle.
	wake_ms := ctx.wake_at_ms
	frame(&ctx, &st, style, wake_ms)
	testing.expect(t, tooltip_visible(&st), "tooltip opens on idle wake deadline")

	testing.expect(t, style.body_border_w == ui.dp(&ctx, 1), "tooltip style carries body_border_w")
	mstyle := modal_style_default(&ctx)
	testing.expect(t, mstyle.border_w == ui.dp(&ctx, 1), "modal style carries border_w")
}

@(test)
test_modal_wraps_body_and_clips_without_clipping_shadow :: proc(tst: ^testing.T) {
	ctx := wctx()
	ui.keymap_init(&ctx)
	defer ui.destroy_context(&ctx)
	cache, face := text.for_tests(context.allocator)
	defer text.deinit(&cache)
	ctx.text_cache = &cache

	theme := theme_dark()
	style := modal_style_themed(&ctx, &theme)
	st := Modal_State{open = true}
	HOST :: u64(0x90DA7001)
	MKEY :: u64(0x90DA7002)
	BODY :: u64(0x90DA7003)

	ui.begin_frame(&ctx, {800, 600}, 1, 0)
	ui.column(&ctx, ui.Options{key = HOST, width = ui.sizing_fixed(800), height = ui.sizing_fixed(600)})
	if modal_begin(&ctx, MKEY, &st, style) {
		ui.label(&ctx, "Arbitration check: palette/menu/tooltip above or below this card.", ui.Options{
			key = BODY, font = face, font_size = 14, text_color = theme.colors.on_surface_dim,
		})
		_ = modal_end(&ctx, MKEY)
	}
	ui.end(&ctx)
	testing.expect(tst, ui.end_frame(&ctx) == .None)

	tt := ui.cur_tree(&ctx)
	card_idx := ui.find_node_index(&ctx, MKEY)
	body_idx := ui.find_node_index(&ctx, BODY)
	testing.expect(tst, card_idx >= 0 && body_idx >= 0)
	card_r := tt.rects[card_idx]
	body_r := tt.rects[body_idx]
	testing.expect(tst, body_r.x + body_r.w <= card_r.x + card_r.w, "modal body label wraps inside card width")
	testing.expect(tst, ctx.walk_outer_clip[card_idx] == -1, "modal card shadow uses outer clip")
	testing.expect(tst, ctx.walk_clip[card_idx] >= 0, "modal card establishes Local clip for its contents")
}

@(test)
test_modal_scrim_dismisses_on_click_not_press :: proc(t: ^testing.T) {
	ctx := wctx()
	defer ui.destroy_context(&ctx)
	style := modal_style_default(&ctx)
	st := Modal_State{open = true}
	HOST :: u64(0xC11C1001)
	MKEY :: u64(0xC11C1002)
	frame :: proc(ctx: ^ui.Context, st: ^Modal_State, style: Modal_Style, now: i64) -> Modal_Outcome {
		ui.begin_frame(ctx, {400, 300}, 1, now)
		ui.column(ctx, ui.Options{key = HOST, width = ui.sizing_fixed(400), height = ui.sizing_fixed(300)})
		out := Modal_Outcome.Open
		if modal_begin(ctx, MKEY, st, style) {
			ui.box(ctx, ui.Options{width = ui.sizing_fixed(40), height = ui.sizing_fixed(20)})
			out = modal_end(ctx, MKEY)
		}
		ui.end(ctx)
		_ = ui.end_frame(ctx)
		return out
	}
	_ = frame(&ctx, &st, style, 0)
	_ = frame(&ctx, &st, style, 16)
	ui.push_event(&ctx, ui.Event{kind = .Press, pos = {2, 2}, button = .Left})
	testing.expect(t, frame(&ctx, &st, style, 32) == .Open, "scrim press does not dismiss before release")
	ui.push_event(&ctx, ui.Event{kind = .Release, pos = {2, 2}, button = .Left})
	testing.expect(t, frame(&ctx, &st, style, 48) == .Dismissed, "scrim release in place dismisses like a click")
}

@(test)
test_theme_text_input_clip_inset :: proc(t: ^testing.T) {
	ctx := wctx()
	defer ui.destroy_context(&ctx)
	ui.begin_frame(&ctx, {400, 100}, 2, 0)
	theme := theme_dark()
	testing.expect(t, theme.shapes.input_clip_inset == 10, "theme default clip inset is 10 logical px")
	style := text_input_style_themed(&ctx, &theme)
	inset, ok := style.clip_inset.?
	testing.expect(t, ok && inset == ui.dp(&ctx, 10), "themed input carries the scaled clip inset")
	_ = ui.end_frame(&ctx)
}

@(private = "file")
reverse_combo_filter :: proc(query: string, options: []Combo_Option, match_color: ui.Packed_Color, allocator: mem.Allocator, user: rawptr) -> Combo_Filter_Result {
	_ = query
	_ = match_color
	if calls := cast(^i32)user; calls != nil { calls^ += 1 }
	hits := make([]Combo_Hit, len(options), allocator)
	for i in 0..<len(options) {
		hits[i] = Combo_Hit{index = i32(len(options) - 1 - i)}
	}
	return Combo_Filter_Result{hits = hits}
}

@(test)
test_combo_filter_options_public_and_callback :: proc(t: ^testing.T) {
	options := []Combo_Option{
		{label = "2.0LPE Loc.Carrier200Mbps", detail = "25333", keywords = {"333"}},
		{label = "2.0LPE Loc.Carrier100Mbps", detail = "25332", keywords = {"332"}},
		{label = "SKU 25332", detail = "25332"},
	}
	by_keyword := filter_options("333", options)
	defer combo_filter_result_destroy(by_keyword)
	testing.expect(t, len(by_keyword.hits) >= 1 && by_keyword.hits[0].index == 0, "public filter ranks exact keyword match first")
	if len(by_keyword.hits) > 0 {
		testing.expect(t, len(combo_hit_spans(by_keyword.hits[0], by_keyword.spans)) == 0, "keyword-only match has no label highlight")
	}

	lit := ui.pack_srgb8(10, 20, 30, 255)
	by_label := filter_options("SKU", options, lit)
	defer combo_filter_result_destroy(by_label)
	testing.expect(t, len(by_label.hits) == 1 && by_label.hits[0].index == 2, "public filter finds the label")
	if len(by_label.hits) == 1 {
		spans := combo_hit_spans(by_label.hits[0], by_label.spans)
		testing.expect(t, len(spans) == 1 && spans[0].start == 0 && spans[0].end == 3 && spans[0].color == lit, "highlight span and match color carried")
	}

	all := filter_options("  ", options)
	defer combo_filter_result_destroy(all)
	testing.expect(t, len(all.hits) == len(options) && len(all.spans) == 0, "empty query lists all options in order")
	if len(all.hits) == len(options) {
		for i in 0..<len(all.hits) {
			testing.expect(t, all.hits[i].index == i32(i), "empty query preserves option index order")
		}
	}

	// Optional callback overrides Local ranking and receives filter_user.
	ctx := wctx()
	ui.keymap_init(&ctx)
	defer ui.destroy_context(&ctx)
	style := combo_style_default(&ctx)
	st: Combo_State
	defer combo_state_destroy(&st)
	opts := combo_opts_default()
	calls: i32
	opts.filter_proc = reverse_combo_filter
	opts.filter_user = &calls
	options3 := []Combo_Option{{label = "A"}, {label = "B"}, {label = "C"}}
	_ = combo_frame(&ctx, opts, options3, style, &st, 0, true)
	_ = combo_frame(&ctx, opts, options3, style, &st, 16, true)
	_ = combo_frame(&ctx, opts, options3, style, &st, 32, true)
	ui.push_event(&ctx, ui.Event{kind = .Key, code = .Enter})
	info := combo_frame(&ctx, opts, options3, style, &st, 48, true)
	testing.expect(t, calls > 0, "filter callback ran")
	testing.expect(t, info.changed && info.choice.kind == .Option && info.choice.index == 2, "callback ordering drives the committed option")
}

@(test)
test_combo_info_reports_key_idx_and_focus_edges :: proc(t: ^testing.T) {
	ctx := wctx()
	ui.keymap_init(&ctx)
	defer ui.destroy_context(&ctx)
	style := combo_style_default(&ctx)
	st: Combo_State
	defer combo_state_destroy(&st)
	opts := combo_opts_default()
	options := []Combo_Option{{label = "Alpha"}, {label = "Beta"}}
	field_key := ui.key_from(C_KEY, "field")

	frame :: proc(ctx: ^ui.Context, opts: Combo_Opts, options: []Combo_Option, style: Combo_Style, st: ^Combo_State, now: i64, focus_key: u64) -> Combo_Info {
		ui.begin_frame(ctx, {480, 320}, 1, now)
		ui.column(ctx, ui.Options{key = C_HOST, width = ui.sizing_fixed(480), height = ui.sizing_fixed(320)})
		ui.box(ctx, ui.Options{key = C_OTHER, width = ui.sizing_fixed(80), height = ui.sizing_fixed(24), clickable = true, focusable = true})
		if focus_key != 0 { ui.set_focus(ctx, focus_key) }
		info := combo(ctx, C_KEY, opts, options, style, st)
		ui.end(ctx)
		_ = ui.end_frame(ctx)
		return info
	}

	info := frame(&ctx, opts, options, style, &st, 0, field_key)
	info = frame(&ctx, opts, options, style, &st, 16, field_key)
	testing.expect(t, info.key == field_key, "Combo_Info key is the field node key")
	testing.expect(t, info.idx >= 0 && info.idx == find_node_index(&ctx, field_key), "Combo_Info idx is the field node index")
	testing.expect(t, info.focus_gained && !info.focus_lost, "focus_gained edge fires on arrival")
	info = frame(&ctx, opts, options, style, &st, 32, field_key)
	testing.expect(t, !info.focus_gained && !info.focus_lost, "focus edges fire once")
	_ = frame(&ctx, opts, options, style, &st, 48, C_OTHER)
	info = frame(&ctx, opts, options, style, &st, 64, 0)
	testing.expect(t, !info.focus_gained && info.focus_lost, "focus_lost edge fires on departure")
	testing.expect(t, info.key == field_key && info.idx == find_node_index(&ctx, field_key), "key and idx remain valid after focus loss")
}

@(test)
test_style_scope_mark_and_unwind :: proc(t: ^testing.T) {
	ctx: ui.Context
	ui.keymap_init(&ctx)
	defer ui.destroy_context(&ctx)

	ui.begin_frame(&ctx, {400, 300}, 1, 0)
	light := theme_light()
	dark := theme_dark()
	_ = theme_scope(&ctx, &dark)
	_ = style_scope(&ctx, {font_size = ui.Px(14)})

	mark := style_scope_mark(&ctx)
	// Simulate unclosed inner scopes (no matching *_pop calls).
	theme_push(&ctx, &light)
	style_push(&ctx, {font_size = ui.Px(22)})
	editor_style_push(&ctx, {font_size = ui.Px(30)})
	testing.expect_value(t, current_theme(&ctx).colors.background, light.colors.background)
	testing.expect_value(t, editor_style_scope_get(&ctx).font_size, ui.Px(30))

	style_scope_unwind(&ctx, mark)
	testing.expect_value(t, current_theme(&ctx).colors.background, dark.colors.background)
	ov, ok := active_style_overrides(&ctx)
	testing.expect(t, ok, "outer property scope preserved")
	testing.expect_value(t, ov.font_size.?, ui.Px(14))
	testing.expect(t, editor_style_scope_get(&ctx).font_size != ui.Px(30), "editor scope unwound")

	_ = ui.end_frame(&ctx)
}
