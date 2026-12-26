import CBzip2
import Foundation

/// Reads a `.tar.bz2` file and writes selected members, using the system's libbz2.
public enum TarBzip2 {
    /// Writes the wanted members (keyed by base name) into `directory`, each through a `.tmp`
    /// rename, and stops reading once it has them all. Cancelling the task stops it.
    @concurrent
    public static func extract(_ archive: URL, into directory: URL, members: [String: RemoteFile]) async throws {
        let input = try Bzip2Reader(archive)
        let files = FileManager.default
        var remaining = members
        var longName: String?

        while !remaining.isEmpty, let header = try input.read(exactly: 512), header.contains(where: { $0 != 0 }) {
            let size = try number(header[124..<136])
            let padding = (512 - size % 512) % 512
            let type = header[156]

            // GNU ('L') and pax ('x') entries carry the name of the entry that follows.
            if type == UInt8(ascii: "L") || type == UInt8(ascii: "x") {
                guard size <= 1 << 20, let data = try input.read(exactly: size) else { throw damaged }
                try input.skip(padding)
                longName = type == UInt8(ascii: "L") ? text(data[...]) : paxPath(data) ?? longName
                continue
            }
            let name = longName ?? text(header[0..<100])
            longName = nil
            let isFile = type == UInt8(ascii: "0") || type == 0
            guard isFile, let member = remaining.removeValue(forKey: (name as NSString).lastPathComponent) else {
                try input.skip(size + padding)
                continue
            }

            let temporary = directory.appending(path: member.name + ".tmp")
            try Data().write(to: temporary)
            let output = try FileHandle(forWritingTo: temporary)
            defer { try? output.close() }
            var left = size
            while left > 0 {
                try Task.checkCancellation()
                guard let chunk = try input.read(exactly: min(left, 1 << 20)) else { throw damaged }
                try output.write(contentsOf: chunk)
                left -= chunk.count
            }
            let destination = directory.appending(path: member.name)
            try? files.removeItem(at: destination)
            try files.moveItem(at: temporary, to: destination)
            try input.skip(padding)
        }
    }

    private static let damaged = DownloadError("The archive is damaged")

    private static func text(_ bytes: ArraySlice<UInt8>) -> String {
        String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self)
    }

    /// Octal text, or base-256 when the top bit is set (sizes over 8 GB).
    private static func number(_ field: ArraySlice<UInt8>) throws -> Int {
        if field.first! & 0x80 != 0 {
            return field.dropFirst().reduce(0) { ($0 & (Int.max >> 9)) << 8 | Int($1) }
        }
        let digits = text(field).trimmingCharacters(in: .whitespaces)
        guard let value = digits.isEmpty ? 0 : Int(digits, radix: 8), value >= 0 else { throw damaged }
        return value
    }

    /// Records look like "27 path=some/long/name\n".
    private static func paxPath(_ data: [UInt8]) -> String? {
        String(decoding: data, as: UTF8.self).split(separator: "\n")
            .compactMap { $0.split(separator: " ", maxSplits: 1).last }
            .first { $0.hasPrefix("path=") }
            .map { String($0.dropFirst(5)) }
    }
}

/// Pulls decompressed bytes out of a bzip2 file, which may hold several concatenated streams.
private final class Bzip2Reader {
    private let file: FileHandle
    private var stream = bz_stream()
    private let inputSize = 1 << 18
    private let input: UnsafeMutablePointer<CChar>
    private var streamOpen = false

    init(_ url: URL) throws {
        file = try FileHandle(forReadingFrom: url)
        input = .allocate(capacity: inputSize)
    }

    deinit {
        if streamOpen { BZ2_bzDecompressEnd(&stream) }
        input.deallocate()
        try? file.close()
    }

    /// Exactly `count` bytes, or nil if the file ends first.
    func read(exactly count: Int) throws -> [UInt8]? {
        var complete = true
        let bytes = try [UInt8](unsafeUninitializedCapacity: count) { buffer, initialized in
            initialized = 0
            if count == 0 { return }
            initialized = try fill(UnsafeMutableRawBufferPointer(buffer))
            complete = initialized == count
        }
        return complete ? bytes : nil
    }

    func skip(_ count: Int) throws {
        var left = count
        while left > 0 {
            try Task.checkCancellation()
            guard let chunk = try read(exactly: min(left, 1 << 20)) else { return }
            left -= chunk.count
        }
    }

    private func fill(_ output: UnsafeMutableRawBufferPointer) throws -> Int {
        stream.next_out = output.baseAddress?.assumingMemoryBound(to: CChar.self)
        stream.avail_out = UInt32(output.count)
        while stream.avail_out > 0 {
            if stream.avail_in == 0 {
                guard let data = try file.read(upToCount: inputSize), !data.isEmpty else { break }
                data.withUnsafeBytes { UnsafeMutableRawPointer(input).copyMemory(from: $0.baseAddress!, byteCount: $0.count) }
                stream.next_in = input
                stream.avail_in = UInt32(data.count)
            }
            if !streamOpen {
                guard BZ2_bzDecompressInit(&stream, 0, 0) == BZ_OK else { throw DownloadError("Couldn't start unpacking") }
                streamOpen = true
            }
            switch BZ2_bzDecompress(&stream) {
            case BZ_OK: continue
            case BZ_STREAM_END:
                BZ2_bzDecompressEnd(&stream)
                streamOpen = false
            default: throw DownloadError("The archive is damaged")
            }
        }
        return output.count - Int(stream.avail_out)
    }
}
