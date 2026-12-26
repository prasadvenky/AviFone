# AviFone for iOS

The native iOS version of AviFone: SwiftUI, Swift 6, iOS 26 or newer, iPhone and iPad. It has
the same three tabs as the Android app, and like it runs entirely on the device. What the app
does is described in the [main README](../README.md).

## Building

You need Xcode 27 (built and tested with 27.3). The first build needs internet: Swift Package
Manager fetches three prebuilt libraries, and a build phase fetches the bundled speech models
(55 MB). All are pinned by checksum.

```bash
open AviFone.xcodeproj
```

Choose the AviFone scheme and a simulator, and press Run. Or from the command line:

```bash
xcodebuild build -project AviFone.xcodeproj -scheme AviFone -destination 'platform=iOS Simulator,name=iPhone 18 Pro'
```

## Installing on your iPhone

1. In Xcode, open **Settings > Apple Accounts** and add your Apple account. A free one works.
2. Create `Config/Local.xcconfig` (git-ignored) with your team ID and a bundle id of your own.
   Building registers that id with Apple under your account.

   ```
   DEVELOPMENT_TEAM = ABCDE12345
   APP_BUNDLE_ID = com.yourname.avifone
   ```

   Once the project was opened with the account added, this prints the team ID:

   ```bash
   defaults read com.apple.dt.Xcode IDEProvisioningTeamByIdentifier | grep teamID
   ```

3. On the iPhone, turn on **Settings > Privacy & Security > Developer Mode**, then connect it
   and unlock it.
4. Choose the iPhone in Xcode and press Run. Or, with the identifier that
   `xcrun devicectl list devices` shows:

   ```bash
   xcodebuild build -project AviFone.xcodeproj -scheme AviFone -configuration Release \
       -destination 'id=DEVICE_ID' -derivedDataPath build \
       -allowProvisioningUpdates -allowProvisioningDeviceRegistration
   xcrun devicectl device install app --device DEVICE_ID build/Build/Products/Release-iphoneos/AviFone.app
   ```

5. If iOS refuses to open the app, trust yourself under **Settings > General > VPN & Device
   Management** on the iPhone. It needs internet for that.

With a free account the app stops opening after 7 days. Install it again over the old copy;
settings and downloaded models stay.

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

### Not tested yet

These need a real iPhone: latency, wired and Bluetooth headphones, phone calls interrupting the
microphone, and long use with the screen locked. Nemotron, Whisper and Apple speech haven't been
run on iOS at all.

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
| Gemini Nano summaries | Apple Intelligence; without it Qwen3, as on Android |
| Gemini Nano speech | Apple's SpeechTranscriber |
| LiteRT-LM on GPU, then CPU | CPU only: iOS doesn't allow GPU work in the background |

iOS suspends the app, and with it a model download, when you leave it. The part already
downloaded is kept and resumes on the next tap.
