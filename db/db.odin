package db

import "core:c"
import "core:fmt"
import "core:mem"
import "core:slice"
import "core:strings"

// Error classifies database operation failures.
Error :: enum u8 {
	None,
	Open_Failed,
	Busy,
	Constraint,
	Syntax,
	Misuse,
	Type_Mismatch,
	IO_Error,
	Migration_Failed,
	Closed,
	Queue_Full,
	Cancelled,
	Internal,
}

// Open_Options configures `open`.
Open_Options :: struct {
	read_only:            bool,
	busy_timeout_ms:      i32,  // 0 = default 5000ms; < 0 disables busy timeout
	disable_wal:          bool, // WAL is enabled by default for file-backed DBs
	disable_foreign_keys: bool, // foreign_keys = ON by default
}

// Value represents one tagged SQL parameter or mixed-column cell (`nil` = SQL NULL).
Value :: union {
	i64,
	f64,
	string,
	[]u8,
}

// Column_Null represents a result column where every row was SQL NULL.
Column_Null :: struct {}

// Column_Int stores a dense slice of integer column values. `nulls` is `nil`
// when no row in the column is NULL; otherwise `nulls[row]` flags NULL cells.
Column_Int :: struct {
	values: []i64,
	nulls:  []bool,
}

// Column_Float stores a dense slice of floating-point column values. `nulls`
// is `nil` when no row in the column is NULL.
Column_Float :: struct {
	values: []f64,
	nulls:  []bool,
}

// Column_Text stores a dense slice of UTF-8 text column values owned by the
// enclosing `Result_Set` arena. `nulls` is `nil` when no row is NULL.
Column_Text :: struct {
	values: []string,
	nulls:  []bool,
}

// Column_Blob stores a dense slice of binary column values owned by the
// enclosing `Result_Set` arena. `nulls` is `nil` when no row is NULL.
Column_Blob :: struct {
	values: [][]u8,
	nulls:  []bool,
}

// Column_Mixed is the automatic fallback when SQLite returns heterogeneous
// non-null storage classes within a single result column.
Column_Mixed :: struct {
	values: []Value,
}

// Column_Data holds one columnar SoA buffer for a `Result_Set` column.
Column_Data :: union {
	Column_Null,
	Column_Int,
	Column_Float,
	Column_Text,
	Column_Blob,
	Column_Mixed,
}

// Column pairs a SQL result column name with its SoA `Column_Data`.
Column :: struct {
	name: string,
	data: Column_Data,
}

// Result_Set holds a query result in structure-of-arrays (columnar) layout.
// All column slices, names, strings, and blobs live in `arena` and are freed
// in one call by `result_destroy`.
Result_Set :: struct {
	row_count: int,
	cols:      []Column,
	arena:     mem.Dynamic_Arena,
	has_arena: bool,
}

// DB owns one SQLite3 connection handle. Not safe for concurrent unsynchronized
// access from multiple threads; use `Worker` for non-blocking background I/O.
DB :: struct {
	handle: ^Sqlite3,
}

// Stmt wraps a prepared SQLite3 statement bound to `db`. Always release with
// `finalize`.
Stmt :: struct {
	db:     ^DB,
	handle: ^Sqlite3_Stmt,
}

// Tx guards an explicit SQLite transaction. Pair with `defer tx_end(&tx)` so
// early returns automatically roll back uncommitted transactions.
Tx :: struct {
	db:     ^DB,
	active: bool,
}

// version returns the statically linked SQLite3 version string.
version :: proc() -> string {
	return string(sqlite3_libversion())
}

// value_clone returns a deep copy of `v` allocated from `allocator`.
value_clone :: proc(v: Value, allocator := context.allocator) -> Value {
	switch val in v {
	case i64:    return val
	case f64:    return val
	case string: return strings.clone(val, allocator)
	case []u8:   return slice.clone(val, allocator)
	}
	return nil
}

// value_destroy frees any owned string or blob memory in `v`.
value_destroy :: proc(v: Value, allocator := context.allocator) {
	switch val in v {
	case i64:
	case f64:
	case string: delete(val, allocator)
	case []u8:   delete(val, allocator)
	}
}

