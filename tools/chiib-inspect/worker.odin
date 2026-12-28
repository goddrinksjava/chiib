package main

// Background worker for chiib-inspect. All TCP RPCs and target discovery run
// here so the companion UI thread never blocks on a stalled or parked target.
// The UI posts Jobs and drains owned Results during build.

import "core:mem"
import "core:strings"
import "core:sync"
import "core:thread"
import "core:time"
import dev "chiib:dev"
import remote "chiib:inspect/remote"

INSPECTOR_RPC_TIMEOUT :: 2 * time.Second

Worker_Job_Kind :: enum {
	Discover,
	Connect,
	Disconnect,
	Poll,
	Command,
	Ext_Call,
	Capture_Frame,
	Run_App,
	Stop_App,
}

Worker_Job :: struct {
	kind:       Worker_Job_Kind,
	gen:        u64,
	host:       string,
	port:       int,
	token:      string,
	method:     string,
	limit:      int,
	active_tab: i32,
	app_dir:    string,
	target_id:  string,
	target_abi: string,
	armed:      bool,
	max_bytes:  int,
	window_ms:  i64,
	slot:       i32,
	max_side:   i32,
	ext_id:     u64,
	ext_name:   string,
	ext_cmd:    string,
	ext_arg:    string,
}

Worker_Result_Kind :: enum {
	Discover,
	Connect,
	Disconnect,
	Poll,
	Command,
	Ext_Call,
	Capture_Frame,
	Run_App,
	Stop_App,
}

Worker_Result :: struct {
	kind:        Worker_Result_Kind,
	gen:         u64,
	targets:     [dynamic]dev.Target,
	sessions:    [dynamic]dev.Session,
	connected:   bool,
	hello:       remote.Rpc_Response,
	snapshot:    remote.Rpc_Response,
	tab_idx:     i32,
	tab_resp:    remote.Rpc_Response,
	error_msg:   string,
	frozen:      bool,
	has_frozen:  bool,
	run_ok:        bool,
	run_android:   bool,
	run_host_port: int,
	run_target_id: string,
	slot:          i32,
	ext_id:        u64,
}

Worker :: struct {
	allocator: mem.Allocator,
	mu:        sync.Mutex,
	jobs:      [dynamic]Worker_Job,
	results:   [dynamic]Worker_Result,
	stop:      bool,
	th:        ^thread.Thread,

	// Worker-thread-only state.
	client:          remote.Client,
	connected:       bool,
	conn_host:       string,
	conn_port:       int,
	conn_token:      string,
	managed:         dev.Managed_Process,
}

@(private = "file")
worker_clear_target :: proc(w: ^Worker) {
	delete(w.conn_host, w.allocator)
	delete(w.conn_token, w.allocator)
	w.conn_host = ""
	w.conn_token = ""
	w.conn_port = 0
}

@(private = "file")
worker_set_target :: proc(w: ^Worker, host: string, port: int, token: string) {
	worker_clear_target(w)
	w.conn_host = strings.clone(host, w.allocator)
	w.conn_port = port
	w.conn_token = strings.clone(token, w.allocator)
}

@(private = "file")
worker_reconnect :: proc(w: ^Worker) -> bool {
	remote.client_close(&w.client)
	w.connected = false
	if len(w.conn_host) == 0 || w.conn_port <= 0 { return false }
	if remote.client_connect_with_timeout(&w.client, w.conn_host, w.conn_port, w.conn_token, INSPECTOR_RPC_TIMEOUT, w.allocator) {
		w.connected = true
		return true
	}
	return false
}

worker_job_destroy :: proc(j: ^Worker_Job, allocator := context.allocator) {
	delete(j.host, allocator)
	delete(j.token, allocator)
	delete(j.method, allocator)
	delete(j.app_dir, allocator)
	delete(j.target_id, allocator)
	delete(j.target_abi, allocator)
	delete(j.ext_name, allocator)
	delete(j.ext_cmd, allocator)
	delete(j.ext_arg, allocator)
	j^ = {}
}

