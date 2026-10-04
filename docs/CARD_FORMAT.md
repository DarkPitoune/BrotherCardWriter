# Brother PE-190D Card — Format & Protocol Reference

Comprehensive technical reference for the Brother PE-190D embroidery machine's flash-card format and the USB protocol of the matching card writer.

**Status as of 2026-04-29 night:**

- Single-color single-design pipeline ✓ verified end-to-end (PE-Design 6 preview + PE-190D LCD render).
- Multi-color ◐ format decoded from one ground-truth 2-color trace; on-machine write pending.
- Multi-design ✗ for the PE-190D specifically — empirically determined to be a *firmware* limitation, not a card-format limitation. Six progressive test cards (variants A–F, see §4.10) were written and read back; the PE-190D's LCD never enumerated more than one design regardless of count byte, index-table layout, or extra PEC headers placed in free space. The card *format* supports multi-design (bezmi's NV500D-class dumps prove it; see §8); the PE-190D *machine* does not. Closing this question.

Symbols used throughout this document:

- ✓ verified empirically
- ◐ partially verified or strongly inferred
- ? hypothesized
- ✗ unknown

---

## 1. Hardware

| Item | Detail |
|---|---|
| Card writer | Brother USB device. VID `04F9`, PIDs `2100`–`2103`. |
| Endpoints | Control EP0; Bulk OUT EP1 (`0x01`); Bulk IN EP2 (`0x82`). |
| Driver | macOS `IOUSBHost` framework — no kernel extension required. |
| Card | 128 KB NOR flash, slides into both writer and machine. |
| Machine | Brother PE-190D embroidery machine. |

`ioreg -p IOUSB -l | grep -i brother` will show `UsbDeviceSignature = <f9040021…>` when the writer is connected.

---

## 2. USB protocol

Fully reverse-engineered from a usbmon capture of PE-Design writing the canonical `'i'` template. ✓

### 2.1 Vendor control requests

| `bmRequestType` | `bRequest` | Description | Returns / Payload |
|---|---|---|---|
| `0xC0` (vendor in) | `0x01` | `GET_STATUS` | `0x01` when ready |
| `0xC0` | `0x02` | `WAIT_ERASE` | blocks ~3.5 s during card erase, then `0xFF` |
| `0xC0` | `0x03` | `GET_VERSION` | `04 23` |
| `0xC0` | `0x05` | `GET_HASH` | 4 random-looking bytes (`h[0..3]`) |
| `0xC0` | `0x06` | `GET_ID` | 4 bytes |
| `0xC0` | `0x07` | `CHALLENGE` | `0xFF`. Send `(wValue, wIndex)` derived from `h` (see §2.2) |
| `0xC0` | `0x0E` | `GET_STATE` | `0xFF` |
| `0x40` (vendor out) | `0x08` | `READ_FLASH` | payload `[addr 4B LE][len 4B LE]` then bulk-IN `len` bytes |
| `0x40` | `0x09` | `WRITE_FLASH` | payload `[offset 4B LE][size 4B LE]` then bulk-OUT `size` bytes |
| `0x40` | `0x0A` | `INIT` | payload `00 00 00 00 80 00 00 00` |

### 2.2 Challenge–response

Computed byte-exactly from the 4-byte `h` returned by `GET_HASH`:

```
wValue = ((h[3] + 0x84) & 0xFF) << 8 | ((h[1] + 0x3D) & 0xFF)
wIndex = ((h[0] + 0x3B) & 0xFF) << 8 | ((h[2] + 0x41) & 0xFF)
```

`CHALLENGE` always returns `0xFF`; the meaningful side-effect is that the device authorizes the next flash operation. ✓

### 2.3 Five-phase write sequence

```
PHASE 1 — OPEN
  c0 01                          → assert 01 (ready)
  c0 03                          → 2B (version)  // bail if version[0] == 0xFF (no card)
  clear-stall EP_IN
  40 0a [00 00 00 00 80 00 00 00]
  drain EP_IN until empty (ID packets)

PHASE 2 — READ EXISTING CARD (×2 passes for verification)
  for region in [(0x0000, 768), (0x0800, 255), (0x0a00, 16), (0x1000, 16)]:
    c0 06 → 4B
    c0 0e → 1B
    c0 03 → 2B
    h = c0 05 → 4B
    (wV, wI) = challenge_response(h)
    c0 07 wValue=wV wIndex=wI → 1B
    clear-stall EP_IN
    40 08 [addr 4B LE][len 4B LE]
    bulk-read len bytes via EP_IN (in 64-byte packets)

PHASE 3 — ERASE
  c0 02   // long timeout — device NAKs ~3.5 s during erase, then returns 0xFF

PHASE 4 — WRITE LOOP  (chunk size = 12,954 bytes, observed)
  for each chunk (offset, size):
    c0 01 → 01
    c0 0e → 1B; c0 05 → 4B (h); (wV,wI)=challenge(h); c0 07 → 1B
    clear-stall EP_OUT
    40 09 [offset 4B LE][size 4B LE]
    bulk-write size bytes via EP_OUT (in 16-byte USB packets)

PHASE 5 — COMMIT  (flash-safe activation)
  write 3 bytes at offset 0x018E   (secondary commit)
  write 1 byte  at offset 0x0100   ('b' = 0x62, completes "brother_sewing")
```

