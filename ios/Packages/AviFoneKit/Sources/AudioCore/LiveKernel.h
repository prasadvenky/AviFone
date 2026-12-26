#pragma once

#include <atomic>
#include <cstdint>

#include "AmbientReducer.h"
#include "CaptureFifo.h"

// Everything that happens to a microphone block, independent of how it was recorded:
// capture tap, noise reduction, volume, limiter and metering.
//
// process() and capture() run on the real-time audio thread: no locks, no allocation, no
// logging. Parameters arrive through atomics.
class LiveKernel {
public:
    // Resets the signal state. Not while the audio thread is running.
    void prepare(double sampleRate);

    void setVolume(float gain) { mTargetGain.store(gain, std::memory_order_relaxed); }
    void setNoiseReduction(bool enabled, float strength) {
        mReductionEnabled.store(enabled, std::memory_order_relaxed);
        mReductionStrength.store(strength, std::memory_order_relaxed);
    }
    void setMuted(bool muted) { mMuted.store(muted, std::memory_order_relaxed); }
    void setCaptureEnabled(bool enabled) { mCaptureEnabled.store(enabled, std::memory_order_relaxed); }

    // Microphone block in, headphone block out (both mono).
    void process(const float *in, int32_t inFrames, float *out, int32_t outFrames);
    // Capture without playback.
    void capture(const float *in, int32_t frames);

    int32_t readCapture(float *dest, int32_t maxFrames) { return mFifo.read(dest, maxFrames); }
    int32_t captureDropped() const { return mCaptureDropped.load(std::memory_order_relaxed); }
    int32_t inputUnderflows() const { return mInputUnderflows.load(std::memory_order_relaxed); }
    float reductionDb() const { return mReductionDb.load(std::memory_order_relaxed); }
    // Peak since the previous call, linear.
    float takePeak() { return mPeak.exchange(0, std::memory_order_relaxed); }

private:
    void pushCapture(const float *in, int32_t frames);
    void publishPeak(float peak);

    std::atomic<float> mTargetGain{0};
    std::atomic<bool> mReductionEnabled{false};
    std::atomic<float> mReductionStrength{0.5f};
    std::atomic<bool> mMuted{false};
    std::atomic<bool> mCaptureEnabled{false};

    // Audio thread only.
    AmbientReducer mReducer;
    float mGain = 0;
    float mWetMix = 0;
    float mSmoothing = 0;

    CaptureFifo mFifo;
    std::atomic<int32_t> mCaptureDropped{0};
    std::atomic<int32_t> mInputUnderflows{0};
    std::atomic<float> mPeak{0};
    std::atomic<float> mReductionDb{0};
};
