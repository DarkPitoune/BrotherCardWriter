import Foundation

struct EmbroideryFile: Identifiable, Hashable {
    let id = UUID()
    let url: URL

    var name: String { url.lastPathComponent }
    var ext:  String { url.pathExtension.lowercased() }

    enum ValidationState {
        case valid, invalid(String), unread
    }

    var validationState: ValidationState {
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { return .unread }
        let magic = String(bytes: data.prefix(4), encoding: .ascii) ?? ""
        switch ext {
        case "pes":
            guard data.count > 12   else { return .invalid("Fichier trop court") }
            guard magic.hasPrefix("#PES") else { return .invalid("En-tête PES invalide") }
            return .valid
        case "pec":
            guard data.count > 540  else { return .invalid("Fichier trop court") }
            guard magic.hasPrefix("#PEC") || magic.hasPrefix("LA:") else {
                return .invalid("En-tête PEC invalide")
            }
            return .valid
        case "svg":
            let head = String(decoding: data.prefix(4096), as: UTF8.self)
            guard head.contains("<svg") else { return .invalid("En-tête SVG invalide") }
            return .valid
        default:
            return .invalid("Format non reconnu")
        }
    }

    var isValid: Bool { if case .valid = validationState { return true }; return false }
    var needsConversion: Bool { ext == "svg" }

    // MARK: - PEC stream extraction

    /// For `.pes` / `.pec` only; SVGs go through `InkStitchConverter` first.
    func extractPECStream() throws -> Data {
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        switch ext {
        case "pes":
            guard data.count > 12 else { throw AppError.invalidFile("Fichier PES trop court") }
            let pecBlockPos = Int(data.readUInt32LE(at: 8))
            return try Self.sliceStitchStream(data, from: pecBlockPos + 528)
        case "pec":
            return try Self.extractPECStream(fromPECFile: data)
        default:
            throw AppError.invalidFile("Extension non reconnue: \(ext)")
        }
    }

    static func extractPECStream(fromPECFile data: Data) throws -> Data {
        try sliceStitchStream(data, from: 536)
    }

    private static func sliceStitchStream(_ data: Data, from stitchStart: Int) throws -> Data {
        guard stitchStart < data.count else { throw AppError.invalidFile("Offset PEC hors limites") }

        // The FF 00 end marker is only meaningful at a stitch boundary: the low
        // byte of a long-form displacement can be 0xFF (e.g. dy = -1 → 0xAF 0xFF),
        // so a byte-by-byte search truncates the design at the next 00.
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
}

// MARK: - Errors

enum AppError: LocalizedError {
    case invalidFile(String)
    case streamTooLong(Int, Int)
    case usbError(String)
    case inkStitchMissing
    case inkStitch(String)

    var errorDescription: String? {
        switch self {
        case .invalidFile(let msg):       return "Fichier invalide : \(msg)"
        case .streamTooLong(let g, let m): return "Flux PEC trop long (\(g) octets, max \(m))"
        case .usbError(let msg):          return "Erreur USB : \(msg)"
        case .inkStitchMissing:
            return "Ink/Stitch introuvable. Installez l'extension Ink/Stitch pour Inkscape (inkstitch.org) pour ouvrir les fichiers SVG."
        case .inkStitch(let msg):         return "Ink/Stitch : \(msg)"
        }
    }
}

private extension Data {
    func readUInt32LE(at offset: Int) -> UInt32 {
        var v: UInt32 = 0
        _ = Swift.withUnsafeMutableBytes(of: &v) { self.copyBytes(to: $0, from: offset..<(offset+4)) }
        return CFSwapInt32LittleToHost(v)
    }
}
