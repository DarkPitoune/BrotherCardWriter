#!/usr/bin/env python3
"""
Build multi-design test card binaries from a known-good single-design source.

Produces two progressively-more-aggressive variants in /tmp/multidesign_tests/:

  variant_A_count_only.bin
    Only the design-count bytes are flipped from 0x01 to 0x02. Nothing else
    changes — the index table still has 1 entry. Tests whether the PE-190D
    firmware reads the count byte at all and how it handles count > table-size.

  variant_B_dup_index.bin
    Variant A + an extra design-index entry duplicated immediately after the
    existing one at 0x191C5 (overwrites 3 bytes of the LCD frame around
    cluster 1). The duplicate entry points to the same stitch data, so
    "design 2" is actually a re-listing of design 1.

Also writes:
  control_unchanged.bin  — verbatim copy of source (re-write to confirm card
                           still works after iteration).

Run: python3 tools/build_multidesign_tests.py [SOURCE.bin]

Default SOURCE: /tmp/traces/square_10mm.bin (clean ground-truth from PE-Design 6).

After producing variants, write each to the card with:
    swift run BrotherCardCLI write-verify /tmp/multidesign_tests/variant_X.bin
…and inspect the result on the PE-190D's LCD design list.

The original SOURCE file is never modified.
"""
import os, sys, shutil

SRC_DEFAULT = "/tmp/traces/square_10mm.bin"
OUT_DIR     = "/tmp/multidesign_tests"

def addr(b: bytes) -> int:
    """Decode a 3-byte LE pointer with page byte (0x40 = +0x00000, 0x41 = +0x10000, …)."""
    if len(b) < 3 or b[2] < 0x40 or b[2] > 0x7F:
        raise ValueError(f"not a pointer: {b.hex()}")
    return b[0] | (b[1] << 8) | ((b[2] - 0x40) * 0x10000)

def encode_addr(a: int) -> bytes:
    """Inverse of addr(). Encodes a 3-byte pointer to a card-internal address."""
    page = a >> 16
    return bytes([a & 0xFF, (a >> 8) & 0xFF, 0x40 + page])

def patch_count(buf: bytearray, n: int) -> None:
    """Set the design count to n at every location pointed to by 0x157, 0x187, 0x18B."""
    for off in (0x157, 0x187, 0x18B):
        target = addr(bytes(buf[off:off+3]))
        before = buf[target]
        buf[target] = n
        print(f"  count: deref(0x{off:03x}) = 0x{target:05x}: 0x{before:02x} → 0x{n:02x}")

def variant_A(src: bytes) -> bytes:
    """Flip count byte only. Index table & thumbnail array unchanged."""
    buf = bytearray(src)
    patch_count(buf, 2)
    return bytes(buf)

def variant_B(src: bytes) -> bytes:
    """Count flipped + duplicate index entry at +3 bytes (overwrites 3 bytes of LCD frame)."""
    buf = bytearray(src)
    patch_count(buf, 2)
    p1000 = addr(bytes(buf[0x1000:0x1003]))
    existing = bytes(buf[p1000:p1000+3])
    overwritten = bytes(buf[p1000+3:p1000+6])
    buf[p1000+3:p1000+6] = existing
    print(f"  index: dup'd entry {existing.hex()} at 0x{p1000+3:05x} (overwriting {overwritten.hex()})")
    return bytes(buf)

def variant_D(src: bytes) -> bytes:
    """Index entry duplicated, count UNCHANGED at 1.
    Tests: does the PE-190D walk the table irrespective of count?
    Tests: does PE-Design 6 accept LCD-frame-overwrite if count is consistent?"""
    buf = bytearray(src)
    p1000 = addr(bytes(buf[0x1000:0x1003]))
    existing = bytes(buf[p1000:p1000+3])
    overwritten = bytes(buf[p1000+3:p1000+6])
    buf[p1000+3:p1000+6] = existing
    print(f"  index: dup'd entry {existing.hex()} at 0x{p1000+3:05x} (overwriting {overwritten.hex()})")
    print(f"  count: UNCHANGED (deref(0x157)=0x{addr(bytes(buf[0x157:0x15A])):05x} = 0x{buf[addr(bytes(buf[0x157:0x15A]))]:02x})")
    return bytes(buf)

