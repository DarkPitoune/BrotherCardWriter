import Foundation

enum InkStitchConverter {
    static let timeout: TimeInterval = 120

    static var executableURL: URL? {
        let url = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(
            "Library/Application Support/org.inkscape.Inkscape/config/inkscape/extensions/"
            + "inkstitch/inkstitch.app/Contents/MacOS/inkstitch"
        )
        return FileManager.default.isExecutableFile(atPath: url.path) ? url : nil
    }

    /// Runs Ink/Stitch's own PEC exporter on the SVG, so the stitch parameters the user
    /// set in Inkscape are honoured. Returns a complete `#PEC0001` file.
    static func convertToPEC(svgURL: URL) async throws -> Data {
        guard let exe = executableURL else { throw AppError.inkStitchMissing }
        return try await withCheckedThrowingContinuation { cont in
            DispatchQueue.global(qos: .userInitiated).async {
                do { cont.resume(returning: try run(exe, svgURL)) }
                catch { cont.resume(throwing: error) }
            }
        }
    }

    private static func run(_ exe: URL, _ svgURL: URL) throws -> Data {
        let fm = FileManager.default
        let outURL = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".pec")
        fm.createFile(atPath: outURL.path, contents: nil)
        defer { try? fm.removeItem(at: outURL) }

        // stdout goes to a file rather than a pipe: reading two pipes sequentially
        // deadlocks once the unread one fills its buffer.
        let out = try FileHandle(forWritingTo: outURL)
        defer { try? out.close() }
        let err = Pipe()

        let process = Process()
        process.executableURL = exe
        process.arguments = ["--extension=output", "--format=pec", svgURL.path]
        process.standardOutput = out
        process.standardError = err
        try process.run()

        var timedOut = false
        let watchdog = DispatchWorkItem {
            if process.isRunning { timedOut = true; process.terminate() }
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: watchdog)
        let errData = err.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        watchdog.cancel()

        if timedOut {
            throw AppError.inkStitch("délai dépassé (\(Int(timeout)) s)")
        }
        guard process.terminationReason == .exit, process.terminationStatus == 0 else {
            let stderr = String(data: errData, encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let lastLines = stderr.split(separator: "\n").suffix(3).joined(separator: "\n")
            throw AppError.inkStitch(lastLines.isEmpty
                ? "échec de la conversion (code \(process.terminationStatus))"
                : lastLines)
        }

        let data = try Data(contentsOf: outURL)
        guard data.starts(with: Array("#PEC".utf8)) else {
            throw AppError.inkStitch("sortie PEC invalide")
        }
        return data
    }
}
