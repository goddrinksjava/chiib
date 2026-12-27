// chiib:backends/software — CPU rasterizer over render.Cmd.
//
// Headless pixmap first (slice 3b seam probe): proves the wire format is
// backend-sufficient while changing it is still cheap. Conformance is
// two-category (plan §8): semantic exact, visual tolerance-based.
package software
