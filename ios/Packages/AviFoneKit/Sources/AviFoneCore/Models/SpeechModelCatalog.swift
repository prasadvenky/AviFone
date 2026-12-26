import Foundation

/// Which recognizer a model is loaded with.
public enum SpeechModelKind: Sendable {
    case moonshine, whisper, nemotron
    /// Apple's SpeechTranscriber.
    case apple
}

public enum ModelSource: Hashable, Sendable {
    /// Part of the app bundle.
    case bundled
    /// Separate files; each resumes on its own.
    case files([RemoteFile])
    /// One tar.bz2 (GitHub releases); only `members`, keyed by base name, are extracted.
    case archive(url: URL, sizeBytes: Int64, sha256: String, members: [String: RemoteFile])
    /// iOS downloads, stores and updates it; only some devices and languages have it.
    case system
}

/// A speech-to-text model.
public struct SpeechModel: Hashable, Identifiable, Sendable {
    public let id: String
    public let displayName: String
    public let kind: SpeechModelKind
    /// One line for Settings: languages and what it is good at.
    public let note: String
    public let source: ModelSource
    public let license: String
    /// Rough memory need while loaded, for a warning on small devices.
    public let minRAMBytes: Int64

    public var isBundled: Bool { source == .bundled }
    public var isSystem: Bool { source == .system }

    /// Bytes that cross the network.
    public var downloadBytes: Int64 {
        switch source {
        case .bundled, .system: 0
        case .files(let files): files.reduce(0) { $0 + $1.sizeBytes }
        case .archive(_, let sizeBytes, _, _): sizeBytes
        }
    }

    /// Bytes on disk once installed.
    public var installedBytes: Int64 { installedFiles.reduce(0) { $0 + $1.sizeBytes } }

    /// The files that must exist in the model's directory.
    public var installedFiles: [RemoteFile] {
        switch source {
        case .bundled, .system: []
        case .files(let files): files
        case .archive(_, _, _, let members): Array(members.values)
        }
    }
}

/// The models this app can run. Sizes and hashes come from the Hugging Face resolve URL's
/// `x-linked-size` / `x-linked-etag` headers, or from the SHA-256 of the GitHub tarball.
public enum SpeechModelCatalog {
    private static let huggingFace = "https://huggingface.co/csukuangfj"
    private static let gitHub = "https://github.com/k2-fsa/sherpa-onnx/releases/download/asr-models"

    /// Bundled with the app (see scripts/fetch-speech-models.sh). Always available.
    public static let moonshineTiny = SpeechModel(
        id: "moonshine-tiny",
        displayName: "Moonshine tiny",
        kind: .moonshine,
        note: "English only. Fast and small; included in the app.",
        source: .bundled,
        license: "MIT",
        minRAMBytes: 300_000_000)

    /// NVIDIA Nemotron 3.5 streaming 0.6B, 560 ms chunks, int8. 40 locales including Hindi.
    public static let nemotron = SpeechModel(
        id: "nemotron-3.5-560ms",
        displayName: "Nemotron 3.5 (0.6B)",
        kind: .nemotron,
        note: "40 languages including English and Hindi. Good all-round accuracy.",
        source: .archive(
            url: URL(string: "\(gitHub)/sherpa-onnx-nemotron-3.5-asr-streaming-0.6b-560ms-int8-2026-06-11.tar.bz2")!,
            sizeBytes: 475_271_763,
            sha256: "c6bf5e0df765f9d5b43bc9e0536d4b4b3e7d40bdf5ecf13e45f134c51c05ae3a",
            members: Dictionary(uniqueKeysWithValues: [
                RemoteFile(name: "encoder.int8.onnx", url: nil, sizeBytes: 657_601_403, sha256: nil),
                RemoteFile(name: "decoder.int8.onnx", url: nil, sizeBytes: 14_978_075, sha256: nil),
                RemoteFile(name: "joiner.int8.onnx", url: nil, sizeBytes: 9_504_438, sha256: nil),
                RemoteFile(name: "tokens.txt", url: nil, sizeBytes: 131_440, sha256: nil),
            ].map { ($0.name, $0) })),
        license: "NVIDIA Open Model License",
        minRAMBytes: 1_500_000_000)

