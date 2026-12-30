package image_loader

import ui "chiib:ui"

// Async_Image_Opts configures presentation options for `async_image_scope`.
Async_Image_Opts :: struct {
	fade_ms: f32, // crossfade half-life in ms on first ready (0 -> instant)
}

// async_image_scope declares an image backed by `loader`.
//
// When `.Ready`, emits `ui.texture` (with optional fade-in via `opts.fade_ms`)
// and returns `(res, false)` so the fallback body is skipped.
//
// When `.Loading` or `.Failed`, opens a container with `o` (preserving exact
// layout bounds, radius, and background) and returns `(res, true)` so the
// caller can declare any placeholder/loading/error/retry widgets inside.
@(deferred_in_out = async_image_scope_end)
async_image_scope :: proc(
	ctx:    ^ui.Context,
	l:      ^Loader,
	o:      ui.Options,
	url:    string,
	params: ui.Texture_Params = {tint = {1, 1, 1, 1}},
	opts:   Async_Image_Opts = {},
	loc := #caller_location,
) -> (res: Image_Result, fallback: bool) {
	res = loader_get(l, url)
	if res.status == .Ready {
		p := params
		if opts.fade_ms > 0 && o.key != 0 {
			a := ui.anim_from(ctx, ui.key_from(o.key, "img_fade"), 0, 1, opts.fade_ms, 0.01)
			p.tint.a *= a
		}
		ui.texture(ctx, o, res.tex.idx, res.tex.gen, ui.Px(res.w), ui.Px(res.h), p, loc)
		return res, false
	}
	ui.overlay(ctx, o, loc)
	return res, true
}

async_image_scope_end :: proc(
	ctx: ^ui.Context,
	_: ^Loader,
	_: ui.Options,
	_: string,
	_: ui.Texture_Params = {tint = {1, 1, 1, 1}},
	_: Async_Image_Opts = {},
	_: = #caller_location,
	_: Image_Result = {},
	fallback: bool = false,
) {
	if fallback {
		ui.end(ctx)
	}
}
