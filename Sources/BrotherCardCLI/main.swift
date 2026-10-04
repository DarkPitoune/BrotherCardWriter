import Foundation
import BrotherUSBDriver

// MARK: - Helpers

func die(_ msg: String, code: Int32 = 1) -> Never {
    FileHandle.standardError.write(Data("error: \(msg)\n".utf8))
    exit(code)
}

func hexdump(_ data: Data, prefix: String = "  ", maxRows: Int = 8) {
    let rows = min(maxRows, (data.count + 15) / 16)
    for r in 0..<rows {
        let start = r * 16
        let end = min(start + 16, data.count)
        let bytes = data[start..<end].map { String(format: "%02x", $0) }.joined(separator: " ")
        let ascii = data[start..<end].map { (0x20...0x7e).contains($0) ? Character(UnicodeScalar($0)) : "." }
        print("\(prefix)\(String(format: "%06x", start))  \(bytes.padding(toLength: 47, withPad: " ", startingAt: 0))  \(String(ascii))")
    }
    if data.count > maxRows * 16 {
        print("\(prefix)... (\(data.count) bytes total)")
    }
}

func sha256Hex(_ data: Data) -> String {
    // CommonCrypto is available, but stdlib gives us no hash. Use a quick FNV-1a as a fingerprint.
    var h: UInt64 = 0xcbf29ce484222325
    for b in data {
        h ^= UInt64(b)
        h = h &* 0x100000001b3
    }
    return String(format: "fnv64=%016llx", h)
}

func usage() -> Never {
    let txt = """
    Usage:
      brother-card-cli detect
      brother-card-cli read-pec [--out FILE]
      brother-card-cli read-pec-repeat N
      brother-card-cli dump-region OFFSET LENGTH [--out FILE]
      brother-card-cli scan-flash               # walk known regions, fingerprint each
      brother-card-cli write-verify FILE        # write card binary, read back full flash, byte-compare
      brother-card-cli read-full [--out FILE]   # read full 128KB flash in chunks
      brother-card-cli decode-card              # read card + decode PEC + report stitch summary
      brother-card-cli decode-file FILE         # same, but from a saved binary
      brother-card-cli build-write-verify PESORPEC TEMPLATE
                                                # extract PEC, splice into template, write+verify
    """
    print(txt)
    exit(2)
}

// Trim the PEC region of a card binary down to the stitch stream.
// Mirrors CardWriter.swift::trimToEnd: scan for the 16-byte PEC card header
// (00 F0 W H E0 01 B0 01 …), then return everything after it. The decoder is
// responsible for stopping at the real end of stitches (first 0xFF at a stitch
// boundary).
func trimPECStream(_ data: Data) -> Data {
    var headerStart: Int? = nil
    if data.count >= 16 {
        for i in 0..<(data.count - 10) {
            if data[i] == 0x00, data[i + 1] == 0xF0,
               data[i + 6] == 0xE0, data[i + 7] == 0x01,
               data[i + 8] == 0xB0, data[i + 9] == 0x01 {
                headerStart = i
                break
            }
        }
    }
    let streamStart = headerStart.map { $0 + 16 } ?? 0
    return streamStart < data.count ? Data(data[streamStart...]) : Data()
}

