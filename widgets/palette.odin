package widgets

// The palette: a modal list of actions with a query over it, or a
// single-field text prompt. The app owns the
// open state and entries; the widget filters fuzzily, highlights the
// matched letters, moves the selection with the arrows, pins focus to
// its query field, swallows Tab while open, and answers once it has
// faded shut. A Text palette answers the typed text with Submitted.

import "core:slice"
import ui "chiib:ui"
import t "chiib:text"

PALETTE_OPEN_MS :: f32(1000.0 / 70.0)
PALETTE_HOVER_MS :: f32(1000.0 / 60.0)
PALETTE_EPS :: f32(0.005)
PALETTE_SQUISH :: f32(0.1)

// Palette_Entry is one action the palette can run.
Palette_Entry :: struct {
	title:      string,
	hint:       string, // right-aligned shortcut text rendered via kbd ("" = none)
	keywords:   string, // space-separated search synonyms ("font text size")
	category:   string, // optional subtle category tag ("Setting", "Context", "Nav")
	has_toggle: bool,
	on:         bool,   // toggle state shown as on/off when has_toggle
	rebindable: bool,   // allows inline shortcut add/change/clear via Rebind outcome
}

// Palette_Purpose_Kind selects choose-an-entry or take-the-text mode.
Palette_Purpose_Kind :: enum u8 { Choose, Text }

// Palette_Purpose is what an opened palette is for.
Palette_Purpose :: struct {
	kind:        Palette_Purpose_Kind,
	placeholder: string, // Text mode hint (Choose uses "Type a command…")
	action:      string, // Text mode row title naming what Enter does
}

// Palette_Outcome_Kind is this frame's answer.
// Rebind is emitted immediately without closing the palette.
Palette_Outcome_Kind :: enum u8 { Open, Chosen, Submitted, Dismissed, Rebind }

// Palette_Outcome is the palette's per-frame answer. `index` is valid for
// Chosen and Rebind; `text` is valid for Submitted; `chord`/`cleared` are
// valid for Rebind (`cleared == true` means the user removed the shortcut).
Palette_Outcome :: struct {
	kind:    Palette_Outcome_Kind,
	index:   i32,
	text:    string,
	chord:   ui.Chord_Spec,
	cleared: bool,
}

// Palette_State is the app-owned state of one open palette. Make a
// fresh one (zero value, or palette_state_text) when it opens; free its
// dynamic fields with palette_state_destroy.
Palette_State :: struct {
	query:           Text_Input_State,
	purpose:         Palette_Purpose,
	selected:        i32,
	top:             i32,
	last_query:      [dynamic]u8,
	taken_focus:     bool,
	invoker:         u64,
	select_on_focus: bool,
	has_closing:     bool,
	closing:         Palette_Outcome,
	closing_text:    [dynamic]u8, // trimmed submitted text (outlives the fade)
	rebinding:       bool,        // inline shortcut capture active
	rebind_index:    i32,         // entry index being rebound
}

// palette_state_text returns a state whose purpose is a text prompt.
palette_state_text :: proc(placeholder, action: string) -> Palette_State {
	return Palette_State{
		purpose = Palette_Purpose{kind = .Text, placeholder = placeholder, action = action},
	}
}

// palette_state_select_on_focus opens with the query text selected once
// the field takes the keyboard (a text palette's prefill).
palette_state_select_on_focus :: proc(st: ^Palette_State) {
	st.select_on_focus = true
}

// palette_state_destroy frees the state's owned dynamic fields.
palette_state_destroy :: proc(st: ^Palette_State) {
	delete(st.query.text)
	delete(st.last_query)
	delete(st.closing_text)
}

// palette_open_key is the anim-store key of the palette's open/fade t.
palette_open_key :: proc(key: u64) -> u64 {
	return ui.key_from(key, "open")
}

palette_query_key :: proc(key: u64) -> u64 {
	return ui.key_from(key, "query")
}