def _extract_design_payload(path: str) -> bytes:
    """Read a card .bin, return the 16-byte PEC card header + PEC stream + terminator."""
    with open(path, "rb") as f:
        d = f.read()
    hdr = d[0x19390:0x193A0]
    i = 0x193A0
    while i < len(d) and d[i] != 0xFF:
        i += 1
    return hdr + d[0x193A0:i+1]  # include first 0xFF as terminator

def variant_F(src: bytes) -> bytes:
    """Add a second PEC card header + stitch stream at 0x1A000. NO other changes.
    Tests whether the PE-190D firmware scans for PEC headers in the upper region.
    Output is padded to full 0x20000 card capacity."""
    buf = bytearray(src) + bytearray(b'\xff' * (0x20000 - len(src)))
    payload = _extract_design_payload("/tmp/traces/horizontal_line.bin")
    SECOND_DESIGN_OFFSET = 0x1A000
    if any(b != 0xFF for b in buf[SECOND_DESIGN_OFFSET:SECOND_DESIGN_OFFSET+16]):
        raise ValueError(f"region at 0x{SECOND_DESIGN_OFFSET:05x} is not 0xFF padding")
    if SECOND_DESIGN_OFFSET + len(payload) > 0x20000:
        raise ValueError(f"design 2 payload would exceed card capacity")
    buf[SECOND_DESIGN_OFFSET:SECOND_DESIGN_OFFSET+len(payload)] = payload
    print(f"  appended design 2 (horizontal_line, {len(payload)} bytes) at 0x{SECOND_DESIGN_OFFSET:05x}")
    print(f"  count: UNCHANGED (= 0x{buf[addr(bytes(buf[0x157:0x15A]))]:02x})")
    print(f"  index table: UNCHANGED (still 1 entry)")
    print(f"  buffer padded to 0x20000 ({len(buf)} bytes)")
    return bytes(buf)

def variant_G(src: bytes) -> bytes:
    """Variant F + count = 2 + 2-entry index table at moved location.
    Most complete attempt — tests if firmware needs count + table to find design 2."""
    buf = bytearray(variant_F(src))
    patch_count(buf, 2)
    SECOND_DESIGN_OFFSET = 0x1A000
    # Build a 2-entry index table at 0x01080 (clean padding, like variant E)
    NEW_TABLE = 0x01080
    if any(b != 0xFF for b in buf[NEW_TABLE:NEW_TABLE+6]):
        raise ValueError(f"new-table region at 0x{NEW_TABLE:05x} is not padding")
    # Entry 1: existing design at 0x1938D (3 bytes before PEC card header at 0x19390)
    # Entry 2: new design at 0x1A000-3 = 0x19FFD (3 bytes before PEC card header at 0x1A000)
    buf[NEW_TABLE:NEW_TABLE+3] = encode_addr(0x1938D)
    buf[NEW_TABLE+3:NEW_TABLE+6] = encode_addr(SECOND_DESIGN_OFFSET - 3)
    buf[0x1000:0x1003] = encode_addr(NEW_TABLE)
    print(f"  index table: 2 entries at 0x{NEW_TABLE:05x} → [0x1938D, 0x{SECOND_DESIGN_OFFSET-3:05x}]")
    return bytes(buf)

