package ui

import "core:log"

// Log_Ref optionally cross-links a structured log line to an item owned by an
// inspector extension (e.g. an HTTP request ID in a Network panel). Zero value
// means no link.
Log_Ref :: struct {
	ext_id:  u64,
	item_id: u64,
}

// Log_Line is one structured log entry shared between `chiib:logging` and
// `widgets.log_view`. Explicit `spans` override the highlighter for that line;
// `level_color` adds a left gutter accent bar.
Log_Line :: struct {
	text:        string,
	spans:       []Text_Span,
	level_color: Packed_Color,
	has_level:   bool,
	level:       log.Level,
	tag:         string,
	detail:      string,
	ref:         Log_Ref,
}
