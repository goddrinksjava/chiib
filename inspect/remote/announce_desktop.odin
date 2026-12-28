#+build linux:default
package inspect_remote

// announce_android_inspect is a no-op on desktop targets; Android
// announcements are emitted only when cross-compiling with Subtarget == Android.
announce_android_inspect :: proc(payload: string) {
	_ = payload
}
