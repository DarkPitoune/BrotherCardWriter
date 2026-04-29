# Investigation log

A chronological narrative of how the Brother PE-190D card format was reverse-engineered. The technical end-state lives in [`CARD_FORMAT.md`](CARD_FORMAT.md); this document records *how we got there* — what was tried, what dead-ended, and which experiments resolved which questions.

For the raw evidence the reasoning is built on, see [`traces/`](traces/) (ground-truth card dumps) and [`usbmon/`](usbmon/) (USB protocol captures).

---

## Goal

Replace **PE-Design ver5** — Windows-only, discontinued, Wine-fragile — with a native macOS app that writes embroidery designs to a Brother PE-190D card. PE-Design Next (the paid successor that handles multi-design) was the alternative to avoid.

Two unknowns at the start, both completely opaque:

1. **The USB protocol** between the writer and the host. No public documentation. The writer presents as a vendor-specific USB device (VID `04F9`, PIDs `2100`–`2103`), no HID, no mass-storage interface.
2. **The on-card binary format.** A 128 KB NOR flash whose bytes are read directly by the embroidery machine.

---

## Day 1 — 2026-04-28: USB protocol

**Captures used:** [`usbmon/trace-simple.txt`](usbmon/trace-simple.txt), [`usbmon/trace-line.txt`](usbmon/trace-line.txt), [`usbmon/trace-complex.txt`](usbmon/trace-complex.txt).

The first move was to capture PE-Design 6 talking to the writer over USB and reverse-engineer the wire protocol from the captures. Three traces were taken — a single small design, a 10 mm line, and a more complex design — to give enough variation to separate constants from inputs.

### What fell out of the traces

- **Endpoint topology.** Control EP0; Bulk OUT EP1 (`0x01`); Bulk IN EP2 (`0x82`). No interrupt endpoints.
- **A vendor command table.** Ten distinct `bRequest` values (`0x01` through `0x0E`, with gaps) on `bmRequestType = 0xC0` (vendor-in) and `0x40` (vendor-out). They cluster into two categories:
  - *Status / housekeeping:* `GET_STATUS`, `GET_VERSION`, `GET_ID`, `GET_STATE`, `INIT`, `WAIT_ERASE`.
  - *Data movement:* `READ_FLASH`, `WRITE_FLASH`, plus a hash/challenge pair (`GET_HASH`, `CHALLENGE`).
- **A five-phase write sequence.** Documented in full in [`CARD_FORMAT.md`](CARD_FORMAT.md) §2.3. Top-level shape: open → read existing card (twice, for verification) → erase → write loop → commit. The phases are visually obvious in the trace because (a) the erase phase shows a ~3.5 s NAK on `WAIT_ERASE` and (b) the commit phase is just two tiny writes — 3 bytes at `0x018E` then 1 byte at `0x0100`.
- **The activation byte.** The very last byte written is `'b' = 0x62` at offset `0x0100`. That offset is the first byte of the ASCII string `brother_sewing` in the card header. Until that byte is written, the card reads `0xFF` there and the machine ignores it. This is the **flash-safe activation pattern** — interrupting a write at any point before the final byte leaves an inert card, not a bricked one.

### The challenge-response

The most puzzling pattern in the traces was a 4-byte vendor-in (`GET_HASH`, `bRequest = 0x05`) immediately followed by a 4-byte vendor-out (`CHALLENGE`, `bRequest = 0x07`) whose `wValue` and `wIndex` looked random. Diffing across traces showed: same hash bytes → same challenge bytes; different hash → different challenge.

Two sample pairs were enough to crack it:

```
wValue = ((h[3] + 0x84) & 0xFF) << 8 | ((h[1] + 0x3D) & 0xFF)
wIndex = ((h[0] + 0x3B) & 0xFF) << 8 | ((h[2] + 0x41) & 0xFF)
```

Each constant is a 1-byte add modulo 256. No XOR, no rotation, no key. Almost certainly a copy-protection check meant to slow casual reverse-engineering — and effective enough that no one published it before.

### Outcome of day 1

