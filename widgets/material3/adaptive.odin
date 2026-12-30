package material3

// Adaptive Material 3 layout scopes:
// - `adaptive_scaffold_scope` + `adaptive_nav_scope` + `adaptive_content_scope`
//   + `adaptive_nav_item_scope`: switches navigation chrome between bottom bar
//   (Compact), navigation rail (Medium), and permanent drawer (Expanded), with
//   arbitrary child widgets inside nav and nav items.
// - `list_detail_scope` + `list_detail_list` + `list_detail_detail`: renders
//   two-pane side-by-side on Expanded and single-pane on Compact/Medium.

import ui "chiib:ui"

// Nav_Layout_Mode selects how `adaptive_scaffold_scope` chooses navigation chrome.
Nav_Layout_Mode :: enum u8 {
	Auto, // Compact -> Bottom_Bar, Medium -> Nav_Rail, Expanded -> Permanent_Drawer
	Bottom_Bar,
	Nav_Rail,
	Permanent_Drawer,
}

// Nav_Chrome_Kind is the resolved navigation chrome active inside an
// `adaptive_scaffold_scope`.
Nav_Chrome_Kind :: enum u8 {
	Bottom_Bar,
	Nav_Rail,
	Permanent_Drawer,
}

// Adaptive_Scaffold_Opts configures `adaptive_scaffold_scope`.
Adaptive_Scaffold_Opts :: struct {
	mode:            Nav_Layout_Mode, // .Auto default
	rail_width_dp:   f32,             // 0 -> 80 dp
	drawer_width_dp: f32,             // 0 -> 280 dp
	bg:              ui.Packed_Color, // 0 -> scheme.background
}

@(private = "file")
SCAFFOLD_EXT :: u64(0x4D335F5343414646)

@(private = "file")
Adaptive_Scaffold_Node :: struct {
	parent:          ^Adaptive_Scaffold_Node,
	key:             u64,
	kind:            Nav_Chrome_Kind,
	rail_width_dp:   f32,
	drawer_width_dp: f32,
	nav_node:        i32,
	content_node:    i32,
	nav_bg:          ui.Packed_Color,
}

@(private = "file")
resolve_nav_chrome :: proc(ctx: ^ui.Context, mode: Nav_Layout_Mode) -> Nav_Chrome_Kind {
	switch mode {
	case .Bottom_Bar:       return .Bottom_Bar
	case .Nav_Rail:         return .Nav_Rail
	case .Permanent_Drawer: return .Permanent_Drawer
	case .Auto:
		switch window_size_class(ctx) {
		case .Compact:  return .Bottom_Bar
		case .Medium:   return .Nav_Rail
		case .Expanded: return .Permanent_Drawer
		}
	}
	return .Bottom_Bar
}

@(private = "file")
px_bounded :: proc(v: ui.Px) -> bool {
	return v == v && v > -1e30 && v < 1e30
}

