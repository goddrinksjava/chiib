// chiib:shell — windowing main loop and application lifecycle.
//
// Platform-neutral core (`core.odin`, `step.odin`) owns window entries,
// font roles, non-blocking shell_step/shell_step_window, and surface
// attach/detach; the desktop Wayland host adds multi-window lifecycle,
// close veto, tray, shortcuts, drag-and-drop, clipboard, cursor shaping,
// and IME application. Input queues live in per-window ui.Context and are
// independent of render slots. The shell owns the lazy Svg_Cache
// (`svg_cache.odin`), the explicit shell_trim_caches hook, and unregisters
// all cached SVG textures before backend teardown.
package shell
