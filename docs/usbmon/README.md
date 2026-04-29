# Raw usbmon captures

Five captures of **PE-Design 6** writing designs to the Brother card writer. These are the literal source from which the USB protocol in `../CARD_FORMAT.md` §2 was decoded.

## Format

The `.txt` files are stock `usbmon` text output (the format produced by reading `/sys/kernel/debug/usb/usbmon/N`). One USB transaction per line:

```
ffff8f9aae612900 506885970 S Ci:010:00 s c0 01 0000 0000 0001 1 <
ffff8f9aae612900 506886287 C Ci:010:00 0 1 = 01
```

The fields that matter:

- `S` = submission, `C` = completion.
- `Bo:N:M` / `Bi:N:M` = Bulk OUT / IN on bus N device M; `Co` / `Ci` = Control OUT / IN.
- After the device id, control transfers carry the 8-byte setup packet (`bmRequestType bRequest wValue wIndex wLength`), then a length and a payload (16 bytes per line in the standard format).

## Index

Captures are dated by the timestamps on the source files; the contextual mapping below comes from `../CARD_FORMAT.md` §8–9.

| File | When | Documented role | Confidence |
|---|---|---|---|
| `trace-simple.txt` | 2026-04-28 11:33 | Earliest capture. Used (with `trace-line.txt` and `trace-complex.txt`) to decode the 5-phase write, the challenge-response, and the activation byte at `0x0100`. The exact design written is not recorded; line count and size suggest a single small design write. | inferred |
| `trace-line.txt` | 2026-04-28 12:22 | Second day-1 capture. Same structural shape as `trace-simple.txt`. Role identical: protocol bootstrap. | inferred |
| `trace-complex.txt` | 2026-04-28 14:51 | Third day-1 capture. Larger payload (about 5 % more transactions than the other two). Used to confirm the chunk-size invariant (12 954 bytes per `WRITE_FLASH`, observed). | inferred |
| `trace-hor-vert-2square-10square.txt` | 2026-04-29 11:35 | **Documented in CARD_FORMAT.md §8.** The corpus capture: PE-Design writing four designs back-to-back (10 mm horizontal line, 10 mm vertical line, 2 mm × 2 mm square, 10 mm × 10 mm square). Source for the four single-color `.bin` dumps in `../traces/`. | documented |
| `trace-multicolor.txt` | 2026-04-29 14:31 | **Documented in CARD_FORMAT.md §8.** Single 2-color design (W=58.6 mm, H=23.9 mm; 749 + 1186 stitches). Source for `../traces/multicolor.bin`. The `FE B0 NN` color-change opcode and the 233-byte forward shift of the design block were both found here. | documented |

The "inferred" rows describe what the trace was *most likely* used for given timing and content size. Day-1 traces are the bootstrap captures referenced obliquely in CARD_FORMAT.md §2 ("Fully reverse-engineered from a usbmon capture of PE-Design writing the canonical `'i'` template"), but no individual file is named there.

## What you can re-derive from these

- **The vendor command table** in `CARD_FORMAT.md` §2.1. Every `bRequest` from `0x01` to `0x0E` appears in `trace-simple.txt`.
- **The challenge-response algorithm.** Pull a few `0xC0 0x05` (GET_HASH) responses and the `0xC0 0x07` (CHALLENGE) `wValue / wIndex` that follow them; the byte-add constants `(0x84, 0x3D, 0x3B, 0x41)` fall out of two trials.
- **The 5-phase sequence.** Walk `trace-simple.txt` top-to-bottom; phase boundaries are visible as the long completion delay on `WAIT_ERASE` (~3.5 s) and the final two short writes at offsets `0x018E` then `0x0100`.
- **The card binary itself.** Concatenating the `WRITE_FLASH` payloads of `trace-hor-vert-2square-10square.txt` (in offset order, per design) reproduces the four `.bin` dumps in `../traces/`.

## Caveats

- These are usbmon **text** dumps, not pcap. They're easier to read but heavier on disk than the binary form. The original pcaps are not preserved.
- Timestamps in column 2 are usbmon-relative (microseconds since the kernel module loaded), not wall-clock. They're useful for measuring the erase delay and the WRITE_FLASH chunk cadence, not for correlating against external events. Wall-clock dating in the table above comes from filesystem mtimes.
- The capture environment (host, USB pass-through path) is not recorded here — only the resulting transactions are preserved.
