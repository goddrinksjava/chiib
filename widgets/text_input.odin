package widgets

// Single-line text field.
//
// State is app-owned (&Text_Input_State): text bytes + selection
// anchor/head (byte offsets; anchor==head = caret, head is the caret
// end). Edges reported per frame: changed (text mutated), committed
// (Enter while focused — Enter itself is NOT consumed; the wrapper
// receives it via ui.key_press after text_input returns), and
// focus_lost (exactly once via was_focused diff).
//
// Passthrough: Tab never consumed (framework
// navigation consumed it at begin_frame); Enter reported, not
// consumed; Escape consumed ONLY by esc_unfocus (default true —
// unfocuses; the focused-tier rule prevents double-Escape with
// popups that own focus); Left/Right/Home/End consumed for caret;
// Up/Down left for the wrapper/framework.
//
// Editing events are processed in single-pass arrival order, with
// grapheme-cluster stepping and word-boundary Ctrl+Backspace/Delete.
// Clipboard: process-local store in ui.Context (ui.clipboard_set/get);
// paste requests the shell's lazy read (clipboard_paste_req) and the
// bytes land next frame as a Text event. IME uses the tiered claim
// (press seq > restore) resolved at end_frame; the caret rect is
// buffered during build and committed after ownership settles.

import "core:unicode"
import uutf8 "core:unicode/utf8"
import t "chiib:text"
import ui "chiib:ui"

Text_Input_State :: struct {
	text:         [dynamic]u8, // app-owned bytes (UTF-8)
	anchor:       i32, // selection anchor byte offset
	head:         i32, // caret byte offset (selection head)
	scroll_x:     ui.Px, // horizontal scroll (physical px)
	was_focused:  bool,
	last_caret_x: ui.Px, // caret x within field (last declaration, for IME)
	changed:      bool, // edge: text mutated this frame
	committed:    bool, // edge: Enter pressed while focused
	focus_lost:   bool, // edge: focus left this frame
}

// text_input_state_destroy frees the state's backing UTF-8 buffer.
text_input_state_destroy :: proc(st: ^Text_Input_State) {
	if st == nil { return }
	delete(st.text)
	st^ = {}
}

// Text_Input_Slot_Proc declares an optional leading or trailing element
// inside a text_input's single bordered container (e.g. search icon,
// clear button, unit suffix).
Text_Input_Slot_Proc :: #type proc(ctx: ^ui.Context, user: rawptr)

// Text_Filter_Proc intercepts a proposed text edit before it commits.
// `old_text` is the UTF-8 text before the edit; `proposed` holds the candidate
// bytes and may be mutated in place (e.g. uppercasing or stripping invalid
// bytes). Return true to accept `proposed`, or false to reject the edit and
// restore `old_text` along with the previous caret/selection.
Text_Filter_Proc :: #type proc(old_text: string, proposed: ^[dynamic]u8, user: rawptr) -> bool

// Text_Input_Opts is the field's behavior (style is Text_Input_Style).
// Zero value is ready to use: Escape unfocuses by default (set no_esc_unfocus
// to keep focus on Escape when an enclosing popup owns Escape).
Text_Input_Opts :: struct {
	no_esc_unfocus: bool, // false (default) = Escape unfocuses; true = Escape left untouched
	password:       bool, // mask glyphs as bullets (text never leaves state)
	placeholder:    string,
	max_len:        int, // byte ceiling; <= 0 = unbounded
	on_filter:      Text_Filter_Proc,
	filter_user:    rawptr,
	leading:        Text_Input_Slot_Proc,
	leading_user:   rawptr,
	trailing:       Text_Input_Slot_Proc,
	trailing_user:  rawptr,
	slot_gap:       ui.Px, // gap between slots and text area (0 = default 6 dp)
}

// text_filter_digits accepts only ASCII digits `'0'..'9'`.
text_filter_digits :: proc(_: string, proposed: ^[dynamic]u8, _: rawptr) -> bool {
	for b in proposed {
		if b < '0' || b > '9' { return false }
	}
	return true
}

// text_filter_int accepts an optional leading `'-'` followed by ASCII digits.
text_filter_int :: proc(_: string, proposed: ^[dynamic]u8, _: rawptr) -> bool {
	for b, i in proposed {
		if i == 0 && b == '-' { continue }
		if b < '0' || b > '9' { return false }
	}
	return true
}

// text_filter_decimal accepts an optional leading `'-'`, ASCII digits, at most
// one `'.'`, and at most `max_decimals` fractional digits when `user` points
// to an `^int` (nil = unlimited fractional digits).
text_filter_decimal :: proc(_: string, proposed: ^[dynamic]u8, user: rawptr) -> bool {
	max_dec := -1
	if user != nil { max_dec = (cast(^int)user)^ }
	dot_seen := false
	dec_cnt := 0
	for b, i in proposed {
		if i == 0 && b == '-' { continue }
		if b == '.' {
			if dot_seen || max_dec == 0 { return false }
			dot_seen = true
			continue
		}
		if b < '0' || b > '9' { return false }
		if dot_seen {
			dec_cnt += 1
			if max_dec >= 0 && dec_cnt > max_dec { return false }
		}
	}
	return true
}

// text_filter_uppercase converts ASCII lowercase letters in `proposed` to
// uppercase in place and always accepts.
text_filter_uppercase :: proc(_: string, proposed: ^[dynamic]u8, _: rawptr) -> bool {
	for &b in proposed {
		if b >= 'a' && b <= 'z' { b -= 32 }
	}
	return true
}

// Text_Input_Style is the field's look. Lengths are physical px; zero colors
// inherit from scopes/theme; clip_inset nil inherits the configured inset.
Text_Input_Style :: struct {
	bg:              ui.Packed_Color,
	font:            t.Font_Id,
	font_size:       ui.Px,
	text_color:      ui.Packed_Color,
	placeholder_color: ui.Packed_Color,
	sel_color:       ui.Packed_Color,
	sel_text_color:  ui.Packed_Color,
	border:          ui.Packed_Color,
	border_hover:    ui.Packed_Color,
	focus_border:    ui.Packed_Color,
	border_w:        ui.Px,
	radius:          ui.Px,
	caret_color:     ui.Packed_Color,
	mask_glyph:      rune,
	clip_inset:      Maybe(ui.Px),
	no_border:       bool, // suppress border even when theme provides one
}

// TEXT_INPUT_DEFAULT_MASK is the default password mask glyph (U+2022).
TEXT_INPUT_DEFAULT_MASK :: '•'

// text_input_default returns default behavior opts (identical to zero-value
// Text_Input_Opts{}).
text_input_default :: proc() -> Text_Input_Opts {
	return {}
}

