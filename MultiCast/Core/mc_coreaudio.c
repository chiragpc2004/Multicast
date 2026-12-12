// mc_coreaudio.c — see mc_coreaudio.h.
#include "mc_coreaudio.h"
#include <mach/mach_time.h>

#define MC_MAX_OUT_CHANNELS 32

OSStatus mc_auhal_render(void *refCon, AudioUnitRenderActionFlags *ioActionFlags,
                         const AudioTimeStamp *inTimeStamp, UInt32 inBusNumber,
                         UInt32 inNumberFrames, AudioBufferList *ioData) {
    (void)inBusNumber;
    mc_consumer *c = (mc_consumer *)refCon;
    if (!c || !ioData) return noErr;
    float *chans[MC_MAX_OUT_CHANNELS];
    UInt32 n = ioData->mNumberBuffers;
    if (n > MC_MAX_OUT_CHANNELS) n = MC_MAX_OUT_CHANNELS;
    for (UInt32 i = 0; i < n; i++) chans[i] = (float *)ioData->mBuffers[i].mData;
    for (UInt32 i = n; i < ioData->mNumberBuffers; i++) {
        if (ioData->mBuffers[i].mData) {
            __builtin_memset(ioData->mBuffers[i].mData, 0, ioData->mBuffers[i].mDataByteSize);
        }
    }
    UInt64 host = (inTimeStamp && (inTimeStamp->mFlags & kAudioTimeStampHostTimeValid))
                      ? inTimeStamp->mHostTime : mach_absolute_time();
    mc_consumer_render(c, chans, n, inNumberFrames, host);
    if (ioActionFlags && n == 0) *ioActionFlags |= kAudioUnitRenderAction_OutputIsSilence;
    return noErr;
}

void mc_fanout_write_abl(mc_capture_ctx *ctx, const AudioBufferList *abl, UInt32 frames,
                         UInt64 first_frame_host) {
    if (!ctx || !ctx->fanout || !abl || abl->mNumberBuffers == 0 || frames == 0) return;
    const float *chan[2];
    UInt32 stride, channels;
    const AudioBuffer *b0 = &abl->mBuffers[0];
    if (!b0->mData || b0->mNumberChannels == 0) return;
    if (abl->mNumberBuffers == 1) {
        // Interleaved (or mono).
        stride = b0->mNumberChannels;
        channels = b0->mNumberChannels >= 2 ? 2 : 1;
        UInt32 have = b0->mDataByteSize / (UInt32)(sizeof(float) * stride);
        if (have < frames) frames = have;
        chan[0] = (const float *)b0->mData;
        chan[1] = channels == 2 ? chan[0] + 1 : chan[0];
    } else {
        // Non-interleaved: one buffer per channel.
        stride = 1;
        channels = 2;
        const AudioBuffer *b1 = &abl->mBuffers[1];
        if (!b1->mData) channels = 1;
        UInt32 have = b0->mDataByteSize / (UInt32)sizeof(float);
        if (have < frames) frames = have;
        chan[0] = (const float *)b0->mData;
        chan[1] = channels == 2 ? (const float *)b1->mData : chan[0];
    }
    UInt64 end_host = 0;
    if (first_frame_host && ctx->sample_rate > 0) {
        end_host = first_frame_host +
                   (UInt64)((double)frames / ctx->sample_rate * ctx->host_ticks_per_sec);
    }
    mc_fanout_write(ctx->fanout, chan, stride, channels, frames, end_host);
}

OSStatus mc_tap_ioproc(AudioObjectID inDevice, const AudioTimeStamp *inNow,
                       const AudioBufferList *inInputData, const AudioTimeStamp *inInputTime,
                       AudioBufferList *outOutputData, const AudioTimeStamp *inOutputTime,
                       void *inClientData) {
    (void)inDevice; (void)inNow; (void)inOutputTime;
    mc_capture_ctx *ctx = (mc_capture_ctx *)inClientData;
    // We never output through the capture aggregate.
    if (outOutputData) {
        for (UInt32 i = 0; i < outOutputData->mNumberBuffers; i++) {
            if (outOutputData->mBuffers[i].mData) {
                __builtin_memset(outOutputData->mBuffers[i].mData, 0,
                                 outOutputData->mBuffers[i].mDataByteSize);
            }
        }
    }
    if (!ctx || !inInputData || inInputData->mNumberBuffers == 0) return noErr;
    const AudioBuffer *b0 = &inInputData->mBuffers[0];
    UInt32 per_frame = (inInputData->mNumberBuffers == 1 ? b0->mNumberChannels : 1) * (UInt32)sizeof(float);
    if (per_frame == 0) return noErr;
    UInt32 frames = b0->mDataByteSize / per_frame;
    UInt64 host = (inInputTime && (inInputTime->mFlags & kAudioTimeStampHostTimeValid))
                      ? inInputTime->mHostTime : 0;
    mc_fanout_write_abl(ctx, inInputData, frames, host);
    return noErr;
}

const AURenderCallback mc_auhal_render_callback = mc_auhal_render;
const AudioDeviceIOProc mc_tap_ioproc_callback = mc_tap_ioproc;

double mc_host_ticks_per_second(void) {
    mach_timebase_info_data_t tb;
    mach_timebase_info(&tb);
    return 1e9 * (double)tb.denom / (double)tb.numer;
}

UInt64 mc_host_now(void) { return mach_absolute_time(); }
