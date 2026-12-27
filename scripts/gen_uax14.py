#!/usr/bin/env python3
"""Generate text/uax14_tables.odin from Unicode Character Database (UCD).

Reads LineBreak.txt, EastAsianWidth.txt, extracted/DerivedGeneralCategory.txt,
and emoji/emoji-data.txt from --ucd (default: /usr/share/unicode/ucd), packs
every codepoint's resolved UAX #14 class (bits 0..5) + EastAsian flag (bit 7)
into one u8, and emits a 3-stage lookup table in pure Odin.
"""

import argparse
import os
import sys

MAX_CP = 0x110000

# Resolved LB classes (after LB1: AI/SG/XX -> AL, CJ -> NS, SA -> CM/AL).
# Keeping <= 64 classes leaves bit 7 (0x80) free for EastAsian (ea in F/W/H).
CLASSES = [
    "AL",
    "AL_Dotted_Circle",
    "AL_Ext_Pict_Cn",
    "AK",
    "AP",
    "AS",
    "B2",
    "BA",
    "BB",
    "BK",
    "CB",
    "CL",
    "CM",
    "CP",
    "CR",
    "EB",
    "EM",
    "EX",
    "GL",
    "H2",
    "H3",
    "HH",
    "HL",
    "HY",
    "ID",
    "ID_Ext_Pict_Cn",
    "IN",
    "IS",
    "JL",
    "JT",
    "JV",
    "LF",
    "NL",
    "NS",
    "NU",
    "OP",
    "PO",
    "PR",
    "QU",
    "QU_Pf",
    "QU_Pi",
    "RI",
    "SP",
    "SY",
    "VF",
    "VI",
    "WJ",
    "ZW",
    "ZWJ",
]
CLASS_ID = {name: i for i, name in enumerate(CLASSES)}
assert len(CLASSES) <= 64

EA_BIT = 0x80


def parse_ucd_ranges(path):
    entries = []
    with open(path, encoding="utf-8") as f:
        for line in f:
            line = line.split("#", 1)[0].strip()
            if not line:
                continue
            rng, prop = [p.strip() for p in line.split(";", 1)]
            prop = prop.split(";", 1)[0].strip()
            if ".." in rng:
                lo_s, hi_s = rng.split("..", 1)
                lo, hi = int(lo_s, 16), int(hi_s, 16)
            else:
                lo = hi = int(rng, 16)
            entries.append((lo, hi, prop))
    return entries


def read_ucd_version(path):
    with open(path, encoding="utf-8") as f:
        first = f.readline().strip()
    return first.lstrip("# ").strip()


def build_raw_table(ucd_dir):
    lb = ["XX"] * MAX_CP
    for lo, hi, prop in parse_ucd_ranges(os.path.join(ucd_dir, "LineBreak.txt")):
        for cp in range(lo, hi + 1):
            lb[cp] = prop

    ea_wide = bytearray(MAX_CP)
    for lo, hi, prop in parse_ucd_ranges(os.path.join(ucd_dir, "EastAsianWidth.txt")):
        if prop in ("F", "W", "H"):
            for cp in range(lo, hi + 1):
                ea_wide[cp] = 1

    gc = ["Cn"] * MAX_CP
    for lo, hi, prop in parse_ucd_ranges(
        os.path.join(ucd_dir, "extracted", "DerivedGeneralCategory.txt")
    ):
        for cp in range(lo, hi + 1):
            gc[cp] = prop

    ext_pict = bytearray(MAX_CP)
    for lo, hi, prop in parse_ucd_ranges(
        os.path.join(ucd_dir, "emoji", "emoji-data.txt")
    ):
        if prop == "Extended_Pictographic":
            for cp in range(lo, hi + 1):
                ext_pict[cp] = 1

    out = bytearray(MAX_CP)
    for cp in range(MAX_CP):
        raw = lb[cp]
        cat = gc[cp]
        is_ep_cn = ext_pict[cp] == 1 and cat == "Cn"

        if raw == "SA":
            cls = "CM" if cat in ("Mn", "Mc") else "AL"
        elif raw in ("AI", "SG"):
            cls = "AL"
        elif raw == "XX":
            cls = "AL_Ext_Pict_Cn" if is_ep_cn else "AL"
        elif raw == "CJ":
            cls = "NS"
        elif raw == "AL":
            cls = "AL_Dotted_Circle" if cp == 0x25CC else "AL"
        elif raw == "ID":
            cls = "ID_Ext_Pict_Cn" if is_ep_cn else "ID"
        elif raw == "QU":
            if cat == "Pi":
                cls = "QU_Pi"
            elif cat == "Pf":
                cls = "QU_Pf"
            else:
                cls = "QU"
        else:
            cls = raw

        v = CLASS_ID[cls]
        if ea_wide[cp]:
            v |= EA_BIT
        out[cp] = v
    return out


