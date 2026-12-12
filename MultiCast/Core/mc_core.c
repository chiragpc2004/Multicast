// mc_core.c — see mc_core.h for the threading contract.

#if !defined(__APPLE__) && !defined(_POSIX_C_SOURCE)
#define _POSIX_C_SOURCE 200809L
#endif
#include "mc_core.h"

#include <math.h>
#include <stdatomic.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

// ============================================================== ring buffer
//
// Positions are monotonically increasing 64-bit frame counters; they never
// wrap in practice (2^64 frames at 192 kHz is ~3 million years). The index
// into the storage is pos & mask. Only the producer stores write_pos and only
// the consumer stores read_pos, so a release store / acquire load pair on
// each is sufficient.

struct mc_ring {
    float *buf;                       // capacity * MC_CHANNELS floats
    uint32_t capacity;                // frames, power of two
    uint32_t mask;
    _Alignas(64) _Atomic uint64_t write_pos;
    _Alignas(64) _Atomic uint64_t read_pos;
    _Alignas(64) _Atomic uint64_t overflow;
    // Producer timestamp, published with a seqlock.
    _Alignas(64) _Atomic uint32_t stamp_seq;
    _Atomic uint64_t stamp_pos;
    _Atomic uint64_t stamp_host;
};

static uint32_t next_pow2(uint32_t v) {
    if (v < 2) return 2;
    v--;
    v |= v >> 1; v |= v >> 2; v |= v >> 4; v |= v >> 8; v |= v >> 16;
    return v + 1;
}

mc_ring *mc_ring_create(uint32_t min_capacity_frames) {
    if (min_capacity_frames > (1u << 30)) return NULL;
    mc_ring *r = calloc(1, sizeof *r);
    if (!r) return NULL;
    r->capacity = next_pow2(min_capacity_frames);
    r->mask = r->capacity - 1;
    r->buf = calloc((size_t)r->capacity * MC_CHANNELS, sizeof(float));
    if (!r->buf) { free(r); return NULL; }
    atomic_init(&r->write_pos, 0);
    atomic_init(&r->read_pos, 0);
    atomic_init(&r->overflow, 0);
    atomic_init(&r->stamp_seq, 0);
    atomic_init(&r->stamp_pos, 0);
    atomic_init(&r->stamp_host, 0);
    return r;
}

void mc_ring_destroy(mc_ring *r) {
    if (!r) return;
    free(r->buf);
    free(r);
}

uint32_t mc_ring_capacity(const mc_ring *r) { return r->capacity; }

uint32_t mc_ring_fill(const mc_ring *r) {
    uint64_t w = atomic_load_explicit(&((mc_ring *)r)->write_pos, memory_order_acquire);
    uint64_t rd = atomic_load_explicit(&((mc_ring *)r)->read_pos, memory_order_acquire);
    return (uint32_t)(w - rd);
}

uint64_t mc_ring_overflow_frames(const mc_ring *r) {
    return atomic_load_explicit(&((mc_ring *)r)->overflow, memory_order_relaxed);
}

void mc_ring_stamp(mc_ring *r, uint64_t host_time) {
    uint64_t w = atomic_load_explicit(&r->write_pos, memory_order_relaxed);
    uint32_t s = atomic_load_explicit(&r->stamp_seq, memory_order_relaxed);
    atomic_store_explicit(&r->stamp_seq, s + 1, memory_order_relaxed);
    atomic_thread_fence(memory_order_release);
    atomic_store_explicit(&r->stamp_pos, w, memory_order_relaxed);
    atomic_store_explicit(&r->stamp_host, host_time, memory_order_relaxed);
    atomic_store_explicit(&r->stamp_seq, s + 2, memory_order_release);
}

