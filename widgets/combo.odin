package widgets

// The combobox: a text field that opens a list of options under it.
// Index-based (no generics): options carry
// label/detail/keywords and the choice reports an option index or the
// typed custom text. Filter.Local ranks a local list; Filter.None passes
// the app's already-filtered list through; an asynchronous source is
// driven by debounced search_due reports via ui.Timer. Only the visible
// rows are declared. A list press reclaims focus to the field, closing
// rows are non-clickable, and the popup flips above the field when there
// is no room below (keep_inside).

import "core:mem"
import "core:slice"
import ui "chiib:ui"
import t "chiib:text"

COMBO_OPEN_MS :: f32(1000.0 / 70.0)
COMBO_HOVER_MS :: f32(1000.0 / 60.0)
COMBO_EPS :: f32(0.005)
COMBO_SQUISH :: f32(0.1)

// Combo_Option is one thing the field can take.
Combo_Option :: struct {
	label:    string,
	detail:   string, // dimmer second text on the right
	keywords: []string, // extra searchable text, not shown
}

// Combo_Choice_Kind is what the field holds.
Combo_Choice_Kind :: enum u8 { None, Option, Custom }

// Combo_Choice is the field's value: an option index or typed text.
Combo_Choice :: struct {
	kind:   Combo_Choice_Kind,
	index:  i32, // valid for .Option
	custom: string, // valid for .Custom (borrowed from state)
}

// Combo_Freedom allows text that is not an option.
Combo_Freedom :: enum u8 { Restricted, Free }

// Combo_Filter selects who filters the options.
Combo_Filter :: enum u8 { Local, None }

// Combo_Hit is one option left by filtering, in ranked order. `spans_off` and
// `spans_cnt` address label highlight spans in the owning filter result.
Combo_Hit :: struct {
	index:     i32, // index into the options slice
	score:     i32, // ranking score (higher ranks first)
	spans_off: i32,
	spans_cnt: i32,
}

// Combo_Filter_Result is the filtered hit list plus the spans it references.
// Free both slices with combo_filter_result_destroy when not using a
// frame-scoped allocator.
Combo_Filter_Result :: struct {
	hits:  []Combo_Hit,
	spans: []ui.Text_Span,
}

// Combo_Filter_Proc ranks and filters options for a query. It is called for
// Combo_Filter.Local when set on Combo_Opts.filter_proc. Every hit index must
// address an option in options; allocate the result slices from allocator
// (frame-scoped in the widget); user is Combo_Opts.filter_user.
Combo_Filter_Proc :: proc(
	query: string,
	options: []Combo_Option,
	match_color: ui.Packed_Color,
	allocator: mem.Allocator,
	user: rawptr,
) -> Combo_Filter_Result

// combo_filter_result_destroy frees a filter result allocated from allocator.
combo_filter_result_destroy :: proc(res: Combo_Filter_Result, allocator := context.allocator) {
	if !ui.allocator_can_free(allocator) { return }
	delete(res.hits, allocator)
	delete(res.spans, allocator)
}

// combo_hit_spans returns the label highlight ranges of one hit.
combo_hit_spans :: proc(hit: Combo_Hit, spans: []ui.Text_Span) -> []ui.Text_Span {
	if hit.spans_cnt <= 0 { return nil }
	lo := int(hit.spans_off)
	hi := lo + int(hit.spans_cnt)
	if lo < 0 || hi > len(spans) || hi <= lo { return nil }
	return spans[lo:hi]
}

// Combo_Opts is what the app says each frame about the field.
Combo_Opts :: struct {
	freedom:     Combo_Freedom,
	filter:      Combo_Filter,
	filter_proc: Combo_Filter_Proc, // optional Local ranking override (nil = built-in)
	filter_user: rawptr,
	placeholder: string,
	debounce_ms: i64, // async search delay in ms (0 = report immediately)
	max_visible: i32,
	loading:     bool, // async source working on the last query
	message:     string, // status row text instead of / after rows
}

// combo_opts_default returns a restricted local-filter field with
// debounce 250 ms and 8 visible rows.
combo_opts_default :: proc() -> Combo_Opts {
	return Combo_Opts{
		freedom = .Restricted,
		filter = .Local,
		debounce_ms = 250,
		max_visible = 8,
	}
}

// Combo_Info is what happened this frame.
Combo_Info :: struct {
	key:          u64, // the field node's key
	idx:          i32, // the field node's index in the current tree (-1 = absent)
	changed:      bool, // a choice was committed this frame
	choice:       Combo_Choice, // the field's current value
	search_due:   bool, // async search request for search_query
	search_query: string,
	open:         bool,
	focus_gained: bool,
	focus_lost:   bool,
}

