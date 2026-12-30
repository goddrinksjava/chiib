package http

// OkHttp-style bounded, lazy HTTP worker dispatcher.
//
// Starts with 0 OS threads, spawns workers lazily on demand up to
// `max_requests` (default 64) while limiting concurrent calls to any single
// host to `max_requests_per_host` (default 5). Requests beyond either limit
// wait in a FIFO ready queue (never run inline, never fail with "busy").
// Idle workers exit after `worker_idle_timeout_ms` (default 60 s) so quiet
// apps drop back to 0 background threads.

import "core:mem"
import "core:strings"
import "core:sync"
import "core:thread"
import "core:time"

// Wake_Proc is invoked from a worker thread after an async job finishes so a
// GUI shell can wake its event loop immediately from 0 Hz idle (e.g. via
// `shell.handle_request_frame`).
Wake_Proc :: #type proc(user: rawptr)

// Dispatch_Proc executes one queued background job on a dispatcher worker thread.
Dispatch_Proc :: #type proc(user: rawptr)

// Dispatcher_Stats reports a point-in-time snapshot of the Client's async
// worker pool and queue depth.
Dispatcher_Stats :: struct {
	active_requests: int,
	queued_requests: int,
	worker_threads:  int,
}

@(private = "package")
Dispatch_Job :: struct {
	host: string, // lowercase host, owned by dispatcher
	fn:   Dispatch_Proc,
	user: rawptr,
}

@(private = "file")
Worker_Slot :: struct {
	thr:    ^thread.Thread,
	exited: bool,
	disp:   ^Dispatcher,
}

@(private = "package")
Dispatcher :: struct {
	client:                ^Client,
	allocator:             mem.Allocator,
	mu:                    sync.Mutex,
	cond:                  sync.Cond,
	max_requests:          int,
	max_requests_per_host: int,
	idle_timeout_ms:       i64,
	closing:               bool,
	active_total:          int,
	idle_workers:          int,
	live_workers:          int,
	active_by_host:        map[string]int,
	ready:                 [dynamic]Dispatch_Job,
	workers:               [dynamic]^Worker_Slot,
}

@(private = "package")
dispatcher_init :: proc(d: ^Dispatcher, c: ^Client, cfg: Client_Config, allocator: mem.Allocator) {
	d^ = {}
	d.client = c
	d.allocator = allocator
	d.max_requests = cfg.max_requests > 0 ? cfg.max_requests : 64
	d.max_requests_per_host = cfg.max_requests_per_host > 0 ? cfg.max_requests_per_host : 5
	if d.max_requests_per_host > d.max_requests {
		d.max_requests_per_host = d.max_requests
	}
	d.idle_timeout_ms = cfg.worker_idle_timeout_ms > 0 ? cfg.worker_idle_timeout_ms : 60_000
	d.active_by_host = make(map[string]int, 8, allocator)
	d.ready = make([dynamic]Dispatch_Job, 0, 8, allocator)
	d.workers = make([dynamic]^Worker_Slot, 0, 8, allocator)
}

@(private = "file")
reap_exited_locked :: proc(d: ^Dispatcher) {
	for i := len(d.workers) - 1; i >= 0; i -= 1 {
		ws := d.workers[i]
		if ws.exited {
			if ws.thr != nil {
				thread.join(ws.thr)
				thread.destroy(ws.thr)
			}
			free(ws, d.allocator)
			ordered_remove(&d.workers, i)
		}
	}
}

@(private = "file")
take_eligible_job_locked :: proc(d: ^Dispatcher) -> (job: Dispatch_Job, ok: bool) {
	if d.active_total >= d.max_requests || len(d.ready) == 0 { return {}, false }
	for j, i in d.ready {
		host_cnt := d.active_by_host[j.host]
		if host_cnt < d.max_requests_per_host {
			ordered_remove(&d.ready, i)
			d.active_total += 1
			if host_cnt == 0 {
				d.active_by_host[strings.clone(j.host, d.allocator)] = 1
			} else {
				d.active_by_host[j.host] = host_cnt + 1
			}
			return j, true
		}
	}
	return {}, false
}

@(private = "file")
has_eligible_job_locked :: proc(d: ^Dispatcher) -> bool {
	if d.active_total >= d.max_requests || len(d.ready) == 0 { return false }
	for j in d.ready {
		if d.active_by_host[j.host] < d.max_requests_per_host {
			return true
		}
	}
	return false
}