// Mirror of PECDecoder.decode (which lives in the app target, not visible here).
struct CLIStitch { let x: Double; let y: Double; let isJump: Bool }
func decodePEC(_ data: Data) -> [CLIStitch] {
    func signed7(_ v: Int) -> Int  { v > 63 ? v - 128 : v }
    func signed12(_ v: Int) -> Int { v > 0x7FF ? v - 0x1000 : v }
    var out: [CLIStitch] = []
    var x = 0.0, y = 0.0
    var i = data.startIndex
    let end = data.endIndex
    while i < end {
        let b1 = Int(data[i])
        if b1 == 0xFF { break }
        guard let i1 = data.index(i, offsetBy: 1, limitedBy: end), i1 < end else { break }
        let b2 = Int(data[i1])
        if b1 == 0xFE && b2 == 0xB0 {
            i = data.index(i, offsetBy: 3, limitedBy: end) ?? end
            continue
        }
        let isJump = (b1 | b2) & 0x10 != 0
        let dx: Double; let afterDx: Data.Index
        if b1 & 0x80 != 0 {
            dx = Double(signed12(((b1 & 0x0F) << 8) | b2))
            afterDx = data.index(i, offsetBy: 2, limitedBy: end) ?? end
        } else { dx = Double(signed7(b1)); afterDx = i1 }
        guard afterDx < end else { break }
        let b3 = Int(data[afterDx])
        let dy: Double; let nextI: Data.Index
        if b3 & 0x80 != 0 {
            guard let afterDy = data.index(afterDx, offsetBy: 1, limitedBy: end), afterDy < end else { break }
            let b4 = Int(data[afterDy])
            dy = Double(signed12(((b3 & 0x0F) << 8) | b4))
            nextI = data.index(afterDy, offsetBy: 1, limitedBy: end) ?? end
        } else {
            dy = Double(signed7(b3))
            nextI = data.index(afterDx, offsetBy: 1, limitedBy: end) ?? end
        }
        x += dx; y += dy
        out.append(CLIStitch(x: x, y: y, isJump: isJump))
        i = nextI
    }
    return out
}

func reportStitches(streamLen rawLen: Int, trimmed: Data) {
    print("PEC region read: \(rawLen) bytes")
    print("Trimmed stream:  \(trimmed.count) bytes (after trim-to-end)")
    if trimmed.isEmpty { print("(empty — no decoded stitches)"); return }
    print("First 32 bytes of trimmed: \(trimmed.prefix(32).map { String(format: "%02x", $0) }.joined(separator: " "))")
    let stitches = decodePEC(trimmed)
    print("Decoded stitches: \(stitches.count)")
    if stitches.isEmpty { return }
    let xs = stitches.map { $0.x }
    let ys = stitches.map { $0.y }
    let xMin = xs.min()!, xMax = xs.max()!
    let yMin = ys.min()!, yMax = ys.max()!
    let jumpCount = stitches.filter { $0.isJump }.count
    print(String(format: "Extents: x∈[%.0f..%.0f] (%.1f mm), y∈[%.0f..%.0f] (%.1f mm)",
                 xMin, xMax, (xMax-xMin)/10, yMin, yMax, (yMax-yMin)/10))
    print("Jumps: \(jumpCount) / \(stitches.count) (\(Int(100*Double(jumpCount)/Double(stitches.count)))%)")
    print("First 8 stitches:")
    for s in stitches.prefix(8) {
        print(String(format: "  (%.0f, %.0f) %@", s.x, s.y, s.isJump ? "JUMP" : "stitch"))
    }
}

// Mirror EmbroideryFile.extractPECStream + CardBinary.build, so the CLI can
// produce the same card binary the SwiftUI app would.
func extractPECStream(from data: Data, ext: String) throws -> Data {
    let stitchStart: Int
    switch ext {
    case "pes":
        guard data.count > 12 else { throw NSError(domain: "PEC", code: 1, userInfo: [NSLocalizedDescriptionKey: "PES too short"]) }
        var v: UInt32 = 0
        _ = withUnsafeMutableBytes(of: &v) { data.copyBytes(to: $0, from: 8..<12) }
        let pecBlockPos = Int(CFSwapInt32LittleToHost(v))
        stitchStart = pecBlockPos + 528
    case "pec":
        stitchStart = 536
    default:
        throw NSError(domain: "PEC", code: 1, userInfo: [NSLocalizedDescriptionKey: "unknown ext \(ext)"])
    }
    guard stitchStart < data.count else {
        throw NSError(domain: "PEC", code: 1, userInfo: [NSLocalizedDescriptionKey: "stitchStart out of bounds"])
    }
    // End marker only counts at a stitch boundary (see EmbroideryFile.sliceStitchStream).
    var i = stitchStart
    while i < data.count {
        if data[i] == 0xFF { i = min(i + 2, data.count); break }
        if data[i] == 0xFE, i + 1 < data.count, data[i + 1] == 0xB0 { i += 3; continue }
        for _ in 0..<2 where i < data.count {
            i += data[i] & 0x80 != 0 ? 2 : 1
        }
    }
    return data[stitchStart..<min(i, data.count)]
}