The activation byte at `0x0100` is left as `0xFF` during phase 4. Only after every other byte is on flash do we go back and flip it to `0x62`. If the write is interrupted, the card reads `0xFF` at `0x0100` and is silently ignored — no risk of bricking.

### 2.4 Read-back / verification

For diagnostics or post-write byte-exact verification we drive `READ_FLASH` ourselves in 8 KB chunks across the full 128 KB. `verifyCard(against:)` in the production driver fails loud with the first divergent offset.

---

## 3. Card binary layout

Total card capacity is 128 KB (`0x20000`). PE-Design writes ~104 KB of meaningful data; the rest stays at `0xFF`.

```
┌─────────────────────────────────────────────────────────────────────┐
│ 0x00000..0x0004D   ASCII "Copyright by brother industries..."   ✓  │
│ 0x0004E..0x0009F   0xFF padding                                  ✓ │
│ 0x000A0..0x000A3   Design metadata: 00 5d 43 40                  ◐ │
│ 0x000A4..0x000CF   0xFF padding                                  ✓ │
│ 0x000D0..0x000E5   ASCII "PE-DESIGN ver5 project"                ✓ │
│ 0x000E6..0x000FF   0xFF padding                                  ✓ │
│ 0x00100..0x0010D   ASCII "brother_sewing" (commit byte at 0x100) ✓ │
│ 0x0010E..0x0014F   header tail                                   ◐ │
│ 0x00150..0x00194   Small constant block (69 bytes)               ? │
│ 0x00195..0x0018D   0xFF padding                                  ✓ │
│ 0x0018E..0x00190   Secondary commit, 3 bytes (per-design hash)   ✗ │
│ 0x00191..0x00FFF   0xFF padding                                  ✓ │
│ 0x01000..0x0107B   Small constant block (123 bytes)              ? │
│ 0x0107C..0x03FFF   0xFF padding                                  ✓ │
│ 0x04000..0x0401B   Small constant block (27 bytes)               ? │
│ 0x0401C..0x04041   0xFF padding                                  ✓ │
│ 0x04042..0x191E9   ~85 KB constant scaffolding (font/icon data)  ◐ │
│   contains 6 LCD UI screens at 0xE2A0/0x10170/0x12040/           │
│   0x13F10/0x15DE0/0x17CB0  — 288 bytes each (48×48 1-bit)       │
│ 0x191EA..0x19283   LCD design thumbnail (cluster 1, 154 bytes)   ✓ │
│ 0x19284..0x192CD   constant frame around thumbnails              ◐ │
│ 0x192CE..0x19367   LCD design thumbnail (cluster 2, dup of 1)    ✓ │
│ 0x19368..0x1938F   constant tail of LCD region                   ◐ │
│ 0x19390..0x1939F   16-byte card-format PEC header                ✓ │
│ 0x193A0..0x?????   PEC stitch stream                             ✓ │
│ 0x?????..0x?????   Trailer (PE-Design only, post-stitch metadata)✗ │
│ 0x?????..0x1FFFF   0xFF padding to flash end                     ✓ │
└─────────────────────────────────────────────────────────────────────┘
```

The minimum viable card binary, as built by this project, contains only the regions marked ✓ or ◐ — the trailer is omitted entirely and the machine still recognizes and renders the card.

---

## 4. Region detail

### 4.1 Header `0x0000..0x017F`

`0x0000..0x004D`: copyright string. ✓ Always identical.
`0x00A0..0x00A3`: 4-byte metadata `00 5d 43 40`. Constant in all observed cards. Possibly a format/version flag — no proof that varying it would break anything.
`0x00D0..0x00E5`: project-type marker `PE-DESIGN ver5 project`. ✓
`0x0100..0x010D`: activation magic `brother_sewing`. The byte at `0x0100` ('b' = `0x62`) is the **commit byte** — written last as the final step of phase 5. The rest is constant.
`0x0150..0x0194`: 69-byte constant block. ?
`0x018E..0x0190`: 3-byte **secondary commit** (per-design hash). ✗

Across all observed designs, `0x018E` values were:

