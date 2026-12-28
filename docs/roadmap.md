# Roadmap — chiib

Forward-looking priorities for chiib. Items are grouped by area rather than fixed dates.

## Mobile & Android

- **Native image decoding (`AImageDecoder`, NDK API 30+):** Add an Android NDK decode backend in `images/` alongside the pure-Odin decoder to support WebP, HEIF, AVIF, and OS-maintained PNG/JPEG decoding without bundling extra codecs.
- **Android TLS transport (`chiib:http`):** Wire HTTPS/WSS on Android (via JNI `SSLSocket`/Conscrypt or static BoringSSL/mbedTLS) since Android NDK does not expose system `libssl.so`/`libcrypto.so`.
- **System font fallback refinement (`AFontMatcher`, NDK API 29+):** Upgrade `text/fonts_android.odin` from `ASystemFontIterator` filename/script heuristics to `AFontMatcher` for complex scripts and OEM font packs.
- **Real-world mobile benchmarks:** Controlled power, thermal, cold-start, APK-size, and scroll frame-time benchmarks (ADB + Perfetto) against reference Jetpack Compose / Flutter / React Native apps.
- **iOS backend:** Metal renderer, UIKit/CADisplayLink host, CoreText text shaping, and `chiib:capabilities` iOS implementations.

## Desktop Platforms

- **Windows (`platform/win32`, `backends/dx12`):** Native Win32 host and Direct3D 12 / DirectComposition renderer.
- **macOS:** Cocoa host and Metal renderer.

## Scripting & Language Bindings

- **Additional scripting & FFI bindings:** Expand `chiib:bindings` beyond Luau and flat C-ABI to support TypeScript/JavaScript and managed FFI hosts (C#, Java) over the shared `chiib:plugin` bridge.
- **Third-party widget & plugin binding generator:** Tooling to emit `chiib:bindings` + `.d.luau` definitions for user-authored widgets and native plugins.

## Developer Experience & Distribution

- **Extension marketplaces:** Publish `chiib-vscode` to the VS Code Marketplace and OpenVSX alongside prebuilt `chiib` / `chiib-rpc` / `chiib-dap` / `chiib-hot` / `chiib-inspect` release archives for Linux, macOS, and Windows.
- **Prebuilt native shim caches:** Optional release artifacts for `libchiib_luau.a`, `libchiib_vector.a`, and Android FreeType/HarfBuzz archives so first-time builds skip local C/C++ compilation.
