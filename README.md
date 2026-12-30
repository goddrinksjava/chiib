# chiib

Fast, immediate-mode GUI library and cross-platform app toolkit for **Odin** —
targeting **Linux (Wayland/Vulkan)** and **Android (API 34+)**, with a
bit-exact **Software** reference backend, **Luau** scripting, hot reload,
remote inspection, and zero-bloat developer tooling.

## Highlights

- **Immediate-mode core (`chiib:ui`)**: 32-byte `#align(8)` nodes, pass-major
  layout, steady-state zero heap allocations, 0 Hz idle scheduling, structural
  auto-lifting `ui.Layer`, and custom `Draw_List` / Vulkan `Gpu_Canvas` / custom
  SPIR-V shader support.
- **Desktop & Material 3 widgets (`chiib:widgets`, `chiib:widgets/material3`)**:
  Full desktop widget kit (text input, rich editor, tables, trees, charts,
  log viewer, combobox, command palette, modals, toasts) plus a Material 3 design system
  (`chiib:widgets/material3`) with widgets (`top_bar`, `bottom_bar`, `nav_rail`, view transitions with Android
  predictive back, `bottom_sheet`, `action_sheet`, `swipe_row`, `pull_to_refresh`,
  `fab`, `snackbar`).
- **Embedded Luau scripting (`chiib:luau`, `chiib:luau/analysis`)**:
  Sandboxed Luau 0.660 VM with multi-file `require`, namespaced runtime modules
  with configurable sandboxes, memory & CPU frame budgets, `chiib.schema`
  state-preserving whole-namespace hot reload, scope-safe error boundaries, and
  optional in-process `--!strict` static type checking against
  `luau/chiib.d.luau`.
- **Native capabilities & plugins (`chiib:plugin`, `chiib:capabilities`, `chiib:storage`, `chiib:http`)**:
  Policy-gated `MethodChannel`/`EventChannel` bridge shared across Odin, Luau,
  and flat C-ABI (`chiib:bindings`) — covering HTTP/1.1 + WebSockets, sandboxed
  atomic KV/file storage, clipboard, intents/launcher, share, device info,
  haptics, notifications, runtime Android permissions, secure storage, file
  picker, biometrics, and LAN probes.
- **App runtime (`chiib:app`)**: app-scoped context with typed services, named state roots, composed shell hooks, ordered lifecycle installers (`inspect.install`, `remote.install`, `luau.install`, `logging.install`, `storage.install`, `capabilities.install`, `plugin.install`), and a thin desktop runner.
- **Developer experience (`chiib:dev`, `chiib`, `chiib-rpc`, `chiib-dap`, `chiib-hot`, `chiib-inspect`, VS Code / Zed)**:
  State-preserving DLL hot reload, explicit Luau push (`chiib push`; `--watch` is opt-in),
  zero-ceremony session discovery, native DevTools Companion window (Tree with
  clickable `file:line` editor jump, State, Logs, Profile), `chiib.json`
  project manifest + JSON Schema, and an ultra-thin VS Code extension.

## Quick Start

Browse all 23 runnable examples in [examples/README.md](examples/README.md), or run one directly:

```sh
odin run examples/counter -collection:chiib=. -o:none
```

Install the native developer tools (`chiib`, `chiib-rpc`, `chiib-dap`, `chiib-hot`, `chiib-inspect`, `chiib-icons`) into `~/.local/bin`:

```sh
sh scripts/install-tools.sh
```

Scaffold and run a new project:

```sh
chiib new my_app --lang odin --platform desktop   # --lang odin|luau, --platform desktop|mobile|both
cd my_app
chiib run --inspect
```

Run `chiib doctor` to verify Odin, tools, Luau shims, Android SDK/NDK, and LSP setup.

Choose the app model with `--lang`: **`odin`** apps own state/UI in Odin (with `chiib-hot` DLL reload on desktop), while **`luau`** apps keep app state/UI in `scripts/app.luau` behind a thin Odin host and reload scripts via `chiib reload` / `chiib push`. Odin and Luau state stay separate; Odin apps can still embed Luau subtrees through explicit `chiib:plugin`/custom-proc boundaries (`examples/luau_demo`).

Dev inspection is opt-in at build time via `-define:CHIIB_INSPECT=true`
(`chiib run --inspect`, or VS Code's default `chiib.runWithInspector`). Release
builds and `chiib build-apk` omit debug names/profiling and scaffolded hosts do
not start the remote inspector listener; inspector/RPC code is compiled out.
The in-app overlay and native DevTools Companion now render the same inspector
workspace (Tree, Box, flame graph, Input, State, Logs, Capture/Replay, remote
extension tabs), with direct in-app picking on desktop/mobile and headless CLI
equivalents via `chiib-rpc`. See [docs/inspector.md](docs/inspector.md).

## Optional Native Shims

- **SVG / Lottie (`chiib:images`)**: builds a static ThorVG shim (requires `meson`, `ninja`, C++ compiler):
  ```sh
  sh scripts/build-vector-shim.sh
  ```
- **Luau (`chiib:luau` & `chiib:luau/analysis`)**: compiles pinned Luau 0.660 with `c++` + `ar` (no CMake required):
  ```sh
  sh scripts/build-luau-shim.sh
  sh scripts/build-luau-analysis-shim.sh
  ```

Release builds publish prebuilt Linux desktop + Android shim archives
(`chiib-shims-linux-x86_64.tar.gz`). `chiib` downloads and caches the matching
archive automatically on first run and extracts it into `vendor/chiib`, falling
back to the local source build above when offline or if no archive is available.

Linux desktop system dependencies are listed in [docs/linux-deps.md](docs/linux-deps.md).

## Android (API 34+)

Android uses a thin zero-AndroidX Java host (`ChiibActivity` + `ChiibView` + `ChiibBridge`) and bundled static FreeType/HarfBuzz/libpng. Android SDK and NDK are auto-detected (or configurable via `chiib config`):

```sh
chiib build-apk examples/android_demo
# or deploy & expose the remote inspector to a connected device/emulator:
chiib run examples/mobile_demo --inspect --target <adb_serial>
```

## IDE Integration

- **VS Code**: [editors/vscode/](editors/vscode/README.md) — activates only in chiib projects (`chiib.json`), provides Target Picker, ▶ Run/Stop, ↻ Hot Reload, explicit Luau push (opt-in save-push disabled by default), `chiib: New Project`, DevTools Companion launch, and offline `chiib.json` schema validation.
- **Zed**: preconfigured tasks in `.zed/tasks.json` (also generated by `chiib new`).

## Documentation & License

- Architecture: [docs/architecture.md](docs/architecture.md)
- App runtime & installers: [docs/app.md](docs/app.md)
- CLI tools: [docs/cli.md](docs/cli.md)
- Inspector & DevTools Companion: [docs/inspector.md](docs/inspector.md)
- Roadmap: [docs/roadmap.md](docs/roadmap.md)
- Hot reload: [docs/hot-reload.md](docs/hot-reload.md)
- Luau scripting: [docs/luau.md](docs/luau.md)
- Custom rendering: [docs/custom-rendering.md](docs/custom-rendering.md)
- Linux dependencies: [docs/linux-deps.md](docs/linux-deps.md)
- License: **zlib** ([LICENSE](LICENSE)); third-party notices in [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).
