# Ground-truth card dumps

Each `.bin` is a 128 KB image of a Brother PE-190D flash card written by **PE-Design 6** running under Wine on macOS. They were extracted from usbmon captures (see `../usbmon/`) by replaying the `WRITE_FLASH` payloads in order — the resulting bytes are exactly what PE-Design pushed to the writer, byte-for-byte.

## Index

| File | Source design | Size | Notes |
|---|---|---|---|
| `horizontal_line.bin` | 10 mm horizontal line | 103 518 B | Ends mid-flash; trailing 0xFF padding to 128 KB stripped (file is shorter than the 128 KB card capacity). |
| `vertical_line.bin` | 10 mm vertical line | 103 518 B | Same size as the horizontal line — the design block layout is bbox-independent. |
| `square_2mm.bin` | 2 mm × 2 mm filled square | 103 548 B | Smallest non-trivial design captured; useful as a "dense small stitch" reference. |
| `square_10mm.bin` | 10 mm × 10 mm filled square | 103 744 B | Larger fill; trailer is ~250 bytes (vs ~172 for a single line). |
| `multicolor.bin` | 2-color design (W=58.6 mm, H=23.9 mm) | 131 072 B | Full 128 KB card image. Contains the only `FE B0 NN` color-change token in the corpus. |

## What was decoded by diffing these

- **Constant scaffolding `0x4042..0x191E9`.** Byte-identical across all four single-color dumps. Held the longstanding myth that this region was per-design "stitch data". It is not — it's font + LCD UI scaffolding.
- **Per-design varying regions.** Three islands:
  1. The 16-byte card-format PEC header at `0x19390` — encodes W, H, start_x, start_y.
  2. The PEC stitch stream `0x193A0..end-of-stitches`.
  3. Two duplicate 154-byte LCD-thumbnail clusters at `0x191EA` and `0x192CE`.
- **3-byte secondary commit at `0x018E`.** Different per design (`97 07 78`, `46 66 87`, `b3 3f cc`, `02 df bb`, plus `e6 a6 65` from the canonical `'i'` template). Tolerated by both PE-Design preview and the PE-190D when wrong, so not currently load-bearing — but still unexplained.
- **Multi-color `FE B0 NN` opcode.** Decoded from `multicolor.bin` together with the source usbmon log (`../usbmon/trace-multicolor.txt`). `FE B0 02` appears once in the PEC stream of the 2-color card — between the 749 stitches of color 1 and the 1186 stitches of color 2 — and is absent from all four single-color cards.
- **Pointer LSBs at `0x157 / 0x165 / 0x187 / 0x18B`.** Initially mistaken for "color count" because they advance by `+1` from single-color → multi-color cards. They are actually little-endian pointer LSBs — the pointed-to data shifts by one byte when more design data is added, so the LSB ticks. See `../investigation-log.md` for the full correction.

## How to compare

```bash
# Hex side-by-side of header regions:
xxd -s 0x100 -l 0x100 docs/traces/square_10mm.bin
xxd -s 0x100 -l 0x100 docs/traces/multicolor.bin

# Byte-level diff between two dumps (most useful at offset 0x100..0x200 and 0x4000..0x4100):
cmp -l docs/traces/horizontal_line.bin docs/traces/vertical_line.bin | head -40
```

The single-color dumps were padded by PE-Design to ≤104 KB; trailing 0xFF was stripped at extraction time, so file sizes vary slightly. The multicolor dump is the full 128 KB because the trace was captured differently (post-extraction full-card readback rather than just the WRITE_FLASH chunks).
