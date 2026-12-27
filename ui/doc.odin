// chiib:ui — immediate-mode GUI core.
//
// Owns the frame tree (entity cores + component streams), declaration API,
// four-pass layout, input routing, focus, scroll, selection, find, and the
// draw-list walk. No platform types, no GPU types, no foreign imports: this
// package is pure Odin logic over plain data.
//
// Frame ownership: the shell allocates one Context per window and passes it
// across the hot-reload boundary in host memory. Two Frame_Tree buffers are
// double-buffered inside the Context; the previous buffer stays read-only
// during declaration, which is what makes last_rect and signal resolution
// exact with zero copies.
package ui
