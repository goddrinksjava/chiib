package text

// Pure-Odin Unicode 18.0.0 UAX #14 line-breaking iterator.
// Zero heap allocations; operates directly on UTF-8 bytes using the
// generated 3-stage table in uax14_tables.odin. Validated against the
// full official Unicode 18.0.0 LineBreakTest.txt conformance suite.

import "core:unicode/utf8"

// Line_Break_Iter yields legal UAX #14 break points (byte_off, kind)
// across a UTF-8 string, including the final Mandatory break at len(text).
Line_Break_Iter :: struct {
	text: string,
	pos:  int, // byte offset of next unread rune
	// Current rune (left of the candidate boundary at `pos`)
	cur_cls:    LB_Class, // raw class of the last rune read
	cur_ea:     bool,
	// LB9-effective left class (after absorbing CM/ZWJ into their base)
	eff_cls:    LB_Class,
	eff_ea:     bool,
	// Base class immediately preceding the current LB9-effective token
	// (used for LB15a, LB19a, LB20a, LB21a, LB28a)
	prev_cls:   LB_Class,
	prev_ea:    bool,
	has_prev:   bool,
	// SP* lookbehind flags: state before any intervening SP* run
	saw_sp:        bool,
	before_sp_cls: LB_Class,
	// LB15a: true when `(sot|BK|CR|LF|NL|OP|QU|GL|SP|ZW) QU_Pi SP*` holds
	lb15a_active:  bool,
	// LB25 numeric run tracking: `NU (SY | IS)*` and `NU (SY | IS)* (CL | CP)`
	lb25_nu_run:   bool,
	lb25_nu_close: bool,
	// LB30a consecutive RI parity (count of consecutive effective RI)
	ri_count:      int,
	started:       bool,
	done:          bool,
}

line_break_iter_init :: proc(text: string) -> Line_Break_Iter {
	return Line_Break_Iter{text = text}
}

@(private = "file")
decode_lb :: #force_inline proc(s: string, off: int) -> (cls: LB_Class, ea: bool, next_off: int, ok: bool) {
	if off >= len(s) { return .AL, false, off, false }
	r, w := utf8.decode_rune_in_string(s[off:])
	if w <= 0 { w = 1 }
	raw := uax14_lookup_raw(r)
	return LB_Class(raw & LB_CLASS_MASK), (raw & LB_EA_BIT) != 0, off + w, true
}

// peek_base returns the (cls, ea, next_off, ok) of the next rune at or after
// `off` that is NOT absorbed by LB9 (i.e. skipping CM/ZWJ attached to the
// preceding base). Callers pass `off` starting after a non-(BK|CR|LF|NL|SP|ZW)
// base rune.
@(private = "file")
peek_after_lb9 :: proc(s: string, off: int) -> (cls: LB_Class, ea: bool, next_off: int, ok: bool) {
	p := off
	for p < len(s) {
		c, e, np, has := decode_lb(s, p)
		if !has { return .AL, false, p, false }
		if c == .CM || c == .ZWJ {
			p = np
			continue
		}
		return c, e, np, true
	}
	return .AL, false, p, false
}

@(private = "file")
is_al_family :: #force_inline proc(c: LB_Class) -> bool {
	return c == .AL || c == .AL_Dotted_Circle || c == .AL_Ext_Pict_Cn
}

@(private = "file")
is_id_family :: #force_inline proc(c: LB_Class) -> bool {
	return c == .ID || c == .ID_Ext_Pict_Cn
}

@(private = "file")
is_qu_any :: #force_inline proc(c: LB_Class) -> bool {
	return c == .QU || c == .QU_Pi || c == .QU_Pf
}

@(private = "file")
is_hard_break :: #force_inline proc(c: LB_Class) -> bool {
	return c == .BK || c == .CR || c == .LF || c == .NL
}

@(private = "file")
is_lb9_blocker :: #force_inline proc(c: LB_Class) -> bool {
	return c == .BK || c == .CR || c == .LF || c == .NL || c == .SP || c == .ZW
}

@(private = "file")
is_aksara :: #force_inline proc(c: LB_Class) -> bool {
	return c == .AK || c == .AL_Dotted_Circle || c == .AS
}

@(private = "file")
is_hangul :: #force_inline proc(c: LB_Class) -> bool {
	return c == .JL || c == .JV || c == .JT || c == .H2 || c == .H3
}

@(private = "file")
is_lb15a_prefix :: #force_inline proc(c: LB_Class) -> bool {
	return is_hard_break(c) || c == .OP || is_qu_any(c) || c == .GL || c == .SP || c == .ZW
}

