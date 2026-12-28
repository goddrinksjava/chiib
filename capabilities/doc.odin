// Package capabilities implements chiib's standard native capability modules
// for desktop and Android, exposed identically to:
//   1. Odin apps (direct typed procs on `^capabilities.Host`)
//   2. Luau scripts (`chiib:plugin` channels, governed by `plugin.Policy`)
//   3. C-ABI hosts (C#, Java Panama, Rust, Swift via `chiib:bindings`)
//
// Every module compiles on every target and uses native platform hooks when
// provided or a documented fallback otherwise. A host without the backing
// capability returns `plugin.Error_Kind.Unsupported_Platform`, queryable via
// `plugin.has_method` and `plugin.platform_name`. Android runtime permissions
// (`Permission`, `permission_check`, `permission_request`) gate notifications,
// camera capture, and location.
package capabilities