// Combo_State is the app-owned state of one field. Zero value ready;
// free with combo_state_destroy.
Combo_State :: struct {
	input:          Text_Input_State,
	chosen_kind:    Combo_Choice_Kind,
	chosen_index:   i32,
	shown:          [dynamic]u8, // the closed field's text
	open:           bool,
	typed:          bool, // the text is a query (typed since opening)
	last_text:      [dynamic]u8, // previous frame's input text
	highlight:      i32, // row position in the listed hits (-1 = none)
	moved:          bool, // the user moved the highlight with the keys
	scroll:         ui.Scroll_State,
	frozen:         [dynamic]u8, // query the popup keeps while fading closed
	has_reported:   bool, // async initial empty query reported
	reported:       [dynamic]u8, // last reported async query
	debounce:       ui.Timer,
}

@(private = "file")
combo_copy :: proc(dst: ^[dynamic]u8, s: string) {
	clear(dst)
	for i in 0..<len(s) { append(dst, s[i]) }
}

@(private = "file")
combo_close_text :: proc(st: ^Combo_State) {
	combo_copy(&st.input.text, string(st.shown[:]))
	st.input.anchor = i32(len(st.input.text))
	st.input.head = st.input.anchor
	combo_copy(&st.last_text, string(st.shown[:]))
}

// combo_state_set_option sets the value to option `index` with the text
// `label` the closed field shows.
combo_state_set_option :: proc(st: ^Combo_State, index: i32, label: string) {
	st.chosen_kind = .Option
	st.chosen_index = index
	combo_copy(&st.shown, label)
	combo_close_text(st)
}

// combo_state_set_custom sets the value to typed custom text.
combo_state_set_custom :: proc(st: ^Combo_State, text: string) {
	st.chosen_kind = .Custom
	st.chosen_index = -1
	combo_copy(&st.shown, text)
	combo_close_text(st)
}

// combo_state_clear clears the value and the field text.
combo_state_clear :: proc(st: ^Combo_State) {
	st.chosen_kind = .None
	st.chosen_index = -1
	clear(&st.shown)
	clear(&st.input.text)
	st.input.anchor = 0
	st.input.head = 0
	clear(&st.last_text)
}

// combo_state_choice returns the field's current value.
combo_state_choice :: proc(st: ^Combo_State) -> Combo_Choice {
	switch st.chosen_kind {
	case .None: return Combo_Choice{kind = .None}
	case .Option: return Combo_Choice{kind = .Option, index = st.chosen_index}
	case .Custom: return Combo_Choice{kind = .Custom, custom = string(st.shown[:])}
	}
	return Combo_Choice{kind = .None}
}

// combo_state_destroy frees the state's owned dynamic fields.
combo_state_destroy :: proc(st: ^Combo_State) {
	delete(st.input.text)
	delete(st.shown)
	delete(st.last_text)
	delete(st.frozen)
	delete(st.reported)
}

// combo_open_key is the anim-store key of the list's open/fade t.
combo_open_key :: proc(key: u64) -> u64 {
	return ui.key_from(key, "open")
}

@(private = "file")
combo_hover_key :: proc(key: u64, option: i32) -> u64 {
	return ui.key_from_i(key, "hover", u64(option))
}

// Combo_Style is the field and list look. Lengths are physical Px
// (scaled by combo_style_themed(ctx, theme)); colors are packed sRGB8.
Combo_Style :: struct {
	input:            Text_Input_Style,
	field_font:       t.Font_Id,
	field_size:       ui.Px,
	field_h:          ui.Px,
	body_bg:          ui.Packed_Color,
	body_border:      ui.Packed_Color,
	body_border_w:    ui.Px,
	body_radius:      ui.Px,
	pad:              ui.Px,
	row_text:         ui.Packed_Color,
	row_font:         t.Font_Id,
	row_size:         ui.Px,
	row_h:            ui.Px,
	detail_text:      ui.Packed_Color,
	detail_text_lit:  ui.Packed_Color,
	match_text:       ui.Packed_Color,
	chosen_fill:      ui.Packed_Color,
	selected_fill:    ui.Packed_Color,
	hover_fill:       ui.Packed_Color,
	row_radius:       ui.Px,
	row_pad_x:        ui.Px,
	row_gap:          ui.Px,
	min_width:        ui.Px,
	offset:           ui.Px,
	shadow:           ui.Packed_Color,
	shadow_blur:      ui.Px,
	shadow_dy:        ui.Px,
	backdrop_blur:    ui.Px,
	backdrop_noise:   f32,
}

