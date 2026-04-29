import Foundation

// LCD thumbnail rasterizer. Produces the design-specific bitmap bytes that PE-Design
// (and presumably the PE-190D's LCD) render as the design preview.
//
// Format (verified empirically against 4 PE-Design ground-truth dumps on 2026-04-29):
// - 32 pixels wide × 25 rows tall, 1 bit per pixel, LSB-first within each byte.
// - Stored as 4 thumbnail bytes immediately followed by 2 frame bytes per row,
//   for a 6-byte row stride totalling 150 bytes for the 25 rows of thumbnail
//   data (frame bytes are constants from the template and must be preserved).
// - Two copies are present per card, at clusters 0x191ea..0x19284 and 0x192ce..0x19368.
enum LCDThumbnail {
    static let width  = 32
    static let height = 25
    static let rowStride = 6   // 4 thumbnail bytes + 2 frame bytes
    static let cluster1Offset = 0x191ea
    static let cluster2Offset = 0x192ce
    static let clusterByteSize = height * rowStride  // 150 bytes

    /// Rasterize a PEC stream into 25 rows × 4 bytes of thumbnail data (LSB-first).
    /// Returns 100 bytes of pure thumbnail; caller is responsible for splicing
    /// each 4-byte row into the card binary, leaving the 2 frame bytes intact.
    static func rasterize(pecStream: Data) -> Data {
        let stitches = PECDecoder.decode(pecStream)
        guard !stitches.isEmpty else {
            return Data(repeating: 0, count: height * 4)
        }

        // Compute bbox in PEC units (0.1 mm per unit).
        let xs = stitches.map { $0.x }
        let ys = stitches.map { $0.y }
        let minX: Double = xs.min()!; let maxX: Double = xs.max()!
        let minY: Double = ys.min()!; let maxY: Double = ys.max()!
        let bboxW: Double = Swift.max(maxX - minX, 1.0)
        let bboxH: Double = Swift.max(maxY - minY, 1.0)

        // Aspect-preserving fit into a slightly inset thumbnail box (1 px margin).
        let pixelW: Double = Double(width  - 2)
        let pixelH: Double = Double(height - 2)
        let scale: Double = Swift.min(pixelW / bboxW, pixelH / bboxH)
        let dx: Double = (Double(width)  - bboxW * scale) / 2
        let dy: Double = (Double(height) - bboxH * scale) / 2

        var pixels = [[Bool]](repeating: [Bool](repeating: false, count: width), count: height)

        // Plot stitches as straight lines between consecutive non-jump stitches.
        // (Jumps mean the thread isn't sewing, so we don't draw them.)
        var prev: (Int, Int)? = nil
        for s in stitches {
            let px = Int((s.x - minX) * scale + dx)
            let py = Int((s.y - minY) * scale + dy)
            let cur = (clamp(px, 0, width - 1), clamp(py, 0, height - 1))
            if !s.isJump, let p = prev {
                drawLine(from: p, to: cur, into: &pixels)
            } else {
                if cur.0 >= 0 && cur.0 < width && cur.1 >= 0 && cur.1 < height {
                    pixels[cur.1][cur.0] = true
                }
            }
            prev = cur
        }

        // Pack rows into 4 bytes each, LSB-first.
        var out = Data(count: height * 4)
        for y in 0..<height {
            for byteIdx in 0..<4 {
                var b: UInt8 = 0
                for bit in 0..<8 {
                    let x = byteIdx * 8 + bit
                    if pixels[y][x] {
                        b |= UInt8(1 << bit)  // LSB-first
                    }
                }
                out[y * 4 + byteIdx] = b
            }
        }
        return out
    }

    /// Splice rasterized thumbnail rows into the card's two LCD clusters,
    /// preserving the 2 frame bytes at the end of each 6-byte row.
    static func splice(into card: inout Data, thumbnail: Data) {
        precondition(thumbnail.count == height * 4)
        for clusterStart in [cluster1Offset, cluster2Offset] {
            for row in 0..<height {
                let dst = clusterStart + row * rowStride
                let src = row * 4
                card[dst..<(dst + 4)] = thumbnail[src..<(src + 4)]
                // bytes [dst+4, dst+5] left untouched (frame).
            }
        }
    }

    // MARK: - helpers

    private static func clamp(_ v: Int, _ lo: Int, _ hi: Int) -> Int {
        return v < lo ? lo : (v > hi ? hi : v)
    }

    /// Bresenham line, 1-bit framebuffer.
    private static func drawLine(from a: (Int, Int), to b: (Int, Int), into pixels: inout [[Bool]]) {
        var (x0, y0) = a
        let (x1, y1) = b
        let dx = abs(x1 - x0); let sx = x0 < x1 ? 1 : -1
        let dy = -abs(y1 - y0); let sy = y0 < y1 ? 1 : -1
        var err = dx + dy
        while true {
            if x0 >= 0 && x0 < width && y0 >= 0 && y0 < height { pixels[y0][x0] = true }
            if x0 == x1 && y0 == y1 { break }
            let e2 = 2 * err
            if e2 >= dy { err += dy; x0 += sx }
            if e2 <= dx { err += dx; y0 += sy }
        }
    }
}
