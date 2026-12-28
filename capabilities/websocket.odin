package capabilities

import "core:mem"
import "core:strings"
import "core:sync"
import http "chiib:http"
import plug "chiib:plugin"

// Ws_Handle identifies an active WebSocket managed by `Host`.
Ws_Handle :: distinct u64

@(private = "file")
ensure_http_client :: proc(h: ^Host) -> ^http.Client {
	if h.http_client == nil {
		c := new(http.Client, h.allocator)
		http.client_init(c, {}, h.allocator)
		h.http_client = c
		h.own_http_client = true
	}
	return h.http_client
}

// ws_connect opens an RFC 6455 WebSocket connection via `chiib:http`.
ws_connect :: proc(h: ^Host, url: string) -> (Ws_Handle, plug.Error) {
	if h == nil || len(url) == 0 {
		return 0, plug.Error{kind = .Invalid_Args, message = "url required"}
	}
	c := ensure_http_client(h)
	ws_val, err := http.ws_dial(c, url, nil, 0, h.allocator)
	if err != .None {
		return 0, plug.Error{kind = .Failed, message = "websocket connect failed"}
	}
	ws := new(http.Websocket, h.allocator)
	ws^ = ws_val
	sync.mutex_lock(&h.ws_mu)
	id := Ws_Handle(h.ws_next_id)
	h.ws_next_id += 1
	h.ws_conns[id] = ws
	sync.mutex_unlock(&h.ws_mu)
	return id, {}
}

// ws_send_text sends a UTF-8 text frame on `id`.
ws_send_text :: proc(h: ^Host, id: Ws_Handle, text: string) -> plug.Error {
	sync.mutex_lock(&h.ws_mu)
	ws, ok := h.ws_conns[id]
	sync.mutex_unlock(&h.ws_mu)
	if !ok || ws == nil { return plug.Error{kind = .Invalid_Args, message = "unknown websocket handle"} }
	if http.ws_send_text(ws, text) != .None {
		return plug.Error{kind = .Failed, message = "websocket send failed"}
	}
	return {}
}

// ws_recv reads the next message from `id`.
ws_recv :: proc(h: ^Host, id: Ws_Handle, allocator := context.allocator) -> (string, plug.Error) {
	sync.mutex_lock(&h.ws_mu)
	ws, ok := h.ws_conns[id]
	sync.mutex_unlock(&h.ws_mu)
	if !ok || ws == nil { return "", plug.Error{kind = .Invalid_Args, message = "unknown websocket handle"} }
	msg, err := http.ws_recv(ws, allocator)
	if err != .None { return "", plug.Error{kind = .Failed, message = "websocket recv failed"} }
	return string(msg.data), {}
}

// ws_close closes and frees WebSocket `id`.
ws_close :: proc(h: ^Host, id: Ws_Handle) -> plug.Error {
	sync.mutex_lock(&h.ws_mu)
	ws, ok := h.ws_conns[id]
	if ok { delete_key(&h.ws_conns, id) }
	sync.mutex_unlock(&h.ws_mu)
	if !ok || ws == nil { return {} }
	http.ws_close(ws)
	free(ws, h.allocator)
	return {}
}

@(private)
register_ws :: proc(reg: ^plug.Registry, h: ^Host) {
	plug.register_method(reg, "ws", "connect", proc(args: plug.Value, user: rawptr, al: mem.Allocator) -> (plug.Value, plug.Error) {
		u, ok := plug.value_as_string(args)
		if !ok { u, ok = arg_str(args, "url") }
		if !ok { return nil, plug.Error{kind = .Invalid_Args, message = "url required"} }
		id, err := ws_connect(cast(^Host)user, u)
		if err.kind != .None { return nil, err }
		return i64(id), {}
	}, h)
	plug.register_method(reg, "ws", "send", proc(args: plug.Value, user: rawptr, al: mem.Allocator) -> (plug.Value, plug.Error) {
		id := Ws_Handle(arg_i64(args, "id"))
		txt, ok := arg_str(args, "text")
		if id == 0 || !ok { return nil, plug.Error{kind = .Invalid_Args, message = "id and text required"} }
		return true, ws_send_text(cast(^Host)user, id, txt)
	}, h)
	plug.register_method(reg, "ws", "recv", proc(args: plug.Value, user: rawptr, al: mem.Allocator) -> (plug.Value, plug.Error) {
		id := Ws_Handle(arg_i64(args, "id"))
		if id == 0 { return nil, plug.Error{kind = .Invalid_Args, message = "id required"} }
		s, err := ws_recv(cast(^Host)user, id, al)
		if err.kind != .None { return nil, err }
		return s, {}
	}, h)
	plug.register_method(reg, "ws", "close", proc(args: plug.Value, user: rawptr, al: mem.Allocator) -> (plug.Value, plug.Error) {
		id := Ws_Handle(arg_i64(args, "id"))
		return true, ws_close(cast(^Host)user, id)
	}, h)
}
