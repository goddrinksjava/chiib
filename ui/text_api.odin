package ui

// Text convenience wrappers (slice 7): guard ctx.text_cache == nil so
// custom layouts and Draw_Procs do not reach into the cache directly.

import t "chiib:text"

// measure_text returns the single-line size of str at the given pixel
// size (real text cache when attached, host measure_proc otherwise).
measure_text :: proc(ctx: ^Context, str: string, font: t.Font_Id, size: f32) -> Vec2 {
	if ctx.text_cache != nil {
		cache := ctx.text_cache
		run := t.shape_run(cache, str, font, size, 0)
		m := t.measure_run(cache, run, str, font, size, 0, 1, .None)
		return {Px(m.width), Px(m.height)}
	}
	if ctx.measure_proc != nil {
		return ctx.measure_proc(str, Px(size), 0)
	}
	return {}
}

// face_metrics returns ascent/descent/line-gap at size; without a text
// cache it returns a synthetic 80/20 split for mock-measure tests.
face_metrics :: proc(ctx: ^Context, font: t.Font_Id, size: f32) -> t.Face_Metrics {
	if ctx.text_cache != nil {
		return t.face_metrics(ctx.text_cache, font, size)
	}
	return t.Face_Metrics{ascent = size * 0.8, descent = size * 0.2, units_per_em = 0}
}

// shape_text shapes a run through the text cache; returns an empty run
// when no cache is attached.
shape_text :: proc(ctx: ^Context, str: string, font: t.Font_Id, size: f32, letter_spacing: f32 = 0) -> t.Shaped_Run {
	if ctx.text_cache == nil { return {} }
	return t.shape_run(ctx.text_cache, str, font, size, letter_spacing)
}
