// chiib:platform/dbus — runtime-loaded libdbus-1 client.
//
// Loads libdbus-1.so.3 with core:dynlib so no link-time dependency exists;
// absent library or bus connections return typed .Unavailable results.
// All foreign symbols and C ABI mirrors live in dbus.odin.
package dbus