// text_input_style_themed returns the explicit theme-derived field look
// (lengths scaled for ctx).
text_input_style_themed :: proc(ctx: ^ui.Context, theme: ^Theme) -> Text_Input_Style {
	return Text_Input_Style{
		bg = theme.colors.field,
		font = theme.fonts.body,
		font_size = ui.dp(ctx, theme.text.field),
		text_color = theme.colors.on_surface,
		placeholder_color = theme.colors.on_surface_faint,
		sel_color = theme.colors.selection,
		sel_text_color = theme.colors.on_selection,
		border = theme.colors.border,
		border_hover = theme.colors.border_hover,
		focus_border = theme.colors.accent,
		border_w = ui.dp(ctx, theme.shapes.border_w),
		radius = ui.dp(ctx, theme.shapes.radius_m),
		caret_color = theme.colors.accent,
		mask_glyph = TEXT_INPUT_DEFAULT_MASK,
		clip_inset = ui.dp(ctx, theme.shapes.input_clip_inset),
	}
}

// text_input_style_default resolves the field look from generic property
// scopes, the active theme scope, or theme_dark().
text_input_style_default :: proc(ctx: ^ui.Context) -> Text_Input_Style {
	theme := current_theme_ptr(ctx)
	st := text_input_style_themed(ctx, theme)
	st.font = resolve_text_font(ctx, 0, theme)
	st.font_size = resolve_font_size(ctx, 0, theme, ui.dp(ctx, theme.text.field))
	if v, ok := style_scope_text_color(ctx); ok { st.text_color = v }
	if v, ok := style_scope_selection_color(ctx); ok { st.sel_color = v }
	if v, ok := style_scope_selection_text_color(ctx); ok { st.sel_text_color = v }
	apply_scope_overrides(ctx, bg = &st.bg, border = &st.border, border_w = &st.border_w, radius = &st.radius)
	if v, ok := style_scope_caret_color(ctx); ok { st.caret_color = v }
	return st
}

@(private = "file")
resolve_text_input_style :: proc(ctx: ^ui.Context, style: Text_Input_Style) -> Text_Input_Style {
	res := text_input_style_default(ctx)
	if style.bg != 0 { res.bg = style.bg }
	if style.font != t.FONT_NONE { res.font = style.font }
	if style.font_size != 0 { res.font_size = style.font_size }
	if style.text_color != 0 { res.text_color = style.text_color }
	if style.placeholder_color != 0 { res.placeholder_color = style.placeholder_color }
	if style.sel_color != 0 { res.sel_color = style.sel_color }
	if style.sel_text_color != 0 { res.sel_text_color = style.sel_text_color }
	if style.border != 0 { res.border = style.border }
	if style.border_hover != 0 { res.border_hover = style.border_hover }
	if style.focus_border != 0 { res.focus_border = style.focus_border }
	if style.border_w != 0 { res.border_w = style.border_w }
	if style.radius != 0 { res.radius = style.radius }
	if style.caret_color != 0 { res.caret_color = style.caret_color }
	if style.mask_glyph != 0 { res.mask_glyph = style.mask_glyph }
	if v, ok := style.clip_inset.?; ok { res.clip_inset = v }
	if style.no_border {
		res.no_border = true
		res.border = 0
		res.border_hover = 0
		res.focus_border = 0
		res.border_w = 0
	}
	return res
}

Text_Input_Result :: struct {
	changed:      bool,
	committed:    bool,
	focus_lost:   bool,
	focus_gained: bool,
}

@(private = "file")
TEXT_INPUT_LABEL_TAG :: u64(0x71E4701)
@(private = "file")
TEXT_INPUT_PREFIX_TAG :: u64(0x71E4702)
@(private = "file")
TEXT_INPUT_SUFFIX_TAG :: u64(0x71E4703)

sel_range :: proc(st: ^Text_Input_State) -> (i32, i32) {
	if st.anchor <= st.head { return st.anchor, st.head }
	return st.head, st.anchor
}

// normalize clamps anchor/head into the text on UTF-8 rune boundaries.
normalize :: proc(st: ^Text_Input_State) {
	snap :: proc(text: []u8, p: i32) -> i32 {
		q := clamp(p, 0, i32(len(text)))
		for q > 0 && q < i32(len(text)) && (text[q] & 0xC0) == 0x80 { q -= 1 }
		return q
	}
	st.anchor = snap(st.text[:], st.anchor)
	st.head = snap(st.text[:], st.head)
}

