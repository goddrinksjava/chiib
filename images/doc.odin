// chiib:images — decode policy, SVG parse/rasterize, and pure pixel math.
//
// Synchronous decode procs (still + animated), SVG parse/rasterize at a
// physical pixel size (Mask white premultiplied alpha or Color original
// colors), the single color-conversion point (plan §5: TRC-decode ->
// primaries matrix -> premultiply in linear light), and mip-chain generation
// over converted linear data. No GPU types; output is Tex_Desc-ready pixel
// data for the render registry. SVG FFI is confined to svg_ffi.odin.
package images
