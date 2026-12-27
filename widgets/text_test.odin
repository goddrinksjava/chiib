package widgets

import "core:testing"
import ui "chiib:ui"
import txt "chiib:text"

TXT_ROLE_TITLE :: u64(0x7E0001)
TXT_ROLE_BODY :: u64(0x7E0002)
TXT_ROLE_SMALL :: u64(0x7E0003)
TXT_ROLE_CAPTION :: u64(0x7E0004)
TXT_ROLE_FIELD :: u64(0x7E0005)
TXT_ROLE_DIRECT :: u64(0x7E0006)

TXT_SCOPE_KEY :: u64(0x7E0101)
TXT_THEME_KEY :: u64(0x7E0102)
TXT_CAPTION_KEY :: u64(0x7E0103)
TXT_EXPLICIT_KEY :: u64(0x7E0104)
TXT_NESTED_KEY :: u64(0x7E0105)

TXT_PASS_KEY :: u64(0x7E0201)
TXT_NOSEL_KEY :: u64(0x7E0202)

text_extra_at :: proc(ctx: ^ui.Context, key: u64) -> (^ui.Text_Extra, i32) {
	idx := find_node_index(ctx, key)
	if idx < 0 { return nil, idx }
	return ui.text_extra_of(ctx, idx), idx
}

text_px :: proc(te: ^ui.Text_Extra) -> ui.Px {
	return ui.Px(transmute(f32)te.packed)
}

@(test)
test_text_roles_default_theme :: proc(t: ^testing.T) {
	ctx := scope_ctx()
	defer ui.destroy_context(&ctx)
	dark := theme_dark()

	ui.begin_frame(&ctx, {400, 400}, 1, 0)
	ui.column(&ctx, ui.Options{width = ui.sizing_fixed(400), height = ui.sizing_fixed(400)})
	text_title(&ctx, "Title", {key = TXT_ROLE_TITLE})
	text_body(&ctx, "Body", {key = TXT_ROLE_BODY})
	text_small(&ctx, "Small", {key = TXT_ROLE_SMALL})
	text_caption(&ctx, "Caption", {key = TXT_ROLE_CAPTION})
	text_field(&ctx, "Field", {key = TXT_ROLE_FIELD})
	text(&ctx, "Direct", .Small, {key = TXT_ROLE_DIRECT})
	ui.end(&ctx)
	testing.expect(t, ui.end_frame(&ctx) == .None, "frame ok")

	check :: proc(t: ^testing.T, ctx: ^ui.Context, key: u64, size: f32, color: ui.Packed_Color) {
		te, idx := text_extra_at(ctx, key)
		testing.expect(t, idx >= 0 && te != nil, "text node declared")
		if te == nil { return }
		testing.expectf(t, text_px(te) == ui.Px(size), "role size %.2f vs %.2f", f32(text_px(te)), size)
		testing.expect(t, te.color == color, "role color")
		testing.expect(t, te.style == i32(theme_dark().fonts.body), "role font")
	}
	check(t, &ctx, TXT_ROLE_TITLE, dark.text.title, dark.colors.on_surface)
	check(t, &ctx, TXT_ROLE_BODY, dark.text.body, dark.colors.on_surface)
	check(t, &ctx, TXT_ROLE_SMALL, dark.text.small, dark.colors.on_surface)
	check(t, &ctx, TXT_ROLE_CAPTION, dark.text.caption, dark.colors.on_surface_dim)
	check(t, &ctx, TXT_ROLE_FIELD, dark.text.field, dark.colors.on_surface)
	check(t, &ctx, TXT_ROLE_DIRECT, dark.text.small, dark.colors.on_surface)
}

