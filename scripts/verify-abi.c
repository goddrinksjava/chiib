#include <stddef.h>
#include <stdint.h>

#define A(cond) _Static_assert(cond, #cond)

#if defined(__has_include) && __has_include(<ft2build.h>) && __has_include(<harfbuzz/hb.h>)
#include <ft2build.h>
#include FT_FREETYPE_H
#include FT_COLOR_H
#include <harfbuzz/hb.h>
A(sizeof(FT_Vector) == 16);
A(offsetof(FT_Vector, x) == 0 && offsetof(FT_Vector, y) == 8);
A(sizeof(FT_Matrix) == 32);
A(offsetof(FT_Matrix, xx) == 0 && offsetof(FT_Matrix, xy) == 8 && offsetof(FT_Matrix, yx) == 16 && offsetof(FT_Matrix, yy) == 24);
A(sizeof(FT_BBox) == 32);
A(offsetof(FT_BBox, xMin) == 0 && offsetof(FT_BBox, yMax) == 24);
A(sizeof(FT_Bitmap_Size) == 32);
A(offsetof(FT_Bitmap_Size, height) == 0 && offsetof(FT_Bitmap_Size, width) == 2);
A(offsetof(FT_Bitmap_Size, size) == 8 && offsetof(FT_Bitmap_Size, x_ppem) == 16 && offsetof(FT_Bitmap_Size, y_ppem) == 24);
A(sizeof(FT_Glyph_Metrics) == 64);
A(offsetof(FT_Glyph_Metrics, width) == 0 && offsetof(FT_Glyph_Metrics, vertAdvance) == 56);
A(sizeof(FT_Bitmap) == 40);
A(offsetof(FT_Bitmap, rows) == 0 && offsetof(FT_Bitmap, width) == 4);
A(offsetof(FT_Bitmap, pitch) == 8 && offsetof(FT_Bitmap, buffer) == 16);
A(offsetof(FT_Bitmap, num_grays) == 24 && offsetof(FT_Bitmap, pixel_mode) == 26);
A(FT_PIXEL_MODE_MONO == 1 && FT_PIXEL_MODE_GRAY == 2 && FT_PIXEL_MODE_BGRA == 7);
A(offsetof(FT_Bitmap, palette_mode) == 27 && offsetof(FT_Bitmap, palette) == 32);
/* FreeType COLR v1 / CPAL mirrors (text/colrv1.odin + backend_harfbuzz.odin). */
A(sizeof(FT_Color) == 4);
A(offsetof(FT_Color, blue) == 0 && offsetof(FT_Color, green) == 1 && offsetof(FT_Color, red) == 2 && offsetof(FT_Color, alpha) == 3);
A(sizeof(FT_Palette_Data) == 40);
A(offsetof(FT_Palette_Data, num_palettes) == 0 && offsetof(FT_Palette_Data, palette_name_ids) == 8 && offsetof(FT_Palette_Data, palette_flags) == 16 && offsetof(FT_Palette_Data, num_palette_entries) == 24 && offsetof(FT_Palette_Data, palette_entry_name_ids) == 32);
A(sizeof(FT_LayerIterator) == 16);
A(offsetof(FT_LayerIterator, num_layers) == 0 && offsetof(FT_LayerIterator, layer) == 4 && offsetof(FT_LayerIterator, p) == 8);
A(sizeof(FT_ColorStopIterator) == 24);
A(offsetof(FT_ColorStopIterator, num_color_stops) == 0 && offsetof(FT_ColorStopIterator, current_color_stop) == 4 && offsetof(FT_ColorStopIterator, p) == 8 && offsetof(FT_ColorStopIterator, read_variable) == 16);
A(sizeof(FT_ColorIndex) == 4);
A(offsetof(FT_ColorIndex, palette_index) == 0 && offsetof(FT_ColorIndex, alpha) == 2);
A(sizeof(FT_ColorStop) == 16);
A(offsetof(FT_ColorStop, stop_offset) == 0 && offsetof(FT_ColorStop, color) == 8);
A(sizeof(FT_ColorLine) == 32);
A(offsetof(FT_ColorLine, extend) == 0 && offsetof(FT_ColorLine, color_stop_iterator) == 8);
A(sizeof(FT_Affine23) == 48);
A(offsetof(FT_Affine23, xx) == 0 && offsetof(FT_Affine23, xy) == 8 && offsetof(FT_Affine23, dx) == 16 && offsetof(FT_Affine23, yx) == 24 && offsetof(FT_Affine23, yy) == 32 && offsetof(FT_Affine23, dy) == 40);
A(sizeof(FT_OpaquePaint) == 16);
A(offsetof(FT_OpaquePaint, p) == 0 && offsetof(FT_OpaquePaint, insert_root_transform) == 8);
A(sizeof(FT_PaintColrLayers) == 16);
A(offsetof(FT_PaintColrLayers, layer_iterator) == 0);
A(sizeof(FT_PaintSolid) == 4);
A(offsetof(FT_PaintSolid, color) == 0);
A(sizeof(FT_PaintLinearGradient) == 80);
A(offsetof(FT_PaintLinearGradient, colorline) == 0 && offsetof(FT_PaintLinearGradient, p0) == 32 && offsetof(FT_PaintLinearGradient, p1) == 48 && offsetof(FT_PaintLinearGradient, p2) == 64);
A(sizeof(FT_PaintRadialGradient) == 80);
A(offsetof(FT_PaintRadialGradient, colorline) == 0 && offsetof(FT_PaintRadialGradient, c0) == 32 && offsetof(FT_PaintRadialGradient, r0) == 48 && offsetof(FT_PaintRadialGradient, c1) == 56 && offsetof(FT_PaintRadialGradient, r1) == 72);
A(sizeof(FT_PaintSweepGradient) == 64);
A(offsetof(FT_PaintSweepGradient, colorline) == 0 && offsetof(FT_PaintSweepGradient, center) == 32 && offsetof(FT_PaintSweepGradient, start_angle) == 48 && offsetof(FT_PaintSweepGradient, end_angle) == 56);
A(sizeof(FT_PaintGlyph) == 24);
A(offsetof(FT_PaintGlyph, paint) == 0 && offsetof(FT_PaintGlyph, glyphID) == 16);
A(sizeof(FT_PaintColrGlyph) == 4);
A(offsetof(FT_PaintColrGlyph, glyphID) == 0);
A(sizeof(FT_PaintTransform) == 64);
A(offsetof(FT_PaintTransform, paint) == 0 && offsetof(FT_PaintTransform, affine) == 16);
A(sizeof(FT_PaintTranslate) == 32);
A(offsetof(FT_PaintTranslate, paint) == 0 && offsetof(FT_PaintTranslate, dx) == 16 && offsetof(FT_PaintTranslate, dy) == 24);
A(sizeof(FT_PaintScale) == 48);
A(offsetof(FT_PaintScale, paint) == 0 && offsetof(FT_PaintScale, scale_x) == 16 && offsetof(FT_PaintScale, scale_y) == 24 && offsetof(FT_PaintScale, center_x) == 32 && offsetof(FT_PaintScale, center_y) == 40);
A(sizeof(FT_PaintRotate) == 40);
A(offsetof(FT_PaintRotate, paint) == 0 && offsetof(FT_PaintRotate, angle) == 16 && offsetof(FT_PaintRotate, center_x) == 24 && offsetof(FT_PaintRotate, center_y) == 32);
A(sizeof(FT_PaintSkew) == 48);
A(offsetof(FT_PaintSkew, paint) == 0 && offsetof(FT_PaintSkew, x_skew_angle) == 16 && offsetof(FT_PaintSkew, y_skew_angle) == 24 && offsetof(FT_PaintSkew, center_x) == 32 && offsetof(FT_PaintSkew, center_y) == 40);
A(sizeof(FT_PaintComposite) == 40);
A(offsetof(FT_PaintComposite, source_paint) == 0 && offsetof(FT_PaintComposite, composite_mode) == 16 && offsetof(FT_PaintComposite, backdrop_paint) == 24);
A(sizeof(FT_COLR_Paint) == 88);
A(offsetof(FT_COLR_Paint, format) == 0 && offsetof(FT_COLR_Paint, u) == 8);
A(sizeof(FT_ClipBox) == 64);
A(offsetof(FT_ClipBox, bottom_left) == 0 && offsetof(FT_ClipBox, top_left) == 16 && offsetof(FT_ClipBox, top_right) == 32 && offsetof(FT_ClipBox, bottom_right) == 48);
A(FT_COLOR_INCLUDE_ROOT_TRANSFORM == 0 && FT_COLOR_NO_ROOT_TRANSFORM == 1);
A(FT_COLR_PAINTFORMAT_TRANSFORM == 12 && FT_COLR_PAINT_EXTEND_PAD == 0);
A(FT_COLR_COMPOSITE_SRC_OVER == 3 && FT_COLR_COMPOSITE_MAX == 28);
A(sizeof(FT_FaceRec) == 248);
A(offsetof(FT_FaceRec, glyph) == 152);
A(sizeof(FT_GlyphSlotRec) == 304);
A(offsetof(FT_GlyphSlotRec, advance) == 128);
A(offsetof(FT_GlyphSlotRec, format) == 144);
A(offsetof(FT_GlyphSlotRec, bitmap) == 152);
A(offsetof(FT_GlyphSlotRec, bitmap_left) == 192);
A(offsetof(FT_GlyphSlotRec, bitmap_top) == 196);
A(offsetof(FT_FaceRec, glyph) + offsetof(FT_GlyphSlotRec, advance) == 280);
A(sizeof(hb_font_extents_t) == 48);
A(sizeof(hb_bool_t) == 4);
A(sizeof(hb_glyph_info_t) == 20);
A(sizeof(hb_glyph_position_t) == 20);
#endif

