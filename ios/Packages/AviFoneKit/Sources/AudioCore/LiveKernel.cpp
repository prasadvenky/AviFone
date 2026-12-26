#include "LiveKernel.h"

#include <algorithm>
#include <cmath>

namespace {
// Soft limiter: transparent below 0.5, then bends smoothly toward 0.95 so a
// loud sound or high volume setting can never produce a full-scale blast.
inline float softLimit(float x) {
    constexpr float knee = 0.5f;
    constexpr float range = 0.45f;
    const float a = std::fabs(x);
    if (a <= knee) return x;
    return std::copysign(knee + range * std::tanh((a - knee) / range), x);
}
}  // namespace

void LiveKernel::prepare(double sampleRate) {
    mReducer.prepare(static_cast<float>(sampleRate));
    mSmoothing = 1.0f - std::exp(-1.0f / (0.020f * static_cast<float>(sampleRate)));  // 20 ms
    mGain = 0;  // fade in from silence
    mWetMix = mReductionEnabled.load(std::memory_order_relaxed) ? 1.0f : 0.0f;
    mInputUnderflows.store(0, std::memory_order_relaxed);
    mReductionDb.store(0, std::memory_order_relaxed);
}

void LiveKernel::pushCapture(const float *in, int32_t frames) {
    if (frames <= 0 || !mCaptureEnabled.load(std::memory_order_relaxed)) return;
    const int32_t written = mFifo.write(in, frames);
    if (written < frames) mCaptureDropped.fetch_add(frames - written, std::memory_order_relaxed);
}

void LiveKernel::publishPeak(float peak) {
    if (peak > mPeak.load(std::memory_order_relaxed)) mPeak.store(peak, std::memory_order_relaxed);
}

void LiveKernel::capture(const float *in, int32_t frames) {
    pushCapture(in, frames);
    float peak = 0;
    for (int32_t i = 0; i < frames; ++i) peak = std::max(peak, std::fabs(in[i]));
    publishPeak(peak);
}

void LiveKernel::process(const float *in, int32_t inFrames, float *out, int32_t outFrames) {
    const float targetGain = mTargetGain.load(std::memory_order_relaxed);
    const float targetWet = mReductionEnabled.load(std::memory_order_relaxed) ? 1.0f : 0.0f;
    const bool muted = mMuted.load(std::memory_order_relaxed);
    mReducer.setStrength(mReductionStrength.load(std::memory_order_relaxed));

    if (inFrames < outFrames) mInputUnderflows.fetch_add(1, std::memory_order_relaxed);
    pushCapture(in, inFrames);  // raw: before noise reduction and volume

    float peak = 0;
    for (int32_t i = 0; i < outFrames; ++i) {
        const float dry = i < inFrames ? in[i] : 0.0f;
        peak = std::max(peak, std::fabs(dry));

        // The reducer always runs so its noise-floor estimate stays current and
        // toggling it on is instant; the dry/wet crossfade avoids clicks.
        const float wet = mReducer.process(dry);
        mWetMix += mSmoothing * (targetWet - mWetMix);
        mGain += mSmoothing * (targetGain - mGain);
        out[i] = muted ? 0.0f : softLimit((dry + mWetMix * (wet - dry)) * mGain);
    }
    if (muted) mGain = 0;  // fade in again afterwards

    publishPeak(peak);
    mReductionDb.store(mWetMix * mReducer.currentGainDb(), std::memory_order_relaxed);
}
