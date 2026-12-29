package widgets

// Transient frosted-glass toast notification queue (exact TTL wakeup via
// ui.wake, zero polling) and inline dismissible banner.

import ui "chiib:ui"
import t "chiib:text"

// Toast_Tone selects the semantic accent color for a toast or banner.
Toast_Tone :: enum u8 {
	Info,
	Ok,
	Warn,
	Error,
}

// Toast_Item is one notification entry in a Toast_Queue.
Toast_Item :: struct {
	id:           u64,
	title:        string,
	body:         string,
	action_label: string,
	tone:         Toast_Tone,
	created_ms:   i64,
	ttl_ms:       i64,
	closing:      bool,
}

// Toast_Queue holds active notifications. App-owned; free with toast_queue_destroy.
Toast_Queue :: struct {
	items:   [dynamic]Toast_Item,
	next_id: u64,
}

// Toast_Style configures toast and banner appearance. Lengths are physical Px.
Toast_Style :: struct {
	body_bg:       ui.Packed_Color,
	body_border:   ui.Packed_Color,
	border_w:      ui.Px,
	radius:        ui.Px,
	width:         ui.Px,
	pad:           ui.Inset,
	gap:           ui.Px,
	margin:        ui.Px,
	title_color:   ui.Packed_Color,
	body_color:    ui.Packed_Color,
	tone_info:     ui.Packed_Color,
	tone_ok:       ui.Packed_Color,
	tone_warn:     ui.Packed_Color,
	tone_error:    ui.Packed_Color,
	shadow:        ui.Packed_Color,
	shadow_blur:   ui.Px,
	shadow_dy:     ui.Px,
	backdrop_blur: ui.Px,
	backdrop_noise: f32,
	font:          t.Font_Id,
	font_size:     ui.Px,
	body_size:     ui.Px,
	half_life_ms:  f32,
}

// toast_style_themed returns a toast style derived from `theme`, scaled for `ctx`.
toast_style_themed :: proc(ctx: ^ui.Context, theme: ^Theme) -> Toast_Style {
	c := theme.colors
	sh_col, sh_blur, sh_dy := popup_shadow(ctx, theme)
	body_bg, blur_px := overlay_surface_style(ctx, theme, c.surface_raised)
	return Toast_Style{
		body_bg       = body_bg,
		body_border   = c.border_raised,
		border_w      = ui.dp(ctx, theme.shapes.border_w),
		radius        = ui.dp(ctx, theme.shapes.radius_l),
		width         = ui.dp(ctx, 300),
		pad           = ui.dp_inset(ctx, 12, 10, 12, 10),
		gap           = ui.dp(ctx, 8),
		margin        = ui.dp(ctx, 14),
		title_color   = c.on_surface,
		body_color    = c.on_surface_dim,
		tone_info     = c.info,
		tone_ok       = c.ok,
		tone_warn     = c.warn,
		tone_error    = c.error,
		shadow        = sh_col,
		shadow_blur   = sh_blur,
		shadow_dy     = sh_dy,
		backdrop_blur = blur_px,
		backdrop_noise = overlay_surface_noise(theme),
		font          = theme.fonts.body,
		font_size     = ui.dp(ctx, theme.text.body),
		body_size     = ui.dp(ctx, theme.text.caption),
		half_life_ms  = 1000.0 / 70.0,
	}
}

// toast_style_default resolves a toast style from active theme/scopes.
toast_style_default :: proc(ctx: ^ui.Context) -> Toast_Style {
	theme := current_theme_ptr(ctx)
	st := toast_style_themed(ctx, theme)
	st.font = resolve_text_font(ctx, 0, theme)
	st.font_size = resolve_font_size(ctx, 0, theme, st.font_size)
	apply_scope_overrides(ctx, text_color = &st.title_color, bg = &st.body_bg, border = &st.body_border, border_w = &st.border_w, radius = &st.radius)
	return st
}

@(private = "file")
toast_tone_color :: proc(sty: ^Toast_Style, tone: Toast_Tone) -> ui.Packed_Color {
	switch tone {
	case .Info:  return sty.tone_info
	case .Ok:    return sty.tone_ok
	case .Warn:  return sty.tone_warn
	case .Error: return sty.tone_error
	}
	return sty.tone_info
}

