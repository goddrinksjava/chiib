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
	script_name:   string `json:"script_name,omitempty"`,
	script_source: string `json:"script_source,omitempty"`,
	bp_lines:      []i32  `json:"bp_lines,omitempty"`,
	frame_id:      i32    `json:"frame_id,omitempty"`,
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
Tree_Node_Dto :: struct {
	idx:       i32    `json:"idx"`,
	parent:    i32    `json:"parent"`,
	depth:     i32    `json:"depth"`,
	key:       u64    `json:"key"`,
	x:         f32    `json:"x"`,
	y:         f32    `json:"y"`,
	w:         f32    `json:"w"`,
	h:         f32    `json:"h"`,
	z:         u8     `json:"z"`,
	clickable: bool   `json:"clickable"`,
	focusable: bool   `json:"focusable"`,
	text:      string `json:"text,omitempty"`,
	file:      string `json:"file,omitempty"`,
	line:      i32    `json:"line,omitempty"`,
}

// State_Node_Dto is one hierarchical app-state node serialized for remote inspection.
State_Node_Dto :: struct {
	name:      string `json:"name"`,
	type_name: string `json:"type_name,omitempty"`,
	value:     string `json:"value,omitempty"`,
	depth:     i32    `json:"depth"`,
	parent:    i32    `json:"parent"`,
	diff:      u8     `json:"diff"`,
}

// Log_Line_Dto is one structured log entry serialized for remote inspection.
Log_Line_Dto :: struct {
	level:  string `json:"level"`,
	tag:    string `json:"tag,omitempty"`,
	text:   string `json:"text"`,
	detail: string `json:"detail,omitempty"`,
}

// Profile_Span_Dto is one profiler span serialized for remote inspection.
Profile_Span_Dto :: struct {
	name:     string `json:"name"`,
	depth:    u8     `json:"depth"`,
	start_us: u32    `json:"start_us"`,
	dur_us:   u32    `json:"dur_us"`,
}

// Profile_Dto contains pass timings and spans for the latest frame.
Profile_Dto :: struct {
	frame_no:  u64                `json:"frame_no"`,
	build_us:  u32                `json:"build_us"`,
	layout_us: u32                `json:"layout_us"`,
	walk_us:   u32                `json:"walk_us"`,
	render_us: u32                `json:"render_us"`,
	total_us:  u32                `json:"total_us"`,
	spans:     []Profile_Span_Dto `json:"spans,omitempty"`,
}

// Pick_Result reports the hit node at `(x, y)`.
Pick_Result :: struct {
	idx: i32 `json:"idx"`,
	key: u64 `json:"key"`,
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
	pick:       Pick_Result      `json:"pick,omitempty"`,
	frozen:     bool             `json:"frozen,omitempty"`,
	ext_out:    string           `json:"ext_out,omitempty"`,
	debug:      Debug_Status_Dto `json:"debug,omitempty"`,
	debug_json: string           `json:"debug_json,omitempty"`,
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
