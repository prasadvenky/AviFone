#include "AudioCore.h"

#include "LiveEngine.h"
#include "LiveKernel.h"

struct AVFEngine : LiveEngine {};
struct AVFKernel : LiveKernel {};

AVFEngine *avf_engine_create(void) { return new AVFEngine(); }
void avf_engine_destroy(AVFEngine *engine) { delete engine; }
int32_t avf_engine_set_modes(AVFEngine *engine, bool listen, bool capture, double sampleRate) {
    return engine->setModes(listen, capture, sampleRate);
}
void avf_engine_set_volume(AVFEngine *engine, float gain) { engine->kernel().setVolume(gain); }
void avf_engine_set_noise_reduction(AVFEngine *engine, bool enabled, float strength) {
    engine->kernel().setNoiseReduction(enabled, strength);
}
void avf_engine_set_muted(AVFEngine *engine, bool muted) { engine->kernel().setMuted(muted); }
int32_t avf_engine_read_capture(AVFEngine *engine, float *dest, int32_t maxFrames) {
    return engine->kernel().readCapture(dest, maxFrames);
}
double avf_engine_capture_sample_rate(AVFEngine *engine) { return engine->captureSampleRate(); }
int32_t avf_engine_capture_dropped(AVFEngine *engine) { return engine->kernel().captureDropped(); }
AVFStats avf_engine_stats(AVFEngine *engine) { return engine->stats(); }

AVFKernel *avf_kernel_create(double sampleRate) {
    auto *kernel = new AVFKernel();
    kernel->prepare(sampleRate);
    return kernel;
}
void avf_kernel_destroy(AVFKernel *kernel) { delete kernel; }
void avf_kernel_set_volume(AVFKernel *kernel, float gain) { kernel->setVolume(gain); }
void avf_kernel_set_noise_reduction(AVFKernel *kernel, bool enabled, float strength) {
    kernel->setNoiseReduction(enabled, strength);
}
void avf_kernel_set_muted(AVFKernel *kernel, bool muted) { kernel->setMuted(muted); }
void avf_kernel_set_capture(AVFKernel *kernel, bool enabled) { kernel->setCaptureEnabled(enabled); }
void avf_kernel_process(AVFKernel *kernel, const float *input, int32_t inputFrames, float *output,
                        int32_t outputFrames) {
    kernel->process(input, inputFrames, output, outputFrames);
}
int32_t avf_kernel_read_capture(AVFKernel *kernel, float *dest, int32_t maxFrames) {
    return kernel->readCapture(dest, maxFrames);
}
int32_t avf_kernel_capture_dropped(AVFKernel *kernel) { return kernel->captureDropped(); }
