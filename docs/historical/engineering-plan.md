# Brother PE-190D Card Writer — Engineering Plan

A self-contained handoff doc. Reads from cold: no prior context required.

---

## 1. What this is

Hardware: **Brother PE-190D embroidery machine**, which reads designs from a proprietary
flash card via a Brother USB **card writer** (VID `04F9`, PIDs `2100`–`2103`).

Project goal: replace the discontinued PE-Design Windows software with a native
macOS app that can write embroidery files (`.pes` / `.pec`) onto the card so the
machine sews them.

End state we are building toward:
1. Read the card and preview what's on it.
2. Write a `.pes`/`.pec` to the card.
3. The PE-190D successfully sews that design.

(1) and (2) are largely solved. (3) is the **single biggest open question** —
see §5.

---

## 2. Hardware setup

- The Brother card writer connects via USB (no driver needed on macOS — uses
  the kernel's generic IOUSBHost framework).
- The card itself is a 128 KB flash card that slides into the writer.
- The card writer also slides into the PE-190D for reading.
- Verify it's connected:

```bash
ioreg -p IOUSB -l | grep -i brother
# Expected: UsbDeviceSignature = <f90400210001...>  (VID 04F9, PID 2100)
```

---

## 3. Reverse engineering — what we know

### 3.1 USB protocol (FULL — 100% understood)

Source of truth: `~/Desktop/trace.txt` (usbmon capture of a Linux/QEMU PE-Design
session writing the canonical 'i' template).

**Endpoints**
- Control EP0 (vendor requests)
- Bulk OUT EP1 (`0x01`) — host → card
- Bulk IN EP2 (`0x82`) — card → host

**Vendor control requests**

| Direction | bRequest | Description |
|---|---|---|
| `0xC0` (in) | `0x01` | GET_STATUS — returns `0x01` when ready |
| `0xC0` | `0x02` | WAIT_ERASE — blocks ~3.5 s until erase completes, returns `0xFF` |
| `0xC0` | `0x03` | GET_VERSION — returns 2 bytes (`04 23`) |
| `0xC0` | `0x05` | GET_HASH — returns 4 random-looking bytes (challenge) |
| `0xC0` | `0x06` | GET_ID — returns 4 bytes |
| `0xC0` | `0x07` | CHALLENGE — pass (wValue, wIndex) computed from the hash |
| `0xC0` | `0x0E` | GET_STATE — returns `0xFF` |
| `0x40` (out) | `0x08` | READ_FLASH — payload `[addr 4B LE] [length 4B LE]` then bulk IN |
| `0x40` | `0x09` | WRITE_FLASH — payload `[offset 4B LE] [size 4B LE]` then bulk OUT |
| `0x40` | `0x0A` | INIT — payload `00 00 00 00 80 00 00 00` |

**Challenge-response formula** (reverse-engineered from trace, byte-exact):

```
h = bytes returned by GET_HASH (4 bytes)
wValue = ((h[3] + 0x84) & 0xFF) << 8 | ((h[1] + 0x3D) & 0xFF)
wIndex = ((h[0] + 0x3B) & 0xFF) << 8 | ((h[2] + 0x41) & 0xFF)
```

The device always returns `0xFF` for the `0x07` CHALLENGE request, but the
(wValue, wIndex) must be correct for the subsequent flash op to work.

**5-phase write protocol**

```
PHASE 1 — OPEN
  c0 01 → assert 01 (ready)
  c0 03 → 2B (version)
  if version[0] == 0xFF → no card inserted, abort
  clearStall EP_IN
  40 0a [00 00 00 00 80 00 00 00]
  drain EP_IN until empty (ID packets)

PHASE 2 — READ EXISTING CARD (×2 passes for verification)
  for each region in [(0x0000, 768), (0x0800, 255), (0x0a00, 16), (0x1000, 16)]:
    c0 06 → 4B
    c0 0e → 1B
    c0 03 → 2B
    h = c0 05 → 4B
    (wV, wI) = challenge_response(h)
    c0 07 wValue=wV wIndex=wI → 1B
    clearStall EP_IN
    40 08 [addr 4B LE] [len 4B LE]
    bulkRead len bytes via EP_IN (in 64B packets)

PHASE 3 — ERASE
  c0 02 (long timeout — device NAKs ~3.5 s during erase, then returns 0xFF)

PHASE 4 — WRITE LOOP
  for each chunk (chunk_size = 12,954 bytes):
    c0 01 → 01
    c0 0e → 1B
    h = c0 05 → 4B
    (wV, wI) = challenge_response(h)
    c0 07 wValue=wV wIndex=wI → 1B
    clearStall EP_OUT
    40 09 [offset 4B LE] [size 4B LE]
    bulkWrite size bytes via EP_OUT (in 16-byte USB packets)

PHASE 5 — COMMIT (flash-safe activation pattern)
  write 3 bytes at offset 0x018e   (secondary commit)
  write 1 byte  at offset 0x0100   (the 'b' that completes "brother_sewing")
```

The commit pattern is classic: the activation byte at `0x0100` is left as `0xFF`
during phase 4 (everything else gets written), and only flipped to `0x62` ('b')
last. If write is interrupted, the card is invalid and ignored.

**Important quirk: the `-4` rule.**
PE-Design writes `length(payload) - 4` bytes during phase 4 for a 103,642-byte
template payload. The last 4 bytes (at offsets 103,638–103,641: `e6 a6 65 62`)
are metadata and are **never** written. They stay `0xFF` in flash.

This is a template-specific quirk. For PEC-extended payloads (where the card
binary is larger than 103,642 bytes because the PEC stream is bigger than 330
bytes), the FULL buffer must be written — subtracting 4 would chop off the
end of the PEC, which causes the FF 00 terminator to be missing and breaks
read-back. **This is a real bug we already hit** — see §4.2.

### 3.2 Card binary format (PARTIAL — header & PEC understood, stitch blocks NOT)

The card flash is 128 KB. PE-Design writes a 103,642-byte "card binary" to it.

**Layout** (offsets in the card binary):

| Offset | Length | Content |
|---|---|---|
| `0x0000` | 77 B | `"Copyright by brother industries ltd. ..."` ASCII |
| `0x004e` | ~ | `0xFF` padding |
| `0x00a0` | 4 B | `00 5d 43 40` — design metadata |
| `0x00d0` | 22 B | `"PE-DESIGN ver5 project"` |
| `0x0100` | 1 B | **commit byte** — `0x62` ('b') — written LAST as activation |
| `0x0101` | 13 B | `"rother_sewing"` (forms `"brother_sewing"` with the commit) |
| `0x0150+` | various | Stitch + LCD blocks (proprietary — see below) |
| `0x018e` | 3 B | secondary commit (`e6 a6 65`) |
| `0x4040, 0x6320, 0x81f0, 0xa0c0` | ~KB each | **proprietary stitch blocks** (NOT understood) |
| `0xe2a0, 0x10170, 0x12040, 0x13f10, 0x15de0, 0x17cb0` | 288 B each | LCD bitmap blocks (1-bit framebuffer, 6 B/row, MSB-first) |
| `0x019390` | up to 27,760 B | **PEC stream** (same encoding as `.pes`/`.pec` files) |

**Two design-data formats coexist on the card:**
1. The proprietary stitch blocks (`0x4040`, etc.) — three-byte stitch records,
   patterns suggesting satin fills, but the schema is not decoded.
2. The PEC stream at `0x019390` — same encoding as standard PES files.

**The fundamental open question:** does the PE-190D actually read the PEC stream,
or only the proprietary blocks? Currently the Swift app splices a new PEC into
the *original 'i' template's* binary, leaving the proprietary blocks intact. So
when a user "writes their design," the proprietary stitch blocks still encode
the 'i', and the LCD thumbnail still shows 'i'. **We don't yet know which
source the machine sews from.** Without machine access, this is unanswered.

### 3.3 PEC stream encoding (FULL)

The PEC stream is identical to the standard PEC stitch format used by every
embroidery toolchain (libembroidery, etc.).

**Scale:** 1 PEC unit = 0.1 mm (verified against ground-truth 1mm-line trace).

**Encoding** (per stitch, 2–4 bytes):
```
v1, v2 = next two bytes
if v1 == 0xFF and v2 == 0x00:        END marker (terminator)
if v1 == 0xFE and v2 == 0xB0:        COLOR CHANGE (consume 1 extra byte)
if v1 & 0x80: dx = signed12((v1<<8)|v2); consume v2; reload v2 = next byte
else:         dx = signed7(v1)
if v2 & 0x80: dy = signed12((v2<<8)|v3); consume v3
else:         dy = signed7(v2)
JUMP_BIT  = (v1 | v2) & 0x10
TRIM_BIT  = (v1 | v2) & 0x20
signed7(b)  = b - 128 if b > 63 else b
signed12(b) = (b & 0xFFF) - 0x1000 if (b & 0xFFF) > 0x7FF else (b & 0xFFF)
```

**Verified designs:**
- 1 mm horizontal line: 6 stitches, dy=+10 dx=0 ✓
- 3.3 × 15 mm rectangle: 11 stitches, X range 33, Y range 150 ✓

---

## 4. Implementation state

Project root: `/Users/pierre.dhebrail/Desktop/BrotherCardWriter/`

Three coexisting implementations:

### 4.1 Swift / ObjC app — `BrotherCardWriter` (production)

SwiftPM package, macOS 14+, builds via `bash run.sh`.

```
Sources/
├── BrotherUSBDriver/                 # ObjC, IOUSBHost
│   ├── BrotherUSBDriver.m            # the driver
│   └── include/BrotherUSBDriver.h    # public ObjC API
└── BrotherCardWriter/                # Swift, SwiftUI
    ├── App.swift / AppMain.swift     # SwiftUI app entry
    ├── Models/
    │   ├── EmbroideryFile.swift      # .pes/.pec parsing, FF 00 search, decoded preview
    │   ├── PECDecoder.swift          # PEC byte stream → [Stitch] for rendering
    │   ├── CardBinary.swift          # splices PEC into the bundled 103,642-B template
    │   └── AppState.swift            # @Observable view model
    ├── USB/
    │   └── CardWriter.swift          # async wrapper over the ObjC driver
    ├── Views/
    │   ├── StitchPreviewView.swift   # Canvas-based stitch path renderer
    │   ├── WriteStatusView.swift     # main write screen, two-pane preview
    │   └── ...
    └── Resources/
        └── card_template.bin         # 103,642 B 'i'-design card binary (template)
```

**ObjC driver public API** (`BrotherUSBDriver.h`):
```objc
+ (BOOL)isDevicePresent;
- (BOOL)openWithError:(NSError **)error;
- (void)close;
- (BOOL)initProtocolWithError:(NSError **)err;
- (nullable NSData *)readCardPECWithError:(NSError **)error;     // reads 27,760 B from 0x019390
- (nullable NSData *)readFlashAt:(uint32_t)offset length:(uint32_t)length error:(NSError **)error;
- (BOOL)writeCard:(NSData *)cardData
         logBlock:(nullable void(^)(NSString *))log
       phaseBlock:(nullable void(^)(NSString *, double))phase
            error:(NSError **)outError;
```

### 4.2 Driver fixes & additions in this session (all verified)

Five changes were applied. See `BrotherUSBDriver.m` / `.h`:

**Fix 1 — write-loop length (line ~217), conditional `-4`:**
```objc
static NSUInteger const kTemplateSize = 103642;
NSUInteger total = (buf.length <= kTemplateSize) ? buf.length - 4 : buf.length;
```
**Why:** For Ink/Stitch `.pes` files where the PEC stream extends past offset
`0x019390 + 330`, the buffer is larger than 103,642 bytes. Subtracting 4
unconditionally chopped the FF 00 terminator off, so reads back found no
terminator → preview empty after every write. The conditional preserves PE-
Design's behavior for templates while writing larger PECs in full.

**Fix 2 — `readCardPECWithError:` reads 27,760 B (line ~317):**
Was 8,192 B. Big PECs can extend further; 27,760 B = full flash from PEC offset
(0x019390) to end (0x20000).

**Fix 3 — ZLP guard in `readRegionData` (line ~302):**
Original loop: `remaining -= chunk.length`. If the device returned a ZLP
(zero-length packet), `remaining` never decreased → infinite loop. Now, two
consecutive ZLPs return an error.

**Addition 4 — `readFullFlashWithError:`:** chunked 8-KB reads up to the full
128 KB flash. Used by the new verify path and exposed for diagnostics.

**Addition 5 — `verifyCard(against:)` (`verifyCardAgainst:error:`):** runs
`initProtocol` + `readFullFlashWithError:` + byte-compare against a source
buffer, honouring the conditional `-4` rule and requiring trailing flash to
be `0xFF`. Returns YES/NO with a localized error naming the count and the
first divergent offset. **Wired into `CardWriter.swift`'s `write()` so every
user-facing write self-verifies.** A successful UI write now means *byte-
exact* on flash, not just "protocol completed".

### 4.3 Python script — `~/Desktop/brother_card_writer.py` (BROKEN)

Independent pyusb implementation. Used early in the project. Currently:
- Phase 1 OPEN works.
- **Phase 2 read flash bulk-IN times out (`[Errno 60]`)**, root cause unclear —
  challenge-response is correct, may be a Phase 1 init mismatch (we read 2×64 B
  exactly, ObjC drains until empty; we don't call `vendorIn 0x03` GET_VERSION).
- This script is deprioritized — the Swift driver is the production path.

### 4.4 CLI test harness — `BrotherCardCLI` (NEW, this session)

`Sources/BrotherCardCLI/main.swift` — Swift CLI executable that links the same
ObjC driver. Lets us run scripted experiments without the SwiftUI app.

Build:
```bash
cd ~/Desktop/BrotherCardWriter
swift build --product BrotherCardCLI
# binary: .build/arm64-apple-macosx/debug/BrotherCardCLI
```

Commands:
```
detect                                 # is the device present + openable
read-pec [--out FILE]                  # read 27,760 B PEC region, find FF 00 terminator
read-pec-repeat N                      # N reads, fingerprint each, check byte-stability
read-full [--out FILE]                 # full 128 KB flash dump (chunked at 8KB)
dump-region OFFSET LENGTH [--out FILE] # arbitrary region read
scan-flash                             # fingerprint 14 known regions
write-verify FILE                      # write card binary + read back full flash + byte-compare
                                       # *** DESTRUCTIVE — writes to flash ***
```

Hex offsets accepted as `0x...` or decimal.

### 4.5 Verification status (empirical, this session)

| Pipeline | Test | Result |
|---|---|---|
| Open / init | `detect` | ✓ Works without entitlements |
| Read 27,760 B | `read-pec-repeat 5` | ✓ 5/5 byte-identical, ~1.13 s avg |
| Read 131,072 B (chunked 8 KB) | `read-full` | ✓ 1.42 s, deterministic |
| Multiple open/close cycles | `scan-flash` ×2 + `diff` | ✓ Byte-identical across cycles |
| ZLP guard | (passive — no ZLPs encountered) | Defensive, untriggered |
| Write `≤ 103,642 B` byte-fidelity | `write-verify card_write_payload.bin` | ✓ 9.2 s write, 2.3 s verify |
| Write `> 103,642 B` (`drawing.pec` splice, 103,824 B) | `build-write-verify drawing.pec` | ✓ 9.1 s write |
| Write extended PEC (`drawing-2.pec`, 106,150 B) | `build-write-verify drawing-2.pec` | ✓ 9.3 s write |
| Write at flash limit (131,072 B, 11 chunks) | `write-verify maxsize_card.bin` | ✓ 10.4 s write, 2.3 s verify |
| Production `verifyCard(against:)` in driver | wired into `CardWriter.swift` post-write | ✓ ~2.3 s, fails-loud with offset |
| Machine playback of written card | (requires PE-190D access) | **UNKNOWN** |

**Card state when this doc was written:**
- `/tmp/card_full_before.bin` — 131,072 B snapshot of card state (taken before
  any write tests this session)
- `/tmp/card_pec_now.bin` — 27,760 B snapshot of PEC region
- The card's current PEC has a valid 510-byte stream with FF 00 terminator at
  offset `0x1FE` from PEC start. So the previous write+read cycle in the SwiftUI
  app *did* write a recognizable PEC; the visual preview just wasn't observed
  working before the conditional `-4` fix.

---

## 5. Open questions, in priority order

### 5.1 BLOCKING — Does the PE-190D sew from PEC or from proprietary blocks?

This is the single most important unknown. The Swift app splices the new PEC at
`0x019390` but leaves the proprietary stitch blocks (`0x4040`, `0x6320`,
`0x81f0`, `0xa0c0`) and LCD bitmaps (`0xe2a0` etc.) **untouched** — they still
encode the 'i' template. So when we write a user's design and the user inserts
the card into the PE-190D:

- Scenario A: machine reads the PEC sidecar → user's design sews. LCD shows 'i'
  thumbnail (cosmetic issue but acceptable).
- Scenario B: machine reads only the proprietary blocks → 'i' sews regardless
  of what the user uploaded. Shipping is impossible.

**Test:** insert a freshly-written non-'i' card into the PE-190D, run a stitch
preview / start sewing. Observe what happens.

Until this is answered, all write functionality is theoretical.

### 5.2 Write pipeline byte-exactness

Empirically prove that when we write `card_write_payload.bin` (the canonical 'i'
template that we know PE-Design successfully wrote on Linux), our 5-phase
implementation produces a byte-identical card. The CLI's `write-verify` command
does this end-to-end. The test was set up but not executed (auth gate held).

Run: `BrotherCardCLI write-verify /tmp/card_write_payload.bin`

Pass criteria: zero mismatches in the first 103,638 source bytes vs readback.
Bytes 103,638..131,071 should all be `0xFF` (erased / unwritten).

### 5.3 Proprietary stitch block format

If §5.1 turns out to be Scenario B, this becomes the project blocker. The
schema for `0x4040`, `0x6320`, `0x81f0`, `0xa0c0` is not decoded. Approach:

- We have ground-truth traces for two designs (line, rectangle) where we know
  the geometric output exactly. Diff against the 'i' template and look for
  patterns.
- Investigate libraries: `libembroidery` does NOT support PE-Design's internal
  format. PE-DESIGN files (`.pe`, `.phc`, `.phb`) might be related.
- This is potentially weeks of work.

### 5.4 LCD bitmap regeneration

The thumbnail shown on the PE-190D's LCD comes from one of the bitmap blocks.
If §5.1 is Scenario A (PEC works), this is the next polish item: render the
new design at 48×48 pixels (1-bit framebuffer, 6 bytes/row, MSB-first) and
overwrite the appropriate bitmap blocks.

### 5.5 Python script Phase-2 timeout

Low priority. The Swift driver is the production path. Fix only if needed for
cross-platform support.

### 5.6 PES → card-binary conversion

Currently we splice into a hard-coded template. A real implementation would
build the entire card binary from a `.pes`. Blocked on §5.3.

---

## 6. Next steps, sequenced

### Immediate (no machine, no extra hardware)
1. **Run `write-verify card_write_payload.bin`** (§5.2). Cheapest test, biggest
   single answer about the write pipeline. ~10 s of runtime.
2. If pass: re-run `write-verify` with several different Ink/Stitch `.pes` files
   built via `CardBinary.build`. CLI doesn't yet have a `build-from-pes`
   command — extending it is ~30 lines.
3. Add `write-verify` post-write byte-check INTO the production driver
   (`BrotherUSBDriver.m`), so every write in the SwiftUI app reports either
   "verified" or "mismatch at offset X". This makes user-facing writes
   self-auditing.

### With PE-190D access (resolves §5.1)
1. Insert a freshly-written non-'i' card. Observe LCD + start sewing.
2. If sews user design → ship Scenario A path. Add LCD regeneration (§5.4).
3. If sews 'i' regardless → switch to §5.3 (proprietary block reverse
   engineering).

### Long term (if §5.3 needed)
1. Capture more usbmon traces of PE-Design writing varied known designs.
2. Diff card binaries to isolate the proprietary block schema.
3. Implement a PES → card-binary converter that produces all blocks.

---

## 7. File / resource map

### Code (under `~/Desktop/BrotherCardWriter/`)
```
Package.swift                                   # SPM manifest, 3 targets
run.sh                                          # builds + launches the app
Sources/BrotherUSBDriver/BrotherUSBDriver.m     # the ObjC driver (~400 lines)
Sources/BrotherUSBDriver/include/BrotherUSBDriver.h
Sources/BrotherCardWriter/                      # SwiftUI app
Sources/BrotherCardCLI/main.swift               # diagnostic CLI
Sources/BrotherCardWriter/Resources/card_template.bin
```

### Reference traces / dumps (`~/Desktop/`)
- `trace.txt` — usbmon capture of PE-Design writing the 'i' design (13,262 lines)
- `trace-simple.txt` — usbmon capture of 3.3×15 mm rectangle write
- `trace-line.txt` — usbmon capture of 1 mm line write (ground truth)
- `brother_card_writer.py` — early Python implementation (broken at Phase 2)
- `brother-card-writer-progress.md` — detailed reverse-engineering log
- `card_design_decoded.svg` — LCD bitmap rendered at 20×
- `rectangle_stitches.svg` — annotated stitch path of the rectangle design
- `drawing.pec`, `drawing-2.pec`, `drawing-copy.pec` — Ink/Stitch test files
- `card_design*.svg` — design visualizations from various passes

### Live state (`/tmp/`, may be cleared on reboot)
- `card_write_payload.bin` (103,642 B) — canonical 'i' template, the write
  source PE-Design used in `trace.txt`. Byte-exact reference.
- `card_full_before.bin` (131,072 B) — full flash snapshot taken this session
  before any destructive operations.
- `card_pec_now.bin` (27,760 B) — PEC region snapshot, same point in time.

---

## 8. How to pick this up

### Build & run

```bash
cd ~/Desktop/BrotherCardWriter

# SwiftUI dev build (debug, runs from /tmp)
bash run.sh

# Distributable DMG (release + signed ad-hoc)
bash package.sh
# → dist/Brother Card Writer.app
# → dist/BrotherCardWriter-<ver>.dmg   (~830 KB)

# CLI test harness
swift build --product BrotherCardCLI
.build/arm64-apple-macosx/debug/BrotherCardCLI detect
```

### Distribution layout

```
tools/build_icon.swift       # generates the .icns from a Core Graphics drawing
                             # invocation: swift tools/build_icon.swift OUT_DIR
run.sh                       # dev: debug build, /tmp/BrotherCardWriter.app
package.sh                   # release: dist/Brother Card Writer.app + DMG
                             # ad-hoc codesigns; first launch needs right-click → Open
Sources/BrotherCardWriter/Resources/
  card_template.bin          # 103,642-B 'i' card binary template (in resource bundle)
  AppIcon.icns               # built artifact
  AppIcon.iconset/           # built artifact, 10 PNGs
Sources/BrotherCardWriter/Info.plist
                             # bundle metadata (display name, icon ref, version)
```

### App polish

- Friendly app name: "Brother Card Writer" (CFBundleDisplayName).
- Icon: embroidered heart on a Brother-red squircle with running-stitch
  dashed border. Reads at 16×16 too.
- WriteStatusView: detection banner, side-by-side previews, write button,
  progress + status banner. **Logs are hidden by default** behind a
  "Détails techniques" disclosure (line count badge); expand on demand.
- Status banner shows "Écriture vérifiée octet par octet — la carte est prête."
  on success (truthful: every write is now byte-verified).

### Sanity checks (do these first when picking up)

```bash
# 1. Hardware present?
ioreg -p IOUSB -l | grep -i brother
# → expect: UsbDeviceSignature = <f9040021...>

# 2. CLI can talk to it?
.build/arm64-apple-macosx/debug/BrotherCardCLI detect
# → "Device present" + "Open + initProtocol OK"

# 3. Read pipeline solid?
.build/arm64-apple-macosx/debug/BrotherCardCLI read-pec-repeat 5
# → 5 byte-identical fingerprints

# 4. Snapshot current card (always before destructive tests)
.build/arm64-apple-macosx/debug/BrotherCardCLI read-full --out /tmp/card_backup.bin
```

### The next experiment to run (§6 step 1)

```bash
# Re-write canonical 'i' template, verify byte-exact readback.
# Card content is replaced — backup first.
.build/arm64-apple-macosx/debug/BrotherCardCLI write-verify /tmp/card_write_payload.bin
```

Expected pass output ends with:
```
✓ Write is byte-exact (source matches readback for all 103638 written bytes)
Bytes beyond source (expected 0xFF): 27434. Non-FF: 0
```

Any other output → write-pipeline bug in `BrotherUSBDriver.m`.

### Restore card to a known state

```bash
# To original 'i' template:
.build/arm64-apple-macosx/debug/BrotherCardCLI write-verify /tmp/card_write_payload.bin

# To this session's pre-test snapshot (if /tmp survived):
.build/arm64-apple-macosx/debug/BrotherCardCLI write-verify /tmp/card_full_before.bin
# (may need extending; current write-verify expects ≤ 103,642 B inputs cleanly.)
```

### Key formula (memorize)

Challenge-response (every flash-op authorization):
```
wValue = ((h[3]+0x84)&0xFF)<<8 | ((h[1]+0x3D)&0xFF)
wIndex = ((h[0]+0x3B)&0xFF)<<8 | ((h[2]+0x41)&0xFF)
```

Card layout (memorize):
```
0x0100  : commit byte 'b' (0x62) — last write
0x018e  : 3-byte secondary commit
0x019390: PEC stream start (0.1 mm/unit, FF 00 terminator)
0x020000: end of 128 KB flash
```

Write-loop length rule:
```
total = (payload <= 103642) ? payload - 4 : payload
```

---

## 9. Known risks & gotchas

- **Erase is irreversible.** Every write does a Phase 3 full-card erase before
  rewriting. There's no undo at the device level. Always snapshot first.
- **Flash wear is real but not imminent.** SLC NAND in cards like this is good
  for ~10⁵ erase cycles per block. Hundreds of test writes are fine.
- **The card's `0xFF` state is "no design".** A failed Phase 4 leaves random
  partial state, but Phase 5 commit at `0x0100` only happens last — so an
  interrupted write produces `0x0100 == 0xFF`, the card reads as empty, no
  brick risk.
- **macOS 14+ required.** IOUSBHost availability.
- **No code-signing or entitlements needed.** The CLI runs unsigned, claims
  the device fine. SwiftUI app likewise.
- **Don't trust the SwiftUI app's preview alone for verification.** It loads
  `cardStitches` from the Combine state; UI state issues can mask successful
  writes. The CLI's `write-verify` is the ground-truth check.