// Mirror of CardBinary.pecCardHeader / pecBounds (the SwiftUI app target's models
// aren't visible to the CLI target).
func cliPECBounds(_ pecStream: Data) -> (w: Int, h: Int, sx: Int, sy: Int) {
    func signed7(_ v: Int) -> Int  { v > 63 ? v - 128 : v }
    func signed12(_ v: Int) -> Int { v > 0x7FF ? v - 0x1000 : v }
    var x = 0, y = 0
    var minX = 0, maxX = 0, minY = 0, maxY = 0
    var firstX = 0, firstY = 0
    var seen = false
    var i = pecStream.startIndex
    let end = pecStream.endIndex
    while i < end {
        guard let i1 = pecStream.index(i, offsetBy: 1, limitedBy: end), i1 < end else { break }
        let b1 = Int(pecStream[i]); let b2 = Int(pecStream[i1])
        if b1 == 0xFF && b2 == 0x00 { break }
        if b1 == 0xFE && b2 == 0xB0 {
            i = pecStream.index(i, offsetBy: 3, limitedBy: end) ?? end; continue
        }
        var dx: Int; var afterDx: Data.Index
        if b1 & 0x80 != 0 {
            dx = signed12(((b1 & 0x0F) << 8) | b2)
            afterDx = pecStream.index(i, offsetBy: 2, limitedBy: end) ?? end
        } else { dx = signed7(b1); afterDx = i1 }
        guard afterDx < end else { break }
        let b3 = Int(pecStream[afterDx])
        var dy: Int; var nextI: Data.Index
        if b3 & 0x80 != 0 {
            guard let afterDy = pecStream.index(afterDx, offsetBy: 1, limitedBy: end), afterDy < end else { break }
            let b4 = Int(pecStream[afterDy])
            dy = signed12(((b3 & 0x0F) << 8) | b4)
            nextI = pecStream.index(afterDy, offsetBy: 1, limitedBy: end) ?? end
        } else { dy = signed7(b3); nextI = pecStream.index(afterDx, offsetBy: 1, limitedBy: end) ?? end }
        x += dx; y += dy
        if !seen {
            minX = x; maxX = x; minY = y; maxY = y
            firstX = x; firstY = y; seen = true
        } else {
            if x < minX { minX = x }; if x > maxX { maxX = x }
            if y < minY { minY = y }; if y > maxY { maxY = y }
        }
        i = nextI
    }
    return (w: maxX - minX, h: maxY - minY, sx: firstX - minX, sy: firstY - minY)
}

func cliPECCardHeader(_ pecStream: Data) -> Data {
    let b = cliPECBounds(pecStream)
    var h = Data(count: 16)
    h[0] = 0x00; h[1] = 0xF0
    let w = max(0, b.w) & 0xFFFF
    let ht = max(0, b.h) & 0xFFFF
    h[2] = UInt8(w & 0xFF);  h[3] = UInt8((w >> 8) & 0xFF)
    h[4] = UInt8(ht & 0xFF); h[5] = UInt8((ht >> 8) & 0xFF)
    h[6] = 0xE0; h[7] = 0x01; h[8] = 0xB0; h[9] = 0x01
    // Bytes [10..15]: start offset. Set to 0,0 — empirically verified to render
    // centered for self-anchored PEC streams (Ink/Stitch output). See CardBinary.
    _ = b
    h[10] = 0x90; h[11] = 0x00
    h[12] = 0x90; h[13] = 0x00
    h[14] = 0x00; h[15] = 0x00
    return h
}

