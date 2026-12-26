#pragma once

#include <algorithm>
#include <atomic>
#include <cstdint>
#include <cstring>
#include <memory>

// Lock-free ring for one writer (the audio thread) and one reader. Fixed size, allocated once.
class CaptureFifo {
public:
    // 2^19 samples: about 10.9 s at 48 kHz.
    static constexpr uint32_t kCapacity = 1u << 19;

    // Returns how many samples fitted.
    int32_t write(const float *source, int32_t count) {
        const uint32_t head = mHead.load(std::memory_order_relaxed);
        const uint32_t tail = mTail.load(std::memory_order_acquire);
        const uint32_t n = std::min<uint32_t>(count, kCapacity - (head - tail));
        const uint32_t at = head & (kCapacity - 1);
        const uint32_t first = std::min(n, kCapacity - at);
        std::memcpy(mData.get() + at, source, first * sizeof(float));
        std::memcpy(mData.get(), source + first, (n - first) * sizeof(float));
        mHead.store(head + n, std::memory_order_release);
        return static_cast<int32_t>(n);
    }

    int32_t read(float *dest, int32_t count) {
        const uint32_t tail = mTail.load(std::memory_order_relaxed);
        const uint32_t head = mHead.load(std::memory_order_acquire);
        const uint32_t n = std::min<uint32_t>(count, head - tail);
        const uint32_t at = tail & (kCapacity - 1);
        const uint32_t first = std::min(n, kCapacity - at);
        std::memcpy(dest, mData.get() + at, first * sizeof(float));
        std::memcpy(dest + first, mData.get(), (n - first) * sizeof(float));
        mTail.store(tail + n, std::memory_order_release);
        return static_cast<int32_t>(n);
    }

private:
    std::unique_ptr<float[]> mData{new float[kCapacity]()};
    // Free-running counters; their difference is the fill level even after they wrap.
    std::atomic<uint32_t> mHead{0};
    std::atomic<uint32_t> mTail{0};
};
