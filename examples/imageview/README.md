# imageview

Image pipeline showcase exercising color-space conversion, mip-chain generation, and GPU upload with two generated textures: an RGBA8 sRGB checker and an RGBA16F P3 HDR gradient tone-mapped to SDR.

## Run

```sh
odin run examples/imageview -collection:chiib=. -o:none
```
