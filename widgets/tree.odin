package widgets

// Hierarchical tree view supporting both:
// 1) Virtualized flat pre-order slices via `tree(...)` (for 10k+ nodes).
// 2) Scoped animated branches via `tree_branch_begin`/`tree_branch_end` and
//    `tree_leaf` (smooth height + alpha subtree reveal/collapse).
//
// Rows carry no opinionated built-in arrow or dot; callers supply an optional
// `Tree_Leading_Proc` slot to render rotating chevrons, folder/file icons,
// language badges, etc. Indent guide lines are drawn for nested levels
// (never for root depth 0).

import ui "chiib:ui"
import t "chiib:text"

// Tree_Leading_Proc declares a custom element to the left of a tree row's
// label (e.g. animated chevron, folder icon, file-type icon). `open_k` is the
// branch's animated 0..1 open progress (0 for leaves).
Tree_Leading_Proc :: #type proc(
	ctx: ^ui.Context,
	open_k: f32,
	expanded: bool,
	selected: bool,
	user: rawptr,
)

// Tree_Content_Proc renders custom row content after indent guides and the
// optional `leading` slot, replacing the default single label + badge.
Tree_Content_Proc :: #type proc(
	ctx: ^ui.Context,
	selected: bool,
	hovered: bool,
	user: rawptr,
)

// Tree_Node_View describes one visible row in a pre-order flattened tree.
Tree_Node_View :: struct {
	id:           u64,
	depth:        i32,
	label:        string,
	badge:        string,
	has_children: bool,
	expanded:     bool,
	selected:     bool,
	leading:      Tree_Leading_Proc,
	leading_user: rawptr,
	draw_content: Tree_Content_Proc,
	content_user: rawptr,
}

// Tree_State holds persistent scroll and vlist state for a tree widget.
Tree_State :: struct {
	scroll: ui.Scroll_State,
	vlist:  ui.VList_State,
}

// Tree_Outcome reports the interaction edge from a tree call.
Tree_Outcome :: struct {
	selected_id: u64,
	toggled_id:  u64,
	hovered_id:  u64,
}

// Tree_Style configures a tree widget's appearance. Lengths are physical Px.
Tree_Style :: struct {
	bg:           ui.Packed_Color,
	border:       ui.Packed_Color,
	border_w:     ui.Px,
	guide_color:  ui.Packed_Color,
	row_hover_bg: ui.Packed_Color,
	row_sel_bg:   ui.Packed_Color,
	text:         ui.Packed_Color,
	text_dim:     ui.Packed_Color,
	accent:       ui.Packed_Color,
	row_h:        ui.Px,
	indent_px:    ui.Px,
	pad_x:        ui.Px,
	radius:       ui.Px,
	font:         t.Font_Id,
	font_size:    ui.Px,
	half_life_ms: f32,
}

// tree_style_themed returns a tree style derived from `theme`, scaled for `ctx`.
tree_style_themed :: proc(ctx: ^ui.Context, theme: ^Theme) -> Tree_Style {
	c := theme.colors
	return Tree_Style{
		bg           = c.surface,
		border       = c.border,
		border_w     = max(ui.dp(ctx, theme.shapes.border_w), 1),
		guide_color  = with_alpha(c.border_raised, 120),
		row_hover_bg = c.surface_hover,
		row_sel_bg   = c.surface_selected,
		text         = c.on_surface,
		text_dim     = c.on_surface_dim,
		accent       = c.accent,
		row_h        = ui.dp(ctx, 28),
		indent_px    = ui.dp(ctx, 18),
		pad_x        = ui.dp(ctx, theme.spacing.s + 2),
		radius       = ui.dp(ctx, theme.shapes.radius_s),
		font         = theme.fonts.body,
		font_size    = ui.dp(ctx, theme.text.small),
		half_life_ms = 60,
	}
}