palette_hover_key :: proc(key: u64, entry: i32) -> u64 {
	return ui.key_from_i(key, "hover", u64(entry))
}

// Palette_Style is the palette's look. Lengths are physical Px (scaled
// by palette_style_themed(ctx, theme)); colors are packed sRGB8.
Palette_Style :: struct {
	input:           Text_Input_Style,
	field_font:      t.Font_Id,
	field_size:      ui.Px,
	field_h:         ui.Px,
	body_bg:         ui.Packed_Color,
	body_border:     ui.Packed_Color,
	body_border_w:   ui.Px,
	body_radius:     ui.Px,
	pad:             ui.Inset,
	gap:             ui.Px,
	row_text:        ui.Packed_Color,
	row_font:        t.Font_Id,
	row_size:        ui.Px,
	row_radius:      ui.Px,
	row_pad:         ui.Inset,
	row_gap:         ui.Px,
	hint_text:       ui.Packed_Color,
	match_text:      ui.Packed_Color,
	selected_fill:   ui.Packed_Color,
	hover_fill:      ui.Packed_Color,
	width:           ui.Px,
	max_rows:        i32,
	shadow:          ui.Packed_Color,
	shadow_blur:     ui.Px,
	shadow_dy:       ui.Px,
	backdrop_blur:   ui.Px,
	backdrop_noise:  f32,
	kbd:             Kbd_Style,
}

// palette_style_themed returns the look derived from theme, lengths
// scaled at the context's display scale.
palette_style_themed :: proc(ctx: ^ui.Context, theme: ^Theme) -> Palette_Style {
	c := theme.colors
	sh_col, sh_blur, sh_dy := popup_shadow(ctx, theme)
	body_bg, blur_px := overlay_surface_style(ctx, theme, c.surface_raised)
	return Palette_Style{
		input = text_input_style_themed(ctx, theme),
		field_font = theme.fonts.body,
		field_size = ui.dp(ctx, theme.text.field),
		field_h = ui.dp(ctx, 30),
		body_bg = body_bg,
		body_border = c.border_raised,
		body_border_w = ui.dp(ctx, theme.shapes.border_w),
		body_radius = ui.dp(ctx, theme.shapes.radius_m),
		pad = ui.dp_inset(ctx, theme.spacing.xs + 2, theme.spacing.xs + 2, theme.spacing.xs + 2, theme.spacing.xs + 2),
		gap = ui.dp(ctx, 4),
		row_text = c.on_surface,
		row_font = theme.fonts.body,
		row_size = ui.dp(ctx, theme.text.small),
		row_radius = ui.dp(ctx, theme.shapes.radius_s),
		row_pad = ui.dp_inset(ctx, theme.spacing.m + 2, 5, theme.spacing.m + 2, 5),
		row_gap = ui.dp(ctx, 12),
		hint_text = c.on_surface_dim,
		match_text = c.accent,
		selected_fill = with_alpha(c.accent, 41),
		hover_fill = with_alpha(c.accent, 23),
		width = ui.dp(ctx, 520),
		max_rows = 10,
		shadow = sh_col,
		shadow_blur = sh_blur,
		shadow_dy = sh_dy,
		backdrop_blur = blur_px,
		backdrop_noise = overlay_surface_noise(theme),
		kbd = kbd_style_themed(ctx, theme),
	}
}

