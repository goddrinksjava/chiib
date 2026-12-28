# chiib Examples

Runnable examples demonstrating chiib's UI engine, widget kits, GPU rendering,
scripting, mobile components, and developer tooling.

Run any desktop example from the repository root:

```sh
odin run examples/<name> -collection:chiib=. -o:none
```

Append `-- --backend software` to force the CPU reference backend.

## Getting Started & Widgets
| Example | Description |
|---|---|
| [counter](counter/README.md) | Minimal button & counter hello-world |
| [settings](settings/README.md) | Widget gallery & themed settings form |
| [dataview](dataview/README.md) | Virtualized 50,000-row data table (`ui.vlist`) |
| [editor](editor/README.md) | Multi-line syntax-highlighted SQL editor with find bar |
| [inline_flow](inline_flow/README.md) | Inline text runs, links, inline SVGs, and selection |
| [telemetry](telemetry/README.md) | Interactive charts & telemetry dashboard |
| [workbench](workbench/README.md) | Full hot-reloadable desktop IDE/workbench shell |

## Mobile & Scripting
| Example | Description |
|---|---|
| [mobile_demo](mobile_demo/README.md) | Material 3 mobile widgets, `chiib:storage`, and remote inspector |
| [luau_demo](luau_demo/README.md) | Odin app embedding an explicitly reloadable Luau applet via plugin/custom-proc boundaries (`script.reload`, `chiib push`) |
| [android_demo](android_demo/README.md) | Android API 34+ app (insets, gestures, IME, predictive back) |
| [android_video](android_video/README.md) | Android hardware-decoded video + AAudio player |

## Graphics, Media & Windowing
| Example | Description |
|---|---|
| [imageview](imageview/README.md) | RGBA8 sRGB & RGBA16F HDR P3 image upload and mipmaps |
| [svg_demo](svg_demo/README.md) | ThorVG static shim SVG & Lottie rendering |
| [effects](effects/README.md) | Frosted-glass backdrop blur, multi-stop gradients, custom SPIR-V shader |
| [cad_viewport](cad_viewport/README.md) | Custom 3D Vulkan pipeline rendered into `Gpu_Canvas` |
| [graph](graph/README.md) | Culled node-graph editor with Bezier ribbons and minimap |
| [subsurface](subsurface/README.md) | Wayland subsurface underlay with UI-stall isolation |
| [multiwindow](multiwindow/README.md) | Multi-window shell, close veto, IME, and window backdrops |
| [video](video/README.md) | Desktop FFmpeg + PipeWire 3-thread video player |
| [input_studio](input_studio/README.md) | Number input detents, pointer lock, tablet pen, present modes |

## Benchmarks & Fuzzing
| Example | Description |
|---|---|
| [perf](perf/README.md) | Per-pass declaration vs layout/arbitration stress benchmark |
| [layout_bench](layout_bench/README.md) | Node data-layout microbenchmark (AoS vs ECS vs hybrid) |
| [fuzz](fuzz/README.md) | Deterministic seeded fuzz driver for `chiib:ui` |
