package db

import "core:mem"
import "core:strings"
import "core:sync"
import "core:thread"

// Job_Id uniquely identifies an async job submitted to a `Worker` (0 = invalid).
Job_Id :: distinct u64

// Job_Kind identifies the operation executed by a `Completed_Job`.
Job_Kind :: enum u8 {
	Query,
	Exec,
	Batch,
	Run,
}

// Job_Opts configures optional latest-wins cancellation and caller tagging.
// When `slot != 0`, submitting a new job on the same `slot` cancels any
// queued (unstarted) jobs on that slot and marks superseded in-flight results
// as `.Cancelled`.
Job_Opts :: struct {
	slot: u32,
	tag:  u64,
}

// Batch_Stmt is one SQL statement and bound parameters inside `batch_async`.
Batch_Stmt :: struct {
	sql:    string,
	params: []Value,
}

// Run_Proc is a native Odin callback executed on the `Worker`'s DB thread with
// exclusive access to `d`.
Run_Proc :: proc(d: ^DB, user: rawptr) -> Error

// Completed_Job carries the outcome of an async `Worker` job back to the UI
// thread. Always release with `completed_job_destroy`.
Completed_Job :: struct {
	id:        Job_Id,
	kind:      Job_Kind,
	slot:      u32,
	tag:       u64,
	err:       Error,
	err_msg:   string,     // SQLite error text when `err != .None`
	changes:   i64,        // affected rows for Exec / Batch
	result:    Result_Set, // populated for Query when `err == .None`
	user:      rawptr,     // echoed back for Run jobs
	allocator: mem.Allocator,
}

// completed_job_destroy frees `cj.err_msg` and `cj.result`, then zeroes `cj`.
completed_job_destroy :: proc(cj: ^Completed_Job) {
	if cj == nil { return }
	al := cj.allocator.procedure != nil ? cj.allocator : context.allocator
	delete(cj.err_msg, al)
	result_destroy(&cj.result)
	cj^ = {}
}

// Worker_Config configures a single-thread background `Worker`.
Worker_Config :: struct {
	path:       string,
	open_opts:  Open_Options,
	migrations: []Migration, // optional; applied synchronously during worker_open
	max_queued: int,         // 0 = default 256
	on_wake:    proc(user: rawptr),
	wake_user:  rawptr,
}

@(private = "file")
Pending_Job :: struct {
	id:       Job_Id,
	kind:     Job_Kind,
	slot:     u32,
	slot_gen: u64,
	tag:      u64,
	sql:      string,
	params:   []Value,
	batch:    []Batch_Stmt,
	run_fn:   Run_Proc,
	user:     rawptr,
}

// Worker owns one SQLite3 connection on a dedicated background thread so UI
// frames never block on disk I/O. Submit jobs via `query_async`, `exec_async`,
// `batch_async`, `run_async`, or `run_async_poly`, and drain completions via
// `poll` / `take` on the UI thread.
Worker :: struct {
	db:            DB,
	allocator:     mem.Allocator,
	max_queued:    int,
	on_wake:       proc(user: rawptr),
	wake_user:     rawptr,

	mu:            sync.Mutex,
	cond:          sync.Cond,
	pending:       [dynamic]Pending_Job,
	completed:     [dynamic]Completed_Job,
	slot_gen:      map[u32]u64,
	next_id:       u64,
	running:       bool,
	stopping:      bool,

	write_gen_val: u64, // accessed atomically
	thr:           ^thread.Thread,
}

@(private = "file")
pending_job_destroy :: proc(pj: ^Pending_Job, al: mem.Allocator) {
	delete(pj.sql, al)
	for p in pj.params { value_destroy(p, al) }
	delete(pj.params, al)
	for bs in pj.batch {
		delete(bs.sql, al)
		for p in bs.params { value_destroy(p, al) }
		delete(bs.params, al)
	}
	delete(pj.batch, al)
	pj^ = {}
}

