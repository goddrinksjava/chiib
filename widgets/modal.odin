package widgets

// The modal: a scrim + dialog card over the whole window. Both are
// anchored floats on
// the host container: the scrim is window-sized and takes presses
// (nothing beneath is reached — central claimant resolution makes
// it win), the card floats centered-ish above it. Apps wrap
// pre-modal UI in ui.push_inert(ctx, st.open) when they want
// background input suppressed; modal remembers/restores focus at
// finalize (opt-in conditional restore; no automatic return elsewhere).
//
// Usage (inside a keyed host container):
//   if widgets.modal_begin(ctx, KEY, &st, style) {
//       ... declare dialog contents ...
//       outcome := widgets.modal_end(ctx, KEY)
//       if outcome == .Dismissed { st.open = false; widgets.modal_close(...) }
//   }
// An open-edge (was_open false->true) remembers the invoker focus.
// Escape is taken at the popup tier before contents.

import "base:runtime"
import ui "chiib:ui"

// Modal_State is app-owned: pass the same state while the modal lives.
Modal_State :: struct {
	open:     bool,
	invoker:  u64, // focus remembered at open (0 = none remembered)
	was_open: bool,
}

// Modal_Style is the dialog's look (physical Px lengths, packed colors).
Modal_Style :: struct {
	scrim:       ui.Packed_Color,
	body_bg:     ui.Packed_Color,
	body_border: ui.Packed_Color,
	border_w:    ui.Px,
	body_radius: ui.Px,
	card_w:      ui.Px,
	pad:         ui.Inset,
	shadow:      ui.Packed_Color,
	shadow_blur:   ui.Px,
	shadow_dy:     ui.Px,
	backdrop_blur: ui.Px,
	backdrop_noise: f32,
}

modal_style_themed :: proc(ctx: ^ui.Context, theme: ^Theme) -> Modal_Style {
	c := theme.colors
	sh_col, sh_blur, sh_dy := popup_shadow(ctx, theme)
	body_bg, blur_px := overlay_surface_style(ctx, theme, c.surface_raised)
	return Modal_Style{
		scrim = ui.pack_srgb8(0, 0, 0, 128),
		body_bg = body_bg,
		body_border = c.border_raised,
		border_w = ui.dp(ctx, theme.shapes.border_w),
		body_radius = ui.dp(ctx, theme.shapes.radius_l),
		card_w = ui.dp(ctx, 380),
		pad = ui.dp_inset(ctx, 14, 14, 14, 14),
		shadow = sh_col,
		shadow_blur = sh_blur,
		shadow_dy = sh_dy,
		backdrop_blur = blur_px,
		backdrop_noise = overlay_surface_noise(theme),
	}
}

modal_style_default :: proc(ctx: ^ui.Context) -> Modal_Style {
	theme := current_theme_ptr(ctx)
	st := modal_style_themed(ctx, theme)
	apply_scope_overrides(ctx, bg = &st.body_bg, border = &st.body_border, border_w = &st.border_w, radius = &st.body_radius)
	return st
}

// popup_host_key returns the nearest keyed ancestor container in the open
// stack, or 0 when no open ancestor is keyed (floats then anchor to the
// viewport rect).
@(private = "package")
popup_host_key :: proc(ctx: ^ui.Context) -> u64 {
	t := ui.cur_tree(ctx)
	for i := len(ctx.open) - 1; i >= 0; i -= 1 {
		k := t.nodes[ctx.open[i]].key
		if k != 0 { return k }
	}
	return 0
}

// modal_host_key returns the key floats anchor to: the innermost
// open container's key (0 when anonymous/absent — callers must
// declare the modal inside a keyed host, as the bench does).
modal_host_key :: proc(ctx: ^ui.Context) -> u64 {
	return popup_host_key(ctx)
}

