// swift-tools-version: 6.2
import PackageDescription

// Prebuilt runtimes, pinned by checksum. They are referenced directly instead of through the
// upstream packages, whose repositories take hundreds of megabytes to clone. Bump a URL and its
// checksum together (upstream publishes both in its own Package.swift).
let sherpa = "https://github.com/k2-fsa/sherpa-onnx/releases/download/xcframework/sherpa-onnx-v1.13.8"
let onnx = "https://github.com/csukuangfj/onnxruntime-libs/releases/download/v1.28.2/onnxruntime"
let litert = "https://github.com/google-ai-edge/LiteRT-LM/releases/download/v0.21.0/CLiteRTLM"

let package = Package(
    name: "AviFoneKit",
    platforms: [.iOS(.v26)],
    products: [
        .library(name: "AviFoneKit", targets: ["AudioCore", "AviFoneCore", "SpeechEngine", "LocalAI"]),
    ],
    targets: [
        // Real-time audio: C++ behind a C interface.
        .target(
            name: "AudioCore",
            linkerSettings: [.linkedFramework("AudioToolbox")]
        ),
        // Pure Swift logic: transcript, speakers, prompts, parsing, downloads. No native models.
        .target(name: "AviFoneCore", dependencies: ["CBzip2"]),
        .target(name: "CBzip2", linkerSettings: [.linkedLibrary("bz2")]),
        // Voice activity detection, speech recognition and speaker labels.
        .target(
            name: "SpeechEngine",
            dependencies: [
                "AviFoneCore",
                "SherpaOnnxC",
                "onnxruntime",
            ],
            linkerSettings: [.linkedLibrary("c++"), .linkedFramework("CoreML")]
        ),
        // Summaries and transcript cleanup: Apple Intelligence or LiteRT-LM.
        .target(
            name: "LocalAI",
            dependencies: [
                "AviFoneCore",
                "CLiteRTLM",
            ]
        ),

        .binaryTarget(
            name: "SherpaOnnxC", url: "\(sherpa)-ios-static.xcframework.zip",
            checksum: "6b8e769cb153343270fdccbe92e3b3db0d1c421d67fa0989ab01fdf5b2fcf2de"),
        .binaryTarget(
            name: "onnxruntime", url: "\(onnx)-ios-static-xcframework-1.28.2.xcframework.zip",
            checksum: "2c2299acbb461d26d4bac4bc85985d40e7c7177ed6072703ae0846d88b0b4599"),
        .binaryTarget(
            name: "CLiteRTLM", url: "\(litert).xcframework.zip",
            checksum: "1bc82b9f478bd4dff4435adf8c23ebf499aa1891c44240a79476b916c7fa5ec5"),

        .testTarget(name: "AudioCoreTests", dependencies: ["AudioCore"]),
        .testTarget(name: "AviFoneCoreTests", dependencies: ["AviFoneCore"], resources: [.copy("Fixtures")]),
        .testTarget(name: "SpeechEngineTests", dependencies: ["SpeechEngine"], resources: [.copy("Fixtures")]),
        .testTarget(name: "LocalAITests", dependencies: ["LocalAI"]),
    ],
    cxxLanguageStandard: .cxx20
)
