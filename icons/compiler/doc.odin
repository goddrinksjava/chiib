// Package icon_compiler compiles a strict, validated subset of monochrome SVG
// icons into zero-allocation chiib:ui draw-list tables (`ui.dl_*`).
//
// Supported subset:
// - `<svg>` root with explicit positive `viewBox` (or unitless/px `width` & `height`).
// - Elements: `<g>` (inheriting `fill`/`stroke`/`stroke-width`), `<line>`,
//   `<circle>`, `<ellipse>`, `<rect>` (uniform `rx`/`ry`), `<polyline>`,
//   `<polygon>`, `<path d="M/L/H/V/C/S/Q/T/A/Z">`, and benign metadata
//   (`<title>`, `<desc>`, `<metadata>`).
//
// Every unsupported SVG feature (`transform`, `style`/`class`, gradients/URLs,
// `clip-path`/`mask`/`filter`, `stroke-dasharray`, non-1 opacity, `%`/`em` units,
// `<use>`/`<text>`/`<image>`/`<defs>`/`<style>`, compound filled paths with
// holes, malformed `d` data, duplicate enum names, empty icons) fails explicitly
// with a typed `Compile_Error` rather than silently miscompiling.
package icon_compiler
