package android_video

// Runtime loader for libmediandk.so. The library is loaded once and kept
// process-resident; every required symbol is resolved before the API is
// published. Missing libraries/symbols return typed errors.
//
// INVARIANT (contained unsafe, flagged per AGENTS.md): all dynlib calls
// and symbol-address casts live in this file; opaque NDK handle types
// stay rawptr-backed and proc pointers are only called after a complete
// load succeeds.

import "core:c"
import "core:dynlib"
import "core:fmt"
import "core:sync"

MEDIANDK_LIB_NAME :: "libmediandk.so"

AMediaExtractor :: struct {}
AMediaCodec :: struct {}
AMediaFormat :: struct {}
AImageReader :: struct {}
AImage :: struct {}

Media_Lib :: struct {
	library: rawptr,

	// AMediaExtractor
	extractor_new:               proc "c" () -> ^AMediaExtractor,
	extractor_delete:            proc "c" (ex: ^AMediaExtractor) -> i32,
	extractor_setDataSourceFd:   proc "c" (ex: ^AMediaExtractor, fd: i32, offset: i64, length: i64) -> i32,
	extractor_getTrackCount:     proc "c" (ex: ^AMediaExtractor) -> c.size_t,
	extractor_getTrackFormat:    proc "c" (ex: ^AMediaExtractor, idx: c.size_t) -> ^AMediaFormat,
	extractor_getFileFormat:     proc "c" (ex: ^AMediaExtractor) -> ^AMediaFormat,
	extractor_selectTrack:       proc "c" (ex: ^AMediaExtractor, idx: c.size_t) -> i32,
	extractor_unselectTrack:     proc "c" (ex: ^AMediaExtractor, idx: c.size_t) -> i32,
	extractor_readSampleData:    proc "c" (ex: ^AMediaExtractor, buffer: ^u8, capacity: c.size_t) -> c.ssize_t,
	extractor_getSampleFlags:    proc "c" (ex: ^AMediaExtractor) -> u32,
	extractor_getSampleTrackIndex: proc "c" (ex: ^AMediaExtractor) -> i32,
	extractor_getSampleTime:     proc "c" (ex: ^AMediaExtractor) -> i64,
	extractor_getSampleSize:     proc "c" (ex: ^AMediaExtractor) -> c.ssize_t,
	extractor_advance:           proc "c" (ex: ^AMediaExtractor) -> bool,
	extractor_seekTo:            proc "c" (ex: ^AMediaExtractor, seek_pos_us: i64, mode: i32) -> i32,

	// AMediaCodec
	codec_createDecoderByType:   proc "c" (mime_type: cstring) -> ^AMediaCodec,
	codec_delete:                proc "c" (codec: ^AMediaCodec) -> i32,
	codec_configure:             proc "c" (codec: ^AMediaCodec, format: ^AMediaFormat, surface: rawptr, crypto: rawptr, flags: u32) -> i32,
	codec_start:                 proc "c" (codec: ^AMediaCodec) -> i32,
	codec_stop:                  proc "c" (codec: ^AMediaCodec) -> i32,
	codec_flush:                 proc "c" (codec: ^AMediaCodec) -> i32,
	codec_getInputBuffer:        proc "c" (codec: ^AMediaCodec, idx: c.size_t, out_size: ^c.size_t) -> ^u8,
	codec_getOutputBuffer:       proc "c" (codec: ^AMediaCodec, idx: c.size_t, out_size: ^c.size_t) -> ^u8,
	codec_dequeueInputBuffer:    proc "c" (codec: ^AMediaCodec, timeout_us: i64) -> c.ssize_t,
	codec_queueInputBuffer:      proc "c" (codec: ^AMediaCodec, idx: c.size_t, offset: c.long, size: c.size_t, time: u64, flags: u32) -> i32,
	codec_dequeueOutputBuffer:   proc "c" (codec: ^AMediaCodec, info: ^AMediaCodecBufferInfo, timeout_us: i64) -> c.ssize_t,
	codec_getOutputFormat:       proc "c" (codec: ^AMediaCodec) -> ^AMediaFormat,
	codec_releaseOutputBuffer:   proc "c" (codec: ^AMediaCodec, idx: c.size_t, render: bool) -> i32,

	// AMediaFormat
	format_delete:               proc "c" (format: ^AMediaFormat) -> i32,
	format_getInt32:             proc "c" (format: ^AMediaFormat, name: cstring, out: ^i32) -> bool,
	format_getInt64:             proc "c" (format: ^AMediaFormat, name: cstring, out: ^i64) -> bool,
	format_getFloat:             proc "c" (format: ^AMediaFormat, name: cstring, out: ^f32) -> bool,
	format_getString:            proc "c" (format: ^AMediaFormat, name: cstring, out: ^cstring) -> bool,

	// AImageReader
	image_reader_new:            proc "c" (width: i32, height: i32, format: i32, max_images: i32, reader: ^^AImageReader) -> i32,
	image_reader_newWithUsage:   proc "c" (width: i32, height: i32, format: i32, usage: u64, max_images: i32, reader: ^^AImageReader) -> i32,
	image_reader_delete:         proc "c" (reader: ^AImageReader),
	image_reader_getWindow:      proc "c" (reader: ^AImageReader, window: ^rawptr) -> i32,
	image_reader_acquireLatestImage: proc "c" (reader: ^AImageReader, image: ^^AImage) -> i32,
	image_reader_acquireNextImageAsync: proc "c" (reader: ^AImageReader, image: ^^AImage, acquire_fence_fd: ^i32) -> i32,

	// AImage
	image_delete:                proc "c" (image: ^AImage),
	image_getWidth:              proc "c" (image: ^AImage, width: ^i32) -> i32,
	image_getHeight:             proc "c" (image: ^AImage, height: ^i32) -> i32,
	image_getHardwareBuffer:     proc "c" (image: ^AImage, buffer: ^rawptr) -> i32,
	image_getDataSpace:          proc "c" (image: ^AImage, data_space: ^i32) -> i32,
}

