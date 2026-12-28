package http_inspect

import "core:fmt"
import "core:net"
import "core:strings"
import "core:sync"
import "core:testing"
import "core:thread"
import "core:time"
import http "chiib:http"
import ins "chiib:inspect"
import remote "chiib:inspect/remote"


@(test)
test_remote_network_extension_roundtrip :: proc(tst: ^testing.T) {
	srv := new(Echo_Srv)
	defer free(srv)
	sock, lerr := net.listen_tcp(net.Endpoint{address = net.IP4_Loopback, port = 0})
	testing.expect(tst, lerr == nil)
	ep, _ := net.bound_endpoint(sock)
	srv.listener = sock
	srv.port = ep.port
	srv.thr = thread.create(echo_srv_proc)
	srv.thr.data = srv
	thread.start(srv.thr)
	defer {
		net.close(srv.listener)
		thread.join(srv.thr)
		thread.destroy(srv.thr)
	}

	rsrv: remote.Server
	testing.expect(tst, remote.server_start(&rsrv, {app_name = "net-test", port = 0}))
	defer remote.server_stop(&rsrv)

	// Background poller drains server requests on the UI thread.
	Poller :: struct { srv: ^remote.Server, stop: bool }
	p := Poller{srv = &rsrv}
	pth := thread.create_and_start_with_poly_data(&p, proc(pl: ^Poller) {
		for !sync.atomic_load(&pl.stop) {
			_ = remote.server_poll(pl.srv, nil)
			time.sleep(1 * time.Millisecond)
		}
	})
	defer {
		sync.atomic_store(&p.stop, true)
		thread.destroy(pth)
	}

	client: http.Client
	http.client_init(&client, http.Client_Config{base_url = fmt.tprintf("http://127.0.0.1:%d", srv.port)})
	defer http.client_destroy(&client)

	ni := attach_remote(&client, &rsrv)
	testing.expect(tst, ni != nil)
	defer detach_remote(ni, &rsrv)

	r1, e1 := http.get(&client, "/remote-first")
	defer http.response_destroy(&r1)
	testing.expect(tst, e1 == .None && r1.status == 200)
	r2, e2 := http.get(&client, "/remote-second")
	defer http.response_destroy(&r2)
	testing.expect(tst, e2 == .None && r2.status == 200)

	rc: remote.Client
	testing.expect(tst, remote.client_connect(&rc, "127.0.0.1", rsrv.port, rsrv.token))
	defer remote.client_close(&rc)

	r_exts, ok1 := remote.client_call(&rc, {method = "ext.list"})
	defer remote.response_destroy(&r_exts)
	testing.expect(tst, ok1 && r_exts.ok && len(r_exts.extensions) == 1)
	testing.expect_value(tst, r_exts.extensions[0].id, NETWORK_EXT_ID)
	testing.expect_value(tst, r_exts.extensions[0].tab_label, "Net")

	r_snap, ok2 := remote.client_call(&rc, {method = "ext.call", ext_name = "net", ext_cmd = "snapshot"})
	defer remote.response_destroy(&r_snap)
	testing.expect(tst, ok2 && r_snap.ok)

	view: Network_Inspector
	network_view_init(&view)
	defer network_view_destroy(&view)
	testing.expect(tst, network_view_apply_json(&view, r_snap.ext_out))
	testing.expect_value(tst, len(view.entries), 2)
	testing.expect(tst, strings.contains(view.entries[0].url, "/remote-first"))
	testing.expect(tst, len(view.entries[0].res_headers) >= 2)
	testing.expect(tst, string(view.entries[0].res_body) == `{"ok":true}`)
	testing.expect(tst, strings.contains(view.entries[1].url, "/remote-second"))
}