@(private = "file")
is_lb15b_suffix :: #force_inline proc(c: LB_Class) -> bool {
	return c == .SP || c == .GL || c == .WJ || c == .CL || is_qu_any(c) ||
		c == .CP || c == .EX || c == .IS || c == .SY || is_hard_break(c) || c == .ZW
}

@(private = "file")
is_lb20a_prefix :: #force_inline proc(c: LB_Class) -> bool {
	return is_hard_break(c) || c == .SP || c == .ZW || c == .CB || c == .GL
}

// resolve_lb10 resolves an unattached CM or ZWJ to AL (keeping EastAsian = false
// per UAX #14 / LineBreakTest.html note on CM remapping).
@(private = "file")
resolve_lb10 :: #force_inline proc(c: LB_Class, ea: bool) -> (LB_Class, bool) {
	if c == .CM || c == .ZWJ { return .AL, false }
	return c, ea
}

// decide_break evaluates UAX #14 rules LB4..LB31 for the boundary between the
// current iterator state (left) and the incoming rune (r_cls, r_ea) at `it.pos`
// whose following byte offset is `r_next`.
@(private = "file")
decide_break :: proc(it: ^Line_Break_Iter, r_cls: LB_Class, r_ea: bool, r_next: int) -> Break_Kind {
	// LB4, LB5: mandatory breaks after BK, CR (except CR × LF), LF, NL.
	if it.cur_cls == .BK || it.cur_cls == .LF || it.cur_cls == .NL {
		return .Mandatory
	}
	if it.cur_cls == .CR {
		if r_cls == .LF { return .None }
		return .Mandatory
	}

	// LB6: do not break before hard line breaks.
	if is_hard_break(r_cls) { return .None }

	// LB7: do not break before spaces or zero-width space.
	if r_cls == .SP || r_cls == .ZW { return .None }

	// LB8: break before any character following ZW SP*.
	if it.before_sp_cls == .ZW && (it.cur_cls == .ZW || it.saw_sp) {
		return .Allowed
	}

	// LB8a: do not break after a zero width joiner.
	if it.cur_cls == .ZWJ { return .None }

	// LB9: do not break a combining character sequence (X (CM | ZWJ)*).
	if (r_cls == .CM || r_cls == .ZWJ) && !is_lb9_blocker(it.cur_cls) {
		return .None
	}

	// LB10: treat any remaining CM or ZWJ as AL (for the right side; left side
	// was already resolved into eff_cls when advancing).
	right, right_ea := resolve_lb10(r_cls, r_ea)
	left := it.eff_cls
	left_ea := it.eff_ea

	// LB11: do not break before or after Word joiner.
	if left == .WJ || right == .WJ { return .None }

	// LB12: GL ×
	if left == .GL { return .None }

	// LB12a: [^SP HY HH] × GL  (Unicode 18.0.0)
	if right == .GL && left != .SP && left != .HY && left != .HH {
		return .None
	}

	// LB13: × CL, × CP, × EX, × SY
	if right == .CL || right == .CP || right == .EX || right == .SY {
		return .None
	}

	// LB14: OP SP* ×
	if it.before_sp_cls == .OP && (left == .OP || it.saw_sp) {
		return .None
	}

	// LB15a: (sot | BK | CR | LF | NL | OP | QU | GL | SP | ZW) QU_Pi SP* ×
	if it.lb15a_active { return .None }

	// LB15b: × QU_Pf (SP | GL | WJ | CL | QU | CP | EX | IS | SY | BK | CR | LF | NL | ZW | eot)
	if right == .QU_Pf {
		nc, _, _, has_n := peek_after_lb9(it.text, r_next)
		if !has_n || is_lb15b_suffix(nc) { return .None }
	}

	// LB15c: SP ÷ IS NU
	if left == .SP && right == .IS {
		nc, _, _, has_n := peek_after_lb9(it.text, r_next)
		if has_n && nc == .NU { return .Allowed }
	}

	// LB15d: × IS
	if right == .IS { return .None }

	// LB16: (CL | CP) SP* × NS
	if right == .NS && (it.before_sp_cls == .CL || it.before_sp_cls == .CP) &&
	   (left == .CL || left == .CP || it.saw_sp) {
		return .None
	}

	// LB17: B2 SP* × B2
	if right == .B2 && it.before_sp_cls == .B2 && (left == .B2 || it.saw_sp) {
		return .None
	}

	// LB18: SP ÷
	if left == .SP { return .Allowed }

	// LB19: × QUmPi, QUmPf ×
	if right == .QU || right == .QU_Pf { return .None }
	if left == .QU || left == .QU_Pi { return .None }

	// LB19a (Unicode 18.0.0):
	//   19.1:  [^EastAsian] × QU
	//   19.11: × QU ([^EastAsian] | eot)
	//   19.12: QU × [^EastAsian]
	//   19.13: ([^EastAsian] | sot) QU ×
	if is_qu_any(right) {
		if !left_ea { return .None }
		nc, nea, _, has_n := peek_after_lb9(it.text, r_next)
		if !has_n { return .None }
		// LB10 on peeked base (peek_after_lb9 skips CM/ZWJ, so nc is already non-CM/ZWJ)
		_ = nc
		if !nea { return .None }
	}
	if is_qu_any(left) {
		if !right_ea { return .None }
		if !it.has_prev || !it.prev_ea { return .None }
	}

	// LB20: ÷ CB, CB ÷
	if left == .CB || right == .CB { return .Allowed }

	// LB20a: (sot | BK | CR | LF | NL | SP | ZW | CB | GL) (HY | HH) × (AL | HL)
	if (left == .HY || left == .HH) && (is_al_family(right) || right == .HL) {
		if !it.has_prev || is_lb20a_prefix(it.prev_cls) { return .None }
	}

	// LB21: × BA, × HH, × HY, × NS, BB ×
	if right == .BA || right == .HH || right == .HY || right == .NS || left == .BB {
		return .None
	}

	// LB21a: HL (HY | HH) × [^HL]
	if (left == .HY || left == .HH) && it.has_prev && it.prev_cls == .HL && right != .HL {
		return .None
	}

	// LB21b: SY × HL
	if left == .SY && right == .HL { return .None }

	// LB22: × IN
	if right == .IN { return .None }

	// LB23: (AL | HL) × NU, NU × (AL | HL)
	if (is_al_family(left) || left == .HL) && right == .NU { return .None }
	if left == .NU && (is_al_family(right) || right == .HL) { return .None }

	// LB23a: PR × (ID | EB | EM), (ID | EB | EM) × PO
	if left == .PR && (is_id_family(right) || right == .EB || right == .EM) { return .None }
	if (is_id_family(left) || left == .EB || left == .EM) && right == .PO { return .None }

	// LB24: (PR | PO) × (AL | HL), (AL | HL) × (PR | PO)
	if (left == .PR || left == .PO) && (is_al_family(right) || right == .HL) { return .None }
	if (is_al_family(left) || left == .HL) && (right == .PR || right == .PO) { return .None }

	// LB25: numbers
	if (right == .PO || right == .PR) && (it.lb25_nu_run || it.lb25_nu_close) {
		return .None
	}
	if left == .PO || left == .PR {
		if right == .NU { return .None }
		if right == .OP {
			n1, _, n1_next, has1 := peek_after_lb9(it.text, r_next)
			if has1 && n1 == .NU { return .None }
			if has1 && n1 == .IS {
				n2, _, _, has2 := peek_after_lb9(it.text, n1_next)
				if has2 && n2 == .NU { return .None }
			}
		}
	}
	if (left == .HY || left == .IS) && right == .NU { return .None }
	if it.lb25_nu_run && right == .NU { return .None }

	// LB26: Hangul syllable blocks
	if left == .JL && (right == .JL || right == .JV || right == .H2 || right == .H3) { return .None }
	if (left == .JV || left == .H2) && (right == .JV || right == .JT) { return .None }
	if (left == .JT || left == .H3) && right == .JT { return .None }

	// LB27: Hangul with PR/PO
	if is_hangul(left) && right == .PO { return .None }
	if left == .PR && is_hangul(right) { return .None }

	// LB28: (AL | HL) × (AL | HL)
	if (is_al_family(left) || left == .HL) && (is_al_family(right) || right == .HL) {
		return .None
	}

	// LB28a: Indic orthographic syllables (Aksara)
	if left == .AP && is_aksara(right) { return .None }
	if is_aksara(left) && (right == .VF || right == .VI) { return .None }
	if left == .VI && it.has_prev && is_aksara(it.prev_cls) &&
	   (right == .AK || right == .AL_Dotted_Circle) {
		return .None
	}
	if is_aksara(left) && is_aksara(right) {
		n1, _, _, has1 := peek_after_lb9(it.text, r_next)
		if has1 && n1 == .VF { return .None }
	}

	// LB29: IS × (AL | HL)
	if left == .IS && (is_al_family(right) || right == .HL) { return .None }

	// LB30: (AL | HL | NU) × OPmEastAsian, CPmEastAsian × (AL | HL | NU)
	if (is_al_family(left) || left == .HL || left == .NU) && right == .OP && !right_ea {
		return .None
	}
	if left == .CP && !left_ea && (is_al_family(right) || right == .HL || right == .NU) {
		return .None
	}

	// LB30a: regional indicator pairs
	if left == .RI && right == .RI && (it.ri_count & 1) == 1 {
		return .None
	}

	// LB30b: EB × EM, ExtPictUnassigned × EM
	if right == .EM && (left == .EB || left == .ID_Ext_Pict_Cn || left == .AL_Ext_Pict_Cn) {
		return .None
	}

	// LB31: break everywhere else
	return .Allowed
}