bool mc_ring_last_stamp(const mc_ring *r, uint64_t *pos, uint64_t *host_time) {
    mc_ring *m = (mc_ring *)r;
    for (int tries = 0; tries < 8; tries++) {
        uint32_t s0 = atomic_load_explicit(&m->stamp_seq, memory_order_acquire);
        if (s0 == 0) return false;
        if (s0 & 1u) continue;
        uint64_t p = atomic_load_explicit(&m->stamp_pos, memory_order_relaxed);
        uint64_t h = atomic_load_explicit(&m->stamp_host, memory_order_relaxed);
        atomic_thread_fence(memory_order_acquire);
        if (atomic_load_explicit(&m->stamp_seq, memory_order_relaxed) == s0) {
            *pos = p; *host_time = h;
            return true;
        }
    }
    return false;   // producer is mid-update every time we look: use raw fill
}

uint64_t mc_ring_read_pos(const mc_ring *r) {
    return atomic_load_explicit(&((mc_ring *)r)->read_pos, memory_order_relaxed);
}

uint32_t mc_ring_write_strided(mc_ring *r, const float *const *chan, uint32_t stride,
                               uint32_t src_channels, uint32_t frames) {
    if (src_channels == 0 || frames == 0) return 0;
    uint64_t w = atomic_load_explicit(&r->write_pos, memory_order_relaxed);
    uint64_t rd = atomic_load_explicit(&r->read_pos, memory_order_acquire);
    uint32_t space = r->capacity - (uint32_t)(w - rd);
    uint32_t n = frames < space ? frames : space;
    if (n < frames) {
        atomic_fetch_add_explicit(&r->overflow, frames - n, memory_order_relaxed);
    }
    const float *L = chan[0];
    const float *R = src_channels > 1 ? chan[1] : chan[0];
    for (uint32_t i = 0; i < n; i++) {
        float *dst = r->buf + ((w + i) & r->mask) * MC_CHANNELS;
        dst[0] = L[(size_t)i * stride];
        dst[1] = R[(size_t)i * stride];
    }
    atomic_store_explicit(&r->write_pos, w + n, memory_order_release);
    return n;
}

uint32_t mc_ring_write(mc_ring *r, const float *interleaved, uint32_t frames) {
    const float *ch[2] = { interleaved, interleaved + 1 };
    return mc_ring_write_strided(r, ch, MC_CHANNELS, MC_CHANNELS, frames);
}

uint32_t mc_ring_read(mc_ring *r, float *interleaved, uint32_t frames) {
    uint64_t rd = atomic_load_explicit(&r->read_pos, memory_order_relaxed);
    uint64_t w = atomic_load_explicit(&r->write_pos, memory_order_acquire);
    uint32_t avail = (uint32_t)(w - rd);
    uint32_t n = frames < avail ? frames : avail;
    for (uint32_t i = 0; i < n; i++) {
        const float *src = r->buf + ((rd + i) & r->mask) * MC_CHANNELS;
        interleaved[i * MC_CHANNELS + 0] = src[0];
        interleaved[i * MC_CHANNELS + 1] = src[1];
    }
    atomic_store_explicit(&r->read_pos, rd + n, memory_order_release);
    return n;
}

uint32_t mc_ring_skip(mc_ring *r, uint32_t frames) {
    uint64_t rd = atomic_load_explicit(&r->read_pos, memory_order_relaxed);
    uint64_t w = atomic_load_explicit(&r->write_pos, memory_order_acquire);
    uint32_t avail = (uint32_t)(w - rd);
    uint32_t n = frames < avail ? frames : avail;
    atomic_store_explicit(&r->read_pos, rd + n, memory_order_release);
    return n;
}

void mc_ring_peek(const mc_ring *r, uint32_t index, float out[MC_CHANNELS]) {
    uint64_t rd = atomic_load_explicit(&((mc_ring *)r)->read_pos, memory_order_relaxed);
    const float *src = r->buf + ((rd + index) & r->mask) * MC_CHANNELS;
    out[0] = src[0];
    out[1] = src[1];
}

// ======================================================= PI drift controller