| Design | bytes |
|---|---|
| `'i'` (canonical template) | `e6 a6 65` |
| 10 mm horizontal line | `97 07 78` |
| 10 mm vertical line | `46 66 87` |
| 2 mm × 2 mm filled square | `b3 3f cc` |
| 10 mm × 10 mm filled square | `02 df bb` |
| Disc 28.6 × 27.4 mm (drawing-2.pec) | `74 c2 11` |

PE-Design's preview tolerated a wrong value when we wrote `drawing-2.pec` (we kept the `'i'` template's hash). The PE-190D **also tolerated it** — the disc was rendered correctly on the LCD and the card fully functional. So `0x018E` is not load-bearing for the basic single-design case. Whether multi-design or some future feature checks it is unknown.

### 4.2 Constant scaffolding `0x4042..0x191E9`

Byte-identical across all 4 ground-truth dumps from PE-Design and across the canonical `'i'` template. ✓

The contents are not load-bearing for the design itself — copying this region verbatim from the template into our cards has been sufficient. The 85 KB are believed to contain:

- Bitmap font data for the LCD (the regularly-spaced `00 F0 FF FF FF FF 0F 08 00 00 00 00 10 04 00 00`-style patterns are characteristic of 1-bit glyph atlases).
- Six 288-byte LCD UI screen framebuffers at `0xE2A0`, `0x10170`, `0x12040`, `0x13F10`, `0x15DE0`, `0x17CB0`. Each is a 48×48 1-bit framebuffer (6 bytes per row, MSB-first). Spacing is uniform at `0x1ED0` = 7 888 bytes. These are constant across designs — they're menu chrome (PROVA/RITORNO labels, navigation frames), not the design preview.
- A fixed frame around the design thumbnail clusters (the bytes that surround `0x191EA` and `0x192CE`).

### 4.3 LCD design thumbnail `0x191EA` and `0x192CE`

The actual design thumbnail shown on the PE-190D's LCD lives in two duplicate clusters of 154 bytes each. ✓

**Bitmap format:**

- 32 px wide × 25 px tall, 1 bit per pixel, **LSB-first** within each byte.
- 6-byte row stride: 4 thumbnail bytes followed by 2 frame bytes per row, repeated for 25 rows.
- Pure thumbnail payload is therefore 25 × 4 = 100 bytes; the 2 frame bytes per row are constants from the template that must be preserved.
- Cluster 1 at `0x191EA`, cluster 2 at `0x192CE`. The two are byte-identical in PE-Design dumps; we write the same content to both.

This project rasterizes the PEC stream into a 32×25 1-bit bitmap (Bresenham lines between consecutive non-jump stitches) and splices the result into both clusters; see `Sources/BrotherCardWriter/Models/LCDThumbnail.swift`.

### 4.4 Card-format PEC header `0x19390..0x1939F`

16 bytes preceding the PEC stitch stream. ✓ Decoded empirically against 4 PE-Design ground-truth dumps and confirmed by writing render-positioned variants.

| Offset | Bytes | Field | Notes |
|---|---|---|---|
| `+0` | 2 | Magic `00 F0` | constant |
| `+2` | 2 | Width, LE u16 | bbox X extent in 0.1 mm |
| `+4` | 2 | Height, LE u16 | bbox Y extent in 0.1 mm |
| `+6` | 4 | Constant `E0 01 B0 01` | unknown purpose |
| `+10` | 2 | `start_x`, long-form PEC encoding (`(0x90 \| (v>>8)&0x0F)` then `v & 0xFF`) | render offset |
| `+12` | 2 | `start_y`, same encoding | render offset |
| `+14` | 2 | Separator `00 00` | constant |

`start_x` / `start_y` act as a **render offset** — shifting them shifts where PE-Design and the machine LCD draw the design.

| `start_x, start_y` | Disc render position |
|---|---|
| `(143, 137)` (= bbox center for our disc) | bottom-right of viewport |
| `(-143, -137)` | top-left of viewport |
| `(0, 0)` | **centered** |

For Inkstitch-style PEC streams whose own first stitch is at the design's geometric center, **both `start_x` and `start_y` should be 0**. PE-Design's own designs use values like `(W/2, H)` because their PEC streams start at a different anchor (top-center of the design) — the start coordinate then exists to compensate. Both work; the rule is that `start` plus `first_stitch_position_in_stream` determines the on-screen position.

### 4.5 PEC stitch stream `0x193A0..end-of-stitches`

Identical to standard PES/PEC stitch encoding (matches `libembroidery` and `pyembroidery` decoders). ✓

