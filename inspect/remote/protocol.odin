package inspect_remote

import "core:mem"
import "core:net"

// Wire framing constants (same 16-byte little-endian header pattern as hot/ipc.odin).
WIRE_MAGIC    :: [4]u8{'C', 'I', 'N', 'S'}
WIRE_VERSION  :: u16(1)
WIRE_MAX_BODY :: u32(8 * 1024 * 1024)

// Wire_Header frames every JSON-RPC message on the TCP stream (16 bytes).
Wire_Header :: struct #packed {
	magic:    [4]u8,
	version:  u16,
	flags:    u16,
	body_len: u32,
	reserved: u32,
}

// Script_File_Dto is one Luau source file carried by script.reload.
Script_File_Dto :: struct {
	name:   string `json:"name"`,
	source: string `json:"source"`,
}

// Rpc_Request is the wire envelope sent by a remote inspector client.
Rpc_Request :: struct {
	id:       u64    `json:"id"`,
	token:    string `json:"token"`,
	method:   string `json:"method"`,
	// Optional method parameters (flat struct keeps JSON parsing zero-overhead):
	x:        f32    `json:"x,omitempty"`,
	y:        f32    `json:"y,omitempty"`,
	limit:    int    `json:"limit,omitempty"`,
	tag:      string `json:"tag,omitempty"`,
	ext_name: string `json:"ext_name,omitempty"`,
	ext_cmd:  string `json:"ext_cmd,omitempty"`,
	ext_arg:  string `json:"ext_arg,omitempty"`,
	ev_kind:       string `json:"ev_kind,omitempty"`,
	ev_text:       string `json:"ev_text,omitempty"`,
	ev_key:        int    `json:"ev_key,omitempty"`,
	ev_btn:        int    `json:"ev_btn,omitempty"`,
	script_name:      string            `json:"script_name,omitempty"`,
	script_namespace: string            `json:"script_namespace,omitempty"`,
	script_entry:     string            `json:"script_entry,omitempty"`,
	scripts:          []Script_File_Dto `json:"scripts,omitempty"`,
	reset_state:      bool              `json:"reset_state,omitempty"`,
	bp_lines:      []i32  `json:"bp_lines,omitempty"`,
	frame_id:      i32    `json:"frame_id,omitempty"`,
	// Inspector controls / capture.
	armed:         bool   `json:"armed,omitempty"`,
	slot:          i32    `json:"slot,omitempty"`,
	max_side:      i32    `json:"max_side,omitempty"`,
	capture_on:    bool   `json:"capture_on,omitempty"`,
	max_bytes:     int    `json:"max_bytes,omitempty"`,
	window_ms:     i64    `json:"window_ms,omitempty"`,
}

// Hello_Info summarizes the remote target app and current frame state.
Hello_Info :: struct {
	app:        string `json:"app"`,
	platform:   string `json:"platform"`,
	frame_no:   u64    `json:"frame_no"`,
	width:      f32    `json:"width"`,
	height:     f32    `json:"height"`,
	scale:      f32    `json:"scale"`,
	frozen:     bool   `json:"frozen"`,
	node_count: int    `json:"node_count"`,
	log_count:  int    `json:"log_count"`,
}

// Tree_Node_Dto is one UI tree node serialized for remote inspection.
// Fields cover the full overlay Tree/Box views (structure, flags, container
// geometry, source location, and node text).
Tree_Node_Dto :: struct {
	idx:          i32    `json:"idx"`,
	parent:       i32    `json:"parent"`,
	depth:        i32    `json:"depth"`,
	first:        i32    `json:"first"`,
	next:         i32    `json:"next,omitempty"`,
	key:          u64    `json:"key"`,
	flags:        u32    `json:"flags,omitempty"`,
	decl_header:  u32    `json:"decl_header,omitempty"`,
	z:            u8     `json:"z"`,
	x:            f32    `json:"x"`,
	y:            f32    `json:"y"`,
	w:            f32    `json:"w"`,
	h:            f32    `json:"h"`,
	clickable:    bool   `json:"clickable,omitempty"`,
	focusable:    bool   `json:"focusable,omitempty"`,
	extra_kind:   u8     `json:"extra_kind,omitempty"`,
	text:         string `json:"text,omitempty"`,
	debug_name:   string `json:"debug_name,omitempty"`,
	file:         string `json:"file,omitempty"`,
	line:         i32    `json:"line,omitempty"`,
	column:       i32    `json:"column,omitempty"`,
	has_container: bool  `json:"has_container,omitempty"`,
	pad_top:      f32    `json:"pad_top,omitempty"`,
	pad_left:     f32    `json:"pad_left,omitempty"`,
	pad_bottom:   f32    `json:"pad_bottom,omitempty"`,
	pad_right:    f32    `json:"pad_right,omitempty"`,
	gap:          f32    `json:"gap,omitempty"`,
	child_count:  i32    `json:"child_count,omitempty"`,
	border_w:     f32    `json:"border_w,omitempty"`,
}