// Mirror of LCDThumbnail in the SwiftUI target. Format verified empirically:
// 32×25 1-bit, LSB-first, 4 thumbnail bytes + 2 frame bytes per 6-byte row,
// duplicated at clusters 0x191ea and 0x192ce.
struct CLIStitchPoint { let x: Double; let y: Double; let isJump: Bool }
func cliDecodePEC(_ stream: Data) -> [CLIStitchPoint] {
    func signed7(_ v: Int) -> Int  { v > 63 ? v - 128 : v }
    func signed12(_ v: Int) -> Int { v > 0x7FF ? v - 0x1000 : v }
    var out: [CLIStitchPoint] = []
    var x = 0.0, y = 0.0
    var i = stream.startIndex
    let end = stream.endIndex
    while i < end {
        guard let i1 = stream.index(i, offsetBy: 1, limitedBy: end), i1 < end else { break }
        let b1 = Int(stream[i]); let b2 = Int(stream[i1])
        if b1 == 0xFF && b2 == 0x00 { break }
        if b1 == 0xFE && b2 == 0xB0 {
            i = stream.index(i, offsetBy: 3, limitedBy: end) ?? end; continue
        }
        let isJump = (b1 | b2) & 0x10 != 0
        let dx: Double; let afterDx: Data.Index
        if b1 & 0x80 != 0 {
            dx = Double(signed12(((b1 & 0x0F) << 8) | b2))
            afterDx = stream.index(i, offsetBy: 2, limitedBy: end) ?? end
        } else { dx = Double(signed7(b1)); afterDx = i1 }
        guard afterDx < end else { break }
        let b3 = Int(stream[afterDx])
        let dy: Double; let nextI: Data.Index
        if b3 & 0x80 != 0 {
            guard let afterDy = stream.index(afterDx, offsetBy: 1, limitedBy: end), afterDy < end else { break }
            let b4 = Int(stream[afterDy])
            dy = Double(signed12(((b3 & 0x0F) << 8) | b4))
            nextI = stream.index(afterDy, offsetBy: 1, limitedBy: end) ?? end
        } else { dy = Double(signed7(b3)); nextI = stream.index(afterDx, offsetBy: 1, limitedBy: end) ?? end }
        x += dx; y += dy
        out.append(CLIStitchPoint(x: x, y: y, isJump: isJump))
        i = nextI
    }
    return out
}

func cliRasterizeThumbnail(_ pecStream: Data) -> Data {
    let W = 32, H = 25
    let stitches = cliDecodePEC(pecStream)
    guard !stitches.isEmpty else { return Data(repeating: 0, count: H * 4) }
    let xs = stitches.map { $0.x }, ys = stitches.map { $0.y }
    let minX = xs.min()!, maxX = xs.max()!, minY = ys.min()!, maxY = ys.max()!
    let bboxW = Swift.max(maxX - minX, 1.0), bboxH = Swift.max(maxY - minY, 1.0)
    let scale = Swift.min(Double(W - 2) / bboxW, Double(H - 2) / bboxH)
    let dx = (Double(W) - bboxW * scale) / 2, dy = (Double(H) - bboxH * scale) / 2

    var px = [[Bool]](repeating: [Bool](repeating: false, count: W), count: H)
    func set(_ x: Int, _ y: Int) { if x >= 0 && x < W && y >= 0 && y < H { px[y][x] = true } }
    func line(_ a: (Int, Int), _ b: (Int, Int)) {
        var (x0, y0) = a; let (x1, y1) = b
        let adx = abs(x1 - x0), sx = x0 < x1 ? 1 : -1
        let ady = -abs(y1 - y0), sy = y0 < y1 ? 1 : -1
        var err = adx + ady
        while true {
            set(x0, y0)
            if x0 == x1 && y0 == y1 { break }
            let e2 = 2 * err
            if e2 >= ady { err += ady; x0 += sx }
            if e2 <= adx { err += adx; y0 += sy }
        }
    }
    func clamp(_ v: Int, _ lo: Int, _ hi: Int) -> Int { v < lo ? lo : (v > hi ? hi : v) }

    var prev: (Int, Int)? = nil
    for s in stitches {
        let cx = clamp(Int((s.x - minX) * scale + dx), 0, W - 1)
        let cy = clamp(Int((s.y - minY) * scale + dy), 0, H - 1)
        if !s.isJump, let p = prev { line(p, (cx, cy)) } else { set(cx, cy) }
        prev = (cx, cy)
    }
    var out = Data(count: H * 4)
    for y in 0..<H {
        for byteIdx in 0..<4 {
            var b: UInt8 = 0
            for bit in 0..<8 {
                if px[y][byteIdx * 8 + bit] { b |= UInt8(1 << bit) }
            }
            out[y * 4 + byteIdx] = b
        }
    }
    return out
}