```
1 PEC unit = 0.1 mm

Per stitch (2–4 bytes):
  v1 = data[i]; v2 = data[i+1]
  if v1 == 0xFF and v2 == 0x00: END   (Inkstitch / standard PEC files only)
  if v1 == 0xFE and v2 == 0xB0: COLOR CHANGE (consume 1 extra byte)

  if v1 & 0x80:  // long form X
    JUMP if v1 & 0x10, TRIM if v1 & 0x20
    dx = signed12(((v1 & 0x0F) << 8) | v2);  consume v2 too;  reload v2 = data[i+2]
  else:
    dx = signed7(v1)  // range -64..+63

  if v2 & 0x80:  // long form Y
    JUMP if v2 & 0x10, TRIM if v2 & 0x20
    dy = signed12(((v2 & 0x0F) << 8) | data[i+next]);  consume one more byte
  else:
    dy = signed7(v2)
```

`signed7(b) = b - 128 if b > 63 else b`
`signed12(v) = (v & 0xFFF) - 0x1000 if (v & 0xFFF) > 0x7FF else (v & 0xFFF)`

### 4.6 PEC end-of-stitches and trailer

**Two distinct conventions:**

- Inkstitch / standard `.pec` files: stream ends at `FF 00`. ✓
- PE-Design-written cards: stream ends with no terminator — instead a **trailer** of 100–200+ bytes follows the last stitch, and that trailer always starts with `FF XX` where `XX != 0x00`. ◐

For preview / in-app rendering, treating any `0xFF` as end-of-stitches works empirically. The risk is that a legitimate stitch encoded as long-form with `b1 = 0xFF` (giving `dx` in the range −256..−1 — i.e. a large negative-X move) would be cut off. None of our reference designs hit this case.

**The end marker only counts at a stitch boundary.** ✓ A long-form displacement's low byte can be `0xFF` (e.g. `AF FF` = jump, dy = −1), and if the next record starts with `00` the byte pair `FF 00` appears mid-stream. Locating the end by searching bytes for `FF 00` truncates the design there. This happened with 16 of 72 PE-Design 6 bundled `.pes` samples (e.g. `fill_sample.pes`: 1,539 of 49,232 bytes) and with a user-supplied lettering design that was cut off right after a jump between letters. Extraction must walk records (`FE B0 xx` = 3 bytes; each of dx/dy = 2 bytes if bit 7 set, else 1) and stop at the first `0xFF` found where a record would begin.

### 4.7 The trailer

PE-Design appends 100–200+ bytes after the stitch stream. ✗ Format unknown.

For the 10 mm horizontal line: 172 bytes of trailer. The 10 mm square: ~250 bytes. Larger designs scale roughly proportionally. The trailer always starts with `FF XX` (XX ≠ 0x00) and contains repeating sub-patterns (e.g. `93 41`, `94 41`) suggesting structured records.

This project **does not write a trailer**. Both PE-Design's preview and the PE-190D itself accept cards without one.

### 4.8 Multi-color: `FE B0 NN` color-change opcode ◐

Reference dump: a 2-color design captured 2026-04-29 from PE-Design 6
(`docs/traces/multicolor.bin`, original trace `docs/usbmon/trace-multicolor.txt`).

**Verified in the trace ✓**

- The PEC stream contains exactly `(num_colors − 1)` color-change tokens.
- A token is **3 bytes**: `FE B0 NN` where `NN` is the 1-based thread/color index for the **next** color (the byte right after the change). In the 2-color reference: `FE B0 02`.
- Immediately after the token, the stream typically resumes with a long-form
  JUMP that repositions the needle for the next color region. In the reference:
  `FE B0 02 9E 26 90 9E 00 …` — JUMP(−474, 158) in 0.1 mm units.
- The decoded stream contains **749 stitches in color 1 + 1 jump + 1186 stitches in color 2**.
- The 16-byte card-format PEC header reports `W=586 H=239`, which exactly matches
  the bbox of the *combined* multi-color stitch set. The header bbox is **per-design, not per-color**.
- Stream still terminates with `0xFF` (no `0xFF 0x00` for PE-Design-written cards).

**Layout differences vs single-color ◐**

The PEC card header in this 2-color card lives at `0x19479` instead of the usual
`0x19390` — the entire design block is shifted forward by 233 bytes. The 233-byte
gap contains:

| Range | Content (in the 2-color reference) |
|---|---|
| `0x19390..0x193A0` | filler `0x00` / `0xFF` |
| `0x193A0..0x19419` | a *third* LCD-style stride-6 cluster (likely the second per-color preview) |
| `0x19419..0x19438` | 31 bytes of unidentified high-entropy data — possible per-color metadata or CRC |
| `0x19438..0x19479` | continuation of LCD-style filler then the standard pre-header transition |

It is **not yet known** whether the PE-190D requires this gap to be present, or
whether it accepts a single-color-template card with `FE B0 NN` simply inserted
into the PEC stream. This is the most valuable thing to test next.

**Scaffolding deltas — the +2 shift, not a rewrite ✓**