@(private = "file")
adaptive_scaffold_layout :: proc(
	ctx: ^ui.Context,
	node: i32,
	kids: []i32,
	space: ui.Space,
	pass: ui.Layout_Pass,
	user: rawptr,
	measure: proc(ctx: ^ui.Context, kid: i32, space: ui.Space) -> ui.Vec2,
	place: proc(ctx: ^ui.Context, kid: i32, pos: ui.Vec2),
) -> ui.Layout_Result {
	st := cast(^Adaptive_Scaffold_Node)user
	avail := space.avail
	has_w := px_bounded(avail.x)
	has_h := px_bounded(avail.y)
	can_force := pass != .Place
	nav := st != nil ? st.nav_node : -1
	content := st != nil ? st.content_node : -1
	kind := st != nil ? st.kind : .Bottom_Bar

	// Fallback if caller placed extra children without adaptive_nav/content_scope.
	if nav < 0 && content < 0 {
		mw, mh: ui.Px = 0, 0
		for k in kids {
			sz := measure(ctx, k, ui.Space{avail = avail})
			if sz.x > mw { mw = sz.x }
			if sz.y > mh { mh = sz.y }
			if pass == .Place { place(ctx, k, {0, 0}) }
		}
		out_w := has_w ? avail.x : mw
		out_h := has_h ? avail.y : mh
		return {size = {out_w, out_h}, content = {out_w, out_h}}
	}

	if kind == .Bottom_Bar {
		nav_sz: ui.Vec2
		if nav >= 0 {
			nav_sz = measure(ctx, nav, ui.Space{
				avail        = avail,
				has_forced_x = can_force && has_w,
				forced       = {has_w ? avail.x : 0, 0},
			})
		}
		content_sz: ui.Vec2
		if content >= 0 {
			ch := has_h ? max(avail.y - nav_sz.y, 0) : avail.y
			content_sz = measure(ctx, content, ui.Space{
				avail        = {avail.x, ch},
				has_forced_x = can_force && has_w,
				has_forced_y = can_force && has_h,
				forced       = {has_w ? avail.x : 0, has_h ? ch : 0},
			})
		}
		out_w := has_w ? avail.x : max(nav_sz.x, content_sz.x)
		content_h := has_h ? max(avail.y - nav_sz.y, 0) : content_sz.y
		out_h := has_h ? avail.y : content_h + nav_sz.y
		if pass == .Place {
			if content >= 0 { place(ctx, content, {0, 0}) }
			if nav >= 0 { place(ctx, nav, {0, content_h}) }
			for k in kids {
				if k != nav && k != content { place(ctx, k, {0, 0}) }
			}
		}
		return {size = {out_w, out_h}, content = {out_w, out_h}}
	}

	nav_sz: ui.Vec2
	if nav >= 0 {
		nav_sz = measure(ctx, nav, ui.Space{
			avail        = avail,
			has_forced_y = can_force && has_h,
			forced       = {0, has_h ? avail.y : 0},
		})
	}
	content_sz: ui.Vec2
	if content >= 0 {
		cw := has_w ? max(avail.x - nav_sz.x, 0) : avail.x
		content_sz = measure(ctx, content, ui.Space{
			avail        = {cw, avail.y},
			has_forced_x = can_force && has_w,
			has_forced_y = can_force && has_h,
			forced       = {has_w ? cw : 0, has_h ? avail.y : 0},
		})
	}
	out_w := has_w ? avail.x : nav_sz.x + content_sz.x
	out_h := has_h ? avail.y : max(nav_sz.y, content_sz.y)
	if pass == .Place {
		if nav >= 0 { place(ctx, nav, {0, 0}) }
		if content >= 0 { place(ctx, content, {nav_sz.x, 0}) }
		for k in kids {
			if k != nav && k != content { place(ctx, k, {0, 0}) }
		}
	}
	return {size = {out_w, out_h}, content = {out_w, out_h}}
}

// current_scaffold_kind returns the resolved `Nav_Chrome_Kind` of the enclosing
// `adaptive_scaffold_scope` (defaults to `.Bottom_Bar` outside a scaffold).
current_scaffold_kind :: proc(ctx: ^ui.Context) -> Nav_Chrome_Kind {
	if n := cast(^Adaptive_Scaffold_Node)ui.context_ext_get(ctx, SCAFFOLD_EXT); n != nil {
		return n.kind
	}
	return resolve_nav_chrome(ctx, .Auto)
}

