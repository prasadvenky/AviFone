#pragma once

#include <AudioToolbox/AudioToolbox.h>

#include <atomic>
#include <memory>
#include <mutex>

#include "AudioCore.h"
#include "LiveKernel.h"

// Owns the microphone. Two independent features share one RemoteIO audio unit:
//
//   listen  - full-duplex microphone -> headphone pass-through.
//   capture - raw mic samples pushed into a lock-free FIFO that the transcription drains.
//
// The unit's configuration follows from the two flags:
//   listen            -> Duplex: the output callback pulls the microphone
//   capture only      -> InputOnly: the output side is off, the input callback captures
//   neither           -> Off
//
// In Duplex the output callback drives everything and renders the input inside it, so there is
// one clock and no extra FIFO between recording and playback. The buffer size is the audio
// session's (ListenController asks for the smallest one).
class LiveEngine {
public:
    ~LiveEngine();

    OSStatus setModes(bool listen, bool capture, double sampleRate);
    LiveKernel &kernel() { return mKernel; }
    double captureSampleRate() const { return mCaptureSampleRate.load(std::memory_order_relaxed); }
    AVFStats stats();

private:
    enum class Mode { Off, Duplex, InputOnly };

    static constexpr UInt32 kMaxFrames = 4096;
    static constexpr AudioUnitElement kOutputBus = 0;
    static constexpr AudioUnitElement kInputBus = 1;

    std::mutex mLock;  // guards opening and closing; never taken on the audio thread
    AudioUnit mUnit = nullptr;
    Mode mMode = Mode::Off;
    double mSampleRate = 0;
    LiveKernel mKernel;
    std::atomic<double> mCaptureSampleRate{0};

    // Audio thread.
    std::unique_ptr<float[]> mInputBuffer{new float[kMaxFrames]()};
    double mNextSampleTime = -1;
    std::atomic<int32_t> mIoFrames{0};
    std::atomic<int32_t> mGlitches{0};

    OSStatus open(Mode mode, double sampleRate);
    void close();
    // Pulls one block from the microphone into mInputBuffer.
    OSStatus renderInput(AudioUnitRenderActionFlags *flags, const AudioTimeStamp *time, UInt32 frames);

    static OSStatus onOutput(void *self, AudioUnitRenderActionFlags *flags, const AudioTimeStamp *time,
                             UInt32 bus, UInt32 frames, AudioBufferList *data);
    static OSStatus onInput(void *self, AudioUnitRenderActionFlags *flags, const AudioTimeStamp *time,
                            UInt32 bus, UInt32 frames, AudioBufferList *data);
};