// combo_style_themed returns the look derived from theme, lengths scaled
// at the context's display scale.
combo_style_themed :: proc(ctx: ^ui.Context, theme: ^Theme) -> Combo_Style {
	c := theme.colors
	sh_col, sh_blur, sh_dy := popup_shadow(ctx, theme)
	body_bg, blur_px := overlay_surface_style(ctx, theme, c.surface_raised)
	return Combo_Style{
		input = text_input_style_themed(ctx, theme),
		field_font = theme.fonts.body,
		field_size = ui.dp(ctx, theme.text.field),
		field_h = ui.dp(ctx, 30),
		body_bg = body_bg,
		body_border = c.border_raised,
		body_border_w = ui.dp(ctx, theme.shapes.border_w),
		body_radius = ui.dp(ctx, theme.shapes.radius_m),
		pad = ui.dp(ctx, theme.spacing.xs),
		row_text = c.on_surface,
		row_font = theme.fonts.body,
		row_size = ui.dp(ctx, theme.text.small),
		row_h = ui.dp(ctx, 26),
		detail_text = c.on_surface_dim,
		detail_text_lit = c.on_surface,
		match_text = c.accent,
		chosen_fill = with_alpha(c.accent, 18),
		selected_fill = with_alpha(c.accent, 41),
		hover_fill = with_alpha(c.accent, 23),
		row_radius = ui.dp(ctx, theme.shapes.radius_s),
		row_pad_x = ui.dp(ctx, theme.spacing.m),
		row_gap = ui.dp(ctx, 12),
		min_width = ui.dp(ctx, 180),
		offset = ui.dp(ctx, 4),
		shadow = sh_col,
		shadow_blur = sh_blur,
		shadow_dy = sh_dy,
		backdrop_blur = blur_px,
		backdrop_noise = overlay_surface_noise(theme),
	}
}

// combo_style_default returns the active theme/scope look, lengths scaled
// at the context's display scale.
combo_style_default :: proc(ctx: ^ui.Context) -> Combo_Style {
	theme := current_theme_ptr(ctx)
	st := combo_style_themed(ctx, theme)
	st.input = text_input_style_default(ctx)
	st.field_font = resolve_text_font(ctx, 0, theme)
	st.field_size = resolve_font_size(ctx, 0, theme, ui.dp(ctx, theme.text.field))
	st.row_font = resolve_text_font(ctx, 0, theme)
	st.row_size = resolve_font_size(ctx, 0, theme, ui.dp(ctx, theme.text.small))
	apply_scope_overrides(ctx, text_color = &st.row_text, bg = &st.body_bg, border = &st.body_border, border_w = &st.body_border_w, radius = &st.body_radius)
	if v, ok := style_scope_selection_color(ctx); ok { st.selected_fill = v }
	return st
}

@(private = "file")
ascii_equal_fold_trim :: proc(a, b: string) -> bool {
	return folded_text_equal(a, b)
}

@(private = "file")
combo_option_exact :: proc(opt: Combo_Option, q: string) -> bool {
	if ascii_equal_fold_trim(opt.label, q) { return true }
	if len(opt.detail) > 0 && ascii_equal_fold_trim(opt.detail, q) { return true }
	for kw in opt.keywords {
		if ascii_equal_fold_trim(kw, q) { return true }
	}
	return false
}

// filter_options returns the options matching query, best first, with coalesced
// label highlight spans in the result's spans backing. An empty query lists all
// options in their original order. Exact keyword/label/detail matches rank
// first, then label prefix matches, then fuzzy matches over label, detail and
// keywords; ties keep the options' order. Spans carry match_color.
filter_options :: proc(
	query: string,
	options: []Combo_Option,
	match_color: ui.Packed_Color = 0,
	allocator := context.allocator,
) -> Combo_Filter_Result {
	spans := make([dynamic]ui.Text_Span, 0, 8, allocator)
	hits := make([dynamic]Combo_Hit, 0, len(options), allocator)
	qtrim := ui.trim_space(query)
	if len(qtrim) == 0 {
		for i in 0..<len(options) {
			append(&hits, Combo_Hit{index = i32(i)})
		}
		return Combo_Filter_Result{hits = hits[:], spans = spans[:]}
	}
	for i in 0..<len(options) {
		opt := options[i]
		before := len(spans)
		label_m := fuzzy_match(qtrim, opt.label, &spans, match_color)
		best: i32 = -0x7FFFFFFF
		have := false
		if label_m.matched {
			best = label_m.score + 20
			have = true
		}
		label_cnt := len(spans) - before
		if len(opt.detail) > 0 {
			dm := fuzzy_match(qtrim, opt.detail, nil, 0, false)
			if dm.matched && (!have || dm.score > best) {
				best = dm.score
				have = true
			}
		}
		for kw in opt.keywords {
			km := fuzzy_match(qtrim, kw, nil, 0, false)
			if km.matched && (!have || km.score > best) {
				best = km.score
				have = true
			}
		}
		if have {
			append(&hits, Combo_Hit{
				index = i32(i), score = best,
				spans_off = i32(before),
				spans_cnt = label_m.matched ? i32(label_cnt) : 0,
			})
		}
	}
	slice.sort_by(hits[:], proc(a, b: Combo_Hit) -> bool {
		if a.score != b.score { return a.score > b.score }
		return a.index < b.index
	})
	return Combo_Filter_Result{hits = hits[:], spans = spans[:]}
}

