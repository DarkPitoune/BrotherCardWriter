import Foundation

struct Stitch {
    let x: Double
    let y: Double
    let isJump: Bool
    let colorIndex: Int  // 0-based color-group index. Increments at each FE B0 token.
}

enum PECDecoder {
    /// Decode a raw PEC stitch stream (starting at the first stitch byte) into stitch coordinates.
    /// 1 PEC unit = 0.1 mm.
    static func decode(_ data: Data) -> [Stitch] {
        var result: [Stitch] = []
        var x = 0.0, y = 0.0
        var colorIndex = 0
        var i = data.startIndex
        let end = data.endIndex

        while i < end {
            let b1 = Int(data[i])

            // 0xFF at a stitch boundary marks end-of-stream — both Inkstitch's
            // FF 00 terminator and PE-Design's FF XX trailer-start. Long-form
            // stitch continuation bytes that happen to be 0xFF are consumed by
            // the previous stitch's parser and never reach this check.
            if b1 == 0xFF { break }

            guard let i1 = data.index(i, offsetBy: 1, limitedBy: end), i1 < end else { break }
            let b2 = Int(data[i1])

            if b1 == 0xFE && b2 == 0xB0 {               // COLOR CHANGE
                colorIndex += 1
                i = data.index(i, offsetBy: 3, limitedBy: end) ?? end
                continue
            }

            let isJump = (b1 | b2) & 0x10 != 0

            // Decode dx
            let dx: Double
            let afterDx: Data.Index
            if b1 & 0x80 != 0 {
                dx = Double(signed12(((b1 & 0x0F) << 8) | b2))
                afterDx = data.index(i, offsetBy: 2, limitedBy: end) ?? end
            } else {
                dx = Double(signed7(b1))
                afterDx = i1
            }

            guard afterDx < end else { break }
            let b3 = Int(data[afterDx])

            // Decode dy
            let dy: Double
            let nextI: Data.Index
            if b3 & 0x80 != 0 {
                guard let afterDy = data.index(afterDx, offsetBy: 1, limitedBy: end), afterDy < end else { break }
                let b4 = Int(data[afterDy])
                dy = Double(signed12(((b3 & 0x0F) << 8) | b4))
                nextI = data.index(afterDy, offsetBy: 1, limitedBy: end) ?? end
            } else {
                dy = Double(signed7(b3))
                nextI = data.index(afterDx, offsetBy: 1, limitedBy: end) ?? end
            }

            x += dx
            y += dy
            result.append(Stitch(x: x, y: y, isJump: isJump, colorIndex: colorIndex))
            i = nextI
        }

        return result
    }

    private static func signed7(_ v: Int) -> Int  { v > 63 ? v - 128 : v }
    private static func signed12(_ v: Int) -> Int { v > 0x7FF ? v - 0x1000 : v }
}