#if defined(__has_include) && __has_include(<wayland-cursor.h>)
#include <wayland-cursor.h>
struct wl_cursor_image;
struct wl_cursor;
A(sizeof(struct wl_cursor_image) == 20);
A(offsetof(struct wl_cursor_image, width) == 0);
A(offsetof(struct wl_cursor_image, height) == 4);
A(offsetof(struct wl_cursor_image, hotspot_x) == 8);
A(offsetof(struct wl_cursor_image, hotspot_y) == 12);
A(offsetof(struct wl_cursor_image, delay) == 16);
A(sizeof(struct wl_cursor) == 24);
A(offsetof(struct wl_cursor, image_count) == 0);
A(offsetof(struct wl_cursor, images) == 8);
A(offsetof(struct wl_cursor, name) == 16);
#endif

/* Android NDK media mirrors in video/android/abi.odin (compiled when NDK headers exist). */
#if defined(__has_include)
#  if __has_include(<media/NdkMediaCodec.h>) && __has_include(<android/hardware_buffer.h>)
#    include <media/NdkMediaCodec.h>
#    include <android/hardware_buffer.h>
A(AHARDWAREBUFFER_USAGE_CPU_READ_OFTEN == 3);
A(AHARDWAREBUFFER_USAGE_CPU_WRITE_OFTEN == (3ULL << 4));
A(AHARDWAREBUFFER_USAGE_GPU_SAMPLED_IMAGE == (1ULL << 8));
A(AHARDWAREBUFFER_USAGE_COMPOSER_OVERLAY == (1ULL << 11));
A(sizeof(AMediaCodecBufferInfo) == 24);
A(offsetof(AMediaCodecBufferInfo, offset) == 0 && offsetof(AMediaCodecBufferInfo, size) == 4 && offsetof(AMediaCodecBufferInfo, presentationTimeUs) == 8 && offsetof(AMediaCodecBufferInfo, flags) == 16);
#  endif
#endif