@(private = "file")
combo_freeze :: proc(st: ^Combo_State, query: string) {
	combo_copy(&st.frozen, query)
}

@(private = "file")
combo_scroll_to_highlight :: proc(st: ^Combo_State, opts: Combo_Opts, style: Combo_Style, hits_len: i32) {
	if st.highlight < 0 { return }
	row_h := f32(style.row_h)
	if row_h <= 0 { return }
	visible := f32(max(opts.max_visible, 1)) * row_h
	top := f32(st.scroll.scroll_y)
	y0 := f32(st.highlight) * row_h
	y1 := y0 + row_h
	if y0 < top {
		st.scroll.scroll_y = ui.Px(y0)
	} else if y1 > top + visible {
		st.scroll.scroll_y = ui.Px(y1 - visible)
	}
	max_y := max(f32(hits_len) * row_h - visible, 0)
	y := f32(st.scroll.scroll_y)
	if y < 0 { y = 0 }
	if y > max_y { y = max_y }
	st.scroll.scroll_y = ui.Px(y)
}

@(private = "file")
combo_initial_highlight :: proc(opts: Combo_Opts, hits: []Combo_Hit, options: []Combo_Option, query: string, st: ^Combo_State) -> i32 {
	if len(hits) == 0 { return -1 }
	q := ui.trim_space(query)
	if len(q) == 0 {
		if st.chosen_kind == .Option {
			for h, i in hits {
				if h.index == st.chosen_index { return i32(i) }
			}
		}
		if opts.freedom == .Restricted { return 0 }
		return -1
	}
	if opts.freedom == .Restricted { return 0 }
	if combo_option_exact(options[hits[0].index], q) { return 0 }
	return -1
}

@(private = "file")
Combo_Detail_Fit :: enum u8 { Whole, Cut, Gone }

// combo_fit_row decides how an option's label and detail share the row's
// inner width: the label keeps what it needs (cut only when it alone is
// wider than the row), the detail takes the remaining room.
@(private = "file")
combo_fit_row :: proc(ctx: ^ui.Context, font: t.Font_Id, size: ui.Px, label, detail: string, inner_w, gap: ui.Px) -> (bool, Combo_Detail_Fit, ui.Px) {
	label_w := ui.measure_text(ctx, label, font, f32(size)).x
	if label_w > inner_w + 0.5 { return true, .Gone, 0 }
	if len(detail) == 0 { return false, .Whole, 0 }
	dw := ui.measure_text(ctx, detail, font, f32(size)).x
	room := inner_w - label_w - gap
	if dw <= room + 0.5 { return false, .Whole, dw }
	if room > 0 { return false, .Cut, room }
	return false, .Gone, 0
}

@(private = "file")
combo_empty_note :: proc(query: string, alloc: mem.Allocator) -> string {
	prefix := "No match — Enter uses “"
	suffix := "”"
	total := len(prefix) + len(query) + len(suffix)
	out := make([]u8, total, alloc)
	i := 0
	for c in transmute([]u8)prefix { out[i] = c; i += 1 }
	for c in transmute([]u8)query { out[i] = c; i += 1 }
	for c in transmute([]u8)suffix { out[i] = c; i += 1 }
	return string(out)
}

@(private = "file")
combo_note_text :: proc(opts: Combo_Opts, note_index: int, query: string, alloc: mem.Allocator) -> string {
	i := note_index
	if opts.loading {
		if i == 0 { return "searching…" }
		i -= 1
	}
	if len(opts.message) > 0 {
		if i == 0 { return opts.message }
		i -= 1
	}
	_ = i
	if opts.freedom == .Free {
		q := ui.trim_space(query)
		if len(q) > 0 { return combo_empty_note(q, alloc) }
	}
	return "No matches"
}