// State_Node_Dto is one hierarchical app-state node serialized for remote inspection.
State_Node_Dto :: struct {
	name:      string  `json:"name"`,
	type_name: string  `json:"type_name,omitempty"`,
	value:     string  `json:"value,omitempty"`,
	depth:     i32     `json:"depth"`,
	parent:    i32     `json:"parent"`,
	diff:      u8      `json:"diff"`,
	kind:      u8      `json:"kind,omitempty"`,
	flags:     u8      `json:"flags,omitempty"`,
	aux:       [4]f32  `json:"aux,omitempty"`,
}

// Log_Line_Dto is one structured log entry serialized for remote inspection.
Log_Line_Dto :: struct {
	level:  string `json:"level"`,
	tag:    string `json:"tag,omitempty"`,
	text:   string `json:"text"`,
	detail: string `json:"detail,omitempty"`,
}

// Pass_Timings_Dto is one frame's split pass timings.
Pass_Timings_Dto :: struct {
	build_us:   u32 `json:"build_us"`,
	measure_us: u32 `json:"measure_us"`,
	solve_us:   u32 `json:"solve_us"`,
	emit_us:    u32 `json:"emit_us"`,
	render_us:  u32 `json:"render_us"`,
	present_us: u32 `json:"present_us"`,
}

// Profile_Span_Dto is one profiler span serialized for remote inspection.
Profile_Span_Dto :: struct {
	parent:   i32    `json:"parent,omitempty"`,
	name:     string `json:"name"`,
	pass:     u8     `json:"pass,omitempty"`,
	depth:    u8     `json:"depth"`,
	start_us: u32    `json:"start_us"`,
	dur_us:   u32    `json:"dur_us"`,
	file:     string `json:"file,omitempty"`,
	line:     i32    `json:"line,omitempty"`,
	column:   i32    `json:"column,omitempty"`,
}

// Profile_Dto contains pass timings and spans for the latest frame.
Profile_Dto :: struct {
	frame_no:  u64                `json:"frame_no"`,
	build_us:  u32                `json:"build_us"`,
	layout_us: u32                `json:"layout_us"`,
	walk_us:   u32                `json:"walk_us"`,
	render_us: u32                `json:"render_us"`,
	total_us:  u32                `json:"total_us"`,
	timings:   Pass_Timings_Dto   `json:"timings,omitempty"`,
	spans:     []Profile_Span_Dto `json:"spans,omitempty"`,
}

// Pick_Result reports the hit node at `(x, y)` and remote pick-gate state.
Pick_Result :: struct {
	idx:    i32  `json:"idx"`,
	key:    u64  `json:"key"`,
	armed:  bool `json:"armed,omitempty"`,
	serial: u64  `json:"serial,omitempty"`,
}

// Input_Dto mirrors the target input/focus snapshot for the Input tab.
Input_Dto :: struct {
	mods:           u32    `json:"mods,omitempty"`,
	mouse_x:        f32    `json:"mouse_x,omitempty"`,
	mouse_y:        f32    `json:"mouse_y,omitempty"`,
	cursor_shape:   u8     `json:"cursor_shape,omitempty"`,
	grab_active:    bool   `json:"grab_active,omitempty"`,
	pointer_locked: bool   `json:"pointer_locked,omitempty"`,
	focus_id:       u64    `json:"focus_id,omitempty"`,
	focus_id_prev:  u64    `json:"focus_id_prev,omitempty"`,
	claimant_key:   u64    `json:"claimant_key,omitempty"`,
	claimant_seq:   u32    `json:"claimant_seq,omitempty"`,
	wake:           u8     `json:"wake,omitempty"`,
}

// Capture_Slot_Dto is one captured frame's metadata.
Capture_Slot_Dto :: struct {
	frame_seq:   u64              `json:"frame_seq"`,
	now_ms:      i64              `json:"now_ms"`,
	frame_dt_ms: f32              `json:"frame_dt_ms,omitempty"`,
	timings:     Pass_Timings_Dto `json:"timings"`,
	wake:        u8               `json:"wake,omitempty"`,
	event_flags: u8               `json:"event_flags,omitempty"`,
	blob_len:    u32              `json:"blob_len,omitempty"`,
	raw_len:     u32              `json:"raw_len,omitempty"`,
	has_thumb:   bool             `json:"has_thumb,omitempty"`,
	thumb_w:     i32              `json:"thumb_w,omitempty"`,
	thumb_h:     i32              `json:"thumb_h,omitempty"`,
}

