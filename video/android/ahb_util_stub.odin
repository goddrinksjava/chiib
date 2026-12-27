#+build linux:default
package android_video

// Desktop stubs for the Android-only AHardwareBuffer helpers. AHB output
// mode is never active on desktop (libmediandk is absent).

ahb_describe_dims :: proc(ahb: rawptr) -> (w, h: i32) {
	_ = ahb
	return 0, 0
}