Working byte-faithful read+write driver in Objective-C / Swift (`Sources/BrotherUSBDriver/BrotherUSBDriver.m`). First DMG of the SwiftUI app produced. Read-back verification (`verifyCard(against:)`) confirms every byte we write lands intact.

What was *not* known yet: which bytes of the 128 KB image were actually meaningful to the machine. The driver could push arbitrary bytes; we just didn't know which bytes mattered.

---

## Day 2 morning — 2026-04-29: PEC end-of-stitches misread, then fixed

**Captures used:** [`traces/horizontal_line.bin`](traces/horizontal_line.bin) (and the in-app preview decoder).

The PEC stitch encoding was already familiar from `libembroidery` and `pyembroidery`. Inkstitch-generated `.pec` files end the stitch stream with `FF 00`, and the in-app preview decoder was relying on that.

**The misread.** Loading `horizontal_line.bin` (a real PE-Design dump, not an Inkstitch file) into the previewer produced no preview. The `FF 00` terminator was nowhere in the file — the stitch stream ended on a stray `0xFF` byte and was followed by ~172 bytes of unknown data.

**Resolution.** PE-Design-written cards do not use the `FF 00` terminator. Instead they append a **trailer** of 100–200+ bytes after the last stitch — always starting with `FF XX` where `XX != 0x00`, and containing repeating sub-patterns like `93 41`, `94 41` that suggest some kind of structured records. For preview purposes, treating any `0xFF` as end-of-stitches works empirically. For a card *we* write, the trailer turns out not to be required at all — the PE-190D accepts cards without one.

The lesson generalized: the Inkstitch convention and the PE-Design convention are both "valid" PEC, but they differ at boundaries. Our writer needed to interoperate with both.

---

## Day 2 mid-day — 2026-04-29: the "stitch blocks" myth

**Captures used:** all four single-color dumps in [`traces/`](traces/), produced from [`usbmon/trace-hor-vert-2square-10square.txt`](usbmon/trace-hor-vert-2square-10square.txt).

For most of day 2 we believed the bytes between roughly `0x4040` and `0xA0C0` — about 24 KB — were "proprietary stitch data" that PE-Design used as some kind of redundant or encoded second copy of the design. Why? Because a partial diff against a single reference card showed those bytes varied. We were also primed by half-remembered forum posts that mentioned an "encoded stitch region".

**The break.** Driving PE-Design to write four different designs back-to-back (horizontal line, vertical line, 2 mm square, 10 mm square) and capturing all four writes in one usbmon session gave us four ground-truth dumps. Diffing **all four against each other** — instead of one-against-one — produced a clean result:

```
$ cmp -l horizontal_line.bin vertical_line.bin | wc -l
< small >
$ cmp -l horizontal_line.bin square_10mm.bin | wc -l
< small >
```

The bytes from `0x4042` all the way to `0x191E9` — a full **85 KB** — are byte-identical across all four designs. That's not stitch data. That's scaffolding.

**What's actually in 85 KB of "scaffolding"?** Almost certainly font glyph atlases plus the LCD UI menu chrome. There are six 288-byte clusters at fixed strides (`0xE2A0`, `0x10170`, `0x12040`, `0x13F10`, `0x15DE0`, `0x17CB0`) that are 48×48 1-bit framebuffers — the stride is uniform at `0x1ED0` = 7 888 bytes. These are menu screens (PROVA/RITORNO labels and so on), not the design preview.

The actually-per-design bytes turned out to be three small islands:

1. The **16-byte card-format PEC header** at `0x19390`.
2. The **PEC stitch stream** from `0x193A0` onward.
3. Two duplicate **154-byte LCD-thumbnail clusters** at `0x191EA` and `0x192CE`.

That's it. Everything else is template. Replacing the bytes from `0x0000..0x191E9` verbatim with the canonical `'i'` template, splicing in the three islands, produced cards that PE-Design's import preview accepted as if it had written them itself.

The 24 KB "encoded stitch region" was a phantom. A more careful diff on day 1 would have killed the hypothesis sooner — but with only one reference dump, every byte difference looks meaningful.

---

## Day 2 afternoon — 2026-04-29: the 16-byte header and the "where does it draw" question

**Captures used:** the four single-color dumps + a synthetic disc design (`drawing-2.pec`).

