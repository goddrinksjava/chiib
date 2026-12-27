package widgets

// Splitter sash (plan §2.8, pulled forward to slice 4).
//
// Contract (the #1 splitter bug designed out): `offset` is SIGNED
// CUMULATIVE TRAVEL SINCE PRESS in physical px (+ right/down, - left/up),
// never per-frame deltas. The app latches its pane's base on
// `started` and applies `base + offset` (or `base - offset` for a pane
// on the negative side of the sash). Physical px (§1 units rule); slop
// is included in offset (origin = press point). The divider is a 1 px
// physical hairline; the grab region is widened around the previous
// frame's line rect via signal_in and takes no layout width of its own.

import ui "chiib:ui"

Sash_State :: struct {
	active: bool,
}

Sash_Opts :: struct {
	key:      u64,
	vertical: bool, // true: vertical bar, drags horizontally (typical splitter)
	bar_w:    ui.Px, // drawn hairline thickness (physical px; layout width)
	grab:     ui.Px, // extra grab width each side (physical px; 0 = bar only)
	bg:       ui.Packed_Color, // bar color
	hot_bg:   ui.Packed_Color, // hover/drag color
	length:   ui.Sizing, // along-bar dimension (Fixed usually)
}

// Sash_Result is one frame's answer: `offset` is the signed cumulative
// travel since press in physical px (0 when idle); `changed` is true
// when this frame reports nonzero travel; `started`/`ended` mark the
// press and release edges; `hovering` includes an active drag.
Sash_Result :: struct {
	changed:  bool,
	offset:   ui.Px,
	started:  bool,
	ended:    bool,
	hovering: bool,
}

// sash_style_themed returns the splitter defaults for theme at the
// context's display scale (callers override key/vertical/length).
sash_style_themed :: proc(ctx: ^ui.Context, theme: ^Theme) -> Sash_Opts {
	c := theme.colors
	return Sash_Opts{
		bar_w = 1,
		grab = ui.dp(ctx, 4),
		bg = c.border,
		hot_bg = c.accent,
		length = ui.sizing_fill(1),
	}
}

// sash_style_default returns the splitter defaults at the context's
// display scale (callers override key/vertical/length).
sash_style_default :: proc(ctx: ^ui.Context) -> Sash_Opts {
	theme := current_theme_ptr(ctx)
	st := sash_style_themed(ctx, theme)
	apply_scope_overrides(ctx, bg = &st.bg, border = &st.bg, border_w = &st.bar_w)
	return st
}

// sash declares the splitter handle. It returns the signed cumulative
// travel since the press in physical px (+ right/down, - left/up); the
// caller latches its pane base on `started` and applies base +/- offset.
sash :: proc(ctx: ^ui.Context, opts: Sash_Opts, st: ^Sash_State, loc := #caller_location) -> Sash_Result {
	assert(opts.key != 0, "sash requires a key")
	bar := opts.bar_w
	if bar < 0 { bar = 0 }
	grab := opts.grab
	if grab < 0 { grab = 0 }

	// the grab: previous frame's hairline rect widened along the drag axis
	sig: ui.Signal
	if r, ok := ui.last_rect(ctx, opts.key); ok {
		reg := r
		if opts.vertical {
			reg.x -= grab
			reg.w += 2 * grab
		} else {
			reg.y -= grab
			reg.h += 2 * grab
		}
		sig = ui.signal_in(ctx, opts.key, reg)
	} else {
		sig = ui.signal(ctx, opts.key)
	}
	started := ctx.press_this_frame && ctx.claimant_key == opts.key && ctx.claimant_button == .Left

	if sig.dragging && !st.active {
		st.active = true
	}
	if sig.dragging {
		ui.drag_consume(ctx, opts.key)
	}
	travel: ui.Px = 0
	if st.active {
		if opts.vertical {
			travel = sig.offset.x
		} else {
			travel = sig.offset.y
		}
		if !sig.dragging {
			st.active = false
		}
	}
	ended := sig.released && ctx.claimant_button == .Left
	hovering := sig.hovering || st.active
	changed := travel != 0

	// cursor while hot/dragging
	if hovering {
		ui.cursor_request(ctx, opts.vertical ? .Resize_EW : .Resize_NS)
	}

	bg := opts.bg
	if hovering { bg = opts.hot_bg }

	sash_node: i32
	if opts.vertical {
		sash_node = ui.box(ctx, ui.Options{
			key = opts.key,
			width = ui.sizing_fixed(bar), height = opts.length,
			bg = bg, layer = .Raised,
			clickable = true, hit = .Auto,
			sem = ui.Sem_Opts{role = .Slider, label = "Splitter"},
		})
	} else {
		sash_node = ui.box(ctx, ui.Options{
			key = opts.key,
			width = opts.length, height = ui.sizing_fixed(bar),
			bg = bg, layer = .Raised,
			clickable = true, hit = .Auto,
			sem = ui.Sem_Opts{role = .Slider, label = "Splitter"},
		})
	}
	ui.debug_name_static(ctx, "sash", sash_node, loc)
	return Sash_Result{changed = changed, offset = travel, started = started, ended = ended, hovering = hovering}
}
