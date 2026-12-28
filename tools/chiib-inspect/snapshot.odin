package main

// Remote snapshot -> local inspector snapshot conversion for the companion.
// Per-poll data lives in a resettable arena so the shared inspect panel renders
// the same tree/state/log/input views as the in-app overlay.

import "base:runtime"
import "core:log"
import "core:mem"
import "core:strings"
import inspect "chiib:inspect"
import remote "chiib:inspect/remote"
import ui "chiib:ui"
import wdg "chiib:widgets"

Remote_Data :: struct {
	arena:    mem.Dynamic_Arena,
	inited:   bool,
	tree:     ui.Frame_Tree,
	state:    inspect.State_Snapshot,
	diff:     [dynamic]inspect.State_Diff_Kind,
	logs:     [dynamic]wdg.Log_Line,
	log_tags: [dynamic]string,
	input:    inspect.Panel_Input,
	valid:    bool,
}

remote_data_init :: proc(d: ^Remote_Data, allocator := context.allocator) {
	if d == nil || d.inited { return }
	mem.dynamic_arena_init(&d.arena, allocator)
	d.inited = true
}

remote_data_destroy :: proc(d: ^Remote_Data) {
	if d == nil || !d.inited { return }
	mem.dynamic_arena_destroy(&d.arena)
	d.inited = false
	d^ = {}
}

@(private = "file")
log_level_from_name :: proc(name: string) -> log.Level {
	switch name {
	case "debug": return .Debug
	case "info":  return .Info
	case "warn", "warning": return .Warning
	case "error": return .Error
	case "fatal": return .Fatal
	}
	return .Info
}

@(private = "file")
push_text_bytes :: proc(tb: ^[dynamic]u8, s: string) -> (off: i32, length: i32) {
	if len(s) == 0 { return -1, 0 }
	off = i32(len(tb))
	append(tb, ..transmute([]u8)s)
	return off, i32(len(s))
}

