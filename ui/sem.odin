package ui

// Semantic stream: a flat, preorder snapshot of the
// boxes an app marks with Options.sem, emitted at ui.walk after layout.
// Anonymous semantic boxes are ignored and counted; strings live in a
// capacity-reused byte stream so steady state stays allocation-free.

// Sem_Role is the semantic role an app may attach to a box.
Sem_Role :: enum u8 {
	None,
	Window,
	Panel,
	Button,
	Check_Box,
	Radio,
	Text_Input,
	Text_Area,
	Label,
	List,
	List_Item,
	Menu,
	Menu_Item,
	Dialog,
	Slider,
	Progress_Bar,
	Tab,
	Tab_List,
	Table,
	Tree,
	Scroll_Area,
	Link,
}

// Sem_State_Bit names the semantic states an entry can carry.
Sem_State_Bit :: enum u8 { Focused, Disabled, Checked, Expanded, Selected, Modal, Read_Only }

// Sem_State is the set of semantic states on a box.
Sem_State :: bit_set[Sem_State_Bit; u16]

// Sem_Opts is the semantic declaration block on Options.
// Anonymous boxes emit no semantic entry; key the box (o.key != 0) to
// make it semantic. The walk auto-adds Focused and Disabled; explicit
// states remain on the declaration (Checked, Expanded, Selected, Modal,
// Read_Only).
Sem_Opts :: struct {
	role:        Sem_Role,
	label:       string,
	value:       string,
	states:      Sem_State,
	description: string,
}

// Sem_Entry is one emitted semantic node. Field offsets address
// Context.sem_strings; parent_idx is the nearest semantic ancestor's
// index in Context.sem_entries or -1. rect is the solved physical rect.
Sem_Entry :: struct {
	key:        u64,
	parent_idx: i32,
	role:       Sem_Role,
	states:     Sem_State,
	rect:       Rect,
	label_off:  i32,
	label_len:  i32,
	value_off:  i32,
	value_len:  i32,
	desc_off:   i32,
	desc_len:   i32,
	rects_off:  i32,
	rects_cnt:  i32,
}

// Sem_Decl_Entry is the per-frame declaration stored in Frame_Tree.
// Offsets address Frame_Tree.sem_bytes.
Sem_Decl_Entry :: struct {
	node:      i32,
	role:      Sem_Role,
	states:    Sem_State,
	label_off: i32,
	label_len: i32,
	value_off: i32,
	value_len: i32,
	desc_off:  i32,
	desc_len:  i32,
}

// Sem_Action_Kind is a programmatic semantic action on a keyed box.
Sem_Action_Kind :: enum u8 { Press, Focus }

// Sem_Action is one queued semantic action; consumed at the next
// begin_frame. Focus sets the key as pending focus; Press synthesizes a
// left press+release at the entry's last solved rect center.
Sem_Action :: struct {
	key:  u64,
	kind: Sem_Action_Kind,
}

// Sem_Stack_Entry tracks a semantic container's node end during walk.
Sem_Stack_Entry :: struct {
	end: i32,
	idx: i32,
}

// push_sem_action queues a programmatic semantic action for the next
// begin_frame. A zero key is ignored.
push_sem_action :: proc(ctx: ^Context, key: u64, kind: Sem_Action_Kind) {
	if ctx == nil || key == 0 { return }
	append(&ctx.sem_actions, Sem_Action{key = key, kind = kind})
}

// sem_entries returns the last walked semantic entries (valid until the
// next begin_frame clears them).
sem_entries :: proc(ctx: ^Context) -> []Sem_Entry {
	if ctx == nil { return nil }
	return ctx.sem_entries[:]
}

// sem_rects returns the solved fragment rects for one semantic entry, or
// the single bounding rect when the node is not fragmented.
sem_rects :: proc(ctx: ^Context, e: Sem_Entry) -> []Rect {
	if ctx == nil || e.rects_cnt <= 0 || e.rects_off < 0 { return nil }
	lo := int(e.rects_off)
	hi := lo + int(e.rects_cnt)
	if hi > len(ctx.sem_rects) { return nil }
	return ctx.sem_rects[lo:hi]
}

// sem_label resolves an entry's label string from the context stream.
sem_label :: proc(ctx: ^Context, e: Sem_Entry) -> string {
	if ctx == nil || e.label_len <= 0 { return "" }
	lo := int(e.label_off)
	hi := lo + int(e.label_len)
	if lo < 0 || hi > len(ctx.sem_strings) { return "" }
	return string(ctx.sem_strings[lo:hi])
}

// sem_value resolves an entry's value string from the context stream.
sem_value :: proc(ctx: ^Context, e: Sem_Entry) -> string {
	if ctx == nil || e.value_len <= 0 { return "" }
	lo := int(e.value_off)
	hi := lo + int(e.value_len)
	if lo < 0 || hi > len(ctx.sem_strings) { return "" }
	return string(ctx.sem_strings[lo:hi])
}

// sem_description resolves an entry's description string.
sem_description :: proc(ctx: ^Context, e: Sem_Entry) -> string {
	if ctx == nil || e.desc_len <= 0 { return "" }
	lo := int(e.desc_off)
	hi := lo + int(e.desc_len)
	if lo < 0 || hi > len(ctx.sem_strings) { return "" }
	return string(ctx.sem_strings[lo:hi])
}