// tree_style_default resolves a tree style from active theme/scopes.
tree_style_default :: proc(ctx: ^ui.Context) -> Tree_Style {
	theme := current_theme_ptr(ctx)
	st := tree_style_themed(ctx, theme)
	st.font = resolve_text_font(ctx, 0, theme)
	st.font_size = resolve_font_size(ctx, 0, theme, st.font_size)
	apply_scope_overrides(ctx, text_color = &st.text, bg = &st.bg, border = &st.border, border_w = &st.border_w, radius = &st.radius)
	return st
}

// tree_state_destroy releases storage owned by `st`.
tree_state_destroy :: proc(st: ^Tree_State) {
	ui.vlist_free(&st.vlist)
}

// tree_indent_guides emits a fixed-width indent spacer (`depth * indent_px`)
// with vertical guide hairlines for nested levels `1..<depth` (skipping root
// level 0 so the tree root has no guide line).
@(private = "file")
tree_indent_guides :: proc(ctx: ^ui.Context, depth: i32, indent: ui.Px, guide_col: ui.Packed_Color) {
	if depth <= 0 { return }
	w := ui.Px(f32(depth) * f32(indent))
	Draw_G :: struct {
		depth:  i32,
		indent: ui.Px,
		col:    ui.Packed_Color,
	}
	dg := Draw_G{depth = depth, indent = indent, col = guide_col}
	draw_fn := proc(dl: ^ui.Draw_List, rect: ui.Rect, user: rawptr) {
		d := (^Draw_G)(user)
		if d.depth < 2 { return }
		col := ui.linear(d.col)
		// Level 0 (root) gets no vertical line; draw guides for nested
		// ancestor branches (1..<depth) centered under each branch's slot.
		for lvl: i32 = 1; lvl < d.depth; lvl += 1 {
			x := f32(lvl) * f32(d.indent) + f32(d.indent) * 0.45
			ui.dl_line(dl, {ui.Px(x), 0}, {ui.Px(x), rect.h}, col, 1)
		}
	}
	ui.custom_draw_val(ctx, ui.Options{
		width = ui.sizing_fixed(w),
		height = ui.sizing_fill(1),
		hit = .Ignore,
	}, draw_fn, dg)
}

// tree_branch_begin declares an expandable tree branch row and smoothly
// animates its child subtree's height and opacity on both expand and collapse.
// Pass `leading` to render a custom left element (chevron, folder icon, etc.).
// When `show_children` is true, declare children and close with tree_branch_end.
tree_branch_begin :: proc(
	ctx: ^ui.Context,
	key: u64,
	label: string,
	depth: i32,
	open: ^bool,
	selected := false,
	count_badge := "",
	leading: Tree_Leading_Proc = nil,
	leading_user: rawptr = nil,
	style: Tree_Style = {},
) -> (show_children: bool, clicked: bool) {
	assert(key != 0, "tree_branch_begin requires a key")
	assert(open != nil, "tree_branch_begin requires an open pointer")
	sty := merge_style(style, tree_style_default(ctx))

	row_key := ui.key_from(key, "row")
	body_key := ui.key_from(key, "body")
	sig := ui.signal(ctx, row_key)
	if sig.hovering { ui.cursor_request(ctx, .Hand) }
	if sig.left_clicked || sig.activated {
		open^ = !open^
		clicked = true
	}

	hk := ui.anim(ctx, ui.key_from(key, "hover"), sig.hovering ? 1.0 : 0.0, 1000.0 / 60.0, 0.005)
	if hk != (sig.hovering ? 1.0 : 0.0) { ui.wake_next_frame(ctx) }

	target: f32 = open^ ? 1.0 : 0.0
	k := ui.anim(ctx, ui.key_from(key, "open"), target, sty.half_life_ms, 0.005)
	if k != target { ui.wake_next_frame(ctx) }

	bg := selected ? sty.row_sel_bg : blend_packed(0, sty.row_hover_bg, hk)
	sem_states: ui.Sem_State
	if selected { sem_states |= {.Selected} }
	if open^ { sem_states |= {.Expanded} }

	ui.column(ctx, ui.Options{
		key = key,
		width = ui.sizing_fill(1),
		height = ui.sizing_fit(),
	})

	ui.row(ctx, ui.Options{
		key = row_key,
		width = ui.sizing_fill(1),
		height = ui.sizing_fixed(sty.row_h),
		bg = bg,
		radius = sty.radius,
		pad = {sty.pad_x, 0, sty.pad_x, 0},
		gap = ui.dp(ctx, 6),
		cross = .Center,
		clickable = true,
		focusable = true,
		sem = ui.Sem_Opts{role = .List_Item, label = label, states = sem_states},
	})
	tree_indent_guides(ctx, depth, sty.indent_px, sty.guide_color)
	if leading != nil {
		leading(ctx, k, open^, selected, leading_user)
	}
	ui.label(ctx, label, ui.Options{
		font = sty.font,
		font_size = sty.font_size,
		text_color = sty.text,
		wrap = .None,
		ellipsize = true,
		width = ui.sizing_fill(1),
		no_select = true,
		hit = .Ignore,
	})
	if count_badge != "" {
		badge(ctx, count_badge, selected ? .Accent : .Neutral)
	}
	ui.end(ctx) // row

	if !open^ && k <= 0 {
		ui.end(ctx) // outer branch column
		return false, clicked
	}

	ui.push_alpha(ctx, k)
	height_scale_begin(ctx, k)
	ui.column(ctx, ui.Options{
		key = body_key,
		width = ui.sizing_fill(1),
		height = ui.sizing_fit(),
		gap = ui.dp(ctx, 1),
	})
	return true, clicked
}