Load_Error :: enum u8 { None, Missing_Library, Missing_Symbol }

@(private = "file")
lib_api: Media_Lib
@(private = "file")
lib_ready: bool
@(private = "file")
lib_mutex: sync.Mutex
@(private = "file")
diag_buf: [384]u8
@(private = "file")
diag_len: int

@(private = "file")
set_diag :: proc(format: string, args: ..any) {
	s := fmt.bprintf(diag_buf[:], format, ..args)
	diag_len = len(s)
}

// load_diagnostic returns the human-readable reason for the last load
// failure (empty after success).
load_diagnostic :: proc() -> string {
	return string(diag_buf[:diag_len])
}

@(private = "file")
resolve :: proc(field: ^$T, lib: dynlib.Library, name: string) -> bool {
	ptr, found := dynlib.symbol_address(lib, name)
	if !found { return false }
	field^ = cast(T)ptr
	return true
}

load_library :: proc() -> (result: ^Media_Lib, err: Load_Error, diagnostic: string) {
	sync.mutex_lock(&lib_mutex)
	defer sync.mutex_unlock(&lib_mutex)
	if lib_ready { return &lib_api, .None, "" }
	lib, ok := dynlib.load_library(MEDIANDK_LIB_NAME)
	if !ok {
		set_diag("mediandk: could not load %s", MEDIANDK_LIB_NAME)
		return nil, .Missing_Library, load_diagnostic()
	}
	next: Media_Lib
	next.library = rawptr(lib)
	missing: string
	check :: proc(next: ^Media_Lib, lib: dynlib.Library, name: string, missing: ^string) {
		if missing^ != "" { return }
		found := false
		switch name {
		case "AMediaExtractor_new": found = resolve(&next.extractor_new, lib, name)
		case "AMediaExtractor_delete": found = resolve(&next.extractor_delete, lib, name)
		case "AMediaExtractor_setDataSourceFd": found = resolve(&next.extractor_setDataSourceFd, lib, name)
		case "AMediaExtractor_getTrackCount": found = resolve(&next.extractor_getTrackCount, lib, name)
		case "AMediaExtractor_getTrackFormat": found = resolve(&next.extractor_getTrackFormat, lib, name)
		case "AMediaExtractor_getFileFormat": found = resolve(&next.extractor_getFileFormat, lib, name)
		case "AMediaExtractor_selectTrack": found = resolve(&next.extractor_selectTrack, lib, name)
		case "AMediaExtractor_unselectTrack": found = resolve(&next.extractor_unselectTrack, lib, name)
		case "AMediaExtractor_readSampleData": found = resolve(&next.extractor_readSampleData, lib, name)
		case "AMediaExtractor_getSampleFlags": found = resolve(&next.extractor_getSampleFlags, lib, name)
		case "AMediaExtractor_getSampleTrackIndex": found = resolve(&next.extractor_getSampleTrackIndex, lib, name)
		case "AMediaExtractor_getSampleTime": found = resolve(&next.extractor_getSampleTime, lib, name)
		case "AMediaExtractor_getSampleSize": found = resolve(&next.extractor_getSampleSize, lib, name)
		case "AMediaExtractor_advance": found = resolve(&next.extractor_advance, lib, name)
		case "AMediaExtractor_seekTo": found = resolve(&next.extractor_seekTo, lib, name)
		case "AMediaCodec_createDecoderByType": found = resolve(&next.codec_createDecoderByType, lib, name)
		case "AMediaCodec_delete": found = resolve(&next.codec_delete, lib, name)
		case "AMediaCodec_configure": found = resolve(&next.codec_configure, lib, name)
		case "AMediaCodec_start": found = resolve(&next.codec_start, lib, name)
		case "AMediaCodec_stop": found = resolve(&next.codec_stop, lib, name)
		case "AMediaCodec_flush": found = resolve(&next.codec_flush, lib, name)
		case "AMediaCodec_getInputBuffer": found = resolve(&next.codec_getInputBuffer, lib, name)
		case "AMediaCodec_getOutputBuffer": found = resolve(&next.codec_getOutputBuffer, lib, name)
		case "AMediaCodec_dequeueInputBuffer": found = resolve(&next.codec_dequeueInputBuffer, lib, name)
		case "AMediaCodec_queueInputBuffer": found = resolve(&next.codec_queueInputBuffer, lib, name)
		case "AMediaCodec_dequeueOutputBuffer": found = resolve(&next.codec_dequeueOutputBuffer, lib, name)
		case "AMediaCodec_getOutputFormat": found = resolve(&next.codec_getOutputFormat, lib, name)
		case "AMediaCodec_releaseOutputBuffer": found = resolve(&next.codec_releaseOutputBuffer, lib, name)
		case "AMediaFormat_delete": found = resolve(&next.format_delete, lib, name)
		case "AMediaFormat_getInt32": found = resolve(&next.format_getInt32, lib, name)
		case "AMediaFormat_getInt64": found = resolve(&next.format_getInt64, lib, name)
		case "AMediaFormat_getFloat": found = resolve(&next.format_getFloat, lib, name)
		case "AMediaFormat_getString": found = resolve(&next.format_getString, lib, name)
		case "AImageReader_new": found = resolve(&next.image_reader_new, lib, name)
		case "AImageReader_newWithUsage": found = resolve(&next.image_reader_newWithUsage, lib, name)
		case "AImageReader_delete": found = resolve(&next.image_reader_delete, lib, name)
		case "AImageReader_getWindow": found = resolve(&next.image_reader_getWindow, lib, name)
		case "AImageReader_acquireLatestImage": found = resolve(&next.image_reader_acquireLatestImage, lib, name)
		case "AImageReader_acquireNextImageAsync": found = resolve(&next.image_reader_acquireNextImageAsync, lib, name)
		case "AImage_delete": found = resolve(&next.image_delete, lib, name)
		case "AImage_getWidth": found = resolve(&next.image_getWidth, lib, name)
		case "AImage_getHeight": found = resolve(&next.image_getHeight, lib, name)
		case "AImage_getHardwareBuffer": found = resolve(&next.image_getHardwareBuffer, lib, name)
		case "AImage_getDataSpace": found = resolve(&next.image_getDataSpace, lib, name)
		}
		if !found { missing^ = name }
	}
	names := [?]string{
		"AMediaExtractor_new", "AMediaExtractor_delete", "AMediaExtractor_setDataSourceFd",
		"AMediaExtractor_getTrackCount", "AMediaExtractor_getTrackFormat", "AMediaExtractor_getFileFormat",
		"AMediaExtractor_selectTrack", "AMediaExtractor_unselectTrack",
		"AMediaExtractor_readSampleData", "AMediaExtractor_getSampleFlags",
		"AMediaExtractor_getSampleTrackIndex", "AMediaExtractor_getSampleTime",
		"AMediaExtractor_getSampleSize", "AMediaExtractor_advance", "AMediaExtractor_seekTo",
		"AMediaCodec_createDecoderByType", "AMediaCodec_delete", "AMediaCodec_configure",
		"AMediaCodec_start", "AMediaCodec_stop", "AMediaCodec_flush",
		"AMediaCodec_getInputBuffer", "AMediaCodec_getOutputBuffer",
		"AMediaCodec_dequeueInputBuffer", "AMediaCodec_queueInputBuffer",
		"AMediaCodec_dequeueOutputBuffer", "AMediaCodec_getOutputFormat",
		"AMediaCodec_releaseOutputBuffer",
		"AMediaFormat_delete", "AMediaFormat_getInt32", "AMediaFormat_getInt64",
		"AMediaFormat_getFloat", "AMediaFormat_getString",
		"AImageReader_new", "AImageReader_newWithUsage", "AImageReader_delete",
		"AImageReader_getWindow", "AImageReader_acquireLatestImage",
		"AImageReader_acquireNextImageAsync",
		"AImage_delete", "AImage_getWidth", "AImage_getHeight",
		"AImage_getHardwareBuffer", "AImage_getDataSpace",
	}
	for name in names { check(&next, lib, name, &missing) }
	if missing != "" {
		set_diag("mediandk: missing symbol %s", missing)
		dynlib.unload_library(lib)
		return nil, .Missing_Symbol, load_diagnostic()
	}
	lib_api = next
	lib_ready = true
	return &lib_api, .None, ""
}
