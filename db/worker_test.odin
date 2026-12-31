package db

import "core:sync"
import "core:testing"
import "core:time"
import app "chiib:app"

@(private = "file")
wait_for_job :: proc(w: ^Worker, id: Job_Id, timeout_ms := 2000) -> (Completed_Job, bool) {
	deadline := time.tick_now()
	for {
		if cj, ok := take(w, id); ok {
			return cj, true
		}
		if time.duration_milliseconds(time.tick_since(deadline)) > f64(timeout_ms) {
			return {}, false
		}
		time.sleep(1 * time.Millisecond)
	}
}

@(test)
test_worker_async_exec_batch_query_and_poly :: proc(t: ^testing.T) {
	wake_count: u32 = 0
	migs := []Migration{
		{
			version = 1,
			name    = "init",
			up_sql  = "CREATE TABLE notes (id INTEGER PRIMARY KEY, body TEXT NOT NULL);",
		},
	}

	w: Worker
	err := worker_open(&w, {
		path       = ":memory:",
		migrations = migs,
		on_wake    = proc(u: rawptr) {
			sync.atomic_add_explicit(cast(^u32)u, 1, .Release)
		},
		wake_user  = &wake_count,
	})
	testing.expect_value(t, err, Error.None)
	defer worker_close(&w)

	// 1. batch_async inserts two rows atomically and bumps write_gen.
	gen0 := write_gen(&w)
	bid, berr := batch_async(&w, {
		{sql = "INSERT INTO notes (id, body) VALUES (?, ?);", params = {i64(1), "First"}},
		{sql = "INSERT INTO notes (id, body) VALUES (?, ?);", params = {i64(2), "Second"}},
	})
	testing.expect_value(t, berr, Error.None)
	bcj, bok := wait_for_job(&w, bid)
	testing.expect(t, bok)
	defer completed_job_destroy(&bcj)
	testing.expect_value(t, bcj.err, Error.None)
	testing.expect_value(t, bcj.changes, i64(2))
	testing.expect(t, write_gen(&w) > gen0)

	// 2. run_async_poly with typed ^Payload.
	Payload :: struct {
		id:   i64,
		text: string,
	}
	p := Payload{id = 3, text = "From Poly"}
	rid, rerr := run_async_poly(&w, proc(d: ^DB, u: ^Payload) -> Error {
		_, e := exec(d, "INSERT INTO notes (id, body) VALUES (?, ?);", {u.id, u.text})
		return e
	}, &p)
	testing.expect_value(t, rerr, Error.None)
	rcj, rok := wait_for_job(&w, rid)
	testing.expect(t, rok)
	defer completed_job_destroy(&rcj)
	testing.expect_value(t, rcj.err, Error.None)

	// 3. query_async returns SoA Result_Set scannable with scan_result.
	Note_Row :: struct {
		id:   i64,
		body: string,
	}
	qid, qerr := query_async(&w, "SELECT id, body FROM notes ORDER BY id;")
	testing.expect_value(t, qerr, Error.None)
	qcj, qok := wait_for_job(&w, qid)
	testing.expect(t, qok)
	defer completed_job_destroy(&qcj)
	testing.expect_value(t, qcj.err, Error.None)
	testing.expect_value(t, qcj.result.row_count, 3)

	rows, serr := scan_result(&qcj.result, Note_Row)
	testing.expect_value(t, serr, Error.None)
	defer {
		for r in rows { delete(r.body) }
		delete(rows)
	}
	testing.expect_value(t, len(rows), 3)
	testing.expect_value(t, rows[2].body, "From Poly")
	testing.expect(t, sync.atomic_load_explicit(&wake_count, .Acquire) >= 3)
}

@(test)
test_worker_latest_wins_slot_cancellation :: proc(t: ^testing.T) {
	w: Worker
	testing.expect_value(t, worker_open(&w, {path = ":memory:"}), Error.None)
	defer worker_close(&w)

	// Block the worker briefly so subsequent same-slot queries queue up.
	gate: u32 = 0
	block_id, _ := run_async_poly(&w, proc(d: ^DB, g: ^u32) -> Error {
		_ = d
		for sync.atomic_load_explicit(g, .Acquire) == 0 {
			time.sleep(1 * time.Millisecond)
		}
		return .None
	}, &gate)

	id1, _ := query_async(&w, "SELECT 1;", nil, {slot = 7, tag = 1})
	id2, _ := query_async(&w, "SELECT 2;", nil, {slot = 7, tag = 2})
	id3, _ := query_async(&w, "SELECT 3;", nil, {slot = 7, tag = 3})

	// Release gate.
	sync.atomic_store_explicit(&gate, 1, .Release)

	bcj, _ := wait_for_job(&w, block_id)
	completed_job_destroy(&bcj)

	c1, ok1 := wait_for_job(&w, id1)
	testing.expect(t, ok1)
	testing.expect_value(t, c1.err, Error.Cancelled)
	completed_job_destroy(&c1)

	c2, ok2 := wait_for_job(&w, id2)
	testing.expect(t, ok2)
	testing.expect_value(t, c2.err, Error.Cancelled)
	completed_job_destroy(&c2)

	c3, ok3 := wait_for_job(&w, id3)
	testing.expect(t, ok3)
	defer completed_job_destroy(&c3)
	testing.expect_value(t, c3.err, Error.None)
	v, _ := result_value_at(&c3.result, 0, 0)
	testing.expect_value(t, v.(i64), i64(3))
}

@(test)
test_app_install_worker :: proc(t: ^testing.T) {
	a: app.Context
	app.init(&a)
	defer app.shutdown(&a)

	w, err := install(&a, {path = ":memory:"})
	testing.expect_value(t, err, Error.None)
	testing.expect(t, w != nil)
	testing.expect_value(t, worker(&a), w)

	id, qerr := query_async(w, "SELECT 42;")
	testing.expect_value(t, qerr, Error.None)
	cj, ok := wait_for_job(w, id)
	testing.expect(t, ok)
	defer completed_job_destroy(&cj)
	testing.expect_value(t, cj.err, Error.None)
	v, _ := result_value_at(&cj.result, 0, 0)
	testing.expect_value(t, v.(i64), i64(42))
}
