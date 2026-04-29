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
        default:
            return .invalid("Format non reconnu")
        }
    }

    var isValid: Bool { if case .valid = validationState { return true }; return false }

    // MARK: - PEC stream extraction

    func extractPECStream() throws -> Data {
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        let stitchStart: Int
        switch ext {
        case "pes":
            guard data.count > 12 else { throw AppError.invalidFile("Fichier PES trop court") }
            let pecBlockPos = Int(data.readUInt32LE(at: 8))
            stitchStart = pecBlockPos + 528
        case "pec":
            stitchStart = 536
        default:
            throw AppError.invalidFile("Extension non reconnue: \(ext)")
        }
        guard stitchStart < data.count else { throw AppError.invalidFile("Offset PEC hors limites") }

        // Find FF 00 end marker
        var endIdx = stitchStart
        while endIdx + 1 < data.count {
            if data[endIdx] == 0xFF && data[endIdx + 1] == 0x00 { endIdx += 2; break }
            endIdx += 1
        }
        return data[stitchStart..<endIdx]
    }

    // MARK: - Decoded stitches for preview

    var decodedStitches: [Stitch] {
        guard isValid, let stream = try? extractPECStream() else { return [] }
        return PECDecoder.decode(stream)
    }
}

// MARK: - Errors

enum AppError: LocalizedError {
    case invalidFile(String)
    case streamTooLong(Int, Int)
    case usbError(String)

    var errorDescription: String? {
        switch self {
        case .invalidFile(let msg):       return "Fichier invalide : \(msg)"
        case .streamTooLong(let g, let m): return "Flux PEC trop long (\(g) octets, max \(m))"
        case .usbError(let msg):          return "Erreur USB : \(msg)"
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
