# android_demo

Android (API 34+) app exercising safe-inset layout, touch fling/overscroll scrolling, long-press context menu, pinch/two-finger pan, COLR v1 emoji rendering, `text_input` with IME/clipboard, predictive-back modals, rotation preTransform, and lifecycle preservation.

## Build & Deploy

Requires `ODIN_ANDROID_NDK`, `ANDROID_SDK_ROOT`, and static FreeType/HarfBuzz from `sh scripts/build-android-deps.sh`:

```sh
chiib-ctl build-apk examples/android_demo
# or install and launch directly onto a connected device/emulator:
chiib-ctl run examples/android_demo --target <adb_serial>
```
