import AviFoneCore
import Foundation
import Observation
import os

/// Downloads, verifies, unpacks and deletes the speech models in `SpeechModelCatalog`. An
/// interrupted download resumes from its `.part` file on the next tap, also after a relaunch.
@MainActor
@Observable
public final class SpeechModelManager {
    private static let log = Logger(subsystem: "AviFone", category: "SpeechModels")
    private static let archiveName = "model.tar.bz2"

    /// Model id -> state. A system model that this device lacks has no entry.
    public private(set) var states: [String: ModelState]
    /// Called after a model became ready or stopped being so.
    @ObservationIgnored public var onAvailabilityChange: () -> Void = {}

    @ObservationIgnored private let root: URL
    @ObservationIgnored private let downloader: ResumableDownloader
    @ObservationIgnored private var jobs: [String: Task<Void, Never>] = [:]
    @ObservationIgnored private var systemLanguage = SpeechLanguage.english

    /// `root` holds one directory per downloaded model.
    public init(root: URL, downloader: ResumableDownloader = ResumableDownloader()) {
        self.root = root
        self.downloader = downloader
        states = [:]
        for model in SpeechModelCatalog.all { states[model.id] = stateOnDisk(model) }
    }

    public var isDownloading: Bool { states.values.contains(where: \.isBusy) }

    /// True for the bundled model, completed downloads, and a system model that is ready.
    public func isInstalled(_ model: SpeechModel) -> Bool {
        if model.isSystem { return states[model.id] == .ready }
        return model.installedFiles.allSatisfy { directory(model).appending(path: $0.name).fileSize == $0.sizeBytes }
    }

    // MARK: Actions

    public func download(_ model: SpeechModel) {
        guard states[model.id]?.canDownload == true else { return }
        let previous = jobs[model.id]
        set(model, .downloading(bytes: resumeBytes(model), totalBytes: model.isSystem ? 100 : model.downloadBytes))
        jobs[model.id] = Task {
            await previous?.value
            do {
                try Task.checkCancellation()
                switch model.source {
                case .bundled: break
                case .files(let files): try await download(model, files: files)
                case .archive(let url, let size, let sha256, let members):
                    try await download(model, archive: url, size: size, sha256: sha256, members: members)
                case .system: try await downloadSystem(model)
                }
                try Task.checkCancellation()
                set(model, .ready)
            } catch where Task.isCancelled {
                // cancel() and delete() set the state.
            } catch {
                Self.log.warning("Download of \(model.id) failed: \(error)")
                set(model, .failed(reason: error.localizedDescription, resumeBytes: resumeBytes(model)))
            }
        }
    }

    /// Stops a download; the part files stay so it can resume later.
    public func cancel(_ model: SpeechModel) {
        stop(model) {}
    }

    /// Removes a downloaded model (and any partial download).
    public func delete(_ model: SpeechModel) {
        guard !model.isBundled, !model.isSystem else { return }
        stop(model) { [directory = directory(model)] in try? FileManager.default.removeItem(at: directory) }
    }

    private func stop(_ model: SpeechModel, then cleanUp: @escaping @Sendable () -> Void) {
        let job = jobs[model.id]
        job?.cancel()
        jobs[model.id] = Task {
            await job?.value
            cleanUp()
            if model.isSystem { await probeSystemModel() } else { set(model, stateOnDisk(model)) }
        }
    }

    // MARK: System model

    /// Asks iOS whether it has its speech model for `language`.
    public func probeSystemModel(for language: SpeechLanguage) async {
        systemLanguage = language
        await probeSystemModel()
    }

    private func probeSystemModel() async {
        let language = systemLanguage
        let state = await AppleSpeechAssets.state(for: language)
        // The language may have changed, or a download started, while iOS was thinking.
        let model = SpeechModelCatalog.apple
        guard language == systemLanguage, states[model.id]?.isBusy != true || jobs[model.id]?.isCancelled == true else { return }
        set(model, state)
    }

    private func downloadSystem(_ model: SpeechModel) async throws {
        try await AppleSpeechAssets.download(for: systemLanguage) { fraction in
            Task { @MainActor in self.progress(model, bytes: Int64(fraction * 100), total: 100) }
        }
    }

    // MARK: Downloads

    private func download(_ model: SpeechModel, files: [RemoteFile]) async throws {
        var before: Int64 = 0
        for file in files {
            let destination = directory(model).appending(path: file.name)
            if destination.fileSize != file.sizeBytes, let url = file.url {
                let offset = before
                try await downloader.download(
                    url, to: destination, part: partFile(model, file.name),
                    expectedBytes: file.sizeBytes, expectedSHA256: file.sha256,
                    onVerify: { await self.set(model, .verifying) },
                    onProgress: { bytes, _ in
                        Task { @MainActor in self.progress(model, bytes: offset + bytes, total: model.downloadBytes) }
                    })
                // The next file downloads after this one was verified.
                set(model, .downloading(bytes: offset + file.sizeBytes, totalBytes: model.downloadBytes))
            }
            before += file.sizeBytes
        }
    }

    private func download(
        _ model: SpeechModel, archive url: URL, size: Int64, sha256: String, members: [String: RemoteFile]
    ) async throws {
        let directory = directory(model)
        let archive = directory.appending(path: Self.archiveName)
        if archive.fileSize != size {
            try await downloader.download(
                url, to: archive, part: partFile(model, Self.archiveName), expectedBytes: size, expectedSHA256: sha256,
                onVerify: { await self.set(model, .verifying) },
                onProgress: { bytes, _ in
                    Task { @MainActor in self.progress(model, bytes: bytes, total: size) }
                })
        }
        // Otherwise it was left, already verified, by an install that was interrupted.
        set(model, .installing)
        try await TarBzip2.extract(archive, into: directory, members: members)
        guard isInstalled(model) else {
            try? FileManager.default.removeItem(at: archive)
            throw DownloadError("The archive didn't contain all the model files")
        }
        try? FileManager.default.removeItem(at: archive)
    }

    /// Progress arrives through the main queue, so a late report must not undo a newer state.
    private func progress(_ model: SpeechModel, bytes: Int64, total: Int64) {
        guard case .downloading = states[model.id], jobs[model.id]?.isCancelled == false else { return }
        set(model, .downloading(bytes: bytes, totalBytes: total))
    }

    // MARK: Files

    private func directory(_ model: SpeechModel) -> URL { root.appending(path: model.id, directoryHint: .isDirectory) }

    private func partFile(_ model: SpeechModel, _ name: String) -> URL { directory(model).appending(path: name + ".part") }

    private func stateOnDisk(_ model: SpeechModel) -> ModelState? {
        if model.isSystem { return nil }  // hidden until probed
        return isInstalled(model) ? .ready : .notDownloaded(resumeBytes: resumeBytes(model), totalBytes: model.downloadBytes)
    }

    /// Bytes already on disk that a resumed download won't fetch again.
    private func resumeBytes(_ model: SpeechModel) -> Int64 {
        switch model.source {
        case .bundled, .system: 0
        case .files(let files):
            files.reduce(0) { sum, file in
                let installed = directory(model).appending(path: file.name).fileSize
                return sum + (installed == file.sizeBytes ? installed : partFile(model, file.name).fileSize)
            }
        case .archive:
            max(directory(model).appending(path: Self.archiveName).fileSize, partFile(model, Self.archiveName).fileSize)
        }
    }

    private func set(_ model: SpeechModel, _ state: ModelState?) {
        let wasReady = states[model.id] == .ready
        states[model.id] = state
        if wasReady != (state == .ready) { onAvailabilityChange() }
    }
}