// text_input declares the field and applies this frame's edits.
text_input :: proc(ctx: ^ui.Context, key: u64, o: ui.Options, topts: Text_Input_Opts, st: ^Text_Input_State, style: Text_Input_Style = {}, loc := #caller_location) -> Text_Input_Result {
	assert(key != 0, "text_input requires a key (focus identity)")
	assert(st != nil, "text_input requires state")
	sty := resolve_text_input_style(ctx, style)
	normalize(st)
	st.changed = false
	st.committed = false

	oo := o
	oo.key = key
	oo.clickable = true
	oo.focusable = true
	oo.clip = .Local
	clip_inset := ui.dp(ctx, 10)
	if v, has_v := sty.clip_inset.?; has_v { clip_inset = v }
	if clip_inset < 0 { clip_inset = 0 }
	oo.pad.l += clip_inset
	oo.pad.r += clip_inset
	font_override := oo.font != t.FONT_NONE ? oo.font : sty.font
	oo.font = ui.resolve_ambient_font(ctx, font_override)
	if oo.font_size == 0 { oo.font_size = sty.font_size }
	if oo.bg == 0 { oo.bg = sty.bg }
	if oo.radius == 0 && sty.radius != 0 { oo.radius = sty.radius }
	if oo.sem.role == .None { oo.sem.role = .Text_Input }
	if oo.sem.label == "" { oo.sem.label = topts.placeholder }
	if oo.sem.description == "" { oo.sem.description = topts.placeholder }
	if oo.sem.value == "" && !topts.password { oo.sem.value = string(st.text[:]) }
	inert_ptr := ui.inert_has(ctx, .Pointer)
	inert_kbd := ui.inert_has(ctx, .Keyboard)
	has_focus := ctx.focus_id_prev == key
	focused := has_focus && !inert_kbd
	hovering := ui.hovered(ctx, key)
	has_slots := topts.leading != nil || topts.trailing != nil
	text_area_key := ui.key_from(key, "text_area")
	base_border_w := oo.border_w
	if base_border_w == 0 { base_border_w = sty.border_w }
	if !sty.no_border {
		if focused && sty.focus_border != 0 {
			oo.border = sty.focus_border
			oo.border_w = max(base_border_w, ui.dp(ctx, 1.5))
		} else if !focused && hovering && sty.border_hover != 0 {
			oo.border = sty.border_hover
			oo.border_w = max(base_border_w, ui.dp(ctx, 1))
		} else if sty.border != 0 {
			oo.border = sty.border
			oo.border_w = max(base_border_w, ui.dp(ctx, 1))
		}
	}
	field: i32
	if has_slots {
		oo.cross = .Center
		oo.gap = topts.slot_gap > 0 ? topts.slot_gap : ui.dp(ctx, 6)
		field = ui.row(ctx, oo)
		ui.cur_tree(ctx).nodes[field].flags |= 1 << u32(ui.Node_Flag.Text_Holder)
		ui.debug_name_static(ctx, "text_input", field, loc)
		if topts.leading != nil {
			topts.leading(ctx, topts.leading_user)
		}
		ui.absolute(ctx, ui.Options{
			key = text_area_key,
			width = ui.sizing_fill(1), height = ui.sizing_fill(1),
			clip = .Local, hit = .Ignore,
		})
	} else {
		field = ui.absolute(ctx, oo)
		ui.cur_tree(ctx).nodes[field].flags |= 1 << u32(ui.Node_Flag.Text_Holder)
		ui.debug_name_static(ctx, "text_input", field, loc)
		// The text clip window: a plain-rect clipped child inset by clip_inset
		// from the field's content ui.box (the added padding above is its origin).
		ui.absolute(ctx, ui.Options{
			width = ui.sizing_fill(), height = ui.sizing_fill(),
			clip = .Local, hit = .Ignore,
		})
	}

	// --- occupant geometry (prev frame rect drives placement) ---
	inner_w, inner_h: ui.Px = 0, 0
	if has_slots {
		if tr, ok := ui.last_rect(ctx, text_area_key); ok {
			inner_w = tr.w
			inner_h = tr.h
		} else if r, ok := ui.last_rect(ctx, key); ok {
			inner_w = max(r.w - oo.pad.l - oo.pad.r, 0)
			inner_h = max(r.h - oo.pad.t - oo.pad.b, 0)
		}
	} else {
		if r, ok := ui.last_rect(ctx, key); ok {
			inner_w = r.w
			inner_h = r.h
		}
		if inner_w <= 0 && oo.width.kind == .Fixed { inner_w = oo.width.value }
		if inner_h <= 0 && oo.height.kind == .Fixed { inner_h = oo.height.value }
		inner_w -= oo.pad.l + oo.pad.r
		inner_h -= oo.pad.t + oo.pad.b
	}
	if inner_w < 0 { inner_w = 0 }
	if inner_h < 0 { inner_h = 0 }

	text_col := sty.text_color
	if text_col == 0 { text_col = ui.pack_srgb8(230, 230, 235, 255) }
	sel_col := sty.sel_color
	if sel_col == 0 { sel_col = ui.pack_srgb8(60, 100, 200, 160) }
	caret_col := sty.caret_color
	if caret_col == 0 { caret_col = text_col }
	mask_glyph := sty.mask_glyph
	if mask_glyph == 0 { mask_glyph = TEXT_INPUT_DEFAULT_MASK }
	_, mask_len_int := uutf8.encode_rune(mask_glyph)
	mask_len := i32(mask_len_int)
	line_h := field_text_h(ctx, oo)
	line_y: ui.Px = 0
	if inner_h > line_h { line_y = (inner_h - line_h) * 0.5 }
	masked_text := ""
	if topts.password { masked_text = password_mask(ctx, st, mask_glyph) }

	preedit_txt: string
	preedit_begin, preedit_end: i32
	preedit_active := false
	if focused && ui.ime_owned_by(ctx, key) {
		if ptxt, pb, pe, pok := ui.ime_preedit(ctx); pok {
			preedit_txt = ptxt
			preedit_begin = pb
			preedit_end = pe
			preedit_active = true
		}
	}

	// --- click/drag placement (focus changes take effect next frame) ---
	sig := ui.signal(ctx, key)
	left_press := !inert_ptr && ctx.press_this_frame && ctx.claimant_key == key && ctx.claimant_button == .Left
	left_drag := !inert_ptr && sig.dragging && ctx.claimant_button == .Left
	middle_press := !inert_ptr && ctx.press_this_frame && ctx.claimant_key == key && ctx.claimant_button == .Middle
	if left_press || left_drag || middle_press {
		if !left_press && !middle_press { ui.drag_consume(ctx, key) }
		if left_press || middle_press {
			ui.set_focus(ctx, key)
			ui.ime_claim_press(ctx, key, ctx.claimant_seq)
		}
		ui.caret_blink_restart(ctx)
		if !preedit_active {
			ref_x: ui.Px = 0
			have_ref := false
			if has_slots {
				if tr, ok := ui.last_rect(ctx, text_area_key); ok {
					ref_x = tr.x
					have_ref = true
				}
			}
			if !have_ref {
				if r, ok := ui.last_rect(ctx, key); ok {
					ref_x = r.x + oo.pad.l
					have_ref = true
				}
			}
			if have_ref {
				x_surface := (left_press || middle_press) ? sig.press_pos.x : ctx.mouse.x
				lx := f32(x_surface - ref_x) + f32(st.scroll_x)
				pos := byte_at_x(ctx, st, oo, topts, masked_text, lx, mask_len)
				if left_press {
					if ctx.press_count_this >= 3 {
						st.anchor = 0
						st.head = i32(len(st.text))
					} else if ctx.press_count_this == 2 {
						lo, hi := word_range_str(string(st.text[:]), int(pos))
						st.anchor = i32(lo)
						st.head = i32(hi)
					} else if (ctx.press_mods & ui.Mods_Shift) != 0 {
						st.head = pos
					} else {
						st.anchor = pos
						st.head = pos
					}
				} else if middle_press {
					st.anchor = pos
					st.head = pos
				} else if left_drag {
					st.head = pos
				}
			}
			if middle_press {
				if txt, ok := ui.primary_get(ctx); ok && len(txt) > 0 {
					insert_text(st, txt, topts.max_len)
					ctx.primary_paste_req = false
				} else {
					ctx.primary_paste_req = true
				}
				if st.changed { ui.caret_blink_restart(ctx) }
			}
		}
	}
	if ui.press_outside(ctx, key) { ui.clear_focus_if(ctx, key) }
	st.focus_lost = !inert_kbd && st.was_focused && !has_focus
	focus_gained := !inert_kbd && has_focus && !st.was_focused
	if focused {
		if focus_gained { ui.caret_blink_restart(ctx) }
		prev_head := st.head
		prev_anchor := st.anchor
		old_snap: []u8
		if topts.on_filter != nil && len(st.text) > 0 {
			old_snap = make([]u8, len(st.text), context.temp_allocator)
			copy(old_snap, st.text[:])
		}
		process_text_edits(ctx, key, st, topts)
		if topts.on_filter != nil && st.changed {
			old_str := string(old_snap)
			if !topts.on_filter(old_str, &st.text, topts.filter_user) {
				clear(&st.text)
				append(&st.text, ..old_snap)
				st.head = prev_head
				st.anchor = prev_anchor
				st.changed = false
			} else {
				n := i32(len(st.text))
				st.head = clamp(st.head, 0, n)
				st.anchor = clamp(st.anchor, 0, n)
				st.changed = string(st.text[:]) != old_str
			}
		}
		if st.changed || st.head != prev_head || st.anchor != prev_anchor {
			ui.caret_blink_restart(ctx)
		}
		if ctx.ime_unfocus_frame != ctx.build_index {
			ui.ime_claim(ctx, key)
		}
	}
	if preedit_active && (ctx.ime_unfocus_frame == ctx.build_index || !ui.ime_owned_by(ctx, key)) {
		preedit_active = false
		preedit_txt = ""
	}
	if hovering {
		ui.cursor_request(ctx, .Text)
	}

	// --- display pieces, widths and follow-scroll ---
	showing_placeholder := len(st.text) == 0 && topts.placeholder != "" && !preedit_active
	display_base := string(st.text[:])
	if showing_placeholder {
		display_base = topts.placeholder
	} else if topts.password {
		display_base = masked_text
	}
	label_col := text_col
	if showing_placeholder {
		if sty.placeholder_color != 0 { label_col = sty.placeholder_color } else { label_col = text_col }
	}
	shape_oo := oo
	if topts.password && !showing_placeholder {
		// Mask glyphs are shaped and rasterized unhinted: one display glyph
		// per rune must keep its own advances rather than grid-fit to 1 px.
		shape_oo.hinting = .Off
	}
	caret_disp := topts.password ? mask_byte_of(st, st.head, mask_len) : st.head
	if showing_placeholder { caret_disp = 0 }
	caret_disp = clamp(caret_disp, 0, i32(len(display_base)))

	prefix_w, preedit_w, suffix_w, content_w, caret_px: f32
	base_run: t.Shaped_Run
	base_has_run := false
	pre_run: t.Shaped_Run
	pre_has_run := false
	if preedit_active {
		cut := clamp(int(caret_disp), 0, len(display_base))
		prefix_w = measure_prefix(ctx, shape_oo, display_base[:cut])
		pre_run, pre_has_run = shape_display(ctx, oo, preedit_txt)
		preedit_w = pre_has_run ? pre_run.width : measure_prefix(ctx, oo, preedit_txt)
		suffix_w = measure_prefix(ctx, shape_oo, display_base[cut:])
		content_w = prefix_w + preedit_w + suffix_w
		caret_px = prefix_w + preedit_w
	} else {
		base_run, base_has_run = shape_display(ctx, shape_oo, display_base)
		content_w = disp_full_width(ctx, shape_oo, display_base, base_run, base_has_run)
		caret_px = disp_prefix_width(ctx, shape_oo, display_base, base_run, base_has_run, caret_disp)
	}

	if inner_w > 0 {
		scale := ctx.scale
		caret_w: f32 = 1.0
		margin := (4.0 + caret_w) * scale
		old_scroll := f32(st.scroll_x)
		hi := max(caret_px, 0)
		lo := max(caret_px - (f32(inner_w) - margin), 0)
		if lo > hi { lo = hi }
		follow := old_scroll
		if follow < lo { follow = lo }
		if follow > hi { follow = hi }
		cap := max(content_w - f32(inner_w), 0)
		if follow > cap { follow = cap }
		if abs_f32(follow - old_scroll) > 0.01 {
			moved_right := follow > old_scroll
			follow = snap_follow_boundary(ctx, shape_oo, display_base, base_run, base_has_run, follow, f32(inner_w), moved_right)
			if follow < lo { follow = lo }
			if follow > hi { follow = hi }
			if follow > cap { follow = cap }
		}
		st.scroll_x = ui.Px(follow)
	}

	// --- selection underlay, text parts, caret ---
	s0, s1 := sel_range(st)
	has_sel := focused && s0 < s1
	d0, d1: i32
	if has_sel {
		d0 = topts.password ? mask_byte_of(st, s0, mask_len) : s0
		d1 = topts.password ? mask_byte_of(st, s1, mask_len) : s1
		x0 := disp_x_at(ctx, shape_oo, display_base, base_run, base_has_run, preedit_active, caret_disp, prefix_w, preedit_w, d0)
		x1 := disp_x_at(ctx, shape_oo, display_base, base_run, base_has_run, preedit_active, caret_disp, prefix_w, preedit_w, d1)
		if x1 > x0 {
			ui.box(ctx, ui.Options{
				width = ui.sizing_fixed(ui.Px(x1 - x0)), height = ui.sizing_fixed(line_h),
				bg = sel_col, hit = .Ignore,
				fixed_pos = {ui.Px(x0) - st.scroll_x, line_y},
			})
		}
	}
	sel_tint := has_sel && sty.sel_text_color != 0
	if preedit_active {
		cut := clamp(int(caret_disp), 0, len(display_base))
		// composition underline: 1 px dashes across the preedit skipping
		// the reported target clause [begin..end], which draws 2 px solid
		underline_y := line_y + line_h - 1
		clause_h := max(ui.dp(ctx, 2), ui.Px(2))
		clause_y := line_y + line_h - clause_h
		cx0, cx1: f32
		has_clause := false
		if preedit_begin >= 0 && preedit_end >= 0 && preedit_end > preedit_begin {
			b0 := clamp(preedit_begin, 0, i32(len(preedit_txt)))
			b1 := clamp(preedit_end, 0, i32(len(preedit_txt)))
			if b1 > b0 {
				cx0 = disp_prefix_width(ctx, oo, preedit_txt, pre_run, pre_has_run, b0)
				cx1 = disp_prefix_width(ctx, oo, preedit_txt, pre_run, pre_has_run, b1)
				has_clause = cx1 > cx0
			}
		}
		dash := max(ui.dp(ctx, 3), ui.Px(2))
		gap := max(ui.dp(ctx, 2), ui.Px(1))
		x := f32(0)
		for x < preedit_w {
			seg_end := min(x + f32(dash), preedit_w)
			// draw the dash clipped to the region outside the target clause
			if has_clause {
				if x < cx0 {
					end := min(seg_end, cx0)
					if end > x {
						ui.box(ctx, ui.Options{
							width = ui.sizing_fixed(ui.Px(end - x)), height = ui.sizing_fixed(1),
							bg = text_col, hit = .Ignore,
							fixed_pos = {ui.Px(prefix_w - f32(st.scroll_x) + x), underline_y},
						})
					}
				}
				if seg_end > cx1 {
					start := max(x, cx1)
					if seg_end > start {
						ui.box(ctx, ui.Options{
							width = ui.sizing_fixed(ui.Px(seg_end - start)), height = ui.sizing_fixed(1),
							bg = text_col, hit = .Ignore,
							fixed_pos = {ui.Px(prefix_w - f32(st.scroll_x) + start), underline_y},
						})
					}
				}
			} else {
				ui.box(ctx, ui.Options{
					width = ui.sizing_fixed(ui.Px(seg_end - x)), height = ui.sizing_fixed(1),
					bg = text_col, hit = .Ignore,
					fixed_pos = {ui.Px(prefix_w - f32(st.scroll_x) + x), underline_y},
				})
			}
			x += f32(dash) + f32(gap)
		}
		if has_clause {
			ui.box(ctx, ui.Options{
				width = ui.sizing_fixed(ui.Px(cx1 - cx0)), height = ui.sizing_fixed(clause_h),
				bg = text_col, hit = .Ignore,
				fixed_pos = {ui.Px(prefix_w - f32(st.scroll_x) + cx0), clause_y},
			})
		}
		lo_opts := ui.Options{
			width = ui.sizing_fit(), height = ui.sizing_fit(),
			font = oo.font, font_size = oo.font_size, text_color = text_col,
			wrap = .None,
			hinting = shape_oo.hinting,
			no_select = true,
			hit = .Ignore,
			sel_text_color = sty.sel_text_color,
		}
		if cut > 0 {
			po := lo_opts
			po.fixed_pos = {-st.scroll_x, line_y}
			if sel_tint {
				po.key = ui.key_of(key, TEXT_INPUT_PREFIX_TAG)
				ui.label(ctx, display_base[:cut], po)
				lo := clamp(d0, 0, i32(cut))
				hi := clamp(d1, 0, i32(cut))
				if hi > lo { ui.text_set_selection(ctx, po.key, lo, hi) }
			} else {
				ui.label(ctx, display_base[:cut], po)
			}
		}
		po := lo_opts
		po.fixed_pos = {ui.Px(prefix_w) - st.scroll_x, line_y}
		po.hinting = oo.hinting
		ui.label(ctx, preedit_txt, po)
		if cut < len(display_base) {
			po = lo_opts
			po.fixed_pos = {ui.Px(prefix_w + preedit_w) - st.scroll_x, line_y}
			if sel_tint {
				po.key = ui.key_of(key, TEXT_INPUT_SUFFIX_TAG)
				ui.label(ctx, display_base[cut:], po)
				lo := clamp(d0, i32(cut), i32(len(display_base))) - i32(cut)
				hi := clamp(d1, i32(cut), i32(len(display_base))) - i32(cut)
				if hi > lo { ui.text_set_selection(ctx, po.key, lo, hi) }
			} else {
				ui.label(ctx, display_base[cut:], po)
			}
		}
	} else {
		lo_opts := ui.Options{
			width = ui.sizing_fit(), height = ui.sizing_fit(),
			font = oo.font, font_size = oo.font_size, text_color = label_col,
			wrap = .None,
			fixed_pos = {-st.scroll_x, line_y},
			hinting = shape_oo.hinting,
			no_select = true,
			hit = .Ignore,
			sel_text_color = sty.sel_text_color,
		}
		if sel_tint {
			lo_opts.key = ui.key_of(key, TEXT_INPUT_LABEL_TAG)
			ui.label(ctx, display_base, lo_opts)
			lo := clamp(d0, 0, i32(len(display_base)))
			hi := clamp(d1, 0, i32(len(display_base)))
			if hi > lo { ui.text_set_selection(ctx, lo_opts.key, lo, hi) }
		} else {
			ui.label(ctx, display_base, lo_opts)
		}
	}
	if focused {
		cx := caret_px - f32(st.scroll_x)
		st.last_caret_x = ui.Px(cx)
		if ui.caret_blink_on(ctx) {
			ui.box(ctx, ui.Options{
				width = ui.sizing_fixed(1), height = ui.sizing_fixed(line_h),
				bg = caret_col, hit = .Ignore,
				fixed_pos = {ui.Px(cx), line_y},
			})
		}
		if has_slots {
			if tr, ok := ui.last_rect(ctx, text_area_key); ok {
				ui.ime_set_caret(ctx, key, ui.Rect{tr.x + ui.Px(cx), tr.y + line_y, 1, line_h})
			}
		} else if r, ok := ui.last_rect(ctx, key); ok {
			ui.ime_set_caret(ctx, key, ui.Rect{r.x + oo.pad.l + ui.Px(cx), r.y + oo.pad.t + line_y, 1, line_h})
		}
	}

	ui.end(ctx) // clip window
	if has_slots && topts.trailing != nil {
		topts.trailing(ctx, topts.trailing_user)
	}
	ui.end(ctx) // field
	if !inert_kbd { st.was_focused = has_focus }
	return Text_Input_Result{
		changed = st.changed,
		committed = st.committed,
		focus_lost = st.focus_lost,
		focus_gained = focus_gained,
	}
}

