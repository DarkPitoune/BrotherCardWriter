import Foundation

enum CardBinary {
    static let templateSize = 103_642
    static let pecOffset    = 0x019390
    static let flashCapacity = 131_072
    static let pecHeaderSize = 16
    static let maxPECSize   = flashCapacity - pecOffset
    // PE-190D embroidery field, 100 × 100 mm per Brother's spec (not measured on the
    // machine). The card format itself would accept larger extents without complaint.
    static let maxDesignExtent = 1_000

    static func build(from pecStream: Data) throws -> Data {
        let header = pecCardHeader(for: pecStream)
        let total = header + pecStream

        guard total.count <= maxPECSize else {
            throw AppError.streamTooLong(total.count, maxPECSize)
        }

        guard let templateURL = Bundle.main.url(forResource: "card_template", withExtension: "bin"),
              var card = try? Data(contentsOf: templateURL) else {
            throw AppError.invalidFile("Gabarit de carte introuvable")
        }

        guard card.count == templateSize else {
            throw AppError.invalidFile("Gabarit corrompu (\(card.count) octets)")
        }

        let totalSize = max(templateSize, pecOffset + total.count)

        if totalSize > card.count {
            card.append(Data(repeating: 0xFF, count: totalSize - card.count))
        }

        card.replaceSubrange(pecOffset..<totalSize, with: Data(repeating: 0xFF, count: totalSize - pecOffset))
        card.replaceSubrange(pecOffset..<(pecOffset + total.count), with: total)

        // Replace the template's 'i'-design thumbnail with one rasterized from the
        // current PEC stream, so the LCD shows the actual design.
        let thumbnail = LCDThumbnail.rasterize(pecStream: pecStream)
        LCDThumbnail.splice(into: &card, thumbnail: thumbnail)

        return card
    }

    // MARK: - 16-byte card-format PEC header
    //
    // Layout (verified against 4 PE-Design ground-truth dumps: h_line, v_line, sq_2, sq_10):
    //   [0..1]   00 f0                   constant magic
    //   [2..3]   width  (LE u16, 0.1 mm) bbox X extent
    //   [4..5]   height (LE u16, 0.1 mm) bbox Y extent
    //   [6..9]   e0 01 b0 01             constant
    //   [10..11] long-form jump encoding of startX (in 0.1 mm)
    //   [12..13] long-form jump encoding of startY (in 0.1 mm)
    //   [14..15] 00 00                   separator
    //
    // Long-form jump encoding for one coordinate:
    //   byte0 = 0x90 | ((value >> 8) & 0x0F)   // 0x80 long-form, 0x10 JUMP, plus high nibble
    //   byte1 = value & 0xFF                    // low 8 bits (12-bit two's-complement total)
    //
    // PE-Design uses these for design positioning. Wrong values (e.g. left over from a
    // template of a different design) cause cropping in PE-Design's preview.
    static func pecCardHeader(for pecStream: Data) -> Data {
        let bounds = pecBounds(of: pecStream)
        var h = Data(count: pecHeaderSize)
        h[0] = 0x00; h[1] = 0xF0
        let w = max(0, bounds.width)  & 0xFFFF
        let ht = max(0, bounds.height) & 0xFFFF
        h[2] = UInt8(w & 0xFF);  h[3] = UInt8((w >> 8) & 0xFF)
        h[4] = UInt8(ht & 0xFF); h[5] = UInt8((ht >> 8) & 0xFF)
        h[6] = 0xE0; h[7] = 0x01; h[8] = 0xB0; h[9] = 0x01
        // start_x = start_y = 0. Empirically verified against PE-Design preview on
        // 2026-04-29: with (0, 0) the disc design renders centered; (143, 137) shifts
        // it bottom-right; (-143, -137) shifts it top-left. So bytes [10..15] act as
        // a render offset, and 0 is the right value for designs whose PEC stream is
        // self-anchored (e.g. Ink/Stitch output).
        h[10] = 0x90; h[11] = 0x00
        h[12] = 0x90; h[13] = 0x00
        h[14] = 0x00; h[15] = 0x00
        return h
    }

    struct PECBounds { let width: Int; let height: Int; let startX: Int; let startY: Int }

    static func pecBounds(of pecStream: Data) -> PECBounds {
        let stitches = PECDecoder.decode(pecStream)
        guard !stitches.isEmpty else { return PECBounds(width: 0, height: 0, startX: 0, startY: 0) }
        let xs = stitches.map { $0.x }
        let ys = stitches.map { $0.y }
        let minX = xs.min()!; let maxX = xs.max()!
        let minY = ys.min()!; let maxY = ys.max()!
        let firstX = stitches[0].x - minX
        let firstY = stitches[0].y - minY
        return PECBounds(
            width:  Int(maxX - minX),
            height: Int(maxY - minY),
            startX: Int(firstX),
            startY: Int(firstY)
        )
    }
}