@(private = "file")
map_sqlite_err :: proc(rc: c.int) -> Error {
	base := rc & 0xFF
	switch base {
	case SQLITE_OK, SQLITE_ROW, SQLITE_DONE:
		return .None
	case SQLITE_BUSY, SQLITE_LOCKED:
		return .Busy
	case SQLITE_CONSTRAINT:
		return .Constraint
	case SQLITE_IOERR:
		return .IO_Error
	case SQLITE_MISMATCH:
		return .Type_Mismatch
	case SQLITE_MISUSE:
		return .Misuse
	case SQLITE_ERROR:
		return .Syntax
	}
	return .Internal
}

// open opens or creates a SQLite3 database at `path` (pass `":memory:"` for an
// in-memory database). Enables WAL mode (on file-backed read-write DBs),
// `synchronous = NORMAL`, `foreign_keys = ON`, and a 5000ms busy timeout by
// default.
open :: proc(d: ^DB, path: string, opts: Open_Options = {}) -> Error {
	if d == nil || len(path) == 0 { return .Misuse }
	d^ = {}
	cpath, cerr := strings.clone_to_cstring(path, context.temp_allocator)
	if cerr != nil { return .Open_Failed }

	flags: c.int = SQLITE_OPEN_FULLMUTEX
	if opts.read_only {
		flags |= SQLITE_OPEN_READONLY
	} else {
		flags |= SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE
	}
	if strings.has_prefix(path, "file:") {
		flags |= SQLITE_OPEN_URI
	}

	rc := sqlite3_open_v2(cpath, &d.handle, flags, nil)
	if rc != SQLITE_OK || d.handle == nil {
		if d.handle != nil {
			_ = sqlite3_close_v2(d.handle)
			d.handle = nil
		}
		return .Open_Failed
	}

	timeout := opts.busy_timeout_ms
	if timeout == 0 { timeout = 5000 }
	if timeout > 0 {
		_ = sqlite3_busy_timeout(d.handle, c.int(timeout))
	}

	if !opts.disable_foreign_keys {
		if err := exec_raw(d, "PRAGMA foreign_keys = ON;"); err != .None {
			close(d)
			return err
		}
	}
	is_memory := path == ":memory:" || strings.contains(path, "mode=memory")
	if !opts.read_only && !opts.disable_wal && !is_memory {
		_ = exec_raw(d, "PRAGMA journal_mode = WAL;")
		_ = exec_raw(d, "PRAGMA synchronous = NORMAL;")
	}
	return .None
}

// close closes the SQLite3 connection and zeroes `d`. Safe to call on a zero
// or already-closed `DB`.
close :: proc(d: ^DB) {
	if d == nil || d.handle == nil { return }
	_ = sqlite3_close_v2(d.handle)
	d.handle = nil
}

// is_open reports whether `d` holds an active SQLite3 handle.
is_open :: proc(d: ^DB) -> bool {
	return d != nil && d.handle != nil
}

// last_error_msg returns SQLite's most recent error description on `d`
// (borrowed from SQLite; valid until the next call on `d`).
last_error_msg :: proc(d: ^DB) -> string {
	if d == nil || d.handle == nil { return "" }
	msg := sqlite3_errmsg(d.handle)
	if msg == nil { return "" }
	return string(msg)
}

// last_insert_rowid returns the rowid of the most recent successful INSERT on `d`.
last_insert_rowid :: proc(d: ^DB) -> i64 {
	if d == nil || d.handle == nil { return 0 }
	return sqlite3_last_insert_rowid(d.handle)
}

// exec_raw executes one or more semicolon-separated SQL statements without
// parameter binding (useful for DDL scripts and PRAGMAs).
exec_raw :: proc(d: ^DB, sql: string) -> Error {
	if d == nil || d.handle == nil { return .Closed }
	csql, cerr := strings.clone_to_cstring(sql, context.temp_allocator)
	if cerr != nil { return .Internal }
	errmsg: cstring
	rc := sqlite3_exec(d.handle, csql, nil, nil, &errmsg)
	if errmsg != nil {
		sqlite3_free(rawptr(errmsg))
	}
	return map_sqlite_err(rc)
}

