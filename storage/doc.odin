// Package storage provides a sandboxed, quota-enforced, crash-safe (atomic
// write) key-value store and app-data file API for Odin apps and scripting
// runtimes (`chiib:luau`, future `chiib:js`, via `chiib:plugin`).
//
// Invariant: Every path is strictly confined to `<root_dir>/<namespace>/` —
// path traversal (`..`), absolute paths, backslashes, and NUL bytes are
// rejected before touching the OS filesystem. Byte quotas are enforced before
// every write so untrusted or buggy modules cannot exhaust device storage.
package storage
