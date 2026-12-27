package pipewire

// Pure SPA POD serializer for SPA_PARAM_EnumFormat audio/raw F32_LE.
// Layout matches spa_pod_builder output: object header + 8-byte aligned
// properties, every atom/body padded to 8 bytes. No allocation.

import "core:mem"
import a "chiib:audio"

POD_HEADER_SIZE :: 8
POD_PROP_SIZE :: 24 // key(4) + flags(4) + pod(8+4) + pad(4)
AUDIO_FORMAT_POD_SIZE :: 16 + 5 * POD_PROP_SIZE // 136 bytes

@(private = "file")
put_u32 :: proc(buf: []u8, off: int, v: u32) {
	buf[off + 0] = u8(v)
	buf[off + 1] = u8(v >> 8)
	buf[off + 2] = u8(v >> 16)
	buf[off + 3] = u8(v >> 24)
}

@(private = "file")
put_prop_u32 :: proc(buf: []u8, off: int, key, pod_type, value: u32) {
	put_u32(buf, off + 0, key)
	put_u32(buf, off + 4, 0) // flags
	// value pod: size = 4, type, value, 4-byte padding zeroed
	put_u32(buf, off + 8, 4)
	put_u32(buf, off + 12, pod_type)
	put_u32(buf, off + 16, value)
	put_u32(buf, off + 20, 0)
}

// build_audio_format_pod serializes a SPA_TYPE_Object(SPA_TYPE_OBJECT_Format,
// SPA_PARAM_EnumFormat) for raw F32 interleaved audio into `buf`. Returns
// nil/false for unsupported format, invalid rate/channels, or a short buffer.
build_audio_format_pod :: proc(cfg: a.Sink_Config, buf: []u8) -> (pod: []u8, ok: bool) {
	if cfg.format != .F32 || cfg.sample_rate <= 0 || cfg.channels <= 0 { return nil, false }
	if len(buf) < AUDIO_FORMAT_POD_SIZE { return nil, false }
	mem.zero(raw_data(buf), AUDIO_FORMAT_POD_SIZE)
	// pod header: body size (128) and SPA_TYPE_Object
	put_u32(buf, 0, u32(AUDIO_FORMAT_POD_SIZE - POD_HEADER_SIZE))
	put_u32(buf, 4, SPA_POD_TYPE_Object)
	// object body: Format type and EnumFormat id
	put_u32(buf, 8, SPA_TYPE_OBJECT_Format)
	put_u32(buf, 12, SPA_PARAM_EnumFormat)
	off := 16
	put_prop_u32(buf, off, SPA_FORMAT_mediaType, SPA_POD_TYPE_Id, SPA_MEDIA_TYPE_audio)
	off += POD_PROP_SIZE
	put_prop_u32(buf, off, SPA_FORMAT_mediaSubtype, SPA_POD_TYPE_Id, SPA_MEDIA_SUBTYPE_raw)
	off += POD_PROP_SIZE
	put_prop_u32(buf, off, SPA_FORMAT_AUDIO_format, SPA_POD_TYPE_Id, SPA_AUDIO_FORMAT_F32_LE)
	off += POD_PROP_SIZE
	put_prop_u32(buf, off, SPA_FORMAT_AUDIO_rate, SPA_POD_TYPE_Int, u32(cfg.sample_rate))
	off += POD_PROP_SIZE
	put_prop_u32(buf, off, SPA_FORMAT_AUDIO_channels, SPA_POD_TYPE_Int, u32(cfg.channels))
	return buf[:AUDIO_FORMAT_POD_SIZE], true
}
