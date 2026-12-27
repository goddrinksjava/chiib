package ui

// Dev-mode debug naming, source-location side-table, and read-only box-model
// hit picking (docs/design/plan-diagnostics-inspector.md §§2, 3.3).
//
// When compiled without `-define:CHIIB_INSPECT=true`, all write helpers compile
// down to no-ops with zero runtime overhead. Struct fields on Frame_Tree and
// Context stay unconditional so hot-reload ABI layouts remain fixed.

import "base:runtime"

// CHIIB_INSPECT enables dev diagnostics instrumentation (debug names, pass
// timings, profile spans, capture hooks) when set via `-define:CHIIB_INSPECT=true`.
CHIIB_INSPECT :: #config(CHIIB_INSPECT, false)

// Debug_Node_Info records an optional display name and caller source location
// for one node in a Frame_Tree. Stored in Frame_Tree.debug_nodes sorted and
// unique by `node`. Dynamic names live in tree.text_bytes by offset/len so
// subsequent label appends cannot dangle pointers.
Debug_Node_Info :: struct {
	node:        i32,
	static_name: string,                       // non-empty when set via debug_name_static
	text_off:    i32,                          // byte offset into tree.text_bytes (-1 if static)
	text_len:    i32,                          // byte length into tree.text_bytes
	loc:         runtime.Source_Code_Location, // captured automatically when available
}

// debug_node_name resolves the display name of `info` from its owning `tree`.
debug_node_name :: proc(tree: ^Frame_Tree, info: Debug_Node_Info) -> string {
	if tree != nil && info.text_off >= 0 && info.text_len > 0 {
		end := int(info.text_off) + int(info.text_len)
		if int(info.text_off) >= 0 && end <= len(tree.text_bytes) {
			return string(tree.text_bytes[info.text_off:end])
		}
	}
	return info.static_name
}

// debug_node_find looks up `node` in `tree.debug_nodes` by binary search.
// Returns (info, true) when present. Called by inspector UI, never layout/paint.
debug_node_find :: proc(tree: ^Frame_Tree, node: i32) -> (Debug_Node_Info, bool) {
	if tree == nil || node < 0 { return {}, false }
	ds := tree.debug_nodes[:]
	lo, hi := 0, len(ds)
	for lo < hi {
		mid := lo + (hi - lo) / 2
		if ds[mid].node < node {
			lo = mid + 1
		} else {
			hi = mid
		}
	}
	if lo < len(ds) && ds[lo].node == node {
		return ds[lo], true
	}
	return {}, false
}

@(private = "file")
debug_resolve_target :: proc(ctx: ^Context, node: i32) -> (i32, bool) {
	if ctx == nil || !ctx.inspect_enabled { return -1, false }
	t := cur_tree(ctx)
	target := node
	if target < 0 {
		if len(ctx.open) == 0 { return -1, false }
		target = ctx.open[len(ctx.open)-1]
	}
	if target < 0 || int(target) >= len(t.nodes) { return -1, false }
	return target, true
}

@(private = "package")
debug_nodes_upsert :: proc(t: ^Frame_Tree, info: Debug_Node_Info) {
	n := len(t.debug_nodes)
	if n == 0 || info.node > t.debug_nodes[n-1].node {
		append(&t.debug_nodes, info)
		return
	}
	if info.node == t.debug_nodes[n-1].node {
		t.debug_nodes[n-1] = info
		return
	}
	// Out-of-order parent naming (e.g. naming an open container after a child
	// was already named): binary search and overwrite or sorted-insert.
	lo, hi := 0, n
	for lo < hi {
		mid := lo + (hi - lo) / 2
		if t.debug_nodes[mid].node < info.node {
			lo = mid + 1
		} else {
			hi = mid
		}
	}
	if lo < n && t.debug_nodes[lo].node == info.node {
		t.debug_nodes[lo] = info
		return
	}
	append(&t.debug_nodes, Debug_Node_Info{})
	for i := n; i > lo; i -= 1 {
		t.debug_nodes[i] = t.debug_nodes[i-1]
	}
	t.debug_nodes[lo] = info
}

// debug_name_static attaches a compile-time/static name to `node` (when >= 0)
// or the currently open container (when node < 0) with zero copies.
// No-op unless CHIIB_INSPECT is true, ctx.inspect_enabled is true, and target is valid.
debug_name_static :: proc(ctx: ^Context, name: string, node: i32 = -1, loc := #caller_location) {
	when CHIIB_INSPECT {
		target, ok := debug_resolve_target(ctx, node)
		if !ok { return }
		t := cur_tree(ctx)
		debug_nodes_upsert(t, Debug_Node_Info{
			node        = target,
			static_name = name,
			text_off    = -1,
			text_len    = 0,
			loc         = loc,
		})
	}
}

// debug_name_copy copies `name` into tree.text_bytes (stored by offset/len)
// and attaches it to `node` (when >= 0) or the currently open container
// (when node < 0). Safe for fmt.tprintf or stack-allocated strings.
// No-op unless CHIIB_INSPECT is true, ctx.inspect_enabled is true, and target is valid.
debug_name_copy :: proc(ctx: ^Context, name: string, node: i32 = -1, loc := #caller_location) {
	when CHIIB_INSPECT {
		target, ok := debug_resolve_target(ctx, node)
		if !ok { return }
		t := cur_tree(ctx)
		off := i32(-1)
		length := i32(0)
		if len(name) > 0 {
			off = i32(len(t.text_bytes))
			length = i32(len(name))
			for i in 0 ..< len(name) {
				append(&t.text_bytes, name[i])
			}
		}
		debug_nodes_upsert(t, Debug_Node_Info{
			node        = target,
			static_name = "",
			text_off    = off,
			text_len    = length,
			loc         = loc,
		})
	}
}

