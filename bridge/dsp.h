// Real-time safe building blocks for the bridge: no locks, no allocation in
// the audio path.
//   * cm_ring      - lock-free single-producer/single-consumer float ring
//   * cm_shaper    - gain + soft peak limiter (producer side)
//   * cm_resampler - cubic resampler with a PI loop on ring fill level. It
//                    converts source rate -> virtual device rate and absorbs
//                    clock drift between the two, so there are no periodic
//                    under/overruns (the classic source of clicks).
#pragma once
#include <math.h>
#include <stdatomic.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

// ---------------------------------------------------------------- ring

typedef struct {
    float *buf;
    uint32_t size, mask;            // size is a power of two
    _Atomic uint64_t w, r;          // free-running indices
} cm_ring;

static inline bool cm_ring_init(cm_ring *q, uint32_t size_pow2) {
    q->buf = calloc(size_pow2, sizeof(float));
    q->size = size_pow2; q->mask = size_pow2 - 1;
    atomic_store(&q->w, 0); atomic_store(&q->r, 0);
    return q->buf != NULL;
}
static inline void cm_ring_free(cm_ring *q) { free(q->buf); q->buf = NULL; }

// Frames available to the consumer.
static inline uint32_t cm_ring_avail(cm_ring *q) {
    uint64_t w = atomic_load_explicit(&q->w, memory_order_acquire);
    uint64_t r = atomic_load_explicit(&q->r, memory_order_relaxed);
    return (uint32_t)(w - r);
}

// Producer. Returns frames written; the rest is dropped (overrun).
static inline uint32_t cm_ring_write(cm_ring *q, const float *src, uint32_t n) {
    uint64_t w = atomic_load_explicit(&q->w, memory_order_relaxed);
    uint64_t r = atomic_load_explicit(&q->r, memory_order_acquire);
    uint32_t space = q->size - (uint32_t)(w - r);
    if (n > space) n = space;
    for (uint32_t i = 0; i < n; i++) q->buf[(w + i) & q->mask] = src[i];
    atomic_store_explicit(&q->w, w + n, memory_order_release);
    return n;
}

// Consumer: pop one frame. Caller checks availability.
static inline float cm_ring_pop(cm_ring *q) {
    uint64_t r = atomic_load_explicit(&q->r, memory_order_relaxed);
    float v = q->buf[r & q->mask];
    atomic_store_explicit(&q->r, r + 1, memory_order_release);
    return v;
}

// Consumer: discard frames so that `keep` remain.
static inline void cm_ring_trim(cm_ring *q, uint32_t keep) {
    uint64_t w = atomic_load_explicit(&q->w, memory_order_acquire);
    uint64_t r = atomic_load_explicit(&q->r, memory_order_relaxed);
    if (w - r > keep) atomic_store_explicit(&q->r, w - keep, memory_order_release);
}

// ---------------------------------------------------------------- shaper

typedef struct {
    float gain;          // linear
    bool  limiter;
    float ceiling;       // linear, e.g. -1 dBFS
    float release;       // per-sample coefficient
    float env;
} cm_shaper;

static inline void cm_shaper_init(cm_shaper *s, double gain_db, bool limiter, double rate) {
    s->gain = (float)pow(10.0, gain_db / 20.0);
    s->limiter = limiter;
    s->ceiling = (float)pow(10.0, -1.0 / 20.0);
    s->release = (float)exp(-1.0 / (0.150 * rate));   // 150 ms release
    s->env = 0.0f;
}

static inline float cm_shape(cm_shaper *s, float x) {
    x *= s->gain;
    if (s->limiter) {
        float a = fabsf(x);
        s->env = a > s->env ? a : s->env * s->release + a * (1.0f - s->release);
        if (s->env > s->ceiling) x *= s->ceiling / s->env;
    }
    if (x > 1.0f) x = 1.0f; else if (x < -1.0f) x = -1.0f;
    return x;
}

// ---------------------------------------------------------------- resampler

typedef struct {
    double src_rate, dst_rate;
    double target;          // desired ring fill, source frames
    double frac;            // position between h[1] and h[2]
    float  h[4];
    double fill_avg, integ, corr;
    bool   primed;
    // stats (read by other threads; plain loads are fine for reporting)
    _Atomic uint32_t underruns, resets;
} cm_resampler;

static inline void cm_rs_init(cm_resampler *rs, double src_rate, double dst_rate, double target_frames) {
    memset(rs, 0, sizeof(*rs));
    rs->src_rate = src_rate; rs->dst_rate = dst_rate;
    rs->target = target_frames;
    rs->fill_avg = target_frames;
    rs->frac = 1.0;
}

static inline float cm_hermite(const float *h, float x) {
    float c0 = h[1];
    float c1 = 0.5f * (h[2] - h[0]);
    float c2 = h[0] - 2.5f * h[1] + 2.0f * h[2] - 0.5f * h[3];
    float c3 = 0.5f * (h[3] - h[0]) + 1.5f * (h[1] - h[2]);
    return ((c3 * x + c2) * x + c1) * x + c0;
}

// Fill `out` with n frames at dst_rate, consuming the ring at src_rate.
static inline void cm_rs_pull(cm_resampler *rs, cm_ring *q, float *out, uint32_t n) {
    uint32_t avail = cm_ring_avail(q);

    if (!rs->primed) {
        if (avail < (uint32_t)rs->target) { memset(out, 0, n * sizeof(float)); return; }
        cm_ring_trim(q, (uint32_t)rs->target);
        rs->primed = true; rs->fill_avg = rs->target; rs->integ = 0; rs->corr = 0;
        avail = cm_ring_avail(q);
    }
    // Way too much buffered (source stalled then burst, or big drift): snap back.
    if (avail > rs->target * 3.0 + 2048.0) {
        cm_ring_trim(q, (uint32_t)rs->target);
        atomic_fetch_add(&rs->resets, 1);
        rs->fill_avg = rs->target; rs->integ = 0;
        avail = cm_ring_avail(q);
    }

    const double step = rs->src_rate / rs->dst_rate * (1.0 + rs->corr);
    for (uint32_t i = 0; i < n; i++) {
        while (rs->frac >= 1.0) {
            if (avail == 0) {                       // underrun: fade to silence, re-prime
                atomic_fetch_add(&rs->underruns, 1);
                float last = rs->h[2];
                for (uint32_t k = i; k < n; k++) { last *= 0.95f; out[k] = last; }
                memset(rs->h, 0, sizeof(rs->h));
                rs->primed = false;
                return;
            }
            rs->h[0] = rs->h[1]; rs->h[1] = rs->h[2]; rs->h[2] = rs->h[3];
            rs->h[3] = cm_ring_pop(q);
            avail--;
            rs->frac -= 1.0;
        }
        out[i] = cm_hermite(rs->h, (float)rs->frac);
        rs->frac += step;
    }

    // PI loop: keep the ring at `target`. Correction is limited to +-2000 ppm
    // (real crystals drift < 200 ppm), so pitch change is inaudible.
    double fill = (double)cm_ring_avail(q);
    rs->fill_avg += 0.02 * (fill - rs->fill_avg);
    double err = (rs->fill_avg - rs->target) / rs->src_rate;          // seconds
    double dt = (double)n / rs->dst_rate;
    rs->integ += err * dt;
    if (rs->integ > 0.1) rs->integ = 0.1; else if (rs->integ < -0.1) rs->integ = -0.1;
    double c = 0.2 * err + 0.02 * rs->integ;
    if (c > 0.002) c = 0.002; else if (c < -0.002) c = -0.002;
    rs->corr = c;
}
