#+build linux:android
package platform

// app_dirs returns the Android app-private directories registered by
// `platform/android` during activity startup (`getFilesDir`, `getCacheDir`,
// `getNoBackupFilesDir`). Returns false before activity initialization.
app_dirs :: proc(app_id: string, allocator := context.allocator) -> (App_Dirs, bool) {
	_ = app_id
	return app_dirs_from_override(allocator)
}
