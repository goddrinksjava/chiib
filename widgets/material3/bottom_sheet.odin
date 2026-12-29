package material3

import ui "chiib:ui"

// Sheet_Snap selects the resting height fraction of a `bottom_sheet_scope`.
Sheet_Snap :: enum u8 {
	Half, // ~50% viewport height
	Full, // ~90% viewport height
}

// Bottom_Sheet_State holds interactive open/drag state for a bottom sheet.
Bottom_Sheet_State :: struct {
	open:        bool,
	snap:        Sheet_Snap,
	drag_dy:     f32, // positive = dragged downward (px)
	dragging:    bool,
	drag_start_y: f32,
}

// Bottom_Sheet_Opts configures `bottom_sheet_scope`.
Bottom_Sheet_Opts :: struct {
	dismissible: bool, // default via zero-value inverted: set `no_dismiss` to lock
	no_dismiss:  bool,
	half_frac:   f32,  // default 0.5
	full_frac:   f32,  // default 0.9
}

// bottom_sheet_scope declares a Material 3 modal bottom sheet on `.Modal` layer
// with dimmed scrim, 28 dp top radius, drag handle pill, downward drag-to-dismiss,
// safe-area-bottom padding, and automatic `ui.back_take` dismissal.
// Returns true while open (caller declares sheet contents inside the block).
@(deferred_in = bottom_sheet_scope_end)
bottom_sheet_scope :: proc(
	ctx: ^ui.Context,
	key: u64,
	st: ^Bottom_Sheet_State,
	dismissed: ^bool = nil,
	opts: Bottom_Sheet_Opts = {},
) -> bool {
	if dismissed != nil { dismissed^ = false }
	if st == nil || !st.open { return false }

	th := current_scheme(ctx)
	ins := ui.safe_insets(ctx)
	scrim_key := ui.key_from(key, "scrim")
	handle_key := ui.key_from(key, "handle")

	// Back gesture or scrim tap dismisses when dismissible.
	if !opts.no_dismiss {
		if ui.back_take(ctx) || ui.key_take(ctx, .Escape, 0, 0) || ui.signal(ctx, scrim_key).left_clicked {
			st.open = false
			st.drag_dy = 0
			st.dragging = false
			if dismissed != nil { dismissed^ = true }
			return false
		}
	}

	// Vertical drag on handle pill.
	hsig := ui.signal(ctx, handle_key)
	if hsig.pressed {
		if !st.dragging {
			st.dragging = true
			st.drag_start_y = f32(ctx.mouse.y)
		}
		st.drag_dy = max(f32(ctx.mouse.y) - st.drag_start_y, 0)
	} else if st.dragging {
		st.dragging = false
		if !opts.no_dismiss && st.drag_dy > f32(ui.dp(ctx, 80)) {
			st.open = false
			st.drag_dy = 0
			if dismissed != nil { dismissed^ = true }
			return false
		}
		st.drag_dy = 0
	}

	half_f := opts.half_frac > 0 ? opts.half_frac : 0.5
	full_f := opts.full_frac > 0 ? opts.full_frac : 0.9
	base_h := f32(ctx.avail.y) * (st.snap == .Full ? full_f : half_f)
	open_k := clamp(spring_from(ctx, key ~ u64(0x4D335F5348454554), 0.0, 1.0, .Spatial_Default, 0.005), 0, 1)
	sheet_h := max((base_h - st.drag_dy) * open_k, f32(ui.dp(ctx, 48)))

	// Full-viewport scrim + bottom-aligned sheet container.
	ui.column(ctx, ui.Options{
		key       = scrim_key,
		width     = ui.fixed(ctx.avail.x),
		height    = ui.fixed(ctx.avail.y),
		bg        = ui.rgba(0, 0, 0, u8(140.0 * open_k)),
		layer     = .Modal,
		justify   = .End,
		clickable = true,
	})
	sh := elevation_shadow(ctx, th, .Level3)
	ui.column(ctx, ui.Options{
		key         = key,
		width       = ui.fill(),
		shadow      = sh.color,
		shadow_blur = sh.blur,
		shadow_dy   = -sh.dy,
		height    = ui.fixed(ui.Px(sheet_h)),
		bg        = th.surface_container_high,
		radius    = ui.dp(ctx, 24),
		pad       = {l = max(ui.dp(ctx, 16), ui.Px(ins.left)), r = max(ui.dp(ctx, 16), ui.Px(ins.right)), t = ui.dp(ctx, 8), b = max(ui.dp(ctx, 16), ui.Px(ins.bottom))},
		gap       = ui.dp(ctx, 10),
		clickable = true,
	})
	// Drag handle pill (48 dp hit height, 36x4 dp visual bar).
	if ui.row_scope(ctx, ui.Options{
		key       = handle_key,
		width     = ui.fill(),
		height    = ui.fixed(ui.dp(ctx, 28)),
		justify   = .Center,
		cross     = .Center,
		clickable = true,
	}) {
		ui.box(ctx, ui.Options{
			width  = ui.fixed(ui.dp(ctx, 36)),
			height = ui.fixed(ui.dp(ctx, 4)),
			bg     = th.outline,
			radius = ui.dp(ctx, 2),
		})
	}
	return true
}

bottom_sheet_scope_end :: proc(ctx: ^ui.Context, _: u64, st: ^Bottom_Sheet_State, _: ^bool, _: Bottom_Sheet_Opts) {
	if st == nil || !st.open { return }
	ui.end(ctx) // sheet card
	ui.end(ctx) // scrim
}