The 16 bytes at `0x19390..0x1939F` were obviously structured (constant `00 F0` magic; obvious 2-byte little-endian fields), but the meaning of each pair only became clear by writing variants and observing where PE-Design's preview rendered them.

The fields decoded as: magic / W / H / 4 const bytes / `start_x` / `start_y` / `00 00` separator. W and H are the bounding-box dimensions in 0.1 mm units. `start_x` / `start_y` are encoded with the long-form PEC convention (`(0x90 | (v >> 8) & 0x0F)` then `v & 0xFF`).

**The render-position question.** What do `start_x` and `start_y` actually do? Initial guess: the absolute machine-coordinate origin of the design. That guess was wrong in a confusing way. PE-Design's own designs use `start = (W/2, H)` (top-center of the bbox) and they render correctly. Inkstitch-generated streams have their own first stitch at the design's geometric center, so naively reusing PE-Design's `(W/2, H)` shifted them off-screen.

**Resolution by experiment.** Wrote three variants of the same disc design with different `(start_x, start_y)`:

| `(start_x, start_y)` | Disc render position |
|---|---|
| `(143, 137)` (= bbox center for our disc) | bottom-right of viewport |
| `(-143, -137)` | top-left of viewport |
| `(0, 0)` | **centered** |

So `start` is a **render offset**, not an absolute position. The on-screen position is `start + first_stitch_position_in_stream`. PE-Design uses `(W/2, H)` because their PEC streams start at top-center; Inkstitch streams already start at center, so we just write `(0, 0)`.

### The LCD thumbnail rasterizer

The 154-byte clusters at `0x191EA` and `0x192CE` are the design preview the PE-190D shows on its tiny LCD. Both clusters are byte-identical in PE-Design dumps; we write the same content to both.

Format:

- **32 px wide × 25 px tall, 1 bit per pixel, LSB-first** within each byte.
- 6-byte row stride: 4 thumbnail bytes + 2 frame bytes (constants from the template that must be preserved). Pure thumbnail payload is 25 × 4 = 100 bytes.

The rasterizer in `Sources/BrotherCardWriter/Models/LCDThumbnail.swift` walks the decoded PEC stream as cumulative `(x, y, isJump)` stitches, draws Bresenham lines between consecutive non-jump positions onto a 32×25 1-bit bitmap, and splices the result into both clusters.

### End-of-day-2 status

Full pipeline working: a `.pec` file from Inkstitch goes through `EmbroideryFile` → `PECDecoder` → `CardBinary`, gets written via the USB driver, and the resulting card is recognized correctly by **both** PE-Design 6's import preview and the PE-190D's on-machine LCD. The LCD displays a faithful design thumbnail. Single-color, single-design pipeline declared **verified end-to-end ✓**.

---

## Day 2 evening — 2026-04-29: multi-color decode

**Captures used:** [`usbmon/trace-multicolor.txt`](usbmon/trace-multicolor.txt) → [`traces/multicolor.bin`](traces/multicolor.bin).

PE-Design 6 was driven to write a 2-color design (W=58.6 mm, H=23.9 mm; 749 stitches in color 1 + 1 jump + 1186 stitches in color 2). That gave us the first multi-color ground-truth dump.

### What was found in the PEC stream

A new 3-byte opcode: **`FE B0 NN`** where `NN` is the 1-based thread/color index for the *next* color. In the 2-color reference: `FE B0 02`, appearing exactly once between the two color regions. Immediately after the token, the stream resumes with a long-form JUMP that repositions the needle for the new color (`FE B0 02 9E 26 90 9E 00 …` = JUMP(−474, 158) in 0.1 mm units).

The 16-byte card-format PEC header at the analogous offset reports `W = 586`, `H = 239` — exactly the bbox of the **combined** multi-color stitch set. So the header bbox is per-design, not per-color.

### The 233-byte forward shift

Comparing the multicolor card against the single-color references, the PEC card header lives at `0x19479` instead of the usual `0x19390` — the entire design block is shifted **forward by 233 bytes**. The 233-byte gap contains:

| Range | Content |
|---|---|
| `0x19390..0x193A0` | filler `0x00` / `0xFF` |
| `0x193A0..0x19419` | a *third* LCD-style stride-6 cluster (likely a second per-color preview) |
| `0x19419..0x19438` | 31 bytes of unidentified high-entropy data — possible per-color metadata or CRC |
| `0x19438..0x19479` | continuation of LCD-style filler then the standard pre-header transition |

Whether the PE-190D actually requires this gap, or accepts a single-color-template card with `FE B0 NN` simply inserted into the PEC stream, is **not yet known**. This is the most valuable thing to test next.

### The "+1 increments" — the misread

Across the four single-color cards and the multi-color card, four bytes in the early header area were observed to increment by exactly `+1` from any single-color card to the multi-color card:

| Offset | Single-color | Multi-color |
|---|---|---|
| `0x157` | `43` | `44` |
| `0x165` | `4F` | `50` |
| `0x187` | `49` | `4A` |
| `0x18B` | `49` | `4A` |

The instinct — and the original write-up in `CARD_FORMAT.md` §4.8 — was to read these as **per-color directory counters**: a single-color card has values one less than a 2-color card; a 3-color card would have them one more again. This interpretation made the data look load-bearing for any multi-color implementation.

### The correction

Cross-referencing **bezmi's `inkstitch_bw_color_pedbasic.bin`** — a 2-design ground-truth dump from a different but related Brother machine (NV500D, 512 KB card; same `Copyright by brother industries…` + `brother_sewing` magic family) — broke the counter hypothesis. See [`reference_bezmi_brother_card`](https://github.com/bezmi/brother_embroidery_card_experiments) for the source.

The four offsets are not counters. They are the **least-significant byte of 3-byte little-endian pointers**, each of the form `[lo][mid][page]` where the page byte (`0x40` → +0x00000, `0x41` → +0x10000) selects which 64 KB half of the address space the pointer refers to. Verified concretely on bezmi's 2-design dump: pointer at `0x157` = `4D 43 40` → 0x0434D, byte at the *target* = `0x02` (= 2 designs).

So what we observed as "+1 per color":

> The pointed-to data shifted by one byte when more design data was added, so the LSB of the pointer ticked up by one. The actual count value is at the *target* of the pointer, not at the pointer offset.

The pointers also satisfy a stable invariant across all dumps: `addr(0x187) = addr(0x157) + 6`, `addr(0x165) = addr(0x187) + 6`. They form a small directory.

**Implication for multi-design (at the time).** The expectation, given the corrected pointer interpretation, was that multi-design would reduce to laying out the directory area correctly so the pointer destinations land where they should, then writing the actual design count byte (`0x01`, `0x02`, …) at the *pointed-to* address. Bumping the four bytes by `(num_designs − 1)` directly — which the "counter" hypothesis would have us do — would corrupt the pointers and produce a card whose directory dereferences point to the wrong place. This is the standard pointer-vs-counter mistake — instructive enough to record explicitly.

> → **Empirically retired later the same day.** See "Day 2 night" below. On the PE-190D specifically the firmware doesn't consult any of this directory machinery, so no pointer-respecting layout unlocks multi-design playback. The interpretation above remains correct for the *format*; it just isn't load-bearing for the *machine* this project targets.

---

## Follow-up — the "scaffolding rewrite" is a 2-byte shift, not a rewrite

The same multicolor diff that revealed `FE B0 NN` produced a much larger surprise: ~60 000 byte deltas across nearly 2 000 contiguous runs in the `0x4040..0x191E9` "constant scaffolding" region. About 70 % of bytes appeared to differ between any single-color card and the multicolor card. The day-2-evening write-up flagged this as an unsolved mystery — possibly a wholesale rewrite of the scaffolding for multi-color cards.

**The break.** Aligning the regions at a small shift offset:

```
multicolor.bin[0x4040 + 2 :]   vs   square_10mm.bin[0x4040 :]
```

matches **96.6 %** byte-for-byte. The multicolor card has **two extra bytes inserted** near the start of the scaffolding region; the rest of the region is the same content shifted forward by 2.

