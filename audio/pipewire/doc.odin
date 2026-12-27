// chiib:audio/pipewire — native PipeWire default audio sink.
//
// INVARIANT (contained unsafe): all core:dynlib loading, C ABI mirroring,
// and PipeWire calls live in this package. libpipewire-0.3.so.0 is loaded
// at run time; missing/incompatible libraries return typed errors. The
// realtime process callback is proc "c", touches zero Odin context, no
// allocation, no locks, no syscalls, and only reads the lock-free SPSC
// Sample_Ring and atomic counters.
package pipewire
