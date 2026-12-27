# svg_demo

Vector graphics showcase using the ThorVG static shim (`chiib:images` + `chiib:shell`): per-physical-size SVG rasterization, `Mask` draw-time tint vs `Color` modes, lazy `Svg_Cache`, streaming `Lottie_Player`, and cache trimming.

## Prerequisites

Build the static ThorVG shim once:
```sh
sh scripts/build-vector-shim.sh
```

## Run

```sh
odin run examples/svg_demo -collection:chiib=. -o:none
```
