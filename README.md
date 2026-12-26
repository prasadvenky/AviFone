# AviFone

An app for Android and iOS that plays the phone's microphone live into your headphones with very low
delay and minimal jitter. It has a volume slider and an optional ambient-sound reducer, and
keeps working with the screen off. A second tab transcribes the conversation around you on
the phone itself, shows who said what in a different color for each of up to 4 speakers, and
keeps a running summary of the last 15 minutes, also written on the phone. Nothing is sent to a cloud service and there is no account. A bottom navigation
bar switches between Listen, Transcribe and Settings.

| Folder | Contents |
|---|---|
| [`android/`](android/) | The Android app (Kotlin, Jetpack Compose, C++) |
| [`ios/`](ios/README.md) | The iOS app (Swift, SwiftUI, C++) |
| `tools/` | Desktop harness that measures the speech models |
| `design/` | Icon artwork |

The features below describe the Android app. The iOS app has the same ones, with Apple's
counterparts where Android provides the service; [ios/README.md](ios/README.md) lists the
differences and how to build it.

## Features

- **Low-latency, low-jitter pass-through.** The audio path is native C++ using
  [Oboe](https://github.com/google/oboe): a full-duplex stream in low-latency, exclusive mode
  (the fast MMAP path where the phone supports it). The microphone is read inside the output
  callback, so capture and playback share one clock with no extra buffer between them. The
  output buffer starts as small as possible and grows only if an underrun actually happens.
  The mic uses Android's `VoicePerformance` input mode, which is meant for live monitoring.
- **Volume slider.** Mute, then −40 dB to +12 dB. Changes are smoothed so they never click,
  and a soft limiter keeps loud sounds from reaching full scale.
- **Reduce ambient sound.** A high-pass filter removes rumble (traffic, HVAC, wind), then an
  adaptive expander tracks the background-noise level and lowers sound near it, with
  adjustable strength. It processes one sample at a time with no look-ahead, so it **adds no
  delay**. It reduces steady background noise in the gaps between foreground sounds; it can't
  remove noise that overlaps speech in time and pitch.
- **Works with the screen off.** A microphone foreground service shows a "Listening"
  notification with a Stop button.
- **Feedback protection.** Start only works when headphones are connected, and listening
  stops automatically if they're unplugged, so the mic never plays through the loudspeaker.
- **Live stats.** Latency, sample rate, buffer size, whether MMAP is in use, and glitch counts.

### Transcribe tab

- Tap **Start transcribing**. Speech is turned into text **on the phone** with open models,
  so it works offline and audio never leaves the device. It works with or without headphone
  listening; when both are on, they share the same microphone stream.
- **Choose the speech model in Settings.** Moonshine tiny (English) is built in. For better
  accuracy, accents and other languages, download one once into app storage: **Nemotron 3.5**
  (the default once downloaded; 475 MB; 40 languages including English and Hindi), Whisper
  small (375 MB) or Whisper large-v3-turbo (1 GB, needs a recent phone). A language setting
  (English, Hindi, or detect per utterance) steers the downloaded models.
- **Gemini Nano speech (beta)** appears in that list on phones where Android provides it (Pixel
  10 and newer, and some other flagships). It understands English or Hindi. If Android refuses
  to run it, Nemotron (if downloaded) or Moonshine transcribes instead, and it is tried again
  30 seconds later.
- A line appears about a second after each person finishes speaking.
- **Up to 4 speakers**, each with their own color, told apart on the phone by their voice.
  Tap a speaker to rename them, or to merge them into another speaker if one person was
  split in two.
- **"Last 15 minutes" summary** of the topic, key points and action items, refreshed every
  minute and written on the phone by **Local AI**. Phones with Gemini Nano (Pixel 9 and newer,
  Galaxy S25 and newer, and others) use it through Android's AICore; every other phone
  downloads a small open model once (Qwen3 0.6B, 345 MB, kept in app storage and deletable in
  Settings).
- **Clean up transcript** (off by default) fixes punctuation and drops "um"s with the same
  on-device model. A result that changes any other word is discarded, and
  tapping a cleaned line shows the original.
- The transcript is kept only in memory, and only for 15 minutes. Transcription keeps going
  with the screen off.
- Before the first start, a notice asks you to make sure everyone being recorded agrees.

| On-device model | Size | License |
|---|---|---|
| [Moonshine](https://github.com/moonshine-ai/moonshine) tiny English (v2, quantized): speech to text, built in | ~44 MB | MIT |
| [NVIDIA Nemotron 3.5 ASR streaming 0.6B](https://huggingface.co/nvidia/nemotron-3.5-asr-streaming-0.6b) (int8, sherpa-onnx export): speech to text, 40 languages | 475 MB download, 682 MB installed | NVIDIA Open Model License |
| [Whisper small](https://huggingface.co/csukuangfj/sherpa-onnx-whisper-small) (int8): speech to text, 99 languages | 375 MB download | MIT |
| [Whisper large-v3-turbo](https://huggingface.co/csukuangfj/sherpa-onnx-whisper-turbo) (int8): speech to text, 99 languages | 1.04 GB download | MIT |
| [Silero VAD](https://github.com/snakers4/silero-vad): detects when someone is talking | 0.6 MB | MIT |
| NVIDIA NeMo SpeakerNet: voice fingerprints for telling speakers apart | 23 MB | Apache-2.0 (NeMo) |
| [sherpa-onnx](https://github.com/k2-fsa/sherpa-onnx) 1.13.8 runtime (with ONNX Runtime) | ~24 MB native | Apache-2.0 |
| [Qwen3 0.6B](https://huggingface.co/litert-community/Qwen3-0.6B) (INT4, `.litertlm`): Local AI summary | 345 MB, downloaded on first use | Apache-2.0 |
| [LiteRT-LM](https://github.com/google-ai-edge/LiteRT-LM) 0.18 runtime | ~20 MB native | Apache-2.0 |
| Gemini Nano via [ML Kit GenAI](https://developers.google.com/ml-kit/genai) | provided by Android | Google APIs terms |

The built-in speech models are downloaded and checksum-verified at build time and bundled
into the APK, so the release APK is about 130 MB. The larger speech models and the Local AI
summary model are downloaded by the app on first use (resumable, SHA-256 verified) into app
storage, and can be deleted in Settings.

Wired or USB-C headphones give the lowest latency (typically about 10–30 ms). Bluetooth adds
100–300 ms that no app can remove.

### Privacy

Audio, transcripts and summaries stay on the phone. The app uses the internet only to download
models. Google's ML Kit library, which gives access to Gemini Nano, may send Google its own
usage and performance metrics; those don't include the content.

## Requirements

- Android 8.0 (API 26) or newer, arm64 or x86_64
- Headphones, for the Listen tab
- Internet once, to download models. After that everything works offline

## Building the Android app

Everything here runs in `android/`:

```bash
cd android
```

To set up the Android SDK, NDK and Android Studio on Linux without root:

```bash
./setup-android-dev.sh
```

Then build and install:

```bash
./gradlew assembleRelease          # app/build/outputs/apk/release/app-release.apk
./gradlew installDebug             # install on a connected phone
./gradlew testDebugUnitTest        # JVM unit tests
./gradlew connectedDebugAndroidTest  # on-device speech tests (emulator or phone)
```

`tools/eval_asr.py` measures word error rate of the same pipeline on the laptop, for any of
the four models (see `tools/README.md`); `WerTest` does the same on the device.

Toolchain: AGP 9.4, Gradle 9.8, Kotlin 2.4, Jetpack Compose, NDK 30, CMake 4.1, Oboe 1.11,
compileSdk 37. The first build needs internet, to download the speech models.

The release build is currently signed with the local debug key so it can be side-loaded.
Configure your own release keystore before publishing.

## Android project layout

Paths are relative to `android/`, except `tools/`.

| Path | Purpose |
|---|---|
| `app/src/main/cpp/LiveEngine.*` | Oboe full-duplex engine: stream setup, audio callback, volume, limiter, stats |
| `app/src/main/cpp/AmbientReducer.*` | Zero-latency high-pass filter and adaptive noise expander |
| `app/src/main/cpp/jni_bridge.cpp` | JNI functions called from Kotlin |
| `app/src/main/java/.../AudioEngine.kt` | Kotlin wrapper around the native engine |
| `app/src/main/java/.../ListenController.kt` | App-wide session state: headphone detection, route changes, settings |
| `app/src/main/java/.../ListenService.kt` | Microphone foreground service, wake lock and notification |
| `app/src/main/java/.../transcribe/local/` | On-device speech-to-text (VAD, the pluggable text recognizers) and speaker clustering (sherpa-onnx) |
| `app/src/main/java/.../transcribe/speech/` | Speech model catalogue and downloads (Nemotron, Whisper, Gemini Nano speech) |
| `tools/` | Desktop accuracy harness and the Svarah subset builder |
| `app/src/main/java/.../transcribe/` | Conversation session, transcript, speaker names, summary and cleanup prompts and parsing |
| `app/src/main/java/.../transcribe/llm/` | Local AI summary: model download with resume, LiteRT-LM and Gemini Nano summarizers |
| `app/src/main/java/.../ui/` | Compose UI: bottom navigation bar, Listen, Transcribe and Settings screens |
| `setup-android-dev.sh` | Installs the Android development environment |
