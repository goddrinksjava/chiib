// Package dev provides the shared developer-experience orchestration layer
// (`chiib:dev`) used by both `tools/chiib-ctl` (CLI) and `tools/chiib-inspect`
// (native companion window).
//
// It owns target discovery (desktop + ADB Android devices/emulators), unified
// session discovery (`chiib-hot` IPC and `chiib:inspect/remote` JSON-RPC),
// app launching and stopping, Luau live-push (`script.reload`), editor
// navigation (`code --goto` / `zed`), and environment health checks (`doctor`).
// See `docs/design/plan-dx-tooling.md`.
package dev