// modal_begin declares scrim + card while `st.open`. Returns true
// while open (declare contents, then modal_end).
modal_begin :: proc(ctx: ^ui.Context, key: u64, st: ^Modal_State, style: Modal_Style = {}, loc := #caller_location) -> bool {
	assert(key != 0, "modal requires a key")
	if !st.open {
		if st.was_open {
			st.was_open = false
		}
		return false
	}
	sty := merge_style(style, modal_style_default(ctx))
	if !st.was_open {
		st.invoker = ui.focus_remember(ctx)
	}
	st.was_open = true

	host := modal_host_key(ctx)
	ww, wh := ctx.avail.x, ctx.avail.y
	// scrim: window-sized float over the host (or viewport), takes presses
	ui.box(ctx, ui.Options{
		key = ui.key_from(key, "scrim"),
		width = ui.sizing_fixed(ww), height = ui.sizing_fixed(wh),
		bg = sty.scrim,
		layer = .Modal,
		clickable = true, hit = .Stop,
		float = ui.Float_Spec{anchor = host, viewport = host == 0, at = .TopLeft},
	})
	// card: fixed-width float, horizontally centered, ~30% down
	card_w := sty.card_w
	max_w := ww - ui.dp(ctx, 24)
	if max_w < ui.dp(ctx, 160) { max_w = ui.dp(ctx, 160) }
	if card_w > max_w { card_w = max_w }
	card_dx := (ww - card_w) * 0.5
	if card_dx < 0 { card_dx = 0 }
	modal_node := ui.column(ctx, ui.Options{
		key = key,
		width = ui.sizing_fixed(card_w), height = ui.sizing_fit(),
		bg = overlay_blur_active(sty.body_bg, sty.backdrop_blur) ? 0 : sty.body_bg,
		border = sty.body_border, border_w = sty.border_w,
		radius = sty.body_radius,
		clip = .Local,
		shadow = sty.shadow, shadow_blur = sty.shadow_blur,
		shadow_dy = sty.shadow_dy,
		layer = .Modal, z = 1,
		clickable = true, hit = .Stop,
		pad = sty.pad,
		float = ui.Float_Spec{anchor = host, viewport = host == 0, at = .TopLeft, dx = card_dx, dy = wh * 0.3, keep_inside = true},
		sem = ui.Sem_Opts{role = .Dialog, states = {.Modal}},
	})
	apply_overlay_backdrop(ctx, modal_node, sty.body_bg, sty.backdrop_blur, sty.backdrop_noise)
	ui.debug_name_static(ctx, "modal", modal_node, loc)
	return true
}

Modal_Outcome :: enum u8 { Open, Dismissed }

// modal_end closes the card declaration. Dismissed = scrim click
// (press and release in place, not a bare press) or Escape taken this frame.
modal_end :: proc(ctx: ^ui.Context, key: u64) -> Modal_Outcome {
	ui.end(ctx) // card
	if ui.key_take(ctx, .Escape, 0, 0) || ui.signal(ctx, ui.key_from(key, "scrim")).left_clicked {
		return .Dismissed
	}
	return .Open
}

// modal_scope declares the modal while open and closes it at block exit,
// writing the outcome through `out` (leave nil to ignore). Usage:
//   outcome: Modal_Outcome
//   if modal_scope(ctx, KEY, &st, &outcome) { ...contents... }
//   if outcome == .Dismissed { modal_close(ctx, KEY, &st) }
@(deferred_in_out=modal_scope_end)
modal_scope :: proc(ctx: ^ui.Context, key: u64, st: ^Modal_State, out: ^Modal_Outcome = nil, style: Modal_Style = {}, loc := #caller_location) -> bool {
	if !modal_begin(ctx, key, st, style, loc) { return false }
	return true
}

modal_scope_end :: proc(
	ctx: ^ui.Context,
	key: u64,
	_: ^Modal_State,
	out: ^Modal_Outcome,
	_: Modal_Style,
	_: runtime.Source_Code_Location,
	open: bool,
) {
	if open {
		res := modal_end(ctx, key)
		if out != nil { out^ = res }
	}
}

// modal_close finalizes a closing modal: conditionally restores focus
// to the remembered invoker when focus is empty or still inside the
// dialog (deliberate navigation wins).
modal_close :: proc(ctx: ^ui.Context, key: u64, st: ^Modal_State) {
	if st.was_open {
		ui.focus_restore_subtree(ctx, key, st.invoker)
	}
	st.open = false
	st.was_open = false
}
