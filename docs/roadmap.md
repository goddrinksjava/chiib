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

- **Native Odin CLI tooling:** Move user-facing bash scripts (`build-android-apk.sh`, `install-tools.sh`) into `chiib` subcommands in `dev/`, and replace contributor/CI scripts (`check.sh`, shim builders) with an Odin task runner for cross-platform, zero-extra-dependency builds.
- **VS Code extension polish:** Add a dedicated `chiib` Activity Bar / Sidebar TreeView (targets, devices/emulators, QR/Wi-Fi pairing, project actions, active sessions), zero-config `F5` debugging via `DebugConfigurationProvider`, inline Problems/Diagnostics for Odin compile and Luau runtime/compile errors, modularized TypeScript + `esbuild` bundling, and dynamic extension version loading.
- **Release & shim automation:** Single-source version bumping and release tagging command, prebuilt `libchiib_vector.a` (ThorVG) bundled alongside `libchiib_luau.a` in shim release archives for zero-C++-toolchain onboarding, and automated `chiib.d.luau` sync verification in CI.
- **Extension marketplaces:** Publish `chiib-vscode` to the VS Code Marketplace and OpenVSX alongside prebuilt `chiib` / `chiib-rpc` / `chiib-dap` / `chiib-hot` / `chiib-inspect` release archives for Linux, macOS, and Windows.
