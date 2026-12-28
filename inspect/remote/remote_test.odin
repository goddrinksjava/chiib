package inspect_remote

import "core:log"
import "core:mem"
import "core:net"
import "core:sync"
import "core:testing"
import "core:thread"
import "core:time"
import inspect "chiib:inspect"
import logging "chiib:logging"
import ui "chiib:ui"

@(test)
test_remote_client_timeout_bounds_stalled_target :: proc(t: ^testing.T) {
	// Listener accepts nothing/does not respond; client RPC must fail fast.
	ln, lerr := net.listen_tcp(net.Endpoint{address = net.IP4_Loopback, port = 0})
	testing.expect(t, lerr == nil)
	defer net.close(ln)
	bound, berr := net.bound_endpoint(ln)
	testing.expect(t, berr == nil)

	c: Client
	testing.expect(t, client_connect_with_timeout(&c, "127.0.0.1", bound.port, "tok", 80 * time.Millisecond))
	defer client_close(&c)
	start := time.now()
	resp, ok := client_call(&c, {method = "hello"})
	defer response_destroy(&resp)
	elapsed := time.duration_milliseconds(time.diff(start, time.now()))
	testing.expect(t, !ok, "stalled target returns failure instead of hanging")
	testing.expect(t, elapsed < 1500, "socket receive timeout bounds RPC latency")
}

@(test)
test_remote_server_invokes_wake_callback :: proc(t: ^testing.T) {
	hits: i32
	Wake :: proc(user: rawptr) {
		sync.atomic_add(cast(^i32)user, 1)
	}
	srv: Server
	testing.expect(t, server_start(&srv, {
		app_name = "wake-test", port = 0,
		wake = Wake, wake_user = &hits,
	}))
	defer server_stop(&srv)

	Poller :: struct {
		srv:  ^Server,
		stop: bool,
	}
	p := Poller{srv = &srv}
	poller_th := thread.create_and_start_with_poly_data(&p, proc(pl: ^Poller) {
		for !sync.atomic_load(&pl.stop) {
			_ = server_poll(pl.srv, nil)
			time.sleep(1 * time.Millisecond)
		}
	})
	defer {
		sync.atomic_store(&p.stop, true)
		thread.destroy(poller_th)
	}

	c: Client
	testing.expect(t, client_connect(&c, "127.0.0.1", srv.port, srv.token))
	defer client_close(&c)
	r, ok := client_call(&c, {method = "hello"})
	defer response_destroy(&r)
	testing.expect(t, ok && r.ok)
	testing.expect(t, sync.atomic_load(&hits) > 0, "server wake callback fires for queued RPC")
}

