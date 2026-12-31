// voicefx.h - the voice chain: high-pass, EQ (warmth / presence / air), de-esser and
// compressor, as in broadcast presets. Real-time safe, mono, runs before gain + limiter.
// Biquads after the RBJ Audio EQ Cookbook.
#pragma once
#include <math.h>
#include <stdbool.h>
#include <stdint.h>

enum {
    FX_HPF      = 1 << 0,   // 80 Hz high-pass: rumble, desk knocks, plosive thumps
    FX_WARM     = 1 << 1,   // +2.5 dB low shelf at 180 Hz: a fuller voice
    FX_PRESENCE = 1 << 2,   // +3 dB at 3.5 kHz: clearer words
    FX_AIR      = 1 << 3,   // +3 dB high shelf at 10 kHz: brightness
    FX_DEESS    = 1 << 4,   // tames "s" and "sh" above 5 kHz
    FX_COMP     = 1 << 5,   // 3:1 compressor, even level
    FX_STRONG   = 1 << 6,   // with FX_COMP: 6:1, lower threshold, radio sound
};

// Double coefficients and state: in float a narrow band at a few Hz drifts off its frequency (a1 ≈ -2, a2 ≈ 1 lose the difference).
typedef struct { double b0, b1, b2, a1, a2, z1, z2; } fx_biquad;

static inline float fx_bq(fx_biquad *f, float x) {          // transposed direct form II
    double y = f->b0 * x + f->z1;
    f->z1 = f->b1 * x - f->a1 * y + f->z2;
    f->z2 = f->b2 * x - f->a2 * y;
    return (float)y;
}

static inline void fx_set(fx_biquad *f, double b0, double b1, double b2, double a0, double a1, double a2) {
    f->b0 = b0 / a0; f->b1 = b1 / a0; f->b2 = b2 / a0;
    f->a1 = a1 / a0; f->a2 = a2 / a0;
}
static inline void fx_highpass(fx_biquad *f, double rate, double hz, double q) {
    double w = 2 * M_PI * hz / rate, c = cos(w), al = sin(w) / (2 * q);
    fx_set(f, (1 + c) / 2, -(1 + c), (1 + c) / 2, 1 + al, -2 * c, 1 - al);
}
static inline void fx_peak(fx_biquad *f, double rate, double hz, double q, double db) {
    double A = pow(10, db / 40), w = 2 * M_PI * hz / rate, c = cos(w), al = sin(w) / (2 * q);
    fx_set(f, 1 + al * A, -2 * c, 1 - al * A, 1 + al / A, -2 * c, 1 - al / A);
}
static inline void fx_shelf(fx_biquad *f, double rate, double hz, double db, bool high) {
    double A = pow(10, db / 40), w = 2 * M_PI * hz / rate, c = cos(w), s = sin(w);
    double al = s / 2 * sqrt(2), k = 2 * sqrt(A) * al;          // shelf slope S = 1
    if (high) fx_set(f, A * ((A + 1) + (A - 1) * c + k), -2 * A * ((A - 1) + (A + 1) * c), A * ((A + 1) + (A - 1) * c - k),
                     (A + 1) - (A - 1) * c + k, 2 * ((A - 1) - (A + 1) * c), (A + 1) - (A - 1) * c - k);
    else      fx_set(f, A * ((A + 1) - (A - 1) * c + k), 2 * A * ((A - 1) - (A + 1) * c), A * ((A + 1) - (A - 1) * c - k),
                     (A + 1) + (A - 1) * c + k, -2 * ((A - 1) + (A + 1) * c), (A + 1) + (A - 1) * c - k);
}

typedef struct {
    fx_biquad hp1, hp2, warm, pres, air, sib;   // hp1+hp2 = 4th-order Butterworth high-pass
    float dsEnv, dsRel, dsAtt, dsThr;            // de-esser (sibilance band detector)
    float cEnv, cAtt, cRel;                      // compressor peak detector (linear)
    float lastGrDb;                              // gain reduction of the last sample (meter)
} fx_chain;