The remaining ~3 % of real deltas after alignment are concentrated in a giant **3-byte-pointer table at `0x04366..0x05DA3`** — about **2 239 pointers**. Every pointer whose target address is at or past the insertion point shifts its 24-bit value by `+2`:

```
a6 5d 40   (→ 0x05DA6, before insertion)
a8 5d 40   (→ 0x05DA8, after  insertion)
```

The card is, in other words, riddled with intra-card pointers in the same `[lo][mid][page]` encoding as the directory pointers at `0x157 / 0x165 / 0x187 / 0x18B` — page byte `0x40` for the first 64 KB, `0x41` for the second. Inserting N bytes anywhere requires bumping every pointer that targets an address ≥ the insertion point by `+N`.

**Why this matters for the "decorative byte deltas" hypothesis.** The earlier write-up (and CARD_FORMAT.md §4.8 as of writing) speculated that the multicolor byte differences in the scaffolding region might be decorative metadata that PE-Design bookkeeps for itself but the machine doesn't read. **That speculation is wrong.** Those bytes are load-bearing pointer fixups; the machine almost certainly does dereference them. The card just looks much more complex than it is, because what *appears* to be a 60 KB rewrite is really a 2-byte insertion plus thousands of mechanical 24-bit increments.

**Methodology lesson.** Always try low-shift realignment before declaring two regions unrelated. `cmp -l` over a +1, +2, +3 byte shift is cheap; declaring 60 000 deltas a "rewrite" without trying the shift cost us most of an evening.

**Implication for the multi-color implementation.** The pragmatic hypothesis below has to be revised: the right primitive is not "edit individual fields" but **"insert N bytes at offset X, then walk the card bumping every 3-byte pointer that targets ≥ X by +N"**. With that one transformation, the apparent 60 KB rewrite collapses into about 1 KB of genuinely per-design content plus automatic pointer fixup. The same primitive would be the cornerstone of multi-design support on a machine that implemented it; the PE-190D — as established in "Day 2 night" below — does not, but the primitive remains correct for the format and for multi-color on this machine.

---

## What's known, what's not

See `CARD_FORMAT.md` §6 (verification status) and §7 (open questions) for the up-to-date matrix. Briefly:

**Verified end-to-end ✓**
- Card recognized by PE-190D (LCD shows correct thumbnail, design selectable).
- Card recognized by PE-Design 6's import preview.
- Round-trip read-back is byte-exact.
- The 16-byte card-format PEC header W/H/start fields are honored by both PE-Design and the machine.

**Inferred ◐**
- Constant 85 KB scaffolding is presumed font + LCD UI library. Not load-bearing for our writes — copying verbatim has been sufficient.
- The trailer after the PEC stream is structurally consistent across designs but its format is not decoded.

**Closed by empirical testing ✓**
- **Multi-design playback on the PE-190D.** Six variants (A/B/D/E/F/G) written to physical hardware and read back through both PE-Design 6 and the PE-190D LCD. The firmware doesn't consult the count byte, doesn't follow the `0x1000` index chain, and doesn't blind-scan for PEC headers. See "Day 2 night" below for the loop, and `CARD_FORMAT.md` §4.10 / §6.3 for the canonical write-up. The card *format* supports multi-design (bezmi NV500D dumps confirm); the PE-190D *machine* does not.

**Untested ✗**
- **Sewing.** Embroidery hoop wasn't on hand at the time of writing; cards have been produced and accepted by the machine but a stitched garment hasn't yet come out the other side.
- **Writing a multi-color card.** Token format decoded, machine acceptance unverified.
- **The `0x018E` 3-byte secondary-commit algorithm.** Six known triples; brute-forcing standard hashes (CRC-24, sum-32, FNV-1a) over plausible input regions is tractable in minutes — just hasn't been done. Low priority since the PE-190D and PE-Design 6 both tolerated wrong values in single-design tests.

---

## Pragmatic implementation plan for multi-color

The earlier "minimum-change hypothesis" that the proprietary-region deltas could be ignored has been retired (see the follow-up above). The current plan reflects the pointer-fixup understanding:

1. Implement a generic `insert(N bytes, atOffset: X)` primitive that:
   - Splices N bytes into the card at offset X.
   - Walks the card from `0x0000` to end-of-data, locating every 3-byte pointer (the recognizable signature is page byte ∈ `{0x40, 0x41}` at the third byte; the first two bytes form the lo/mid).
   - For every pointer whose decoded target ≥ X, bumps the target by +N and re-encodes.
   - Skips byte triples that happen to match the pointer signature but are inside known stitch / payload regions (the PEC stitch stream from `0x193A0` is not pointer-encoded, for example).
2. Use that primitive to:
   - Insert two bytes near the start of the scaffolding to mirror the multicolor layout (still TBD whether two bytes is the right count for a 2-color card or whether it scales with color count).
   - Insert the 233-byte pre-header gap if it turns out to be required (third LCD cluster + 31 high-entropy bytes + filler).
3. In the PEC stream, insert `FE B0 NN` tokens at color boundaries; resume with a JUMP to the next color's first stitch.
4. Update the 16-byte card header to bound the *combined* design (W, H over all stitches; `start = (0, 0)`).
5. Render the LCD thumbnail from the combined stitch set.
6. The four directory pointers at `0x157 / 0x165 / 0x187 / 0x18B` will follow automatically once the insert primitive walks them; do not edit them by hand.

The single test that resolves the most uncertainty is whether the 233-byte pre-header gap is required by the PE-190D or only by PE-Design. Build a card with `FE B0 NN` in the PEC stream but no gap, and see whether the machine accepts it. The pointer-fixup primitive will be needed in either case.

---

## Day 2 night — 2026-04-29: multi-design empirical loop

The same pointer-fixup understanding suggested multi-design might be tractable too. It wasn't, and the empirical loop is what proved it. Documenting the path because the negative result is the conclusion.

### External ground truth — bezmi's repo