func cliSpliceThumbnail(_ card: inout Data, thumbnail: Data) {
    precondition(thumbnail.count == 25 * 4)
    for clusterStart in [0x191ea, 0x192ce] {
        for row in 0..<25 {
            let dst = clusterStart + row * 6
            let src = row * 4
            card[dst..<(dst + 4)] = thumbnail[src..<(src + 4)]
        }
    }
}

func buildCardBinary(pecStream: Data, template: Data) throws -> Data {
    let templateSize = 103_642
    let pecOffset = 0x019390
    let flashCapacity = 131_072
    let maxPECSize = flashCapacity - pecOffset

    let header = cliPECCardHeader(pecStream)
    let total = header + pecStream

    guard total.count <= maxPECSize else {
        throw NSError(domain: "PEC", code: 2, userInfo: [NSLocalizedDescriptionKey:
            "PEC payload too large (\(total.count) > \(maxPECSize))"])
    }
    guard template.count == templateSize else {
        throw NSError(domain: "PEC", code: 2, userInfo: [NSLocalizedDescriptionKey:
            "template wrong size (\(template.count) ≠ \(templateSize))"])
    }
    var card = template
    let totalSize = max(templateSize, pecOffset + total.count)
    if totalSize > card.count {
        card.append(Data(repeating: 0xFF, count: totalSize - card.count))
    }
    card.replaceSubrange(pecOffset..<totalSize, with: Data(repeating: 0xFF, count: totalSize - pecOffset))
    card.replaceSubrange(pecOffset..<(pecOffset + total.count), with: total)

    let thumbnail = cliRasterizeThumbnail(pecStream)
    cliSpliceThumbnail(&card, thumbnail: thumbnail)
    print("  computed PEC header: \(header.map { String(format: "%02x", $0) }.joined(separator: " "))")
    print("  rasterized thumbnail: \(thumbnail.count) bytes (32×25 LSB-first)")
    let b = cliPECBounds(pecStream)
    print(String(format: "  bounds: W=%d (%.1f mm)  H=%d (%.1f mm)  start=(%d, %d)",
                 b.w, Double(b.w)/10, b.h, Double(b.h)/10, b.sx, b.sy))
    return card
}

// Read full 128KB flash by chunking through readFlash. Single-shot reads of 131072
// may exceed the device's per-command limit, so we go 8KB at a time.
func readFullFlash(_ drv: BrotherUSBDriver) throws -> Data {
    let chunkSize: UInt32 = 8192
    let total: UInt32 = 131072
    var result = Data(capacity: Int(total))
    var offset: UInt32 = 0
    while offset < total {
        let len = min(chunkSize, total - offset)
        let chunk = try drv.readFlash(at: offset, length: len)
        guard chunk.count == Int(len) else {
            throw NSError(domain: "BrotherUSB", code: 30,
                userInfo: [NSLocalizedDescriptionKey: "short read at 0x\(String(offset, radix:16)): got \(chunk.count) of \(len)"])
        }
        result.append(chunk)
        offset += len
    }
    return result
}

