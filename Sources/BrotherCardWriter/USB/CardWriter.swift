import Foundation
import BrotherUSBDriver

final class CardWriter: @unchecked Sendable {
    private let driver = BrotherUSBDriver()

    func readCard() async throws -> Data {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Data, Error>) in
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    try self.driver.open()
                    defer { self.driver.close() }
                    let raw = try self.driver.readCardPEC()
                    continuation.resume(returning: Self.trimToEnd(raw))
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    private static func trimToEnd(_ data: Data) -> Data {
        // Locate the 16-byte PEC card header by its magic signature:
        //   00 F0 [W lo hi] [H lo hi] E0 01 B0 01 …
        // Single-color cards put it at offset 0 of the slice; multi-color cards
        // shift the whole design block forward (the only 2-color reference dump
        // has it at +233). Scan the slice so either layout is handled. Past the
        // header we hand the rest off to PECDecoder — it stops on the first 0xFF
        // at a stitch boundary, which correctly handles long-form stitches whose
        // continuation byte happens to be 0xFF.
        let bytes = data
        guard bytes.count >= 16 else { return Data() }

        var headerStart: Data.Index? = nil
        var i = bytes.startIndex
        let last = bytes.index(bytes.endIndex, offsetBy: -10)
        while i < last {
            if bytes[i] == 0x00,
               bytes[bytes.index(i, offsetBy: 1)] == 0xF0,
               bytes[bytes.index(i, offsetBy: 6)] == 0xE0,
               bytes[bytes.index(i, offsetBy: 7)] == 0x01,
               bytes[bytes.index(i, offsetBy: 8)] == 0xB0,
               bytes[bytes.index(i, offsetBy: 9)] == 0x01 {
                headerStart = i
                break
            }
            i = bytes.index(after: i)
        }

        let streamStart = headerStart.map { bytes.index($0, offsetBy: CardBinary.pecHeaderSize) } ?? bytes.startIndex
        return Data(bytes[streamStart...])
    }

    func write(
        cardData: Data,
        onLog: @escaping @Sendable (String) -> Void,
        onPhase: @escaping @Sendable (String, Double) -> Void
    ) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    try self.driver.open()
                    defer { self.driver.close() }

                    try self.driver.writeCard(
                        cardData,
                        logBlock: { msg in
                            DispatchQueue.main.async { onLog(msg) }
                        },
                        phaseBlock: { phase, progress in
                            DispatchQueue.main.async { onPhase(phase, progress) }
                        }
                    )

                    DispatchQueue.main.async {
                        onPhase("Vérification…", 0.95)
                        onLog("[6] Vérification octet par octet…")
                    }
                    try self.driver.verifyCard(against: cardData)
                    DispatchQueue.main.async {
                        onLog("  ✓ Carte vérifiée octet par octet")
                        onPhase("Vérifiée ✓", 1.0)
                    }

                    continuation.resume()
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }
}