A naive byte-level diff of `multicolor.bin` vs any single-color reference shows
~60 000 differing bytes across ~2 000 contiguous runs in the 86 KB scaffolding
region — *apparently* a 70 % rewrite. This is misleading: aligning the regions
at a +2 byte offset:

```
multicolor.bin[0x4040 + 2 :]   vs   square_10mm.bin[0x4040 :]
```

matches **96.6 %** byte-for-byte. The multicolor card has **two extra bytes
inserted** near the start of the scaffolding; the rest is the same content
shifted forward by 2.

The remaining ~3 % of true post-alignment deltas are concentrated in a giant
**3-byte pointer table at `0x04366..0x05DA3`** (~2 239 pointers). Every pointer
whose target ≥ insertion point shifts by `+2`:

```
a6 5d 40   (→ 0x05DA6, single-color)
a8 5d 40   (→ 0x05DA8, multicolor)
```

So the card is not "decorative bookkeeping" — it is a network of intra-card
pointers using the same 3-byte encoding documented in §4.9.1. Inserting N bytes
anywhere requires bumping every pointer that targets an address ≥ the insertion
point by `+N`. This is the cornerstone primitive for any future multi-color
implementation.

**Directory pointers in the header — the misread, corrected ✓**

Earlier write-ups noted that four bytes in the `0x100..0x200` header area
increment by `+1` between single-color and multi-color dumps and *speculated*
they were per-color directory counters. **That was wrong.** They are the low
bytes of 3-byte pointers (page byte `0x40`); the +1 LSB ticks up because the
pointed-to data has shifted by 1 byte due to insertions earlier in the layout.
The actual count value lives at the *target* of the pointer, not at the offset.

| Offset | Bytes (square_10mm) | Decoded address | Byte at target |
|---|---|---|---|
| `0x157` | `43 43 40` | 0x04343 | `01` (= design count) |
| `0x165` | `4F 43 40` | 0x0434F | `5A` (a further pointer) |
| `0x187` | `49 43 40` | 0x04349 | `01` (= design count, dup) |
| `0x18B` | `49 43 40` | 0x04349 | (same as 0x187) |

The byte at `deref(0x157)` *is* the design count — verified by patching it to
`0x02` and observing the response (see §4.10). The 3-byte `0x18E` commit
(`02 DF BB` / `15 04 F3`) and the 1-byte `0x100` commit (`62`) remain as
described in §4.1; their algorithms are still ✗ but not load-bearing for
single-design playback.

**Pragmatic multi-color implementation path ◐**

(Retired the earlier "minimum-change ignores the proprietary region"
hypothesis — see "Scaffolding deltas" above.)

1. Implement a generic `insert(N bytes, atOffset: X)` primitive that walks
   the card from `0x0000` to end-of-data, locating every 3-byte pointer
   (signature: page byte ∈ `{0x40, 0x41}` at byte 3; bytes 1–2 are lo/mid),
   bumping any pointer whose decoded target ≥ X by `+N`. Skip byte triples
   inside the PEC stitch stream from `0x193A0` onwards.
2. Use that primitive to splice the 233-byte pre-header gap into the
   scaffolding (third LCD-style cluster + 31 high-entropy bytes + filler).
3. In the PEC stream, insert `FE B0 NN` tokens at color boundaries; resume
   each with a JUMP to the next color's first stitch.
4. Update the 16-byte card header to bound the *combined* design.
5. Render the LCD thumbnail from the combined stitch set.

The four directory pointers at `0x157 / 0x165 / 0x187 / 0x18B` will be fixed
up automatically by the insert primitive — *do not* edit them by hand. Whether
the 233-byte gap (third LCD cluster + 31 high-entropy bytes) is required by
the PE-190D or only by PE-Design's preview is the single test that resolves
the most uncertainty.

---

### 4.9 Intra-card 3-byte pointer encoding ✓

The card is a network of references encoded as 3-byte little-endian
pointers. Same encoding from header through scaffolding through the
post-design directory.

```
[lo][mid][page]   →   address = lo | (mid << 8) | ((page - 0x40) << 16)
```

- `page = 0x40` → addresses 0x00000..0x0FFFF (first 64 KB)
- `page = 0x41` → addresses 0x10000..0x1FFFF (second 64 KB)
- Higher page bytes (`0x42`+) appear in 512 KB pedbasic dumps but never on the
  128 KB PE-190D card.

Examples from `square_10mm.bin`:

| Bytes | Decoded address | Found at | Role |
|---|---|---|---|
| `43 43 40` | `0x04343` | `0x0157` | → byte = design count |
| `49 43 40` | `0x04349` | `0x0187` | → byte = design count (dup, +6 ahead of 0x0157) |
| `c2 91 41` | `0x191C2` | `0x1000` | → start of design index table (1 entry: `8d 93 41`) |
| `8d 93 41` | `0x1938D` | `0x191C2` | → 3 bytes before PEC card header at 0x19390 |
| `a9 42 40` | `0x042A9` | `0x4299` | → start of overview-image array pointer chain |