mc_pi_params mc_pi_default_params(double src_rate) {
    // Plant: d(err)/dt ≈ -R·c + R·drift, with R = src_rate (frames/s).
    // With c = kp·e + ki·∫e the closed loop is e'' + R·kp·e' + R·ki·e = 0,
    // so ωn = sqrt(R·ki) and ζ = R·kp / (2ωn).
    const double wn = 0.15;   // rad/s → ~42 s natural period, slow & inaudible
    const double zeta = 0.9;
    double R = src_rate > 0 ? src_rate : 48000.0;
    mc_pi_params p;
    p.ki = (wn * wn) / R;
    p.kp = (2.0 * zeta * wn) / R;
    p.max_correction = 0.002;  // ±2000 ppm, ≈ ±3.5 cents worst case
    p.ema_tau_s = 0.5;
    return p;
}

void mc_pi_reset(mc_pi *pi, double initial_fill) {
    pi->fill_ema = initial_fill;
    pi->integral = 0.0;
    pi->primed = true;
}

double mc_pi_update(mc_pi *pi, double fill, double target, double dt) {
    if (!pi->primed) mc_pi_reset(pi, fill);
    if (dt <= 0) dt = 1e-3;
    double alpha = 1.0 - exp(-dt / pi->p.ema_tau_s);
    pi->fill_ema += alpha * (fill - pi->fill_ema);
    double e = pi->fill_ema - target;

    // Conditional integration (anti-windup): don't integrate while the output
    // is saturated in the direction the error would push it further. Also
    // bound the integral itself to the actuator range.
    double c_unsat = pi->p.kp * e + pi->p.ki * pi->integral;
    bool saturated = (c_unsat > pi->p.max_correction && e > 0) ||
                     (c_unsat < -pi->p.max_correction && e < 0);
    if (!saturated) {
        double lim = pi->p.ki > 0 ? pi->p.max_correction / pi->p.ki : 0;
        pi->integral += e * dt;
        if (pi->integral > lim) pi->integral = lim;
        if (pi->integral < -lim) pi->integral = -lim;
    }

    double c = pi->p.kp * e + pi->p.ki * pi->integral;
    if (c > pi->p.max_correction) c = pi->p.max_correction;
    if (c < -pi->p.max_correction) c = -pi->p.max_correction;
    return c;
}

// ================================================================ consumer

struct mc_consumer {
    mc_ring *ring;
    double src_rate;
    double dst_rate;
    double nominal_step;              // source frames per output frame
    double host_ticks_per_sec;        // 0 = no timestamp extrapolation
    uint64_t last_host;               // previous render host time

    _Atomic float gain_target;
    _Atomic double target_ms;
    _Atomic bool drift_enabled;

    // Render-thread-only state.
    mc_pi pi;
    double correction;
    double frac;                      // resampler phase in [0,1)
    float hist[4][MC_CHANNELS];       // x[-1], x[0], x[1], x[2]
    float gain_cur;
    int state;

    // Stats published with a seqlock (writer: render thread).
    _Atomic uint32_t stats_seq;
    mc_consumer_stats stats;
};

mc_consumer *mc_consumer_create(double src_rate, double dst_rate,
                                double ring_seconds, double target_ms,
                                double host_ticks_per_sec) {
    if (src_rate <= 0 || dst_rate <= 0 || ring_seconds <= 0) return NULL;
    mc_consumer *c = calloc(1, sizeof *c);
    if (!c) return NULL;
    c->ring = mc_ring_create((uint32_t)ceil(src_rate * ring_seconds));
    if (!c->ring) { free(c); return NULL; }
    c->src_rate = src_rate;
    c->dst_rate = dst_rate;
    c->nominal_step = src_rate / dst_rate;
    c->host_ticks_per_sec = host_ticks_per_sec > 0 ? host_ticks_per_sec : 0;
    atomic_init(&c->gain_target, 1.0f);
    atomic_init(&c->target_ms, target_ms);
    atomic_init(&c->drift_enabled, true);
    atomic_init(&c->stats_seq, 0);
    c->pi.p = mc_pi_default_params(src_rate);
    c->gain_cur = 1.0f;
    c->state = MC_STATE_PRIMING;
    return c;
}

