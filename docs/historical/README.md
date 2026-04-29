# Historical artifacts

These are early prototypes and snapshots, kept for the record. **Do not** rely on them as current documentation — see `../CARD_FORMAT.md` and `../investigation-log.md` for the canonical, up-to-date reference.

| File | What it is | Status |
|---|---|---|
| [`engineering-plan.md`](engineering-plan.md) | The day-1 (2026-04-28) "self-contained handoff" engineering plan. Captures the USB protocol decode, the 5-phase write, the challenge-response, and the early hypothesis space — written before the day-2 ground-truth corpus reshaped everything. | superseded by `../CARD_FORMAT.md` |
| [`brother_card_writer.py`](brother_card_writer.py) | A Python prototype of the writer — single-file, requires `pyusb`, implements the same 5-phase USB protocol as the production driver. The first working implementation; useful as a minimal reference if anyone wants to understand the protocol without reading the SwiftUI app. | superseded by `Sources/BrotherUSBDriver/BrotherUSBDriver.m` |

Why keep them: the Python script is a tractable first read for anyone curious about the protocol, and the engineering plan is a snapshot of what was thought *before* the four-design diff in §3 of the investigation log unraveled the "stitch blocks" myth. They survive on `git log` either way; pinning them here makes the trail explicit.
