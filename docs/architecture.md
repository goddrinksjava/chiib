# Architecture — chiib (Odin)

## Package map

| Package | Owns | Never contains |
|---|---|---|
| `ui` | Frame tree (entity cores + component streams), declaration, four-pass layout, input routing, focus, scroll/vlist, selection, find, anim store, draw-list walk, semantic emission | Platform types, GPU types, foreign imports |
| `widgets` | Menu/sash/palette/combo/tooltip/chip/modal/toggle/titlebar/text_input/editor on top of `ui` only | Window/GPU state |
| `render` | 32-byte tagged `Cmd` wire format + side tables, clip entries, mailbox types | GPU calls, handles |
| `text` | Shaping, glyph atlas, caches, measure | Platform types in `api.odin` |
| `buffer` | Rope `Document` for the editor | Rendering |
| `images` | Decode (sync pure procs), color conversion point, mip generation | GPU types |
| `platform` | Shared vocabulary (`Window_Key`, `Event`, `Capabilities`) | OS calls |
| `platform/wayland` | libwayland client, commit-time protocol, CSD/libdecor, DnD, clipboard, IME, tray, AT-SPI2 | UI logic |
| `platform/dbus` | D-Bus client/server helpers (SNI tray, dbusmenu, portal appearance/shortcuts, AT-SPI2) | UI logic |
| `platform/android` | Android NDK / NativeActivity / ANativeWindow / Choreographer / IME bridge | UI logic |
| `platform/win32` | Native Win32 host (slice 10, spike-gated) | UI logic |
| `backends/vulkan` | Wayland/Android surface + scene renderer + cached partial present + canvas host | UI logic |
| `backends/dx12` | DComp + scene renderer + canvas host (slice 10) | UI logic |
| `backends/software` | CPU rasterizer over `render.Cmd` (headless conformance & fallback) | UI logic |
| `shell` | Main loop, multi-window lifecycle, tray/shortcuts/drag/clipboard/IME/SVG cache | Layout logic |
| `audio` / `video` | Optional PipeWire audio & FFmpeg/MediaCodec video playback | UI logic |
| `hot` | Reload host library (dll swap, keep-migration, supervisor — planned slice 11) | — |

Collections: build with `-collection:chiib=.`; import as `chiib:ui`.

## Frame flow

1. Shell polls platform events → queues them in per-window `UiState`
   (independent of render slots; discrete events preserved until consumed).
2. `ui.begin_frame` swaps `Frame_Tree` buffers (previous stays read-only),
   resolves the pointer claimant centrally, consumes queued Tab/arrows.
3. App declares the tree (cores + streams written in declaration order).
4. `ui.end_frame`: focus arbitration, IME resolve, four-pass layout,
   walk emits `render.Cmd` records + semantic entries.
5. Mailbox publishes the slot (weld copies by-value; slot free only after
   GPU fence — CPU completion ≠ GPU completion).
6. Backend paints (scene target → composite → present). Canvas producers
   record between library transitions on the shell thread.

Resource ownership across the build/backend boundary is normative:
every cross-boundary resource has one owner and a pinned minimum
lifetime; glyph/texture caches are generation-pinned while slots
reference them.

## Units

Physical pixels (`Px :: distinct f32`) everywhere across `ui`, `widgets`,
and `render` (including `Options.font_size` and widget styles; no
`Logical` type). Callers scale explicitly via `ui.dp(ctx, v)` /
`ui.dp_inset(...)`, and widget `*_style_default(ctx)` constructors return
pre-scaled `Px` structs.
