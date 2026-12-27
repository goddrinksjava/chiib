# video

Desktop 3-thread video player combining FFmpeg decoding (`chiib:video/ffmpeg`), PipeWire real-time audio (`chiib:audio/pipewire`), streaming Vulkan texture upload, `Media_Clock` synchronization, and an interactive timeline HUD.

## Run

```sh
odin run examples/video -collection:chiib=. -o:none -- /path/to/video.mp4
```