// debug_name_last_static attaches a static name to the most recently declared
// node (container or leaf). No-op when no node has been declared this frame.
debug_name_last_static :: proc(ctx: ^Context, name: string, loc := #caller_location) {
	when CHIIB_INSPECT {
		if ctx == nil || !ctx.inspect_enabled { return }
		t := cur_tree(ctx)
		if len(t.nodes) == 0 { return }
		debug_name_static(ctx, name, i32(len(t.nodes) - 1), loc)
	}
}

// debug_name_last_copy copies `name` into tree.text_bytes and attaches it to
// the most recently declared node (container or leaf).
debug_name_last_copy :: proc(ctx: ^Context, name: string, loc := #caller_location) {
	when CHIIB_INSPECT {
		if ctx == nil || !ctx.inspect_enabled { return }
		t := cur_tree(ctx)
		if len(t.nodes) == 0 { return }
		debug_name_copy(ctx, name, i32(len(t.nodes) - 1), loc)
	}
}

// inspect_hit_pick returns the topmost node index at physical screen point
// `pos` in `pt` using geometry-only inspector box-pick rules:
//   - skips Node_Flag.Hidden
//   - when include_layout_boxes is true (default), includes anonymous,
//     Disabled, Inert_Pointer, and Hit_Mode.Ignore boxes (traversing .Ignore subtrees)
//   - when include_layout_boxes is false, skips anonymous, Disabled,
//     Inert_Pointer, Hit_Mode.Pass, and Hit_Mode.Ignore subtrees
//   - checks ancestor Clip_Mode.Local/.Bound and Floating stamp_clip
//   - tie-breaks by highest (z, level, depth, node_index)
// Returns -1 when nothing is hit.
inspect_hit_pick :: proc(pt: ^Frame_Tree, pos: Vec2, include_layout_boxes := true) -> i32 {
	if pt == nil || len(pt.nodes) == 0 { return -1 }
	best_node: i32 = -1
	best_z: u32 = 0
	best_level: u32 = 0
	best_depth: i32 = -1
	i := 0
	for i < len(pt.nodes) {
		n := &pt.nodes[i]
		if node_flag(n, .Hidden) {
			i += 1
			continue
		}
		hdr := pt.decl[i].header
		if !include_layout_boxes {
			hit_mode := Hit_Mode(u8((hdr >> 13) & 3))
			if hit_mode == .Ignore {
				if pt.ends[i] > i32(i) {
					i = int(pt.ends[i])
					continue
				}
				i += 1
				continue
			}
			if node_flag(n, .Disabled) || node_flag(n, .Inert_Pointer) || n.key == 0 || hit_mode == .Pass {
				i += 1
				continue
			}
		}
		rc := pt.rects[i]
		if pos.x < rc.x || pos.y < rc.y || pos.x >= rc.x + rc.w || pos.y >= rc.y + rc.h {
			i += 1
			continue
		}
		clipped := false
		anc := n.parent
		if node_flag(n, .Floating) {
			if pd := node_pos_decor(pt, i32(i)); pd != nil {
				anc = pd.stamp_clip
			} else {
				anc = -1
			}
		}
		for anc >= 0 {
			if node_flag(&pt.nodes[anc], .Floating) {
				if pd := node_pos_decor(pt, anc); pd != nil {
					anc = pd.stamp_clip
				} else {
					anc = -1
				}
				continue
			}
			ahdr := pt.decl[anc].header
			cmode := Clip_Mode((ahdr >> 15) & 3)
			if cmode == .Local || cmode == .Bound {
				ar := pt.rects[anc]
				if pos.x < ar.x || pos.y < ar.y || pos.x >= ar.x + ar.w || pos.y >= ar.y + ar.h {
					clipped = true
					break
				}
			}
			anc = pt.nodes[anc].parent
		}
		if clipped {
			i += 1
			continue
		}
		depth := node_depth(pt, i32(i))
		z := u32(pt.zs[i])
		level := node_level(pt, i32(i))
		if best_node < 0 || z > best_z || (z == best_z && (level > best_level || (level == best_level && (depth > best_depth || (depth == best_depth && i32(i) > best_node))))) {
			best_node = i32(i)
			best_z = z
			best_level = level
			best_depth = depth
		}
		i += 1
	}
	return best_node
}

// overlay_pointer_hit reports whether physical screen point `pos` lands on an
// interactive/blocking box (clickable or Hit_Mode.Stop) in `ctx`'s last solved
// frame tree. Used by compositor-style overlay routing in chiib:shell.
overlay_pointer_hit :: proc(ctx: ^Context, pos: Vec2) -> bool {
	if ctx == nil { return false }
	pt := cur_tree(ctx)
	if ctx.in_frame { pt = prev_tree(ctx) }
	_, node := hit_claimant(ctx, pt, pos)
	return node >= 0
}
