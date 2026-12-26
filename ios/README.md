# AviFone for iOS

The native iOS version of AviFone: SwiftUI, Swift 6, iOS 26 or newer, iPhone and iPad. It has
the same three tabs as the Android app, and like it runs entirely on the device.

## Building

You need Xcode 27 (or 26 with the iOS 26 SDK). The first build needs internet: Swift Package
Manager fetches three prebuilt libraries, and a build phase fetches the bundled speech models
(55 MB). All are pinned by checksum.

```bash
open AviFone.xcodeproj
```

To run on your own iPhone, create `Config/Local.xcconfig` (git-ignored) with your signing team
and a bundle id of your own:

```
DEVELOPMENT_TEAM = ABCDE12345
APP_BUNDLE_ID = com.yourname.avifone
```

From the command line:

```bash
xcodebuild build -project AviFone.xcodeproj -scheme AviFone -destination 'platform=iOS Simulator,name=iPhone 18 Pro'
```

## Tests

```bash
xcodebuild test -project AviFone.xcodeproj -scheme AviFone -destination 'platform=iOS Simulator,name=iPhone 18 Pro'
```

The scheme runs the package's tests, the app's tests and the UI tests. Speech recognition is
tested with the real bundled models on a synthetic four-voice recording. `LiteRTTextModelTests`
runs the real summary model if its file (see `LLMCatalog.swift`) is in `.speech-models/llm/`, and
is skipped otherwise.

Two launch arguments help in the simulator, which has no headphones (debug builds only):

| Argument | Effect |
|---|---|
| `-DemoRecording /path/to.wav` | Transcribes a file instead of the microphone |
| `-DemoHeadphones YES` | Pretends headphones are connected; plays nothing |

## Layout

| Path | Purpose |
|---|---|
| `AviFone/App/` | Entry point, tab bar, the objects that live as long as the app |
| `AviFone/Audio/` | Audio session, headphone detection, microphone sharing, Live Activity updates |
| `AviFone/Features/` | One folder per tab: `Listen`, `Transcribe`, `Settings` |
| `AviFone/DesignSystem/`, `AviFone/Resources/` | Shared views and colors; icon, privacy manifest |
| `AviFoneWidgets/` | Lock Screen and Dynamic Island display with a Stop button |
| `Shared/` | Code compiled into both the app and the widget extension |
| `AviFoneTests/`, `AviFoneUITests/` | App and UI tests |
| `Config/` | All build settings, as xcconfig files |
| `Packages/AviFoneKit/` | Local Swift package with everything that isn't UI |
| `scripts/` | Speech model download, also run by the build |

`AviFoneKit` has four modules: `AudioCore` (real-time C++ audio), `AviFoneCore` (transcript,
speakers, prompts, downloads; no native models), `SpeechEngine` (sherpa-onnx and Apple speech)
and `LocalAI` (Apple Intelligence and LiteRT-LM).

## Differences from Android

| Android | iOS |
|---|---|
| Oboe, MMAP | RemoteIO audio unit with the smallest buffer iOS grants |
| Foreground service and notification | `audio` background mode and a Live Activity |
| Gemini Nano summaries | Apple Intelligence |
| Gemini Nano speech | Apple's SpeechTranscriber |
| LiteRT-LM on GPU, then CPU | CPU only: iOS doesn't allow GPU work in the background |

iOS suspends the app, and with it a model download, when you leave it. The part already
downloaded is kept and resumes on the next tap.
