package ui

// Frame-local hierarchical profile spans, per-pass timings, and arena telemetry.
//
// When CHIIB_INSPECT is false, all span/timer recording compiles out to no-ops.
// When CHIIB_INSPECT is true, span writes are runtime-gated by ctx.profile_enabled.

import "base:runtime"
import "core:time"

PROFILE_MAX_DEPTH :: 64
PROFILE_MAX_SPANS :: 4096

// Wake_Reason identifies which shell schedule gate triggered a frame build.
Wake_Reason :: enum u8 {
	None,
	Initial,
	Input,
	Resize,
	Anim_Wake,       // ui.wake_due(ctx, now_ms)
	Request_Frame,   // shell.handle_request_frame
	Swapchain_Retry,
	Inspect_Overlay,
}

// Pass_Timings_Us holds per-pass CPU durations in microseconds for one frame.
Pass_Timings_Us :: struct {
	build_us:   u32, // app build callback
	measure_us: u32, // layout measure/size passes
	solve_us:   u32, // layout place pass
	emit_us:    u32, // walk -> CmdList
	render_us:  u32, // tessellate + upload + submit (plus present if combined)
	present_us: u32, // 0 when combined into render_us
}

// Arena_Stats summarizes one frame's entity/wire counts and memory footprints.
Arena_Stats :: struct {
	node_count:        i32,
	cmd_count:         i32,
	text_bytes:        i32,
	transient_peak_kb: u32, // ui.frame_arena_used_bytes(ctx)
	retained_kb:       u32, // summed retained capacities of Frame_Tree/CmdList/scratch
	frame_heap_allocs: u32, // populated when shell counting allocator is active
}

// Profile_Pass tags automatic top-level pass spans vs manual user spans.
Profile_Pass :: enum u8 {
	User,     // manual app span (zero value)
	Build,    // shell wraps app build callback
	Measure,  // ui.end_frame layout measure/size
	Solve,    // ui.end_frame layout place
	Emit,     // ui.end_frame walk -> CmdList
	Render,   // shell around render
	Present,  // shell around present (or merged into Render)
}

// Profile_Span is one hierarchical timing record owned by Frame_Tree.
Profile_Span :: struct {
	parent:   i32, // index into tree.profile_spans; -1 = top level
	depth:    u16,
	pass:     Profile_Pass,
	name_off: i32, // byte offset into tree.text_bytes
	name_len: i32,
	start_us: u32, // relative to begin_frame
	dur_us:   u32,
	loc:      runtime.Source_Code_Location,
}

// Profile_Span_Token identifies an open profile span; span == -1 when not recording.
Profile_Span_Token :: struct {
	span:   i32,
	traced: bool,
}

// profile_span_name resolves a span's name from its owning Frame_Tree.
profile_span_name :: proc(tree: ^Frame_Tree, span: ^Profile_Span) -> string {
	if tree == nil || span == nil || span.name_off < 0 || span.name_len <= 0 { return "" }
	end := int(span.name_off) + int(span.name_len)
	if int(span.name_off) < 0 || end > len(tree.text_bytes) { return "" }
	return string(tree.text_bytes[span.name_off:end])
}

// profile_pass_begin opens a profile span tagged with `pass` (used by ui and
// shell for automatic top-level pass spans). Pair with profile_span_end.
profile_pass_begin :: proc(ctx: ^Context, pass: Profile_Pass, name: string, loc := #caller_location) -> Profile_Span_Token {
	traced := false
	if ctx != nil && ctx.trace_begin != nil {
		ctx.trace_begin(name, ctx.trace_user)
		traced = true
	}
	when CHIIB_INSPECT {
		if ctx == nil || !ctx.profile_enabled { return Profile_Span_Token{span = -1, traced = traced} }
		t := cur_tree(ctx)
		depth := len(ctx.profile_stack)
		if depth >= PROFILE_MAX_DEPTH || len(t.profile_spans) >= PROFILE_MAX_SPANS {
			t.profile_overflow += 1
			return Profile_Span_Token{span = -1, traced = traced}
		}
		parent: i32 = -1
		if depth > 0 { parent = ctx.profile_stack[depth-1] }
		name_off := i32(-1)
		name_len := i32(0)
		if len(name) > 0 {
			name_off = i32(len(t.text_bytes))
			name_len = i32(len(name))
			for i in 0 ..< len(name) {
				append(&t.text_bytes, name[i])
			}
		}
		start_us := profile_elapsed_us(ctx)
		idx := i32(len(t.profile_spans))
		append(&t.profile_spans, Profile_Span{
			parent   = parent,
			depth    = u16(depth),
			pass     = pass,
			name_off = name_off,
			name_len = name_len,
			start_us = start_us,
			dur_us   = 0,
			loc      = loc,
		})
		append(&ctx.profile_stack, idx)
		return Profile_Span_Token{span = idx, traced = traced}
	} else {
		return Profile_Span_Token{span = -1, traced = traced}
	}
}