// prepare compiles a single SQL statement into `Stmt`. Caller must call
// `finalize` when finished.
prepare :: proc(d: ^DB, sql: string) -> (Stmt, Error) {
	if d == nil || d.handle == nil { return {}, .Closed }
	if len(sql) == 0 { return {}, .Syntax }
	stmt: ^Sqlite3_Stmt
	rc := sqlite3_prepare_v2(d.handle, raw_data(sql), c.int(len(sql)), &stmt, nil)
	if rc != SQLITE_OK || stmt == nil {
		return {}, map_sqlite_err(rc)
	}
	return Stmt{db = d, handle = stmt}, .None
}

// finalize releases a prepared `Stmt` and zeroes it.
finalize :: proc(s: ^Stmt) {
	if s == nil || s.handle == nil { return }
	_ = sqlite3_finalize(s.handle)
	s^ = {}
}

// reset resets a prepared statement so it can be stepped again with new or
// existing bindings.
reset :: proc(s: ^Stmt) -> Error {
	if s == nil || s.handle == nil { return .Closed }
	return map_sqlite_err(sqlite3_reset(s.handle))
}

// bind_value binds one tagged `Value` to 1-based parameter index `idx`.
bind_value :: proc(s: ^Stmt, idx: int, v: Value) -> Error {
	if s == nil || s.handle == nil { return .Closed }
	cidx := c.int(idx)
	rc: c.int
	switch val in v {
	case i64:
		rc = sqlite3_bind_int64(s.handle, cidx, val)
	case f64:
		rc = sqlite3_bind_double(s.handle, cidx, val)
	case string:
		empty_byte: u8 = 0
		ptr: rawptr = len(val) > 0 ? rawptr(raw_data(val)) : rawptr(&empty_byte)
		rc = sqlite3_bind_text(s.handle, cidx, ptr, c.int(len(val)), SQLITE_TRANSIENT)
	case []u8:
		empty_byte: u8 = 0
		ptr: rawptr = len(val) > 0 ? rawptr(raw_data(val)) : rawptr(&empty_byte)
		rc = sqlite3_bind_blob(s.handle, cidx, ptr, c.int(len(val)), SQLITE_TRANSIENT)
	case:
		rc = sqlite3_bind_null(s.handle, cidx)
	}
	return map_sqlite_err(rc)
}

// bind_all clears previous bindings and binds `params` positionally (1..=N).
bind_all :: proc(s: ^Stmt, params: []Value) -> Error {
	if s == nil || s.handle == nil { return .Closed }
	_ = sqlite3_clear_bindings(s.handle)
	for p, i in params {
		if err := bind_value(s, i + 1, p); err != .None {
			return err
		}
	}
	return .None
}

// step advances `s` by one row. Returns `(true, .None)` when a row is ready,
// `(false, .None)` when done, or `(false, err)` on failure.
step :: proc(s: ^Stmt) -> (has_row: bool, err: Error) {
	if s == nil || s.handle == nil { return false, .Closed }
	rc := sqlite3_step(s.handle)
	if rc == SQLITE_ROW { return true, .None }
	if rc == SQLITE_DONE { return false, .None }
	return false, map_sqlite_err(rc)
}

// col_count returns the number of result columns in `s`.
col_count :: proc(s: ^Stmt) -> int {
	if s == nil || s.handle == nil { return 0 }
	return int(sqlite3_column_count(s.handle))
}

// col_name returns the borrowed name of 0-based column `col`.
col_name :: proc(s: ^Stmt, col: int) -> string {
	if s == nil || s.handle == nil { return "" }
	cn := sqlite3_column_name(s.handle, c.int(col))
	if cn == nil { return "" }
	return string(cn)
}

// col_is_null reports whether 0-based column `col` is SQL NULL on the current row.
col_is_null :: proc(s: ^Stmt, col: int) -> bool {
	if s == nil || s.handle == nil { return true }
	return sqlite3_column_type(s.handle, c.int(col)) == SQLITE_NULL
}

