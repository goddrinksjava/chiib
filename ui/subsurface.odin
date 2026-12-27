package ui

import "base:runtime"
import r "chiib:render"

// Subsurface_Opts selects how a declared subsurface stacks relative to
// the main UI surface. Zero value is .Underlay.
Subsurface_Opts :: struct {
	layer: r.Subsurface_Layer,
}

// subsurface attaches a shell-owned child surface to the current open
// box. The declaration is sparse and does not widen Node or Decl.
// Rejects id 0, calls outside an open box, and duplicate ids within the
// same frame: records the frame error and skips the declaration.
subsurface :: proc(ctx: ^Context, id: r.Subsurface_Id, opts := Subsurface_Opts{}, loc := #caller_location) {
	subsurface_declare(ctx, id, 0, 0, opts, loc)
}

// subsurface_fit is subsurface with a post-solve aspect-fit placement:
// the open box should fill its parent and have no children; after solve
// its resolved rect is replaced by the centered aspect-fit rect for
// nat_w x nat_h (same math as ui.texture Fit), so the first frame and
// resizes are exact without previous-frame readbacks.
subsurface_fit :: proc(
	ctx: ^Context, id: r.Subsurface_Id, nat_w, nat_h: Px,
	opts := Subsurface_Opts{}, loc := #caller_location,
) {
	if !(nat_w > 0) || !(nat_h > 0) || !is_finite(nat_w) || !is_finite(nat_h) {
		record_error(ctx, .Layout_Contract, loc)
		return
	}
	subsurface_declare(ctx, id, nat_w, nat_h, opts, loc)
}

@(private = "file")
subsurface_declare :: proc(
	ctx: ^Context, id: r.Subsurface_Id, fit_w, fit_h: Px,
	opts: Subsurface_Opts, loc: runtime.Source_Code_Location,
) {
	if layout_mutation_blocked(ctx) { return }
	if id == r.INVALID_SUBSURFACE {
		record_error(ctx, .Layout_Contract, loc)
		return
	}
	if len(ctx.open) == 0 {
		record_error(ctx, .Unbalanced, loc)
		return
	}
	t := cur_tree(ctx)
	for e in t.subsurfaces {
		if e.id == id {
			record_error(ctx, .Duplicate_Subsurface, loc)
			return
		}
	}
	node := ctx.open[len(ctx.open)-1]
	t.nodes[node].flags |= 1 << u32(Node_Flag.Has_Subsurface)
	append(&t.subsurfaces, Subsurface_Decl_Entry{
		node = node,
		id = id,
		layer = opts.layer,
		fit_w = fit_w,
		fit_h = fit_h,
	})
}

// Subsurface_Decl_Entry is one per-frame subsurface declaration stored
// on Frame_Tree in node preorder; the walk emits its placement.
Subsurface_Decl_Entry :: struct {
	node:  i32,
	id:    r.Subsurface_Id,
	layer: r.Subsurface_Layer,
	fit_w: Px, // >0: post-solve aspect-fit natural size (subsurface_fit)
	fit_h: Px,
}


// subsurface_update_fit applies subsurface_fit declarations after solve:
// rewrites each fit box's rect to texture_fit_rect(parent-relative box,
// natural size, .Fit). Called from end_frame before walk.
@(private)
subsurface_update_fit :: proc(ctx: ^Context) {
	tt := cur_tree(ctx)
	for e in tt.subsurfaces {
		if !(e.fit_w > 0) || !(e.fit_h > 0) { continue }
		if e.node < 0 || int(e.node) >= len(tt.nodes) { continue }
		dst, _ := texture_fit_rect(tt.rects[e.node], e.fit_w, e.fit_h, .Fit)
		tt.rects[e.node] = dst
	}
}
