# android_video

Android (API 34+) hardware-accelerated video player using a 3-thread pipeline: `AMediaExtractor` + `AMediaCodec` (`AHardwareBuffer` zero-copy or CPU YUV), `AAudio` real-time audio sink, and Vulkan streaming texture playback with HUD controls.

## Build & Deploy

```sh
chiib-ctl build-apk examples/android_video
```
