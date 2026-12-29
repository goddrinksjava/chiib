package material3

// Material 3 Text Field (Filled & Outlined) with animated floating label,
// supporting/error text, character counter, prefix/suffix, password obscure
// mode, blinking caret, and `on_filter` input interception (same signature as
// `chiib:widgets.Text_Filter_Proc`).

import "core:fmt"
import "core:strings"
import "core:unicode/utf8"
import ui "chiib:ui"

// Text_Field_Variant selects Filled or Outlined Material 3 text field styling.
Text_Field_Variant :: enum u8 {
	Filled,
	Outlined,
}

// Text_Filter_Proc intercepts a proposed edit before it commits (identical
// signature to `chiib:widgets.Text_Filter_Proc`). Mutate `proposed` in place
// to transform, or return false to reject and restore `old_text` + caret.
Text_Filter_Proc :: #type proc(old_text: string, proposed: ^[dynamic]u8, user: rawptr) -> bool

// Text_Field_State holds the editable text buffer and caret state.
// Call `text_field_state_destroy` on teardown.
Text_Field_State :: Search_Bar_State

// text_field_state_destroy releases the text field's backing byte array.
text_field_state_destroy :: proc(st: ^Text_Field_State) {
	search_bar_state_destroy(st)
}

// text_field_text returns the current text as a string view into `st.text`.
text_field_text :: proc(st: ^Text_Field_State) -> string {
	if st == nil { return "" }
	return string(st.text[:])
}

// text_field_set_text replaces the field's text and places the caret at the end.
text_field_set_text :: proc(st: ^Text_Field_State, s: string) {
	if st == nil { return }
	clear(&st.text)
	append(&st.text, ..transmute([]u8)s)
	st.head = i32(len(st.text))
}

// Built-in input filters for `Text_Field_Opts.on_filter`.
filter_digits :: proc(_: string, proposed: ^[dynamic]u8, _: rawptr) -> bool {
	for b in proposed {
		if b < '0' || b > '9' { return false }
	}
	return true
}

filter_int :: proc(_: string, proposed: ^[dynamic]u8, _: rawptr) -> bool {
	for b, i in proposed {
		if i == 0 && b == '-' { continue }
		if b < '0' || b > '9' { return false }
	}
	return true
}