static inline void fx_init(fx_chain *c, double rate) {
    *c = (fx_chain){0};
    fx_highpass(&c->hp1, rate, 80, 0.5412); fx_highpass(&c->hp2, rate, 80, 1.3066);
    fx_shelf(&c->warm, rate, 180, 2.5, false);
    fx_peak(&c->pres, rate, 3500, 1.0, 3.0);
    fx_shelf(&c->air, rate, 10000, 3.0, true);
    fx_highpass(&c->sib, rate, 5500, 0.707);
    c->dsAtt = (float)(1 - exp(-1 / (0.0005 * rate))); c->dsRel = (float)(1 - exp(-1 / (0.06 * rate)));
    c->dsThr = 0.06f;                                    // about -24 dBFS in the sibilance band
    c->cAtt = (float)(1 - exp(-1 / (0.005 * rate)));     // 5 ms attack
    c->cRel = (float)(1 - exp(-1 / (0.12 * rate)));      // 120 ms release
}

static inline float fx_run(fx_chain *c, unsigned fx, float x) {
    if (!fx) return x;
    if (fx & FX_HPF) x = fx_bq(&c->hp2, fx_bq(&c->hp1, x));
    if (fx & FX_WARM) x = fx_bq(&c->warm, x);
    if (fx & FX_PRESENCE) x = fx_bq(&c->pres, x);
    if (fx & FX_AIR) x = fx_bq(&c->air, x);
    if (fx & FX_DEESS) {
        float s = fabsf(fx_bq(&c->sib, x));
        c->dsEnv += (s > c->dsEnv ? c->dsAtt : c->dsRel) * (s - c->dsEnv);
        if (c->dsEnv > c->dsThr) {
            float g = c->dsThr / c->dsEnv; g = sqrtf(g);          // ~2:1 on the sibilance, never below -10 dB
            if (g < 0.316f) g = 0.316f;
            x *= g;
        }
    }
    c->lastGrDb = 0;
    if (fx & FX_COMP) {
        bool strong = fx & FX_STRONG;
        float thr = strong ? -30.0f : -22.0f, ratio = strong ? 6.0f : 3.0f, knee = 6.0f;
        float makeup = strong ? 12.0f : 6.0f;
        float a = fabsf(x);                                   // peak detector, linear domain
        c->cEnv += (a > c->cEnv ? c->cAtt : c->cRel) * (a - c->cEnv);
        float lv = 20.0f * log10f(c->cEnv + 1e-9f);
        float o = lv - thr, gr = 0;                           // soft knee
        if (o > knee / 2) gr = o * (1 - 1 / ratio);
        else if (o > -knee / 2) { float t = o + knee / 2; gr = (1 - 1 / ratio) * t * t / (2 * knee); }
        c->lastGrDb = gr;
        x *= powf(10.0f, (makeup - gr) / 20.0f);
    }
    return x;
}

// ---------------------------------------------------------------- tube compressor
//
// A model of the two classic valve compressor families, plus the valve output stage:
//  * opto: an electro-optical cell; gentle fixed ratio, ~10 ms attack and a two-stage
//    release - fast after short peaks, slow once the cell has been "charged" by long
//    compression (program-dependent memory of about a second);
//  * variable-mu: the ratio rises with the level (remote-cutoff valve), very soft knee;
//  * output stage: asymmetric soft clipping (tanh with bias) -> mostly 2nd harmonic,
//    slope 1 for small signals, followed by a DC blocker.
// All presets are prepared at init so a preset switch in the IOProc is just an index.

typedef struct {
    float thr, rLow, rHigh, knee;     // dB, ratio at threshold and 20 dB above, knee width
    float att, relFast, relSlow;      // per-sample coefficients
    bool  opto;
    float drive, bias, makeup, mix;   // saturation drive (linear), asymmetry, makeup (lin), wet mix
} tube_params;

enum { TUBE_OFF, TUBE_OPTO_SOFT, TUBE_OPTO_LIMIT, TUBE_MU_WARM, TUBE_MU_DENSE, TUBE_DRIVE, TUBE_COUNT };

typedef struct {
    tube_params p[TUBE_COUNT];
    float env, gr, memory, memAtt, memRel;   // detector, smoothed gain reduction (dB), opto memory 0..1
    float dcx, dcy, dcR;                     // DC blocker
    float lastGrDb;
} tube_comp;