@(private = "file")
advance_state :: proc(it: ^Line_Break_Iter, r_cls: LB_Class, r_ea: bool, r_next: int) {
	if !it.started {
		it.started = true
		it.cur_cls = r_cls
		it.cur_ea = r_ea
		eff_c, eff_e := resolve_lb10(r_cls, r_ea)
		it.eff_cls = eff_c
		it.eff_ea = eff_e
		it.has_prev = false
		it.saw_sp = false
		it.before_sp_cls = eff_c
		it.lb15a_active = (eff_c == .QU_Pi)
		it.lb25_nu_run = (eff_c == .NU)
		it.lb25_nu_close = false
		it.ri_count = eff_c == .RI ? 1 : 0
		it.pos = r_next
		return
	}

	// Check LB9: CM/ZWJ after a non-blocker attaches to the current effective base.
	if (r_cls == .CM || r_cls == .ZWJ) && !is_lb9_blocker(it.cur_cls) {
		it.cur_cls = r_cls
		it.cur_ea = r_ea
		it.pos = r_next
		return
	}

	// Advance to a new effective base token (applying LB10 if r_cls is CM/ZWJ).
	prev_eff := it.eff_cls
	prev_eff_ea := it.eff_ea
	eff_c, eff_e := resolve_lb10(r_cls, r_ea)

	it.prev_cls = prev_eff
	it.prev_ea = prev_eff_ea
	it.has_prev = true

	it.cur_cls = r_cls
	it.cur_ea = r_ea
	it.eff_cls = eff_c
	it.eff_ea = eff_e

	if eff_c == .SP {
		it.saw_sp = true
		// before_sp_cls and lb15a_active stay intact across SP*
	} else {
		it.saw_sp = false
		it.before_sp_cls = eff_c
		it.lb15a_active = (eff_c == .QU_Pi) && is_lb15a_prefix(prev_eff)
	}

	// LB25 state machine: NU (SY | IS)* and NU (SY | IS)* (CL | CP)
	if eff_c == .NU {
		it.lb25_nu_run = true
		it.lb25_nu_close = false
	} else if (eff_c == .SY || eff_c == .IS) && it.lb25_nu_run {
		it.lb25_nu_run = true
		it.lb25_nu_close = false
	} else if (eff_c == .CL || eff_c == .CP) && it.lb25_nu_run {
		it.lb25_nu_run = false
		it.lb25_nu_close = true
	} else {
		it.lb25_nu_run = false
		it.lb25_nu_close = false
	}

	// LB30a consecutive RI count
	if eff_c == .RI {
		it.ri_count += 1
	} else {
		it.ri_count = 0
	}

	it.pos = r_next
}

// line_break_next returns the next UAX #14 break point (byte_off, kind) in
// `it.text`. Returns (0, .None, false) after the end-of-text break.
line_break_next :: proc(it: ^Line_Break_Iter) -> (byte_off: int, kind: Break_Kind, ok: bool) {
	if it.done { return 0, .None, false }
	if len(it.text) == 0 {
		it.done = true
		return 0, .None, false
	}
	if !it.started {
		c, e, np, has := decode_lb(it.text, 0)
		if !has {
			it.done = true
			return 0, .None, false
		}
		advance_state(it, c, e, np)
	}
	for it.pos < len(it.text) {
		bound := it.pos
		c, e, np, has := decode_lb(it.text, bound)
		if !has { break }
		bk := decide_break(it, c, e, np)
		advance_state(it, c, e, np)
		if bk != .None {
			return bound, bk, true
		}
	}
	it.done = true
	return len(it.text), .Mandatory, true
}