// toast_push enqueues a notification with time-to-live `ttl_ms` (<= 0 stays
// open until dismissed) and returns its assigned id.
toast_push :: proc(
	q: ^Toast_Queue,
	now_ms: i64,
	title: string,
	body := "",
	tone: Toast_Tone = .Info,
	ttl_ms: i64 = 4000,
	action_label := "",
) -> u64 {
	q.next_id += 1
	id := q.next_id
	append(&q.items, Toast_Item{
		id           = id,
		title        = title,
		body         = body,
		action_label = action_label,
		tone         = tone,
		created_ms   = now_ms,
		ttl_ms       = ttl_ms,
	})
	return id
}

// toast_dismiss marks a queued toast for animated dismissal.
toast_dismiss :: proc(q: ^Toast_Queue, id: u64) {
	for &it in q.items {
		if it.id == id {
			it.closing = true
			return
		}
	}
}

// toast_queue_destroy releases storage owned by `q`.
toast_queue_destroy :: proc(q: ^Toast_Queue) {
	delete(q.items)
}

// toasts renders active notifications anchored at the bottom-right corner
// of `anchor_host` with exact ui.wake expiry scheduling (zero polling).
// Returns the toast id whose action button was clicked, or 0.
toasts :: proc(
	ctx: ^ui.Context,
	key: u64,
	q: ^Toast_Queue,
	anchor_host: u64,
	style: Toast_Style = {},
) -> (action_id: u64) {
	assert(key != 0, "toasts requires a key")
	if q == nil || len(q.items) == 0 { return 0 }
	sty := merge_style(style, toast_style_default(ctx))

	// Step expiry and compute earliest future wakeup deadline.
	next_expiry: i64 = -1
	for &it in q.items {
		if !it.closing && it.ttl_ms > 0 {
			exp := it.created_ms + it.ttl_ms
			if ctx.now_ms >= exp {
				it.closing = true
			} else if next_expiry < 0 || exp < next_expiry {
				next_expiry = exp
			}
		}
	}
	if next_expiry >= 0 {
		ui.wake(ctx, next_expiry)
	}

	ui.column(ctx, ui.Options{
		key = key,
		width = ui.sizing_fixed(sty.width),
		height = ui.sizing_fit(),
		gap = sty.gap,
		layer = .Toast,
		hit = .Pass,
		float = ui.Float_Spec{
			anchor = anchor_host,
			at = .BottomRight,
			dx = sty.margin,
			dy = sty.margin,
			keep_inside = true,
		},
	})

	i := 0
	for i < len(q.items) {
		it := &q.items[i]
		tk := ui.key_from_i(key, "toast", it.id)
		target: f32 = it.closing ? 0.0 : 1.0
		k := ui.anim_from(ctx, tk, 0.0, target, sty.half_life_ms, 0.005)
		if k != target { ui.wake_next_frame(ctx) }
		if it.closing && k == 0 {
			ordered_remove(&q.items, i)
			continue
		}
		accent := toast_tone_color(&sty, it.tone)
		blur_k := sty.backdrop_blur * ui.Px(k)
		ui.push_alpha(ctx, k)
		card := ui.row(ctx, ui.Options{
			key = tk,
			width = ui.sizing_fill(1),
			height = ui.sizing_fit(),
			bg = overlay_blur_active(sty.body_bg, blur_k) ? 0 : sty.body_bg,
			border = sty.body_border,
			border_w = sty.border_w,
			radius = sty.radius,
			shadow = sty.shadow,
			shadow_blur = sty.shadow_blur,
			shadow_dy = sty.shadow_dy,
			squish = 0.1 * (1 - k),
			squish_at = .BottomRight,
			clip = .Local,
			cross = .Stretch,
			layer = .Toast,
		})
		apply_overlay_backdrop(ctx, card, sty.body_bg, blur_k, sty.backdrop_noise * k)

		// Left semantic tone strip.
		ui.box(ctx, ui.Options{
			width = ui.sizing_fixed(ui.dp(ctx, 3)),
			height = ui.sizing_fill(1),
			bg = accent,
			hit = .Ignore,
		})

		ui.column(ctx, ui.Options{
			width = ui.sizing_fill(1),
			height = ui.sizing_fit(),
			pad = sty.pad,
			gap = ui.dp(ctx, 4),
		})
		ui.row(ctx, ui.Options{
			width = ui.sizing_fill(1),
			height = ui.sizing_fit(),
			gap = ui.dp(ctx, 8),
			cross = .Center,
		})
		ui.label(ctx, it.title, ui.Options{
			font = sty.font,
			font_size = sty.font_size,
			text_color = sty.title_color,
			wrap = .Word,
			no_select = true,
			width = ui.sizing_fill(1),
			hit = .Ignore,
		})
		close_k := ui.key_from(tk, "close")
		csig := ui.signal(ctx, close_k)
		if csig.hovering { ui.cursor_request(ctx, .Hand) }
		if csig.left_clicked { it.closing = true }
		ui.row(ctx, ui.Options{
			key = close_k,
			width = ui.sizing_fixed(ui.dp(ctx, 18)),
			height = ui.sizing_fixed(ui.dp(ctx, 18)),
			radius = ui.dp(ctx, 4),
			justify = .Center,
			cross = .Center,
			clickable = true,
			sem = ui.Sem_Opts{role = .Button, label = "Dismiss"},
		})
		ui.label(ctx, "×", ui.Options{
			font = sty.font,
			font_size = sty.font_size,
			text_color = sty.body_color,
			wrap = .None,
			no_select = true,
			hit = .Ignore,
		})
		ui.end(ctx)
		ui.end(ctx) // header row

		if it.body != "" {
			ui.label(ctx, it.body, ui.Options{
				font = sty.font,
				font_size = sty.body_size,
				text_color = sty.body_color,
				wrap = .Word,
				no_select = true,
				hit = .Ignore,
			})
		}
		if it.action_label != "" {
			act_k := ui.key_from(tk, "action")
			asig := ui.signal(ctx, act_k)
			if asig.hovering { ui.cursor_request(ctx, .Hand) }
			if asig.left_clicked {
				action_id = it.id
				it.closing = true
			}
			ui.row(ctx, ui.Options{
				key = act_k,
				width = ui.sizing_fit(),
				height = ui.sizing_fit(),
				pad = ui.dp_inset(ctx, 0, 2, 0, 0),
				clickable = true,
				sem = ui.Sem_Opts{role = .Button, label = it.action_label},
			})
			ui.label(ctx, it.action_label, ui.Options{
				font = sty.font,
				font_size = sty.body_size,
				text_color = accent,
				wrap = .None,
				no_select = true,
				hit = .Ignore,
			})
			ui.end(ctx)
		}
		ui.end(ctx) // body col
		ui.end(ctx) // card
		ui.pop_alpha(ctx)
		i += 1
	}
	ui.end(ctx)
	return action_id
}

