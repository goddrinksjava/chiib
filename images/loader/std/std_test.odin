package image_loader_std

import "core:fmt"
import "core:net"
import "core:os"
import "core:sync"
import "core:testing"
import "core:thread"
import "core:time"
import http "chiib:http"
import img "chiib:images"
import ldr "chiib:images/loader"
import stor "chiib:storage"
import ui "chiib:ui"

@(private = "file")
TINY_QOI := [?]u8{
	'q', 'o', 'i', 'f',
	0, 0, 0, 2,
	0, 0, 0, 2,
	4, 0,
	0xFF, 255, 0, 0, 255,
	0xFF, 0, 255, 0, 255,
	0xFF, 0, 0, 255, 255,
	0xFF, 255, 255, 255, 255,
	0, 0, 0, 0, 0, 0, 0, 1,
}

@(private = "file")
Test_Server :: struct {
	listener:  net.TCP_Socket,
	port:      int,
	thr:       ^thread.Thread,
	req_count: int,
	stopping:  bool,
}

@(private = "file")
test_server_proc :: proc(t: ^thread.Thread) {
	srv := cast(^Test_Server)t.data
	for _ in 0..<4 {
		client, _, err := net.accept_tcp(srv.listener)
		if err != nil { break }
		if sync.atomic_load(&srv.stopping) {
			net.close(client)
			break
		}
		buf: [1024]u8
		n, _ := net.recv_tcp(client, buf[:])
		if n <= 0 {
			net.close(client)
			continue
		}
		sync.atomic_add(&srv.req_count, 1)
		hdr := fmt.tprintf("HTTP/1.1 200 OK\r\nContent-Type: image/qoi\r\nContent-Length: %d\r\nConnection: close\r\n\r\n", len(TINY_QOI))
		_, _ = net.send_tcp(client, transmute([]u8)hdr)
		_, _ = net.send_tcp(client, TINY_QOI[:])
		net.close(client)
	}
}

@(private = "file")
mock_upload :: proc(_: img.Tex_Desc, user: rawptr) -> (ui.Texture_Id, img.Tex_Error) {
	cnt := cast(^u32)user
	cnt^ += 1
	return {idx = cnt^, gen = 1}, .None
}

@(test)
test_std_http_and_storage_adapter :: proc(t: ^testing.T) {
	srv := new(Test_Server)
	sock, serr := net.listen_tcp(net.Endpoint{address = net.IP4_Loopback, port = 0})
	testing.expect(t, serr == nil)
	bound, _ := net.bound_endpoint(sock)
	srv.listener = sock
	srv.port = bound.port
	srv.thr = thread.create(test_server_proc)
	srv.thr.data = srv
	thread.start(srv.thr)
	defer {
		sync.atomic_store(&srv.stopping, true)
		if wake, derr := net.dial_tcp(net.Endpoint{address = net.IP4_Loopback, port = srv.port}); derr == nil {
			net.close(wake)
		}
		net.close(srv.listener)
		thread.join(srv.thr)
		thread.destroy(srv.thr)
		free(srv)
	}

	tmp_dir := fmt.tprintf("/tmp/chiib-img-std-test-%d", time.now()._nsec)
	defer os.remove_all(tmp_dir)
	store: stor.Store
	testing.expect_value(t, stor.store_open(&store, {root_dir = tmp_dir, namespace = "imgstd", quota_bytes = 1024 * 1024}), stor.Error.None)
	defer stor.store_close(&store)

	wakes := 0
	wake_cb :: proc(user: rawptr) { sync.atomic_add(cast(^int)user, 1) }

	client: http.Client
	http.client_init(&client, {on_wake = wake_cb, wake_user = &wakes})
	defer http.client_destroy(&client)

	url := fmt.tprintf("http://127.0.0.1:%d/item.qoi", srv.port)

	// Loader 1 fetches via HTTP and writes to chiib:storage.
	up1: u32 = 0
	cfg1 := ldr.Loader_Config{upload = mock_upload, upload_user = &up1}
	use_http(&cfg1, &client)
	use_storage(&cfg1, &store)

	l1: ldr.Loader
	ldr.loader_init(&l1, cfg1)
	deadline := time.tick_now()
	res1: ldr.Image_Result
	for time.duration_milliseconds(time.tick_since(deadline)) < 2000 {
		_ = ldr.loader_pump(&l1)
		res1 = ldr.loader_get(&l1, url)
		if res1.status == .Ready || res1.status == .Failed { break }
		time.sleep(5 * time.Millisecond)
	}
	testing.expect_value(t, res1.status, ldr.Image_Status.Ready)
	testing.expect_value(t, sync.atomic_load(&srv.req_count), 1)
	testing.expect(t, sync.atomic_load(&wakes) >= 1)
	ldr.loader_destroy(&l1)

	// Loader 2 hits chiib:storage with 0 additional HTTP requests.
	up2: u32 = 0
	cfg2 := ldr.Loader_Config{upload = mock_upload, upload_user = &up2}
	use_http(&cfg2, &client)
	use_storage(&cfg2, &store)

	l2: ldr.Loader
	ldr.loader_init(&l2, cfg2)
	defer ldr.loader_destroy(&l2)
	deadline2 := time.tick_now()
	res2: ldr.Image_Result
	for time.duration_milliseconds(time.tick_since(deadline2)) < 2000 {
		_ = ldr.loader_pump(&l2)
		res2 = ldr.loader_get(&l2, url)
		if res2.status == .Ready || res2.status == .Failed { break }
		time.sleep(5 * time.Millisecond)
	}
	testing.expect_value(t, res2.status, ldr.Image_Status.Ready)
	testing.expect_value(t, sync.atomic_load(&srv.req_count), 1)
	testing.expect_value(t, ldr.loader_stats(&l2).disk_hits, u64(1))
}