@(private = "file")
dispatcher_worker :: proc(t: ^thread.Thread) {
	ws := cast(^Worker_Slot)t.data
	d := ws.disp
	if d.allocator.procedure != nil {
		context.allocator = d.allocator
	}

	for {
		sync.mutex_lock(&d.mu)
		job, got := take_eligible_job_locked(d)
		for !got {
			if d.closing {
				d.live_workers -= 1
				ws.exited = true
				sync.mutex_unlock(&d.mu)
				return
			}
			d.idle_workers += 1
			signaled := sync.cond_wait_with_timeout(&d.cond, &d.mu, time.Duration(d.idle_timeout_ms) * time.Millisecond)
			d.idle_workers -= 1
			job, got = take_eligible_job_locked(d)
			if !got && !signaled && !d.closing {
				// Idle timeout expired with no eligible work: exit to shrink back toward 0 threads.
				d.live_workers -= 1
				ws.exited = true
				sync.mutex_unlock(&d.mu)
				return
			}
		}
		sync.mutex_unlock(&d.mu)

		if job.fn != nil {
			job.fn(job.user)
		}
		free_all(context.temp_allocator)

		wake_fn: Wake_Proc
		wake_user: rawptr
		sync.mutex_lock(&d.mu)
		d.active_total -= 1
		if cur, ok := d.active_by_host[job.host]; ok {
			if cur <= 1 {
				owned_k, _ := delete_key(&d.active_by_host, job.host)
				delete(owned_k, d.allocator)
			} else {
				d.active_by_host[job.host] = cur - 1
			}
		}
		delete(job.host, d.allocator)
		if d.client != nil {
			wake_fn = d.client.on_wake
			wake_user = d.client.wake_user
		}
		if has_eligible_job_locked(d) {
			if d.idle_workers > 0 {
				sync.cond_broadcast(&d.cond)
			} else if d.live_workers < d.max_requests && !d.closing {
				reap_exited_locked(d)
				spawn_worker_locked(d)
			}
		}
		sync.mutex_unlock(&d.mu)

		if wake_fn != nil {
			wake_fn(wake_user)
		}
	}
}

@(private = "file")
spawn_worker_locked :: proc(d: ^Dispatcher) {
	ws := new(Worker_Slot, d.allocator)
	ws.disp = d
	ws.thr = thread.create(dispatcher_worker)
	ws.thr.data = ws
	d.live_workers += 1
	append(&d.workers, ws)
	thread.start(ws.thr)
}

@(private = "file")
extract_host_lower :: proc(raw_url: string, allocator: mem.Allocator) -> string {
	if pu, err := url_parse(raw_url); err == .None && len(pu.host) > 0 {
		return strings.to_lower(pu.host, allocator)
	}
	return strings.clone("", allocator)
}

// client_enqueue submits an asynchronous job targeting `raw_url` to `c`'s
// OkHttp-style dispatcher. Returns false only if `c` is nil or shutting down.
// Never blocks the caller, never runs inline, and never fails with "busy".
client_enqueue :: proc(c: ^Client, raw_url: string, fn: Dispatch_Proc, user: rawptr) -> bool {
	if c == nil || fn == nil { return false }
	d := &c.dispatcher
	host := extract_host_lower(raw_url, d.allocator)

	sync.mutex_lock(&d.mu)
	if d.closing {
		sync.mutex_unlock(&d.mu)
		delete(host, d.allocator)
		return false
	}
	reap_exited_locked(d)
	append(&d.ready, Dispatch_Job{host = host, fn = fn, user = user})
	if has_eligible_job_locked(d) {
		if d.idle_workers > 0 {
			sync.cond_signal(&d.cond)
		} else if d.live_workers < d.max_requests {
			spawn_worker_locked(d)
		}
	}
	sync.mutex_unlock(&d.mu)
	return true
}

// client_dispatcher_stats returns a point-in-time snapshot of active requests,
// queued requests, and live worker threads on `c`.
client_dispatcher_stats :: proc(c: ^Client) -> Dispatcher_Stats {
	if c == nil { return {} }
	d := &c.dispatcher
	sync.mutex_lock(&d.mu)
	st := Dispatcher_Stats{
		active_requests = d.active_total,
		queued_requests = len(d.ready),
		worker_threads  = d.live_workers,
	}
	sync.mutex_unlock(&d.mu)
	return st
}

@(private = "package")
dispatcher_destroy :: proc(d: ^Dispatcher) {
	if d == nil || d.allocator.procedure == nil { return }
	sync.mutex_lock(&d.mu)
	d.closing = true
	sync.cond_broadcast(&d.cond)
	// Take ownership of the workers slice so we can join outside the mutex.
	workers := make([]^Worker_Slot, len(d.workers), d.allocator)
	copy(workers, d.workers[:])
	clear(&d.workers)
	sync.mutex_unlock(&d.mu)

	for ws in workers {
		if ws.thr != nil {
			thread.join(ws.thr)
			thread.destroy(ws.thr)
		}
		free(ws, d.allocator)
	}
	delete(workers, d.allocator)

	sync.mutex_lock(&d.mu)
	for j in d.ready {
		delete(j.host, d.allocator)
	}
	delete(d.ready)
	delete(d.workers)
	for k in d.active_by_host {
		delete(k, d.allocator)
	}
	delete(d.active_by_host)
	sync.mutex_unlock(&d.mu)
}
