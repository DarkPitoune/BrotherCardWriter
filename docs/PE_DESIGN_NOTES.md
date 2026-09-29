# PE-Design v6 — running on macOS via Wine

Not part of this app, but adjacent: this project replaces the *write-to-card* half of Brother's PE-Design ver5/v6 (which only ever shipped for Windows). The *design* half is still useful on its own — and runs cleanly on macOS under Wine once two small things are dealt with.

This note captures both, so a future reverse engineer (or anyone in the embroidery community) can stand the design side up without re-doing the investigation. The investigation itself is in `investigation-log.md`; this is just the recipe + the key findings.

## Status

✓ verified: PE-Design v6 (Embedit.exe, 2004 release) runs end-to-end on macOS 14+ under Wine 11.0 with riched20/riched30 from winetricks. Tested 2026-05–06 on Apple Silicon M3 Pro.
- Open files, design, save `.pes` to disk — all working.
- Lettering / text tool — working (after the riched20 fix below).
- Write to card — **not** supported via Wine; USB pass-through to a Brother PE-190D writer isn't wired up. For card writing, this Swift project takes over.

## The `Embedit.exe.crak` patch

PE-Design v6 refuses to launch when the USB writer is absent. At startup it enumerates USB devices via `SetupDi*` looking for VID `04F9`, and aborts cleanly if nothing matches — splash screen, then process exits with code 0, no error dialog. The check is one function ending at VMA `0x48DC1A` whose return value is read from `[ebp-8]`.

The patch is **3 bytes at file offset `0x08DC12` / VMA `0x48DC12`**:

```
8B 45 F8    mov eax, [ebp-8]   ; original: read "device found?" flag
B0 01 90    mov al, 1 ; nop    ; patched:  always return 1 (TRUE)
```

Apply by overwriting those three bytes in `Embedit.exe`. Keep the original as `Embedit.exe.bak` (md5 `83551622b10a7efa339c4c9242714b0a` for the 2004 release).

This is the only modification needed to make Embedit open without the USB writer plugged in. A separate `CardIO.dll` patch (25 bytes inside `ChkCardWriterConnected` at RVA `0x1B04`) makes Embedit accept *any* USB reader as if it were a genuine Brother — useful if you have a different reader and want runtime card operations on real Windows, but irrelevant for the design-only use case on Mac.

## Wine recipe (macOS)

```bash
# 1. Wine + winetricks (Homebrew)
brew install --cask wine-stable
brew install winetricks
xattr -dr com.apple.quarantine /Applications/Wine\ Stable.app

# 2. Fresh prefix (wow64 — pure 32-bit is no longer supported by Wine 9+)
export WINEPREFIX=$HOME/wine-pe6
wineboot --init

# 3. Drop the PE-Design Ver6 install folder into the prefix
mkdir -p "$WINEPREFIX/drive_c/pe6"
cp -R "<source>/PE-DESIGN Ver6/." "$WINEPREFIX/drive_c/pe6/"
cp Embedit.exe.crak "$WINEPREFIX/drive_c/pe6/Embedit.exe"   # apply the patch

# 4. Replace Wine's built-in RichEdit with the Microsoft one (fixes the lettering tool)
winetricks --unattended riched20 riched30

# 5. Run
cd "$WINEPREFIX/drive_c/pe6"
wine Embedit.exe
```

## The lettering bug, before riched20 is installed

Wine's bundled `riched32.dll` (RichEdit 1.0, which Embedit uses for the lettering dialog's text input) drops printable Latin characters silently on `WM_CHAR`. Symptoms:

- Letters appear on screen but `GetWindowTextLength` returns 0, so the dialog keeps the OK button disabled.
- Backspace doesn't visibly delete (there's nothing in the buffer to delete).
- Pressing Enter or `\` *does* register, enabling OK — but the resulting text is garbage.

Installing Microsoft's native `riched20.dll` via `winetricks riched20 riched30` resolves it because Wine's `riched32` is a thin forwarder to `riched20`. Native MS riched20 → both behave correctly.

## Packaging as a Mac `.app`

`tools/` doesn't ship a wrapper because the wrapper isn't part of this Swift project. The pattern used during testing is documented here for completeness:

- A Cocoa AppleScript bundle whose binary catches `kAEOpenDocuments` and shells to a wrapper script.
- The script sets `WINEPREFIX`, optionally translates a Finder file argument with `winepath -w`, and `exec`s `wine Embedit.exe [winpath]`.
- File association declared via `CFBundleDocumentTypes` + `UTExportedTypeDeclarations` for the `pes` / `pec` / `phc` extensions.

Known limitation: macOS shows **"wine"** (not the bundle's `CFBundleName`) in the menubar and Activity Monitor for the foreground Embedit process, because Wine's internal loader hardcodes the `wine` filename when re-`exec`ing its inner binary (`lib/wine/x86_64-unix/wine`). The `executable path` macOS reports is the inner exec path, not the bundle's main executable. Fixing this cleanly requires either a custom Cocoa shim that calls `[NSApplication sharedApplication].setApplicationName:` before invoking Wine, or rebuilding Wine. Not worth it for daily use.

## Boundary with this project

- **Mac (Wine, design only)**: open PE-Design v6, design, save `.pes` to disk.
- **This project (`BrotherCardWriter`)**: take a `.pes` and write it to the actual Brother PE-190D card via USB. Replaces the part of PE-Design that talks to the writer. See `CARD_FORMAT.md` for the byte-level format that ties the two halves together.
