package db

// Foreign interface to the pinned SQLite3 amalgamation static archive built by
// `scripts/build-sqlite.sh` (SQLITE_ENABLE_FTS5, SQLITE_ENABLE_JSON1,
// SQLITE_THREADSAFE=1, SQLITE_OMIT_LOAD_EXTENSION).
//
// Invariant (contained unsafe, flagged per AGENTS.md): Every `foreign` import
// and raw `^Sqlite3` / `^Sqlite3_Stmt` pointer call lives in this file.
// `sqlite3_column_text` and `sqlite3_column_blob` pointers are borrowed from
// the statement and copied into Odin-owned memory before the next `step` or
// `finalize`. `SQLITE_TRANSIENT` is passed on every text/blob bind so SQLite
// copies bound slices immediately.

import "core:c"

when ODIN_PLATFORM_SUBTARGET == .Android && ODIN_ARCH == .arm64 {
	foreign import chiib_sqlite {
		"sqlite/lib/android_arm64/libchiib_sqlite.a",
		"system:m",
	}
} else when ODIN_PLATFORM_SUBTARGET == .Android && ODIN_ARCH == .amd64 {
	foreign import chiib_sqlite {
		"sqlite/lib/android_x86_64/libchiib_sqlite.a",
		"system:m",
	}
} else when ODIN_OS == .Linux && ODIN_ARCH == .amd64 {
	foreign import chiib_sqlite {
		"sqlite/lib/linux_amd64/libchiib_sqlite.a",
		"system:pthread",
		"system:m",
	}
}

Sqlite3      :: struct {}
Sqlite3_Stmt :: struct {}

SQLITE_OK         :: c.int(0)
SQLITE_ERROR      :: c.int(1)
SQLITE_BUSY       :: c.int(5)
SQLITE_LOCKED     :: c.int(6)
SQLITE_IOERR      :: c.int(10)
SQLITE_CONSTRAINT :: c.int(19)
SQLITE_MISMATCH   :: c.int(20)
SQLITE_MISUSE     :: c.int(21)
SQLITE_ROW        :: c.int(100)
SQLITE_DONE       :: c.int(101)

SQLITE_OPEN_READONLY  :: c.int(0x00000001)
SQLITE_OPEN_READWRITE :: c.int(0x00000002)
SQLITE_OPEN_CREATE    :: c.int(0x00000004)
SQLITE_OPEN_URI       :: c.int(0x00000040)
SQLITE_OPEN_NOMUTEX   :: c.int(0x00008000)
SQLITE_OPEN_FULLMUTEX :: c.int(0x00010000)

SQLITE_INTEGER :: c.int(1)
SQLITE_FLOAT   :: c.int(2)
SQLITE_TEXT    :: c.int(3)
SQLITE_BLOB    :: c.int(4)
SQLITE_NULL    :: c.int(5)

SQLITE_TRANSIENT :: rawptr(~uintptr(0))

@(default_calling_convention = "c")
foreign chiib_sqlite {
	sqlite3_libversion        :: proc() -> cstring ---
	sqlite3_open_v2           :: proc(filename: cstring, ppDb: ^^Sqlite3, flags: c.int, zVfs: cstring) -> c.int ---
	sqlite3_close_v2          :: proc(db: ^Sqlite3) -> c.int ---
	sqlite3_busy_timeout      :: proc(db: ^Sqlite3, ms: c.int) -> c.int ---
	sqlite3_errmsg            :: proc(db: ^Sqlite3) -> cstring ---
	sqlite3_errcode           :: proc(db: ^Sqlite3) -> c.int ---
	sqlite3_changes64         :: proc(db: ^Sqlite3) -> i64 ---
	sqlite3_last_insert_rowid :: proc(db: ^Sqlite3) -> i64 ---
	sqlite3_get_autocommit    :: proc(db: ^Sqlite3) -> c.int ---
	sqlite3_exec              :: proc(db: ^Sqlite3, sql: cstring, callback: rawptr, arg: rawptr, errmsg: ^cstring) -> c.int ---
	sqlite3_free              :: proc(ptr: rawptr) ---

	sqlite3_prepare_v2        :: proc(db: ^Sqlite3, zSql: [^]u8, nByte: c.int, ppStmt: ^^Sqlite3_Stmt, pzTail: ^[^]u8) -> c.int ---
	sqlite3_finalize          :: proc(stmt: ^Sqlite3_Stmt) -> c.int ---
	sqlite3_step              :: proc(stmt: ^Sqlite3_Stmt) -> c.int ---
	sqlite3_reset             :: proc(stmt: ^Sqlite3_Stmt) -> c.int ---
	sqlite3_clear_bindings    :: proc(stmt: ^Sqlite3_Stmt) -> c.int ---

	sqlite3_bind_null         :: proc(stmt: ^Sqlite3_Stmt, idx: c.int) -> c.int ---
	sqlite3_bind_int64        :: proc(stmt: ^Sqlite3_Stmt, idx: c.int, val: i64) -> c.int ---
	sqlite3_bind_double       :: proc(stmt: ^Sqlite3_Stmt, idx: c.int, val: f64) -> c.int ---
	sqlite3_bind_text         :: proc(stmt: ^Sqlite3_Stmt, idx: c.int, val: rawptr, n: c.int, destructor: rawptr) -> c.int ---
	sqlite3_bind_blob         :: proc(stmt: ^Sqlite3_Stmt, idx: c.int, val: rawptr, n: c.int, destructor: rawptr) -> c.int ---

	sqlite3_column_count      :: proc(stmt: ^Sqlite3_Stmt) -> c.int ---
	sqlite3_column_name       :: proc(stmt: ^Sqlite3_Stmt, col: c.int) -> cstring ---
	sqlite3_column_type       :: proc(stmt: ^Sqlite3_Stmt, col: c.int) -> c.int ---
	sqlite3_column_int64      :: proc(stmt: ^Sqlite3_Stmt, col: c.int) -> i64 ---
	sqlite3_column_double     :: proc(stmt: ^Sqlite3_Stmt, col: c.int) -> f64 ---
	sqlite3_column_text       :: proc(stmt: ^Sqlite3_Stmt, col: c.int) -> [^]u8 ---
	sqlite3_column_blob       :: proc(stmt: ^Sqlite3_Stmt, col: c.int) -> [^]u8 ---
	sqlite3_column_bytes      :: proc(stmt: ^Sqlite3_Stmt, col: c.int) -> c.int ---
}
