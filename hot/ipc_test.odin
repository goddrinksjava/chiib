package hot

import "core:net"
import "core:testing"
import "core:thread"

@(test)
test_ipc_header_size_and_loopback_roundtrip :: proc(tst: ^testing.T) {
	testing.expect_value(tst, size_of(Ipc_Header), 16)

	ep := net.Endpoint{address = net.IP4_Loopback, port = 0}
	listener, lerr := net.listen_tcp(ep)
	if lerr != nil {
		// Sandbox may block loopback listen; skip cleanly.
		testing.expect(tst, true, "skipped: loopback listen blocked")
		return
	}
	defer net.close(listener)

	bound_ep, berr := net.bound_endpoint(listener)
	testing.expect(tst, berr == nil && bound_ep.port > 0, "ephemeral port assigned")

	Server_Arg :: struct {
		listener: net.TCP_Socket,
		ok:       bool,
	}
	arg := Server_Arg{listener = listener}
	th := thread.create_and_start_with_poly_data(&arg, proc(a: ^Server_Arg) {
		cli, _, aerr := net.accept_tcp(a.listener)
		if aerr != nil { return }
		defer net.close(cli)
		req, rok := ipc_recv_json(cli)
		if !rok { return }
		defer delete(req)
		if string(req) != `{"cmd":"ping"}` { return }
		a.ok = ipc_send_json(cli, transmute([]u8)string(`{"ok":true}`))
	})

	cli, cerr := net.dial_tcp(bound_ep)
	testing.expect(tst, cerr == nil, "client connected to loopback")
	if cerr == nil {
		defer net.close(cli)
		testing.expect(tst, ipc_send_json(cli, transmute([]u8)string(`{"cmd":"ping"}`)), "send ok")
		rep, rok := ipc_recv_json(cli)
		testing.expect(tst, rok, "recv ok")
		defer delete(rep)
		testing.expect_value(tst, string(rep), `{"ok":true}`)
	}
	thread.join(th)
	thread.destroy(th)
	testing.expect(tst, arg.ok, "server handled framed roundtrip")
}
