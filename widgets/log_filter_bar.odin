package widgets

// Structured log filter bar: severity toggle chips (Debug/Info/Warn/Error),
// single-select tag pills ([all] + caller tags), and case-insensitive search
// bound to Log_Filter_State (docs/design/plan-diagnostics-inspector.md §4.3).

import "core:log"
import ui "chiib:ui"
import t "chiib:text"

// Log_Filter_Opts configures tag pills and search visibility for log_filter_bar.
Log_Filter_Opts :: struct {
	tags:        []string, // caller-owned tag pills after [all]; empty = only [all]
	show_search: bool,
}

// Log_Filter_Bar_Style configures colors, typography, and spacing. Lengths are physical Px.
Log_Filter_Bar_Style :: struct {
	bg:           ui.Packed_Color,
	border:       ui.Packed_Color,
	border_w:     ui.Px,
	pad:          ui.Inset,
	gap:          ui.Px,
	chip_style:   Chip_Style,
	input_style:  Text_Input_Style,
	input_height: ui.Px,
	font:         t.Font_Id,
	font_size:    ui.Px,
}

// log_filter_bar_style_themed derives a Log_Filter_Bar_Style from `theme`, scaled for `ctx`.
log_filter_bar_style_themed :: proc(ctx: ^ui.Context, theme: ^Theme) -> Log_Filter_Bar_Style {
	c := theme.colors
	return Log_Filter_Bar_Style{
		bg           = c.surface,
		border       = c.border,
		border_w     = max(ui.dp(ctx, theme.shapes.border_w), 1),
		pad          = ui.dp_inset(ctx, 6, 6, 6, 6),
		gap          = ui.dp(ctx, 6),
		chip_style   = chip_style_themed(ctx, theme),
		input_style  = text_input_style_themed(ctx, theme),
		input_height = ui.dp(ctx, 26),
		font         = theme.fonts.body,
		font_size    = ui.dp(ctx, theme.text.caption),
	}
}

// log_filter_bar_style_default resolves a Log_Filter_Bar_Style from active theme/scopes.
log_filter_bar_style_default :: proc(ctx: ^ui.Context) -> Log_Filter_Bar_Style {
	theme := current_theme_ptr(ctx)
	return log_filter_bar_style_themed(ctx, theme)
}

// log_filter_bar renders severity chips, tag pills, and an optional search input
// bound to `filter`. Returns true on frames where any filter criterion changed.
log_filter_bar :: proc(
	ctx: ^ui.Context,
	key: u64,
	filter: ^Log_Filter_State,
	opts: Log_Filter_Opts = {show_search = true},
	style: Log_Filter_Bar_Style = {},
	loc := #caller_location,
) -> (changed: bool) {
	assert(key != 0, "log_filter_bar requires a key")
	assert(filter != nil, "log_filter_bar requires Log_Filter_State")
	sty := merge_style(style, log_filter_bar_style_default(ctx))

	ui.column(ctx, ui.Options{
		key      = key,
		width    = ui.sizing_fill(1),
		height   = ui.sizing_fit(),
		bg       = sty.bg,
		border   = sty.border,
		border_w = sty.border_w,
		pad      = sty.pad,
		gap      = sty.gap,
	})
	ui.debug_name_static(ctx, "log_filter_bar", loc = loc)

	// Wrapping chip row: severity toggles (with color dots) | tag pills.
	if ui.wrap_row_scope(ctx, ui.Options{
		width     = ui.sizing_fill(1),
		height    = ui.sizing_fit(),
		gap       = ui.dp(ctx, 4),
		gap_lines = ui.dp(ctx, 4),
		cross     = .Center,
	}) {
		theme := current_theme_ptr(ctx)
		Sev_Chip :: struct {
			id:    string,
			label: string,
			mask:  Log_Level_Mask,
			dot:   ui.Packed_Color,
		}
		sevs := [?]Sev_Chip{
			{"dbg", "Debug", {.Debug}, theme.colors.on_surface_faint},
			{"inf", "Info", {.Info}, theme.colors.info},
			{"wrn", "Warn", {.Warning}, theme.colors.warn},
			{"err", "Error", {.Error, .Fatal}, theme.colors.error},
		}
		for s in sevs {
			shown := (filter.hidden_levels & s.mask) == {}
			ck := ui.key_from(key, s.id)
			csig := ui.signal(ctx, ck)
			if csig.hovering { ui.cursor_request(ctx, .Hand) }
			cbg := shown ? with_alpha(s.dot, 28) : (csig.hovering ? with_alpha(theme.colors.on_surface, 14) : 0)
			cbdr := shown ? with_alpha(s.dot, 130) : theme.colors.border
			cfg := shown ? theme.colors.on_surface : theme.colors.on_surface_faint
			if ui.row_scope(ctx, ui.Options{
				key       = ck,
				width     = ui.sizing_fit(),
				height    = ui.sizing_fixed(ui.dp(ctx, 20)),
				pad       = ui.dp_inset(ctx, 6, 0, 6, 0),
				gap       = ui.dp(ctx, 4),
				bg        = cbg,
				border    = cbdr,
				border_w  = 1,
				radius    = ui.dp(ctx, 4),
				clickable = true,
				cross     = .Center,
				sem       = ui.Sem_Opts{role = .Button, label = s.label, states = shown ? {.Checked} : {}},
			}) {
				_ = ui.box(ctx, ui.Options{
					width  = ui.sizing_fixed(ui.dp(ctx, 5.5)),
					height = ui.sizing_fixed(ui.dp(ctx, 5.5)),
					bg     = shown ? s.dot : with_alpha(s.dot, 90),
					radius = ui.dp(ctx, 3),
					hit    = .Ignore,
				})
				_ = ui.label(ctx, s.label, ui.Options{
					font       = sty.font,
					font_size  = ui.dp(ctx, 10),
					text_color = cfg,
					wrap       = .None,
					no_select  = true,
					hit        = .Ignore,
				})
			}
			if csig.left_clicked || csig.activated {
				if shown {
					filter.hidden_levels |= s.mask
				} else {
					filter.hidden_levels &= ~s.mask
				}
				changed = true
			}
		}

		// Subtle divider separating severity toggles from source/package multi-select.
		_ = ui.box(ctx, ui.Options{
			width  = ui.sizing_fixed(1),
			height = ui.sizing_fixed(ui.dp(ctx, 14)),
			bg     = with_alpha(theme.colors.border_raised, 150),
			hit    = .Ignore,
		})

		// Collapsible, scrollable multi-select source/package picker.
		al := ui.frame_allocator(ctx)
		ms_opts := make([]Multi_Select_Option, len(opts.tags), al)
		for tg, idx in opts.tags {
			ms_opts[idx] = Multi_Select_Option{
				label = tg,
				color = log_tag_color(tg, theme),
			}
		}
		if multi_select(ctx, ui.key_from(key, "tags_ms"), &filter.tag_picker, ms_opts, &filter.tag_filters, Multi_Select_Opts{
			all_label   = "All sources",
			placeholder = "Filter sources…",
		}) {
			filter.tag_filter = ""
			changed = true
		}
	}

	if opts.show_search {
		ti_opts := text_input_default()
		ti_opts.placeholder = "Filter logs…"
		res := text_input(
			ctx,
			ui.key_from(key, "search"),
			ui.Options{width = ui.sizing_fill(1), height = ui.sizing_fixed(sty.input_height)},
			ti_opts,
			&filter.search,
			sty.input_style,
		)
		if res.changed {
			changed = true
		}
	}

	ui.end(ctx)
	if changed {
		filter.filter_gen += 1
	}
	return changed
}
