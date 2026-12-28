#+build linux:android
package inspect_remote

// INVARIANT: Android remote-inspector announcements are a single logcat record
// tagged "Chiib" so host tools can discover the actual bound device port and
// token even when the app binds an ephemeral port. This file owns the Android
// liblog call; the server calls it only under Subtarget == Android.

import "core:strings"
import android "core:sys/android"

// announce_android_inspect writes `CHIIB_INSPECT <payload>` to logcat tag
// "Chiib". `payload` is the JSON announcement produced by `server_start`.
announce_android_inspect :: proc(payload: string) {
	b := strings.builder_make(context.temp_allocator)
	strings.write_string(&b, "CHIIB_INSPECT ")
	strings.write_string(&b, payload)
	ctext := strings.clone_to_cstring(strings.to_string(b), context.temp_allocator)
	android.__android_log_write(.INFO, "Chiib", ctext)
}
