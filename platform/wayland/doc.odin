// chiib:platform/wayland — libwayland client backend (Linux).
//
// Commit-time protocol discipline is load-bearing (plan §7): viewport bound
// unconditionally, destination marshaled only by the committing side
// immediately before the present committing that buffer, stale buffers
// carry their own destination — lag ≤1 commit, never stretch.
//
// Modern integration contract (cursor-shape-v1, libdecor, libxkbcommon +
// timerfd repeat, axis_value120, toplevel icons).
package wayland
