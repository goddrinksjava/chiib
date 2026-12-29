package material3

// Material 3 Progress Indicators: Linear and Circular (determinate [0, 1] and
// indeterminate animated).

import "core:math"
import ui "chiib:ui"
import r "chiib:render"

@(private = "file")
Linear_Progress_Draw :: struct {
	value:        f32, // < 0 = indeterminate
	phase:        f32, // [0, 1) cycle for indeterminate
	track_col:    r.Color,
	active_col:   r.Color,
}

@(private = "file")
linear_progress_draw_cb :: proc(dl: ^ui.Draw_List, box: ui.Rect, user: rawptr) {
	d := cast(^Linear_Progress_Draw)user
	if d == nil || box.w <= 0 || box.h <= 0 { return }
	rad := f32(box.h) * 0.5
	rr := [4]f32{rad, rad, rad, rad}
	ui.dl_rect(dl, box, d.track_col, rr)
	if d.value >= 0 {
		w := ui.Px(f32(box.w) * clamp(d.value, 0, 1))
		if w > 0 {
			ui.dl_rect(dl, ui.Rect{x = box.x, y = box.y, w = w, h = box.h}, d.active_col, rr)
		}
	} else {
		// Indeterminate M3 sliding bar
		head := ease_emphasized_decelerate(clamp(d.phase * 1.35, 0, 1))
		tail := ease_emphasized_accelerate(clamp((d.phase - 0.25) / 0.75, 0, 1))
		x0 := box.x + ui.Px(f32(box.w) * tail)
		x1 := box.x + ui.Px(f32(box.w) * head)
		if x1 > x0 {
			ui.dl_rect(dl, ui.Rect{x = x0, y = box.y, w = x1 - x0, h = box.h}, d.active_col, rr)
		}
	}
}

// progress_linear declares a Material 3 linear progress indicator (4 dp tall).
// Pass `value` in `[0, 1]` for determinate progress, or `< 0` for indeterminate.
progress_linear :: proc(
	ctx: ^ui.Context,
	key: u64,
	value: f32 = -1,
	width: ui.Sizing = {},
	loc := #caller_location,
) {
	scheme := current_scheme(ctx)
	phase: f32 = 0
	if value < 0 {
		phase = f32(ctx.now_ms % 1400) / 1400.0
		ui.wake_next_frame(ctx)
	}
	w := width.kind == .Fit && width.value == 0 ? ui.fill() : width
	draw := Linear_Progress_Draw{
		value      = value,
		phase      = phase,
		track_col  = r.packed_srgb(u32(scheme.secondary_container)),
		active_col = r.packed_srgb(u32(scheme.primary)),
	}
	ui.custom_draw_val(ctx, ui.Options{
		key    = key,
		width  = w,
		height = ui.fixed(ui.dp(ctx, 4)),
		hit    = .Ignore,
	}, linear_progress_draw_cb, draw, loc)
	ui.debug_name_static(ctx, "material3.progress_linear", loc = loc)
}

@(private = "file")
Circular_Progress_Draw :: struct {
	value:      f32, // < 0 = indeterminate
	phase:      f32,
	stroke_w:   f32,
	track_col:  r.Color,
	active_col: r.Color,
}

@(private = "file")
circular_progress_draw_cb :: proc(dl: ^ui.Draw_List, box: ui.Rect, user: rawptr) {
	d := cast(^Circular_Progress_Draw)user
	if d == nil || box.w <= 0 || box.h <= 0 { return }
	cx := box.x + box.w * 0.5
	cy := box.y + box.h * 0.5
	rad := min(box.w, box.h) * 0.5 - ui.Px(d.stroke_w * 0.5)
	if rad <= 1 { return }

	ui.dl_circle_stroke(dl, ui.Vec2{cx, cy}, rad, d.track_col, d.stroke_w)
	start_rad := -math.PI * 0.5
	if d.value >= 0 {
		sweep := clamp(d.value, 0, 1) * (math.PI * 2.0)
		if sweep > 0.01 {
			ui.dl_arc(dl, ui.Vec2{cx, cy}, rad, f32(start_rad), f32(start_rad) + sweep, d.active_col, d.stroke_w, .Round)
		}
	} else {
		// Indeterminate M3 rotating + breathing arc
		rot := d.phase * (math.PI * 2.0)
		breath := 0.5 - 0.5 * math.cos_f32(d.phase * math.PI * 2.0)
		sweep := 0.4 + breath * (math.PI * 1.25)
		s := f32(start_rad) + rot
		ui.dl_arc(dl, ui.Vec2{cx, cy}, rad, s, s + sweep, d.active_col, d.stroke_w, .Round)
	}
}

// progress_circular declares a Material 3 circular progress indicator.
// Pass `value` in `[0, 1]` for determinate progress, or `< 0` for indeterminate.
progress_circular :: proc(
	ctx: ^ui.Context,
	key: u64,
	value: f32 = -1,
	size_dp: f32 = 40,
	stroke_dp: f32 = 4,
	loc := #caller_location,
) {
	scheme := current_scheme(ctx)
	phase: f32 = 0
	if value < 0 {
		phase = f32(ctx.now_ms % 1333) / 1333.0
		ui.wake_next_frame(ctx)
	}
	sz := ui.dp(ctx, size_dp > 0 ? size_dp : 40)
	sw := f32(ui.dp(ctx, stroke_dp > 0 ? stroke_dp : 4))
	draw := Circular_Progress_Draw{
		value      = value,
		phase      = phase,
		stroke_w   = sw,
		track_col  = r.packed_srgb(u32(scheme.secondary_container)),
		active_col = r.packed_srgb(u32(scheme.primary)),
	}
	ui.custom_draw_val(ctx, ui.Options{
		key    = key,
		width  = ui.fixed(sz),
		height = ui.fixed(sz),
		hit    = .Ignore,
	}, circular_progress_draw_cb, draw, loc)
	ui.debug_name_static(ctx, "material3.progress_circular", loc = loc)
}