worker_result_destroy :: proc(r: ^Worker_Result, allocator := context.allocator) {
	dev.targets_destroy(&r.targets, allocator)
	dev.sessions_destroy(&r.sessions, allocator)
	remote.response_destroy(&r.hello, allocator)
	remote.response_destroy(&r.snapshot, allocator)
	remote.response_destroy(&r.tab_resp, allocator)
	delete(r.error_msg, allocator)
	delete(r.run_target_id, allocator)
	r^ = {}
}

worker_start :: proc(w: ^Worker, allocator := context.allocator) {
	w.allocator = allocator
	w.jobs = make([dynamic]Worker_Job, 0, 8, allocator)
	w.results = make([dynamic]Worker_Result, 0, 8, allocator)
	w.th = thread.create_and_start_with_poly_data(w, worker_loop)
}

worker_enqueue :: proc(w: ^Worker, job: Worker_Job) {
	sync.mutex_lock(&w.mu)
	append(&w.jobs, job)
	sync.mutex_unlock(&w.mu)
}

worker_drain :: proc(w: ^Worker, out: ^[dynamic]Worker_Result) {
	sync.mutex_lock(&w.mu)
	for r in w.results { append(out, r) }
	clear(&w.results)
	sync.mutex_unlock(&w.mu)
}

worker_stop :: proc(w: ^Worker) {
	if w == nil || w.th == nil { return }
	sync.mutex_lock(&w.mu)
	w.stop = true
	sync.mutex_unlock(&w.mu)
	thread.destroy(w.th)
	w.th = nil
	worker_clear_target(w)
	for i in 0 ..< len(w.jobs) { worker_job_destroy(&w.jobs[i], w.allocator) }
	clear(&w.jobs)
	delete(w.jobs)
	for i in 0 ..< len(w.results) { worker_result_destroy(&w.results[i], w.allocator) }
	clear(&w.results)
	delete(w.results)
}

worker_loop :: proc(w: ^Worker) {
	for {
		sync.mutex_lock(&w.mu)
		if w.stop {
			sync.mutex_unlock(&w.mu)
			break
		}
		has_job := len(w.jobs) > 0
		job: Worker_Job
		if has_job {
			job = w.jobs[0]
			ordered_remove(&w.jobs, 0)
		}
		sync.mutex_unlock(&w.mu)
		if !has_job {
			time.sleep(4 * time.Millisecond)
			continue
		}

		res := worker_execute(w, &job)
		worker_job_destroy(&job, w.allocator)

		sync.mutex_lock(&w.mu)
		if w.stop {
			sync.mutex_unlock(&w.mu)
			worker_result_destroy(&res, w.allocator)
			break
		}
		append(&w.results, res)
		sync.mutex_unlock(&w.mu)
	}
	dev.stop_app(&w.managed)
	remote.client_close(&w.client)
}