// combo declares the field and, while open or fading closed, its list.
// `key` is the combo identity; the field node is keyed key_from(key,
// "field") and the list node key_from(key, "popup"). The list floats
// from the field node (declared in the current container). Returns this
// frame's info.
combo :: proc(ctx: ^ui.Context, key: u64, opts: Combo_Opts, options: []Combo_Option, style: Combo_Style = {}, st: ^Combo_State) -> Combo_Info {
	assert(key != 0, "combo requires a key")
	assert(st != nil, "combo requires state")
	sty := merge_style(style, combo_style_default(ctx))
	field_key := ui.key_from(key, "field")
	popup_key := ui.key_from(key, "popup")
	scroll_key := ui.key_from(key, "scroll")

	info: Combo_Info
	info.key = field_key
	info.idx = -1
	info.choice = combo_state_choice(st)

	// list-press focus reclaim: pressing the popup (rows, scrollbar,
	// padding) must not let the field lose focus and cancel the combo
	reclaimed := false
	if st.open && ctx.press_this_frame && !ui.press_outside(ctx, popup_key) {
		ui.set_focus(ctx, field_key)
		reclaimed = true
	}
	_ = reclaimed

	prev_was_focused := st.input.was_focused

	// field
	topts := Text_Input_Opts{no_esc_unfocus = true} // combo owns Escape while open
	topts.placeholder = opts.placeholder
	res := text_input(ctx, field_key, ui.Options{
		width = ui.sizing_fill(1),
		height = ui.sizing_fixed(sty.field_h),
		font = sty.field_font,
		font_size = sty.field_size,
	}, topts, &st.input, sty.input)
	if idx, ok := ui.lookup_cur(ctx, field_key); ok { info.idx = idx }

	inert_ptr := ui.inert_has(ctx, .Pointer)
	inert_kbd := ui.inert_has(ctx, .Keyboard)
	focused := !inert_kbd && ctx.focus_id_prev == field_key
	focus_gained := focused && !prev_was_focused
	// a value the app set while the field is not being edited
	if !st.open && !focused && string(st.input.text[:]) != string(st.shown[:]) {
		combo_close_text(st)
	}
	prev_text := string(st.last_text[:])
	input_str := string(st.input.text[:])
	text_changed := input_str != prev_text
	pressed := !inert_ptr && ctx.press_this_frame && ctx.claimant_key == field_key && ctx.claimant_button == .Left

	opened_this_frame := false
	if !st.open {
		down := false
		if focused {
			down = ui.key_press(ctx, field_key, .Down, 0, 0)
		}
		if focused && (focus_gained || pressed || text_changed || down) {
			st.open = true
			opened_this_frame = true
			st.typed = text_changed && !focus_gained
			st.highlight = -1
			st.moved = false
			st.scroll = {}
			st.has_reported = false
			clear(&st.reported)
			if (focus_gained || pressed || down) && !text_changed {
				st.input.anchor = 0
				st.input.head = i32(len(st.input.text))
			}
			ui.wake_next_frame(ctx)
		}
	} else {
		// close triggers while open: Escape, press outside both, focus lost
		outside_both := ctx.press_this_frame &&
			ui.press_outside(ctx, field_key) && ui.press_outside(ctx, popup_key)
		if ui.key_take(ctx, .Escape, 0, 0) || outside_both || res.focus_lost {
			query := combo_active_query(st)
			combo_freeze(st, query)
			st.open = false
			combo_close_text(st)
			ui.timer_stop(&st.debounce)
			ui.wake_next_frame(ctx)
		} else if text_changed {
			st.typed = true
			st.highlight = -1
			st.moved = false
			st.scroll = {}
		}
	}

	// When closed, advance only the closing animation and skip filtering/sorting
	// entirely once faded out.
	pre_k: f32 = 0
	if !st.open {
		pre_k = ui.anim_from(ctx, combo_open_key(key), 0, 0, COMBO_OPEN_MS, COMBO_EPS)
		if pre_k != 0 { ui.wake_next_frame(ctx) }
		if pre_k <= 0 { return info }
	}

	query_str := combo_active_query(st)

	// filtering / ranking (frame-arena scratch, zero steady-state alloc)
	frame_al := ui.frame_allocator(ctx)
	spans: []ui.Text_Span
	hits: []Combo_Hit
	qtrim := ui.trim_space(query_str)
	if opts.filter == .None {
		spans_buf := make([dynamic]ui.Text_Span, 0, 8, frame_al)
		hits_buf := make([dynamic]Combo_Hit, 0, len(options), frame_al)
		for i in 0..<len(options) {
			before := len(spans_buf)
			if len(qtrim) > 0 {
				_ = fuzzy_match(qtrim, options[i].label, &spans_buf, sty.match_text)
			}
			append(&hits_buf, Combo_Hit{
				index = i32(i), score = 0,
				spans_off = i32(before), spans_cnt = i32(len(spans_buf) - before),
			})
		}
		spans = spans_buf[:]
		hits = hits_buf[:]
	} else {
		result: Combo_Filter_Result
		if opts.filter_proc != nil {
			result = opts.filter_proc(query_str, options, sty.match_text, frame_al, opts.filter_user)
		} else {
			result = filter_options(query_str, options, sty.match_text, frame_al)
		}
		spans = result.spans
		hits = result.hits
	}

	hit_count := i32(len(hits))
	if st.open && !st.moved {
		at := combo_initial_highlight(opts, hits, options, query_str, st)
		if at != st.highlight {
			st.highlight = at
			combo_scroll_to_highlight(st, opts, sty, hit_count)
		}
	}
	if st.highlight >= hit_count {
		st.highlight = hit_count > 0 ? hit_count - 1 : -1
	}
	if hit_count == 0 { st.highlight = -1 }

	// keyboard navigation + commit
	if st.open && focused {
		page := max(opts.max_visible, 1)
		for ui.key_press(ctx, field_key, .Down, 0, 0) {
			st.moved = true
			if hit_count > 0 {
				if st.highlight < 0 { st.highlight = 0 } else if st.highlight < hit_count - 1 { st.highlight += 1 }
			}
			combo_scroll_to_highlight(st, opts, sty, hit_count)
		}
		for ui.key_press(ctx, field_key, .Up, 0, 0) {
			st.moved = true
			if st.highlight > 0 { st.highlight -= 1 } else if hit_count > 0 { st.highlight = 0 }
			combo_scroll_to_highlight(st, opts, sty, hit_count)
		}
		for ui.key_press(ctx, field_key, .Page_Down, 0, 0) {
			st.moved = true
			if hit_count > 0 {
				if st.highlight < 0 { st.highlight = 0 } else { st.highlight = min(st.highlight + page, hit_count - 1) }
			}
			combo_scroll_to_highlight(st, opts, sty, hit_count)
		}
		for ui.key_press(ctx, field_key, .Page_Up, 0, 0) {
			st.moved = true
			if st.highlight < 0 { st.highlight = 0 } else { st.highlight = max(st.highlight - page, 0) }
			combo_scroll_to_highlight(st, opts, sty, hit_count)
		}
		entered := ui.key_press(ctx, field_key, .Enter, 0, 0) || res.committed
		if entered {
			commit: i32 = -1
			handled := false
			if st.highlight >= 0 && int(st.highlight) < len(hits) {
				commit = hits[st.highlight].index
			} else if opts.freedom == .Free && st.typed && len(qtrim) > 0 {
				combo_freeze(st, query_str)
				combo_state_set_custom(st, qtrim)
				st.open = false
				ui.timer_stop(&st.debounce)
				info.changed = true
				handled = true
				ui.wake_next_frame(ctx)
			} else if opts.freedom == .Restricted && len(hits) > 0 {
				commit = hits[0].index
			}
			if commit >= 0 && int(commit) < len(options) {
				combo_freeze(st, query_str)
				combo_state_set_option(st, commit, options[commit].label)
				st.open = false
				ui.timer_stop(&st.debounce)
				info.changed = true
				handled = true
				ui.wake_next_frame(ctx)
			}
			if !handled {
				// nothing to take: the field returns to its value
				combo_freeze(st, query_str)
				st.open = false
				combo_close_text(st)
				ui.timer_stop(&st.debounce)
				ui.wake_next_frame(ctx)
			}
		}
	}
	if st.highlight >= hit_count {
		st.highlight = hit_count > 0 ? hit_count - 1 : -1
	}

	// debounced async search reporting (debounce_ms == 0 reports at once)
	async := opts.debounce_ms >= 0 || opts.filter == .None
	if st.open && async {
		if opened_this_frame && st.typed {
			// typing into a closed field is a query already: report it now
			info.search_due = true
			info.search_query = query_str
			st.has_reported = true
			combo_copy(&st.reported, query_str)
			ui.timer_stop(&st.debounce)
		} else {
			if !st.has_reported {
				info.search_due = true
				info.search_query = ""
				st.has_reported = true
				clear(&st.reported)
			}
			if st.typed {
				if text_changed {
					ui.timer_restart(ctx, &st.debounce)
				}
				if ui.timer_running(&st.debounce) {
					ui.timer_wake(ctx, &st.debounce, opts.debounce_ms)
					elapsed, ok := ui.timer_elapsed(ctx, &st.debounce)
					if ok && elapsed >= opts.debounce_ms {
						ui.timer_stop(&st.debounce)
						if query_str != string(st.reported[:]) {
							info.search_due = true
							info.search_query = query_str
							combo_copy(&st.reported, query_str)
							ui.wake_next_frame(ctx)
						}
					}
				}
			}
		}
	}

	// rows: hits then notes
	note_count := 0
	if opts.loading { note_count += 1 }
	if len(opts.message) > 0 { note_count += 1 }
	if hit_count == 0 && !opts.loading && len(opts.message) == 0 { note_count += 1 }
	total_rows := int(hit_count) + note_count

	// list animation: target from current open state; declare while
	// open or while the closing fade still has k > 0
	k := pre_k
	if st.open || pre_k == 0 {
		target: f32 = st.open ? 1 : 0
		k = ui.anim_from(ctx, combo_open_key(key), 0, target, COMBO_OPEN_MS, COMBO_EPS)
		if k != target { ui.wake_next_frame(ctx) }
	}
	if st.open || k > 0 {
		max_visible := max(int(opts.max_visible), 1)
		shown_rows := min(total_rows, max_visible)
		if shown_rows < 1 { shown_rows = 1 }
		row_h := sty.row_h
		view_h := ui.Px(f32(shown_rows) * f32(row_h))
		field_w := sty.min_width
		if r, ok := ui.last_rect(ctx, field_key); ok && r.w > field_w { field_w = r.w }
		inner_w := field_w - 2 * sty.pad
		if inner_w < 0 { inner_w = 0 }

		st.scroll.content_w = 0
		st.scroll.content_h = ui.Px(f32(total_rows) * f32(row_h))

		blur_k := sty.backdrop_blur * ui.Px(k)
		ui.push_alpha(ctx, k)
		popup_node := ui.column(ctx, ui.Options{
			key = popup_key,
			width = ui.sizing_fixed(field_w),
			height = ui.sizing_fixed(view_h + 2 * sty.pad),
			bg = overlay_blur_active(sty.body_bg, blur_k) ? 0 : sty.body_bg,
			border = sty.body_border,
			border_w = sty.body_border_w,
			radius = sty.body_radius,
			shadow = sty.shadow,
			shadow_blur = sty.shadow_blur,
			shadow_dy = sty.shadow_dy,
			layer = .Popover,
			clickable = true,
			squish = COMBO_SQUISH * (1 - k),
			squish_at = .TopLeft,
			float = ui.Float_Spec{
				anchor = field_key, at = .Below, dy = sty.offset, keep_inside = true,
			},
			pad = ui.pad_all(sty.pad),
			gap = 0,
			sem = ui.Sem_Opts{role = .List},
		})
		apply_overlay_backdrop(ctx, popup_node, sty.body_bg, blur_k, sty.backdrop_noise * k)

		sopts := ui.Scroll_Opts{
			key = scroll_key,
			width = ui.sizing_fill(1),
			height = ui.sizing_fixed(view_h),
			bg = 0,
			axes = {.Y},
		}
		panel := ui.scroll_begin(ctx, sopts, &st.scroll)

		// visible rows only (fixed row height), predicted at this frame's
		// wheel peek and clamped to the reach a shrunken list leaves
		scroll_y := f32(st.scroll.scroll_y)
		if scroll_y < 0 { scroll_y = 0 }
		advance: f32 = 0
		if scan := ui.wheel_peek(ctx, scroll_key, 0, ui.Mods_Ctrl | ui.Mods_Alt | ui.Mods_Super); scan.claimed {
			advance = scan.dy
		}
		reach := max(f32(total_rows) * f32(row_h) - f32(view_h), 0)
		offset := clamp(scroll_y + advance, 0, reach)
		first := 0
		if row_h > 0 { first = int(offset / f32(row_h)) }
		if first > total_rows { first = total_rows }
		last := min(first + shown_rows + 2, total_rows)
		if last < first { last = first }

		ui.column(ctx, ui.Options{
			width = ui.sizing_fixed(inner_w), height = ui.sizing_fit(),
			hit = .Pass,
		})
		if first > 0 {
			ui.box(ctx, ui.Options{
				width = ui.sizing_fixed(inner_w),
				height = ui.sizing_fixed(ui.Px(f32(first) * f32(row_h))),
				hit = .Ignore,
			})
		}
		slot := first
		for slot < last {
			if slot < int(hit_count) {
				hit := hits[slot]
				opt := options[hit.index]
				row_key := ui.key_from_i(key, "row", u64(hit.index))
				hovered_row := st.open && ui.hovered(ctx, row_key)
				want: f32 = hovered_row ? 1 : 0
				h := ui.anim_from(ctx, combo_hover_key(key, hit.index), 0, want, COMBO_HOVER_MS, COMBO_EPS)
				is_selected := st.highlight == i32(slot)
				is_chosen := st.chosen_kind == .Option && st.chosen_index == hit.index
				fill: ui.Packed_Color = 0
				if is_selected {
					fill = sty.selected_fill
				} else if is_chosen {
					fill = sty.chosen_fill
				} else if h > 0 {
					base_a := f32(u32(sty.hover_fill) >> 24)
					a := u8(base_a * h + 0.5)
					if a > 0 { fill = with_alpha(sty.hover_fill, a) }
				}
				lit: f32 = is_selected ? 1 : h
				detail_color := blend_packed(sty.detail_text, sty.detail_text_lit, lit)
				label_cut, detail_fit, detail_w := combo_fit_row(ctx, sty.row_font, sty.row_size, opt.label, opt.detail, max(inner_w - 2 * sty.row_pad_x, 0), sty.row_gap)
				ui.row(ctx, ui.Options{
					key = row_key,
					width = ui.sizing_fixed(inner_w),
					height = ui.sizing_fixed(row_h),
					bg = fill,
					radius = sty.row_radius,
					clickable = st.open,
					hit = st.open ? .Auto : .Ignore,
					clip = .Local,
					pad = {sty.row_pad_x, 0, sty.row_pad_x, 0},
					gap = sty.row_gap,
					cross = .Center,
					justify = .Start,
					sem = ui.Sem_Opts{
						role = .List_Item,
						label = opt.label,
						states = is_selected ? ui.Sem_State{.Selected} : ui.Sem_State{},
					},
				})
				title_spans := combo_hit_spans(hit, spans)
				ui.label(ctx, opt.label, ui.Options{
					width = ui.sizing_fill(1),
					font = sty.row_font,
					font_size = sty.row_size,
					text_color = sty.row_text,
					wrap = .None,
					no_select = true,
					hit = .Ignore,
					spans = title_spans,
					ellipsize = label_cut,
				})
				if len(opt.detail) > 0 && detail_fit != .Gone {
					detail_opts := ui.Options{
						font = sty.row_font,
						font_size = sty.row_size,
						text_color = detail_color,
						wrap = .None,
						no_select = true,
						hit = .Ignore,
					}
					if detail_fit == .Cut {
						detail_opts.width = ui.sizing_fixed(detail_w)
						detail_opts.ellipsize = true
					}
					ui.label(ctx, opt.detail, detail_opts)
				}
				ui.end(ctx)
				if st.open && ui.signal(ctx, row_key).left_clicked {
					combo_freeze(st, query_str)
					combo_state_set_option(st, hit.index, opt.label)
					st.open = false
					ui.timer_stop(&st.debounce)
					info.changed = true
					ui.wake_next_frame(ctx)
				}
			} else {
				note_text := combo_note_text(opts, slot - int(hit_count), query_str, frame_al)
				ui.row(ctx, ui.Options{
					key = ui.key_from_i(key, "note", u64(slot)),
					width = ui.sizing_fixed(inner_w),
					height = ui.sizing_fixed(row_h),
					hit = .Ignore,
					pad = {sty.row_pad_x, 0, sty.row_pad_x, 0},
					cross = .Center,
					justify = .Start,
				})
				ui.label(ctx, note_text, ui.Options{
					font = sty.row_font,
					font_size = sty.row_size,
					text_color = sty.detail_text,
					wrap = .None,
					no_select = true,
					hit = .Ignore,
				})
				ui.end(ctx)
			}
			slot += 1
		}
		if last < total_rows {
			ui.box(ctx, ui.Options{
				width = ui.sizing_fixed(inner_w),
				height = ui.sizing_fixed(ui.Px(f32(total_rows - last) * f32(row_h))),
				hit = .Ignore,
			})
		}
		ui.end(ctx) // rows column

		ui.scrollbar_thumb(ctx, sopts, &st.scroll, true)
		ui.scroll_end(ctx, sopts, &st.scroll, panel)
		ui.end(ctx) // body
		ui.pop_alpha(ctx)
	}

	// remember this frame's text for next frame's typing edge
	combo_copy(&st.last_text, string(st.input.text[:]))

	info.open = st.open
	info.choice = combo_state_choice(st)
	info.focus_gained = res.focus_gained
	info.focus_lost = res.focus_lost
	return info
}

@(private = "file")
combo_active_query :: proc(st: ^Combo_State) -> string {
	if st.open {
		if st.typed { return string(st.input.text[:]) }
		return ""
	}
	return string(st.frozen[:])
}
