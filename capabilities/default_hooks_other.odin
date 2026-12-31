#+build !linux
package capabilities

// default_hooks returns platform-wired `Host_Hooks` (populated on Linux
// desktop and Android; future macOS/iOS/Windows hooks plug in here).
default_hooks :: proc() -> Host_Hooks {
	return {}
}