@(private = "file")
abs_f32 :: proc(v: f32) -> f32 {
	return v < 0 ? -v : v
}

@(private = "file")
font_px_of :: proc(ctx: ^ui.Context, oo: ui.Options) -> f32 {
	sz := oo.font_size
	if sz == 0 { sz = ctx.measure_font_size }
	return f32(sz)
}

@(private = "file")
shape_display :: proc(ctx: ^ui.Context, oo: ui.Options, disp: string) -> (run: t.Shaped_Run, ok: bool) {
	if ctx.text_cache == nil { return {}, false }
	params := t.shape_params(0, oo.hinting != .Off)
	return t.shape_run_params(ctx.text_cache, disp, oo.font, font_px_of(ctx, oo), params), true
}

@(private = "file")
run_prefix_width :: proc(run: t.Shaped_Run, byte_off: i32) -> f32 {
	w: f32 = 0
	for g in run.glyphs {
		if i32(g.cluster) >= byte_off { break }
		w += g.advance
	}
	return w
}

@(private = "file")
disp_prefix_width :: proc(ctx: ^ui.Context, oo: ui.Options, disp: string, run: t.Shaped_Run, have_run: bool, byte_off: i32) -> f32 {
	if have_run { return run_prefix_width(run, byte_off) }
	n := clamp(int(byte_off), 0, len(disp))
	return measure_prefix(ctx, oo, disp[:n])
}

