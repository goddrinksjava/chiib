package widgets

// Progress bar (determinate or indeterminate) and rotating circular spinner.
// Respects ctx.motion_scale: when motion_scale == 0, indeterminate progress
// and spinner render static indicators with zero wakeups.

import "core:fmt"
import "core:math"
import ui "chiib:ui"

// Progress_Style configures progress bars and spinners. Lengths are physical Px.
Progress_Style :: struct {
	height:     ui.Px,
	radius:     ui.Px,
	track_bg:   ui.Packed_Color,
	fill_bg:    ui.Packed_Color,
	stroke_w:   ui.Px,
	period_ms:  f32,
	spinner_sz: ui.Px,
}

// progress_style_themed returns a progress style derived from `theme`,
// scaled for `ctx`.
progress_style_themed :: proc(ctx: ^ui.Context, theme: ^Theme) -> Progress_Style {
	c := theme.colors
	h := ui.dp(ctx, 6)
	return Progress_Style{
		height     = h,
		radius     = h * 0.5,
		track_bg   = c.surface_hover,
		fill_bg    = c.accent,
		stroke_w   = ui.dp(ctx, 2.5),
		period_ms  = 1100,
		spinner_sz = ui.dp(ctx, 20),
	}
}

// progress_style_default resolves a progress style from active theme and
// style scopes.
progress_style_default :: proc(ctx: ^ui.Context) -> Progress_Style {
	theme := current_theme_ptr(ctx)
	st := progress_style_themed(ctx, theme)
	if v, ok := style_scope_background(ctx); ok { st.track_bg = v }
	return st
}

// progress declares a horizontal progress bar. Values in [0, 1] render a
// determinate fill; negative values switch to an indeterminate sliding bar
// that only wakes the loop when ctx.motion_scale > 0.
progress :: proc(ctx: ^ui.Context, key: u64, fraction: f32, style: Progress_Style = {}, loc := #caller_location) {
	assert(key != 0, "progress requires a key")
	sty := merge_style(style, progress_style_default(ctx))

	indeterminate := fraction < 0
	clamped := clamp(fraction, 0, 1)
	phase: f32 = 0.35
	if indeterminate && ui.effective_motion_scale(ctx) > 0 {
		period := max(sty.period_ms, 100)
		phase = f32(math.mod(f64(ctx.now_ms), f64(period)) / f64(period))
		ui.wake_next_frame(ctx)
	}

	sem_val := ""
	if !indeterminate {
		vbuf := make([]u8, 16, ui.frame_allocator(ctx))
		sem_val = fmt.bprintf(vbuf, "%d%%", int(math.round(clamped * 100)))
	}

	Draw_Data :: struct {
		fraction:      f32,
		indeterminate: bool,
		phase:         f32,
		radius:        ui.Px,
		track_bg:      ui.Packed_Color,
		fill_bg:       ui.Packed_Color,
	}
	dd := Draw_Data{
		fraction      = clamped,
		indeterminate = indeterminate,
		phase         = phase,
		radius        = sty.radius,
		track_bg      = sty.track_bg,
		fill_bg       = sty.fill_bg,
	}
	draw_bar := proc(dl: ^ui.Draw_List, rect: ui.Rect, user: rawptr) {
		d := (^Draw_Data)(user)
		w := f32(rect.w)
		h := f32(rect.h)
		r := min(f32(d.radius), h * 0.5)
		radii := [4]f32{r, r, r, r}
		ui.dl_rect(dl, ui.Rect{0, 0, rect.w, rect.h}, ui.linear(d.track_bg), radii)
		if d.indeterminate {
			seg_w := w * 0.32
			x := -seg_w + (w + seg_w) * d.phase
			x0 := max(x, 0)
			x1 := min(x + seg_w, w)
			if x1 > x0 {
				ui.dl_rect(dl, ui.Rect{ui.Px(x0), 0, ui.Px(x1 - x0), rect.h}, ui.linear(d.fill_bg), radii)
			}
		} else if d.fraction > 0 {
			fw := w * d.fraction
			ui.dl_rect(dl, ui.Rect{0, 0, ui.Px(fw), rect.h}, ui.linear(d.fill_bg), radii)
		}
	}

	node := ui.custom_draw_val(ctx, ui.Options{
		key = key,
		width = ui.sizing_fill(1),
		height = ui.sizing_fixed(sty.height),
		hit = .Ignore,
		sem = ui.Sem_Opts{
			role = .Progress_Bar,
			label = "Progress",
			value = sem_val,
		},
	}, draw_bar, dd)
	ui.debug_name_static(ctx, "progress", node, loc)
}

// spinner declares a rotating circular arc indicator. Only wakes while
// declared and ctx.motion_scale > 0.
spinner :: proc(ctx: ^ui.Context, key: u64, size_px: ui.Px = 0, style: Progress_Style = {}, loc := #caller_location) {
	assert(key != 0, "spinner requires a key")
	sty := merge_style(style, progress_style_default(ctx))
	sz := size_px > 0 ? size_px : sty.spinner_sz

	angle: f32 = -math.PI * 0.5
	if ui.effective_motion_scale(ctx) > 0 {
		period := max(sty.period_ms, 100)
		phase := f32(math.mod(f64(ctx.now_ms), f64(period)) / f64(period))
		angle = -math.PI * 0.5 + phase * math.TAU
		ui.wake_next_frame(ctx)
	}

	Draw_Data :: struct {
		angle:    f32,
		stroke_w: ui.Px,
		track_bg: ui.Packed_Color,
		fill_bg:  ui.Packed_Color,
	}
	dd := Draw_Data{
		angle    = angle,
		stroke_w = sty.stroke_w,
		track_bg = sty.track_bg,
		fill_bg  = sty.fill_bg,
	}
	draw_spin := proc(dl: ^ui.Draw_List, rect: ui.Rect, user: rawptr) {
		d := (^Draw_Data)(user)
		sw := f32(d.stroke_w)
		rad := max(min(f32(rect.w), f32(rect.h)) * 0.5 - sw * 0.5, 1)
		center := ui.Vec2{rect.w * 0.5, rect.h * 0.5}
		ui.dl_circle_stroke(dl, center, ui.Px(rad), ui.linear(d.track_bg), sw)
		ui.dl_arc(dl, center, ui.Px(rad), d.angle, d.angle + math.PI * 0.75, ui.linear(d.fill_bg), sw, .Round)
	}

	node := ui.custom_draw_val(ctx, ui.Options{
		key = key,
		width = ui.sizing_fixed(sz),
		height = ui.sizing_fixed(sz),
		hit = .Ignore,
		sem = ui.Sem_Opts{
			role = .Progress_Bar,
			label = "Loading",
		},
	}, draw_spin, dd)
	ui.debug_name_static(ctx, "spinner", node, loc)
}