// adaptive_scaffold_scope opens a responsive Material 3 navigation scaffold
// that positions `adaptive_nav_scope` at the bottom on Compact viewports and
// on the left (rail / permanent drawer) on Medium / Expanded viewports.
@(deferred_in = adaptive_scaffold_scope_end)
adaptive_scaffold_scope :: proc(
	ctx:  ^ui.Context,
	key:  u64,
	opts: Adaptive_Scaffold_Opts = {},
) -> bool {
	th := current_scheme(ctx)
	n := new(Adaptive_Scaffold_Node, ui.frame_allocator(ctx))
	n.parent = cast(^Adaptive_Scaffold_Node)ui.context_ext_get(ctx, SCAFFOLD_EXT)
	n.key = key
	n.kind = resolve_nav_chrome(ctx, opts.mode)
	n.rail_width_dp = opts.rail_width_dp > 0 ? opts.rail_width_dp : 80
	n.drawer_width_dp = opts.drawer_width_dp > 0 ? opts.drawer_width_dp : 280
	n.nav_node = -1
	n.content_node = -1
	n.nav_bg = th.surface_container
	ui.context_ext_set(ctx, SCAFFOLD_EXT, n)

	bg := opts.bg != 0 ? opts.bg : th.background
	ui.overlay(ctx, ui.Options{
		key         = key,
		width       = ui.fill(),
		height      = ui.fill(),
		bg          = bg,
		layout      = .Custom,
		layout_proc = adaptive_scaffold_layout,
		layout_user = n,
	})
	return true
}

adaptive_scaffold_scope_end :: proc(ctx: ^ui.Context, _: u64, _: Adaptive_Scaffold_Opts = {}) {
	ui.end(ctx)
	if n := cast(^Adaptive_Scaffold_Node)ui.context_ext_get(ctx, SCAFFOLD_EXT); n != nil {
		ui.context_ext_set(ctx, SCAFFOLD_EXT, n.parent)
	}
}

// adaptive_nav_scope opens the navigation container inside an
// `adaptive_scaffold_scope`. Callers may declare any widgets inside
// (typically `adaptive_nav_item_scope`, plus optional headers, dividers, or FABs).
@(deferred_in = adaptive_nav_scope_end)
adaptive_nav_scope :: proc(ctx: ^ui.Context) -> bool {
	n := cast(^Adaptive_Scaffold_Node)ui.context_ext_get(ctx, SCAFFOLD_EXT)
	if n == nil { return false }
	ins := ui.safe_insets(ctx)
	switch n.kind {
	case .Bottom_Bar:
		idx := ui.column(ctx, ui.Options{
			key    = ui.key_from(n.key, "nav"),
			width  = ui.fill(),
			height = ui.fit(),
			bg     = n.nav_bg,
			pad    = {b = ui.Px(ins.bottom), l = ui.Px(ins.left), r = ui.Px(ins.right)},
		})
		n.nav_node = idx
		divider(ctx)
		ui.row(ctx, ui.Options{
			width   = ui.fill(),
			height  = ui.fixed(ui.dp(ctx, 64)),
			pad     = ui.dp_pad_xy(ctx, 8, 4),
			justify = .Evenly,
			cross   = .Center,
		})
	case .Nav_Rail:
		idx := ui.row(ctx, ui.Options{
			key    = ui.key_from(n.key, "nav"),
			width  = ui.fit(),
			height = ui.fill(),
			bg     = n.nav_bg,
			pad    = {l = ui.Px(ins.left), t = ui.Px(ins.top), b = ui.Px(ins.bottom)},
		})
		n.nav_node = idx
		ui.column(ctx, ui.Options{
			width  = ui.fixed(ui.dp(ctx, n.rail_width_dp)),
			height = ui.fill(),
			pad    = ui.dp_pad_xy(ctx, 8, 12),
			gap    = ui.dp(ctx, 8),
			cross  = .Center,
		})
	case .Permanent_Drawer:
		idx := ui.row(ctx, ui.Options{
			key    = ui.key_from(n.key, "nav"),
			width  = ui.fit(),
			height = ui.fill(),
			bg     = n.nav_bg,
			pad    = {l = ui.Px(ins.left), t = ui.Px(ins.top), b = ui.Px(ins.bottom)},
		})
		n.nav_node = idx
		ui.column(ctx, ui.Options{
			width  = ui.fixed(ui.dp(ctx, n.drawer_width_dp)),
			height = ui.fill(),
			pad    = ui.dp_pad(ctx, 12),
			gap    = ui.dp(ctx, 4),
		})
	}
	return true
}

