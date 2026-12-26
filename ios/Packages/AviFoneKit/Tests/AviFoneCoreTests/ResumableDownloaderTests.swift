import Foundation
import Synchronization
import Testing
@testable import AviFoneCore

/// Answers requests from memory, honouring `Range` unless the path says otherwise.
private final class StubServer: URLProtocol, @unchecked Sendable {
    static let data = Data((0..<1_000_000).map { UInt8(truncatingIfNeeded: $0 * 31 + $0 / 7) })
    /// The last `Range` header seen per URL.
    static let ranges = Mutex<[URL: String]>([:])

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        let url = request.url!
        let range = request.value(forHTTPHeaderField: "Range")
        Self.ranges.withLock { $0[url] = range }
        let ignoresRange = url.path.contains("no-range")
        let from = ignoresRange ? nil : range.flatMap { Int($0.dropFirst("bytes=".count).dropLast()) }

        var status = 200, headers = ["Content-Length": "\(Self.data.count)"], body = Self.data
        if url.path.contains("missing") {
            (status, headers, body) = (404, [:], Data("not found".utf8))
        } else if let from, from >= Self.data.count {
            (status, headers, body) = (416, [:], Data())
        } else if let from {
            status = 206
            headers = ["Content-Range": "bytes \(from)-\(Self.data.count - 1)/\(Self.data.count)"]
            body = Self.data.dropFirst(from)
        }
        let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        let hangsAfter = url.path.contains("hang") ? 300_000 : Int.max
        var sent = 0
        while sent < min(body.count, hangsAfter) {
            let chunk = body.dropFirst(sent).prefix(100_000)
            client?.urlProtocol(self, didLoad: Data(chunk))
            sent += chunk.count
        }
        if hangsAfter == .max { client?.urlProtocolDidFinishLoading(self) }
    }
}

struct ResumableDownloaderTests {
    private let directory = URL.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
    private var destination: URL { directory.appending(path: "model.bin") }
    private var part: URL { directory.appending(path: "model.bin.part") }
    private let size = Int64(StubServer.data.count)

    init() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    private func url(_ path: String = "model") -> URL { URL(string: "https://stub.test/\(UUID())/\(path)")! }

    private func download(
        _ url: URL, expected: Int64? = nil, sha256: String? = nil,
        onVerify: @escaping @Sendable () async -> Void = {},
        onProgress: @escaping @Sendable (Int64, Int64?) -> Void = { _, _ in }
    ) async throws {
        try await ResumableDownloader(protocolClasses: [StubServer.self]).download(
            url, to: destination, part: part, expectedBytes: expected ?? size, expectedSHA256: sha256,
            onVerify: onVerify, onProgress: onProgress)
    }

    @Test func downloadsFromScratch() async throws {
        let last = Mutex<(Int64, Int64?)>((0, nil))
        try await download(url(), onProgress: { bytes, total in last.withLock { $0 = (bytes, total) } })
        #expect(try Data(contentsOf: destination) == StubServer.data)
        #expect(!FileManager.default.fileExists(atPath: part.path))
        #expect(last.withLock { $0 } == (size, size))
    }

    @Test func resumesFromAPartFile() async throws {
        try StubServer.data.prefix(400_000).write(to: part)
        let url = url()
        try await download(url)
        #expect(StubServer.ranges.withLock { $0[url] } == "bytes=400000-")
        #expect(try Data(contentsOf: destination) == StubServer.data)
    }

    @Test func startsOverWhenTheServerIgnoresTheRange() async throws {
        try Data(repeating: 1, count: 400_000).write(to: part)  // garbage that must not survive
        try await download(url("no-range"))
        #expect(try Data(contentsOf: destination) == StubServer.data)
    }

    @Test func discardsAPartLongerThanTheFile() async throws {
        try Data(count: StubServer.data.count + 10).write(to: part)
        try await download(url())
        #expect(try Data(contentsOf: destination) == StubServer.data)
    }

    @Test func failsOnSizeMismatch() async throws {
        await #expect(throws: DownloadError("Downloaded \(size) bytes, expected \(size + 1)")) {
            try await download(url(), expected: size + 1)
        }
        #expect(!FileManager.default.fileExists(atPath: destination.path))
        #expect(!FileManager.default.fileExists(atPath: part.path))
    }

    @Test func anErrorPageKeepsThePart() async throws {
        try StubServer.data.prefix(1000).write(to: part)
        await #expect(throws: DownloadError("HTTP 404 while downloading model.bin")) { try await download(url("missing")) }
        #expect(try Data(contentsOf: part) == StubServer.data.prefix(1000))
    }

    @Test func verifiesTheChecksumBeforeTheFileIsMovedIntoPlace() async throws {
        let copy = directory.appending(path: "copy.bin")
        try StubServer.data.write(to: copy)
        let verified = Mutex(false)
        try await download(url(), sha256: ResumableDownloader.sha256(of: copy), onVerify: { verified.withLock { $0 = true } })
        #expect(verified.withLock { $0 })

        try FileManager.default.removeItem(at: destination)
        await #expect(throws: DownloadError.self) {
            try await download(url(), sha256: String(repeating: "0", count: 64))
        }
        #expect(!FileManager.default.fileExists(atPath: destination.path))
        #expect(!FileManager.default.fileExists(atPath: part.path))
    }

    @Test(.timeLimit(.minutes(1))) func cancellingKeepsThePartForNextTime() async throws {
        let url = url("hang")
        let task = Task { try await download(url) }
        while part.fileSize < 300_000 { try await Task.sleep(for: .milliseconds(10)) }
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(part.fileSize == 300_000)
        try await download(self.url())
        #expect(try Data(contentsOf: destination) == StubServer.data)
    }

    @Test func contentRangeTotalParses() {
        #expect(ResumableDownloader.contentRangeTotal("bytes 100-999/1000") == 1000)
        #expect(ResumableDownloader.contentRangeTotal("bytes 100-999/*") == nil)
        #expect(ResumableDownloader.contentRangeTotal(nil) == nil)
    }

    @Test func sha256MatchesAKnownValue() throws {
        let file = directory.appending(path: "abc.txt")
        try Data("abc".utf8).write(to: file)
        #expect(try ResumableDownloader.sha256(of: file) == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
    }
}