// sem_decl_record stores one semantic declaration into the current
// frame tree's sparse streams. Strings are copied into sem_bytes.
sem_decl_record :: proc(ctx: ^Context, t: ^Frame_Tree, node: i32, sem: Sem_Opts, loc := #caller_location) {
	if sem.role == .None { return }
	if node < 0 { return }
	if t.nodes[node].key == 0 {
		ctx.sem_anon_ignored += 1
		if !ctx.sem_anon_loc_set {
			ctx.sem_anon_first_loc = loc
			ctx.sem_anon_loc_set = true
		}
		return
	}
	d := Sem_Decl_Entry{
		node = node,
		role = sem.role,
		states = sem.states,
	}
	d.label_off, d.label_len = sem_bytes_append(t, sem.label)
	d.value_off, d.value_len = sem_bytes_append(t, sem.value)
	d.desc_off, d.desc_len = sem_bytes_append(t, sem.description)
	append(&t.sem_decls, d)
}

@(private = "file")
sem_bytes_append :: proc(t: ^Frame_Tree, s: string) -> (off, length: i32) {
	off = i32(len(t.sem_bytes))
	length = i32(len(s))
	for i in 0..<len(s) { append(&t.sem_bytes, s[i]) }
	return off, length
}

@(private = "file")
sem_strings_append :: proc(dst: ^[dynamic]u8, src: []u8, off, length: i32) -> (out_off, out_len: i32) {
	out_off = i32(len(dst^))
	out_len = length
	if length <= 0 { return out_off, 0 }
	lo := int(off)
	hi := lo + int(length)
	if lo < 0 || hi > len(src) { return out_off, 0 }
	for i in lo..<hi { append(dst, src[i]) }
	return out_off, length
}

// apply_sem_actions consumes the queued programmatic actions at
// begin_frame, before claimant resolution. Press events are synthesized
// against the previous frame's solved entry rects.
apply_sem_actions :: proc(ctx: ^Context) {
	if len(ctx.sem_actions) == 0 { return }
	for a in ctx.sem_actions {
		switch a.kind {
		case .Focus:
			if a.key != 0 {
				ctx.focus_id = a.key
				ctx.focus_visible = true
				ctx.focus_written = true
				ctx.focus_write_decl = ctx.decl_counter
			}
		case .Press:
			found := false
			pos: Vec2
			for e in ctx.sem_entries {
				if e.key == a.key {
					r := e.rect
					if rects := sem_rects(ctx, e); len(rects) > 0 { r = rects[0] }
					pos = Vec2{r.x + r.w * 0.5, r.y + r.h * 0.5}
					found = true
				}
			}
			if found {
				push_event(ctx, Event{kind = .Press, pos = pos, button = .Left})
				push_event(ctx, Event{kind = .Release, pos = pos, button = .Left})
			}
		}
	}
	clear(&ctx.sem_actions)
}

// emit_sem_entries produces the walk-time semantic snapshot in preorder:
// solved physical rects, nearest semantic ancestor, auto Focused and
// Disabled states. Called from walk after geometry is finite.
emit_sem_entries :: proc(ctx: ^Context, tt: ^Frame_Tree, root, end: i32) {
	clear(&ctx.sem_entries)
	clear(&ctx.sem_strings)
	clear(&ctx.sem_rects)
	clear(&ctx.sem_stack)
	if len(tt.sem_decls) == 0 || root < 0 { return }
	stack := &ctx.sem_stack
	di := 0
	for i := int(root); i < int(end); i += 1 {
		for len(stack^) > 0 && i32(i) >= stack^[len(stack^)-1].end {
			pop(stack)
		}
		for di < len(tt.sem_decls) && tt.sem_decls[di].node < i32(i) { di += 1 }
		if di >= len(tt.sem_decls) || tt.sem_decls[di].node != i32(i) { continue }
		d := tt.sem_decls[di]
		n := &tt.nodes[i]
		if n.key == 0 || node_flag(n, .Hidden) || node_flag(n, .Sem_Hidden) { continue }
		entry := Sem_Entry{
			key = n.key,
			parent_idx = len(stack^) > 0 ? stack^[len(stack^)-1].idx : -1,
			role = d.role,
			states = d.states,
			rect = tt.rects[i],
		}
		entry.rects_off = i32(len(ctx.sem_rects))
		if frags := inline_frags_of(tt, i32(i)); len(frags) > 0 {
			for f in frags { append(&ctx.sem_rects, f.rect) }
		} else {
			append(&ctx.sem_rects, entry.rect)
		}
		entry.rects_cnt = i32(len(ctx.sem_rects)) - entry.rects_off
		if n.key == ctx.focus_id_prev && ctx.focus_id_prev != 0 {
			entry.states |= {.Focused}
		}
		if node_flag(n, .Disabled) {
			entry.states |= {.Disabled}
		}
		entry.label_off, entry.label_len = sem_strings_append(&ctx.sem_strings, tt.sem_bytes[:], d.label_off, d.label_len)
		entry.value_off, entry.value_len = sem_strings_append(&ctx.sem_strings, tt.sem_bytes[:], d.value_off, d.value_len)
		entry.desc_off, entry.desc_len = sem_strings_append(&ctx.sem_strings, tt.sem_bytes[:], d.desc_off, d.desc_len)
		eidx := i32(len(ctx.sem_entries))
		append(&ctx.sem_entries, entry)
		if tt.ends[i] > i32(i) {
			append(stack, Sem_Stack_Entry{end = tt.ends[i], idx = eidx})
		}
		di += 1
	}
}
