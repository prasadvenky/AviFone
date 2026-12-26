# AviFone for Android

The original AviFone app: Kotlin, Jetpack Compose and C++, for Android 8.0 (API 26) or newer.
What the app does is described in the [main README](../README.md). Ready-made APKs are on the
[releases page](https://github.com/prasadvenky/AviFone/releases).

> In 4.2 and earlier the Local AI model (Qwen3) no longer downloads, because the file was
> replaced on Hugging Face. It is fixed in the source and will be in the next release. Phones
> with Gemini Nano, or that already have the model, aren't affected.

## Building

Run everything from this folder, and open this folder (not the repository root) in Android
Studio.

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

`../tools/eval_asr.py` measures word error rate of the same pipeline on the laptop, for any of
the four models (see [tools/README.md](../tools/README.md)); `WerTest` does the same on the device.

Toolchain: AGP 9.4, Gradle 9.8, Kotlin 2.4, Jetpack Compose, NDK 30, CMake 4.1, Oboe 1.11,
compileSdk 37. The first build needs internet, to download the speech models.

The release build is currently signed with the local debug key so it can be side-loaded.
Configure your own release keystore before publishing.

## How it works on Android

- **Audio path.** [Oboe](https://github.com/google/oboe) runs a full-duplex stream in
  low-latency, exclusive mode (the fast MMAP path where the phone supports it), with the
  `VoicePerformance` input mode meant for live monitoring. The output buffer starts as small
  as possible and grows only if an underrun actually happens. The Listen tab shows whether
  MMAP is in use.
- **Background.** A microphone foreground service keeps both features running with the screen
  off and shows a notification with a Stop button.
- **Summaries.** Phones with Gemini Nano (Pixel 9 and newer, Galaxy S25 and newer, and others)
  use it through Android's AICore. Others download Qwen3 and run it with LiteRT-LM.
- **Gemini Nano speech (beta)** can be chosen as the speech model on phones where Android
  provides it (Pixel 10 and newer, and some other flagships), for English or Hindi. If Android
  refuses to run it, Nemotron (if downloaded) or Moonshine takes over, and it is tried again 30
  seconds later.
- **Size.** The release APK is about 130 MB, including the built-in speech models.

## Project layout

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
| `app/src/main/java/.../transcribe/` | Conversation session, transcript, speaker names, summary and cleanup prompts and parsing |
| `app/src/main/java/.../transcribe/llm/` | Local AI summary: model download with resume, LiteRT-LM and Gemini Nano summarizers |
| `app/src/main/java/.../ui/` | Compose UI: bottom navigation bar, Listen, Transcribe and Settings screens |
| `setup-android-dev.sh` | Installs the Android development environment |
