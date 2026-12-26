import AviFoneCore
import Foundation
import Observation
import os

/// Which engine writes summaries and cleans the transcript on this device.
public enum LocalEngine: Sendable {
    /// Not checked yet.
    case unknown
    /// The model behind Apple Intelligence; iOS manages it.
    case appleIntelligence
    /// LiteRT-LM running a model file that this app downloads.
    case liteRT
}

/// Owns the on-device summary model: which engine this device can use, the download of the
/// LiteRT-LM model file with resume, and the loaded engine's lifetime.
@MainActor
@Observable
public final class LocalModelManager {
    private static let log = Logger(subsystem: "AviFone", category: "LocalModel")

    public private(set) var engine = LocalEngine.unknown
    public private(set) var state = ModelState.probing
    /// Called when the model becomes usable.
    @ObservationIgnored public var onReady: () -> Void = {}

    public let model = LLMCatalog.default
    @ObservationIgnored private let directory: URL
    @ObservationIgnored private let downloader: ResumableDownloader
    @ObservationIgnored private let appleIntelligenceAvailable: () -> Bool
    @ObservationIgnored private var job: Task<Void, Never>?
    @ObservationIgnored private var liteRT: LiteRTTextModel?

    public init(
        directory: URL, downloader: ResumableDownloader = ResumableDownloader(),
        appleIntelligenceAvailable: @escaping () -> Bool = { AppleIntelligenceTextModel.isAvailable }
    ) {
        self.directory = directory
        self.downloader = downloader
        self.appleIntelligenceAvailable = appleIntelligenceAvailable
    }

    /// Display name of whatever Local AI runs on this device.
    public var modelName: String { engine == .appleIntelligence ? "Apple Intelligence" : model.displayName }

    /// The downloaded file, which can outlive a switch to Apple Intelligence.
    private var modelFile: URL { directory.appending(path: model.file.name) }
    private var partFile: URL { directory.appending(path: model.file.name + ".part") }

    /// Picks the engine. Call it whenever the app becomes active: Apple Intelligence can be
    /// turned on or off, or finish downloading, at any time.
    public func probe() {
        if state.isBusy { return }
        engine = appleIntelligenceAvailable() ? .appleIntelligence : .liteRT
        set(engine == .appleIntelligence ? .ready : stateOnDisk)
    }

    private var stateOnDisk: ModelState {
        modelFile.fileSize == model.file.sizeBytes
            ? .ready : .notDownloaded(resumeBytes: partFile.fileSize, totalBytes: model.file.sizeBytes)
    }

    public func download() {
        guard engine == .liteRT, state.canDownload, let url = model.file.url else { return }
        let previous = job
        let file = model.file
        set(.downloading(bytes: partFile.fileSize, totalBytes: file.sizeBytes))
        job = Task {
            await previous?.value
            do {
                try Task.checkCancellation()
                try await downloader.download(
                    url, to: modelFile, part: partFile, expectedBytes: file.sizeBytes, expectedSHA256: file.sha256,
                    onVerify: { await self.set(.verifying) },
                    onProgress: { bytes, _ in Task { @MainActor in self.progress(bytes) } })
                try Task.checkCancellation()
                set(.ready)
            } catch where Task.isCancelled {
                // cancel() and delete() set the state.
            } catch {
                Self.log.warning("Model download failed: \(error)")
                set(.failed(reason: error.localizedDescription, resumeBytes: partFile.fileSize))
            }
        }
    }

    /// Stops the download; the part file is kept so it can resume later.
    public func cancel() {
        stop {}
    }

    /// Removes the downloaded model file.
    public func delete() {
        guard engine == .liteRT else { return }
        let engine = liteRT
        liteRT = nil
        stop { [modelFile, partFile] in
            await engine?.close()  // after any summary in flight
            try? FileManager.default.removeItem(at: modelFile)
            try? FileManager.default.removeItem(at: partFile)
        }
    }

    private func stop(then cleanUp: @escaping @Sendable () async -> Void) {
        let running = job
        running?.cancel()
        // Not usable from this moment on, even while a summary finishes.
        if state == .ready { set(.notDownloaded(resumeBytes: 0, totalBytes: model.file.sizeBytes)) }
        job = Task {
            await running?.value
            await cleanUp()
            set(stateOnDisk)
        }
    }

    /// The model to use right now, or nil while none is ready.
    public func textModel() -> (any LocalTextModel)? {
        guard state == .ready else { return nil }
        switch engine {
        case .unknown: return nil
        case .appleIntelligence: return AppleIntelligenceTextModel()
        case .liteRT:
            let model = liteRT ?? LiteRTTextModel(
                name: model.displayName, modelFile: modelFile,
                cacheDirectory: .cachesDirectory.appending(path: "litertlm", directoryHint: .isDirectory))
            liteRT = model
            return model
        }
    }

    /// A late report must not undo a newer state.
    private func progress(_ bytes: Int64) {
        guard case .downloading = state, job?.isCancelled == false else { return }
        set(.downloading(bytes: bytes, totalBytes: model.file.sizeBytes))
    }

    private func set(_ new: ModelState) {
        guard new != state else { return }
        state = new
        if new == .ready { onReady() }
    }
}
