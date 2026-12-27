#+build linux:android
package android_video

// Android-only AHardwareBuffer helpers used by the decoder's opt-in AHB
// output mode (describe + refcount management). Kept separate so the main
// decoder and pure helpers still compile/test on desktop Linux.

import "core:sys/android"

ahb_describe_dims :: proc(ahb: rawptr) -> (w, h: i32) {
	if ahb == nil { return 0, 0 }
	desc: android.AHardwareBuffer_Desc
	android.AHardwareBuffer_describe(cast(^android.AHardwareBuffer)ahb, &desc)
	return i32(desc.width), i32(desc.height)
}