// col_i64 returns 0-based column `col` as `i64`.
col_i64 :: proc(s: ^Stmt, col: int) -> i64 {
	if s == nil || s.handle == nil { return 0 }
	return sqlite3_column_int64(s.handle, c.int(col))
}

// col_f64 returns 0-based column `col` as `f64`.
col_f64 :: proc(s: ^Stmt, col: int) -> f64 {
	if s == nil || s.handle == nil { return 0 }
	return sqlite3_column_double(s.handle, c.int(col))
}

// col_text returns a borrowed UTF-8 view of 0-based column `col` valid until
// the next `step`, `reset`, or `finalize`.
col_text :: proc(s: ^Stmt, col: int) -> string {
	if s == nil || s.handle == nil { return "" }
	n := int(sqlite3_column_bytes(s.handle, c.int(col)))
	if n <= 0 { return "" }
	p := sqlite3_column_text(s.handle, c.int(col))
	if p == nil { return "" }
	return string(p[:n])
}

// col_blob returns a borrowed byte slice of 0-based column `col` valid until
// the next `step`, `reset`, or `finalize`.
col_blob :: proc(s: ^Stmt, col: int) -> []u8 {
	if s == nil || s.handle == nil { return nil }
	n := int(sqlite3_column_bytes(s.handle, c.int(col)))
	if n <= 0 { return nil }
	p := sqlite3_column_blob(s.handle, c.int(col))
	if p == nil { return nil }
	return p[:n]
}

// exec prepares, binds `params`, executes a single DML/DDL statement, and
// returns `(changes, err)`.
exec :: proc(d: ^DB, sql: string, params: []Value = nil) -> (changes: i64, err: Error) {
	st, perr := prepare(d, sql)
	if perr != .None { return 0, perr }
	defer finalize(&st)
	if len(params) > 0 {
		if berr := bind_all(&st, params); berr != .None { return 0, berr }
	}
	for {
		has_row, serr := step(&st)
		if serr != .None { return 0, serr }
		if !has_row { break }
	}
	return sqlite3_changes64(d.handle), .None
}

// tx_begin starts an explicit `BEGIN IMMEDIATE` transaction (or `BEGIN` on
// read-only connections). Pair with `defer tx_end(&tx)`.
tx_begin :: proc(d: ^DB) -> (Tx, Error) {
	if d == nil || d.handle == nil { return {}, .Closed }
	if err := exec_raw(d, "BEGIN IMMEDIATE;"); err != .None {
		return {}, err
	}
	return Tx{db = d, active = true}, .None
}

// tx_commit commits `tx` and marks it inactive.
tx_commit :: proc(tx: ^Tx) -> Error {
	if tx == nil || !tx.active || tx.db == nil { return .Misuse }
	err := exec_raw(tx.db, "COMMIT;")
	if err == .None {
		tx.active = false
	}
	return err
}

// tx_rollback rolls back `tx` and marks it inactive.
tx_rollback :: proc(tx: ^Tx) -> Error {
	if tx == nil || !tx.active || tx.db == nil { return .None }
	tx.active = false
	return exec_raw(tx.db, "ROLLBACK;")
}

// tx_end rolls back `tx` if it was not already committed; designed for `defer`.
tx_end :: proc(tx: ^Tx) {
	if tx == nil || !tx.active { return }
	_ = tx_rollback(tx)
}

@(private = "file")
Col_Kind :: enum u8 {
	Null,
	Int,
	Float,
	Text,
	Blob,
	Mixed,
}

@(private = "file")
Col_Builder :: struct {
	kind:     Col_Kind,
	has_null: bool,
	ints:     [dynamic]i64,
	floats:   [dynamic]f64,
	texts:    [dynamic]string,
	blobs:    [dynamic][]u8,
	mixed:    [dynamic]Value,
	nulls:    [dynamic]bool,
}