void mc_consumer_destroy(mc_consumer *c) {
    if (!c) return;
    mc_ring_destroy(c->ring);
    free(c);
}

mc_ring *mc_consumer_ring(mc_consumer *c) { return c->ring; }
double mc_consumer_dst_rate(const mc_consumer *c) { return c->dst_rate; }

void mc_consumer_set_gain(mc_consumer *c, float gain) {
    if (!(gain >= 0.0f)) gain = 0.0f;   // also rejects NaN
    if (gain > 4.0f) gain = 4.0f;
    atomic_store_explicit(&c->gain_target, gain, memory_order_relaxed);
}

void mc_consumer_set_target_ms(mc_consumer *c, double target_ms) {
    if (!(target_ms >= 1.0)) target_ms = 1.0;
    double max_ms = 0.8 * 1000.0 * mc_ring_capacity(c->ring) / c->src_rate;
    if (target_ms > max_ms) target_ms = max_ms;
    atomic_store_explicit(&c->target_ms, target_ms, memory_order_relaxed);
}

void mc_consumer_set_drift_correction(mc_consumer *c, bool enabled) {
    atomic_store_explicit(&c->drift_enabled, enabled, memory_order_relaxed);
}

void mc_consumer_set_pi_params(mc_consumer *c, mc_pi_params p) {
    // Only valid before the consumer is attached to a running device.
    c->pi.p = p;
}

void mc_consumer_get_stats(const mc_consumer *c, mc_consumer_stats *out) {
    mc_consumer *m = (mc_consumer *)c;
    for (int tries = 0; tries < 1000; tries++) {
        uint32_t s0 = atomic_load_explicit(&m->stats_seq, memory_order_acquire);
        if (s0 & 1u) continue;
        memcpy(out, &m->stats, sizeof *out);
        atomic_thread_fence(memory_order_acquire);
        uint32_t s1 = atomic_load_explicit(&m->stats_seq, memory_order_relaxed);
        if (s0 == s1) break;
    }
    out->overflow_frames = mc_ring_overflow_frames(c->ring);
}

static inline float hermite(float xm1, float x0, float x1, float x2, float t) {
    // Catmull-Rom cubic: exact for linear signals, C1 continuous.
    float c1 = 0.5f * (x1 - xm1);
    float c2 = xm1 - 2.5f * x0 + 2.0f * x1 - 0.5f * x2;
    float c3 = 0.5f * (x2 - xm1) + 1.5f * (x0 - x1);
    return ((c3 * t + c2) * t + c1) * t + x0;
}

static void write_silence(float *const *out, uint32_t out_channels, uint32_t frames) {
    for (uint32_t ch = 0; ch < out_channels; ch++) {
        if (out[ch]) memset(out[ch], 0, frames * sizeof(float));
    }
}

static void publish_stats(mc_consumer *c, uint32_t frames, uint64_t host_time, float peak) {
    atomic_fetch_add_explicit(&c->stats_seq, 1, memory_order_relaxed);
    atomic_thread_fence(memory_order_release);
    c->stats.fill_ema_frames = c->pi.fill_ema;
    c->stats.correction_ppm = c->correction * 1e6;
    c->stats.last_render_host = host_time;
    c->stats.rendered_frames += frames;
    c->stats.peak = peak;
    c->stats.state = c->state;
    atomic_fetch_add_explicit(&c->stats_seq, 1, memory_order_release);
}

static void bump_counter(mc_consumer *c, uint64_t *field) {
    atomic_fetch_add_explicit(&c->stats_seq, 1, memory_order_relaxed);
    atomic_thread_fence(memory_order_release);
    (*field)++;
    atomic_fetch_add_explicit(&c->stats_seq, 1, memory_order_release);
}