@(test)
test_remote_inspector_tcp_roundtrip :: proc(t: ^testing.T) {
	// Build a sample UI frame + log ring on the target.
	ctx: ui.Context
	ui.keymap_init(&ctx)
	defer ui.destroy_context(&ctx)

	ui.begin_frame(&ctx, {800, 600}, 2.0, 100)
	ui.column(&ctx, ui.Options{key = ui.key_from(0, "root"), width = ui.fill(), height = ui.fill()})
	ui.label(&ctx, "Hello Remote", ui.Options{key = ui.key_from(0, "lbl"), width = ui.fixed(120), height = ui.fixed(30), clickable = true})
	ui.end(&ctx)
	testing.expect_value(t, ui.end_frame(&ctx), ui.Error.None)

	ring: logging.Log_Ring
	logging.log_ring_init(&ring)
	defer logging.log_ring_destroy(&ring)
	logging.log_ring_push(&ring, .Info, "net", "GET /items 200")

	srv: Server
	testing.expect(t, server_start(&srv, {app_name = "test-app", port = 0}))
	defer server_stop(&srv)

	// Background poll loop simulating the UI thread draining server_poll.
	Poller :: struct {
		srv:  ^Server,
		ctx:  ^ui.Context,
		ring: ^logging.Log_Ring,
		stop: bool,
	}
	p := Poller{srv = &srv, ctx = &ctx, ring = &ring}
	poller_th := thread.create_and_start_with_poly_data(&p, proc(pl: ^Poller) {
		for !sync.atomic_load(&pl.stop) {
			_ = server_poll(pl.srv, pl.ctx, nil, pl.ring)
			time.sleep(1 * time.Millisecond)
		}
	})
	defer {
		sync.atomic_store(&p.stop, true)
		thread.destroy(poller_th)
	}

	// 1. Unauthorized token is rejected.
	bad_c: Client
	testing.expect(t, client_connect(&bad_c, "127.0.0.1", srv.port, "wrong-token"))
	bad_resp, bad_ok := client_call(&bad_c, {method = "hello"})
	defer response_destroy(&bad_resp)
	client_close(&bad_c)
	testing.expect(t, bad_ok && !bad_resp.ok && bad_resp.error == "unauthorized")

	// 2. Authorized client queries hello, tree.get, logs.query, control.freeze, control.pick_at.
	c: Client
	testing.expect(t, client_connect(&c, "127.0.0.1", srv.port, srv.token))
	defer client_close(&c)

	r_hello, ok1 := client_call(&c, {method = "hello"})
	defer response_destroy(&r_hello)
	testing.expect(t, ok1 && r_hello.ok)
	testing.expect_value(t, r_hello.hello.app, "test-app")
	testing.expect_value(t, r_hello.hello.node_count, 2)
	testing.expect_value(t, r_hello.hello.log_count, 1)

	r_tree, ok2 := client_call(&c, {method = "tree.get"})
	defer response_destroy(&r_tree)
	testing.expect(t, ok2 && r_tree.ok && len(r_tree.tree) == 2)
	testing.expect_value(t, r_tree.tree[1].text, "Hello Remote")

	r_logs, ok3 := client_call(&c, {method = "logs.query", limit = 10})
	defer response_destroy(&r_logs)
	testing.expect(t, ok3 && r_logs.ok && len(r_logs.logs) == 1)
	testing.expect_value(t, r_logs.logs[0].tag, "net")
	testing.expect_value(t, r_logs.logs[0].text, "GET /items 200")

	r_frz, ok4 := client_call(&c, {method = "control.freeze"})
	defer response_destroy(&r_frz)
	testing.expect(t, ok4 && r_frz.ok && r_frz.frozen)

	r_pick, ok5 := client_call(&c, {method = "control.pick_at", x = 10, y = 10})
	defer response_destroy(&r_pick)
	testing.expect(t, ok5 && r_pick.ok && r_pick.pick.idx == 1)

	// 3. Discovery file was written and is found by find_live_discoveries.
	discs := find_live_discoveries()
	defer {
		for &d in discs { destroy_discovery(&d) }
		delete(discs)
	}
	found_self := false
	for d in discs {
		if d.port == srv.port && d.token == srv.token && d.app == "test-app" {
			found_self = true
			break
		}
	}
	testing.expect(t, found_self)

	// 4. script.reload RPC dispatches to registered reloader.
	Reload_Capture :: struct {
		called:      bool,
		name:        string,
		source:      string,
		reset_state: bool,
	}
	cap: Reload_Capture
	server_set_script_reloader(&srv, proc(namespace, entry: string, scripts: []Script_File_Dto, reset_state: bool, user: rawptr, al: mem.Allocator) -> (bool, string) {
		c := cast(^Reload_Capture)user
		c.called = true
		if len(scripts) > 0 { c.name = scripts[0].name; c.source = scripts[0].source }
		c.reset_state = reset_state
		return true, ""
	}, &cap)
	r_rel, ok6 := client_call(&c, {method = "script.reload", script_namespace = "app", script_entry = "applet.luau", scripts = []Script_File_Dto{{name = "applet.luau", source = "return 1"}}, reset_state = true})
	defer response_destroy(&r_rel)
	testing.expect(t, ok6 && r_rel.ok && cap.called && cap.reset_state)
}

@(test)
test_remote_serves_previous_frame_during_build :: proc(t: ^testing.T) {
	ctx: ui.Context
	ui.keymap_init(&ctx)
	defer ui.destroy_context(&ctx)

	// Frame 1 completes with a node and pass timings.
	ui.begin_frame(&ctx, {400, 300}, 1, 0)
	ui.column(&ctx, ui.Options{key = ui.key_from(0, "root"), width = ui.fill(), height = ui.fill()})
	ui.label(&ctx, "Prev Frame", ui.Options{key = ui.key_from(0, "lbl"), width = ui.fixed(120), height = ui.fixed(30)})
	ui.end(&ctx)
	testing.expect_value(t, ui.end_frame(&ctx), ui.Error.None)
	ctx.pass_timings = ui.Pass_Timings_Us{build_us = 111, measure_us = 22, solve_us = 33, emit_us = 44, render_us = 55}

	// Frame 2 begins (as it does at the top of an app build before
	// server_poll): current tree is empty, previous frame is still intact.
	ui.begin_frame(&ctx, {400, 300}, 1, 16)
	testing.expect(t, ctx.in_frame)

	srv: Server
	testing.expect(t, server_start(&srv, {app_name = "frame-test", port = 0}))
	defer server_stop(&srv)

	Poller :: struct {
		srv:  ^Server,
		ctx:  ^ui.Context,
		stop: bool,
	}
	p := Poller{srv = &srv, ctx = &ctx}
	poller_th := thread.create_and_start_with_poly_data(&p, proc(pl: ^Poller) {
		for !sync.atomic_load(&pl.stop) {
			_ = server_poll(pl.srv, pl.ctx)
			time.sleep(1 * time.Millisecond)
		}
	})
	defer {
		sync.atomic_store(&p.stop, true)
		thread.destroy(poller_th)
	}

	c: Client
	testing.expect(t, client_connect(&c, "127.0.0.1", srv.port, srv.token))
	defer client_close(&c)

	r_hello, ok1 := client_call(&c, {method = "hello"})
	defer response_destroy(&r_hello)
	testing.expect(t, ok1 && r_hello.ok)
	testing.expect_value(t, r_hello.hello.node_count, 2)
	testing.expect_value(t, r_hello.hello.frame_no, u64(1))

	r_tree, ok2 := client_call(&c, {method = "tree.get"})
	defer response_destroy(&r_tree)
	testing.expect(t, ok2 && r_tree.ok && len(r_tree.tree) == 2)
	testing.expect_value(t, r_tree.tree[1].text, "Prev Frame")

	r_prof, ok3 := client_call(&c, {method = "profile.get"})
	defer response_destroy(&r_prof)
	testing.expect(t, ok3 && r_prof.ok)
	testing.expect_value(t, r_prof.profile.frame_no, u64(1))
	testing.expect_value(t, r_prof.profile.build_us, u32(111))
	testing.expect_value(t, r_prof.profile.layout_us, u32(55))
	testing.expect_value(t, r_prof.profile.walk_us, u32(44))
	testing.expect_value(t, r_prof.profile.render_us, u32(55))
}