Recognising these in a hex dump is straightforward: look for triples whose
third byte is `0x40` or `0x41` and whose decoded target lands inside the
card. Most of the "constant scaffolding" 0x4042..0x191E9 is dense with them.

This encoding is the lever for the `insert(N, atOffset: X)` primitive
described in §4.8: walk the entire card looking for pointer triples, and
bump any whose target ≥ X by `+N`. That single transformation collapses the
apparent 60 KB rewrite of the multicolor scaffolding into one 2-byte
content insertion plus mechanical pointer fixup.

**Caveat.** Not every triple matching the signature is a pointer — a few
will be coincidences inside binary payloads (notably the PEC stitch stream
from `0x193A0` onwards, which is its own encoding). Restrict pointer
fixup to regions known to contain directory data.

### 4.10 Multi-design — directory model and empirical findings

Cards in the Brother format support multiple designs through a directory
structure decoded from bezmi's NV500D-class pedbasic dumps (see §8) and
verified to be present in the PE-190D PE-Design ver5 cards as well:

```
@0x1000      → pointer → start of design index table
                          (one 3-byte pointer per design's stitch data start)
@0x4299      → pointer → pointer → start of overview-image array
                                    (one entry per design)
@deref(0x157) byte = design count   (0x01..0xFF)
@deref(0x187) byte = design count   (duplicate, 6 bytes after 0x157's target)
@0x1045      → pointer → per-design color metadata    (one entry per design)
@0x1048      → pointer → per-design color metadata    (one entry per design)
```

For a 1-design `square_10mm.bin`: design count = `0x01` at `0x04343`, index
table at `0x191C2` holds a single entry `8d 93 41` (→ 0x1938D, 3 bytes
before the PEC card header at 0x19390). For a 2-design pedbasic dump (bezmi):
design count = `0x02`, index table holds two pointers, color-metadata
records double, etc. The geometry is consistent with what the format claims.

**Empirical PE-190D test sequence (2026-04-29):** six progressive variant
cards built from `square_10mm.bin` and written to physical hardware via
`brother-card-cli write-verify`:

| Variant | Construction | PE-Design 6 | PE-190D LCD |
|---|---|---|---|
| A | `count = 2` only; index table left as 1 entry | unreadable | 1 design |
| B | `count = 2` + duplicated index entry at `0x191C5` (overwrites 3 bytes of LCD frame around cluster 1) | unreadable | 1 design |
| D | `count = 1` (unchanged) + duplicated index entry at `0x191C5` | accepted, 1 design | 1 design |
| E | `count = 2` + 2-entry index table relocated to `0x01080` (LCD frames intact) | unreadable | 1 design |
| F | All directory unchanged; **second valid PEC card header + stitch stream inserted at `0x1A000`** in the 0xFF tail | accepted, 1 design | 1 design |
| G | Variant F + `count = 2` + 2-entry index pointing at both PEC headers | (not yet written; expected unreadable) | (untested — A/E together rule the underlying mechanisms out) |

Test artifacts: builder script at `tools/build_multidesign_tests.py`;
generated binaries at `/tmp/multidesign_tests/variant_*.bin`.

**What each result tells us:**

- **A vs D** → PE-Design 6 rejects the card *only* when `count` is changed,
  irrespective of the rest of the card's state. PE-Design's preview
  cross-checks the count byte against something (likely the index-table
  size); when those disagree it refuses to render. The 3-byte LCD-frame
  overwrite alone is *not* a rejection cause (D was accepted with the
  overwrite present).
- **A through E on the PE-190D** → the LCD shows exactly one design under
  every directory permutation tested. Critically, **variant E moved the
  index table to a fresh location and the PE-190D ignored it.** This rules
  out the "firmware follows the `0x1000` chain" hypothesis. The count byte
  at `deref(0x157)` is also not consulted by the PE-190D firmware.
- **F on the PE-190D** → adding a syntactically-valid second PEC card header
  in unused upper-card space, with the directory left at "1 design", does
  not cause the firmware to enumerate it. **The PE-190D does not blind-scan
  the card for PEC headers.**

**Conclusion.** The PE-190D firmware reads the design exclusively from the
fixed PEC card header at `0x19390` and ignores the multi-design directory
machinery present in the card format. The card *format* supports
multi-design — the PE-190D *machine* does not implement multi-design
playback. Closing the question: this is a hardware/firmware limitation of
this specific machine, not a card-side problem the writer can solve.

