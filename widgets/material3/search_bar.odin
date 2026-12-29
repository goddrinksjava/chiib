package material3

import "core:unicode/utf8"
import ui "chiib:ui"

// Search_Bar_State is the app-owned text state for a Material 3 search bar.
Search_Bar_State :: struct {
	text: [dynamic]u8,
	head: i32,
}

// search_bar_state_destroy frees the state's text buffer.
search_bar_state_destroy :: proc(st: ^Search_Bar_State) {
	if st == nil { return }
	delete(st.text)
	st^ = {}
}

@(private = "file")
sb_insert :: proc(st: ^Search_Bar_State, txt: string) {
	// Strip control bytes and insert UTF-8 at the caret.
	clean := make([dynamic]u8, 0, len(txt), context.temp_allocator)
	for i := 0; i < len(txt); {
		_, sz := utf8.decode_rune_in_string(txt[i:])
		b := txt[i]
		if !(b < 0x20 || b == 0x7F) {
			for j in 0..<sz { append(&clean, txt[i + j]) }
		}
		i += sz
	}
	if len(clean) == 0 { return }
	pos := clamp(int(st.head), 0, len(st.text))
	old := len(st.text)
	resize(&st.text, old + len(clean))
	for j := old - 1; j >= pos; j -= 1 { st.text[j + len(clean)] = st.text[j] }
	for b, j in clean { st.text[pos + j] = b }
	st.head = i32(pos + len(clean))
}

@(private = "file")
sb_delete_range :: proc(st: ^Search_Bar_State, a, b: i32) {
	if b <= a { return }
	lo := clamp(int(a), 0, len(st.text))
	hi := clamp(int(b), 0, len(st.text))
	if hi <= lo { return }
	for i := hi; i < len(st.text); i += 1 { st.text[i - (hi - lo)] = st.text[i] }
	resize(&st.text, len(st.text) - (hi - lo))
	st.head = i32(lo)
}

@(private = "file")
sb_prev :: proc(st: ^Search_Bar_State, pos: int) -> int {
	if pos <= 0 { return 0 }
	p := pos - 1
	for p > 0 && (st.text[p] & 0xC0) == 0x80 { p -= 1 }
	return p
}

@(private = "file")
sb_next :: proc(st: ^Search_Bar_State, pos: int) -> int {
	if pos >= len(st.text) { return len(st.text) }
	p := pos + 1
	for p < len(st.text) && (st.text[p] & 0xC0) == 0x80 { p += 1 }
	return p
}

@(private = "package")
sb_process_edits :: proc(ctx: ^ui.Context, key: u64, st: ^Search_Bar_State) -> (changed, submitted: bool) {
	i := 0
	for i < len(ctx.events) {
		ev := &ctx.events[i]
		i += 1
		if ev.consumed { continue }
		if ev.kind == .Text {
			ui.consume_event(ctx, ev)
			before := len(st.text)
			sb_insert(st, ev.text)
			if len(st.text) != before { changed = true }
			continue
		}
		if ev.kind != .Key { continue }
		handled := true
		#partial switch ev.code {
		case .Backspace:
			if st.head > 0 {
				hi := clamp(int(st.head), 0, len(st.text))
				lo := sb_prev(st, hi)
				sb_delete_range(st, i32(lo), i32(hi))
				changed = true
			}
		case .Delete:
			hi := clamp(int(st.head), 0, len(st.text))
			if hi < len(st.text) {
				ne := sb_next(st, hi)
				sb_delete_range(st, i32(hi), i32(ne))
				changed = true
			}
		case .Left:
			st.head = i32(sb_prev(st, clamp(int(st.head), 0, len(st.text))))
		case .Right:
			st.head = i32(sb_next(st, clamp(int(st.head), 0, len(st.text))))
		case .Home:
			st.head = 0
		case .End:
			st.head = i32(len(st.text))
		case .Escape:
			if ev.mods == 0 {
				ui.set_focus(ctx, 0)
			} else { handled = false }
		case .Enter:
			handled = false
		case:
			handled = false
		}
		if handled { ui.consume_event(ctx, ev) }
	}
	if ui.key_peek(ctx, .Enter, 0, 0) { submitted = true }
	return changed, submitted
}

// search_bar declares a Material 3 pill search bar (48 dp height) with an
// optional leading icon, editable text state, and a clear button when non-empty.
// Returns `(changed, submitted)`.
search_bar :: proc(
	ctx: ^ui.Context,
	key: u64,
	placeholder: string,
	st: ^Search_Bar_State,
	search_icon: Icon_Draw_Proc = nil,
	search_user: rawptr = nil,
	clear_icon: Icon_Draw_Proc = nil,
	clear_user: rawptr = nil,
) -> (changed, submitted: bool) {
	if st == nil { return false, false }
	scheme := current_scheme(ctx)
	st.head = i32(clamp(int(st.head), 0, len(st.text)))
	focused := ctx.focus_id_prev == key && !ui.inert_has(ctx, .Keyboard)
	sig := ui.signal(ctx, key)
	if sig.left_clicked { ui.set_focus(ctx, key) }
	if ui.press_outside(ctx, key) { ui.clear_focus_if(ctx, key) }
	if focused { changed, submitted = sb_process_edits(ctx, key, st) }

	if ui.row_scope(ctx, ui.Options{
		key      = key,
		width    = ui.fill(),
		height   = ui.fixed(ui.dp(ctx, 48)),
		bg       = scheme.surface_container_high,
		border   = scheme.outline_variant,
		border_w = ui.dp(ctx, 1),
		radius   = ui.dp(ctx, 24),
		pad      = ui.dp_pad_xy(ctx, 14, 0),
		gap      = ui.dp(ctx, 8),
		cross    = .Center,
		clickable = true,
		focusable = true,
		sem      = ui.Sem_Opts{role = .Text_Input, label = placeholder, value = string(st.text[:])},
	}) {
		draw_icon_or_glyph(ctx, search_icon, search_user, "Q", 16, scheme.on_surface_variant)
		if len(st.text) > 0 {
			text(ctx, string(st.text[:]), .Body_Large, {color = scheme.on_surface, width = ui.grow(), wrap = .None})
		} else {
			text(ctx, placeholder, .Body_Large, {color = scheme.on_surface_variant, width = ui.grow(), wrap = .None})
		}
		if len(st.text) > 0 {
			ckey := ui.key_from(key, "clr")
			if ui.signal(ctx, ckey).left_clicked {
				clear(&st.text)
				st.head = 0
				changed = true
			}
			if ui.row_scope(ctx, ui.Options{
				key       = ckey,
				width     = ui.fixed(ui.dp(ctx, 32)),
				height    = ui.fixed(ui.dp(ctx, 32)),
				radius    = ui.dp(ctx, 16),
				justify   = .Center,
				cross     = .Center,
				clickable = true,
			}) {
				draw_icon_or_glyph(ctx, clear_icon, clear_user, "x", 14, scheme.on_surface_variant)
			}
		}
	}
	return changed, submitted
}
