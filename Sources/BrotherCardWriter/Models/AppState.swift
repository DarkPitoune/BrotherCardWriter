import Foundation
import Observation
import BrotherUSBDriver

@Observable
final class AppState {
    var selectedFolder: URL?
    var embroideryFiles: [EmbroideryFile] = []
    var selectedFile: EmbroideryFile? {
        didSet { if selectedFile?.url != oldValue?.url { prepareSelectedDesign() } }
    }

    var selectedDesign: PreparedDesign?
    var designError: String?
    var isConverting: Bool = false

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

    private struct ConversionKey: Hashable { let url: URL; let modified: Date? }
    @ObservationIgnored private var conversionCache: [ConversionKey: Result<Data, Error>] = [:]
    @ObservationIgnored private var convertingKey: ConversionKey?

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
            .filter { ["pes", "pec", "svg"].contains($0.pathExtension.lowercased()) }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
            .map { EmbroideryFile(url: $0) }

        embroideryFiles = updated

        // Keep selection if file still exists, and pick up on-disk edits to it
        if let sel = selectedFile {
            if updated.contains(where: { $0.url == sel.url }) {
                prepareSelectedDesign()
            } else {
                selectedFile = nil
            }
        }
    }

    // MARK: - Selected design

    private func prepareSelectedDesign() {
        guard let file = selectedFile, file.isValid else {
            convertingKey = nil
            isConverting = false
            apply(nil)
            return
        }

        guard file.needsConversion else {
            convertingKey = nil
            isConverting = false
            apply(Result { PreparedDesign(stream: try file.extractPECStream(), isFromSVG: false) })
            return
        }

        let modified = try? file.url.resourceValues(forKeys: [.contentModificationDateKey])
            .contentModificationDate
        let key = ConversionKey(url: file.url, modified: modified)
        if let cached = conversionCache[key] {
            convertingKey = nil
            isConverting = false
            apply(Self.prepareConverted(cached))
            return
        }
        guard convertingKey != key else { return }

        convertingKey = key
        isConverting = true
        apply(nil)

        Task {
            let result: Result<Data, Error>
            do { result = .success(try await InkStitchConverter.convertToPEC(svgURL: file.url)) }
            catch { result = .failure(error) }

            await MainActor.run {
                conversionCache[key] = result
                guard convertingKey == key else { return }
                convertingKey = nil
                isConverting = false
                apply(Self.prepareConverted(result))
            }
        }
    }

    private static func prepareConverted(_ pecFile: Result<Data, Error>) -> Result<PreparedDesign, Error> {
        Result {
            let stream = try EmbroideryFile.extractPECStream(fromPECFile: try pecFile.get())
            return PreparedDesign(stream: stream, isFromSVG: true)
        }
    }

    private func apply(_ result: Result<PreparedDesign, Error>?) {
        switch result {
        case .success(let design): selectedDesign = design; designError = nil
        case .failure(let error):  selectedDesign = nil;    designError = error.localizedDescription
        case nil:                  selectedDesign = nil;    designError = nil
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
        guard let design = selectedDesign, design.issue == nil, !isWriting else { return }
        isWriting = true
        writeLog = []
        writePhase = ""
        writeProgress = 0
        writeError = nil
        writeSuccess = false

        Task {
            do {
                let cardData  = try CardBinary.build(from: design.stream)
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
