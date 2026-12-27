// chiib:video/ffmpeg — runtime-loaded FFmpeg 9.x decoder.
//
// INVARIANT (contained unsafe): all core:dynlib loading, C ABI mirrors,
// and libav* calls live in this package. The FFmpeg 9.x tuple is loaded at
// run time in reverse-dependency order; missing/incompatible libraries
// return typed errors. Mirrored struct offsets are asserted in
// abi9_test/ffmpeg_test and scripts/verify-abi.c.
package ffmpeg
