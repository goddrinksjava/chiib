# cad_viewport

Custom 3D viewport example: a depth-tested spinning cube rendered by an app-owned Vulkan pipeline into a library `Gpu_Canvas` and composited as a regular `ui.texture` underneath a UI overlay. Demonstrates resize-bucket reallocation, zero re-recording while idle, and Vulkan 1.3 dynamic rendering with 1.2 fallback.

## Run

```sh
odin run examples/cad_viewport -collection:chiib=. -o:none
```
