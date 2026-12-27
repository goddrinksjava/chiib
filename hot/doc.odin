// chiib:hot — hot-reload host library (chiib-hot executable only).
//
// Dll loading/swapping, keep-migration of app globals, build-error reporting,
// and the supervisor restart policy. Failure contract (plan §10): in-process
// rollback covers reported failures only; fatal crashes are supervisor-level.
package hot