// tree_branch_end closes a subtree opened when tree_branch_begin returned true.
tree_branch_end :: proc(ctx: ^ui.Context) {
	ui.end(ctx) // body
	ui.end(ctx) // clip wrapper
	ui.pop_alpha(ctx)
	ui.end(ctx) // outer branch column
}

// tree_leaf declares one selectable leaf row inside a tree or tree_branch.
// Pass `leading` to render a custom left element (e.g. file-type icon).
tree_leaf :: proc(
	ctx: ^ui.Context,
	key: u64,
	label: string,
	depth: i32,
	selected := false,
	trailing := "",
	leading: Tree_Leading_Proc = nil,
	leading_user: rawptr = nil,
	style: Tree_Style = {},
) -> bool {
	assert(key != 0, "tree_leaf requires a key")
	sty := merge_style(style, tree_style_default(ctx))
	sig := ui.signal(ctx, key)
	if sig.hovering { ui.cursor_request(ctx, .Hand) }
	hk := ui.anim(ctx, ui.key_from(key, "hover"), sig.hovering ? 1.0 : 0.0, 1000.0 / 60.0, 0.005)
	if hk != (sig.hovering ? 1.0 : 0.0) { ui.wake_next_frame(ctx) }

	bg := selected ? sty.row_sel_bg : blend_packed(0, sty.row_hover_bg, hk)
	ui.row(ctx, ui.Options{
		key = key,
		width = ui.sizing_fill(1),
		height = ui.sizing_fixed(sty.row_h),
		bg = bg,
		radius = sty.radius,
		pad = {sty.pad_x, 0, sty.pad_x, 0},
		gap = ui.dp(ctx, 6),
		cross = .Center,
		clickable = true,
		focusable = true,
		sem = ui.Sem_Opts{
			role = .List_Item,
			label = label,
			states = selected ? ui.Sem_State{.Selected} : ui.Sem_State{},
		},
	})
	tree_indent_guides(ctx, depth, sty.indent_px, sty.guide_color)
	if leading != nil {
		leading(ctx, 0, false, selected, leading_user)
	}
	ui.label(ctx, label, ui.Options{
		font = sty.font,
		font_size = sty.font_size,
		text_color = selected ? sty.text : sty.text_dim,
		wrap = .None,
		ellipsize = true,
		width = ui.sizing_fill(1),
		no_select = true,
		hit = .Ignore,
	})
	if trailing != "" {
		badge(ctx, trailing, .Neutral)
	}
	ui.end(ctx)
	return sig.left_clicked || sig.activated
}

@(private = "file")
tree_node_id_at :: proc(i: i32, user: rawptr) -> u64 {
	nodes := (^[]Tree_Node_View)(user)^
	if i < 0 || int(i) >= len(nodes) { return 0 }
	return nodes[i].id
}