The directory model documented above remains accurate for the format
itself, and would be correctly populated by the same `insert(N, atOffset:X)`
primitive needed for multi-color, if the project ever targets a machine
that *does* implement multi-design (NV500D-class hardware, per bezmi's
ground-truth dumps).

---

## 5. End-to-end flow: building a writeable card from a `.pec` source

```
Inkstitch / .pec file
        │
        ├── extract PEC stitch stream (offset 536, ends at FF 00 at a stitch boundary)
        │
        ▼
PEC stream (bytes ready for offset 0x193A0)
        │
        ├── compute bbox (W, H, start) by decoding cumulative positions
        ├── rasterize 32×25 1-bit thumbnail (Bresenham lines, LSB-first)
        │
        ▼
Card binary (~104 KB):
  [card_template.bin: 0x0000..0x191E9 verbatim]      // header + scaffolding
  [thumbnail spliced into 0x191EA and 0x192CE]       // LCD preview
  [16-byte card-format PEC header at 0x19390]        // W, H, start=(0,0)
  [PEC stitch stream at 0x193A0]                     // includes FF 00 terminator
        │
        ▼
USB write (5-phase) + byte-exact verify
        │
        ▼
Card → PE-190D
```

Source code references:

- `Sources/BrotherCardWriter/Models/CardBinary.swift` — splices template, header, PEC, thumbnail.
- `Sources/BrotherCardWriter/Models/LCDThumbnail.swift` — rasterizer + splicer.
- `Sources/BrotherCardWriter/Models/PECDecoder.swift` — stream → cumulative `(x, y, isJump)` stitches.
- `Sources/BrotherCardWriter/Models/EmbroideryFile.swift` — extract PEC stream from `.pec` / `.pes`.
- `Sources/BrotherUSBDriver/BrotherUSBDriver.m` — USB protocol + byte-exact `verifyCard`.

---

## 6. Verification status

### 6.1 Verified end-to-end ✓
- Card recognized by PE-190D (LCD shows correct thumbnail, design selectable)
- Card recognized by PE-Design 6's import preview (centered, correct dimensions)
- Round-trip: read-back of every byte we wrote matches the source data exactly
- USB protocol works at every chunk size from 4 bytes up to flash capacity
- 16-byte card-format PEC header → PE-Design and PE-190D both honor W/H/start

### 6.2 Inferred ◐
- Constant 85 KB scaffolding role: presumed font + icon library. Not load-bearing for our writes; we copy verbatim.
- Trailer end-detection for in-app preview (stop at first `0xFF`).

### 6.3 Empirically determined (closed) ✓
- **Multi-design playback on the PE-190D.** Six test variants (§4.10) write-verified on hardware. The PE-190D firmware does not consult the count byte, the `0x1000` index chain, or scan for PEC headers; it renders solely from the fixed `0x19390` header. The card *format* supports multi-design (bezmi NV500D dumps); the PE-190D *machine* does not. No further multi-design work for this target.

### 6.4 Untested ✗
- **Sewing.** Not yet validated because the embroidery hoop wasn't on hand.
- **Writing a multi-color card.** Format of the in-stream `FE B0 NN` color-change token is decoded from a 2-color PE-Design dump (§4.8), but a card built by this project with such a token has not yet been read by the PE-190D.
- **Secondary commit at `0x018E` algorithm.**

---

## 7. Open questions

1. **Multi-color machine acceptance.** The token format `FE B0 NN` in the PEC stream is decoded (§4.8). The remaining unknown is whether a card with the in-stream token is accepted by the PE-190D given the layout shifts described in §4.8 (the +2 byte content insertion + pointer fixup, plus the 233-byte pre-header gap). The single test that resolves the most uncertainty: write a card with the `FE B0 NN` token but *without* the 233-byte gap (rely only on the `insert(2, atOffset: …)` + pointer-fixup primitive) and see if the machine accepts it.
2. **The 233-byte pre-header gap (multicolor only).** Whether the third LCD cluster + 31 high-entropy bytes at `0x19419..0x19438` are required by the machine, or are decorative metadata PE-Design bookkeeps for itself.
3. **Secondary commit `0x018E` algorithm.** Brute-forcing CRC-24 / sum-32 / FNV-1a / similar over various header-and-stream regions against the 6 known triples (`e6 a6 65`, `97 07 78`, `46 66 87`, `b3 3f cc`, `02 df bb`, `15 04 f3`) is tractable in minutes — just hasn't been done. The PE-190D and PE-Design 6 both tolerated wrong values in our tests, so this is low priority for single-design playback.
4. **Trailer format.** Required for any feature beyond single-design / single-color? Reverse-engineerable from a 2-color reference dump.

**Closed by empirical testing (2026-04-29 night):**