// MARK: - Commands

func cmdDetect() {
    if BrotherUSBDriver.isDevicePresent() {
        print("Device present (VID 04F9:21xx)")
    } else {
        print("Device NOT present")
        exit(1)
    }

    let drv = BrotherUSBDriver()
    do {
        try drv.open()
        defer { drv.close() }
        try drv.initProtocol()
        print("Open + initProtocol OK")
    } catch {
        die("open/init failed: \(error.localizedDescription)")
    }
}

func cmdReadPEC(outPath: String?) {
    let drv = BrotherUSBDriver()
    let t0 = Date()
    let raw: Data
    do {
        try drv.open()
        defer { drv.close() }
        raw = try drv.readCardPEC()
    } catch {
        die("readCardPEC failed: \(error.localizedDescription)")
    }
    let dt = Date().timeIntervalSince(t0)

    print("Read \(raw.count) bytes in \(String(format: "%.2f", dt))s")
    print("Fingerprint: \(sha256Hex(raw))")

    // Find FF 00 terminator
    var ffIdx: Int? = nil
    for i in 0..<(raw.count - 1) {
        if raw[i] == 0xFF && raw[i + 1] == 0x00 { ffIdx = i; break }
    }
    if let i = ffIdx {
        print("FF 00 terminator at offset 0x\(String(i, radix: 16)) (\(i) bytes from PEC start)")
    } else {
        print("FF 00 terminator NOT found in 27,760-byte read")
    }
    print("First 96 bytes:")
    hexdump(raw.prefix(96), maxRows: 6)

    if let p = outPath {
        try? raw.write(to: URL(fileURLWithPath: p))
        print("Saved → \(p)")
    }
}

func cmdReadPECRepeat(_ n: Int) {
    var fingerprints: [String] = []
    var times: [TimeInterval] = []
    for i in 1...n {
        let drv = BrotherUSBDriver()
        let t0 = Date()
        do {
            try drv.open()
            defer { drv.close() }
            let raw = try drv.readCardPEC()
            let dt = Date().timeIntervalSince(t0)
            times.append(dt)
            let fp = sha256Hex(raw)
            fingerprints.append(fp)
            print("[\(i)/\(n)] \(raw.count) bytes  \(String(format: "%.2fs", dt))  \(fp)")
        } catch {
            print("[\(i)/\(n)] FAILED: \(error.localizedDescription)")
            fingerprints.append("ERR")
        }
        Thread.sleep(forTimeInterval: 0.3)
    }
    let unique = Set(fingerprints)
    print("---")
    print("Unique fingerprints: \(unique.count) / \(n)")
    if unique.count == 1 && !fingerprints.contains("ERR") {
        print("✓ Reads are byte-stable")
    } else {
        print("✗ Reads vary — fingerprints:")
        for fp in unique { print("  \(fp)") }
    }
    if !times.isEmpty {
        let avg = times.reduce(0, +) / Double(times.count)
        print("Avg time: \(String(format: "%.2fs", avg))  min: \(String(format: "%.2fs", times.min()!))  max: \(String(format: "%.2fs", times.max()!))")
    }
}

func cmdDumpRegion(offsetStr: String, lengthStr: String, outPath: String?) {
    func parseInt(_ s: String) -> UInt32? {
        if s.hasPrefix("0x") { return UInt32(s.dropFirst(2), radix: 16) }
        return UInt32(s)
    }
    guard let off = parseInt(offsetStr), let len = parseInt(lengthStr) else {
        die("invalid OFFSET/LENGTH")
    }
    let drv = BrotherUSBDriver()
    let raw: Data
    do {
        try drv.open()
        defer { drv.close() }
        try drv.initProtocol()
        raw = try drv.readFlash(at: off, length: len)
    } catch {
        die("dump-region failed: \(error.localizedDescription)")
    }
    print("Read 0x\(String(off, radix: 16)) len=\(len): got \(raw.count) bytes")
    print("Fingerprint: \(sha256Hex(raw))")
    print("First 96 bytes:")
    hexdump(raw.prefix(96), maxRows: 6)
    if let p = outPath {
        try? raw.write(to: URL(fileURLWithPath: p))
        print("Saved → \(p)")
    }
}