@(private = "file")
col_builder_promote_mixed :: proc(cb: ^Col_Builder, row_idx: int, arena_al: mem.Allocator) {
	cb.mixed = make([dynamic]Value, row_idx, max(row_idx + 1, 8), arena_al)
	for i in 0 ..< row_idx {
		if cb.has_null && i < len(cb.nulls) && cb.nulls[i] {
			cb.mixed[i] = nil
			continue
		}
		switch cb.kind {
		case .Null:  cb.mixed[i] = nil
		case .Int:   cb.mixed[i] = cb.ints[i]
		case .Float: cb.mixed[i] = cb.floats[i]
		case .Text:  cb.mixed[i] = cb.texts[i]
		case .Blob:  cb.mixed[i] = cb.blobs[i]
		case .Mixed:
		}
	}
	cb.kind = .Mixed
}

@(private = "file")
col_builder_ensure_nulls :: proc(cb: ^Col_Builder, row_idx: int, arena_al: mem.Allocator) {
	if !cb.has_null {
		cb.has_null = true
		cb.nulls = make([dynamic]bool, row_idx, max(row_idx + 1, 8), arena_al)
	}
}

// query executes `sql` with `params` and materializes all rows into a columnar
// (SoA) `Result_Set` backed by an internal `Dynamic_Arena` allocated from
// `allocator`. Always release with `result_destroy`.
query :: proc(d: ^DB, sql: string, params: []Value = nil, allocator := context.allocator) -> (res: Result_Set, err: Error) {
	st, perr := prepare(d, sql)
	if perr != .None { return {}, perr }
	defer finalize(&st)
	if len(params) > 0 {
		if berr := bind_all(&st, params); berr != .None { return {}, berr }
	}

	mem.dynamic_arena_init(&res.arena, allocator, allocator)
	res.has_arena = true
	arena_al := mem.dynamic_arena_allocator(&res.arena)

	ncols := col_count(&st)
	res.cols = make([]Column, ncols, arena_al)
	builders := make([]Col_Builder, ncols, arena_al)
	for c_i in 0 ..< ncols {
		res.cols[c_i].name = strings.clone(col_name(&st, c_i), arena_al)
	}

	row_idx := 0
	for {
		has_row, serr := step(&st)
		if serr != .None {
			result_destroy(&res)
			return {}, serr
		}
		if !has_row { break }

		for c_i in 0 ..< ncols {
			cb := &builders[c_i]
			sq_ty := sqlite3_column_type(st.handle, c.int(c_i))
			if sq_ty == SQLITE_NULL {
				switch cb.kind {
				case .Null:
					// Remains Null until a non-null row promotes it.
				case .Int:
					col_builder_ensure_nulls(cb, row_idx, arena_al)
					append(&cb.ints, 0)
					append(&cb.nulls, true)
				case .Float:
					col_builder_ensure_nulls(cb, row_idx, arena_al)
					append(&cb.floats, 0)
					append(&cb.nulls, true)
				case .Text:
					col_builder_ensure_nulls(cb, row_idx, arena_al)
					append(&cb.texts, "")
					append(&cb.nulls, true)
				case .Blob:
					col_builder_ensure_nulls(cb, row_idx, arena_al)
					append(&cb.blobs, nil)
					append(&cb.nulls, true)
				case .Mixed:
					append(&cb.mixed, nil)
				}
				continue
			}

			target_kind: Col_Kind
			switch sq_ty {
			case SQLITE_INTEGER: target_kind = .Int
			case SQLITE_FLOAT:   target_kind = .Float
			case SQLITE_TEXT:    target_kind = .Text
			case SQLITE_BLOB:    target_kind = .Blob
			case:                target_kind = .Text
			}

			if cb.kind == .Null {
				cb.kind = target_kind
				if row_idx > 0 {
					cb.has_null = true
					cb.nulls = make([dynamic]bool, row_idx, max(row_idx + 1, 8), arena_al)
					for i in 0 ..< row_idx { cb.nulls[i] = true }
				}
				switch target_kind {
				case .Int:   cb.ints = make([dynamic]i64, row_idx, max(row_idx + 1, 8), arena_al)
				case .Float: cb.floats = make([dynamic]f64, row_idx, max(row_idx + 1, 8), arena_al)
				case .Text:  cb.texts = make([dynamic]string, row_idx, max(row_idx + 1, 8), arena_al)
				case .Blob:  cb.blobs = make([dynamic][]u8, row_idx, max(row_idx + 1, 8), arena_al)
				case .Null, .Mixed:
				}
			} else if cb.kind != .Mixed && cb.kind != target_kind {
				col_builder_promote_mixed(cb, row_idx, arena_al)
			}

			if cb.kind == .Mixed {
				switch target_kind {
				case .Int:   append(&cb.mixed, col_i64(&st, c_i))
				case .Float: append(&cb.mixed, col_f64(&st, c_i))
				case .Text:  append(&cb.mixed, strings.clone(col_text(&st, c_i), arena_al))
				case .Blob:  append(&cb.mixed, slice.clone(col_blob(&st, c_i), arena_al))
				case .Null, .Mixed: append(&cb.mixed, nil)
				}
			} else {
				if cb.has_null { append(&cb.nulls, false) }
				switch cb.kind {
				case .Int:   append(&cb.ints, col_i64(&st, c_i))
				case .Float: append(&cb.floats, col_f64(&st, c_i))
				case .Text:  append(&cb.texts, strings.clone(col_text(&st, c_i), arena_al))
				case .Blob:  append(&cb.blobs, slice.clone(col_blob(&st, c_i), arena_al))
				case .Null, .Mixed:
				}
			}
		}
		row_idx += 1
	}

	res.row_count = row_idx
	for c_i in 0 ..< ncols {
		cb := &builders[c_i]
		nulls_slice: []bool = cb.has_null ? cb.nulls[:] : nil
		switch cb.kind {
		case .Null:  res.cols[c_i].data = Column_Null{}
		case .Int:   res.cols[c_i].data = Column_Int{values = cb.ints[:], nulls = nulls_slice}
		case .Float: res.cols[c_i].data = Column_Float{values = cb.floats[:], nulls = nulls_slice}
		case .Text:  res.cols[c_i].data = Column_Text{values = cb.texts[:], nulls = nulls_slice}
		case .Blob:  res.cols[c_i].data = Column_Blob{values = cb.blobs[:], nulls = nulls_slice}
		case .Mixed: res.cols[c_i].data = Column_Mixed{values = cb.mixed[:]}
		}
	}
	return res, .None
}

