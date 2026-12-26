#pragma once

#include <stdbool.h>
#include <stdint.h>

// C interface to the real-time audio code, so that Swift can call it.

#ifdef __cplusplus
extern "C" {
#endif

typedef struct {
    double sampleRate;
    // Frames per hardware callback, as last delivered.
    int32_t ioBufferFrames;
    // Gaps in the output clock (callbacks that came too late).
    int32_t outputGlitches;
    // Callbacks for which the microphone had no data.
    int32_t inputUnderflows;
    // Peak since the previous call, in dBFS.
    float inputLevelDb;
    // Attenuation currently applied by ambient reduction (<= 0 dB).
    float reductionDb;
} AVFStats;

// ---- Engine: owns the microphone ----

typedef struct AVFEngine AVFEngine;

AVFEngine *_Nonnull avf_engine_create(void);
void avf_engine_destroy(AVFEngine *_Nonnull engine);

// Opens, reconfigures or closes the audio unit so that exactly these features run, at
// `sampleRate` (the audio session's rate). Returns 0, or an OSStatus; after a failure
// nothing is open. The audio session must be active first.
int32_t avf_engine_set_modes(AVFEngine *_Nonnull engine, bool listen, bool capture, double sampleRate);

// Linear gain; smoothed, so it never clicks.
void avf_engine_set_volume(AVFEngine *_Nonnull engine, float gain);
void avf_engine_set_noise_reduction(AVFEngine *_Nonnull engine, bool enabled, float strength);
// Silences playback from the next callback on, without a fade. Safe from any thread.
void avf_engine_set_muted(AVFEngine *_Nonnull engine, bool muted);

// Copies captured mono samples into `dest`; returns how many. Lock-free; one reader at a time.
int32_t avf_engine_read_capture(AVFEngine *_Nonnull engine, float *_Nonnull dest, int32_t maxFrames);
double avf_engine_capture_sample_rate(AVFEngine *_Nonnull engine);
// Captured samples lost so far because the reader fell behind.
int32_t avf_engine_capture_dropped(AVFEngine *_Nonnull engine);
AVFStats avf_engine_stats(AVFEngine *_Nonnull engine);

// ---- Kernel: the engine's signal processing on its own, for tests ----

typedef struct AVFKernel AVFKernel;

AVFKernel *_Nonnull avf_kernel_create(double sampleRate);
void avf_kernel_destroy(AVFKernel *_Nonnull kernel);
void avf_kernel_set_volume(AVFKernel *_Nonnull kernel, float gain);
void avf_kernel_set_noise_reduction(AVFKernel *_Nonnull kernel, bool enabled, float strength);
void avf_kernel_set_muted(AVFKernel *_Nonnull kernel, bool muted);
void avf_kernel_set_capture(AVFKernel *_Nonnull kernel, bool enabled);
void avf_kernel_process(AVFKernel *_Nonnull kernel, const float *_Nonnull input, int32_t inputFrames,
                        float *_Nonnull output, int32_t outputFrames);
int32_t avf_kernel_read_capture(AVFKernel *_Nonnull kernel, float *_Nonnull dest, int32_t maxFrames);
int32_t avf_kernel_capture_dropped(AVFKernel *_Nonnull kernel);

#ifdef __cplusplus
}
#endif