func cmdScanFlash() {
    // Walk through the known-significant regions of a card binary and fingerprint each.
    // Lets us see at a glance which regions match the original 'i' template.
    struct Region { let off: UInt32; let len: UInt32; let label: String }
    let regions: [Region] = [
        Region(off: 0x00000, len: 256,  label: "header (Brother copyright)"),
        Region(off: 0x00100, len: 32,   label: "activation 'brother_sewing'"),
        Region(off: 0x00150, len: 256,  label: "header tail"),
        Region(off: 0x04040, len: 256,  label: "stitch block A"),
        Region(off: 0x06320, len: 256,  label: "stitch block B"),
        Region(off: 0x081f0, len: 256,  label: "stitch block C"),
        Region(off: 0x0a0c0, len: 256,  label: "stitch block D"),
        Region(off: 0x0e2a0, len: 288,  label: "LCD bitmap (48x48)"),
        Region(off: 0x10170, len: 288,  label: "LCD bitmap 2"),
        Region(off: 0x12040, len: 288,  label: "LCD bitmap 3"),
        Region(off: 0x13f10, len: 288,  label: "LCD bitmap 4"),
        Region(off: 0x15de0, len: 288,  label: "LCD bitmap 5"),
        Region(off: 0x17cb0, len: 288,  label: "LCD bitmap 6"),
        Region(off: 0x19390, len: 512,  label: "PEC stream start"),
    ]

    let drv = BrotherUSBDriver()
    do {
        try drv.open()
        defer { drv.close() }
        try drv.initProtocol()
        for r in regions {
            do {
                let data = try drv.readFlash(at: r.off, length: r.len)
                let fp = sha256Hex(data)
                print(String(format: "0x%06x  %4d B  %@  %@", r.off, r.len, fp, r.label))
            } catch {
                print(String(format: "0x%06x  %4d B  ERR  %@ (%@)", r.off, r.len, r.label, error.localizedDescription))
            }
        }
    } catch {
        die("open/init failed: \(error.localizedDescription)")
    }
}

// MARK: - Entry

let args = CommandLine.arguments
if args.count < 2 { usage() }

