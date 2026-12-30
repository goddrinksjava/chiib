package image_loader_std

import "core:mem"
import http "chiib:http"
import ldr "chiib:images/loader"
import stor "chiib:storage"

@(private = "file")
http_fetch :: proc(uri: string, allocator: mem.Allocator, user: rawptr) -> ([]u8, ldr.Load_Error) {
	c := cast(^http.Client)user
	if c == nil { return nil, .No_Transport }
	res, herr := http.get(c, uri, allocator = allocator)
	defer http.response_destroy(&res)
	if herr != .None { return nil, .Fetch_Failed }
	if res.status < 200 || res.status >= 300 { return nil, .HTTP_Status }
	if len(res.body) == 0 { return nil, .Decode_Failed }
	out := make([]u8, len(res.body), allocator)
	copy(out, res.body)
	return out, .None
}

@(private = "file")
http_enqueue :: proc(uri: string, fn: proc(user: rawptr), job_user: rawptr, user: rawptr) -> bool {
	c := cast(^http.Client)user
	if c == nil { return false }
	return http.client_enqueue(c, uri, fn, job_user)
}

@(private = "file")
storage_disk_read :: proc(key: string, allocator: mem.Allocator, user: rawptr) -> ([]u8, bool) {
	s := cast(^stor.Store)user
	if s == nil { return nil, false }
	data, err := stor.file_read(s, key, allocator)
	if err != .None { return nil, false }
	return data, true
}

@(private = "file")
storage_disk_write :: proc(key: string, data: []u8, user: rawptr) {
	s := cast(^stor.Store)user
	if s == nil { return }
	_ = stor.file_write(s, key, data)
}

// use_http wires `cfg.fetch`, `cfg.enqueue`, and `cfg.wake` (if unset) to a
// `chiib:http` Client and its bounded OkHttp-style dispatcher.
use_http :: proc(cfg: ^ldr.Loader_Config, client: ^http.Client) {
	if cfg == nil || client == nil { return }
	cfg.fetch = http_fetch
	cfg.fetch_user = client
	cfg.enqueue = http_enqueue
	cfg.enqueue_user = client
	if cfg.wake == nil && client.on_wake != nil {
		cfg.wake = client.on_wake
		cfg.wake_user = client.wake_user
	}
}

// use_storage wires `cfg.disk_read` and `cfg.disk_write` to a sandboxed
// `chiib:storage` Store.
use_storage :: proc(cfg: ^ldr.Loader_Config, store: ^stor.Store) {
	if cfg == nil || store == nil { return }
	cfg.disk_read = storage_disk_read
	cfg.disk_write = storage_disk_write
	cfg.disk_user = store
}
