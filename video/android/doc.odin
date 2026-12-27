// chiib:video/android — Android NDK media decoder over libmediandk.so.
//
// Dynamically loads libmediandk.so and implements video.Frame_Source with
// AMediaExtractor + AMediaCodec video/audio decoders. Video frames are
// decoded through an AImageReader YUV_420_888 surface (vendor-independent
// CPU planes), mapped onto chiib:images.YUV_Frame; audio buffers are folded
// and resampled in pure Odin to stereo f32 at the target rate.
package android_video
