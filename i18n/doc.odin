// Package i18n provides Fluent (`.ftl`) message catalogs, semantic rich-text
// `<tag>...</tag>` span parsing, BCP-47 locale fallback & RTL detection, and
// cross-platform full-locale Gregorian date/time, decimal, and CLDR plural
// formatting backed by ICU4X 2.x (`libchiib_icu4x.a`) paired with OS-resolved
// live timezone/DST (`platform.local_time`).
//
// Invariant: All C-ABI FFI calls to ICU4X are strictly confined to
// `i18n/foreign.odin`.
package i18n