// palette_style_default returns the active theme/scope look, lengths scaled
// at the context's display scale.
palette_style_default :: proc(ctx: ^ui.Context) -> Palette_Style {
	theme := current_theme_ptr(ctx)
	st := palette_style_themed(ctx, theme)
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
palette_blank :: proc(s: string) -> bool {
	for i in 0..<len(s) {
		if s[i] > ' ' { return false }
	}
	return true
}

@(private = "file")
Palette_Hit :: struct {
	index:     i32,
	score:     i32,
	spans_off: i32,
	spans_cnt: i32,
}

@(private = "file")
palette_set_query :: proc(st: ^Palette_State, s: string) {
	clear(&st.last_query)
	for i in 0..<len(s) { append(&st.last_query, s[i]) }
}

@(private = "file")
palette_begin_closing :: proc(ctx: ^ui.Context, st: ^Palette_State, out: Palette_Outcome) {
	if st.has_closing { return }
	st.closing = out
	st.has_closing = true
	ui.wake_next_frame(ctx)
}

@(private = "file")
palette_submit_text :: proc(ctx: ^ui.Context, st: ^Palette_State, query: string) {
	trimmed := ui.trim_space(query)
	if len(trimmed) == 0 { return }
	clear(&st.closing_text)
	for i in 0..<len(trimmed) { append(&st.closing_text, trimmed[i]) }
	palette_begin_closing(ctx, st, Palette_Outcome{kind = .Submitted, text = string(st.closing_text[:])})
}

@(private = "file")
Rebind_Event_Kind :: enum u8 { None, Cancel, Clear, Captured }

@(private = "file")
palette_capture_rebind :: proc(ctx: ^ui.Context) -> (kind: Rebind_Event_Kind, chord: ui.Chord_Spec) {
	if ui.inert_has(ctx, .Keyboard) { return .None, {} }
	for &ev in ctx.events {
		if ev.consumed { continue }
		if ev.kind == .Text {
			ev.consumed = true
			continue
		}
		if ev.kind != .Key { continue }
		ev.consumed = true
		ui.wake_next_frame(ctx)
		if ev.code == .Escape && ev.mods == 0 {
			return .Cancel, {}
		}
		if (ev.code == .Backspace || ev.code == .Delete) && ev.mods == 0 {
			return .Clear, {}
		}
		cand := ui.Chord_Spec{mods = ev.mods}
		if ev.code != .Unknown {
			cand.code = ev.code
		} else if ev.base != 0 {
			ch := ev.base
			if ch >= 'A' && ch <= 'Z' { ch = ch - 'A' + 'a' }
			cand.base = ch
		}
		if ui.chord_valid(cand) {
			return .Captured, cand
		}
	}
	return .None, {}
}

// palette declares the open palette inside a keyed host container and
// returns this frame's outcome. `key` names the palette body; `entries`
// are the app's actions in Choose mode (ignored in Text mode). Focus is
// pinned to the query field on open and restored to the invoker when
// the closing fade finishes. Schedules wake_next_frame when emitting a
// terminal outcome at k == 0.
palette :: proc(ctx: ^ui.Context, key: u64, entries: []Palette_Entry, style: Palette_Style = {}, st: ^Palette_State, loc := #caller_location) -> Palette_Outcome {
	assert(key != 0, "palette requires a key")
	assert(st != nil, "palette requires state")
	host := popup_host_key(ctx)
	sty := merge_style(style, palette_style_default(ctx))
	query_key := palette_query_key(key)

	target: f32 = st.has_closing ? 0 : 1
	k := ui.anim_from(ctx, palette_open_key(key), 0, target, PALETTE_OPEN_MS, PALETTE_EPS)
	if k != target { ui.wake_next_frame(ctx) }

	// focus on first open; a prefill is selected once the field has focus
	inert_kbd := ui.inert_has(ctx, .Keyboard)
	if !st.taken_focus && !st.has_closing && !inert_kbd {
		st.invoker = ui.focus_remember(ctx)
		st.taken_focus = true
		ui.set_focus(ctx, query_key)
		ui.wake_next_frame(ctx)
	}
	if !inert_kbd && ctx.focus_id_prev == query_key && st.select_on_focus {
		st.query.anchor = 0
		st.query.head = i32(len(st.query.text))
		st.select_on_focus = false
	}

	// inline rebind capture takes priority over Escape/navigation/text_input
	rebind_out := Palette_Outcome{kind = .Open}
	if st.rebinding {
		if st.has_closing || st.purpose.kind != .Choose || st.rebind_index < 0 || int(st.rebind_index) >= len(entries) || !entries[st.rebind_index].rebindable {
			st.rebinding = false
		} else {
			rk, rc := palette_capture_rebind(ctx)
			switch rk {
			case .None:
			case .Cancel:
				st.rebinding = false
			case .Clear:
				rebind_out = Palette_Outcome{kind = .Rebind, index = st.rebind_index, cleared = true}
				st.rebinding = false
			case .Captured:
				rebind_out = Palette_Outcome{kind = .Rebind, index = st.rebind_index, chord = rc}
				st.rebinding = false
			}
		}
	}

	// popup-tier keys taken before contents: Escape, Tab swallow
	if !st.has_closing && !st.rebinding {
		if ui.key_take(ctx, .Escape, 0, 0) {
			palette_begin_closing(ctx, st, Palette_Outcome{kind = .Dismissed})
		}
		_ = ui.key_take(ctx, .Tab, 0, 0)
		_ = ui.key_take(ctx, .Backtab, 0, 0)
	}

	// geometry: anchored top-center float, squish + fade
	ww, wh := ctx.avail.x, ctx.avail.y
	width := sty.width
	margin := ui.dp(ctx, 24)
	if width > ww - margin { width = ww - margin }
	min_w := ui.dp(ctx, 120)
	if width < min_w { width = min_w }
	dx := (ww - width) * 0.5
	dy := wh * 0.14
	if dx < 0 { dx = 0 }
	if dy < 0 { dy = 0 }

	blur_k := sty.backdrop_blur * ui.Px(k)
	ui.push_alpha(ctx, k)
	pal_node := ui.column(ctx, ui.Options{
		key = key,
		width = ui.sizing_fixed(width),
		height = ui.sizing_fit(),
		bg = overlay_blur_active(sty.body_bg, blur_k) ? 0 : sty.body_bg,
		border = sty.body_border,
		border_w = sty.body_border_w,
		radius = sty.body_radius,
		shadow = sty.shadow,
		shadow_blur = sty.shadow_blur,
		shadow_dy = sty.shadow_dy,
		layer = .Modal,
		clickable = true,
		squish = PALETTE_SQUISH * (1 - k),
		squish_at = .Center,
		float = ui.Float_Spec{
			anchor = host, viewport = host == 0, at = .TopLeft, dx = dx, dy = dy, keep_inside = true,
		},
		pad = sty.pad,
		gap = sty.gap,
		justify = .Start,
		sem = ui.Sem_Opts{
			role = .Dialog,
			label = st.purpose.kind == .Text ? st.purpose.action : "Commands",
			states = {.Modal},
		},
	})
	apply_overlay_backdrop(ctx, pal_node, sty.body_bg, blur_k, sty.backdrop_noise * k)
	ui.debug_name_static(ctx, "palette", pal_node, loc)

	// query input + filtering (zero steady-state heap alloc via frame arena)
	placeholder := "Type a command…"
	if st.purpose.kind == .Text { placeholder = st.purpose.placeholder }
	topts := Text_Input_Opts{no_esc_unfocus = true} // the palette owns Escape
	topts.placeholder = placeholder
	res := text_input(ctx, query_key, ui.Options{
		width = ui.sizing_fill(1),
		height = ui.sizing_fixed(sty.field_h),
		font = sty.field_font,
		font_size = sty.field_size,
	}, topts, &st.query, sty.input)

	query_str := string(st.query.text[:])
	if query_str != string(st.last_query[:]) {
		st.selected = 0
		st.top = 0
		palette_set_query(st, query_str)
	}

	frame_al := ui.frame_allocator(ctx)
	spans := make([dynamic]ui.Text_Span, 0, 8, frame_al)
	hits := make([dynamic]Palette_Hit, 0, len(entries) + 1, frame_al)
	if st.purpose.kind == .Text {
		append(&hits, Palette_Hit{index = 0})
	} else if palette_blank(query_str) {
		for i in 0..<len(entries) {
			append(&hits, Palette_Hit{index = i32(i)})
		}
	} else {
		for i in 0..<len(entries) {
			before := len(spans)
			m := fuzzy_match(query_str, entries[i].title, &spans, sty.match_text)
			if m.matched {
				append(&hits, Palette_Hit{
					index = i32(i), score = m.score,
					spans_off = i32(before), spans_cnt = i32(len(spans) - before),
				})
				continue
			}
			// Fall back to matching against `keywords` or `category` (slightly lower
			// rank than direct title matches so exact titles always float to the top).
			if len(entries[i].keywords) > 0 {
				km := fuzzy_match(query_str, entries[i].keywords, nil, sty.match_text)
				if km.matched {
					append(&hits, Palette_Hit{index = i32(i), score = km.score - 5})
					continue
				}
			}
			if len(entries[i].category) > 0 {
				cm := fuzzy_match(query_str, entries[i].category, nil, sty.match_text)
				if cm.matched {
					append(&hits, Palette_Hit{index = i32(i), score = cm.score - 8})
				}
			}
		}
		slice.sort_by(hits[:], proc(a, b: Palette_Hit) -> bool {
			if a.score != b.score { return a.score > b.score }
			return a.index < b.index
		})
	}

	count := i32(len(hits))
	rows_max := max(sty.max_rows, 1)

	// popup-tier navigation keys
	if !st.has_closing && !st.rebinding && count > 0 {
		for ui.key_take(ctx, .Down, 0, 0) {
			if st.selected < count - 1 { st.selected += 1 }
		}
		for ui.key_take(ctx, .Up, 0, 0) {
			if st.selected > 0 { st.selected -= 1 }
		}
		for ui.key_take(ctx, .Page_Down, 0, 0) {
			st.selected = min(st.selected + rows_max, count - 1)
		}
		for ui.key_take(ctx, .Page_Up, 0, 0) {
			st.selected = max(st.selected - rows_max, 0)
		}
	}
	if count == 0 {
		st.selected = 0
		st.top = 0
	} else {
		st.selected = clamp(st.selected, 0, count - 1)
		if st.selected < st.top { st.top = st.selected }
		if st.selected >= st.top + rows_max { st.top = st.selected + 1 - rows_max }
		max_top := max(count - rows_max, 0)
		st.top = clamp(st.top, 0, max_top)
	}

	// Alt+Enter starts inline shortcut rebind on a rebindable selected row.
	if !st.has_closing && !st.rebinding && st.purpose.kind == .Choose && count > 0 && st.selected >= 0 && int(st.selected) < len(hits) {
		orig := hits[st.selected].index
		if entries[orig].rebindable && ui.key_take_exact(ctx, .Enter, 0, ui.Mods_Alt) {
			st.rebinding = true
			st.rebind_index = orig
			ui.wake_next_frame(ctx)
		}
	}

	// Enter commit (input peeked it without consuming)
	if !st.has_closing && !st.rebinding {
		entered := ui.key_take(ctx, .Enter, 0, 0) || res.committed
		if entered {
			if st.purpose.kind == .Text {
				palette_submit_text(ctx, st, query_str)
			} else if count > 0 && st.selected >= 0 && int(st.selected) < len(hits) {
				orig := hits[st.selected].index
				palette_begin_closing(ctx, st, Palette_Outcome{kind = .Chosen, index = orig})
			}
		}
	}

	// rows: visible slice around st.top, matched letters lit
	if count == 0 {
		if st.purpose.kind == .Choose {
			ui.row(ctx, ui.Options{
				key = ui.key_from(key, "none"),
				width = ui.sizing_fill(1), height = ui.sizing_fit(),
				pad = sty.row_pad, hit = .Ignore,
			})
			ui.label(ctx, "No matches", ui.Options{
				font = sty.row_font, font_size = sty.row_size,
				text_color = sty.hint_text, wrap = .None, no_select = true, hit = .Ignore,
			})
			ui.end(ctx)
		}
	} else {
		row_end := min(st.top + rows_max, count)
		slot := st.top
		for slot < row_end {
			hit := hits[slot]
			entry: Palette_Entry
			if st.purpose.kind == .Text {
				entry = Palette_Entry{title = st.purpose.action, hint = "Enter"}
			} else {
				entry = entries[hit.index]
			}
			row_key := ui.key_from_i(key, "row", u64(hit.index))
			hovered_row := !st.has_closing && ui.hovered(ctx, row_key)
			want: f32 = hovered_row ? 1 : 0
			h := ui.anim_from(ctx, palette_hover_key(key, hit.index), 0, want, PALETTE_HOVER_MS, PALETTE_EPS)
			fill: ui.Packed_Color = 0
			if slot == st.selected {
				fill = sty.selected_fill
			} else if h > 0 {
				base_a := f32(u32(sty.hover_fill) >> 24)
				a := u8(base_a * h + 0.5)
				if a > 0 { fill = with_alpha(sty.hover_fill, a) }
			}
			ui.row(ctx, ui.Options{
				key = row_key,
				width = ui.sizing_fill(1), height = ui.sizing_fit(),
				bg = fill,
				radius = sty.row_radius,
				clickable = !st.has_closing,
				hit = st.has_closing ? .Ignore : .Auto,
				pad = sty.row_pad,
				gap = sty.row_gap,
				cross = .Center,
				justify = .Start,
				sem = ui.Sem_Opts{
					role = .List_Item,
					label = entry.title,
					states = slot == st.selected ? ui.Sem_State{.Selected} : ui.Sem_State{},
				},
			})
			lit: f32 = slot == st.selected ? 1 : h
			hint_color := blend_packed(sty.hint_text, sty.row_text, lit)
			title_spans: []ui.Text_Span
			if hit.spans_cnt > 0 {
				title_spans = spans[hit.spans_off : hit.spans_off + hit.spans_cnt]
			}
			if len(entry.category) > 0 {
				ui.label(ctx, entry.category, ui.Options{
					width = ui.sizing_fixed(ui.dp(ctx, 72)),
					font = sty.row_font,
					font_size = max(sty.row_size - ui.dp(ctx, 1.5), ui.dp(ctx, 10)),
					text_color = hint_color,
					wrap = .None,
					ellipsize = true,
					no_select = true,
					hit = .Ignore,
				})
			}
			ui.label(ctx, entry.title, ui.Options{
				width = ui.sizing_grow(1),
				font = sty.row_font,
				font_size = sty.row_size,
				text_color = sty.row_text,
				wrap = .None,
				no_select = true,
				hit = .Ignore,
				spans = title_spans,
			})
			if entry.has_toggle {
				ui.label(ctx, entry.on ? "on" : "off", ui.Options{
					font = sty.row_font,
					font_size = sty.row_size,
					text_color = entry.on ? sty.match_text : hint_color,
					wrap = .None,
					no_select = true,
					hit = .Ignore,
				})
			}
			kbd_sty := sty.kbd
			if kbd_sty == {} { kbd_sty = kbd_style_default(ctx) }
			kbd_sty.text = hint_color

			is_rebinding_row := st.rebinding && st.purpose.kind == .Choose && st.rebind_index == hit.index
			rebind_key := ui.key_from_i(key, "rebind", u64(hit.index))
			clear_key := ui.key_from_i(key, "rebind_clear", u64(hit.index))
			if is_rebinding_row {
				cap_sty := kbd_sty
				cap_sty.border = sty.match_text
				cap_sty.text = sty.match_text
				kbd(ctx, "Press keys…", cap_sty)
				ui.row(ctx, ui.Options{
					key = clear_key,
					width = ui.sizing_fit(),
					height = ui.sizing_fit(),
					bg = kbd_sty.bg,
					border = kbd_sty.border,
					border_w = kbd_sty.border_w,
					radius = kbd_sty.radius,
					pad = kbd_sty.pad,
					cross = .Center,
					clickable = true,
					hit = .Stop,
					sem = ui.Sem_Opts{role = .Button, label = "Clear shortcut"},
				})
				ui.label(ctx, "×", ui.Options{
					font = kbd_sty.font,
					font_size = kbd_sty.font_size,
					text_color = sty.hint_text,
					wrap = .None,
					no_select = true,
					hit = .Ignore,
				})
				ui.end(ctx)
				if ui.hovered(ctx, clear_key) { ui.cursor_request(ctx, .Hand) }
				if ui.signal(ctx, clear_key).left_clicked {
					rebind_out = Palette_Outcome{kind = .Rebind, index = hit.index, cleared = true}
					st.rebinding = false
				}
			} else if len(entry.hint) > 0 {
				if entry.rebindable && st.purpose.kind == .Choose && !st.has_closing {
					ui.row(ctx, ui.Options{
						key = rebind_key,
						width = ui.sizing_fit(),
						height = ui.sizing_fit(),
						cross = .Center,
						clickable = true,
						hit = .Stop,
						sem = ui.Sem_Opts{role = .Button, label = "Edit shortcut"},
					})
					kbd(ctx, entry.hint, kbd_sty)
					ui.end(ctx)
					if ui.hovered(ctx, rebind_key) { ui.cursor_request(ctx, .Hand) }
					if ui.signal(ctx, rebind_key).left_clicked {
						st.rebinding = true
						st.rebind_index = hit.index
						ui.wake_next_frame(ctx)
					}
				} else {
					kbd(ctx, entry.hint, kbd_sty)
				}
			} else if entry.rebindable && st.purpose.kind == .Choose && !st.has_closing && (slot == st.selected || hovered_row) {
				ui.row(ctx, ui.Options{
					key = rebind_key,
					width = ui.sizing_fit(),
					height = ui.sizing_fit(),
					cross = .Center,
					clickable = true,
					hit = .Stop,
					sem = ui.Sem_Opts{role = .Button, label = "Add shortcut"},
				})
				kbd(ctx, "+", kbd_sty)
				ui.end(ctx)
				if ui.hovered(ctx, rebind_key) { ui.cursor_request(ctx, .Hand) }
				if ui.signal(ctx, rebind_key).left_clicked {
					st.rebinding = true
					st.rebind_index = hit.index
					ui.wake_next_frame(ctx)
				}
			}
			ui.end(ctx)
			if !st.has_closing && !st.rebinding && ui.signal(ctx, row_key).left_clicked {
				if st.purpose.kind == .Text {
					palette_submit_text(ctx, st, query_str)
				} else {
					palette_begin_closing(ctx, st, Palette_Outcome{kind = .Chosen, index = hit.index})
				}
			}
			slot += 1
		}
	}

	ui.end(ctx) // body
	ui.pop_alpha(ctx)

	if st.has_closing {
		if k == 0 {
			out := st.closing
			ui.focus_restore_subtree(ctx, key, st.invoker)
			st.has_closing = false
			st.taken_focus = false
			st.rebinding = false
			ui.wake_next_frame(ctx)
			return out
		}
		return Palette_Outcome{kind = .Open}
	}
	if rebind_out.kind == .Rebind {
		return rebind_out
	}
	// Only dismiss on focus loss when focus moved to another widget outside the
	// palette — never when cleared to 0 by mouse-down on a non-focusable row
	// inside the palette (which happens before left_clicked fires on mouse-up).
	// Clicks outside the palette are already handled by press_outside.
	focus_moved_away := !inert_kbd && st.taken_focus && res.focus_lost && ctx.focus_id != 0 && ctx.focus_id != query_key
	if ui.press_outside(ctx, key) || focus_moved_away {
		palette_begin_closing(ctx, st, Palette_Outcome{kind = .Dismissed})
	} else if !inert_kbd && st.taken_focus && !st.has_closing && ctx.focus_id == 0 {
		ui.set_focus(ctx, query_key)
	}
	return Palette_Outcome{kind = .Open}
}