@(private = "file")
clone_params :: proc(params: []Value, al: mem.Allocator) -> []Value {
	if len(params) == 0 { return nil }
	out := make([]Value, len(params), al)
	for p, i in params {
		out[i] = value_clone(p, al)
	}
	return out
}

@(private = "file")
worker_thread_proc :: proc(t: ^thread.Thread) {
	w := cast(^Worker)t.data
	al := w.allocator

	for {
		sync.mutex_lock(&w.mu)
		for len(w.pending) == 0 && !w.stopping {
			sync.cond_wait(&w.cond, &w.mu)
		}
		if len(w.pending) == 0 && w.stopping {
			sync.mutex_unlock(&w.mu)
			break
		}
		pj := w.pending[0]
		ordered_remove(&w.pending, 0)
		// Check if superseded before starting.
		superseded := pj.slot != 0 && w.slot_gen[pj.slot] != pj.slot_gen
		sync.mutex_unlock(&w.mu)

		cj := Completed_Job{
			id        = pj.id,
			kind      = pj.kind,
			slot      = pj.slot,
			tag       = pj.tag,
			user      = pj.user,
			allocator = al,
		}

		if superseded {
			cj.err = .Cancelled
		} else {
			mutated := false
			switch pj.kind {
			case .Query:
				res, err := query(&w.db, pj.sql, pj.params, al)
				cj.err = err
				if err == .None {
					cj.result = res
				} else {
					cj.err_msg = strings.clone(last_error_msg(&w.db), al)
				}
			case .Exec:
				ch, err := exec(&w.db, pj.sql, pj.params)
				cj.err = err
				cj.changes = ch
				if err == .None {
					mutated = true
				} else {
					cj.err_msg = strings.clone(last_error_msg(&w.db), al)
				}
			case .Batch:
				tx, berr := tx_begin(&w.db)
				if berr != .None {
					cj.err = berr
					cj.err_msg = strings.clone(last_error_msg(&w.db), al)
				} else {
					defer tx_end(&tx)
					total_ch: i64 = 0
					batch_err := Error.None
					for bs in pj.batch {
						ch, serr := exec(&w.db, bs.sql, bs.params)
						if serr != .None {
							batch_err = serr
							break
						}
						total_ch += ch
					}
					if batch_err != .None {
						cj.err = batch_err
						cj.err_msg = strings.clone(last_error_msg(&w.db), al)
					} else if cerr := tx_commit(&tx); cerr != .None {
						cj.err = cerr
						cj.err_msg = strings.clone(last_error_msg(&w.db), al)
					} else {
						cj.changes = total_ch
						mutated = true
					}
				}
			case .Run:
				if pj.run_fn != nil {
					cj.err = pj.run_fn(&w.db, pj.user)
					if cj.err == .None {
						mutated = true
					} else {
						cj.err_msg = strings.clone(last_error_msg(&w.db), al)
					}
				}
			}
			if mutated {
				sync.atomic_add_explicit(&w.write_gen_val, 1, .Release)
			}
		}

		job_slot_gen := pj.slot_gen
		pending_job_destroy(&pj, al)

		sync.mutex_lock(&w.mu)
		// If a newer job on the same slot arrived while this job was executing,
		// discard its result and mark it Cancelled so stale data never wins.
		if cj.slot != 0 && w.slot_gen[cj.slot] != job_slot_gen && cj.err == .None {
			result_destroy(&cj.result)
			cj.err = .Cancelled
		}
		append(&w.completed, cj)
		wake_fn := w.on_wake
		wake_u := w.wake_user
		sync.mutex_unlock(&w.mu)

		if wake_fn != nil {
			wake_fn(wake_u)
		}
		free_all(context.temp_allocator)
	}
}

