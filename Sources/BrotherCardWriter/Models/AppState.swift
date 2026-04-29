import Foundation
import Observation
import BrotherUSBDriver

@Observable
final class AppState {
    var selectedFolder: URL?
    var embroideryFiles: [EmbroideryFile] = []
    var selectedFile: EmbroideryFile?

    var writeLog: [String] = []
    var writePhase: String = ""
    var writeProgress: Double = 0
    var isWriting: Bool = false
    var writeError: String?
    var writeSuccess: Bool = false

    var isCardDetected: Bool = false
    var cardStitches: [Stitch] = []
    var isReadingCard: Bool = false
    var cardReadError: String?

    @ObservationIgnored private var detectionTimer: Timer?
    @ObservationIgnored private var folderWatcher: (any DispatchSourceFileSystemObject)?
    @ObservationIgnored private var folderFD: Int32 = -1
    @ObservationIgnored private var lastDetected: Bool = false

    private static let lastFolderKey = "lastFolderPath"

    init() {
        restoreLastFolder()
        startDetectionPolling()
    }

    deinit {
        detectionTimer?.invalidate()
        folderWatcher?.cancel()
        if folderFD >= 0 { Darwin.close(folderFD) }
    }

    // MARK: - Card detection

    private func startDetectionPolling() {
        detectionTimer = Timer.scheduledTimer(withTimeInterval: 2.5, repeats: true) { [weak self] _ in
            guard let self = self else { return }
            let detected = BrotherUSBDriver.isDevicePresent()
            DispatchQueue.main.async {
                let wasDetected = self.lastDetected
                self.lastDetected = detected
                self.isCardDetected = detected

                if detected && !wasDetected {
                    // Reader just came online (or was online at app launch).
                    // Auto-read so the "Carte actuelle" preview is fresh.
                    self.readCard()
                } else if !detected && wasDetected {
                    // Reader went away — drop the (now-stale) preview.
                    self.cardStitches = []
                    self.cardReadError = nil
                }
            }
        }
        detectionTimer?.fire()
    }

    // MARK: - Folder management

    func loadFolder(_ url: URL) {
        selectedFolder = url
        selectedFile = nil
        writeLog = []
        writePhase = ""
        writeProgress = 0
        writeError = nil
        writeSuccess = false
        UserDefaults.standard.set(url.path, forKey: Self.lastFolderKey)
        reloadFiles()
        watchFolder(url)
    }

    private func restoreLastFolder() {
        guard let path = UserDefaults.standard.string(forKey: Self.lastFolderKey) else { return }
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDir), isDir.boolValue else {
            UserDefaults.standard.removeObject(forKey: Self.lastFolderKey)
            return
        }
        loadFolder(URL(fileURLWithPath: path))
    }

    func reloadFiles() {
        guard let url = selectedFolder else { embroideryFiles = []; return }
        let fm = FileManager.default
        guard let contents = try? fm.contentsOfDirectory(
            at: url, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]
        ) else { embroideryFiles = []; return }

        let updated = contents
            .filter { ["pes", "pec"].contains($0.pathExtension.lowercased()) }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
            .map { EmbroideryFile(url: $0) }

        embroideryFiles = updated

        // Keep selection if file still exists
        if let sel = selectedFile, !updated.contains(where: { $0.url == sel.url }) {
            selectedFile = nil
        }
    }

    private func watchFolder(_ url: URL) {
        folderWatcher?.cancel()
        if folderFD >= 0 { Darwin.close(folderFD); folderFD = -1 }

        let fd = Darwin.open(url.path, O_EVTONLY)
        guard fd >= 0 else { return }
        folderFD = fd

        let src = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd,
            eventMask: [.write, .rename, .delete, .attrib],
            queue: .main
        )
        src.setEventHandler { [weak self] in self?.reloadFiles() }
        src.setCancelHandler { Darwin.close(fd) }
        src.resume()
        folderWatcher = src
    }

    // MARK: - Read card

    func readCard() {
        guard !isReadingCard else { return }
        isReadingCard = true
        cardReadError = nil

        Task {
            do {
                let stream = try await CardWriter().readCard()
                let stitches = PECDecoder.decode(stream)
                await MainActor.run { cardStitches = stitches; isReadingCard = false }
            } catch {
                await MainActor.run { cardReadError = error.localizedDescription; isReadingCard = false }
            }
        }
    }

    // MARK: - Write

    func startWrite() {
        guard let file = selectedFile, !isWriting else { return }
        isWriting = true
        writeLog = []
        writePhase = ""
        writeProgress = 0
        writeError = nil
        writeSuccess = false

        Task {
            do {
                let pecStream = try file.extractPECStream()
                let cardData  = try CardBinary.build(from: pecStream)
                let writer    = CardWriter()
                try await writer.write(
                    cardData: cardData,
                    onLog:   { [weak self] msg  in self?.writeLog.append(msg) },
                    onPhase: { [weak self] p, v in self?.writePhase = p; self?.writeProgress = v }
                )
                await MainActor.run {
                    writeSuccess = true
                    isWriting = false
                    // Refresh the card preview so the user sees their freshly-written design.
                    readCard()
                }
            } catch {
                await MainActor.run { writeError = error.localizedDescription; isWriting = false }
            }
        }
    }
}