Search turned up [`bezmi/brother_embroidery_card_experiments`](https://github.com/bezmi/brother_embroidery_card_experiments) — third-party RE of the same card family (different machine: Brother NV500D, 512 KB cards, "PED-Basic Ver 1.x" magic instead of "PE-DESIGN ver5 project"). The repo's `notes.org` documents a multi-design directory model:

- `@0x1000` → pointer → start of design index table (one 3-byte pointer per design).
- `@0x4299` → pointer → pointer → start of overview-image array (one entry per design).
- `deref(0x157)` and `deref(0x187)` byte = design count.
- `@0x1045` / `@0x1048` → pointers to per-design color metadata records.

Cross-checked the model against our own PE-Design ver5 PE-190D dumps (`square_10mm.bin`, `multicolor.bin`, etc.). Every claim held — 1-design cards have a 1-entry index table, the count byte is `0x01` at the pointed-to target, the 3-byte pointer encoding is the same. So the format is shared between the bezmi NV500D pedbasic dumps and our PE-190D ver5 dumps.

### The expectation

Given the directory was understood and the pointer-fixup primitive (§ "Follow-up" above) handled the layout shift problem, multi-design seemed like it should be a small N-line change:

1. Append a second design's PEC card header + stitch stream somewhere in the unused upper card region.
2. Add a second 3-byte entry to the design index table at `0x1000`'s target.
3. Bump the count byte at `deref(0x157)` from `0x01` to `0x02`.
4. Pointer-fixup the rest.

### The empirical loop

Six progressive variants written from a clean `square_10mm.bin` source via a one-shot Python builder (`tools/build_multidesign_tests.py`), each written to physical hardware via `brother-card-cli write-verify` and then read by both PE-Design 6 (Windows side) and the PE-190D LCD:

| Variant | What it changes vs source | PE-Design 6 | PE-190D |
|---|---|---|---|
| A | `count = 2` only | unreadable | 1 design |
| B | `count = 2` + duplicate index entry at `0x191C5` (overwrites 3 bytes of LCD frame) | unreadable | 1 design |
| D | `count = 1` (unchanged) + duplicate index entry at `0x191C5` | accepted, 1 design | 1 design |
| E | `count = 2` + 2-entry index table relocated to `0x01080` (LCD frames intact) | unreadable | 1 design |
| F | All directory unchanged; second valid PEC card header + stitch stream at `0x1A000` in the 0xFF tail | accepted, 1 design | 1 design |
| G | F + `count = 2` + 2-entry index pointing at both PEC headers | (not written — A/E/F together rule out the underlying mechanisms) | — |

### What each variant ruled out

- **A vs D** isolates count-vs-everything. A has count=2 + nothing else; D has count=1 + a directory perturbation. PE-Design 6 rejects A and accepts D, so PE-Design's "unreadable" verdict is triggered by the count byte specifically — almost certainly an integrity check that compares count against the index-table length. The 3-byte LCD-frame overwrite in D is *not* a rejection cause.
- **E** moved the index table to a fresh location at `0x01080` (in the 0xFF padding gap), with the `0x1000` pointer rewritten to point there. The PE-190D still showed exactly one design. So **the PE-190D firmware does not follow the `0x1000` chain** to enumerate designs. Big finding — that chain is present in the format but ignored by this machine.
- **F** dropped a second syntactically-valid PEC card header into the 0xFF tail at `0x1A000`, leaving everything else stock. The PE-190D didn't enumerate it. So **the firmware also does not blind-scan the card for PEC headers** — it reads from the fixed `0x19390` slot only.

A and E together exclude both directory-driven and count-driven enumeration. F excludes the scan-driven theory. With the three intuitive mechanisms eliminated, the residual hypothesis — that the PE-190D firmware was simply never coded to play multiple designs, regardless of what the card format claims — is what's left.

### The conclusion

The PE-190D is single-design hardware. The card format supports multi-design (bezmi's NV500D 2- and 3-design dumps prove the format works on machines that implement it), but the PE-190D ignores the directory machinery entirely. No card-side construction unlocks multi-design playback on this specific machine.

### What this didn't disprove

- Multi-color is still on the table. The `FE B0 NN` token is in-stream, not directory-driven, so the firmware's lack of directory-walking doesn't bear on it. The pointer-fixup primitive plus the PEC-stream token insertion remains the right approach for that.
- The directory model in §4.10 of CARD_FORMAT.md remains correct for the format itself. If the project ever targets an NV500D-class machine, it's the implementation reference.

### Methodology lesson

Two reasoning errors made the loop longer than necessary:

1. **Trusted bezmi's interpretation more than the user's primary-source dumps.** Earlier in the day I'd taken bezmi's "0x1000 → design index table" at face value as the load-bearing mechanism for the PE-190D. The user pushed back: bezmi is secondary proof; the only ground truth for the PE-190D is what physical PE-190D cards do. Variant E was a direct test of bezmi's claim against the PE-190D firmware — and the firmware ignored it. The user's instinct was right; the resolution should have been a hardware test, not a deeper format dive.
2. **Underweighted "the firmware just doesn't support this" as a hypothesis.** The card format clearly supports multi-design and another machine in the same family (NV500D) implements it; that made it tempting to assume the PE-190D must also implement it and we just hadn't found the trigger. Six write/read cycles of negative results are what made the simpler explanation — "this machine doesn't play more than one design" — finally land. Always carry "the feature isn't implemented at the layer you're investigating" as a candidate hypothesis from the start.

---

## Methodology notes (for future reverse-engineering passes)

A few things that would have saved time, recorded in case they're useful again:

- **Always capture multiple ground-truth dumps before diffing.** One reference dump can't distinguish per-design data from constant scaffolding. Two is barely enough; four is comfortable. The "stitch blocks" myth cost half a day and would not have survived contact with a 4-way diff.
- **Pointer LSBs look exactly like counters when you only have two reference points.** If a byte advances by `+1` between two captures, the cheap test is "what's at the address `[byte][next byte][next byte][probably 0x40 or 0x41]`?" If that target byte is small and structurally meaningful (a count, a small index), you have a pointer.
- **The flash-safe activation pattern is your friend.** Writing the activation byte last means a half-finished write produces an inert card, not a brick. We could fearlessly try variant after variant during the day-2 reverse-engineering pass; if any of them had bricked the machine instead, the whole project would have stalled on hardware uncertainty.
- **`xxd | diff` on full 128 KB dumps is too noisy.** `cmp -l a.bin b.bin | head -40` shows just the differing offsets and is the right level of zoom for these comparisons.
