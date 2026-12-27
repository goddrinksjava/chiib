// chiib:platform/win32 — native Win32 host (slice 10, gated by spike 9b).
//
// In-dispatch semantics (modal move/resize loops, in-WndProc drag start,
// same-dispatch close veto) are proven by the 9b spike before this package
// is designed. Empty until then, deliberately.
package win32
