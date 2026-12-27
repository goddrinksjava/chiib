// Package plugin provides chiib's language-agnostic MethodChannel /
// EventChannel bridge and capability Policy boundary.
//
// Native capabilities (platform intents, haptics, share, storage, Android/Play
// SDK wrappers, etc.) register methods and event streams on a `Registry` using
// a small tagged `Value` representation. Odin apps, `chiib:luau`, and any
// future language bindings share the exact same registry and per-module
// `Policy` enforcement.
package plugin