def variant_E(src: bytes) -> bytes:
    """Count = 2, no LCD frame corruption.
    Adds the second index entry inside an existing 0xFF padding region instead of
    overwriting the LCD frame, then re-points the 0x1000-pointer to the new table.

    Layout:
      - Find a stretch of 0xFF padding (e.g. 0x0107C..0x03FFF — see CARD_FORMAT.md §3).
      - Write [existing_idx_ptr, existing_idx_ptr] (6 bytes) at the start of that region.
      - Update bytes at offset 0x1000 (the pointer) to point at the new 6-byte table.
    Tests: does the PE-190D follow the moved table? Does PE-Design 6 stop rejecting
    when LCD frames are intact?"""
    buf = bytearray(src)
    patch_count(buf, 2)

    # Existing index entry value
    p1000 = addr(bytes(buf[0x1000:0x1003]))
    existing = bytes(buf[p1000:p1000+3])

    # Pick a safe padding location: 0x01080 (well inside the 0x0107C..0x03FFF padding gap)
    NEW_TABLE = 0x01080
    # Sanity: must be all 0xFF (padding)
    if buf[NEW_TABLE:NEW_TABLE+6] != b'\xff' * 6:
        raise ValueError(f"chosen NEW_TABLE 0x{NEW_TABLE:05x} is not 0xFF padding: {buf[NEW_TABLE:NEW_TABLE+6].hex()}")

    # Write new 2-entry table
    buf[NEW_TABLE:NEW_TABLE+6] = existing + existing
    # Repoint 0x1000
    buf[0x1000:0x1003] = encode_addr(NEW_TABLE)

    print(f"  table: rewrote 0x1000 ptr to 0x{NEW_TABLE:05x}, table = {(existing+existing).hex(' ')}")
    print(f"  LCD frames at 0x191C5 / 0x192A9 INTACT")
    return bytes(buf)

def analyze(buf: bytes) -> None:
    """Print multi-design state of a card binary — useful for verifying round-trips."""
    p1000 = addr(buf[0x1000:0x1003])
    p4299 = addr(buf[0x4299:0x429C])
    p4299_2 = addr(buf[p4299:p4299+3])
    cnt_a = buf[addr(buf[0x157:0x15A])]
    cnt_b = buf[addr(buf[0x187:0x18A])]
    print(f"  design count (deref 0x157): 0x{cnt_a:02x}")
    print(f"  design count (deref 0x187): 0x{cnt_b:02x}")
    print(f"  index table @0x{p1000:05x}: {buf[p1000:p1000+12].hex(' ')}")
    print(f"  thumb array @0x{p4299_2:05x}: {buf[p4299_2:p4299_2+12].hex(' ')}")

def main():
    if len(sys.argv) > 2 and sys.argv[1] == "analyze":
        with open(sys.argv[2], "rb") as f:
            print(f"analyze: {sys.argv[2]}")
            analyze(f.read())
        sys.exit(0)

    src_path = sys.argv[1] if len(sys.argv) > 1 else SRC_DEFAULT
    if not os.path.exists(src_path):
        print(f"ERROR: source {src_path} not found", file=sys.stderr); sys.exit(1)

    with open(src_path, "rb") as f:
        src = f.read()
    print(f"source: {src_path} ({len(src)} bytes)\n")

    os.makedirs(OUT_DIR, exist_ok=True)
    # Always include a verbatim copy as the control.
    ctrl = os.path.join(OUT_DIR, "control_unchanged.bin")
    shutil.copyfile(src_path, ctrl)
    print(f"control_unchanged.bin (verbatim copy of source)\n")

    for name, fn in [("variant_A_count_only",            variant_A),
                     ("variant_B_dup_index",             variant_B),
                     ("variant_D_dup_index_count_one",   variant_D),
                     ("variant_E_count_two_table_moved", variant_E),
                     ("variant_F_second_pec_header",     variant_F),
                     ("variant_G_second_pec_full_dir",   variant_G)]:
        print(f"{name}:")
        out = fn(src)
        out_path = os.path.join(OUT_DIR, name + ".bin")
        with open(out_path, "wb") as f:
            f.write(out)
        assert len(out) >= len(src), f"length shrank: {len(out)} vs {len(src)}"
        assert len(out) <= 0x20000, f"length exceeds card capacity: 0x{len(out):x}"
        analyze(out)
        print(f"  → {out_path} ({len(out)} bytes)\n")

if __name__ == "__main__":
    main()