// Capture_Info_Dto summarizes the target's capture ring.
Capture_Info_Dto :: struct {
	enabled:   bool               `json:"enabled,omitempty"`,
	max_bytes: int                `json:"max_bytes,omitempty"`,
	window_ms: i64                `json:"window_ms,omitempty"`,
	ring_used: int                `json:"ring_used,omitempty"`,
	slots:     []Capture_Slot_Dto `json:"slots,omitempty"`,
}

// Extension_Info_Dto advertises one registered target extension.
Extension_Info_Dto :: struct {
	id:          u64    `json:"id"`,
	name:        string `json:"name"`,
	tab_label:   string `json:"tab_label,omitempty"`,
	tab_tooltip: string `json:"tab_tooltip,omitempty"`,
	icon:        u8     `json:"icon,omitempty"`,
	badge_count: int    `json:"badge_count,omitempty"`,
	badge_color: u32    `json:"badge_color,omitempty"`,
}

// Debug_Status_Dto reports whether the target script VM is paused at a breakpoint.
Debug_Status_Dto :: struct {
	paused: bool   `json:"paused"`,
	source: string `json:"source,omitempty"`,
	line:   i32    `json:"line,omitempty"`,
}

// Rpc_Response is the wire envelope returned by the target server.
Rpc_Response :: struct {
	id:         u64              `json:"id"`,
	ok:         bool             `json:"ok"`,
	error:      string           `json:"error,omitempty"`,
	hello:      Hello_Info       `json:"hello,omitempty"`,
	tree:       []Tree_Node_Dto  `json:"tree,omitempty"`,
	state:      []State_Node_Dto `json:"state,omitempty"`,
	logs:       []Log_Line_Dto   `json:"logs,omitempty"`,
	profile:    Profile_Dto      `json:"profile,omitempty"`,
	profile_spans: []Profile_Span_Dto `json:"profile_spans,omitempty"`,
	pick:       Pick_Result      `json:"pick,omitempty"`,
	frozen:     bool             `json:"frozen,omitempty"`,
	ext_out:    string           `json:"ext_out,omitempty"`,
	extensions: []Extension_Info_Dto `json:"extensions,omitempty"`,
	debug:      Debug_Status_Dto `json:"debug,omitempty"`,
	debug_json: string           `json:"debug_json,omitempty"`,
	input:      Input_Dto       `json:"input,omitempty"`,
	capture:    Capture_Info_Dto `json:"capture,omitempty"`,
	capture_blob: string        `json:"capture_blob,omitempty"`,
	capture_rgba: string        `json:"capture_rgba,omitempty"`,
	capture_w:  i32             `json:"capture_w,omitempty"`,
	capture_frame_seq: u64    `json:"capture_frame_seq,omitempty"`,
	capture_h:  i32             `json:"capture_h,omitempty"`,
	log_tags:   []string        `json:"log_tags,omitempty"`,
}

@(private)
write_exact :: proc(sock: net.TCP_Socket, data: []u8) -> bool {
	sent := 0
	for sent < len(data) {
		n, err := net.send_tcp(sock, data[sent:])
		if err != nil || n <= 0 { return false }
		sent += n
	}
	return true
}

@(private)
read_exact :: proc(sock: net.TCP_Socket, dst: []u8) -> bool {
	got := 0
	for got < len(dst) {
		n, err := net.recv_tcp(sock, dst[got:])
		if err != nil || n <= 0 { return false }
		got += n
	}
	return true
}

// send_frame writes one length-prefixed JSON payload to `sock`.
send_frame :: proc(sock: net.TCP_Socket, body: []u8) -> bool {
	if u64(len(body)) > u64(WIRE_MAX_BODY) { return false }
	hdr := Wire_Header{
		magic    = WIRE_MAGIC,
		version  = WIRE_VERSION,
		body_len = u32(len(body)),
	}
	if !write_exact(sock, mem.ptr_to_bytes(&hdr)) { return false }
	if len(body) > 0 && !write_exact(sock, body) { return false }
	return true
}

// recv_frame reads one length-prefixed JSON payload from `sock` into `allocator`.
recv_frame :: proc(sock: net.TCP_Socket, allocator := context.allocator) -> ([]u8, bool) {
	hdr: Wire_Header
	if !read_exact(sock, mem.ptr_to_bytes(&hdr)) { return nil, false }
	if hdr.magic != WIRE_MAGIC || hdr.version != WIRE_VERSION || hdr.body_len > WIRE_MAX_BODY {
		return nil, false
	}
	if hdr.body_len == 0 { return nil, true }
	buf, err := make([]u8, int(hdr.body_len), allocator)
	if err != .None { return nil, false }
	if !read_exact(sock, buf) {
		delete(buf, allocator)
		return nil, false
	}
	return buf, true
}