@(private = "file")
disp_full_width :: proc(ctx: ^ui.Context, oo: ui.Options, disp: string, run: t.Shaped_Run, have_run: bool) -> f32 {
	if have_run { return run.width }
	return measure_prefix(ctx, oo, disp)
}

@(private = "file")
disp_x_at :: proc(ctx: ^ui.Context, oo: ui.Options, disp: string, base_run: t.Shaped_Run, base_has_run: bool,
	preedit_active: bool, caret_disp: i32, prefix_w, preedit_w: f32, off: i32) -> f32 {
	o := clamp(int(off), 0, len(disp))
	if !preedit_active {
		return disp_prefix_width(ctx, oo, disp, base_run, base_has_run, i32(o))
	}
	cut := clamp(int(caret_disp), 0, len(disp))
	if o <= cut {
		return measure_prefix(ctx, oo, disp[:o])
	}
	return prefix_w + preedit_w + measure_prefix(ctx, oo, disp[cut:o])
}

@(private = "file")
snap_follow_boundary :: proc(ctx: ^ui.Context, oo: ui.Options, disp: string, run: t.Shaped_Run, have_run: bool,
	follow, inner_w: f32, moved_right: bool) -> f32 {
	target := follow + inner_w
	if moved_right {
		found := false
		best: f32 = target
		if have_run {
			pen: f32 = 0
			gi := 0
			for gi < len(run.glyphs) {
				c := run.glyphs[gi].cluster
				if pen >= target - 0.01 { best = pen; found = true; break }
				for gi < len(run.glyphs) && run.glyphs[gi].cluster == c {
					pen += run.glyphs[gi].advance
					gi += 1
				}
			}
			if !found && run.width >= target - 0.01 { best = run.width; found = true }
		} else {
			b := 0
			for {
				bx := measure_prefix(ctx, oo, disp[:b])
				if bx >= target - 0.01 { best = bx; found = true; break }
				if b >= len(disp) { break }
				b = next_rune_str(disp, b)
			}
		}
		return best - inner_w
	}
	best := follow
	best_d: f32 = 1e30
	if have_run {
		pen: f32 = 0
		gi := 0
		for gi < len(run.glyphs) {
			c := run.glyphs[gi].cluster
			d := abs_f32(pen - follow)
			if d < best_d { best_d = d; best = pen }
			if pen > follow + 0.01 { break }
			for gi < len(run.glyphs) && run.glyphs[gi].cluster == c {
				pen += run.glyphs[gi].advance
				gi += 1
			}
		}
		dw := abs_f32(run.width - follow)
		if dw < best_d { best = run.width }
	} else {
		b := 0
		for {
			bx := measure_prefix(ctx, oo, disp[:b])
			d := abs_f32(bx - follow)
			if d < best_d { best_d = d; best = bx }
			if bx > follow + 0.01 { break }
			if b >= len(disp) { break }
			b = next_rune_str(disp, b)
		}
	}
	return best
}

