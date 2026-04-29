# Sample designs

Test fixtures used during development. Useful for end-to-end smoke tests of the build pipeline (PEC → card binary → write → verify).

## PEC files

| File | Source / shape | Notes |
|---|---|---|
| `drawing.pec` | Small initial test design | The first design ever written by this project. Tiny stitch count. |
| `drawing-copy.pec` | Identical copy of `drawing.pec` | Useful for verifying that two writes of the same input produce byte-identical card binaries. |
| `drawing-2.pec` | A disc, ~28.6 × 27.4 mm | **Referenced by `docs/CARD_FORMAT.md` §4.1.** Used to verify that `start = (0, 0)` produces a centered render — the original "where does it draw" experiment. The 3-byte secondary commit at `0x018E` for this design was observed as `74 c2 11`. |
| `rectangle-large.pec` | Larger rectangle | Used to confirm the chunk-size invariant (12 954 bytes per `WRITE_FLASH`) on a non-trivial payload. |
| `pierre.pec` | A custom design | Largest sample. |

## SVG sources

| File | What it is |
|---|---|
| `card_design.svg` | Inkstitch source for one of the test designs. |
| `all_designs.svg` | A multi-design layout, used for prototyping multi-design exploration. |

These are intended as fixtures, not as a stable test corpus — the project's actual ground-truth comparison set lives in `docs/traces/`.
