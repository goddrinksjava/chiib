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

INSPECTOR_RPC_TIMEOUT :: 750 * time.Millisecond

Worker_Job_Kind :: enum {
	Discover,
	Connect,
	Poll,
	Command,
	Run_App,
	Stop_App,
}

Worker_Job :: struct {
	kind:       Worker_Job_Kind,
	host:       string,
	port:       int,
	token:      string,
	method:     string,
	limit:      int,
	active_tab: i32,
	app_dir:    string,
	target_id:  string,
	target_abi: string,
}

Worker_Result_Kind :: enum {
	Discover,
	Connect,
	Poll,
	Command,
	Run_App,
	Stop_App,
}

Worker_Result :: struct {
	kind:        Worker_Result_Kind,
	targets:     [dynamic]dev.Target,
	sessions:    [dynamic]dev.Session,
	connected:   bool,
	hello:       remote.Rpc_Response,
	tab_idx:     i32,
	tab_resp:    remote.Rpc_Response,
	error_msg:   string,
	frozen:      bool,
	has_frozen:  bool,
	run_ok:      bool,
	run_android: bool,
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
	managed:         dev.Managed_Process,
}

worker_job_destroy :: proc(j: ^Worker_Job, allocator := context.allocator) {
	delete(j.host, allocator)
	delete(j.token, allocator)
	delete(j.method, allocator)
	delete(j.app_dir, allocator)
	delete(j.target_id, allocator)
	delete(j.target_abi, allocator)
	j^ = {}
}

worker_result_destroy :: proc(r: ^Worker_Result, allocator := context.allocator) {
	dev.targets_destroy(&r.targets, allocator)
	dev.sessions_destroy(&r.sessions, allocator)
	remote.response_destroy(&r.hello, allocator)
	remote.response_destroy(&r.tab_resp, allocator)
	delete(r.error_msg, allocator)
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
	switch job.kind {
	case .Discover:
		res.kind = .Discover
		res.targets = dev.discover_targets(w.allocator)
		res.sessions = dev.discover_sessions(w.allocator)

	case .Connect:
		remote.client_close(&w.client)
		w.connected = false
		res.kind = .Connect
		if len(job.host) > 0 && job.port > 0 {
			if remote.client_connect_with_timeout(&w.client, job.host, job.port, job.token, INSPECTOR_RPC_TIMEOUT, w.allocator) {
				w.connected = true
			} else {
				res.error_msg = strings.clone("connect failed", w.allocator)
			}
		}
		res.connected = w.connected

	case .Poll:
		res.kind = .Poll
		res.tab_idx = job.active_tab
		if !w.connected { break }

		hello, hok := remote.client_call(&w.client, {method = "hello"}, w.allocator)
		if !hok || !hello.ok {
			if hok { remote.response_destroy(&hello, w.allocator) }
			remote.client_close(&w.client)
			w.connected = false
			res.connected = false
			res.error_msg = strings.clone("connection lost", w.allocator)
			break
		}
		res.hello = hello

		req := remote.Rpc_Request{method = "tree.get"}
		switch job.active_tab {
		case 0: req.method = "tree.get"
		case 1: req.method = "state.get"
		case 2:
			req.method = "logs.query"
			req.limit = job.limit > 0 ? job.limit : 250
		case 3: req.method = "profile.get"
		}
		tab_r, tok := remote.client_call(&w.client, req, w.allocator)
		if !tok {
			remote.client_close(&w.client)
			w.connected = false
			res.connected = false
			res.error_msg = strings.clone("connection lost", w.allocator)
		} else if tab_r.ok {
			res.tab_resp = tab_r
			res.connected = true
		} else {
			remote.response_destroy(&tab_r, w.allocator)
			res.connected = true
		}

	case .Command:
		res.kind = .Command
		if !w.connected {
			res.error_msg = strings.clone("not connected", w.allocator)
			break
		}
		r, ok := remote.client_call(&w.client, {method = job.method}, w.allocator)
		if !ok || !r.ok {
			if ok { remote.response_destroy(&r, w.allocator) }
			res.error_msg = strings.clone("command failed", w.allocator)
			break
		}
		res.has_frozen = true
		res.frozen = r.frozen
		remote.response_destroy(&r, w.allocator)

	case .Run_App:
		res.kind = .Run_App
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
			ok, err_msg := dev.run_android_app(cfg, w.allocator)
			if !ok {
				res.error_msg = err_msg
			} else {
				res.run_ok = true
				res.run_android = true
			}
		}

	case .Stop_App:
		res.kind = .Stop_App
		dev.stop_app(&w.managed)
		res.run_ok = true
	}
	return
}
