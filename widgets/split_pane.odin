package widgets

// Resizable and smoothly collapsible split-pane container wrapping widgets.sash.

import ui "chiib:ui"

// Split_Axis selects whether panes sit side-by-side or stacked vertically.
Split_Axis :: enum u8 {
	Horizontal, // left | right (vertical sash)
	Vertical,   // top / bottom (horizontal sash)
}

// Split_State holds persistent sizing, collapse state, and sash drag state.
Split_State :: struct {
	size:         ui.Px,
	base_size:    ui.Px,
	ratio:        f32,
	open:         bool,
	sash:         Sash_State,
	axis:         Split_Axis,
	min_a:        ui.Px,
	min_b:        ui.Px,
	active_key:   u64,
	second_shown: bool,
}

// Split_Style configures the split sash appearance. Lengths are physical Px.
Split_Style :: struct {
	bar_w:        ui.Px,
	grab:         ui.Px,
	bg:           ui.Packed_Color,
	hot_bg:       ui.Packed_Color,
	half_life_ms: f32,
}

// split_style_themed returns a split style derived from `theme`.
split_style_themed :: proc(ctx: ^ui.Context, theme: ^Theme) -> Split_Style {
	c := theme.colors
	return Split_Style{
		bar_w        = max(ui.dp(ctx, theme.shapes.border_w), 1),
		grab         = ui.dp(ctx, 4),
		bg           = c.border,
		hot_bg       = c.accent,
		half_life_ms = 65,
	}
}

// split_style_default resolves a split style from active theme/scopes.
split_style_default :: proc(ctx: ^ui.Context) -> Split_Style {
	theme := current_theme_ptr(ctx)
	st := split_style_themed(ctx, theme)
	apply_scope_overrides(ctx, bg = &st.bg, border = &st.bg, border_w = &st.bar_w)
	return st
}

// split_begin opens the split container and the primary pane. Follow with
// primary content, split_second, secondary content (when true), and split_end.
split_begin :: proc(
	ctx: ^ui.Context,
	key: u64,
	axis: Split_Axis,
	st: ^Split_State,
	min_a: ui.Px,
	min_b: ui.Px,
	style: Split_Style = {},
	loc := #caller_location,
) {
	assert(key != 0, "split_begin requires a key")
	assert(st != nil, "split_begin requires state")
	sty := merge_style(style, split_style_default(ctx))
	st.axis = axis
	st.min_a = max(min_a, 0)
	st.min_b = max(min_b, 0)
	st.active_key = key

	avail: ui.Px = 0
	if pr, ok := ui.last_rect(ctx, key); ok {
		avail = axis == .Horizontal ? pr.w : pr.h
	}
	if st.size <= 0 {
		if st.ratio > 0 && avail > 0 {
			st.size = ui.Px(f32(avail) * clamp(st.ratio, 0.1, 0.9))
		} else {
			st.size = max(st.min_a, ui.dp(ctx, 240))
		}
	}

	target: f32 = st.open ? 1.0 : 0.0
	k := ui.anim(ctx, ui.key_from(key, "open"), target, sty.half_life_ms, 0.005)
	if k != target { ui.wake_next_frame(ctx) }
	st.second_shown = st.open || k > 0

	outer_opts := ui.Options{
		key = key,
		width = ui.sizing_fill(1),
		height = ui.sizing_fill(1),
		clip = .Local,
	}
	if axis == .Horizontal {
		ui.row(ctx, outer_opts)
	} else {
		ui.column(ctx, outer_opts)
	}
	ui.debug_name_static(ctx, "split", loc = loc)

	// Primary pane takes remaining fill space.
	ui.column(ctx, ui.Options{
		width = ui.sizing_fill(1),
		height = ui.sizing_fill(1),
		clip = .Local,
	})
}

// split_second closes the primary pane, emits the resizable sash when the
// secondary pane is visible, and opens the secondary pane. Returns false when
// the secondary pane is fully collapsed (skip secondary content and still call
// split_end).
split_second :: proc(
	ctx: ^ui.Context,
	key: u64,
	st: ^Split_State,
	style: Split_Style = {},
) -> bool {
	ui.end(ctx) // primary pane
	if !st.second_shown { return false }

	sty := merge_style(style, split_style_default(ctx))

	target: f32 = st.open ? 1.0 : 0.0
	k := ui.anim(ctx, ui.key_from(key, "open"), target, sty.half_life_ms, 0.005)
	if k != target { ui.wake_next_frame(ctx) }

	sopts := Sash_Opts{
		key = ui.key_from(key, "sash"),
		vertical = st.axis == .Horizontal,
		bar_w = sty.bar_w,
		grab = sty.grab,
		bg = sty.bg,
		hot_bg = sty.hot_bg,
		length = ui.sizing_fill(1),
	}
	sres := sash(ctx, sopts, &st.sash)
	if sres.started {
		st.base_size = st.size
	}
	if sres.changed {
		avail: ui.Px = 0
		if pr, ok := ui.last_rect(ctx, key); ok {
			avail = st.axis == .Horizontal ? pr.w : pr.h
		}
		// Secondary pane sits on the positive side of the sash, so dragging
		// right/down shrinks it and left/up grows it.
		next := st.base_size - sres.offset
		max_b := avail > 0 ? max(avail - st.min_a - sty.bar_w, st.min_b) : max(next, st.min_b)
		st.size = clamp(next, st.min_b, max_b)
		if avail > 0 {
			st.ratio = f32(st.size) / f32(avail)
		}
	}

	shown_sz := ui.Px(f32(st.size) * k)
	if st.axis == .Horizontal {
		ui.column(ctx, ui.Options{
			width = ui.sizing_fixed(shown_sz),
			height = ui.sizing_fill(1),
			clip = .Local,
		})
	} else {
		ui.column(ctx, ui.Options{
			width = ui.sizing_fill(1),
			height = ui.sizing_fixed(shown_sz),
			clip = .Local,
		})
	}
	return true
}

// split_end closes the split container (and secondary pane when shown).
split_end :: proc(ctx: ^ui.Context, st: ^Split_State = nil) {
	if st == nil || st.second_shown {
		ui.end(ctx) // secondary pane
	}
	ui.end(ctx) // outer container
}