remote_data_build :: proc(d: ^Remote_Data, snap: ^remote.Rpc_Response) {
	if d == nil || snap == nil { return }
	remote_data_init(d)
	mem.dynamic_arena_reset(&d.arena)
	al := mem.dynamic_arena_allocator(&d.arena)

	d.tree = {}
	d.state = {}
	d.diff = nil
	d.logs = nil
	d.log_tags = nil
	d.input = {}
	d.valid = false

	// --- Frame tree ---------------------------------------------------------
	n := len(snap.tree)
	if n > 0 {
		tr := &d.tree
		tr.nodes = make([dynamic]ui.Node, 0, n, al)
		tr.bgs = make([dynamic]ui.Packed_Color, 0, n, al)
		tr.decl = make([dynamic]ui.Decl, 0, n, al)
		tr.rects = make([dynamic]ui.Rect, 0, n, al)
		tr.sizes = make([dynamic]ui.Vec2, 0, n, al)
		tr.content = make([dynamic]ui.Vec2, 0, n, al)
		tr.ends = make([dynamic]i32, 0, n, al)
		tr.zs = make([dynamic]u8, 0, n, al)
		for nd, i in snap.tree {
			idx := i32(i)
			flags := nd.flags
			decor_idx: i32 = -1
			if nd.border_w > 0 {
				decor_idx = i32(len(tr.walk_decor))
				append(&tr.walk_decor, ui.Walk_Decor_Entry{
					node = idx,
					data = ui.Walk_Decor{border_w = ui.Px(nd.border_w)},
				})
				flags |= 1 << u32(ui.Node_Flag.Has_Walk_Decor)
			}
			extra_idx: i32 = -1
			if nd.extra_kind != 0 {
				extra_idx = i32(len(tr.extras))
				if nd.extra_kind == u8(ui.Extra_Kind.Text) {
					toff, tlen := push_text_bytes(&tr.text_bytes, nd.text)
					append(&tr.extras, ui.Extra_Entry{
						node = idx,
						kind = .Text,
						data = ui.Text_Extra{text_off = toff, text_len = tlen},
					})
				} else {
					append(&tr.extras, ui.Extra_Entry{node = idx, kind = ui.Extra_Kind(nd.extra_kind)})
				}
			}
			append(&tr.nodes, ui.Node{
				parent    = nd.parent,
				first     = nd.first,
				next      = nd.next,
				extra_idx = extra_idx,
				key       = nd.key,
				flags     = flags,
				decor_idx = decor_idx,
			})
			append(&tr.bgs, 0)
			append(&tr.decl, ui.Decl{header = nd.decl_header})
			append(&tr.rects, ui.Rect{ui.Px(nd.x), ui.Px(nd.y), ui.Px(nd.w), ui.Px(nd.h)})
			append(&tr.sizes, ui.Vec2{ui.Px(nd.w), ui.Px(nd.h)})
			append(&tr.content, ui.Vec2{ui.Px(nd.w), ui.Px(nd.h)})
			append(&tr.ends, -1)
			append(&tr.zs, nd.z)
			if nd.has_container {
				append(&tr.containers, ui.Container_Entry{
					node = idx,
					params = ui.Container_Params{
						pad_top     = ui.Px(nd.pad_top),
						pad_left    = ui.Px(nd.pad_left),
						pad_bottom  = ui.Px(nd.pad_bottom),
						pad_right   = ui.Px(nd.pad_right),
						gap         = ui.Px(nd.gap),
						child_count = nd.child_count,
					},
				})
			}
			if len(nd.debug_name) > 0 {
				noff, nlen := push_text_bytes(&tr.text_bytes, nd.debug_name)
				file_clone := strings.clone(nd.file, al)
				append(&tr.debug_nodes, ui.Debug_Node_Info{
					node     = idx,
					text_off = noff,
					text_len = nlen,
					loc      = runtime.Source_Code_Location{file_path = file_clone, line = nd.line, column = nd.column},
				})
			}
		}
	}

	// --- Profile spans ------------------------------------------------------
	if len(snap.profile.spans) > 0 {
		tr := &d.tree
		for sp in snap.profile.spans {
			noff, nlen := push_text_bytes(&tr.text_bytes, sp.name)
			file_clone := strings.clone(sp.file, al)
			append(&tr.profile_spans, ui.Profile_Span{
				parent   = sp.parent,
				depth    = u16(sp.depth),
				pass     = ui.Profile_Pass(sp.pass),
				name_off = noff,
				name_len = nlen,
				start_us = sp.start_us,
				dur_us   = sp.dur_us,
				loc      = runtime.Source_Code_Location{file_path = file_clone, line = sp.line, column = sp.column},
			})
		}
	}

	// --- State snapshot -----------------------------------------------------
	if len(snap.state) > 0 {
		snap_out := &d.state
		snap_out.nodes = make([dynamic]inspect.State_Node, 0, len(snap.state), al)
		snap_out.strings = make([dynamic]u8, 0, 1024, al)
		d.diff = make([dynamic]inspect.State_Diff_Kind, 0, len(snap.state), al)
		for sn in snap.state {
			koff, klen := push_text_bytes(&snap_out.strings, sn.name)
			voff, vlen := push_text_bytes(&snap_out.strings, sn.value)
			flags := transmute(bit_set[inspect.State_Node_Flag; u8])sn.flags
			append(&snap_out.nodes, inspect.State_Node{
				parent  = sn.parent,
				kind    = inspect.State_Node_Kind(sn.kind),
				flags   = flags,
				key_off = koff,
				key_len = klen,
				val_off = voff,
				val_len = vlen,
				aux     = sn.aux,
			})
			append(&d.diff, inspect.State_Diff_Kind(sn.diff))
		}
	}

	// --- Logs ---------------------------------------------------------------
	if len(snap.logs) > 0 {
		d.logs = make([dynamic]wdg.Log_Line, 0, len(snap.logs), al)
		for ln in snap.logs {
			append(&d.logs, wdg.Log_Line{
				text      = strings.clone(ln.text, al),
				has_level = true,
				level     = log_level_from_name(ln.level),
				tag       = strings.clone(ln.tag, al),
				detail    = strings.clone(ln.detail, al),
			})
		}
	}
	if len(snap.log_tags) > 0 {
		d.log_tags = make([dynamic]string, 0, len(snap.log_tags), al)
		for t in snap.log_tags { append(&d.log_tags, strings.clone(t, al)) }
	}

	// --- Input --------------------------------------------------------------
	d.input = inspect.Panel_Input{
		mods           = snap.input.mods,
		mouse          = {ui.Px(snap.input.mouse_x), ui.Px(snap.input.mouse_y)},
		cursor_shape   = ui.Cursor_Shape(snap.input.cursor_shape),
		grab_active    = snap.input.grab_active,
		pointer_locked = snap.input.pointer_locked,
		focus_id       = snap.input.focus_id,
		focus_id_prev  = snap.input.focus_id_prev,
		claimant_key   = snap.input.claimant_key,
		claimant_seq   = snap.input.claimant_seq,
	}
	d.valid = true
}
