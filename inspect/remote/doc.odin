// Package inspect_remote implements chiib's framed JSON-RPC Remote Inspector
// protocol (`Server` + `Client`) over TCP / `adb forward`.
//
// Targets (desktop or Android) embed `Server` and call `server_poll` on their
// UI thread; viewers (`tools/chiib-inspect`, CLIs, automated tests, or external
// tools) connect via `Client` using the session token.
package inspect_remote
