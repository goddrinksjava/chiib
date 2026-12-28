// Package dev provides the shared developer-experience orchestration layer
// (`chiib:dev`) used by both `tools/chiib` (CLI) and `tools/chiib-inspect`
// (native companion window).
//
// It owns target discovery (desktop + ADB Android devices/emulators), unified
// session discovery (`chiib-hot` IPC and `chiib:inspect/remote` JSON-RPC),
// app launching and stopping, explicit Luau push (`script.reload`), editor
// navigation (`code --goto` / `zed`), and environment health checks (`doctor`).
package dev