@(test)
test_text_scope_overrides_and_explicit_priority :: proc(t: ^testing.T) {
	ctx := scope_ctx()
	defer ui.destroy_context(&ctx)
	th := theme_dark()
	th.fonts.body = txt.Font_Id(7)
	th.text.title = 30
	th.text.body = 19
	th.text.caption = 11
	th.colors.on_surface = ui.pack_srgb8(21, 22, 23, 255)
	th.colors.on_surface_dim = ui.pack_srgb8(24, 25, 26, 255)
	th.colors.selection = ui.pack_srgb8(27, 28, 29, 255)
	th.colors.on_selection = ui.pack_srgb8(30, 31, 32, 255)
	scope_text := ui.pack_srgb8(41, 42, 43, 255)
	scope_sel := ui.pack_srgb8(44, 45, 46, 255)
	scope_sel_text := ui.pack_srgb8(47, 48, 49, 255)
	explicit_text := ui.pack_srgb8(51, 52, 53, 255)
	explicit_sel := ui.pack_srgb8(54, 55, 56, 255)
	explicit_sel_text := ui.pack_srgb8(57, 58, 59, 255)

	ui.begin_frame(&ctx, {400, 400}, 1, 0)
	ui.column(&ctx, ui.Options{width = ui.sizing_fixed(400), height = ui.sizing_fixed(400)})
	if theme_scope(&ctx, &th) {
		if text_size_scope(&ctx, ui.Px(23)) {
			if text_color_scope(&ctx, scope_text) {
				if text_font_scope(&ctx, txt.Font_Id(8)) {
					if selection_color_scope(&ctx, scope_sel) {
						if selection_text_color_scope(&ctx, scope_sel_text) {
							text_title(&ctx, "Scoped", {key = TXT_SCOPE_KEY})
						}
					}
				}
			}
		}
		text_title(&ctx, "Themed", {key = TXT_THEME_KEY})
		text_caption(&ctx, "Caption", {key = TXT_CAPTION_KEY})
		text_body(&ctx, "Explicit", {
			key = TXT_EXPLICIT_KEY,
			font_size = ui.Px(16),
			text_color = explicit_text,
			font = txt.Font_Id(9),
			selection_color = explicit_sel,
			selection_text_color = explicit_sel_text,
		})
	}
	if text_size_scope(&ctx, ui.Px(25)) {
		if theme_scope(&ctx, &th) {
			text_title(&ctx, "Nested", {key = TXT_NESTED_KEY})
		}
	}
	ui.end(&ctx)
	testing.expect(t, ui.end_frame(&ctx) == .None, "frame ok")

	scoped, _ := text_extra_at(&ctx, TXT_SCOPE_KEY)
	if testing.expect(t, scoped != nil, "scoped text declared") {
		testing.expect(t, text_px(scoped) == ui.Px(23), "property size scope wins")
		testing.expect(t, scoped.color == scope_text, "property color scope wins")
		testing.expect(t, scoped.style == i32(8), "property font scope wins")
		testing.expect(t, scoped.sel_color == scope_sel, "selection scope wins")
		testing.expect(t, scoped.sel_text_color == scope_sel_text, "selection text scope wins")
	}
	themed, _ := text_extra_at(&ctx, TXT_THEME_KEY)
	if testing.expect(t, themed != nil, "themed text declared") {
		testing.expect(t, text_px(themed) == ui.dp(&ctx, 30), "theme role size")
		testing.expect(t, themed.color == th.colors.on_surface, "theme role color")
		testing.expect(t, themed.style == i32(7), "theme font")
		testing.expect(t, themed.sel_color == th.colors.selection, "theme selection")
		testing.expect(t, themed.sel_text_color == th.colors.on_selection, "theme selection text")
	}
	caption, _ := text_extra_at(&ctx, TXT_CAPTION_KEY)
	if testing.expect(t, caption != nil, "caption declared") {
		testing.expect(t, caption.color == th.colors.on_surface_dim, "theme caption dim color")
		testing.expect(t, text_px(caption) == ui.dp(&ctx, 11), "theme caption size")
	}
	explicit, _ := text_extra_at(&ctx, TXT_EXPLICIT_KEY)
	if testing.expect(t, explicit != nil, "explicit text declared") {
		testing.expect(t, text_px(explicit) == ui.Px(16), "explicit size beats theme/scope")
		testing.expect(t, explicit.color == explicit_text, "explicit color beats theme/scope")
		testing.expect(t, explicit.style == i32(9), "explicit font beats theme/scope")
		testing.expect(t, explicit.sel_color == explicit_sel, "explicit selection color")
		testing.expect(t, explicit.sel_text_color == explicit_sel_text, "explicit selection text color")
	}
	nested, _ := text_extra_at(&ctx, TXT_NESTED_KEY)
	if testing.expect(t, nested != nil, "nested text declared") {
		testing.expect(t, text_px(nested) == ui.Px(25), "property scope outside theme still wins")
		testing.expect(t, nested.color == th.colors.on_surface, "theme color still applies")
	}
}

