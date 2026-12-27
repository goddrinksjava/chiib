// chiib:platform/android — Android JNI host bridge and translation helpers.
// Package androidhost (the name android is owned by core:sys/android).
//
// Pure translation (keycodes, IME actions, pointer kinds, UTF-16/UTF-8,
// wake delays, host hooks) compiles and unit-tests on desktop; the JNI/NDK
// entry points live in jni.odin behind `#+build linux:android`.
package androidhost