password_mask :: proc(ctx: ^ui.Context, st: ^Text_Input_State, glyph: rune = TEXT_INPUT_DEFAULT_MASK) -> string {
	// mask glyph per RUNE (not byte) into the ui.Context mask scratch (valid
	// until the next password_mask call — same frame build only).
	g := glyph
	if g == 0 { g = TEXT_INPUT_DEFAULT_MASK }
	enc, n := uutf8.encode_rune(g)
	clear(&ctx.mask_buf)
	for i in 0..<len(st.text) {
		if (st.text[i] & 0xC0) != 0x80 {
			append(&ctx.mask_buf, ..enc[:n])
		}
	}
	return string(ctx.mask_buf[:])
}

field_text_h :: proc(ctx: ^ui.Context, oo: ui.Options) -> ui.Px {
	sz := oo.font_size
	if sz == 0 { sz = ctx.measure_font_size }
	if ctx.text_cache != nil {
		m := t.face_metrics(ctx.text_cache, oo.font, f32(sz))
		if m.ascent+m.descent+m.line_gap > 0 {
			return ui.Px(m.ascent + m.descent + m.line_gap)
		}
	}
	// line height ~1.35 * font size fallback
	return sz * 1.35
}

// measure_prefix measures a rendered run width (physical px).
measure_prefix :: proc(ctx: ^ui.Context, oo: ui.Options, s: string) -> f32 {
	sz := oo.font_size
	if sz == 0 { sz = ctx.measure_font_size }
	if ctx.text_cache != nil {
		params := t.shape_params(0, oo.hinting != .Off)
		run := t.shape_run_params(ctx.text_cache, s, oo.font, f32(sz), params)
		return run.width
	}
	if ctx.measure_proc == nil { return 0 }
	m := ctx.measure_proc(s, sz, 0)
	return f32(m.x)
}

// mask_byte_of maps an original byte offset to its masked glyph offset.
mask_byte_of :: proc(st: ^Text_Input_State, pos: i32, glyph_len: i32) -> i32 {
	gl := glyph_len > 0 ? glyph_len : 3
	p := clamp(pos, 0, i32(len(st.text)))
	n: i32 = 0
	for i in 0..<int(p) {
		if (st.text[i] & 0xC0) != 0x80 { n += 1 }
	}
	return n * gl
}

byte_at_x :: proc(ctx: ^ui.Context, st: ^Text_Input_State, oo: ui.Options, topts: Text_Input_Opts, masked: string, x: f32, mask_len: i32) -> i32 {
	n := i32(len(st.text))
	if n <= 0 || x <= 0 { return 0 }
	shape_oo := oo
	if topts.password { shape_oo.hinting = .Off }
	if ctx.text_cache != nil {
		if topts.password {
			params := t.shape_params(0, shape_oo.hinting != .Off)
			run := t.shape_run_params(ctx.text_cache, masked, shape_oo.font, font_px_of(ctx, shape_oo), params)
			mb := ui.run_byte_at_x(run, 0, x, i32(len(masked)))
			k := mask_len > 0 ? i32(mb / mask_len) : 0
			b: i32 = 0
			cnt: i32 = 0
			for b < n && cnt < k { b = next_rune(st, b); cnt += 1 }
			return b
		}
		params := t.shape_params(0, shape_oo.hinting != .Off)
		run := t.shape_run_params(ctx.text_cache, string(st.text[:]), shape_oo.font, font_px_of(ctx, shape_oo), params)
		return ui.run_byte_at_x(run, 0, x, n)
	}
	if topts.password {
		b: i32 = 0
		k: i32 = 0
		prev_w: f32 = 0
		for b < n {
			nxt := next_rune(st, b)
			k += 1
			mb := k * mask_len
			if int(mb) > len(masked) { mb = i32(len(masked)) }
			next_w := measure_prefix(ctx, shape_oo, masked[:mb])
			if next_w >= x {
				return (x - prev_w) < (next_w - x) ? b : nxt
			}
			prev_w = next_w
			b = nxt
		}
		return n
	}
	b: i32 = 0
	prev_w: f32 = 0
	for b < n {
		nxt := next_rune(st, b)
		rw := measure_prefix(ctx, shape_oo, string(st.text[b:nxt]))
		next_w := prev_w + rw
		if next_w >= x {
			return (x - prev_w) < (next_w - x) ? b : nxt
		}
		prev_w = next_w
		b = nxt
	}
	return n
}

rune_boundary_clamp :: proc(st: ^Text_Input_State, pos: i32) -> i32 {
	if pos <= 0 { return 0 }
	if pos >= i32(len(st.text)) { return i32(len(st.text)) }
	// snap forward to next UTF-8 lead byte
	p := pos
	for p < i32(len(st.text)) && (st.text[p] & 0xC0) == 0x80 { p += 1 }
	return p
}

prev_rune :: proc(st: ^Text_Input_State, pos: i32) -> i32 {
	if pos <= 0 { return 0 }
	p := pos - 1
	for p > 0 && (st.text[p] & 0xC0) == 0x80 { p -= 1 }
	return p
}

next_rune :: proc(st: ^Text_Input_State, pos: i32) -> i32 {
	if pos >= i32(len(st.text)) { return i32(len(st.text)) }
	p := pos + 1
	for p < i32(len(st.text)) && (st.text[p] & 0xC0) == 0x80 { p += 1 }
	return p
}

@(private = "file")
next_rune_str :: proc(text: string, pos: int) -> int {
	if pos >= len(text) { return len(text) }
	p := pos + 1
	for p < len(text) && (text[p] & 0xC0) == 0x80 { p += 1 }
	return p
}

@(private = "file")
prev_rune_str :: proc(text: string, pos: int) -> int {
	if pos <= 0 { return 0 }
	p := pos - 1
	for p > 0 && (text[p] & 0xC0) == 0x80 { p -= 1 }
	return p
}