    /// OpenAI Whisper small, int8 (sherpa-onnx export). 99 languages.
    public static let whisperSmall = SpeechModel(
        id: "whisper-small",
        displayName: "Whisper small",
        kind: .whisper,
        note: "99 languages including Hindi, Tamil and Telugu. Handles accents well.",
        source: whisperFiles(
            "small",
            encoder: (112_442_483, "4cbe7b22fa9026b843b60a68640c747de05bafb1a11b57edc0e66c232d9f33a9"),
            decoder: (262_226_114, "acad50b5c782696e91b55914cc5ab4f756f1532f76e22aa6fc615f39fb69a8ee")),
        license: "MIT",
        minRAMBytes: 1_200_000_000)

    /// OpenAI Whisper large-v3-turbo, int8. The most accurate; needs a recent iPhone.
    public static let whisperTurbo = SpeechModel(
        id: "whisper-turbo",
        displayName: "Whisper large-v3-turbo",
        kind: .whisper,
        note: "99 languages. Most accurate on accents; slow on older iPhones.",
        source: whisperFiles(
            "turbo",
            encoder: (674_716_297, "b02dcdf54f348741e93fe732b67d933c8dcb6735655f710640143081db38878b"),
            decoder: (361_080_764, "20accd02388482eb3a46bd615631adfdc85e1eb2c7db9ea3f02a40ffe6b81547")),
        license: "MIT",
        minRAMBytes: 2_500_000_000)

    /// Apple's on-device SpeechTranscriber.
    public static let apple = SpeechModel(
        id: "apple-speech",
        displayName: "Apple speech",
        kind: .apple,
        note: "Provided by iOS on this device, no language detection. Another model takes over "
            + "whenever iOS refuses to run it.",
        source: .system,
        license: "Provided by iOS",
        minRAMBytes: 0)

    public static let all = [moonshineTiny, nemotron, whisperSmall, whisperTurbo, apple]

    /// What a fresh install selects; `moonshineTiny` stands in until it is downloaded.
    public static let `default` = nemotron

    public static func model(id: String?) -> SpeechModel? { all.first { $0.id == id } }

    private static func whisperFiles(
        _ size: String, encoder: (bytes: Int64, sha256: String), decoder: (bytes: Int64, sha256: String)
    ) -> ModelSource {
        let base = "\(huggingFace)/sherpa-onnx-whisper-\(size)/resolve/main/\(size)"
        return .files([
            RemoteFile(
                name: "encoder.int8.onnx", url: URL(string: "\(base)-encoder.int8.onnx"),
                sizeBytes: encoder.bytes, sha256: encoder.sha256),
            RemoteFile(
                name: "decoder.int8.onnx", url: URL(string: "\(base)-decoder.int8.onnx"),
                sizeBytes: decoder.bytes, sha256: decoder.sha256),
            // Both repositories ship the same multilingual tokens file.
            RemoteFile(
                name: "tokens.txt", url: URL(string: "\(base)-tokens.txt"), sizeBytes: 816_730,
                sha256: "b34b360dbb493e781e479794586d661700670d65564001f23024971d1f2fa126"),
        ])
    }
}

/// The language the recognizer is told to expect.
public enum SpeechLanguage: String, CaseIterable, Identifiable, Sendable {
    case automatic = "auto"
    case english = "en"
    case hindi = "hi"

    public var id: String { rawValue }
    public var code: String { rawValue }

    public var displayName: String {
        switch self {
        case .automatic: "Detect automatically"
        case .english: "English"
        case .hindi: "Hindi"
        }
    }
}
