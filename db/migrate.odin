package db

import "core:fmt"

// Migration defines one forward schema migration step. Provide either `up_sql`
// (semicolon-separated DDL/DML) or `up_proc` (custom Odin migration logic), or
// both (`up_sql` runs first, then `up_proc`).
Migration :: struct {
	version: u32,
	name:    string,
	up_sql:  string,
	up_proc: proc(d: ^DB) -> Error,
}

// user_version reads SQLite's `PRAGMA user_version` integer.
user_version :: proc(d: ^DB) -> (u32, Error) {
	st, err := prepare(d, "PRAGMA user_version;")
	if err != .None { return 0, err }
	defer finalize(&st)
	has_row, serr := step(&st)
	if serr != .None { return 0, serr }
	if !has_row { return 0, .None }
	v := col_i64(&st, 0)
	if v < 0 { return 0, .None }
	return u32(v), .None
}

// migrate applies every migration in `migrations` whose `version` exceeds the
// database's current `PRAGMA user_version`, in order. Versions must be strictly
// ascending and > 0. Each migration runs atomically inside its own transaction.
migrate :: proc(d: ^DB, migrations: []Migration) -> Error {
	if !is_open(d) { return .Closed }
	prev: u32 = 0
	for m in migrations {
		if m.version == 0 || m.version <= prev {
			return .Migration_Failed
		}
		prev = m.version
	}
	cur, err := user_version(d)
	if err != .None { return err }

	for m in migrations {
		if m.version <= cur { continue }
		tx, berr := tx_begin(d)
		if berr != .None { return berr }
		defer tx_end(&tx)

		if len(m.up_sql) > 0 {
			if serr := exec_raw(d, m.up_sql); serr != .None {
				return .Migration_Failed
			}
		}
		if m.up_proc != nil {
			if perr := m.up_proc(d); perr != .None {
				return .Migration_Failed
			}
		}
		ver_sql := fmt.tprintf("PRAGMA user_version = %d;", m.version)
		if verr := exec_raw(d, ver_sql); verr != .None {
			return .Migration_Failed
		}
		if cerr := tx_commit(&tx); cerr != .None {
			return cerr
		}
		cur = m.version
	}
	return .None
}
