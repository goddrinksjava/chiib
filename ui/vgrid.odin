package ui

// Virtualized uniform-cell 2D grid inside scroll_begin..scroll_end.
// Windowed row declaration mirrors vlist.odin with hover-aware wheel-peek
// prediction and zero steady-state allocations.

import "core:math"

// VGrid_State holds per-frame window geometry for a virtualized grid.
// Zero-value ready; `wrapper_key` is assigned lazily on the first call.
VGrid_State :: struct {
	cols:        i32,
	rows:        i32,
	first_row:   i32,
	last_row:    i32,
	count:       i32,
	cell_w:      Px,
	cell_h:      Px,
	gap_x:       Px,
	gap_y:       Px,
	wrapper_key: u64,
	content_off: Px, // wrapper top relative to scroller content top
}

// VGrid_Spec configures a uniform-cell 2D grid. When `cols > 0` it uses a
// fixed column count; otherwise when `min_cell_w > 0` it auto-fits as many
// columns as fit inside `viewport_w`.
VGrid_Spec :: struct {
	count:      i32,
	cols:       i32,
	min_cell_w: Px,
	cell_h:     Px,
	gap_x:      Px,
	gap_y:      Px,
}

// vgrid_cell_key scopes a cell id under the grid's wrapper key so two grids
// sharing item ids never collide in the keymap.
vgrid_cell_key :: proc(vg: ^VGrid_State, id: u64) -> u64 {
	return key_of(vg.wrapper_key, id)
}

// vgrid_begin computes the visible cell index range [first_idx, last_idx)
// and opens the top-shifted wrapper column. Call inside scroll_begin..scroll_end
// and close with vgrid_end.
vgrid_begin :: proc(
	ctx: ^Context,
	vg: ^VGrid_State,
	scroll: ^Scroll_State,
	viewport_w, viewport_h: Px,
	spec: VGrid_Spec,
) -> (first_idx, last_idx: i32) {
	cnt := max(spec.count, 0)
	gap_x := max(spec.gap_x, 0)
	gap_y := max(spec.gap_y, 0)
	cell_h := max(spec.cell_h, 0)

	if vg.wrapper_key == 0 {
		vg.wrapper_key = key_of(scroll.key, u64(uintptr(vg)))
	}

	cols: i32 = 1
	if spec.cols > 0 {
		cols = spec.cols
	} else if spec.min_cell_w > 0 {
		denom := f32(spec.min_cell_w) + f32(gap_x)
		if denom > 0 {
			cols = max(1, i32((f32(viewport_w) + f32(gap_x)) / denom))
		}
	}

	cell_w: f32 = 0
	if cols > 0 && f32(viewport_w) > 0 {
		avail := f32(viewport_w) - f32(cols - 1) * f32(gap_x)
		cell_w = max(0, avail / f32(cols))
	}

	rows: i32 = 0
	if cnt > 0 {
		rows = (cnt + cols - 1) / cols
	}

	vg.cols = cols
	vg.rows = rows
	vg.count = cnt
	vg.cell_w = Px(cell_w)
	vg.cell_h = cell_h
	vg.gap_x = gap_x
	vg.gap_y = gap_y

	if pr, pok := last_rect(ctx, scroll.key); pok {
		if wr, wok := last_rect(ctx, vg.wrapper_key); wok {
			vg.content_off = Px(f32(wr.y - pr.y) + f32(scroll.last_shift_y))
		}
	}

	stride := f32(cell_h) + f32(gap_y)
	total_h: f32 = 0
	if rows > 0 {
		total_h = f32(rows) * f32(cell_h) + f32(rows - 1) * f32(gap_y)
	}

	advance: f32 = 0
	if scan := wheel_peek(ctx, scroll.key, 0, Mods_Ctrl | Mods_Alt | Mods_Super); scan.claimed {
		advance = scan.dy
	}

	vis_h := max(f32(viewport_h), 0)
	max_top := max(total_h - vis_h, 0)
	view_top := clamp(f32(scroll.scroll_y) + advance - f32(vg.content_off), 0, max_top)
	view_bottom := view_top + vis_h

	first_row: i32 = 0
	last_row: i32 = 0
	if rows > 0 && stride > 0 {
		EDGE :: i32(1)
		fv := i32(math.floor(view_top / stride))
		lv := i32(math.ceil(view_bottom / stride))
		first_row = clamp(fv - EDGE, 0, rows)
		last_row = clamp(lv + EDGE, first_row, rows)
	} else if rows > 0 {
		first_row = 0
		last_row = rows
	}
	vg.first_row = first_row
	vg.last_row = last_row

	top_pad := Px(f32(first_row) * stride)
	column(ctx, Options{
		key = vg.wrapper_key,
		pad = {0, top_pad, 0, 0},
		gap = gap_y,
		width = sizing_fixed(max(viewport_w, 0)),
		height = sizing_fit(),
	})

	first_idx = min(first_row * cols, cnt)
	last_idx = min(last_row * cols, cnt)
	return first_idx, last_idx
}

// vgrid_row_begin opens one horizontal cell row inside the grid wrapper.
vgrid_row_begin :: proc(ctx: ^Context, vg: ^VGrid_State) {
	row(ctx, Options{
		width = sizing_fill(1),
		height = sizing_fixed(vg.cell_h),
		gap = vg.gap_x,
	})
}

// vgrid_row_end closes a cell row opened with vgrid_row_begin.
vgrid_row_end :: proc(ctx: ^Context) {
	end(ctx)
}

// vgrid_end emits the bottom spacer for unrendered trailing rows, updates
// scroll.content_h, and closes the wrapper column.
vgrid_end :: proc(ctx: ^Context, vg: ^VGrid_State, scroll: ^Scroll_State) {
	stride := f32(vg.cell_h) + f32(vg.gap_y)
	total_h: f32 = 0
	if vg.rows > 0 {
		total_h = f32(vg.rows) * f32(vg.cell_h) + f32(vg.rows - 1) * f32(vg.gap_y)
	}
	if vg.last_row < vg.rows {
		tail := f32(vg.rows - vg.last_row) * stride - f32(vg.gap_y)
		if vg.first_row == vg.last_row {
			tail = total_h - f32(vg.first_row) * stride
		}
		if tail > 0 {
			box(ctx, Options{width = sizing_fixed(1), height = sizing_fixed(Px(tail)), hit = .Ignore})
		}
	}
	end(ctx)
	if scroll != nil {
		scroll.content_h = vg.content_off + Px(total_h)
	}
}