adaptive_nav_scope_end :: proc(ctx: ^ui.Context) {
	n := cast(^Adaptive_Scaffold_Node)ui.context_ext_get(ctx, SCAFFOLD_EXT)
	if n == nil { return }
	ui.end(ctx) // inner row/column
	if n.kind != .Bottom_Bar {
		divider(ctx, true)
	}
	ui.end(ctx) // outer nav container
}

// adaptive_content_scope opens the primary content pane inside an
// `adaptive_scaffold_scope`.
@(deferred_in = adaptive_content_scope_end)
adaptive_content_scope :: proc(ctx: ^ui.Context) -> bool {
	n := cast(^Adaptive_Scaffold_Node)ui.context_ext_get(ctx, SCAFFOLD_EXT)
	if n == nil { return false }
	idx := ui.column(ctx, ui.Options{
		key    = ui.key_from(n.key, "content"),
		width  = ui.fill(),
		height = ui.fill(),
	})
	n.content_node = idx
	return true
}

adaptive_content_scope_end :: proc(ctx: ^ui.Context) {
	n := cast(^Adaptive_Scaffold_Node)ui.context_ext_get(ctx, SCAFFOLD_EXT)
	if n == nil { return }
	ui.end(ctx)
}

// adaptive_nav_item_scope opens one clickable navigation destination inside
// `adaptive_nav_scope`, adapting its layout to the active chrome (vertical
// item for Bottom_Bar/Nav_Rail, full-width stadium row for Permanent_Drawer).
// Callers declare arbitrary child widgets (icons, badges, labels) inside.
// Returns `(clicked, open)`.
@(deferred_in = adaptive_nav_item_scope_end)
adaptive_nav_item_scope :: proc(
	ctx:      ^ui.Context,
	key:      u64,
	selected: bool,
	label:    string = "",
) -> (clicked: bool, open: bool) {
	th := current_scheme(ctx)
	kind := current_scaffold_kind(ctx)
	sig := ui.signal(ctx, key)
	clicked = sig.left_clicked
	sem_states := ui.Sem_State{}
	if selected { sem_states |= {.Selected} }

	switch kind {
	case .Permanent_Drawer:
		bg := selected ? th.secondary_container : ui.Packed_Color(0)
		bg = state_layer_bg(ctx, key, bg, th.on_surface, sig)
		ui.row(ctx, ui.Options{
			key       = key,
			width     = ui.fill(),
			height    = ui.fixed(ui.dp(ctx, 48)),
			pad       = ui.dp_pad_xy(ctx, 16, 0),
			gap       = ui.dp(ctx, 12),
			cross     = .Center,
			bg        = bg,
			radius    = ui.dp(ctx, 24),
			clickable = true,
			focusable = true,
			sem       = {role = .Tab, label = label, states = sem_states},
		})
	case .Bottom_Bar, .Nav_Rail:
		bg := selected ? th.secondary_container : ui.Packed_Color(0)
		bg = state_layer_bg(ctx, key, bg, th.on_surface, sig)
		w := kind == .Bottom_Bar ? ui.grow() : ui.fill()
		ui.column(ctx, ui.Options{
			key       = key,
			width     = w,
			height    = ui.fixed(ui.dp(ctx, 56)),
			pad       = ui.dp_pad_xy(ctx, 8, 4),
			gap       = ui.dp(ctx, 2),
			justify   = .Center,
			cross     = .Center,
			bg        = bg,
			radius    = ui.dp(ctx, 16),
			clickable = true,
			focusable = true,
			sem       = {role = .Tab, label = label, states = sem_states},
		})
	}
	return clicked, true
}

adaptive_nav_item_scope_end :: proc(ctx: ^ui.Context, _: u64, _: bool, _: string = "") {
	ui.end(ctx)
}

// --- Adaptive List-Detail ---

// List_Detail_Opts configures `list_detail_scope`.
List_Detail_Opts :: struct {
	list_width_dp: f32,  // list pane width on Expanded two-pane; 0 -> 360 dp
	force_single:  bool, // always use single-pane layout even on Expanded
}

@(private = "file")
LIST_DETAIL_EXT :: u64(0x4D335F4C445F4558)

