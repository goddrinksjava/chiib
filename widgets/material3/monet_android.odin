#+build linux:android
package material3

// Android Monet `Scheme_Source` adapter consuming raw platform palette colors
// from `chiib:platform/android`.

import androidhost "chiib:platform/android"

@(private = "file")
monet_resolve_proc :: proc(user: rawptr, opts: Scheme_Options) -> (Color_Scheme, bool) {
	_ = user
	if opts.contrast != .Standard { return {}, false }
	colors, ok := androidhost.monet_resolve_colors(opts.dark)
	if !ok { return {}, false }
	return monet_scheme(colors), true
}

@(private = "file")
monet_source_state: u8

// monet_scheme_source returns an app-owned Material 3 `Scheme_Source` backed
// by Android's system dynamic colors. Pass it to `material3.resolve_scheme`;
// configuration/resume changes invalidate the cache automatically.
monet_scheme_source :: proc "contextless" () -> Scheme_Source {
	return Scheme_Source{user = &monet_source_state, resolve = monet_resolve_proc}
}
