package shell

// Shell-owned lazy SVG texture cache. Rasterizes SVGs at the exact physical
// pixel size through images.svg_rasterize, uploads them once through the
// bindless texture registry, and keeps zero entries until first use. Tint is
// applied at draw time (Texture_Params.tint) and is not part of the cache key.
//
// Eviction eligibility is one frame: an entry not used in the immediately
// preceding frame (`last_used_frame + 1 < current_frame`) may be evicted on
// registry/allocation pressure or by the explicit trim hook. There is no
// entry budget, no idle TTL, and no texture atlas.

import "core:math"
import "core:mem"
import ui "chiib:ui"
import img "chiib:images"
import vk_backend "chiib:backends/vulkan"
import r "chiib:render"

// Svg_Paint selects the rasterization mode and draw-time tint. Tint is a
// straight linear render.Color used only for Mask mode; Color mode draws the
// SVG's original colors with a white multiplier.
Svg_Paint :: struct {
	mode: img.Svg_Mode,
	tint: r.Color,
}

// svg_paint_tint builds a Mask-mode paint tinted with `color` at draw time.
svg_paint_tint :: proc(color: r.Color) -> Svg_Paint {
	return {mode = .Mask, tint = color}
}

// svg_paint_original builds a Color-mode paint preserving the SVG's colors.
svg_paint_original :: proc() -> Svg_Paint {
	return {mode = .Color, tint = {1, 1, 1, 1}}
}

// Svg_Key identifies one cached rasterization: SVG identity, physical pixel
// size and raster mode. Tint is intentionally excluded.
Svg_Key :: struct {
	svg_id: u64,
	w_px:   i32,
	h_px:   i32,
	mode:   img.Svg_Mode,
}

// Svg_Cache_Entry is one registered, GPU-resident SVG texture.
Svg_Cache_Entry :: struct {
	handle:          vk_backend.Tex_Handle,
	w_px:            i32,
	h_px:            i32,
	last_used_frame: u64,
	bytes:           int, // RGBA8 raster byte estimate for diagnostics
}

// Svg_Cache is the zero-value-valid shell-owned SVG texture table. The map
// and all textures are created lazily on first use; `allocator` is bound from
// the shell on the first miss.
Svg_Cache :: struct {
	entries:     map[Svg_Key]Svg_Cache_Entry,
	allocator:   mem.Allocator,
	total_bytes: int,
}

@(private = "file")
svg_cache_ensure_ready :: proc(cache: ^Svg_Cache, allocator: mem.Allocator) {
	if cache.allocator.procedure == nil { cache.allocator = allocator }
	if cache.allocator.procedure == nil { cache.allocator = context.allocator }
	if cache.entries == nil {
		cache.entries = make(map[Svg_Key]Svg_Cache_Entry, cache.allocator)
	}
}

@(private = "file")
svg_cache_bytes_sub :: proc(cache: ^Svg_Cache, bytes: int) {
	cache.total_bytes -= bytes
	if cache.total_bytes < 0 { cache.total_bytes = 0 }
}

// svg_cache_entry_eligible reports whether an entry last used at
// `last_used_frame` may be evicted at `current_frame`: anything not used in
// the current or immediately preceding frame.
svg_cache_entry_eligible :: proc(last_used_frame, current_frame: u64) -> bool {
	return last_used_frame + 1 < current_frame
}

// svg_cache_evict_older unregisters and removes every cache entry eligible at
// `current_frame` in one pass, returning the number evicted. Entries stamped
// `current_frame` or `current_frame - 1` are protected. Caller drains retired
// resources if immediate reuse/freeing is needed.
svg_cache_evict_older :: proc(cache: ^Svg_Cache, sh: ^Shell, current_frame: u64) -> int {
	if cache == nil || sh == nil { return 0 }
	evicted := 0
	for key, entry in cache.entries {
		if !svg_cache_entry_eligible(entry.last_used_frame, current_frame) { continue }
		shell_texture_unregister(sh, entry.handle)
		svg_cache_bytes_sub(cache, entry.bytes)
		delete_key(&cache.entries, key)
		evicted += 1
	}
	return evicted
}

// svg_cache_forget unregisters and removes every cached rasterization of one
// SVG identity. Call before images.svg_destroy when the SVG is discarded
// mid-run; returns the number of entries removed.
svg_cache_forget :: proc(cache: ^Svg_Cache, sh: ^Shell, svg_id: u64) -> int {
	if cache == nil || sh == nil { return 0 }
	removed := 0
	for key, entry in cache.entries {
		if key.svg_id != svg_id { continue }
		shell_texture_unregister(sh, entry.handle)
		svg_cache_bytes_sub(cache, entry.bytes)
		delete_key(&cache.entries, key)
		removed += 1
	}
	return removed
}

// svg_cache_clear unregisters every cached SVG texture and empties the map
// while keeping the cache reusable. Caller drains retired GPU resources or
// lets backend teardown/next frames do so.
svg_cache_clear :: proc(cache: ^Svg_Cache, sh: ^Shell) {
	if cache == nil { return }
	for _, entry in cache.entries {
		if sh != nil { shell_texture_unregister(sh, entry.handle) }
	}
	clear(&cache.entries)
	cache.total_bytes = 0
}