// tree renders a virtualized hierarchical tree over a flat pre-order slice
// of visible nodes. Handles Up/Down selection, Right expand/descend, and
// Left collapse/ascend when focused.
tree :: proc(
	ctx: ^ui.Context,
	key: u64,
	st: ^Tree_State,
	nodes: []Tree_Node_View,
	style: Tree_Style = {},
	loc := #caller_location,
) -> (out: Tree_Outcome) {
	assert(key != 0, "tree requires a key")
	assert(st != nil, "tree requires state")
	sty := merge_style(style, tree_style_default(ctx))

	scroll_key := ui.key_from(key, "scroll")
	vp_w: ui.Px = 0
	vp_h := ui.dp(ctx, 300)
	if pr, ok := ui.last_rect(ctx, scroll_key); ok {
		if pr.w > 0 { vp_w = pr.w }
		if pr.h > 0 { vp_h = pr.h }
	}
	row_w := vp_w > 0 ? ui.sizing_fixed(vp_w) : ui.sizing_fill(1)

	// Keyboard navigation when tree holds focus.
	focused := !ui.scope_disabled(ctx) && !ui.inert_has(ctx, .Keyboard) && ctx.focus_id_prev == key
	if focused && len(nodes) > 0 {
		sel_i := -1
		for n, i in nodes {
			if n.selected { sel_i = i; break }
		}
		if ui.key_press(ctx, key, .Down, 0, 0) {
			nxt := sel_i < 0 ? 0 : min(sel_i + 1, len(nodes) - 1)
			out.selected_id = nodes[nxt].id
			ui.vlist_reveal(&st.vlist, &st.scroll, i32(nxt))
		} else if ui.key_press(ctx, key, .Up, 0, 0) {
			nxt := sel_i < 0 ? 0 : max(sel_i - 1, 0)
			out.selected_id = nodes[nxt].id
			ui.vlist_reveal(&st.vlist, &st.scroll, i32(nxt))
		} else if sel_i >= 0 && ui.key_press(ctx, key, .Right, 0, 0) {
			cur := nodes[sel_i]
			if cur.has_children && !cur.expanded {
				out.toggled_id = cur.id
			} else if cur.has_children && cur.expanded && sel_i + 1 < len(nodes) && nodes[sel_i + 1].depth > cur.depth {
				out.selected_id = nodes[sel_i + 1].id
			}
		} else if sel_i >= 0 && ui.key_press(ctx, key, .Left, 0, 0) {
			cur := nodes[sel_i]
			if cur.has_children && cur.expanded {
				out.toggled_id = cur.id
			} else if cur.depth > 0 {
				for p := sel_i - 1; p >= 0; p -= 1 {
					if nodes[p].depth < cur.depth {
						out.selected_id = nodes[p].id
						break
					}
				}
			}
		}
	}

	ui.column(ctx, ui.Options{
		key = key,
		width = ui.sizing_fill(1),
		height = ui.sizing_fill(1),
		bg = sty.bg,
		border = sty.border,
		border_w = sty.border_w,
		radius = sty.radius,
		pad = ui.dp_inset(ctx, 4, 4, 4, 4),
		clip = .Local,
		focusable = true,
		sem = ui.Sem_Opts{role = .Tree, label = "Tree"},
	})
	ui.debug_name_static(ctx, "tree", loc = loc)

	sopts := ui.Scroll_Opts{
		key = scroll_key,
		width = ui.sizing_fill(1),
		height = ui.sizing_fill(1),
		axes = {.Y},
	}
	panel := ui.scroll_begin(ctx, sopts, &st.scroll)
	nodes_copy := nodes
	first, last := ui.vlist_begin(ctx, &st.vlist, &st.scroll, vp_h, i32(len(nodes)), tree_node_id_at, u64(len(nodes)), sty.row_h, &nodes_copy)

	for i := first; i < last; i += 1 {
		nv := nodes[i]
		rk := ui.vlist_row_key(&st.vlist, nv.id)
		tog_k := ui.key_from(rk, "tog")
		sig := ui.signal(ctx, rk)
		tog_sig := nv.has_children && nv.leading != nil ? ui.signal(ctx, tog_k) : ui.Signal{}
		row_hover := sig.hovering || tog_sig.hovering
		if row_hover {
			ui.cursor_request(ctx, .Hand)
			out.hovered_id = nv.id
		}
		if tog_sig.left_clicked {
			out.toggled_id = nv.id
			ui.set_focus(ctx, key)
		} else if sig.left_clicked {
			out.selected_id = nv.id
			ui.set_focus(ctx, key)
			if sig.double_clicked && nv.has_children {
				out.toggled_id = nv.id
			}
		}

		hk := ui.anim(ctx, ui.key_from(rk, "hover"), row_hover ? 1.0 : 0.0, 1000.0 / 60.0, 0.005)
		if hk != (row_hover ? 1.0 : 0.0) { ui.wake_next_frame(ctx) }
		bg := nv.selected ? sty.row_sel_bg : blend_packed(0, sty.row_hover_bg, hk)

		open_k: f32 = 0
		if nv.has_children {
			tgt: f32 = nv.expanded ? 1.0 : 0.0
			open_k = ui.anim(ctx, ui.key_from(rk, "open"), tgt, sty.half_life_ms, 0.005)
			if open_k != tgt { ui.wake_next_frame(ctx) }
		}

		sem_states: ui.Sem_State
		if nv.selected { sem_states |= {.Selected} }
		if nv.has_children && nv.expanded { sem_states |= {.Expanded} }

		ui.row(ctx, ui.Options{
			key = rk,
			width = row_w,
			height = ui.sizing_fixed(sty.row_h),
			bg = bg,
			radius = sty.radius,
			pad = {sty.pad_x, 0, sty.pad_x, 0},
			gap = ui.dp(ctx, 6),
			cross = .Center,
			clickable = true,
			sem = ui.Sem_Opts{
				role = .List_Item,
				label = nv.label,
				states = sem_states,
			},
		})
		ui.debug_name_static(ctx, "tree_row", loc = loc)
		_ = ui.box(ctx, ui.Options{
			width  = ui.sizing_fixed(2),
			height = ui.sizing_fixed(max(sty.row_h - ui.dp(ctx, 10), 8)),
			bg     = nv.selected ? sty.accent : 0,
			radius = 1,
			hit    = .Ignore,
		})
		tree_indent_guides(ctx, nv.depth, sty.indent_px, sty.guide_color)
		if nv.leading != nil {
			if nv.has_children {
				if ui.row_scope(ctx, ui.Options{
					key       = tog_k,
					width     = ui.sizing_fit(),
					height    = ui.sizing_fit(),
					pad       = ui.dp_inset(ctx, 2, 2, 2, 2),
					radius    = ui.dp(ctx, 3),
					bg        = tog_sig.hovering ? with_alpha(sty.text, 24) : 0,
					clickable = true,
					hit       = .Stop,
					cross     = .Center,
				}) {
					nv.leading(ctx, open_k, nv.expanded, nv.selected, nv.leading_user)
				}
			} else {
				nv.leading(ctx, open_k, nv.expanded, nv.selected, nv.leading_user)
			}
		}
		if nv.draw_content != nil {
			nv.draw_content(ctx, nv.selected, row_hover, nv.content_user)
		} else {
			ui.label(ctx, nv.label, ui.Options{
				font = sty.font,
				font_size = sty.font_size,
				text_color = nv.selected || nv.has_children ? sty.text : sty.text_dim,
				wrap = .None,
				ellipsize = true,
				width = ui.sizing_fill(1),
				no_select = true,
				hit = .Ignore,
			})
			if nv.badge != "" {
				badge(ctx, nv.badge, nv.selected ? .Accent : .Neutral)
			}
		}
		ui.end(ctx)
	}

	ui.vlist_end(ctx, &st.vlist, &st.scroll)
	ui.scrollbar_thumb(ctx, sopts, &st.scroll, true)
	ui.scroll_end(ctx, sopts, &st.scroll, panel)
	ui.end(ctx)
	return out
}
