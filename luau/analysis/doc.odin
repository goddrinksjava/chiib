// Package luau_analysis provides optional in-process static type-checking for
// Luau scripts against `chiib.d.luau` (and app-supplied `.d.luau` definitions)
// via `Luau.Analysis`.
//
// Kept separate from `chiib:luau` so normal release builds never link
// `Luau.Analysis` unless they explicitly import this package.
package luau_analysis