// svg_cache_destroy clears the cache and releases the backing map. Call before
// backend deinit while the backend still owns the registered textures.
svg_cache_destroy :: proc(cache: ^Svg_Cache, sh: ^Shell) {
	if cache == nil { return }
	svg_cache_clear(cache, sh)
	if cache.entries != nil {
		delete(cache.entries)
		cache.entries = nil
	}
	cache.allocator = {}
	cache.total_bytes = 0
}

// svg_cache_trim evicts entries not used in the last completed frame; call
// between frames. It treats `frame_clock + 1` as the upcoming frame so entries
// used in the just-completed frame stay protected. Returns the count evicted.
svg_cache_trim :: proc(cache: ^Svg_Cache, sh: ^Shell) -> int {
	if cache == nil || sh == nil { return 0 }
	evicted := svg_cache_evict_older(cache, sh, sh.frame_clock + 1)
	if evicted > 0 { shell_texture_reclaim(sh) }
	return evicted
}

// shell_svg declares an SVG icon box at the exact physical raster size.
// `w_logical`/`h_logical` are logical pixels scaled by ctx.scale and rounded
// (minimum 1px). On a cache miss the SVG is rasterized and registered; if the
// registry or allocator refuses, eligible cache entries are evicted and the
// registration is retried once. Returns the node index and a typed error;
// tint for Mask mode is applied at draw time, never in the raster or key.
shell_svg :: proc(
	ctx: ^ui.Context,
	sh: ^Shell,
	svg: ^img.Svg,
	w_logical, h_logical: f32,
	paint: Svg_Paint,
	opts: ui.Options = {},
) -> (idx: i32, err: img.Svg_Error) {
	if ctx == nil || sh == nil || svg == nil || svg.id == 0 || svg.handle == nil {
		return -1, .Parse_Failed
	}
	scale := ctx.scale
	if !(scale > 0) { scale = 1 }
	w_px := i32(math.round(w_logical * scale))
	h_px := i32(math.round(h_logical * scale))
	if w_px < 1 { w_px = 1 }
	if h_px < 1 { h_px = 1 }

	key := Svg_Key{svg_id = svg.id, w_px = w_px, h_px = h_px, mode = paint.mode}
	if entry, hit := sh.svg_cache.entries[key]; hit {
		entry.last_used_frame = sh.frame_clock
		sh.svg_cache.entries[key] = entry
		return shell_svg_draw(ctx, entry.handle, w_px, h_px, paint, opts), .None
	}

	alloc := sh.allocator
	if alloc.procedure == nil { alloc = context.allocator }
	desc, rerr := img.svg_rasterize(svg, w_px, h_px, paint.mode, alloc)
	if rerr != .None { return -1, rerr }

	handle: vk_backend.Tex_Handle
	terr: img.Tex_Error = .None
	for attempt in 0..<2 {
		handle, terr = shell_texture_register(sh, desc)
		if terr == .None { break }
		if attempt == 0 && (terr == .Too_Large || terr == .Alloc_Failed) {
			if svg_cache_evict_older(&sh.svg_cache, sh, sh.frame_clock) > 0 {
				shell_texture_reclaim(sh)
				continue
			}
		}
		break
	}
	delete(desc.pixels, alloc)
	if terr != .None { return -1, svg_error_from_tex(terr) }

	svg_cache_ensure_ready(&sh.svg_cache, alloc)
	entry_bytes := int(w_px) * int(h_px) * 4
	entry := Svg_Cache_Entry{
		handle = handle,
		w_px = w_px,
		h_px = h_px,
		last_used_frame = sh.frame_clock,
		bytes = entry_bytes,
	}
	if _, merr := map_insert(&sh.svg_cache.entries, key, entry); merr != nil {
		shell_texture_unregister(sh, handle)
		return -1, .Alloc_Failed
	}
	sh.svg_cache.total_bytes += entry_bytes
	return shell_svg_draw(ctx, handle, w_px, h_px, paint, opts), .None
}

@(private = "file")
svg_error_from_tex :: proc(e: img.Tex_Error) -> img.Svg_Error {
	switch e {
	case .None: return .None
	case .Alloc_Failed: return .Alloc_Failed
	case .Unsupported: return .Unsupported
	case .Too_Large, .Bad_Desc: return .Size
	case .Decode_Failed: return .Parse_Failed
	}
	return .Parse_Failed
}

@(private = "file")
shell_svg_draw :: proc(
	ctx: ^ui.Context,
	handle: vk_backend.Tex_Handle,
	w_px, h_px: i32,
	paint: Svg_Paint,
	opts: ui.Options,
) -> i32 {
	params := ui.Texture_Params{
		tint = paint.mode == .Mask ? paint.tint : r.Color{1, 1, 1, 1},
		fit = .Fit,
		filter = .Linear,
		address = .Clamp_To_Edge,
	}
	o := opts
	o.width = ui.sizing_fixed(ui.Px(w_px))
	o.height = ui.sizing_fixed(ui.Px(h_px))
	return ui.texture(ctx, o, handle.idx, handle.gen, ui.Px(w_px), ui.Px(h_px), params)
}