// profile_span_begin opens a manual `.User` profile span whose name is copied
// into tree.text_bytes. Pair with profile_span_end.
profile_span_begin :: proc(ctx: ^Context, name: string, loc := #caller_location) -> Profile_Span_Token {
	return profile_pass_begin(ctx, .User, name, loc)
}

// profile_span_end closes the span opened by profile_span_begin / profile_pass_begin.
// Safe no-op when tok.span < 0 or ctx == nil; unmatched/out-of-order ends assert
// in dev and degrade safely without corrupting the parent chain in release.
profile_span_end :: proc(ctx: ^Context, tok: Profile_Span_Token) {
	if tok.traced && ctx != nil && ctx.trace_end != nil {
		ctx.trace_end(ctx.trace_user)
	}
	when CHIIB_INSPECT {
		if ctx == nil || tok.span < 0 { return }
		t := cur_tree(ctx)
		if int(tok.span) >= len(t.profile_spans) { return }
		n := len(ctx.profile_stack)
		if n == 0 || ctx.profile_stack[n-1] != tok.span {
			when ODIN_DEBUG {
				assert(false, "profile_span_end: unmatched or out-of-order span")
			}
			// Release degradation: pop if found to keep stack consistent, else ignore.
			for i := n - 1; i >= 0; i -= 1 {
				if ctx.profile_stack[i] == tok.span {
					resize(&ctx.profile_stack, i)
					break
				}
			}
			return
		}
		pop(&ctx.profile_stack)
		now_us := profile_elapsed_us(ctx)
		sp := &t.profile_spans[tok.span]
		sp.dur_us = now_us >= sp.start_us ? now_us - sp.start_us : 0
	}
}

// profile_scope opens a lexical `.User` profile span that auto-closes at block exit.
@(deferred_in_out = profile_scope_end)
profile_scope :: proc(ctx: ^Context, name: string, loc := #caller_location) -> Profile_Span_Token {
	return profile_span_begin(ctx, name, loc)
}

profile_scope_end :: proc(ctx: ^Context, _: string, _: runtime.Source_Code_Location, tok: Profile_Span_Token) {
	profile_span_end(ctx, tok)
}

// profile_add_pause_us excludes non-app work (such as building the inspector
// overlay between emit and render) from subsequent app profile span timestamps.
profile_add_pause_us :: proc(ctx: ^Context, us: u32) {
	when CHIIB_INSPECT {
		if ctx == nil || !ctx.profile_enabled { return }
		ctx.profile_pause_us += us
	}
}

@(private)
profile_frame_reset :: proc(ctx: ^Context) {
	ctx.last_pass_timings = ctx.pass_timings
	when CHIIB_INSPECT {
		clear(&ctx.profile_stack)
		ctx.pass_timings = {}
		ctx.profile_pause_us = 0
		if ctx.profile_enabled {
			ctx.profile_start_tick = time.tick_now()
		}
	}
}

@(private)
profile_elapsed_us :: proc(ctx: ^Context) -> u32 {
	when CHIIB_INSPECT {
		d := time.tick_since(ctx.profile_start_tick)
		us := i64(d) / i64(time.Microsecond) - i64(ctx.profile_pause_us)
		if us <= 0 { return 0 }
		if us > i64(max(u32)) { return max(u32) }
		return u32(us)
	} else {
		return 0
	}
}

