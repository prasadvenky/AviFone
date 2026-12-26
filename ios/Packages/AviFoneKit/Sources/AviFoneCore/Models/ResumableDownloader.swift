import CryptoKit
import Foundation

public struct DownloadError: LocalizedError, Equatable {
    public let errorDescription: String?
    public init(_ message: String) { errorDescription = message }
}

/// Downloads one large file, resuming a partial `.part` file through an HTTP `Range` request.
/// Cancelling the task keeps the part for next time. A file under its final name is always
/// complete and verified.
public struct ResumableDownloader: Sendable {
    private let configuration: @Sendable () -> URLSessionConfiguration

    /// `protocolClasses` lets tests answer requests without a network.
    public init(protocolClasses: [URLProtocol.Type]? = nil) {
        configuration = {
            let c = URLSessionConfiguration.ephemeral  // no cookies, no cache on disk
            c.timeoutIntervalForRequest = 30
            c.urlCache = nil
            if let protocolClasses { c.protocolClasses = protocolClasses }
            return c
        }
    }

    /// Fetches `url` into `destination` via `part`. `onProgress` gets (bytes so far, total) a few
    /// times per second. A final size other than `expectedBytes` fails. With `expectedSHA256` the
    /// part is also hashed, after `onVerify` is called, and only a matching file is ever moved to
    /// `destination`. The callbacks come from background threads.
    @concurrent
    public func download(
        _ url: URL,
        to destination: URL,
        part: URL,
        expectedBytes: Int64?,
        expectedSHA256: String? = nil,
        onVerify: @escaping @Sendable () async -> Void = {},
        onProgress: @escaping @Sendable (_ bytes: Int64, _ total: Int64?) -> Void
    ) async throws {
        let files = FileManager.default
        try files.createDirectory(at: part.deletingLastPathComponent(), withIntermediateDirectories: true)

        var status = try await fetch(url, part: part, expectedBytes: expectedBytes, onProgress: onProgress)
        if status == 416 {
            // Our part is longer than the file: throw it away and retry once.
            try? files.removeItem(at: part)
            status = try await fetch(url, part: part, expectedBytes: expectedBytes, onProgress: onProgress)
        }
        guard status == 200 || status == 206 else {
            throw DownloadError("HTTP \(status) while downloading \(destination.lastPathComponent)")
        }

        let size = part.fileSize
        if let expectedBytes, size != expectedBytes {
            try? files.removeItem(at: part)
            throw DownloadError("Downloaded \(size) bytes, expected \(expectedBytes)")
        }
        if let expectedSHA256 {
            await onVerify()
            if try Self.sha256(of: part) != expectedSHA256 {
                try? files.removeItem(at: part)
                throw DownloadError("\(destination.lastPathComponent) didn't match its checksum; try again")
            }
        }
        try? files.removeItem(at: destination)
        try files.moveItem(at: part, to: destination)
    }

    /// Runs one request and returns its HTTP status. Only 200 and 206 bodies reach the file.
    private func fetch(
        _ url: URL, part: URL, expectedBytes: Int64?, onProgress: @escaping @Sendable (Int64, Int64?) -> Void
    ) async throws -> Int {
        let have = part.fileSize
        var request = URLRequest(url: url)
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        if have > 0 { request.setValue("bytes=\(have)-", forHTTPHeaderField: "Range") }

        let transfer = Transfer(part: part, have: have, expectedBytes: expectedBytes, onProgress: onProgress)
        let session = URLSession(configuration: configuration(), delegate: transfer, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        let task = session.dataTask(with: request)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                transfer.continuation = continuation
                task.resume()
            }
        } onCancel: {
            task.cancel()
        }
    }

    /// "bytes 100-999/1000" -> 1000; nil when the total is unknown ("*") or malformed.
    static func contentRangeTotal(_ header: String?) -> Int64? {
        guard let header, let slash = header.firstIndex(of: "/") else { return nil }
        return Int64(header[header.index(after: slash)...].trimmingCharacters(in: .whitespaces))
    }

    /// Lower-case hex. Stops with `CancellationError` if the task is cancelled.
    public static func sha256(of file: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var hash = SHA256()
        while try autoreleasepool(invoking: {
            guard let data = try handle.read(upToCount: 1 << 20), !data.isEmpty else { return false }
            hash.update(data: data)
            return true
        }) {
            try Task.checkCancellation()
        }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// Streams one response to the part file. After `resume()`, everything here runs on the
    /// session's serial delegate queue.
    private final class Transfer: NSObject, URLSessionDataDelegate, @unchecked Sendable {
        var continuation: CheckedContinuation<Int, any Error>?
        private let part: URL
        private let have: Int64
        private let expectedBytes: Int64?
        private let onProgress: @Sendable (Int64, Int64?) -> Void
        private var handle: FileHandle?
        private var done: Int64 = 0
        private var total: Int64?
        private var status = 0
        private var writeError: (any Error)?
        private var lastReport = ContinuousClock.now

        init(part: URL, have: Int64, expectedBytes: Int64?, onProgress: @escaping @Sendable (Int64, Int64?) -> Void) {
            self.part = part
            self.have = have
            self.expectedBytes = expectedBytes
            self.onProgress = onProgress
        }

        func urlSession(
            _ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
            completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
        ) {
            let http = response as? HTTPURLResponse
            status = http?.statusCode ?? 0
            let append = status == 206 && have > 0
            guard append || status == 200 else { return completionHandler(.allow) }  // body is ignored
            do {
                // On a 200 the server ignored the range (or there was none): start over.
                if !append { try Data().write(to: part) }
                handle = try FileHandle(forWritingTo: part)
                try handle?.seekToEnd()
            } catch {
                writeError = error
                return completionHandler(.cancel)
            }
            done = append ? have : 0
            total = append
                ? ResumableDownloader.contentRangeTotal(http?.value(forHTTPHeaderField: "Content-Range")) ?? expectedBytes
                : response.expectedContentLength > 0 ? response.expectedContentLength : expectedBytes
            onProgress(done, total)
            completionHandler(.allow)
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
            guard let handle, writeError == nil else { return }
            do {
                try handle.write(contentsOf: data)
            } catch {
                writeError = error
                dataTask.cancel()
                return
            }
            done += Int64(data.count)
            if ContinuousClock.now - lastReport >= .milliseconds(250) {
                lastReport = .now
                onProgress(done, total)
            }
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
            try? handle?.close()
            if handle != nil { onProgress(done, total) }
            if let writeError {
                continuation?.resume(throwing: writeError)
            } else if let error {
                let cancelled = (error as? URLError)?.code == .cancelled
                continuation?.resume(throwing: cancelled ? CancellationError() : error)
            } else {
                continuation?.resume(returning: status)
            }
            continuation = nil
        }
    }
}
