// Package http_inspect provides a browser-DevTools-style Network inspector
// extension for `chiib:inspect` hooked into `chiib:http.Client`.
//
// Core `chiib:http` never imports `chiib:inspect`; callers that want live
// network inspection import `chiib:http/inspect` and call `attach(&client, ctrl)`.
package http_inspect
