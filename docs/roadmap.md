# Roadmap — chiib

Forward-looking priorities for chiib. Items are grouped by area rather than fixed dates.

## Mobile & Android

- **Real-world mobile benchmarks:** Controlled power, thermal, cold-start, APK-size, and scroll frame-time benchmarks (ADB + Perfetto) against reference Jetpack Compose / Flutter / React Native apps.
- **iOS backend:** Metal renderer, UIKit/CADisplayLink host, CoreText text shaping, and `chiib:capabilities` iOS implementations.

## Desktop Platforms

- **Windows (`platform/win32`, `backends/dx12`):** Native Win32 host and Direct3D 12 / DirectComposition renderer.
- **macOS:** Cocoa host and Metal renderer.

## Material 3 Design System

- **Cupertino and adaptive layer:** Add `widgets/cupertino` as a separate design-system package when iOS is implemented, with a thin optional `widgets/adaptive` facade rather than a universal widget API.

## Scripting & Language Bindings

- **Additional scripting & FFI bindings:** Expand `chiib:bindings` beyond Luau and flat C-ABI to support TypeScript/JavaScript and managed FFI hosts (C#, Java) over the shared `chiib:plugin` bridge.
- **Native plugin binding generator:** Extend `chiib bindings generate` beyond widget bindings to emit native plugin bindings and language definitions (`chiib:bindings` + `.d.luau`).

## Developer Experience & Distribution

- **Extension marketplaces:** Publish `chiib-vscode` to the VS Code Marketplace and OpenVSX alongside prebuilt `chiib` / `chiib-rpc` / `chiib-dap` / `chiib-hot` / `chiib-inspect` release archives for Linux, macOS, and Windows.