@(test)
test_remote_snapshot_includes_shared_panel_fields :: proc(t: ^testing.T) {
	ctx: ui.Context
	ui.keymap_init(&ctx)
	ctx.inspect_enabled = true
	defer ui.destroy_context(&ctx)

	ui.begin_frame(&ctx, {320, 200}, 1, 0)
	ui.column(&ctx, ui.Options{key = ui.key_from(0, "root"), width = ui.fill(), height = ui.fill(), pad = ui.dp_pad(&ctx, 10), gap = ui.dp(&ctx, 6)})
	ui.label(&ctx, "Hello Snapshot", ui.Options{key = ui.key_from(0, "lbl"), width = ui.fixed(160), height = ui.fixed(28)})
	ui.end(&ctx)
	testing.expect_value(t, ui.end_frame(&ctx), ui.Error.None)
	ctx.pass_timings = ui.Pass_Timings_Us{build_us = 90, measure_us = 10, solve_us = 5, emit_us = 4, render_us = 30}

	ctrl: inspect.Controller
	inspect.inspect_init(&ctrl)
	defer inspect.inspect_destroy(&ctrl)
	Counters :: struct { count: int, dark: bool }
	counters := Counters{count = 7, dark = true}
	inspect.inspect_state_register(&ctrl, "app", &counters)

	srv: Server
	testing.expect(t, server_start(&srv, {app_name = "snapshot-test", port = 0}))
	defer server_stop(&srv)

	Poller :: struct { srv: ^Server, ctx: ^ui.Context, ctrl: ^inspect.Controller, stop: bool }
	p := Poller{srv = &srv, ctx = &ctx, ctrl = &ctrl}
	pth := thread.create_and_start_with_poly_data(&p, proc(pl: ^Poller) {
		for !sync.atomic_load(&pl.stop) {
			_ = server_poll(pl.srv, pl.ctx, pl.ctrl)
			time.sleep(1 * time.Millisecond)
		}
	})
	defer {
		sync.atomic_store(&p.stop, true)
		thread.destroy(pth)
	}

	c: Client
	testing.expect(t, client_connect(&c, "127.0.0.1", srv.port, srv.token))
	defer client_close(&c)
	r, ok := client_call(&c, {method = "snapshot.get", limit = 10})
	defer response_destroy(&r)
	testing.expect(t, ok && r.ok)
	testing.expect_value(t, r.hello.app, "snapshot-test")
	testing.expect(t, len(r.tree) >= 2)
	found_label := false
	for nd in r.tree {
		if nd.text == "Hello Snapshot" {
			found_label = true
			testing.expect(t, nd.debug_name != "" || nd.file != "" || nd.decl_header != 0)
		}
	}
	testing.expect(t, found_label, "snapshot tree carries label text")
	testing.expect(t, len(r.state) >= 1, "snapshot state carries registered roots")
	testing.expect(t, r.profile.build_us == 90 && r.profile.timings.build_us == 90)
	testing.expect(t, r.profile.walk_us == 4)

	r_pick, okp := client_call(&c, {method = "control.pick_begin"})
	defer response_destroy(&r_pick)
	testing.expect(t, okp && r_pick.ok && r_pick.pick.armed)
	r_cancel, okc := client_call(&c, {method = "control.pick_cancel"})
	defer response_destroy(&r_cancel)
	testing.expect(t, okc && r_cancel.ok && !r_cancel.pick.armed)
}