@(private = "file")
grapheme_prev_pos :: proc(text: string, pos: int) -> int {
	c := clamp(pos, 0, len(text))
	if c <= 0 { return 0 }
	it := uutf8.decode_grapheme_iterator_make(text[:c])
	result := 0
	for {
		_, gr, ok := uutf8.decode_grapheme_iterate(&it)
		if !ok { break }
		if int(gr.byte_index) >= c { break }
		result = int(gr.byte_index)
	}
	return result
}

@(private = "file")
grapheme_next_pos :: proc(text: string, pos: int) -> int {
	c := clamp(pos, 0, len(text))
	if c >= len(text) { return len(text) }
	it := uutf8.decode_grapheme_iterator_make(text[c:])
	_, _, ok := uutf8.decode_grapheme_iterate(&it)
	if !ok { return len(text) }
	if _, gr, ok2 := uutf8.decode_grapheme_iterate(&it); ok2 {
		return c + int(gr.byte_index)
	}
	return len(text)
}

@(private = "file")
word_rune :: proc(r: rune) -> bool {
	return unicode.is_letter(r) || unicode.is_digit(r) || r == '_'
}

@(private = "file")
Word_Class :: enum u8 { Word, Space, Punct }

@(private = "file")
word_class_at :: proc(text: string, off: int) -> Word_Class {
	r, _ := uutf8.decode_rune(text[off:])
	if unicode.is_white_space(r) { return .Space }
	if word_rune(r) { return .Word }
	return .Punct
}

@(private = "file")
seg_start_back :: proc(text: string, off: int) -> int {
	if off <= 0 { return 0 }
	p := prev_rune_str(text, off)
	cls := word_class_at(text, p)
	i := p
	for i > 0 {
		p2 := prev_rune_str(text, i)
		if word_class_at(text, p2) != cls { break }
		i = p2
	}
	return i
}

@(private = "file")
word_range_str :: proc(text: string, pos: int) -> (int, int) {
	if len(text) == 0 { return 0, 0 }
	c := clamp(pos, 0, len(text))
	probe := c
	if probe >= len(text) { probe = prev_rune_str(text, len(text)) }
	cls := word_class_at(text, probe)
	start := probe
	for start > 0 {
		p := prev_rune_str(text, start)
		if word_class_at(text, p) != cls { break }
		start = p
	}
	end := next_rune_str(text, probe)
	for end < len(text) && word_class_at(text, end) == cls {
		end = next_rune_str(text, end)
	}
	return start, end
}

@(private = "file")
word_left_pos :: proc(text: string, cursor: int) -> int {
	c := clamp(cursor, 0, len(text))
	result := 0
	i := 0
	for i < c {
		cls := word_class_at(text, i)
		j := next_rune_str(text, i)
		for j < c && j < len(text) && word_class_at(text, j) == cls {
			j = next_rune_str(text, j)
		}
		if cls != .Space { result = i }
		if j >= c { break }
		i = j
	}
	return result
}

@(private = "file")
word_right_pos :: proc(text: string, cursor: int) -> int {
	c := clamp(cursor, 0, len(text))
	i := c
	for i < len(text) {
		cls := word_class_at(text, i)
		j := next_rune_str(text, i)
		for j < len(text) && word_class_at(text, j) == cls {
			j = next_rune_str(text, j)
		}
		if cls != .Space { return j }
		i = j
	}
	return len(text)
}

@(private = "file")
del_word_back_pos :: proc(text: string, cursor: int) -> int {
	c := clamp(cursor, 0, len(text))
	if c <= 0 { return 0 }
	last_start := seg_start_back(text, c)
	last_cls := word_class_at(text, last_start)
	if last_cls == .Space {
		if last_start > 0 {
			prev_start := seg_start_back(text, last_start)
			if word_class_at(text, prev_start) != .Space {
				return prev_start
			}
		}
		return last_start
	}
	j := last_start
	for j > 0 {
		prev_start := seg_start_back(text, j)
		if word_class_at(text, prev_start) != .Space { break }
		j = prev_start
	}
	return j
}

@(private = "file")
del_word_fwd_pos :: proc(text: string, cursor: int) -> int {
	c := clamp(cursor, 0, len(text))
	if c >= len(text) { return len(text) }
	cls := word_class_at(text, c)
	i := c
	for i < len(text) && word_class_at(text, i) == cls {
		i = next_rune_str(text, i)
	}
	if cls == .Space {
		for i < len(text) && word_class_at(text, i) == .Space {
			i = next_rune_str(text, i)
		}
		if i < len(text) {
			cls2 := word_class_at(text, i)
			for i < len(text) && word_class_at(text, i) == cls2 {
				i = next_rune_str(text, i)
			}
		}
	}
	return i
}

// key_press_mods consumes a focus-gated key event and returns its held
// modifiers. Schedules ui.wake_next_frame when consuming an event.
key_press_mods :: proc(ctx: ^ui.Context, k: u64, code: ui.Key_Code, base: rune, mods: u32) -> (bool, u32) {
	if ui.inert_has(ctx, .Keyboard) { return false, 0 }
	if k == 0 || ctx.focus_id_prev != k { return false, 0 }
	i := ui.find_key_event(ctx, code, base, mods, false, false)
	if i < 0 { return false, 0 }
	m := ctx.events[i].mods
	ui.consume_event(ctx, &ctx.events[i])
	return true, m
}

