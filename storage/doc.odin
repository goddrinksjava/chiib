// Package storage provides a sandboxed, quota-enforced, crash-safe (atomic
// write) virtual filesystem API for Odin apps and sandboxed scripting runtimes
// (`chiib:luau`, future `chiib:js`, via `chiib:plugin`).
//
// Invariant: Every path is strictly confined to `<root_dir>/<namespace>/files/`
// — path traversal (`..`), absolute paths, backslashes, NUL bytes, and symlinks
// are rejected before touching the OS filesystem. Nested directory ACL rules
// (`Path_Rule`) resolve by deepest matching directory, and byte quotas are
// enforced before every write so untrusted or buggy modules cannot exhaust
// device storage.
package storage
