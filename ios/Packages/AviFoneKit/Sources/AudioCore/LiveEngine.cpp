#include "LiveEngine.h"

#include <algorithm>
#include <cmath>
#include <cstring>

LiveEngine::~LiveEngine() { close(); }

OSStatus LiveEngine::setModes(bool listen, bool capture, double sampleRate) {
    std::lock_guard<std::mutex> lock(mLock);
    const Mode wanted = listen ? Mode::Duplex : (capture ? Mode::InputOnly : Mode::Off);
    mKernel.setCaptureEnabled(capture);

    // Same layout at the same rate: nothing to reopen (capture toggles on the fly).
    if (wanted == mMode && (wanted == Mode::Off || sampleRate == mSampleRate)) return noErr;

    close();
    if (wanted == Mode::Off) return noErr;
    const OSStatus status = open(wanted, sampleRate);
    if (status != noErr) close();
    return status;
}

OSStatus LiveEngine::open(Mode mode, double sampleRate) {
    if (sampleRate <= 0) return kAudioUnitErr_FormatNotSupported;
    const AudioComponentDescription description = {
            .componentType = kAudioUnitType_Output,
            .componentSubType = kAudioUnitSubType_RemoteIO,
            .componentManufacturer = kAudioUnitManufacturer_Apple,
    };
    AudioComponent component = AudioComponentFindNext(nullptr, &description);
    if (!component) return kAudioUnitErr_FailedInitialization;
    OSStatus status = AudioComponentInstanceNew(component, &mUnit);
    if (status != noErr) return status;

    const auto set = [&](AudioUnitPropertyID property, AudioUnitScope scope, AudioUnitElement bus,
                         const auto &value) {
        if (status == noErr) status = AudioUnitSetProperty(mUnit, property, scope, bus, &value, sizeof(value));
    };
    const UInt32 on = 1, off = 0;
    set(kAudioOutputUnitProperty_EnableIO, kAudioUnitScope_Input, kInputBus, on);
    set(kAudioOutputUnitProperty_EnableIO, kAudioUnitScope_Output, kOutputBus, mode == Mode::Duplex ? on : off);

    const auto format = [&](UInt32 channels) {
        return AudioStreamBasicDescription{
                .mSampleRate = sampleRate,
                .mFormatID = kAudioFormatLinearPCM,
                .mFormatFlags = AudioFormatFlags{kAudioFormatFlagsNativeFloatPacked} | kAudioFormatFlagIsNonInterleaved,
                .mBytesPerPacket = sizeof(float),
                .mFramesPerPacket = 1,
                .mBytesPerFrame = sizeof(float),
                .mChannelsPerFrame = channels,
                .mBitsPerChannel = 8 * sizeof(float),
        };
    };
    set(kAudioUnitProperty_StreamFormat, kAudioUnitScope_Output, kInputBus, format(1));
    set(kAudioUnitProperty_MaximumFramesPerSlice, kAudioUnitScope_Global, 0, kMaxFrames);
    set(kAudioUnitProperty_ShouldAllocateBuffer, kAudioUnitScope_Output, kInputBus, off);
    if (mode == Mode::Duplex) {
        // Both ears get the same signal; a mono stream isn't upmixed on every route.
        set(kAudioUnitProperty_StreamFormat, kAudioUnitScope_Input, kOutputBus, format(2));
        set(kAudioUnitProperty_SetRenderCallback, kAudioUnitScope_Input, kOutputBus,
            AURenderCallbackStruct{onOutput, this});
    } else {
        set(kAudioOutputUnitProperty_SetInputCallback, kAudioUnitScope_Global, kInputBus,
            AURenderCallbackStruct{onInput, this});
    }
    if (status == noErr) status = AudioUnitInitialize(mUnit);
    if (status != noErr) return status;

    mKernel.prepare(sampleRate);
    mNextSampleTime = -1;
    mGlitches = 0;
    mCaptureSampleRate = sampleRate;
    status = AudioOutputUnitStart(mUnit);
    if (status != noErr) return status;
    mMode = mode;
    mSampleRate = sampleRate;
    return noErr;
}

void LiveEngine::close() {
    if (mUnit) {
        AudioOutputUnitStop(mUnit);  // returns once no callback is running
        AudioUnitUninitialize(mUnit);
        AudioComponentInstanceDispose(mUnit);
        mUnit = nullptr;
    }
    mMode = Mode::Off;
    mSampleRate = 0;
}

OSStatus LiveEngine::renderInput(AudioUnitRenderActionFlags *flags, const AudioTimeStamp *time, UInt32 frames) {
    AudioBufferList list;
    list.mNumberBuffers = 1;
    list.mBuffers[0] = {1, static_cast<UInt32>(frames * sizeof(float)), mInputBuffer.get()};
    return AudioUnitRender(mUnit, flags, time, kInputBus, frames, &list);
}

OSStatus LiveEngine::onOutput(void *context, AudioUnitRenderActionFlags *flags, const AudioTimeStamp *time,
                              UInt32 /*bus*/, UInt32 frames, AudioBufferList *data) {
    auto *self = static_cast<LiveEngine *>(context);
    if (data->mNumberBuffers == 0 || frames > kMaxFrames) return noErr;
    self->mIoFrames.store(static_cast<int32_t>(frames), std::memory_order_relaxed);

    if (time->mFlags & kAudioTimeStampSampleTimeValid) {
        if (self->mNextSampleTime >= 0 && std::fabs(time->mSampleTime - self->mNextSampleTime) > 0.5) {
            self->mGlitches.fetch_add(1, std::memory_order_relaxed);
        }
        self->mNextSampleTime = time->mSampleTime + frames;
    }

    AudioUnitRenderActionFlags inputFlags = 0;
    const OSStatus status = self->renderInput(&inputFlags, time, frames);
    const int32_t available = status == noErr ? static_cast<int32_t>(frames) : 0;

    auto *first = static_cast<float *>(data->mBuffers[0].mData);
    self->mKernel.process(self->mInputBuffer.get(), available, first, static_cast<int32_t>(frames));
    for (UInt32 i = 1; i < data->mNumberBuffers; ++i) {
        std::memcpy(data->mBuffers[i].mData, first, frames * sizeof(float));
    }
    *flags &= ~kAudioUnitRenderAction_OutputIsSilence;
    return noErr;
}

OSStatus LiveEngine::onInput(void *context, AudioUnitRenderActionFlags *flags, const AudioTimeStamp *time,
                             UInt32 /*bus*/, UInt32 frames, AudioBufferList * /*data*/) {
    auto *self = static_cast<LiveEngine *>(context);
    if (frames > kMaxFrames) return noErr;
    self->mIoFrames.store(static_cast<int32_t>(frames), std::memory_order_relaxed);
    const OSStatus status = self->renderInput(flags, time, frames);
    if (status == noErr) self->mKernel.capture(self->mInputBuffer.get(), static_cast<int32_t>(frames));
    return status;
}

AVFStats LiveEngine::stats() {
    std::lock_guard<std::mutex> lock(mLock);
    return AVFStats{
            .sampleRate = mSampleRate,
            .ioBufferFrames = mIoFrames.load(std::memory_order_relaxed),
            .outputGlitches = mGlitches.load(std::memory_order_relaxed),
            .inputUnderflows = mKernel.inputUnderflows(),
            .inputLevelDb = 20.0f * std::log10(std::max(mKernel.takePeak(), 1e-5f)),
            .reductionDb = mKernel.reductionDb(),
    };
}
