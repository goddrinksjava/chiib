// Package image_loader provides an asynchronous image loader and LRU cache
// built on `chiib:images` (off-thread decoding) and `chiib:ui`
// (`async_image_scope`), with zero dependency on HTTP, storage, or GPU
// backends.
//
// Callers inject `fetch`, `enqueue`, `upload` (required), plus optional
// `free_tex`, `disk_read`/`disk_write`, and `wake` hooks. For ready-made
// `chiib:http` and `chiib:storage` wiring, see `chiib:images/loader/std`.
package image_loader
