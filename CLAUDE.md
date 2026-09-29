# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## Project

Native macOS app that writes embroidery designs to a **Brother PE-190D** flash card via USB — an open-source replacement for the discontinued, Windows-only PE-Design ver5. Pure user-mode USB through `IOUSBHost`, no kernel extension. Requires macOS 14+, Swift 5.9+.

## Common commands

```bash
./run.sh        # debug build, assembles a /tmp app bundle, opens it
./package.sh    # release build → ad-hoc signed DMG in dist/
swift build     # raw SwiftPM build (the app needs the bundle, so prefer run.sh)
swift run BrotherCardCLI <subcommand>   # CLI debugging tool — see Sources/BrotherCardCLI/main.swift for usage
```

There are no automated tests; verification is done by writing a card and reading it back (`BrotherCardCLI write-verify` or the in-app post-write `verifyCard`). The card_template.bin resource is required at runtime — both `run.sh` and `package.sh` copy it into the bundle.

Releases are tag-driven: `git tag vX.Y.Z && git push origin vX.Y.Z` runs `.github/workflows/release.yml`, which builds an unsigned DMG and attaches it to a GitHub Release (plus a stable `BrotherCardWriter.dmg` filename for the `/releases/latest/download/` redirect).

## Architecture

Three SwiftPM targets in `Package.swift`:

- **BrotherUSBDriver** (`Sources/BrotherUSBDriver/`, Objective-C) — wraps the writer's USB protocol. Owns the 5-phase write sequence (open → read existing → erase → write loop → commit), the GET_HASH/CHALLENGE handshake, and post-write byte-level verification. Public surface is in `include/BrotherUSBDriver.h`. Links `IOUSBHost` and `IOKit`.
- **BrotherCardWriter** (`Sources/BrotherCardWriter/`, SwiftUI app, `@main`) — the user-facing app.
- **BrotherCardCLI** (`Sources/BrotherCardCLI/`, single-file executable) — debugging tool: `detect`, `read-pec`, `read-full`, `dump-region`, `decode-card`, `build-write-verify`, etc. Re-implements a small PEC decoder locally because the app target's `PECDecoder` isn't visible to it.

### The write pipeline (the one path that has to be right)

`AppState.startWrite()` (`Sources/BrotherCardWriter/Models/AppState.swift`) drives this chain:

1. **`AppState.prepareSelectedDesign()`** runs on selection, not at write time, and produces a `PreparedDesign` (stream + decoded stitches + bbox + color count). For `.pes` / `.pec`, `EmbroideryFile.extractPECStream()` locates the PEC stitch block and slices from `stitchStart` to the first `FF 00` end marker (PES uses a header pointer at offset 8; PEC is fixed at offset 536). For `.svg`, `InkStitchConverter` shells out to the user's installed Ink/Stitch (`inkstitch --extension=output --format=pec`, ~1–5 s), and the resulting `#PEC0001` file goes through the same 536-offset slice. Conversions are cached by URL + modification date. `PreparedDesign.issue` blocks the write if the bbox exceeds 100 × 100 mm, an SVG has more than one color, or the stream won't fit the card.
2. **`CardBinary.build(from:)`** — composes the 16-byte card-format PEC header (bbox + start coords, see the long comment in `CardBinary.swift`), prepends it to the stream, splices the result into `card_template.bin` at `pecOffset = 0x019390`, then calls `LCDThumbnail.splice(...)` to overwrite the template's `'i'`-design thumbnail (two copies at `0x191ea` and `0x192ce`) with one rasterized from the actual PEC stream.
3. **`CardWriter.write(...)`** — async/Sendable Swift wrapper around `BrotherUSBDriver.writeCard:logBlock:phaseBlock:`. Runs on a userInitiated dispatch queue; trampolines logs and phase updates back to the main queue. Follows up with `verifyCard:against:`, which honours the "last 4 bytes are 0xFF on the card" template quirk PE-Design exhibits.
4. **`AppState.readCard()`** runs again after a successful write to refresh the "Carte actuelle" preview. `CardWriter.trimToEnd(_:)` scans for the `00 F0 … E0 01 B0 01` header signature so it handles both single-color (header at offset 0) and multi-color (header shifted ~233 bytes in) layouts.

UI state lives in a single `@Observable AppState` injected into `ContentView` → `FileBrowserView` / `WriteStatusView`. A 2.5s `Timer` polls `BrotherUSBDriver.isDevicePresent`; transitions from absent→present auto-trigger `readCard()`. A `DispatchSource` file-system watcher reloads the file list when the selected folder changes on disk.

## Reverse-engineering reference (treat as load-bearing)

The card format and USB protocol are not documented by Brother. The repo *is* the documentation:

- **`docs/CARD_FORMAT.md`** — byte-level format and USB protocol reference. The code is built against this document. Every claim is tagged ✓ verified / ◐ inferred / ? hypothesized / ✗ unknown. **Update this file when you change format-relevant code, and keep the status markers honest.** It also ships inside the .app bundle (`package.sh` step 3), so the docs travel with the binary.
- **`docs/investigation-log.md`** — chronological narrative of how the format was decoded. Useful when CARD_FORMAT.md says "X is the case" and you need to know *why*.
- **`docs/traces/`** — five 128 KB ground-truth card dumps from PE-Design 6. The empirical anchor for every format claim.
- **`docs/usbmon/`** — raw usbmon captures of PE-Design talking to the writer. The empirical anchor for every protocol claim.

When something doesn't match what the device does, the trace/usbmon files outrank the reference doc, and the reference doc outranks the code. Update in that direction.

### Status of feature areas (don't relitigate without new evidence)

- **Single-color, single-design:** ✓ verified end-to-end (PE-Design 6 import + PE-190D LCD).
- **Multi-color:** ◐ format decoded from one 2-color trace; on-machine write not yet attempted.
- **Multi-design:** ✗ on the PE-190D specifically. Closed empirically on 2026-04-29 — the *card format* supports it (bezmi's NV500D dumps prove this), but the *PE-190D firmware* does not enumerate more than one design regardless of count byte, index-table layout, or extra headers. See CARD_FORMAT.md §4.10 and `tools/build_multidesign_tests.py` (kept as a reproduction harness, not active build tooling).

## Conventions worth knowing

- User-facing strings (error messages, phase labels, view labels) are in **French**. Match the existing tone if you add new ones.
- The PE-Design quirk that the last 4 bytes of a 103,642-byte source come back as 0xFF on the card is intentional and is honoured by `verifyCardAgainst:error:`. Don't "fix" it.
- `CardBinary` constants (`templateSize = 103_642`, `pecOffset = 0x019390`, `flashCapacity = 131_072`) are physical facts about the card layout, not tunables.
- Coordinates are in PEC units = 0.1 mm. The 16-byte header's `start_x`/`start_y` are a render offset; for self-anchored PEC streams (e.g. Ink/Stitch output), they should be 0 (verified empirically — see the comment in `CardBinary.pecCardHeader`).
- The `card_template.bin` resource is excluded from SwiftPM compilation (see `Package.swift` `exclude:`) and copied manually by the build scripts into `Contents/Resources/`. `Bundle.main.url(forResource: "card_template", withExtension: "bin")` is how the app finds it at runtime.
- `historical/` holds the day-1 plan and a Python prototype. Don't use them as current references.