void mc_consumer_render(mc_consumer *c, float *const *out, uint32_t out_channels,
                        uint32_t frames, uint64_t host_time) {
    if (frames == 0) return;
    const double target_ms = atomic_load_explicit(&c->target_ms, memory_order_relaxed);
    const bool drift = atomic_load_explicit(&c->drift_enabled, memory_order_relaxed);
    const float gain_target = atomic_load_explicit(&c->gain_target, memory_order_relaxed);
    const double target = target_ms * c->src_rate / 1000.0;
    const double dt = frames / c->dst_rate;

    uint32_t avail = mc_ring_fill(c->ring);

    // ---- priming: wait until we have `target` frames, then start exactly on it.
    if (c->state == MC_STATE_PRIMING) {
        // Target must cover one device block plus the producer's block, or we
        // would underrun every cycle; the control layer sizes it accordingly.
        double need = target + 4.0;                     // +4 for the history window
        if ((double)avail < need) {
            write_silence(out, out_channels, frames);
            publish_stats(c, frames, host_time, 0.0f);
            return;
        }
        uint32_t excess = (uint32_t)((double)avail - need);
        if (excess) mc_ring_skip(c->ring, excess);
        for (int k = 0; k < 4; k++) mc_ring_peek(c->ring, (uint32_t)k, c->hist[k]);
        mc_ring_skip(c->ring, 4);
        c->frac = 0.0;
        c->correction = 0.0;
        mc_pi_reset(&c->pi, (double)mc_ring_fill(c->ring));
        c->state = MC_STATE_RUNNING;
        avail = mc_ring_fill(c->ring);
    }

    // ---- running: resample `frames` output frames out of the ring.
    double step = c->nominal_step * (1.0 + (drift ? c->correction : 0.0));
    // Input frames this block will pull = floor(frac + frames*step) (+1 margin).
    double will_pull = floor(c->frac + (double)frames * step) + 1.0;
    if ((double)avail < will_pull) {
        // Underrun: never play garbage, re-prime instead (audible gap, counted).
        write_silence(out, out_channels, frames);
        c->state = MC_STATE_PRIMING;
        bump_counter(c, &c->stats.underruns);
        publish_stats(c, frames, host_time, 0.0f);
        return;
    }

    float *L = out_channels > 0 ? out[0] : NULL;
    float *R = out_channels > 1 ? out[1] : NULL;
    float g = c->gain_cur;
    const float g_inc = (gain_target - g) / (float)frames;   // per-block linear ramp
    float peak = 0.0f;
    uint32_t pulled = 0;
    double frac = c->frac;
    const bool passthrough = (step == 1.0 && frac == 0.0);

    for (uint32_t i = 0; i < frames; i++) {
        float l, r;
        if (passthrough) {
            l = c->hist[1][0];
            r = c->hist[1][1];
        } else {
            float t = (float)frac;
            l = hermite(c->hist[0][0], c->hist[1][0], c->hist[2][0], c->hist[3][0], t);
            r = hermite(c->hist[0][1], c->hist[1][1], c->hist[2][1], c->hist[3][1], t);
        }
        g += g_inc;
        l *= g; r *= g;
        float al = fabsf(l), ar = fabsf(r);
        if (al > peak) peak = al;
        if (ar > peak) peak = ar;
        if (R) { if (L) L[i] = l; R[i] = r; }
        else if (L) L[i] = 0.5f * (l + r);

        frac += step;
        while (frac >= 1.0) {
            frac -= 1.0;
            memmove(c->hist[0], c->hist[1], sizeof c->hist[0] * 3);
            mc_ring_peek(c->ring, pulled, c->hist[3]);
            pulled++;
        }
    }
    c->gain_cur = gain_target;
    c->frac = frac;
    mc_ring_skip(c->ring, pulled);
    for (uint32_t ch = 2; ch < out_channels; ch++) {
        if (out[ch]) memset(out[ch], 0, frames * sizeof(float));
    }

    // ---- control: measure, then either hard-resync or steer with the PI loop.
    // The controlled quantity is the fill *before* this block was consumed:
    // that is what sets the latency of the block's first sample, and it does
    // not depend on the device's buffer size (fill-after would bias a device
    // with 1024-frame buffers ~half a block later than one with 256).
    double fill = (double)avail;
    {
        // Timestamp extrapolation: where is the producer *right now* (at this
        // buffer's presentation time)? fill = that position − our read head.
        // Removes the producer-block sawtooth that raw fill levels carry.
        uint64_t spos, shost;
        if (c->host_ticks_per_sec > 0 && host_time != 0 &&
            mc_ring_last_stamp(c->ring, &spos, &shost) && shost != 0) {
            double age = ((double)host_time - (double)shost) / c->host_ticks_per_sec;
            // Only trust a fresh stamp; a stalled producer must not look full.
            if (age > -0.5 && age < 0.25) {
                double read_head = (double)(mc_ring_read_pos(c->ring) - pulled);
                double prod_now = (double)spos + age * c->src_rate;
                fill = prod_now - read_head;
            }
        }
    }
    double hard_thr = 0.040 * c->src_rate + 2.0 * frames * c->nominal_step;
    double err_now = fill - target;
    if (err_now > hard_thr) {
        // Way too much buffered (e.g. delay slider moved down, or a stall
        // ended): drop the excess at once rather than chipmunking for seconds.
        mc_ring_skip(c->ring, (uint32_t)err_now);
        mc_pi_reset(&c->pi, target);
        c->correction = 0.0;
        bump_counter(c, &c->stats.hard_resyncs);
    } else if (err_now < -hard_thr) {
        // Way too little (delay slider moved up): re-prime, i.e. insert silence.
        c->state = MC_STATE_PRIMING;
        c->correction = 0.0;
        bump_counter(c, &c->stats.hard_resyncs);
    } else if (drift) {
        c->correction = mc_pi_update(&c->pi, fill, target, dt);
    } else {
        // Keep the filter tracking so stats stay meaningful.
        mc_pi_update(&c->pi, fill, target, dt);
        c->correction = 0.0;
    }
    publish_stats(c, frames, host_time, peak);
}

