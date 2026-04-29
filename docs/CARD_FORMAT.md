# Brother PE-190D Card — Format & Protocol Reference

Comprehensive technical reference for the Brother PE-190D embroidery machine's flash-card format and the USB protocol of the matching card writer.

**Status as of 2026-04-29:** single-color single-design pipeline verified end-to-end. Cards built by this project are recognized by both PE-Design 6's import preview and the PE-190D's on-machine LCD; the LCD displays a faithful design thumbnail. Multi-color reverse-engineering ◐ in progress (one ground-truth 2-color trace decoded; on-machine verification pending).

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

**Counter increments in the constant scaffolding ◐**

The "constant" 0x4042..0x191E9 region — byte-identical across all four single-color
reference cards — has *thousands* of bytes that differ in the multicolor card.
The dominant byte-level deltas are `+2`, `+1`, `±64` and `±16`, applied at
regular strides. Examples at `0x4040`:

```
sq:  ff ff 45 40 40 48 40 40 02 04 00 00 66 43 40 a6 40 40 86 41 40 06 46 40 …
mc:  ff ff 45 40 40 48 40 40 02 04 00 00 68 43 40 a6 40 40 86 41 40 08 46 40 …
                                          ^^                          ^^
                                          +2                          +2
```

These look like address/length pairs in some packed encoding where the per-record
counts increment by `+1` per color used. The exact format is **not decoded**, and
again it is unknown whether the machine actually reads from this region or if it
is decorative / cached metadata that the writer just keeps in sync.

**Directory counters ◐**

In the early header area (`0x100..0x200`), four single-byte counters increment
by exactly `+1` between single- and multi-color reference dumps:

| Offset | Single-color value | Multicolor value |
|---|---|---|
| `0x157` | `43` | `44` |
| `0x165` | `4F` | `50` |
| `0x187` | `49` | `4A` |
| `0x18B` | `49` | `4A` |

These appear to track total color count or something proportional to it. The 3-byte
`0x18E` commit (`02 DF BB` / `15 04 F3`) and the 1-byte `0x100` commit (`62`) are
also recomputed per-card; the algorithm remains untested ✗.

**Implementation path (pragmatic) ◐**

The minimum-change hypothesis worth testing first:

1. Take the existing single-color template verbatim (do **not** touch the
   `0x4040..0x18000` proprietary scaffolding).
2. In the PEC stream, insert `FE B0 NN` tokens at color boundaries; resume with a
   JUMP to the next color's first stitch.
3. Update the 16-byte card header to bound the *combined* design (W, H over all
   stitches; start = (0,0) as today).
4. Render the LCD thumbnail from the combined stitch set.
5. Optionally also bump the four directory counters by `(num_colors − 1)`.

If the PE-190D accepts that, the gap and the proprietary-region byte-deltas are
decorative for this machine. If it rejects the card, the gap content (especially
the high-entropy bytes at `0x19419..0x19438`) is likely required and we'll need a
larger reverse-engineering pass.

---

## 5. End-to-end flow: building a writeable card from a `.pec` source

```
Inkstitch / .pec file
        │
        ├── extract PEC stitch stream (offset 536, ends at FF 00)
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

### 6.3 Untested ✗
- **Sewing.** Not yet validated because the embroidery hoop wasn't on hand.
- **Writing a multi-color card.** Format of the in-stream `FE B0 NN` color-change token is decoded from a 2-color PE-Design dump (§4.8), but a card built by this project with such a token has not yet been read by the PE-190D.
- **Multi-design cards.** PE-Design 6 appears to overwrite the entire card on each export; the PE-190D is documented to support multi-design but we have no ground-truth dump with more than one design.
- **Secondary commit at `0x018E` algorithm.**

---

## 7. Open questions

1. **Multi-design layout.** Where does design #2 live on the card? Are designs indexed via a table somewhere in the constant scaffolding, or are they just stacked?
2. **Multi-color machine acceptance.** The token format `FE B0 NN` in the PEC stream is now known (§4.8) but it has not been verified that a card written by this project with such a token is accepted by the PE-190D. The minimum-change hypothesis — keep the single-color scaffolding template, only edit the PEC stream + header + thumbnail — is the obvious first test.
3. **The 233-byte pre-header gap (multicolor only).** Whether the third LCD cluster + 31 high-entropy bytes at `0x19419..0x19438` are required by the machine, or are decorative metadata PE-Design bookkeeps for itself. Test by writing a card without them.
4. **Per-color directory counters at `0x157, 0x165, 0x187, 0x18B`.** They increment by `+1` per color used; whether the machine reads them or if they're a write-time bookkeeping field is untested.
5. **Secondary commit `0x018E` algorithm.** Brute-forcing CRC-24 / sum-32 / FNV-1a / similar over various header-and-stream regions against the 6 known triples (`e6 a6 65`, `97 07 78`, `46 66 87`, `b3 3f cc`, `02 df bb`, `15 04 f3`) is tractable in minutes.
6. **Trailer format.** Required for any feature beyond single-design / single-color? Reverse-engineerable from a 2-color or 2-design reference dump.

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

---

## 9. Project history snapshot

- 2026-04-28: USB protocol fully decoded from initial usbmon trace. Standard PEC encoding identified at `0x019390`. Working byte-faithful read+write driver in Objective-C / Swift. Produced first DMG of the SwiftUI app.
- 2026-04-29 morning: discovered PE-Design-written cards lack the `FF 00` PEC terminator (replaced by a trailer). Fixed in-app preview decoder.
- 2026-04-29 mid-day: collected 4-design ground-truth corpus from PE-Design. Diffed across designs; the "proprietary stitch blocks" at `0x4040..0xA0C0` turned out to be **byte-identical constant scaffolding**, not stitch data. The actual design data is the PEC stream + a 16-byte header.
- 2026-04-29 afternoon: identified the 16-byte header layout (W, H, start_x, start_y). Centering test with disc design confirmed `start = (0, 0)` produces correct render position. Rasterizer for the LCD thumbnail clusters built; full pipeline produces cards that PE-Design and the PE-190D both recognize correctly.
- 2026-04-29 evening: captured a 2-color usbmon trace from PE-Design and decoded the `FE B0 NN` color-change opcode (§4.8). The full design block is shifted forward by 233 bytes in the multicolor layout; the gap contains a third LCD cluster + 31 high-entropy bytes whose role is not yet known. Four directory counters (`0x157/0x165/0x187/0x18B`) increment by `+1` per color. Card not yet built or tested on machine.
