# BrotherCardWriter

A native macOS app that writes embroidery designs to a **Brother PE-190D** flash card via USB. Open-source replacement for the discontinued, Windows-only **PE-Design ver5**.

> **Status (2026-04-29):** single-color, single-design pipeline verified end-to-end. Cards built by this project are accepted by both PE-Design 6's import preview and the PE-190D's on-machine LCD. Multi-color and multi-design support are in flight; see [`docs/CARD_FORMAT.md`](docs/CARD_FORMAT.md) §6–7 for the live status matrix.

## Install

Download the latest DMG from the [Releases](https://github.com/DarkPitoune/BrotherCardWriter/releases/latest) page, open it, drag **Brother Card Writer** to **Applications**.

**First launch:** the app is not notarised, so Gatekeeper will refuse to open it from a double-click. Right-click the app → **Open** → **Open**. One time only.

If even that doesn't work (newer macOS versions tighten the rules from time to time):

```bash
xattr -dr com.apple.quarantine "/Applications/Brother Card Writer.app"
```

A stable "always-latest" link is available at:
<https://github.com/DarkPitoune/BrotherCardWriter/releases/latest/download/BrotherCardWriter.dmg>

## Hardware

- **Card writer:** Brother USB device, VID `04F9`, PIDs `2100`–`2103`.
- **Card:** 128 KB NOR flash card that slides into both writer and machine.
- **Machine:** Brother PE-190D embroidery machine.

The macOS driver uses the user-mode `IOUSBHost` framework — no kernel extension, no special entitlements.

## Supported files

- **`.pes` / `.pec`** — read directly.
- **`.svg`** — converted with [Ink/Stitch](https://inkstitch.org), so the stitch settings you set in Inkscape are honoured. Requires the Ink/Stitch extension installed in Inkscape (the app calls it directly, no need to open Inkscape). Only single-color SVGs are accepted.

Before writing, the app shows the design's size and how much of the card it uses, and refuses designs that:

- exceed the PE-190D's **100 × 100 mm** embroidery area;
- don't fit in the card's free space (about 27 KB of stitch data, roughly 7,000–13,000 stitches).

## Build from source

```bash
git clone https://github.com/DarkPitoune/BrotherCardWriter.git
cd BrotherCardWriter
./run.sh        # debug build, opens the app
./package.sh    # release DMG in dist/
```

Requirements: macOS 14+, Xcode 15+ (Swift 5.9+).

## Documentation

All reverse-engineering material lives under [`docs/`](docs/):

- [`docs/CARD_FORMAT.md`](docs/CARD_FORMAT.md) — byte-level card layout + USB protocol reference, with verification markers (✓ / ◐ / ? / ✗).
- [`docs/investigation-log.md`](docs/investigation-log.md) — chronological narrative of how the format was decoded.
- [`docs/traces/`](docs/traces/) — five 128 KB ground-truth card dumps from PE-Design 6.
- [`docs/usbmon/`](docs/usbmon/) — five raw usbmon captures of the writer's USB protocol.
- [`docs/historical/`](docs/historical/) — superseded prototypes (the day-1 plan, the Python prototype).
- [`samples/`](samples/) — test-fixture PEC and SVG designs.

## Releases

Tag-driven via [`.github/workflows/release.yml`](.github/workflows/release.yml): push a `v*` tag and the CI builds an unsigned DMG and attaches it to a public GitHub Release.

```bash
git tag v1.0.1
git push origin v1.0.1
```

A manual `workflow_dispatch` is also available for one-off builds without creating a Release.

## License

Author: Pierre d'Hébrail. License terms not yet finalised — for now: personal-use redistribution welcome, please open an issue if you want to fork or repurpose.
