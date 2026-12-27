// chiib:render — the backend-neutral wire format.
//
// Flat 32-byte tagged Cmd records plus side tables (ClipEntry, glyph runs,
// path points, custom-data arena). Plain data only: no GPU handles, no
// platform types. Backends weld these records into pipelines; the software
// backend consumes the identical stream (semantic conformance, plan §8).
package render
