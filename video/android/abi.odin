package android_video

// Minimal NDK media ABI mirrors. Only the two structs crossing the FFI by
// value are mirrored; their sizes and field offsets are verified against
// NDK r30 <media/NdkMediaCodec.h> and <media/NdkImage.h> via
// scripts/verify-abi.c. All other objects are opaque handles.

import "core:c"

AMediaCodecBufferInfo :: struct {
	offset:             i32,
	size:               i32,
	presentationTimeUs: i64,
	flags:              u32,
}

// media_status_t values used by the decoder.
AMEDIA_OK :: i32(0)

// AMediaCodec dequeueOutputBuffer info results.
AMEDIACODEC_INFO_OUTPUT_BUFFERS_CHANGED :: -3
AMEDIACODEC_INFO_OUTPUT_FORMAT_CHANGED :: -2
AMEDIACODEC_INFO_TRY_AGAIN_LATER :: -1

// AMediaCodecBufferInfo.flags bits.
AMEDIACODEC_BUFFER_FLAG_CODEC_CONFIG :: u32(2)
AMEDIACODEC_BUFFER_FLAG_END_OF_STREAM :: u32(4)

// AMediaExtractor seek modes.
AMEDIAEXTRACTOR_SEEK_PREVIOUS_SYNC :: i32(0)

// AImageReader formats.
AIMAGE_FORMAT_PRIVATE :: i32(0x22)

// AHardwareBuffer usage bits (mirrors android/hardware_buffer.h).
AHARDWAREBUFFER_USAGE_CPU_READ_OFTEN :: u64(3)
AHARDWAREBUFFER_USAGE_CPU_WRITE_OFTEN :: u64(3 << 4)
AHARDWAREBUFFER_USAGE_GPU_SAMPLED_IMAGE :: u64(1 << 8)
AHARDWAREBUFFER_USAGE_COMPOSER_OVERLAY :: u64(1 << 11)

// AMediaCodec ByteBuffer video output color formats (android.media.MediaCodecInfo).
COLOR_FORMAT_YUV420_PLANAR :: i32(19)
COLOR_FORMAT_YUV420_SEMIPLANAR :: i32(21)

// PCM encodings from android.media.AudioFormat.
PCM_ENCODING_16BIT :: i32(2)
PCM_ENCODING_FLOAT :: i32(4)
