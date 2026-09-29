import Foundation

/// A PEC stitch stream ready to go through `CardBinary.build`, with the facts the UI
/// needs to show and to decide whether the write is allowed.
struct PreparedDesign {
    let stream: Data
    let stitches: [Stitch]
    let bounds: CardBinary.PECBounds
    let colorCount: Int
    let isFromSVG: Bool

    init(stream: Data, isFromSVG: Bool) {
        self.stream = stream
        self.stitches = PECDecoder.decode(stream)
        self.bounds = CardBinary.pecBounds(of: stream)
        self.colorCount = (stitches.map(\.colorIndex).max() ?? 0) + 1
        self.isFromSVG = isFromSVG
    }

    var cardBytes: Int { CardBinary.pecHeaderSize + stream.count }
    var cardUsage: Double { Double(cardBytes) / Double(CardBinary.maxPECSize) }

    var sizeDescription: String {
        "\(Self.mm(bounds.width)) × \(Self.mm(bounds.height)) mm"
    }

    /// Why this design must not be written, if anything.
    var issue: String? {
        let limit = CardBinary.maxDesignExtent
        if bounds.width > limit || bounds.height > limit {
            return "Motif trop grand : \(sizeDescription) (max \(Self.mm(limit)) × \(Self.mm(limit)) mm)."
        }
        if isFromSVG && colorCount > 1 {
            return "Le SVG contient \(colorCount) couleurs : seuls les motifs d'une seule couleur sont pris en charge."
        }
        if cardBytes > CardBinary.maxPECSize {
            return AppError.streamTooLong(cardBytes, CardBinary.maxPECSize).errorDescription
        }
        return nil
    }

    private static func mm(_ pecUnits: Int) -> String {
        (Double(pecUnits) / 10).formatted(.number.precision(.fractionLength(0...1)))
    }
}