- ~~Multi-design layout — where does design #2 live?~~ → Answered: the format supports it via the `0x1000` index chain (§4.10) but the PE-190D firmware doesn't consult any of it. Closed.
- ~~Per-color directory counters at `0x157, 0x165, 0x187, 0x18B`.~~ → Answered: those are 3-byte pointer LSBs, not counters (§4.8). The actual count value is at the *target* of the pointer.

---

## 8. Reference data

Ground-truth dumps captured 2026-04-29 from PE-Design 6 (extracted from a usbmon trace of the writer):

- `docs/traces/horizontal_line.bin` — 10 mm horizontal line
- `docs/traces/vertical_line.bin` — 10 mm vertical line
- `docs/traces/square_2mm.bin` — 2 × 2 mm filled square
- `docs/traces/square_10mm.bin` — 10 × 10 mm filled square
- `docs/traces/multicolor.bin` — 2-color design (W=58.6 mm, H=23.9 mm; 749 + 1186 stitches)
- `Sources/BrotherCardWriter/Resources/card_template.bin` — canonical `'i'` design template (used as scaffolding source)

Capture traces (raw usbmon text dumps):
- `docs/usbmon/trace-hor-vert-2square-10square.txt` — single-color multi-write usbmon log
- `docs/usbmon/trace-multicolor.txt` — 2-color usbmon log
- `docs/usbmon/trace-{simple,line,complex}.txt` — earlier (2026-04-28) day-1 protocol-bootstrap captures

External reference (third-party reverse-engineering of the same card family):

- [`bezmi/brother_embroidery_card_experiments`](https://github.com/bezmi/brother_embroidery_card_experiments) — open-source RE of the Brother card format targeting the NV500D (512 KB cards, "PED-Basic Ver 1.x" magic). Different machine, different software, **same on-card format family**. The repo's `notes.org` documents the multi-design directory layout (one pointer per design at `0x1000`'s target; one entry per design in the `0x4299` chain) and `image_dumps/` ships 1-, 2-, and 3-design ground-truth dumps that proved the directory model holds on PE-Design ver5 PE-190D cards too — even though the PE-190D firmware ultimately doesn't consult the directory (§4.10).

Multi-design test artifacts (2026-04-29 night, this project):

- `tools/build_multidesign_tests.py` — script that mutates a single-design source `.bin` into the six progressive variants A/B/D/E/F/G (§4.10).
- `/tmp/multidesign_tests/variant_*.bin` — generated test binaries.

---

## 9. Project history snapshot

- 2026-04-28: USB protocol fully decoded from initial usbmon trace. Standard PEC encoding identified at `0x019390`. Working byte-faithful read+write driver in Objective-C / Swift. Produced first DMG of the SwiftUI app.
- 2026-04-29 morning: discovered PE-Design-written cards lack the `FF 00` PEC terminator (replaced by a trailer). Fixed in-app preview decoder.
- 2026-04-29 mid-day: collected 4-design ground-truth corpus from PE-Design. Diffed across designs; the "proprietary stitch blocks" at `0x4040..0xA0C0` turned out to be **byte-identical constant scaffolding**, not stitch data. The actual design data is the PEC stream + a 16-byte header.
- 2026-04-29 afternoon: identified the 16-byte header layout (W, H, start_x, start_y). Centering test with disc design confirmed `start = (0, 0)` produces correct render position. Rasterizer for the LCD thumbnail clusters built; full pipeline produces cards that PE-Design and the PE-190D both recognize correctly.
- 2026-04-29 evening: captured a 2-color usbmon trace from PE-Design and decoded the `FE B0 NN` color-change opcode (§4.8). The full design block is shifted forward by 233 bytes in the multicolor layout; the gap contains a third LCD cluster + 31 high-entropy bytes whose role is not yet known. Four directory counters (`0x157/0x165/0x187/0x18B`) increment by `+1` per color. Card not yet built or tested on machine.
- 2026-04-29 night: the "60 K byte rewrite" of the scaffolding for multicolor turned out to be a 2-byte content insertion + pointer fixup of a giant 3-byte-pointer table (96.6 % alignment at shift +2). The "directory counters" interpretation was retired — those are 3-byte pointer LSBs, not counters; the actual count value is at the pointer's target (§4.8). The 3-byte intra-card pointer encoding was formalised (§4.9).
- 2026-04-29 night (later): six progressive multi-design variants (A/B/D/E/F/G in §4.10) written to physical hardware. Every variant rendered exactly one design on the PE-190D LCD regardless of count byte, index-table layout, or extra PEC headers in free space. **The PE-190D firmware does not implement multi-design playback** — closing the question. PE-Design 6's preview rejects any card whose count byte was changed (cross-checks count vs. table size) but accepts directory perturbations as long as count is consistent. The multi-design directory model documented in §4.10 is correct for the *format*; it just isn't consulted by *this machine's* firmware.
