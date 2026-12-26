# AviFone

AviFone plays your phone's microphone live into your headphones with very low delay, and can
transcribe the conversation around you. It shows who said what, with a color for each of up to
4 speakers, and keeps a running summary of the last 15 minutes. Everything runs on the phone:
there is no account and no cloud service.

There are two native apps with the same three tabs, Listen, Transcribe and Settings:

| | Android | iOS |
|---|---|---|
| Needs | Android 8.0 or newer | iOS 26 or newer, iPhone or iPad |
| Get it | APK from [Releases](https://github.com/prasadvenky/AviFone/releases) | [Build it with Xcode](ios/README.md) |
| Status | Released, 4.3 | New, 1.0; tested only in the simulator so far |
| Developer guide | [android/README.md](android/README.md) | [ios/README.md](ios/README.md) |

## Features

### Listen tab

- **Low-latency, low-jitter pass-through.** The audio path is native C++. The microphone is
  read inside the output callback, so capture and playback share one clock with no extra
  buffer between them.
- **Volume slider.** Mute, then −40 dB to +12 dB. Changes are smoothed so they never click,
  and a soft limiter keeps loud sounds from reaching full scale.
- **Reduce ambient sound.** A high-pass filter removes rumble (traffic, HVAC, wind), then an
  adaptive expander tracks the background-noise level and lowers sound near it, with
  adjustable strength. It processes one sample at a time with no look-ahead, so it **adds no
  delay**. It reduces steady background noise in the gaps between foreground sounds; it can't
  remove noise that overlaps speech in time and pitch.
- **Works with the screen off.** While the microphone is on, a notification (Android) or Live
  Activity (iOS) on the lock screen shows it and has a Stop button.
- **Feedback protection.** Start only works when headphones are connected, and listening
  stops automatically if they're unplugged, so the mic never plays through the loudspeaker.
- **Live stats.** Latency, sample rate, buffer size and glitch counts.

Wired or USB-C headphones give the lowest latency (typically about 10–30 ms on Android; not
measured on iPhones yet). Bluetooth adds 100–300 ms that no app can remove.

### Transcribe tab

- Tap **Start transcribing**. Speech is turned into text **on the phone** with open models,
  so it works offline and audio never leaves the device. It works with or without headphone
  listening; when both are on, they share the same microphone stream.
- **Choose the speech model in Settings.** Moonshine tiny (English) is built in. For better
  accuracy, accents and other languages, download one once into app storage: **Nemotron 3.5**
  (the default once downloaded; 475 MB; 40 languages including English and Hindi), Whisper
  small (375 MB) or Whisper large-v3-turbo (1 GB, needs a recent phone). A language setting
  (English, Hindi, or detect per utterance) steers the downloaded models.
- **The phone's own speech model** also appears in that list where there is one: Gemini Nano
  speech on some Android phones, Apple speech on iOS. If the system refuses to run it, another
  model takes over for a while.
- A line appears about a second after each person finishes speaking.
- **Up to 4 speakers**, each with their own color, told apart on the phone by their voice.
  Tap a speaker to rename them, or to merge them into another speaker if one person was
  split in two.
- **"Last 15 minutes" summary** of the topic, key points and action items, refreshed every
  minute and written on the phone by **Local AI**: Gemini Nano or Apple Intelligence where the
  phone has it, otherwise a small open model that is downloaded once (Qwen3 0.6B, 345 MB,
  deletable in Settings).
- **Clean up transcript** (off by default) fixes punctuation and drops "um"s with the same
  on-device model. A result that changes any other word is discarded, and
  tapping a cleaned line shows the original.
- The transcript is kept only in memory, and only for 15 minutes. Transcription keeps going
  with the screen off.
- Before the first start, a notice asks you to make sure everyone being recorded agrees.

## Models

| On-device model | Size | License |
|---|---|---|
| [Moonshine](https://github.com/moonshine-ai/moonshine) tiny English (v2, quantized): speech to text, built in | ~44 MB | MIT |
| [NVIDIA Nemotron 3.5 ASR streaming 0.6B](https://huggingface.co/nvidia/nemotron-3.5-asr-streaming-0.6b) (int8, sherpa-onnx export): speech to text, 40 languages | 475 MB download, 682 MB installed | NVIDIA Open Model License |
| [Whisper small](https://huggingface.co/csukuangfj/sherpa-onnx-whisper-small) (int8): speech to text, 99 languages | 375 MB download | MIT |
| [Whisper large-v3-turbo](https://huggingface.co/csukuangfj/sherpa-onnx-whisper-turbo) (int8): speech to text, 99 languages | 1.04 GB download | MIT |
| [Silero VAD](https://github.com/snakers4/silero-vad): detects when someone is talking | 0.6 MB | MIT |
| NVIDIA NeMo SpeakerNet: voice fingerprints for telling speakers apart | 23 MB | Apache-2.0 (NeMo) |
| [sherpa-onnx](https://github.com/k2-fsa/sherpa-onnx) 1.13.8 runtime (with ONNX Runtime) | ~24 MB native on Android | Apache-2.0 |
| [Qwen3 0.6B](https://huggingface.co/litert-community/Qwen3-0.6B) (INT4, `.litertlm`): Local AI summary | 345 MB, downloaded on first use | Apache-2.0 |
| [LiteRT-LM](https://github.com/google-ai-edge/LiteRT-LM) runtime (0.18 on Android, 0.21 on iOS) | ~20 MB native on Android | Apache-2.0 |
| Gemini Nano via [ML Kit GenAI](https://developers.google.com/ml-kit/genai) | provided by Android | Google APIs terms |
| Apple Intelligence and Apple speech | provided by iOS | Apple's terms |

The built-in speech models are downloaded and checksum-verified when the app is built. The
larger models are downloaded by the app when you ask for them (resumable, SHA-256 verified)
and can be deleted in Settings.

## Privacy

Audio, transcripts and summaries stay on the phone. The app uses the internet only to download
models. On Android, Google's ML Kit library, which gives access to Gemini Nano, may send Google
its own usage and performance metrics; those don't include the content.

## Repository

| Folder | Contents |
|---|---|
| [`android/`](android/README.md) | The Android app |
| [`ios/`](ios/README.md) | The iOS app |
| [`tools/`](tools/README.md) | Desktop scripts that measure the speech models' accuracy |
| `design/` | Icon artwork |
