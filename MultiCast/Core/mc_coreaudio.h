// mc_coreaudio.h — CoreAudio-facing trampolines (macOS only).
//
// These are the only functions CoreAudio calls on its real-time threads.
// They are plain C, call nothing but mc_core, allocate nothing and take no
// locks, so no Swift runtime code (retain/release, exclusivity checks,
// metadata lookups, logging) can ever run inside an IOProc.

#ifndef MC_COREAUDIO_H
#define MC_COREAUDIO_H

#include <AudioToolbox/AudioToolbox.h>
#include <CoreAudio/CoreAudio.h>
#include "mc_core.h"

#ifdef __cplusplus
extern "C" {
#endif

/// AURenderCallback for an AUHAL output unit. refCon = mc_consumer*.
/// The unit's input-scope stream format must be Float32, non-interleaved.
OSStatus mc_auhal_render(void *refCon, AudioUnitRenderActionFlags *ioActionFlags,
                         const AudioTimeStamp *inTimeStamp, UInt32 inBusNumber,
                         UInt32 inNumberFrames, AudioBufferList *ioData);

/// Producer context for capture IOProcs.
typedef struct {
    mc_fanout *fanout;
    double sample_rate;          // of the captured stream
    double host_ticks_per_sec;
} mc_capture_ctx;

/// AudioDeviceIOProc for an aggregate device that contains a process tap.
/// refCon = mc_capture_ctx*. Reads the tap's input and fans it out.
OSStatus mc_tap_ioproc(AudioObjectID inDevice, const AudioTimeStamp *inNow,
                       const AudioBufferList *inInputData, const AudioTimeStamp *inInputTime,
                       AudioBufferList *outOutputData, const AudioTimeStamp *inOutputTime,
                       void *inClientData);

/// Fan out an AudioBufferList of Float32 samples (interleaved or not).
/// `first_frame_host` is the host time of the first frame (0 if unknown).
void mc_fanout_write_abl(mc_capture_ctx *ctx, const AudioBufferList *abl, UInt32 frames,
                         UInt64 first_frame_host);

/// The same functions as exactly-typed function-pointer constants, so Swift
/// can pass them where CoreAudio expects AURenderCallback / AudioDeviceIOProc
/// without any nullability mismatch.
extern const AURenderCallback mc_auhal_render_callback;
extern const AudioDeviceIOProc mc_tap_ioproc_callback;

/// mach_absolute_time() ticks per second.
double mc_host_ticks_per_second(void);
UInt64 mc_host_now(void);

#ifdef __cplusplus
}
#endif
#endif