switch args[1] {
case "detect":
    cmdDetect()

case "read-pec":
    var out: String? = nil
    var i = 2
    while i < args.count {
        if args[i] == "--out", i + 1 < args.count { out = args[i + 1]; i += 2 }
        else { i += 1 }
    }
    cmdReadPEC(outPath: out)

case "read-pec-repeat":
    guard args.count >= 3, let n = Int(args[2]), n > 0 else { die("read-pec-repeat needs a positive integer N") }
    cmdReadPECRepeat(n)

case "dump-region":
    guard args.count >= 4 else { usage() }
    var out: String? = nil
    var i = 4
    while i < args.count {
        if args[i] == "--out", i + 1 < args.count { out = args[i + 1]; i += 2 }
        else { i += 1 }
    }
    cmdDumpRegion(offsetStr: args[2], lengthStr: args[3], outPath: out)

case "scan-flash":
    cmdScanFlash()

case "read-full":
    var out: String? = nil
    var i = 2
    while i < args.count {
        if args[i] == "--out", i + 1 < args.count { out = args[i + 1]; i += 2 }
        else { i += 1 }
    }
    let drv = BrotherUSBDriver()
    do {
        try drv.open()
        defer { drv.close() }
        try drv.initProtocol()
        let t0 = Date()
        let raw = try readFullFlash(drv)
        let dt = Date().timeIntervalSince(t0)
        print("Read full flash: \(raw.count) bytes in \(String(format: "%.2f", dt))s")
        print("Fingerprint: \(sha256Hex(raw))")
        if let p = out { try raw.write(to: URL(fileURLWithPath: p)); print("Saved → \(p)") }
    } catch {
        die("read-full failed: \(error.localizedDescription)")
    }

case "build-write-verify":
    guard args.count >= 4 else { usage() }
    let pecPath = args[2]
    let templatePath = args[3]
    guard let pecFile = try? Data(contentsOf: URL(fileURLWithPath: pecPath)) else {
        die("cannot read \(pecPath)")
    }
    guard let template = try? Data(contentsOf: URL(fileURLWithPath: templatePath)) else {
        die("cannot read \(templatePath)")
    }
    let ext = (pecPath as NSString).pathExtension.lowercased()
    do {
        let stream = try extractPECStream(from: pecFile, ext: ext)
        print("PEC source: \(pecPath) → stream \(stream.count) bytes (ext=\(ext))")
        let card = try buildCardBinary(pecStream: stream, template: template)
        print("Built card binary: \(card.count) bytes (template + PEC)")
        let outPath = "/tmp/built_card_\(ProcessInfo.processInfo.processIdentifier).bin"
        try card.write(to: URL(fileURLWithPath: outPath))
        print("Saved built binary → \(outPath)")
        print("(Writing built binary + production verifyCard)")
        let drv = BrotherUSBDriver()
        try drv.open()
        defer { drv.close() }
        let t0 = Date()
        try drv.writeCard(card,
            logBlock: { msg in print("  \(msg)") },
            phaseBlock: { _, _ in })
        print("Write took \(String(format: "%.1f", Date().timeIntervalSince(t0)))s")
        let tv = Date()
        try drv.verifyCard(against: card)
        print("✓ verifyCard(against:) byte-exact in \(String(format: "%.1f", Date().timeIntervalSince(tv)))s")
    } catch {
        die("build-write-verify failed: \(error.localizedDescription)")
    }
    exit(0)

case "decode-card":
    let drv = BrotherUSBDriver()
    do {
        try drv.open()
        defer { drv.close() }
        let raw = try drv.readCardPEC()
        let trimmed = trimPECStream(raw)
        reportStitches(streamLen: raw.count, trimmed: trimmed)
    } catch {
        die("decode-card failed: \(error.localizedDescription)")
    }

case "decode-file":
    guard args.count >= 3 else { usage() }
    let path = args[2]
    guard let data = try? Data(contentsOf: URL(fileURLWithPath: path)) else {
        die("cannot read \(path)")
    }
    // Extract PEC region from a 128 KB flash dump, then trim+decode.
    let pecOffset = 0x019390
    let pecRegion: Data
    if data.count >= pecOffset + 2 {
        pecRegion = Data(data[pecOffset..<data.count])  // re-base to startIndex 0
    } else {
        pecRegion = data
    }
    let trimmed = trimPECStream(pecRegion)
    reportStitches(streamLen: pecRegion.count, trimmed: trimmed)

case "write-verify":
    guard args.count >= 3 else { usage() }
    let path = args[2]
    guard let cardData = try? Data(contentsOf: URL(fileURLWithPath: path)) else {
        die("cannot read \(path)")
    }
    print("Source: \(path) (\(cardData.count) bytes)")
    let drv = BrotherUSBDriver()
    do {
        try drv.open()
        defer { drv.close() }
        let t0 = Date()
        try drv.writeCard(cardData,
            logBlock: { msg in print("  \(msg)") },
            phaseBlock: { _, _ in })
        print("Write took \(String(format: "%.1f", Date().timeIntervalSince(t0)))s")
        let tv = Date()
        try drv.verifyCard(against: cardData)
        print("✓ verifyCard(against:) byte-exact in \(String(format: "%.1f", Date().timeIntervalSince(tv)))s")
    } catch {
        die("write-verify failed: \(error.localizedDescription)")
    }

default:
    usage()
}
