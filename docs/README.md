# BrotherCardWriter — docs

Two layers of documentation:

- [`CARD_FORMAT.md`](CARD_FORMAT.md) — **technical reference.** Byte-level layout of the Brother PE-190D flash card and the USB protocol of the matching writer. Status markers (✓ / ◐ / ? / ✗) reflect verification state. This is the document the code is built against.
- [`investigation-log.md`](investigation-log.md) — **chronological narrative.** How the format was decoded, in the order it happened: dead ends, "aha" moments, and which experiments resolved which questions. Read this to understand *why* the reference says what it says.

## Adjacent

- [`PE_DESIGN_NOTES.md`](PE_DESIGN_NOTES.md) — running Brother's original PE-Design v6 design tool on macOS via Wine. Covers the 3-byte `Embedit.exe` patch that lets it open without the USB writer, the `winetricks riched20` fix for the lettering tool, and the boundary with this project (PE-Design designs, this project writes to card).

## Hard proof

- [`traces/`](traces/) — five 128 KB ground-truth card dumps captured from PE-Design 6 (4 single-color + 1 two-color). Diffing these is what produced most of the format reference.
- [`usbmon/`](usbmon/) — five raw usbmon captures of PE-Design talking to the writer over USB. The literal source the protocol was decoded from.

Each subfolder has its own `README.md` describing the captures, the conditions under which they were taken, and what to look for.

## Multi-design tooling (closed loop)

- [`../tools/build_multidesign_tests.py`](../tools/build_multidesign_tests.py) — builds six progressive variants from a single-design `.bin` source, used in the 2026-04-29 multi-design empirical loop (CARD_FORMAT.md §4.10). The conclusion was negative — the PE-190D firmware doesn't implement multi-design playback — so the script is preserved as a reproduction harness, not active build tooling.

## Historical

- [`historical/`](historical/) — early prototypes superseded by the current code, kept for the record: a day-1 engineering-plan snapshot and a Python prototype of the writer. Don't rely on these as current documentation.