// worker_open opens the SQLite database at `cfg.path`, runs any
// `cfg.migrations` synchronously, and spawns the background worker thread.
worker_open :: proc(w: ^Worker, cfg: Worker_Config, allocator := context.allocator) -> Error {
	if w == nil { return .Misuse }
	w^ = {}
	if err := open(&w.db, cfg.path, cfg.open_opts); err != .None {
		return err
	}
	if len(cfg.migrations) > 0 {
		if merr := migrate(&w.db, cfg.migrations); merr != .None {
			close(&w.db)
			return merr
		}
	}
	w.allocator = allocator
	w.max_queued = cfg.max_queued > 0 ? cfg.max_queued : 256
	w.on_wake = cfg.on_wake
	w.wake_user = cfg.wake_user
	w.pending = make([dynamic]Pending_Job, 0, 16, allocator)
	w.completed = make([dynamic]Completed_Job, 0, 16, allocator)
	w.slot_gen = make(map[u32]u64, 8, allocator)
	w.running = true

	thr := thread.create(worker_thread_proc)
	if thr == nil {
		worker_cleanup_allocs(w)
		close(&w.db)
		return .Internal
	}
	thr.data = w
	w.thr = thr
	thread.start(thr)
	return .None
}

@(private = "file")
worker_cleanup_allocs :: proc(w: ^Worker) {
	al := w.allocator.procedure != nil ? w.allocator : context.allocator
	for &pj in w.pending { pending_job_destroy(&pj, al) }
	delete(w.pending)
	for &cj in w.completed { completed_job_destroy(&cj) }
	delete(w.completed)
	delete(w.slot_gen)
}

// worker_close drains/stops the background thread, closes the database, and
// frees all queued and unpolled results.
worker_close :: proc(w: ^Worker) {
	if w == nil { return }
	sync.mutex_lock(&w.mu)
	if !w.running {
		sync.mutex_unlock(&w.mu)
		close(&w.db)
		return
	}
	w.stopping = true
	sync.cond_broadcast(&w.cond)
	sync.mutex_unlock(&w.mu)

	if w.thr != nil {
		thread.join(w.thr)
		thread.destroy(w.thr)
		w.thr = nil
	}
	close(&w.db)
	worker_cleanup_allocs(w)
	w^ = {}
}

@(private = "file")
enqueue_job :: proc(w: ^Worker, pj_in: Pending_Job) -> (Job_Id, Error) {
	if w == nil { return 0, .Closed }
	al := w.allocator
	pj := pj_in

	sync.mutex_lock(&w.mu)
	if !w.running || w.stopping {
		sync.mutex_unlock(&w.mu)
		pending_job_destroy(&pj, al)
		return 0, .Closed
	}

	// Cancel any queued unstarted jobs on the same slot before checking capacity.
	cancelled_any := false
	if pj.slot != 0 {
		next_gen := w.slot_gen[pj.slot] + 1
		w.slot_gen[pj.slot] = next_gen
		pj.slot_gen = next_gen
		for i := len(w.pending) - 1; i >= 0; i -= 1 {
			if w.pending[i].slot == pj.slot {
				dropped := w.pending[i]
				ordered_remove(&w.pending, i)
				append(&w.completed, Completed_Job{
					id        = dropped.id,
					kind      = dropped.kind,
					slot      = dropped.slot,
					tag       = dropped.tag,
					err       = .Cancelled,
					user      = dropped.user,
					allocator = al,
				})
				pending_job_destroy(&dropped, al)
				cancelled_any = true
			}
		}
	}

	if len(w.pending) >= w.max_queued {
		sync.mutex_unlock(&w.mu)
		pending_job_destroy(&pj, al)
		return 0, .Queue_Full
	}

	w.next_id += 1
	pj.id = Job_Id(w.next_id)
	append(&w.pending, pj)
	sync.cond_signal(&w.cond)
	wake_fn := cancelled_any ? w.on_wake : nil
	wake_u := w.wake_user
	sync.mutex_unlock(&w.mu)

	if wake_fn != nil {
		wake_fn(wake_u)
	}
	return pj.id, .None
}

// query_async submits a SQL query to run on the worker thread.
query_async :: proc(w: ^Worker, sql: string, params: []Value = nil, opts: Job_Opts = {}) -> (Job_Id, Error) {
	if w == nil { return 0, .Closed }
	al := w.allocator
	return enqueue_job(w, Pending_Job{
		kind   = .Query,
		slot   = opts.slot,
		tag    = opts.tag,
		sql    = strings.clone(sql, al),
		params = clone_params(params, al),
	})
}