@(private = "file")
List_Detail_Node :: struct {
	parent:        ^List_Detail_Node,
	key:           u64,
	two_pane:      bool,
	has_detail:    bool,
	list_width_dp: f32,
	list_emitted:  bool,
}

// list_detail_two_pane reports whether the enclosing `list_detail_scope` is
// currently showing both panes side by side.
list_detail_two_pane :: proc(ctx: ^ui.Context) -> bool {
	if n := cast(^List_Detail_Node)ui.context_ext_get(ctx, LIST_DETAIL_EXT); n != nil {
		return n.two_pane
	}
	return window_size_class(ctx) == .Expanded
}

// list_detail_scope opens an adaptive list-detail container: side-by-side
// two-pane on `.Expanded` viewports, single-pane on `.Compact`/`.Medium`.
@(deferred_in = list_detail_scope_end)
list_detail_scope :: proc(
	ctx:        ^ui.Context,
	key:        u64,
	has_detail: bool,
	opts:       List_Detail_Opts = {},
) -> bool {
	n := new(List_Detail_Node, ui.frame_allocator(ctx))
	n.parent = cast(^List_Detail_Node)ui.context_ext_get(ctx, LIST_DETAIL_EXT)
	n.key = key
	n.two_pane = !opts.force_single && window_size_class(ctx) == .Expanded
	n.has_detail = has_detail
	n.list_width_dp = opts.list_width_dp > 0 ? opts.list_width_dp : 360
	ui.context_ext_set(ctx, LIST_DETAIL_EXT, n)

	ui.row(ctx, ui.Options{
		key    = key,
		width  = ui.fill(),
		height = ui.fill(),
	})
	return true
}

list_detail_scope_end :: proc(ctx: ^ui.Context, _: u64, _: bool, _: List_Detail_Opts = {}) {
	ui.end(ctx)
	if n := cast(^List_Detail_Node)ui.context_ext_get(ctx, LIST_DETAIL_EXT); n != nil {
		ui.context_ext_set(ctx, LIST_DETAIL_EXT, n.parent)
	}
}

// list_detail_list opens the list pane when visible (always in two-pane mode;
// when `!has_detail` in single-pane mode).
@(deferred_in = list_detail_list_end)
list_detail_list :: proc(ctx: ^ui.Context) -> bool {
	n := cast(^List_Detail_Node)ui.context_ext_get(ctx, LIST_DETAIL_EXT)
	if n == nil { return false }
	if !n.two_pane && n.has_detail { return false }
	w := n.two_pane ? ui.fixed(ui.dp(ctx, n.list_width_dp)) : ui.fill()
	ui.column(ctx, ui.Options{
		key    = ui.key_from(n.key, "list"),
		width  = w,
		height = ui.fill(),
	})
	n.list_emitted = true
	return true
}

list_detail_list_end :: proc(ctx: ^ui.Context) {
	n := cast(^List_Detail_Node)ui.context_ext_get(ctx, LIST_DETAIL_EXT)
	if n == nil || (!n.two_pane && n.has_detail) { return }
	ui.end(ctx)
	if n.two_pane {
		divider(ctx, true)
	}
}

// list_detail_detail opens the detail pane when visible (always in two-pane
// mode; when `has_detail` in single-pane mode).
@(deferred_in = list_detail_detail_end)
list_detail_detail :: proc(ctx: ^ui.Context) -> bool {
	n := cast(^List_Detail_Node)ui.context_ext_get(ctx, LIST_DETAIL_EXT)
	if n == nil { return false }
	if !n.two_pane && !n.has_detail { return false }
	ui.column(ctx, ui.Options{
		key    = ui.key_from(n.key, "detail"),
		width  = ui.grow(),
		height = ui.fill(),
	})
	return true
}

list_detail_detail_end :: proc(ctx: ^ui.Context) {
	n := cast(^List_Detail_Node)ui.context_ext_get(ctx, LIST_DETAIL_EXT)
	if n == nil || (!n.two_pane && !n.has_detail) { return }
	ui.end(ctx)
}