// process_text_edits applies queued Text/Key events in arrival order.
process_text_edits :: proc(ctx: ^ui.Context, key: u64, st: ^Text_Input_State, topts: Text_Input_Opts) {
	i := 0
	for i < len(ctx.events) {
		ev := &ctx.events[i]
		i += 1
		if ev.consumed { continue }
		if ev.kind == .Ime_Delete_Surrounding {
			ui.consume_event(ctx, ev)
			head := int(st.head)
			text := string(st.text[:])
			lo := clamp(head - int(ev.before_bytes), 0, len(text))
			hi := clamp(head + int(ev.after_bytes), 0, len(text))
			for lo > 0 && lo < len(text) && (text[lo] & 0xC0) == 0x80 { lo -= 1 }
			for hi > 0 && hi < len(text) && (text[hi] & 0xC0) == 0x80 { hi -= 1 }
			if hi < lo { hi = lo }
			if hi > lo {
				delete_range(st, i32(lo), i32(hi))
				st.anchor = i32(lo)
				st.head = i32(lo)
			}
			continue
		}
		if ev.kind == .Text {
			if ui.is_command_chord(ev.mods, ev.base, ev.text) { continue }
			ui.consume_event(ctx, ev)
			insert_text(st, ev.text, topts.max_len)
			continue
		}
		if ev.kind != .Key { continue }
		mods := ev.mods
		shift := mods & ui.Mods_Shift != 0
		ctrl := mods & ui.Mods_Ctrl != 0
		handled := true
		text := string(st.text[:])
		#partial switch ev.code {
		case .Backspace:
			if ctrl {
				delete_word_backward(st)
			} else {
				delete_backward(st)
			}
		case .Delete:
			if ctrl {
				delete_word_forward(st)
			} else {
				delete_forward(st)
			}
		case .Left:
			if ctrl {
				if !shift && st.anchor != st.head {
					lo, _ := sel_range(st)
					st.head = lo
					st.anchor = lo
				} else {
					target := i32(word_left_pos(text, int(st.head)))
					st.head = target
					if !shift { st.anchor = target }
				}
			} else if st.anchor != st.head && !shift {
				lo, _ := sel_range(st)
				st.head = lo
				st.anchor = lo
			} else {
				t := i32(grapheme_prev_pos(text, int(st.head)))
				st.head = t
				if !shift { st.anchor = t }
			}
		case .Right:
			if ctrl {
				if !shift && st.anchor != st.head {
					_, hi := sel_range(st)
					st.head = hi
					st.anchor = hi
				} else {
					target := i32(word_right_pos(text, int(st.head)))
					st.head = target
					if !shift { st.anchor = target }
				}
			} else if st.anchor != st.head && !shift {
				_, hi := sel_range(st)
				st.head = hi
				st.anchor = hi
			} else {
				t := i32(grapheme_next_pos(text, int(st.head)))
				st.head = t
				if !shift { st.anchor = t }
			}
		case .Home:
			st.head = 0
			if !shift { st.anchor = 0 }
		case .End:
			st.head = i32(len(st.text))
			if !shift { st.anchor = st.head }
		case .Tab:
			if mods == 0 {
				ui.focus_next(ctx, 1)
			} else {
				handled = false
			}
		case .Escape:
			if !topts.no_esc_unfocus && mods == 0 {
				ui.ime_unfocus(ctx)
				st.anchor = st.head
				ui.set_focus(ctx, 0)
			} else {
				handled = false
			}
		case .Enter:
			handled = false
		case:
			if mods == ui.Mods_Ctrl {
				letter := ui.key_letter(ev.base, ev.text)
				if letter >= 'A' && letter <= 'Z' { letter += 'a' - 'A' }
				switch letter {
				case 'a':
					st.anchor = 0
					st.head = i32(len(st.text))
				case 'c':
					if !topts.password {
						s0, s1 := sel_range(st)
						if s0 < s1 { ui.clipboard_set(ctx, string(st.text[s0:s1])) }
					}
				case 'x':
					if !topts.password {
						s0, s1 := sel_range(st)
						if s0 < s1 {
							ui.clipboard_set(ctx, string(st.text[s0:s1]))
							delete_range(st, s0, s1)
							st.anchor = s0
							st.head = s0
						}
					}
				case 'v':
					ctx.clipboard_paste_req = true
				case:
					handled = false
				}
			} else {
				handled = false
			}
		}
		if handled { ui.consume_event(ctx, ev) }
	}
	// Enter: committed edge, NOT consumed (wrapper's ui.key_press tier)
	if ui.key_peek(ctx, .Enter, 0, 0) {
		st.committed = true
		ui.wake_next_frame(ctx)
	}
}

key_shift_held :: proc(ctx: ^ui.Context) -> bool {
	return ctx.mods & ui.Mods_Shift != 0
}

@(private = "file")
rune_size_at_str :: proc(s: string, i: int) -> int {
	if i >= len(s) { return 0 }
	b := s[i]
	switch {
	case b < 0x80: return 1
	case b & 0xE0 == 0xC0 && i + 1 < len(s): return 2
	case b & 0xF0 == 0xE0 && i + 2 < len(s): return 3
	case b & 0xF8 == 0xF0 && i + 3 < len(s): return 4
	}
	return 1
}

insert_text :: proc(st: ^Text_Input_State, txt: string, max_len := 0) {
	s0, s1 := sel_range(st)
	delete_range(st, s0, s1)
	st.anchor = s0
	st.head = s0
	budget := max_len > 0 ? max_len - len(st.text) : max(int)
	if budget < 0 { budget = 0 }
	used := 0
	i := 0
	for i < len(txt) {
		sz := rune_size_at_str(txt, i)
		b := txt[i]
		if b < 0x20 || b == 0x7F { i += sz; continue }
		if used + sz > budget { break }
		used += sz
		i += sz
	}
	accept_end := i
	if used > 0 {
		old_len := len(st.text)
		resize(&st.text, old_len + used)
		for j := old_len - 1; j >= int(s0); j -= 1 {
			st.text[j + used] = st.text[j]
		}
		w := int(s0)
		k := 0
		for k < accept_end {
			sz := rune_size_at_str(txt, k)
			b := txt[k]
			if !(b < 0x20 || b == 0x7F) {
				for t := 0; t < sz; t += 1 {
					st.text[w] = txt[k + t]
					w += 1
				}
			}
			k += sz
		}
		st.head = s0 + i32(used)
		st.anchor = st.head
		st.changed = true
	} else if s1 > s0 {
		st.changed = true
	}
}

delete_range :: proc(st: ^Text_Input_State, a, b: i32) {
	if b <= a { return }
	for i in int(b)..<len(st.text) {
		st.text[i - int(b - a)] = st.text[i]
	}
	resize(&st.text, len(st.text) - int(b - a))
	st.changed = true
}

@(private = "file")
delete_selection :: proc(st: ^Text_Input_State) -> bool {
	s0, s1 := sel_range(st)
	if s0 >= s1 { return false }
	delete_range(st, s0, s1)
	st.anchor = s0
	st.head = s0
	st.changed = true
	return true
}

delete_backward :: proc(st: ^Text_Input_State) {
	if delete_selection(st) { return }
	if st.head > 0 {
		p := i32(grapheme_prev_pos(string(st.text[:]), int(st.head)))
		delete_range(st, p, st.head)
		st.head = p
		st.anchor = p
		st.changed = true
	}
}

delete_forward :: proc(st: ^Text_Input_State) {
	if delete_selection(st) { return }
	if st.head < i32(len(st.text)) {
		n := i32(grapheme_next_pos(string(st.text[:]), int(st.head)))
		delete_range(st, st.head, n)
		st.changed = true
	}
}

delete_word_backward :: proc(st: ^Text_Input_State) {
	if delete_selection(st) { return }
	if st.head > 0 {
		lo := i32(del_word_back_pos(string(st.text[:]), int(st.head)))
		delete_range(st, lo, st.head)
		st.head = lo
		st.anchor = lo
		st.changed = true
	}
}

delete_word_forward :: proc(st: ^Text_Input_State) {
	if delete_selection(st) { return }
	if st.head < i32(len(st.text)) {
		hi := i32(del_word_fwd_pos(string(st.text[:]), int(st.head)))
		delete_range(st, st.head, hi)
		st.changed = true
	}
}

prev_word :: proc(st: ^Text_Input_State, pos: i32) -> i32 {
	lo, _ := word_range_str(string(st.text[:]), int(pos))
	return i32(lo)
}

next_word :: proc(st: ^Text_Input_State, pos: i32) -> i32 {
	_, hi := word_range_str(string(st.text[:]), int(pos))
	return i32(hi)
}