worker_execute :: proc(w: ^Worker, job: ^Worker_Job) -> (res: Worker_Result) {
	res.gen = job.gen
	switch job.kind {
	case .Discover:
		res.kind = .Discover
		res.targets = dev.discover_targets(w.allocator)
		res.sessions = dev.discover_sessions(w.allocator)

	case .Connect:
		remote.client_close(&w.client)
		w.connected = false
		worker_clear_target(w)
		res.kind = .Connect
		if len(job.host) > 0 && job.port > 0 {
			worker_set_target(w, job.host, job.port, job.token)
			if remote.client_connect_with_timeout(&w.client, job.host, job.port, job.token, INSPECTOR_RPC_TIMEOUT, w.allocator) {
				w.connected = true
			} else {
				res.error_msg = strings.clone("connect failed", w.allocator)
			}
		}
		res.connected = w.connected

	case .Disconnect:
		res.kind = .Disconnect
		remote.client_close(&w.client)
		w.connected = false
		worker_clear_target(w)
		res.connected = false

	case .Poll:
		res.kind = .Poll
		res.tab_idx = job.active_tab
		if !w.connected {
			res.connected = false
			break
		}

		// One combined snapshot RPC per poll keeps all tabs consistent. Retry
		// once with a fresh socket on transient timeout/broken pipe.
		for attempt in 0 ..< 2 {
			resp, ok := remote.client_call(&w.client, {method = "snapshot.get", limit = job.limit > 0 ? job.limit : 250}, w.allocator)
			if !ok {
				remote.client_close(&w.client)
				w.connected = false
				if attempt == 0 && worker_reconnect(w) { continue }
				res.connected = false
				res.error_msg = strings.clone("connection lost", w.allocator)
				break
			}
			if !resp.ok {
				res.connected = true
				res.error_msg = strings.clone(len(resp.error) > 0 ? resp.error : "snapshot failed", w.allocator)
				remote.response_destroy(&resp, w.allocator)
				break
			}
			res.snapshot = resp
			res.connected = true
			break
		}

	case .Command:
		res.kind = .Command
		if !w.connected {
			res.connected = false
			res.error_msg = strings.clone("not connected", w.allocator)
			break
		}
		req := remote.Rpc_Request{
			method    = job.method,
			armed     = job.armed,
			max_bytes = job.max_bytes,
			window_ms = job.window_ms,
		}
		r, ok := remote.client_call(&w.client, req, w.allocator)
		if !ok {
			w.connected = false
			res.connected = false
			res.error_msg = strings.clone("connection lost", w.allocator)
			break
		}
		res.connected = true
		if !r.ok {
			res.error_msg = strings.clone(len(r.error) > 0 ? r.error : "command failed", w.allocator)
			remote.response_destroy(&r, w.allocator)
			break
		}
		if job.method == "control.freeze" || job.method == "control.unfreeze" {
			res.has_frozen = true
			res.frozen = r.frozen
		}
		remote.response_destroy(&r, w.allocator)

	case .Ext_Call:
		res.kind = .Ext_Call
		res.ext_id = job.ext_id
		if !w.connected {
			res.connected = false
			break
		}
		r, ok := remote.client_call(&w.client, {
			method   = "ext.call",
			ext_name = job.ext_name,
			ext_cmd  = job.ext_cmd,
			ext_arg  = job.ext_arg,
		}, w.allocator)
		if !ok {
			remote.client_close(&w.client)
			w.connected = false
			res.connected = false
			res.error_msg = strings.clone("connection lost", w.allocator)
			break
		}
		res.connected = true
		if r.ok {
			res.tab_resp = r
		} else {
			res.error_msg = strings.clone(len(r.error) > 0 ? r.error : "extension call failed", w.allocator)
			remote.response_destroy(&r, w.allocator)
		}

	case .Capture_Frame:
		res.kind = .Capture_Frame
		res.slot = job.slot
		if !w.connected {
			res.connected = false
			break
		}
		r, ok := remote.client_call(&w.client, {
			method   = "capture.frame",
			slot     = job.slot,
			max_side = job.max_side > 0 ? job.max_side : 640,
		}, w.allocator)
		if !ok {
			remote.client_close(&w.client)
			w.connected = false
			res.connected = false
			res.error_msg = strings.clone("connection lost", w.allocator)
			break
		}
		res.connected = true
		res.tab_resp = r

	case .Run_App:
		res.kind = .Run_App
		remote.client_close(&w.client)
		w.connected = false
		worker_clear_target(w)
		res.connected = false
		if job.target_id == "desktop" {
			dev.stop_app(&w.managed)
			cfg := dev.Run_Config{
				app_dir   = job.app_dir,
				target_id = "desktop",
				inspect   = true,
			}
			proc_h, err_msg := dev.start_desktop_app(cfg, false, w.allocator)
			if len(err_msg) > 0 {
				res.error_msg = err_msg
			} else {
				w.managed = proc_h
				res.run_ok = true
			}
		} else {
			abis: []string
			if len(job.target_abi) > 0 { abis = []string{job.target_abi} }
			cfg := dev.Run_Config{
				app_dir   = job.app_dir,
				target_id = job.target_id,
				abis      = abis,
				inspect   = true,
			}
			host_port, ok, err_msg := dev.run_android_app(cfg, w.allocator)
			if !ok {
				res.error_msg = err_msg
			} else {
				res.run_ok = true
				res.run_android = true
				res.run_host_port = host_port
				res.run_target_id = strings.clone(job.target_id, w.allocator)
			}
		}

	case .Stop_App:
		res.kind = .Stop_App
		dev.stop_app(&w.managed)
		remote.client_close(&w.client)
		w.connected = false
		worker_clear_target(w)
		res.run_ok = true
		res.connected = false
	}
	return
}
