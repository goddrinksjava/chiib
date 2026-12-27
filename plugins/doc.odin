// Package plugins implements chiib's standard native capability plugins across
// desktop (Linux/macOS/Windows) and Android, exposed identically to:
//   1. Odin apps (direct typed procs on `^plugins.Host`)
//   2. Luau scripts (`chiib:plugin` channels, governed by `plugin.Policy`)
//   3. C-ABI hosts (C#, Java Panama, Rust, Swift via `chiib:bindings`)
//
// Platform model (3 tiers):
//   - Cross-platform modules (`clipboard`, `launcher`, `share`, `device`,
//     `secure_storage`, `file_picker`, `ws`, `notifications`, `haptics`, `lan`)
//     compile on every OS and use native backends or graceful fallbacks/no-ops.
//   - OS-specific modules (`android.intent`, `biometrics`, `camera`, `location`)
//     compile everywhere and return `plugin.Error_Kind.Unsupported_Platform`
//     when invoked on a host without that capability (queryable via
//     `plugin.has_method` and `plugin.platform_name`).
//   - Android runtime permissions are first-class (`Permission` enum +
//     `permission_check` / `permission_request`), checked before sensitive
//     capabilities (`notifications`, `camera`, `location`).
package plugins