// ================================================================= fan-out

typedef struct {
    uint32_t count;
    mc_consumer *c[MC_MAX_ROUTES];
} mc_routes;

struct mc_fanout {
    _Atomic(mc_routes *) current;
    _Atomic uint64_t active;          // odd while the producer is inside write()
    _Atomic uint64_t frames_written;
};

mc_fanout *mc_fanout_create(void) {
    mc_fanout *f = calloc(1, sizeof *f);
    if (!f) return NULL;
    mc_routes *empty = calloc(1, sizeof *empty);
    if (!empty) { free(f); return NULL; }
    atomic_init(&f->current, empty);
    atomic_init(&f->active, 0);
    atomic_init(&f->frames_written, 0);
    return f;
}

void mc_fanout_destroy(mc_fanout *f) {
    if (!f) return;
    free(atomic_load(&f->current));
    free(f);
}

static void sleep_ms(long ms) {
    struct timespec ts = { 0, ms * 1000000L };
    nanosleep(&ts, NULL);
}

void mc_fanout_set_routes(mc_fanout *f, mc_consumer *const *consumers, uint32_t count) {
    if (count > MC_MAX_ROUTES) count = MC_MAX_ROUTES;
    mc_routes *next = calloc(1, sizeof *next);
    if (!next) return;   // keep the old table; caller will see no change
    next->count = count;
    for (uint32_t i = 0; i < count; i++) next->c[i] = consumers[i];

    mc_routes *old = atomic_exchange(&f->current, next);   // seq_cst

    // Grace period: if the producer is inside write() it may still hold `old`.
    uint64_t a = atomic_load(&f->active);
    if (a & 1u) {
        for (int i = 0; i < 2000 && atomic_load(&f->active) == a; i++) sleep_ms(1);
    }
    free(old);
}

