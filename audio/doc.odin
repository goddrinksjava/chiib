// chiib:audio — backend-agnostic audio output interface.
//
// Defines the Sink proc-table, Sink_Config/Error/Clock value types, and
// the lock-free SPSC Sample_Ring bridging a decode thread producer to a
// realtime audio callback consumer. No platform, codec, or foreign
// imports.
package audio