/* PipeWire/SPA mirrors in audio/pipewire/abi.odin (compiled when headers exist). */
#if defined(__has_include)
#  if __has_include(<pipewire/pipewire.h>) && __has_include(<pipewire/stream.h>) && __has_include(<spa/param/format.h>) && __has_include(<spa/buffer/buffer.h>) && __has_include(<spa/utils/hook.h>)
#    include <pipewire/pipewire.h>
#    include <pipewire/stream.h>
#    include <spa/utils/hook.h>
#    include <spa/buffer/buffer.h>
#    include <spa/param/format.h>
#    include <spa/param/audio/raw.h>
A(sizeof(struct spa_fraction) == 8);
A(offsetof(struct spa_fraction, num) == 0 && offsetof(struct spa_fraction, denom) == 4);
A(sizeof(struct spa_hook) == 48);
A(offsetof(struct spa_hook, link) == 0 && offsetof(struct spa_hook, cb) == 16 && offsetof(struct spa_hook, removed) == 32);
A(sizeof(struct spa_chunk) == 16);
A(offsetof(struct spa_chunk, offset) == 0 && offsetof(struct spa_chunk, size) == 4 && offsetof(struct spa_chunk, stride) == 8);
A(sizeof(struct spa_data) == 40);
A(offsetof(struct spa_data, type) == 0 && offsetof(struct spa_data, fd) == 8 && offsetof(struct spa_data, mapoffset) == 16 && offsetof(struct spa_data, maxsize) == 20 && offsetof(struct spa_data, data) == 24 && offsetof(struct spa_data, chunk) == 32);
A(sizeof(struct spa_buffer) == 24);
A(offsetof(struct spa_buffer, n_datas) == 4 && offsetof(struct spa_buffer, datas) == 16);
A(sizeof(struct pw_buffer) == 40);
A(offsetof(struct pw_buffer, buffer) == 0 && offsetof(struct pw_buffer, user_data) == 8 && offsetof(struct pw_buffer, size) == 16 && offsetof(struct pw_buffer, requested) == 24 && offsetof(struct pw_buffer, time) == 32);
A(sizeof(struct pw_time) == 64);
A(offsetof(struct pw_time, now) == 0 && offsetof(struct pw_time, rate) == 8 && offsetof(struct pw_time, ticks) == 16 && offsetof(struct pw_time, delay) == 24 && offsetof(struct pw_time, buffered) == 40 && offsetof(struct pw_time, size) == 56);
A(sizeof(struct pw_stream_events) == 96);
A(offsetof(struct pw_stream_events, destroy) == 8 && offsetof(struct pw_stream_events, state_changed) == 16 && offsetof(struct pw_stream_events, param_changed) == 40 && offsetof(struct pw_stream_events, remove_buffer) == 56 && offsetof(struct pw_stream_events, process) == 64 && offsetof(struct pw_stream_events, trigger_done) == 88);
A(PW_VERSION_STREAM_EVENTS == 2);
A(SPA_TYPE_OBJECT_Format == 262147);
A(SPA_PARAM_EnumFormat == 3);
A(SPA_MEDIA_TYPE_audio == 1 && SPA_MEDIA_SUBTYPE_raw == 1);
A(SPA_FORMAT_mediaType == 1 && SPA_FORMAT_mediaSubtype == 2);
A(SPA_FORMAT_AUDIO_format == 65537 && SPA_FORMAT_AUDIO_rate == 65539 && SPA_FORMAT_AUDIO_channels == 65540);
A(SPA_AUDIO_FORMAT_F32_LE == 283);
#  endif
#endif