filter_decimal :: proc(_: string, proposed: ^[dynamic]u8, user: rawptr) -> bool {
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

filter_uppercase :: proc(_: string, proposed: ^[dynamic]u8, _: rawptr) -> bool {
	for &b in proposed {
		if b >= 'a' && b <= 'z' { b -= 32 }
	}
	return true
}

// Text_Field_Opts configures a Material 3 text field.
Text_Field_Opts :: struct {
	label:           string,
	placeholder:     string,
	supporting_text: string,
	error_text:      string,
	prefix:          string,
	suffix:          string,
	leading_icon:    Icon_Draw_Proc,
	trailing_icon:   Icon_Draw_Proc,
	icon_user:       rawptr,
	obscure:         bool, // mask glyphs as bullets
	max_length:      i32,  // > 0 enforces rune ceiling and shows "n / max" counter
	on_filter:       Text_Filter_Proc,
	filter_user:     rawptr,
	disabled:        bool,
	read_only:       bool,
	width:           ui.Sizing,
}

@(private = "file")
TF_FLOAT_SALT :: u64(0x4D335F54465F464C)

// text_field declares a Material 3 Filled or Outlined text field. Returns
// `(changed, submitted)` when the user edits text or presses Enter.
text_field :: proc(
	ctx: ^ui.Context,
	key: u64,
	st: ^Text_Field_State,
	variant: Text_Field_Variant = .Outlined,
	opts: Text_Field_Opts = {},
	loc := #caller_location,
) -> (changed, submitted: bool) {
	if st == nil { return false, false }
	scheme := current_scheme(ctx)
	disabled := opts.disabled || ui.scope_disabled(ctx)
	has_error := len(opts.error_text) > 0

	sig := ui.signal(ctx, key)
	if !disabled && sig.left_clicked {
		ui.set_focus(ctx, key)
		ui.caret_blink_restart(ctx)
	}
	if !disabled && sig.hovering {
		ui.cursor_request(ctx, .Text)
	}
	focused := !disabled && ctx.focus_id_prev == key

	if focused && !opts.read_only {
		prev_head := st.head
		need_snap := opts.on_filter != nil || opts.max_length > 0
		old_snap: []u8
		if need_snap && len(st.text) > 0 {
			old_snap = make([]u8, len(st.text), context.temp_allocator)
			copy(old_snap, st.text[:])
		}
		changed, submitted = sb_process_edits(ctx, key, st)
		if changed && need_snap {
			old_str := string(old_snap)
			rejected := false
			if opts.max_length > 0 && i32(utf8.rune_count(st.text[:])) > opts.max_length {
				rejected = true
			}
			if !rejected && opts.on_filter != nil {
				if !opts.on_filter(old_str, &st.text, opts.filter_user) {
					rejected = true
				}
			}
			if rejected {
				clear(&st.text)
				append(&st.text, ..old_snap)
				st.head = prev_head
				changed = false
			} else {
				st.head = clamp(st.head, 0, i32(len(st.text)))
				changed = string(st.text[:]) != old_str
			}
		}
		if changed || st.head != prev_head {
			ui.caret_blink_restart(ctx)
		}
	}

	has_text := len(st.text) > 0
	floated_target: f32 = (focused || has_text || len(opts.placeholder) > 0 || len(opts.prefix) > 0) ? 1.0 : 0.0
	float_t := spring(ctx, key ~ TF_FLOAT_SALT, floated_target, .Spatial_Fast, 0.01)

	accent := has_error ? scheme.error : (focused ? scheme.primary : scheme.outline)
	label_col := has_error ? scheme.error : (focused ? scheme.primary : scheme.on_surface_variant)
	text_col := disabled ? with_alpha_muted(scheme.on_surface) : scheme.on_surface
	bg := variant == .Filled ? scheme.surface_container_highest : ui.Packed_Color(0)
	if !disabled && variant == .Filled {
		bg = state_layer_bg(ctx, key, bg, scheme.on_surface, sig, disabled)
	}

	w := opts.width.kind == .Fit && opts.width.value == 0 ? ui.fill() : opts.width
	field_h := ui.dp(ctx, 56)
	bdr_w := (focused || has_error) ? ui.dp(ctx, 2) : ui.dp(ctx, 1)
	rad := ui.dp(ctx, current_shapes(ctx).extra_small)

	if ui.column_scope(ctx, ui.Options{
		width = w,
		height = ui.fit(),
		gap = ui.dp(ctx, 4),
	}) {
		if ui.column_scope(ctx, ui.Options{
			key       = key,
			width     = ui.fill(),
			height    = ui.fixed(field_h),
			bg        = bg,
			border    = variant == .Outlined ? accent : 0,
			border_w  = variant == .Outlined ? bdr_w : 0,
			radius    = rad,
			clickable = !disabled,
			focusable = !disabled,
			sem       = ui.Sem_Opts{role = .Text_Input, label = opts.label},
		}) {
			if ui.row_scope(ctx, ui.Options{
				width  = ui.fill(),
				height = ui.grow(),
				pad    = ui.dp_pad_xy(ctx, 16, 6),
				gap    = ui.dp(ctx, 12),
				cross  = .Center,
				hit    = .Ignore,
			}) {
				if opts.leading_icon != nil {
					draw_icon_or_glyph(ctx, opts.leading_icon, opts.icon_user, "", 20, scheme.on_surface_variant)
				}
				if ui.column_scope(ctx, ui.Options{
					width   = ui.grow(),
					height  = ui.fill(),
					justify = .Center,
					gap     = ui.dp(ctx, 2),
					clip    = .Local,
					hit     = .Ignore,
				}) {
					if len(opts.label) > 0 {
						lbl_sz := 16.0 - 4.0 * float_t
						ui.label(ctx, opts.label, ui.Options{
							font_size  = ui.dp(ctx, lbl_sz),
							text_color = disabled ? with_alpha_muted(label_col) : label_col,
							hit        = .Ignore,
						})
					}
					if has_text || focused || len(opts.placeholder) > 0 || len(opts.prefix) > 0 {
						if ui.row_scope(ctx, ui.Options{width = ui.fill(), height = ui.fit(), gap = ui.dp(ctx, 4), cross = .Center, hit = .Ignore}) {
							if len(opts.prefix) > 0 {
								ui.label(ctx, opts.prefix, ui.Options{font_size = ui.dp(ctx, 16), text_color = scheme.on_surface_variant, hit = .Ignore})
							}
							if has_text {
								disp := string(st.text[:])
								if opts.obscure {
									rc := utf8.rune_count(st.text[:])
									sb := strings.builder_make(0, rc * 3, context.temp_allocator)
									for _ in 0..<rc { strings.write_rune(&sb, '•') }
									disp = strings.to_string(sb)
								}
								ui.label(ctx, disp, ui.Options{
									font_size  = ui.dp(ctx, 16),
									text_color = text_col,
									hit        = .Ignore,
								})
							} else if len(opts.placeholder) > 0 {
								ui.label(ctx, opts.placeholder, ui.Options{
									font_size  = ui.dp(ctx, 16),
									text_color = scheme.on_surface_variant,
									hit        = .Ignore,
								})
							}
							if focused && !opts.read_only && ui.caret_blink_on(ctx) {
								ui.box(ctx, ui.Options{
									width  = ui.fixed(ui.dp(ctx, 2)),
									height = ui.fixed(ui.dp(ctx, 18)),
									bg     = has_error ? scheme.error : scheme.primary,
									hit    = .Ignore,
								})
							}
							if len(opts.suffix) > 0 {
								ui.label(ctx, opts.suffix, ui.Options{font_size = ui.dp(ctx, 16), text_color = scheme.on_surface_variant, hit = .Ignore})
							}
						}
					}
				}
				if opts.trailing_icon != nil {
					draw_icon_or_glyph(ctx, opts.trailing_icon, opts.icon_user, "", 20, has_error ? scheme.error : scheme.on_surface_variant)
				}
			}
			if variant == .Filled {
				ui.box(ctx, ui.Options{
					width  = ui.fill(),
					height = ui.fixed(bdr_w),
					bg     = accent,
					hit    = .Ignore,
				})
			}
			ui.debug_name_static(ctx, "material3.text_field", loc = loc)
		}

		// Supporting / error text and optional character counter.
		helper := has_error ? opts.error_text : opts.supporting_text
		if len(helper) > 0 || opts.max_length > 0 {
			if ui.row_scope(ctx, ui.Options{
				width  = ui.fill(),
				height = ui.fit(),
				pad    = ui.dp_pad_xy(ctx, 16, 0),
				gap    = ui.dp(ctx, 8),
			}) {
				if ui.row_scope(ctx, ui.Options{width = ui.grow(), height = ui.fit()}) {
					if len(helper) > 0 {
						text(ctx, helper, .Body_Small, {color = has_error ? scheme.error : scheme.on_surface_variant})
					}
				}
				if opts.max_length > 0 {
					cnt_s := fmt.tprintf("%d / %d", utf8.rune_count(st.text[:]), opts.max_length)
					text(ctx, cnt_s, .Body_Small, {color = has_error ? scheme.error : scheme.on_surface_variant})
				}
			}
		}
	}
	return changed, submitted
}