// result_destroy frees all memory owned by `res` and zeroes it.
result_destroy :: proc(res: ^Result_Set) {
	if res == nil { return }
	if res.has_arena {
		mem.dynamic_arena_destroy(&res.arena)
	}
	res^ = {}
}

// result_col_index returns the 0-based index of the first column named `name`,
// or -1 if absent.
result_col_index :: proc(res: ^Result_Set, name: string) -> int {
	if res == nil { return -1 }
	for col, i in res.cols {
		if col.name == name { return i }
	}
	return -1
}

// result_value_at returns the tagged `Value` at `(col_idx, row_idx)` (borrowed
// from `res`) and whether that cell is SQL NULL.
result_value_at :: proc(res: ^Result_Set, col_idx, row_idx: int) -> (val: Value, is_null: bool) {
	if res == nil || col_idx < 0 || col_idx >= len(res.cols) || row_idx < 0 || row_idx >= res.row_count {
		return nil, true
	}
	switch d in res.cols[col_idx].data {
	case Column_Null:
		return nil, true
	case Column_Int:
		if len(d.nulls) > row_idx && d.nulls[row_idx] { return nil, true }
		return d.values[row_idx], false
	case Column_Float:
		if len(d.nulls) > row_idx && d.nulls[row_idx] { return nil, true }
		return d.values[row_idx], false
	case Column_Text:
		if len(d.nulls) > row_idx && d.nulls[row_idx] { return nil, true }
		return d.values[row_idx], false
	case Column_Blob:
		if len(d.nulls) > row_idx && d.nulls[row_idx] { return nil, true }
		return d.values[row_idx], false
	case Column_Mixed:
		v := d.values[row_idx]
		return v, v == nil
	}
	return nil, true
}