def compress_3stage(table, s3_shift=6, s2_shift=5):
    """3-stage trie compression: cp -> stage1[cp>>(s2+s3)] -> stage2[...] -> stage3[...]."""
    s3_size = 1 << s3_shift
    s2_size = 1 << s2_shift

    # Deduplicate leaf blocks (stage 3)
    s3_map = {}
    s3_blocks = []
    mid = []
    for off in range(0, len(table), s3_size):
        blk = bytes(table[off : off + s3_size])
        idx = s3_map.get(blk)
        if idx is None:
            idx = len(s3_blocks)
            s3_map[blk] = idx
            s3_blocks.append(blk)
        mid.append(idx)

    # Deduplicate mid blocks (stage 2)
    s2_map = {}
    s2_blocks = []
    stage1 = []
    for off in range(0, len(mid), s2_size):
        blk = tuple(mid[off : off + s2_size])
        idx = s2_map.get(blk)
        if idx is None:
            idx = len(s2_blocks)
            s2_map[blk] = idx
            s2_blocks.append(blk)
        stage1.append(idx)

    stage2 = [v for blk in s2_blocks for v in blk]
    stage3 = [b for blk in s3_blocks for b in blk]
    return stage1, stage2, stage3


def format_array(values, per_line=16):
    lines = []
    for i in range(0, len(values), per_line):
        chunk = ", ".join(str(v) for v in values[i : i + per_line])
        lines.append(f"\t{chunk},")
    return "\n".join(lines)


def emit_odin(out_path, version, stage1, stage2, stage3, s3_shift, s2_shift):
    s1_type = "u8" if max(stage1) < 256 else "u16"
    s2_type = "u8" if max(stage2) < 256 else "u16"
    s3_mask = (1 << s3_shift) - 1
    s2_mask = (1 << s2_shift) - 1
    s1_shift = s2_shift + s3_shift

    enum_lines = "\n".join(f"\t{name} = {i}," for i, name in enumerate(CLASSES))
    src = f"""package text

// Code generated by scripts/gen_uax14.py from {version}.
// DO NOT EDIT BY HAND. Regenerate with:
//   python3 scripts/gen_uax14.py

@(private = "package")
LB_Class :: enum u8 {{
{enum_lines}
}}

@(private = "package")
LB_CLASS_MASK :: u8(0x3F)

@(private = "package")
LB_EA_BIT :: u8(0x80)

@(private = "package")
uax14_lookup_raw :: #force_inline proc(r: rune) -> u8 {{
\tu := u32(r)
\tif u >= 0x110000 {{ return u8(LB_Class.AL) }}
\ti1 := u32(uax14_stage1[u >> {s1_shift}])
\ti2 := u32(uax14_stage2[(i1 << {s2_shift}) | ((u >> {s3_shift}) & {s2_mask})])
\treturn uax14_stage3[(i2 << {s3_shift}) | (u & {s3_mask})]
}}

@(rodata, private = "file")
uax14_stage1 := [{len(stage1)}]{s1_type}{{
{format_array(stage1)}
}}

@(rodata, private = "file")
uax14_stage2 := [{len(stage2)}]{s2_type}{{
{format_array(stage2)}
}}

@(rodata, private = "file")
uax14_stage3 := [{len(stage3)}]u8{{
{format_array(stage3)}
}}
"""
    with open(out_path, "w", encoding="utf-8") as f:
        f.write(src)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--ucd", default="/usr/share/unicode/ucd")
    ap.add_argument("--out", default="text/uax14_tables.odin")
    args = ap.parse_args()

    version = read_ucd_version(os.path.join(args.ucd, "LineBreak.txt"))
    raw = build_raw_table(args.ucd)

    # Pick the smallest 3-stage split
    best = None
    for s3_shift in (5, 6, 7):
        for s2_shift in (4, 5, 6):
            if s2_shift + s3_shift > 14:
                continue
            s1, s2, s3 = compress_3stage(raw, s3_shift, s2_shift)
            b1 = 1 if max(s1) < 256 else 2
            b2 = 1 if max(s2) < 256 else 2
            total = len(s1) * b1 + len(s2) * b2 + len(s3)
            if best is None or total < best[0]:
                best = (total, s3_shift, s2_shift, s1, s2, s3)

    total, s3_shift, s2_shift, s1, s2, s3 = best
    # Verify lossless roundtrip over all 1,114,112 codepoints
    s3_mask = (1 << s3_shift) - 1
    s2_mask = (1 << s2_shift) - 1
    s1_shift = s2_shift + s3_shift
    for cp in range(MAX_CP):
        i1 = s1[cp >> s1_shift]
        i2 = s2[(i1 << s2_shift) | ((cp >> s3_shift) & s2_mask)]
        got = s3[(i2 << s3_shift) | (cp & s3_mask)]
        assert got == raw[cp], f"mismatch at U+{cp:04X}"

    emit_odin(args.out, version, s1, s2, s3, s3_shift, s2_shift)
    print(
        f"Generated {args.out} ({version}): "
        f"stage1={len(s1)} stage2={len(s2)} stage3={len(s3)} "
        f"total={total} bytes (shifts {s2_shift}/{s3_shift})"
    )


if __name__ == "__main__":
    main()