// retained_bytes reports the summed retained heap capacity (in bytes) of the
// context's Frame_Tree buffers, CmdList, and scratch arrays.
retained_bytes :: proc(ctx: ^Context) -> int {
	if ctx == nil { return 0 }
	total := 0
	for &tr in ctx.trees {
		total += cap(tr.nodes) * size_of(Node)
		total += cap(tr.bgs) * size_of(Packed_Color)
		total += cap(tr.decl) * size_of(Decl)
		total += cap(tr.rects) * size_of(Rect)
		total += cap(tr.sizes) * size_of(Vec2)
		total += cap(tr.content) * size_of(Vec2)
		total += cap(tr.ends) * size_of(i32)
		total += cap(tr.zs) * size_of(u8)
		total += cap(tr.extras) * size_of(Extra_Entry)
		total += cap(tr.layouts) * size_of(Layout_Entry)
		total += cap(tr.alpha_changes) * size_of(Alpha_Change)
		total += cap(tr.tab_indices) * size_of(Tab_Index_Entry)
		total += cap(tr.walk_decor) * size_of(Walk_Decor_Entry)
		total += cap(tr.pos_decor) * size_of(Pos_Decor_Entry)
		total += cap(tr.containers) * size_of(Container_Entry)
		total += cap(tr.kid_scratch) * size_of(i32)
		total += cap(tr.path_pts) * size_of(Vec2)
		total += cap(tr.path_starts) * size_of(i32)
		total += cap(tr.text_spans) * size_of(Text_Span)
		total += cap(tr.text_styles) * size_of(Text_Style)
		total += cap(tr.text_marks) * size_of(Text_Mark)
		total += cap(tr.text_bytes)
		total += cap(tr.effects) * size_of(Effect_Record)
		total += cap(tr.grad_stops) * size_of(tr.grad_stops[0])
		total += cap(tr.custom_bytes)
		total += cap(tr.sem_decls) * size_of(Sem_Decl_Entry)
		total += cap(tr.sem_bytes)
		total += cap(tr.subsurfaces) * size_of(Subsurface_Decl_Entry)
		total += cap(tr.inline_frags) * size_of(Inline_Frag)
		total += cap(tr.inline_ellipses) * size_of(Inline_Ellipsis)
		total += cap(tr.debug_nodes) * size_of(Debug_Node_Info)
		total += cap(tr.profile_spans) * size_of(Profile_Span)
	}
	cl := &ctx.cmds
	total += cap(cl.cmds) * size_of(cl.cmds[0])
	total += cap(cl.clips) * size_of(cl.clips[0])
	total += cap(cl.rects) * size_of(cl.rects[0])
	total += cap(cl.glyphs) * size_of(cl.glyphs[0])
	total += cap(cl.runs) * size_of(cl.runs[0])
	total += cap(cl.images) * size_of(cl.images[0])
	total += cap(cl.paths) * size_of(cl.paths[0])
	total += cap(cl.path_pts) * size_of(cl.path_pts[0])
	total += cap(cl.xforms) * size_of(cl.xforms[0])
	total += cap(cl.effects) * size_of(cl.effects[0])
	total += cap(cl.grad_stops) * size_of(cl.grad_stops[0])
	total += cap(cl.customs) * size_of(cl.customs[0])
	total += cap(cl.custom_data)
	total += cap(cl.subsurfaces) * size_of(cl.subsurfaces[0])
	total += len(ctx.keymap) * size_of(Key_Entry)
	return total
}

// arena_stats returns the current frame's Arena_Stats snapshot for `ctx`.
arena_stats :: proc(ctx: ^Context, frame_heap_allocs: u32 = 0) -> Arena_Stats {
	if ctx == nil { return {} }
	t := cur_tree(ctx)
	return Arena_Stats{
		node_count        = i32(len(t.nodes)),
		cmd_count         = i32(len(ctx.cmds.cmds)),
		text_bytes        = i32(len(t.text_bytes)),
		transient_peak_kb = u32((frame_arena_used_bytes(ctx) + 1023) / 1024),
		retained_kb       = u32((retained_bytes(ctx) + 1023) / 1024),
		frame_heap_allocs = frame_heap_allocs,
	}
}