@(test)
test_text_options_passthrough :: proc(t: ^testing.T) {
	ctx := scope_ctx()
	defer ui.destroy_context(&ctx)
	th := theme_dark()
	span_col := ui.pack_srgb8(61, 62, 63, 255)
	sel_override := ui.pack_srgb8(71, 72, 73, 255)
	sel_text_override := ui.pack_srgb8(74, 75, 76, 255)
	spans := []ui.Text_Span{{start = 0, end = 2, color = span_col}}

	ui.begin_frame(&ctx, {400, 300}, 1, 0)
	ui.column(&ctx, ui.Options{width = ui.sizing_fixed(400), height = ui.sizing_fixed(300)})
	if theme_scope(&ctx, &th) {
		text_body(&ctx, "alpha beta gamma", {
			key = TXT_PASS_KEY,
			width = ui.sizing_fixed(80),
			height = ui.sizing_fit(),
			wrap = .Word,
			max_lines = 1,
			ellipsize = true,
			text_align = ui.Align2{x = .End, y = .Start},
			underline = true,
			letter_spacing = 1.5,
			line_height = ui.Px(24),
			hinting = .Off,
			spans = spans,
			selection_color = sel_override,
			selection_text_color = sel_text_override,
			sem = ui.Sem_Opts{role = .Label, label = "pass"},
		})
		ui.text_set_selection(&ctx, TXT_PASS_KEY, 0, 2)
		text_small(&ctx, "unselectable", {key = TXT_NOSEL_KEY, no_select = true})
	}
	ui.end(&ctx)
	testing.expect(t, ui.end_frame(&ctx) == .None, "frame ok")

	tt := ui.cur_tree(&ctx)
	te, idx := text_extra_at(&ctx, TXT_PASS_KEY)
	if testing.expect(t, te != nil && idx >= 0, "passthrough text declared") {
		testing.expect(t, te.wrap_mode == .Word, "wrap forwarded")
		testing.expect(t, te.max_lines == 1, "max_lines forwarded")
		testing.expect(t, ui.node_flag(&tt.nodes[idx], .Ellipsize), "ellipsize flag forwarded")
		testing.expect(t, te.spans_cnt == 1, "spans forwarded")
		if te.spans_cnt == 1 && int(te.spans_idx) >= 0 {
			sp := tt.text_spans[te.spans_idx]
			testing.expect(t, sp.color == span_col && sp.start == 0 && sp.end == 2, "span copied")
		}
		style := ui.text_style_of(tt, te)
		testing.expect(t, style.underline, "underline forwarded")
		testing.expect(t, style.letter_spacing == 1.5, "letter spacing forwarded")
		testing.expect(t, style.line_height == ui.Px(24), "line height forwarded")
		testing.expect(t, style.hinting == .Off, "hinting forwarded")
		testing.expect(t, style.text_align == ui.Align2{x = .End, y = .Start}, "align forwarded")
		testing.expect(t, te.sel_color == sel_override, "explicit selection color forwarded")
		testing.expect(t, te.sel_text_color == sel_text_override, "explicit selection text forwarded")
		testing.expect(t, te.sel_lo == 0 && te.sel_hi == 2, "selection state applies")
	}
	_, idx2 := text_extra_at(&ctx, TXT_NOSEL_KEY)
	if testing.expect(t, idx2 >= 0, "no-select text declared") {
		testing.expect(t, ui.node_flag(&tt.nodes[idx2], .No_Select), "no_select forwarded")
	}
	// The semantic option forwards too.
	found_sem := false
	for e in ui.sem_entries(&ctx) {
		if e.key == TXT_PASS_KEY {
			found_sem = true
			testing.expect(t, e.role == .Label, "semantic role forwarded")
		}
	}
	testing.expect(t, found_sem, "semantic entry emitted")
}
