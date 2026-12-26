import AviFoneCore
import Foundation
@testable import LocalAI
import Testing

@MainActor
struct LocalModelManagerTests {
    private let directory = URL.temporaryDirectory.appending(path: UUID().uuidString)

    @Test func usesAppleIntelligenceWhenTheDeviceHasIt() {
        let manager = LocalModelManager(directory: directory, appleIntelligenceAvailable: { true })
        #expect(manager.textModel() == nil, "not probed yet")
        manager.probe()
        #expect(manager.engine == .appleIntelligence)
        #expect(manager.state == .ready)
        #expect(manager.textModel() is AppleIntelligenceTextModel)
    }

    @Test func otherwiseNeedsADownload() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data(count: 100).write(to: directory.appending(path: LLMCatalog.default.file.name + ".part"))
        let manager = LocalModelManager(directory: directory, appleIntelligenceAvailable: { false })
        manager.probe()
        #expect(manager.engine == .liteRT)
        #expect(manager.state == .notDownloaded(resumeBytes: 100, totalBytes: LLMCatalog.default.file.sizeBytes))
        #expect(manager.textModel() == nil)
    }

    @Test func followsAppleIntelligenceBeingTurnedOn() {
        var available = false
        var ready = 0
        let manager = LocalModelManager(directory: directory, appleIntelligenceAvailable: { available })
        manager.onReady = { ready += 1 }
        manager.probe()
        available = true
        manager.probe()
        manager.probe()
        #expect(manager.state == .ready)
        #expect(ready == 1)
    }

    @Test func aFailedRequestIsRetriedWithAShorterTranscript() throws {
        struct TooLong: Error {}
        let transcript = String(repeating: "[10:00] Ana: hello there\n", count: 400)
        var lengths: [Int] = []
        let reply = try withShorterRetry(transcript) { text in
            lengths.append(text.utf16.count)
            if text.utf16.count > 3000 { throw TooLong() }
            return "ok"
        }
        #expect(reply == "ok")
        #expect(lengths.count == 2)
        #expect(throws: TooLong.self) { try withShorterRetry("short") { _ in throw TooLong() } }
    }
}
