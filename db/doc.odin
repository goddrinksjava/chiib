// Package db provides an embedded SQLite3 (with FTS5 and JSON1) structured
// data layer with columnar (SoA) result sets, `type_info` struct scanning,
// transactional `user_version` migrations, safe FTS5 query escaping, and a
// single-thread non-blocking `Worker` designed for UI apps and Luau coroutines.
//
// Invariant: All C FFI calls to SQLite3 are strictly confined to
// `db/foreign.odin`. Static SQLite3 amalgamation archives are built by
// `scripts/build-sqlite.sh` so Linux and Android share identical SQLite/FTS5
// behavior with zero JNI.
package db