// exec_async submits a SQL DML/DDL statement to run on the worker thread.
exec_async :: proc(w: ^Worker, sql: string, params: []Value = nil, opts: Job_Opts = {}) -> (Job_Id, Error) {
	if w == nil { return 0, .Closed }
	al := w.allocator
	return enqueue_job(w, Pending_Job{
		kind   = .Exec,
		slot   = opts.slot,
		tag    = opts.tag,
		sql    = strings.clone(sql, al),
		params = clone_params(params, al),
	})
}

// batch_async runs all statements in `stmts` inside one atomic transaction on
// the worker thread.
batch_async :: proc(w: ^Worker, stmts: []Batch_Stmt, opts: Job_Opts = {}) -> (Job_Id, Error) {
	if w == nil { return 0, .Closed }
	al := w.allocator
	cloned := make([]Batch_Stmt, len(stmts), al)
	for s, i in stmts {
		cloned[i] = Batch_Stmt{
			sql    = strings.clone(s.sql, al),
			params = clone_params(s.params, al),
		}
	}
	return enqueue_job(w, Pending_Job{
		kind  = .Batch,
		slot  = opts.slot,
		tag   = opts.tag,
		batch = cloned,
	})
}

// run_async submits a native Odin callback `fn(d, user)` to execute on the
// worker thread with exclusive access to `^DB`.
run_async :: proc(w: ^Worker, fn: Run_Proc, user: rawptr, opts: Job_Opts = {}) -> (Job_Id, Error) {
	if w == nil { return 0, .Closed }
	if fn == nil { return 0, .Misuse }
	return enqueue_job(w, Pending_Job{
		kind   = .Run,
		slot   = opts.slot,
		tag    = opts.tag,
		run_fn = fn,
		user   = user,
	})
}

// run_async_poly is the typed polymorphic twin of `run_async` accepting a
// strongly typed `^T` user pointer without manual casts.
run_async_poly :: proc(w: ^Worker, fn: proc(d: ^DB, user: ^$T) -> Error, user: ^T, opts: Job_Opts = {}) -> (Job_Id, Error) {
	return run_async(w, cast(Run_Proc)fn, rawptr(user), opts)
}

// poll removes and returns the oldest completed job without blocking.
// Caller owns the returned `Completed_Job` and must call `completed_job_destroy`.
poll :: proc(w: ^Worker) -> (Completed_Job, bool) {
	if w == nil { return {}, false }
	sync.mutex_lock(&w.mu)
	defer sync.mutex_unlock(&w.mu)
	if len(w.completed) == 0 { return {}, false }
	cj := w.completed[0]
	ordered_remove(&w.completed, 0)
	return cj, true
}

// take removes and returns the completed job matching `id` without blocking.
// Caller owns the returned `Completed_Job` and must call `completed_job_destroy`.
take :: proc(w: ^Worker, id: Job_Id) -> (Completed_Job, bool) {
	if w == nil || id == 0 { return {}, false }
	sync.mutex_lock(&w.mu)
	defer sync.mutex_unlock(&w.mu)
	for cj, i in w.completed {
		if cj.id == id {
			ordered_remove(&w.completed, i)
			return cj, true
		}
	}
	return {}, false
}

// write_gen returns the monotonically increasing count of committed write jobs
// (`exec_async`, `batch_async`, or `run_async`) completed on `w`.
write_gen :: proc(w: ^Worker) -> u64 {
	if w == nil { return 0 }
	return sync.atomic_load_explicit(&w.write_gen_val, .Acquire)
}

// pending_count returns the number of jobs currently queued on `w`.
pending_count :: proc(w: ^Worker) -> int {
	if w == nil { return 0 }
	sync.mutex_lock(&w.mu)
	defer sync.mutex_unlock(&w.mu)
	return len(w.pending)
}