/* FFmpeg 9.x mirrors in video/ffmpeg/abi9.odin (compiled when headers exist). */
#if defined(__has_include)
#  if __has_include(<libavformat/avformat.h>) && __has_include(<libavcodec/avcodec.h>) && __has_include(<libavutil/frame.h>)
#    include <libavformat/avformat.h>
#    include <libavcodec/avcodec.h>
#    include <libavcodec/codec_par.h>
#    include <libavcodec/packet.h>
#    include <libavutil/frame.h>
#    include <libavutil/channel_layout.h>
#    include <libavutil/pixfmt.h>
A(sizeof(AVRational) == 8);
A(offsetof(AVRational, num) == 0 && offsetof(AVRational, den) == 4);
A(sizeof(AVChannelLayout) == 24);
A(offsetof(AVChannelLayout, order) == 0 && offsetof(AVChannelLayout, nb_channels) == 4 && offsetof(AVChannelLayout, u) == 8 && offsetof(AVChannelLayout, opaque) == 16);
A(offsetof(AVFormatContext, pb) == 32 && offsetof(AVFormatContext, ctx_flags) == 40 && offsetof(AVFormatContext, nb_streams) == 44 && offsetof(AVFormatContext, streams) == 48 && offsetof(AVFormatContext, duration) == 104);
A(offsetof(AVStream, index) == 8 && offsetof(AVStream, id) == 12 && offsetof(AVStream, codecpar) == 16 && offsetof(AVStream, priv_data) == 24 && offsetof(AVStream, time_base) == 32 && offsetof(AVStream, start_time) == 40 && offsetof(AVStream, duration) == 48 && offsetof(AVStream, nb_frames) == 56 && offsetof(AVStream, disposition) == 64 && offsetof(AVStream, discard) == 68 && offsetof(AVStream, sample_aspect_ratio) == 72 && offsetof(AVStream, metadata) == 80 && offsetof(AVStream, avg_frame_rate) == 88);
A(offsetof(AVCodecParameters, codec_type) == 0 && offsetof(AVCodecParameters, codec_id) == 4 && offsetof(AVCodecParameters, codec_tag) == 8 && offsetof(AVCodecParameters, extradata) == 16 && offsetof(AVCodecParameters, extradata_size) == 24 && offsetof(AVCodecParameters, coded_side_data) == 32 && offsetof(AVCodecParameters, nb_coded_side_data) == 40 && offsetof(AVCodecParameters, format) == 44 && offsetof(AVCodecParameters, bit_rate) == 48);
A(offsetof(AVCodecParameters, bits_per_coded_sample) == 56 && offsetof(AVCodecParameters, bits_per_raw_sample) == 60 && offsetof(AVCodecParameters, profile) == 64 && offsetof(AVCodecParameters, level) == 68 && offsetof(AVCodecParameters, width) == 72 && offsetof(AVCodecParameters, height) == 76 && offsetof(AVCodecParameters, sample_aspect_ratio) == 80 && offsetof(AVCodecParameters, framerate) == 88 && offsetof(AVCodecParameters, field_order) == 96);
A(offsetof(AVCodecParameters, color_range) == 100 && offsetof(AVCodecParameters, color_primaries) == 104 && offsetof(AVCodecParameters, color_trc) == 108 && offsetof(AVCodecParameters, color_space) == 112 && offsetof(AVCodecParameters, chroma_location) == 116 && offsetof(AVCodecParameters, video_delay) == 120 && offsetof(AVCodecParameters, ch_layout) == 128 && offsetof(AVCodecParameters, sample_rate) == 152 && offsetof(AVCodecParameters, block_align) == 156 && offsetof(AVCodecParameters, frame_size) == 160);
A(offsetof(AVPacket, buf) == 0 && offsetof(AVPacket, pts) == 8 && offsetof(AVPacket, dts) == 16 && offsetof(AVPacket, data) == 24 && offsetof(AVPacket, size) == 32 && offsetof(AVPacket, stream_index) == 36 && offsetof(AVPacket, flags) == 40 && offsetof(AVPacket, side_data) == 48 && offsetof(AVPacket, side_data_elems) == 56 && offsetof(AVPacket, duration) == 64 && offsetof(AVPacket, pos) == 72 && offsetof(AVPacket, opaque) == 80 && offsetof(AVPacket, opaque_ref) == 88 && offsetof(AVPacket, time_base) == 96);
A(offsetof(AVFrame, data) == 0 && offsetof(AVFrame, linesize) == 64 && offsetof(AVFrame, extended_data) == 96 && offsetof(AVFrame, width) == 104 && offsetof(AVFrame, height) == 108 && offsetof(AVFrame, nb_samples) == 112 && offsetof(AVFrame, format) == 116 && offsetof(AVFrame, pict_type) == 120 && offsetof(AVFrame, sample_aspect_ratio) == 124 && offsetof(AVFrame, pts) == 136 && offsetof(AVFrame, pkt_dts) == 144 && offsetof(AVFrame, time_base) == 152 && offsetof(AVFrame, quality) == 160 && offsetof(AVFrame, opaque) == 168);
A(offsetof(AVFrame, repeat_pict) == 176 && offsetof(AVFrame, sample_rate) == 180 && offsetof(AVFrame, buf) == 184 && offsetof(AVFrame, extended_buf) == 248 && offsetof(AVFrame, nb_extended_buf) == 256 && offsetof(AVFrame, side_data) == 264 && offsetof(AVFrame, nb_side_data) == 272 && offsetof(AVFrame, flags) == 276 && offsetof(AVFrame, color_range) == 280 && offsetof(AVFrame, color_primaries) == 284 && offsetof(AVFrame, color_trc) == 288 && offsetof(AVFrame, colorspace) == 292 && offsetof(AVFrame, chroma_location) == 296 && offsetof(AVFrame, best_effort_timestamp) == 304 && offsetof(AVFrame, metadata) == 312 && offsetof(AVFrame, decode_error_flags) == 320);
A(offsetof(AVFrame, hw_frames_ctx) == 328 && offsetof(AVFrame, opaque_ref) == 336 && offsetof(AVFrame, crop_top) == 344 && offsetof(AVFrame, crop_bottom) == 352 && offsetof(AVFrame, crop_left) == 360 && offsetof(AVFrame, crop_right) == 368 && offsetof(AVFrame, private_ref) == 376 && offsetof(AVFrame, ch_layout) == 384 && offsetof(AVFrame, duration) == 408 && offsetof(AVFrame, alpha_mode) == 416);
A(AV_CODEC_ID_VP9 == 166 && AV_CODEC_ID_OPUS == 86076);
A(AV_PIX_FMT_YUV420P == 0 && AV_PIX_FMT_RGB24 == 2 && AV_PIX_FMT_YUV422P == 4 && AV_PIX_FMT_YUV444P == 5 && AV_PIX_FMT_YUVJ420P == 12 && AV_PIX_FMT_NV12 == 23);
A(AV_PIX_FMT_YUV420P16LE == 45 && AV_PIX_FMT_YUV420P10LE == 62 && AV_PIX_FMT_YUV422P10LE == 64 && AV_PIX_FMT_YUV444P10LE == 68 && AV_PIX_FMT_P010LE == 158);
A(AV_SAMPLE_FMT_FLT == 3);
A(AVCOL_PRI_BT709 == 1 && AVCOL_PRI_BT470BG == 5 && AVCOL_PRI_SMPTE170M == 6 && AVCOL_PRI_BT2020 == 9 && AVCOL_PRI_SMPTE432 == 12);
A(AVCOL_TRC_BT709 == 1 && AVCOL_TRC_SMPTE170M == 6 && AVCOL_TRC_LINEAR == 8 && AVCOL_TRC_IEC61966_2_1 == 13 && AVCOL_TRC_BT2020_10 == 14 && AVCOL_TRC_SMPTE2084 == 16 && AVCOL_TRC_ARIB_STD_B67 == 18);
A(AVCOL_SPC_RGB == 0 && AVCOL_SPC_BT709 == 1 && AVCOL_SPC_BT470BG == 5 && AVCOL_SPC_SMPTE170M == 6 && AVCOL_SPC_BT2020_NCL == 9);
A(AVCOL_RANGE_MPEG == 1 && AVCOL_RANGE_JPEG == 2);
A(AV_TIME_BASE == 1000000 && AVSEEK_FLAG_BACKWARD == 1);
#  endif
#endif

int main(void) { return 0; }