// banner renders an inline tonal status banner with an optional dismiss
// button. Returns true on the frame the dismiss button is clicked.
banner :: proc(
	ctx: ^ui.Context,
	key: u64,
	text: string,
	tone: Toast_Tone = .Info,
	dismissible := false,
	style: Toast_Style = {},
) -> (dismissed: bool) {
	assert(key != 0, "banner requires a key")
	sty := merge_style(style, toast_style_default(ctx))
	accent := toast_tone_color(&sty, tone)

	ui.row(ctx, ui.Options{
		key = key,
		width = ui.sizing_fill(1),
		height = ui.sizing_fit(),
		bg = with_alpha(accent, 28),
		border = with_alpha(accent, 96),
		border_w = sty.border_w,
		radius = ui.dp(ctx, 6),
		pad = ui.dp_inset(ctx, 12, 8, 12, 8),
		gap = ui.dp(ctx, 10),
		cross = .Center,
	})
	ui.label(ctx, text, ui.Options{
		font = sty.font,
		font_size = sty.body_size,
		text_color = sty.title_color,
		wrap = .Word,
		width = ui.sizing_fill(1),
		hit = .Ignore,
	})
	if dismissible {
		dk := ui.key_from(key, "dismiss")
		dsig := ui.signal(ctx, dk)
		if dsig.hovering { ui.cursor_request(ctx, .Hand) }
		if dsig.left_clicked { dismissed = true }
		ui.row(ctx, ui.Options{
			key = dk,
			width = ui.sizing_fixed(ui.dp(ctx, 18)),
			height = ui.sizing_fixed(ui.dp(ctx, 18)),
			justify = .Center,
			cross = .Center,
			clickable = true,
			sem = ui.Sem_Opts{role = .Button, label = "Dismiss banner"},
		})
		ui.label(ctx, "×", ui.Options{
			font = sty.font,
			font_size = sty.font_size,
			text_color = accent,
			wrap = .None,
			no_select = true,
			hit = .Ignore,
		})
		ui.end(ctx)
	}
	ui.end(ctx)
	return dismissed
}
