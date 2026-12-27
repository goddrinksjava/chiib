// chiib:audio/aaudio — Android native audio sink over libaaudio.so.
//
// Loads libaaudio.so dynamically (process-resident) and exposes a
// backend-agnostic `audio.Sink` backed by an AAudio low-latency output
// stream. The RT data callback only touches the lock-free Sample_Ring and
// atomics; the playback clock maps AAudioStream_getTimestamp latency onto
// `audio.Sink_Clock` for `video.Media_Clock`.
package aaudio
