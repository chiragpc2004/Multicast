// mc_core.h — MultiCast real-time core.
//
// Portable C11 (no CoreAudio types) so it can be unit-tested on any platform.
// Everything called from an audio thread here is lock-free, allocation-free
// and makes no system calls. Swift never runs on the audio threads: the
// CoreAudio trampolines in mc_coreaudio.c call straight into these functions.
//
// Threading model
//   * One producer thread (the capture IOProc / SCK queue / test tone timer)
//     calls mc_fanout_write(), which writes the same frames into every
//     consumer's ring.
//   * Each output device has its own consumer; its render thread calls
//     mc_consumer_render(). Each ring is therefore strictly SPSC.
//   * The control thread (main) creates/destroys consumers, publishes route
//     tables and changes gain / target latency through atomics.

#ifndef MC_CORE_H
#define MC_CORE_H

#include <stdint.h>
#include <stdbool.h>
#include <stddef.h>

#ifdef __cplusplus
extern "C" {
#endif

#define MC_CHANNELS 2            // internal bus is always stereo interleaved
#define MC_MAX_ROUTES 16         // max simultaneous output devices

// ---------------------------------------------------------------- ring buffer

typedef struct mc_ring mc_ring;

/// Capacity is rounded up to a power of two (frames, stereo).
mc_ring *mc_ring_create(uint32_t min_capacity_frames);
void mc_ring_destroy(mc_ring *r);
uint32_t mc_ring_capacity(const mc_ring *r);
/// Frames available to read (consumer view; safe from any thread, approximate).
uint32_t mc_ring_fill(const mc_ring *r);
/// Producer: writes up to `frames` interleaved stereo frames. Returns frames written.
/// Frames that do not fit are dropped (never overwrites unread data).
uint32_t mc_ring_write(mc_ring *r, const float *interleaved, uint32_t frames);
/// Producer: write from per-channel pointers with a stride (handles both
/// interleaved and non-interleaved sources). src_channels 1 = mono (duplicated).
uint32_t mc_ring_write_strided(mc_ring *r, const float *const *chan, uint32_t stride,
                               uint32_t src_channels, uint32_t frames);
/// Consumer: read `frames` interleaved stereo frames. Returns frames read.
uint32_t mc_ring_read(mc_ring *r, float *interleaved, uint32_t frames);
/// Consumer: discard up to `frames` frames. Returns frames discarded.
uint32_t mc_ring_skip(mc_ring *r, uint32_t frames);
/// Consumer: copy frame at offset `index` from the read head without consuming.
/// Caller must have checked index < fill.
void mc_ring_peek(const mc_ring *r, uint32_t index, float out[MC_CHANNELS]);
uint64_t mc_ring_overflow_frames(const mc_ring *r);
/// Producer: record that the frame at the current write position corresponds
/// to `host_time` (i.e. the stream position "now"). Lets the consumer
/// extrapolate the producer position to its own callback time, removing the
/// block-size sawtooth from the fill measurement.
void mc_ring_stamp(mc_ring *r, uint64_t host_time);
/// Consumer: read the last stamp. Returns false if none yet.
bool mc_ring_last_stamp(const mc_ring *r, uint64_t *pos, uint64_t *host_time);
/// Absolute read position (consumer thread).
uint64_t mc_ring_read_pos(const mc_ring *r);

// ------------------------------------------------------- PI drift controller

typedef struct {
    double kp;            // ratio correction per frame of error
    double ki;            // ratio correction per frame·second of integrated error
    double max_correction;// clamp on |correction| (e.g. 0.005 = 0.5 %)
    double ema_tau_s;     // time constant of the fill-level low-pass filter
} mc_pi_params;

typedef struct {
    mc_pi_params p;
    double fill_ema;      // filtered fill level (frames)
    double integral;      // ∫ error dt (frame·s)
    bool   primed;
} mc_pi;

/// Defaults tuned for a critically-damped-ish loop (natural period ~40 s,
/// damping ~0.9) at the given source rate.
mc_pi_params mc_pi_default_params(double src_rate);
void mc_pi_reset(mc_pi *pi, double initial_fill);
/// Feed one measurement (fill level after the callback, in frames) taken `dt`
/// seconds after the previous one. Returns the correction factor c: the
/// consumer should advance its read phase by nominal_step * (1 + c).
double mc_pi_update(mc_pi *pi, double fill, double target, double dt);

// ---------------------------------------------------------------- consumer

typedef enum {
    MC_STATE_PRIMING = 0,  // outputting silence until fill reaches target
    MC_STATE_RUNNING = 1,
} mc_consumer_state;

typedef struct {
    // Written by the render thread, read by the control thread.
    double   fill_ema_frames;
    double   correction_ppm;
    uint64_t underruns;          // times the ring ran dry while running
    uint64_t hard_resyncs;       // times we skipped/padded to re-align
    uint64_t overflow_frames;    // producer-side drops (consumer too slow / stalled)
    uint64_t last_render_host;   // host time of last render (heartbeat)
    uint64_t rendered_frames;
    double   peak;               // peak abs sample of last callback (meter)
    int      state;
} mc_consumer_stats;

typedef struct mc_consumer mc_consumer;

/// src_rate: rate of the captured stream. dst_rate: device rate.
/// ring_seconds: ring capacity. target_ms: initial desired latency.
/// host_ticks_per_sec: rate of the host clock used for timestamps (mach
/// ticks on macOS); 0 disables timestamp extrapolation (raw fill is used).
mc_consumer *mc_consumer_create(double src_rate, double dst_rate,
                                double ring_seconds, double target_ms,
                                double host_ticks_per_sec);
void mc_consumer_destroy(mc_consumer *c);
mc_ring *mc_consumer_ring(mc_consumer *c);

// Control-thread setters (atomic, take effect on the next render).
void mc_consumer_set_gain(mc_consumer *c, float gain);
void mc_consumer_set_target_ms(mc_consumer *c, double target_ms);
void mc_consumer_set_drift_correction(mc_consumer *c, bool enabled);
void mc_consumer_set_pi_params(mc_consumer *c, mc_pi_params p);
void mc_consumer_get_stats(const mc_consumer *c, mc_consumer_stats *out);
double mc_consumer_dst_rate(const mc_consumer *c);

/// Render thread. Writes `frames` frames to the non-interleaved channel
/// buffers `out[0..out_channels)`. Channels beyond 2 receive silence; a mono
/// device receives (L+R)/2. host_time is the host-clock time at which the
/// first frame of this buffer will be presented; it drives the latency
/// estimate (with producer stamps) and the heartbeat.
void mc_consumer_render(mc_consumer *c, float *const *out, uint32_t out_channels,
                        uint32_t frames, uint64_t host_time);

// ---------------------------------------------------------------- fan-out

typedef struct mc_fanout mc_fanout;

mc_fanout *mc_fanout_create(void);
/// Destroys the fan-out. The producer must already be stopped.
void mc_fanout_destroy(mc_fanout *f);
/// Control thread: publish a new set of consumers. Blocks (sleeping, not
/// spinning on the audio thread) until the producer is no longer using the
/// previous table, so after it returns any consumer that was removed can be
/// destroyed safely. Pass count 0 to detach everything.
void mc_fanout_set_routes(mc_fanout *f, mc_consumer *const *consumers, uint32_t count);
/// Producer thread: write frames to every routed consumer's ring.
/// `chan[i]` points at the first sample of channel i, `stride` is the distance
/// in floats between consecutive frames of one channel (1 = non-interleaved,
/// N = interleaved N channels). `host_time_end` is the host time of the
/// instant just after the block's last frame (capture time of the next frame);
/// pass 0 if unknown.
void mc_fanout_write(mc_fanout *f, const float *const *chan, uint32_t stride,
                     uint32_t src_channels, uint32_t frames, uint64_t host_time_end);
/// Total frames the producer has pushed (for "is capture alive" checks).
uint64_t mc_fanout_frames_written(const mc_fanout *f);

// ---------------------------------------------------------------- test tone

/// A producer clocked by the host clock: each pump() call emits exactly the
/// frames that have become due since start, so it behaves like a real capture
/// device with its own clock (useful for bring-up and for the "two devices
/// play the same test tone" milestone). Single-threaded use only.
typedef struct mc_tone mc_tone;
mc_tone *mc_tone_create(double rate, double freq_hz, float amplitude, double host_ticks_per_sec);
void mc_tone_destroy(mc_tone *t);
/// Alternates L/R beeps every second when true (handy for checking channel
/// mapping and alignment by ear); a continuous tone on both channels otherwise.
void mc_tone_set_beeps(mc_tone *t, bool beeps);
/// Emit all frames due at host time `now` into the fan-out. Returns frames emitted.
uint32_t mc_tone_pump(mc_tone *t, mc_fanout *f, uint64_t now);

#ifdef __cplusplus
}
#endif
#endif // MC_CORE_H
