import Foundation
import Testing
@testable import AviFoneCore

struct TarBzip2Tests {
    private let directory = URL.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)

    init() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    private func member(_ name: String) -> RemoteFile { RemoteFile(name: name, url: nil, sizeBytes: 0, sha256: nil) }

    @Test(arguments: ["gnutar", "pax"])
    func extractsOnlyTheWantedMembers(format: String) async throws {
        let archive = try #require(Bundle.module.url(forResource: "Fixtures/\(format)", withExtension: "tar.bz2"))
        try await TarBzip2.extract(archive, into: directory, members: [
            "first.bin": member("renamed.bin"),
            "tokens.txt": member("tokens.txt"),  // sits under a path longer than a tar header holds
            "empty.txt": member("empty.txt"),
        ])
        let first = Data((0..<70_001).map { UInt8(truncatingIfNeeded: $0 * 7 + $0 / 251) })
        #expect(try Data(contentsOf: directory.appending(path: "renamed.bin")) == first)
        #expect(try String(contentsOf: directory.appending(path: "tokens.txt"), encoding: .utf8) == "hello 0\nworld 1\n")
        #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path).sorted() == ["empty.txt", "renamed.bin", "tokens.txt"])
    }

    @Test func reportsADamagedArchive() async throws {
        let archive = directory.appending(path: "bad.tar.bz2")
        try Data("BZh9 this is not really bzip2 data".utf8).write(to: archive)
        await #expect(throws: DownloadError.self) {
            try await TarBzip2.extract(archive, into: directory, members: ["a": member("a")])
        }
    }
}
