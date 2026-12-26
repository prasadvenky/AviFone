import AviFoneCore
import Foundation

/// A language model file that LiteRT-LM can run, downloaded on first use.
public struct LLMModel: Sendable {
    public let id: String
    public let displayName: String
    public let file: RemoteFile
    public let license: String
}

/// Models hosted by the LiteRT community on Hugging Face. Only ungated repositories work here,
/// since the app downloads anonymously.
public enum LLMCatalog {
    /// Qwen3 0.6B, dynamic INT4: the smallest file with a 4096-token context. The URL names a
    /// commit, not `main`: upstream replaces this file from time to time, and then a pinned hash
    /// no longer matches. Size and hash are the `x-linked-size` / `x-linked-etag` headers.
    public static let `default` = LLMModel(
        id: "qwen3-0.6b-int4",
        displayName: "Qwen3 0.6B",
        file: RemoteFile(
            name: "Qwen3-0.6B_dynamic_wi4b32_afp32.litertlm",
            url: URL(string: "https://huggingface.co/litert-community/Qwen3-0.6B/resolve/e6bb3e4a1eb3f663153f0c1c12b735d64be657a7/Qwen3-0.6B_dynamic_wi4b32_afp32.litertlm"),
            sizeBytes: 344_671_744,
            sha256: "03e7da1eb1108b50dffaa9bb52cc7bcbad2eb0c66ca990267f480c1e545d2856"),
        license: "Apache-2.0")
}