void mc_fanout_write(mc_fanout *f, const float *const *chan, uint32_t stride,
                     uint32_t src_channels, uint32_t frames, uint64_t host_time_end) {
    atomic_fetch_add(&f->active, 1);                     // enter (odd)
    mc_routes *routes = atomic_load(&f->current);
    for (uint32_t i = 0; i < routes->count; i++) {
        mc_ring *r = mc_consumer_ring(routes->c[i]);
        mc_ring_write_strided(r, chan, stride, src_channels, frames);
        if (host_time_end) mc_ring_stamp(r, host_time_end);
    }
    atomic_fetch_add_explicit(&f->frames_written, frames, memory_order_relaxed);
    atomic_fetch_add(&f->active, 1);                     // leave (even)
}

uint64_t mc_fanout_frames_written(const mc_fanout *f) {
    return atomic_load_explicit(&((mc_fanout *)f)->frames_written, memory_order_relaxed);
}

// =============================================================== test tone

struct mc_tone {
    double rate, freq, tps;
    float amp;
    bool beeps;
    double phase;
    uint64_t start_host;
    uint64_t frames_out;
    bool started;
};

mc_tone *mc_tone_create(double rate, double freq_hz, float amplitude, double host_ticks_per_sec) {
    if (rate <= 0 || host_ticks_per_sec <= 0) return NULL;
    mc_tone *t = calloc(1, sizeof *t);
    if (!t) return NULL;
    t->rate = rate; t->freq = freq_hz; t->amp = amplitude; t->tps = host_ticks_per_sec;
    t->beeps = true;
    return t;
}

void mc_tone_destroy(mc_tone *t) { free(t); }
void mc_tone_set_beeps(mc_tone *t, bool beeps) { t->beeps = beeps; }

uint32_t mc_tone_pump(mc_tone *t, mc_fanout *f, uint64_t now) {
    if (!t->started) { t->start_host = now; t->started = true; return 0; }
    if (now <= t->start_host) return 0;
    double elapsed = (double)(now - t->start_host) / t->tps;
    uint64_t due_total = (uint64_t)(elapsed * t->rate);
    if (due_total <= t->frames_out) return 0;
    uint64_t due = due_total - t->frames_out;
    if (due > (uint64_t)t->rate) {               // e.g. after a long stall: skip ahead
        t->frames_out = due_total - (uint64_t)(0.05 * t->rate);
        due = due_total - t->frames_out;
    }
    float L[512], R[512];
    uint32_t emitted = 0;
    const double inc = 2.0 * 3.14159265358979323846 * t->freq / t->rate;
    while (due > 0) {
        uint32_t n = due > 512 ? 512 : (uint32_t)due;
        for (uint32_t i = 0; i < n; i++) {
            uint64_t idx = t->frames_out + i;
            float v = t->amp * (float)sin(t->phase);
            t->phase += inc;
            if (t->phase > 6.283185307179586) t->phase -= 6.283185307179586;
            if (t->beeps) {
                // 200 ms beep at the top of each second, alternating L / R,
                // with 5 ms raised-cosine edges so there are no clicks.
                double sec = (double)idx / t->rate;
                uint64_t whole = (uint64_t)sec;
                double in = sec - (double)whole;
                float env = 0.0f;
                if (in < 0.2) {
                    double edge = 0.005;
                    if (in < edge) env = (float)(0.5 - 0.5 * cos(3.14159265358979323846 * in / edge));
                    else if (in > 0.2 - edge) env = (float)(0.5 - 0.5 * cos(3.14159265358979323846 * (0.2 - in) / edge));
                    else env = 1.0f;
                }
                bool left = (whole % 2) == 0;
                L[i] = left ? v * env : 0.0f;
                R[i] = left ? 0.0f : v * env;
            } else {
                L[i] = v; R[i] = v;
            }
        }
        t->frames_out += n;
        const float *ch[2] = { L, R };
        uint64_t end_host = t->start_host + (uint64_t)((double)t->frames_out / t->rate * t->tps);
        mc_fanout_write(f, ch, 1, 2, n, end_host);
        emitted += n;
        due -= n;
    }
    return emitted;
}