static inline float fx_coef(double rate, double sec) { return (float)(1 - exp(-1 / (sec * rate))); }

static inline void tube_init(tube_comp *t, double rate) {
    *t = (tube_comp){0};
    // thr  rLow rHigh knee  att    relF  relS  opto  drive dB bias makeup dB mix
    const double P[TUBE_COUNT][12] = {
        {   0,  1,   1,   0, .010, .060, 1.0, 0,  0,  0,   0, 0 },
        { -24,  3,   3,  12, .010, .060, 1.5, 1,  2, .15,  6, 1 },   // opto, soft: levelling a voice
        { -20, 10,  10,  10, .010, .060, 1.2, 1,  3, .15,  8, 1 },   // opto, limit: catches everything
        { -26, 2,    6,  14, .020, .300, 0.8, 0,  4, .25,  7, 1 },   // vari-mu, warm: glue + colour
        { -32, 3,   10,  12, .008, .150, 0.6, 0,  7, .30, 12, 1 },   // vari-mu, dense: on-air sound
        { -18, 2,    4,  12, .015, .200, 0.8, 0, 14, .35,  4, .7 },  // valve drive: saturation, parallel
    };
    for (int i = 0; i < TUBE_COUNT; i++) {
        const double *q = P[i];
        t->p[i] = (tube_params){ (float)q[0], (float)q[1], (float)q[2], (float)q[3],
                                 fx_coef(rate, q[4]), fx_coef(rate, q[5]), fx_coef(rate, q[6]), q[7] > 0,
                                 (float)pow(10, q[8] / 20), (float)q[9], (float)pow(10, q[10] / 20), (float)q[11] };
    }
    t->memAtt = fx_coef(rate, 1.0); t->memRel = fx_coef(rate, 3.0);
    t->dcR = (float)exp(-2 * M_PI * 10 / rate);
}

// Valve stage: slope 1 at zero, compresses peaks, bias makes it asymmetric (even harmonics).
static inline float tube_sat(float x, float d, float b) {
    if (d <= 1.0001f && b == 0) return x;
    float tb = tanhf(b), slope = d * (1 - tb * tb);
    return (tanhf(d * x + b) - tb) / slope;
}

static inline float tube_run_p(tube_comp *t, const tube_params *p, float x);
static inline float tube_run(tube_comp *t, int preset, float x) {
    if (preset <= TUBE_OFF || preset >= TUBE_COUNT) return x;
    return tube_run_p(t, &t->p[preset], x);
}
// One sample through a tube model with explicit parameters (t keeps the detector state).
static inline float tube_run_p(tube_comp *t, const tube_params *p, float x) {
    float a = fabsf(x);
    t->env += (a > t->env ? p->att * 4 : p->relFast) * (a - t->env);          // peak-ish detector
    float lv = 20.0f * log10f(t->env + 1e-9f), o = lv - p->thr, want = 0;
    float r = p->rLow + (p->rHigh - p->rLow) * fminf(fmaxf(o / 20.0f, 0), 1);   // variable-mu: ratio grows
    if (o > p->knee / 2) want = o * (1 - 1 / r);
    else if (o > -p->knee / 2) { float k = o + p->knee / 2; want = (1 - 1 / r) * k * k / (2 * p->knee); }
    // gain reduction: attack, then release that slows down with the opto memory
    float rel = p->opto ? p->relFast + (p->relSlow - p->relFast) * t->memory : p->relSlow;
    t->gr += (want > t->gr ? p->att : rel) * (want - t->gr);
    if (p->opto) t->memory += (t->gr > 3 ? t->memAtt : t->memRel) * ((t->gr > 3 ? 1.0f : 0.0f) - t->memory);
    t->lastGrDb = t->gr;
    float y = x * powf(10.0f, -t->gr / 20.0f);
    y = tube_sat(y, p->drive, p->bias) * p->makeup;
    float dc = y - t->dcx + t->dcR * t->dcy; t->dcx = y; t->dcy = dc;          // DC blocker
    return p->mix >= 1 ? dc : x * (1 - p->mix) * p->makeup + dc * p->mix;
}
