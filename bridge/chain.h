// chain.h - the hand-tunable processing chain used for the voice and for every app:
// gate -> pitch -> high-pass -> 5-band EQ -> de-esser -> compressor -> tube -> lo-fi ->
// chorus -> delay -> reverb -> output level.
// Parameters are plain numbers kept in ~/.config/mona/chains.conf ("[voice]" and
// "[app <bundle id>]" sections, "key = value" lines), written by the settings window and
// read by the bridge. Coefficients are designed on the engine thread (chain_design) and
// used by the IOProcs (chain_run); one cm_chain_state per channel.
#pragma once
#include <math.h>
#include <stddef.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "voicefx.h"

#define CHAIN_BANDS 6
enum { EQ_BELL, EQ_LOWSHELF, EQ_HIGHSHELF, EQ_TYPES };

typedef struct {
    float on;                                     // whole chain on/off
    float gate_on, gate_thr, gate_hold, gate_rel; // dBFS, ms, ms
    float hpf_on, hpf_hz, hpf_slope;              // slope 12 / 24 / 48 dB per octave
    float lpf_on, lpf_hz, lpf_slope;
    float eq_on[CHAIN_BANDS], eq_hz[CHAIN_BANDS], eq_db[CHAIN_BANDS], eq_q[CHAIN_BANDS], eq_type[CHAIN_BANDS];   // EQ_*
    float eq_range[CHAIN_BANDS], eq_thr[CHAIN_BANDS], eq_att[CHAIN_BANDS], eq_rel[CHAIN_BANDS];   // dynamic: dB (0 = static), dBFS, ms, ms
    float eq_solo;                                // 1..6: hear only that band (set by the window while held)
    float ds_on, ds_hz, ds_thr;                   // de-esser: band edge (Hz), threshold (dBFS)
    float comp_on, comp_thr, comp_ratio, comp_att, comp_rel, comp_knee, comp_makeup;      // dB, x:1, ms, ms, dB, dB
    float tube_model, tube_drive, tube_mix;       // TUBE_*, extra drive dB, wet 0..1
    float pitch_on, pitch_st;                     // semitones
    float lofi_on, lofi_bits, lofi_hz;            // bit depth, sample-and-hold rate
    float cho_on, cho_rate, cho_depth, cho_fb, cho_mix;          // Hz, ms, 0..0.9, 0..1
    float dly_on, dly_ms, dly_fb, dly_tone, dly_mix;             // ms, 0..0.95, Hz (low-pass on the repeats), 0..1
    float rev_on, rev_size, rev_damp, rev_pre, rev_mix;          // 0..1, 0..1, ms, 0..1
    float out_db;
    float vol, mute;                              // app on the Mac's output: 0..2 (1 = as the app plays), mute 0/1; not part of the chain
} chain_params;

// Name, pointer offset, min, max, default - the one table used for parsing, writing and the UI.
typedef struct { const char *key; size_t off; float min, max, def; } chain_key;
#define CK(k, f, lo, hi, d) { k, offsetof(chain_params, f), lo, hi, d }
static const chain_key kChainKeys[] = {
    CK("on", on, 0, 1, 1),
    CK("gate.on", gate_on, 0, 1, 0), CK("gate.thr", gate_thr, -90, 0, -50), CK("gate.hold", gate_hold, 0, 2000, 250), CK("gate.rel", gate_rel, 5, 2000, 80),
    CK("hpf.on", hpf_on, 0, 1, 0), CK("hpf.hz", hpf_hz, 16, 1000, 80), CK("hpf.slope", hpf_slope, 12, 48, 24),
    CK("lpf.on", lpf_on, 0, 1, 0), CK("lpf.hz", lpf_hz, 1000, 22000, 18000), CK("lpf.slope", lpf_slope, 12, 48, 24),
#define EQB(n, i, hz, db, q, ty) \
    CK("eq" #n ".on", eq_on[i], 0, 1, 0), CK("eq" #n ".hz", eq_hz[i], 16, 21000, hz), CK("eq" #n ".db", eq_db[i], -18, 18, db), \
    CK("eq" #n ".q", eq_q[i], 0.1f, 10, q), CK("eq" #n ".type", eq_type[i], 0, EQ_TYPES - 1, ty), \
    CK("eq" #n ".range", eq_range[i], -18, 18, 0), CK("eq" #n ".thr", eq_thr[i], -60, 0, -30), \
    CK("eq" #n ".att", eq_att[i], 0.5f, 500, 15), CK("eq" #n ".rel", eq_rel[i], 5, 5000, 160)
    EQB(1, 0, 180, 2.5f, 0.707f, EQ_LOWSHELF), EQB(2, 1, 400, -3, 1.2f, EQ_BELL), EQB(3, 2, 1500, 0, 1, EQ_BELL),
    EQB(4, 3, 3500, 3, 1, EQ_BELL), EQB(5, 4, 10000, 3, 0.707f, EQ_HIGHSHELF), EQB(6, 5, 800, 0, 1, EQ_BELL),
    CK("eq.solo", eq_solo, 0, CHAIN_BANDS, 0),
    CK("deess.on", ds_on, 0, 1, 0), CK("deess.hz", ds_hz, 3000, 12000, 5500), CK("deess.thr", ds_thr, -60, 0, -24.437f),
    CK("comp.on", comp_on, 0, 1, 0), CK("comp.thr", comp_thr, -60, 0, -22), CK("comp.ratio", comp_ratio, 1, 20, 3),
    CK("comp.att", comp_att, 0.1f, 200, 5), CK("comp.rel", comp_rel, 10, 2000, 120), CK("comp.knee", comp_knee, 0, 24, 6), CK("comp.makeup", comp_makeup, -12, 24, 6),
    CK("tube.model", tube_model, 0, TUBE_COUNT - 1, 0), CK("tube.drive", tube_drive, -12, 24, 0), CK("tube.mix", tube_mix, 0, 1, 1),
    CK("pitch.on", pitch_on, 0, 1, 0), CK("pitch.st", pitch_st, -12, 12, -4),
    CK("lofi.on", lofi_on, 0, 1, 0), CK("lofi.bits", lofi_bits, 3, 16, 8), CK("lofi.hz", lofi_hz, 1000, 24000, 8000),
    CK("chorus.on", cho_on, 0, 1, 0), CK("chorus.rate", cho_rate, 0.05f, 8, 0.8f), CK("chorus.depth", cho_depth, 0.2f, 10, 3),
    CK("chorus.fb", cho_fb, 0, 0.9f, 0), CK("chorus.mix", cho_mix, 0, 1, 0.5f),
    CK("delay.on", dly_on, 0, 1, 0), CK("delay.ms", dly_ms, 10, 2000, 350), CK("delay.fb", dly_fb, 0, 0.95f, 0.35f),
    CK("delay.tone", dly_tone, 800, 20000, 6000), CK("delay.mix", dly_mix, 0, 1, 0.25f),
    CK("reverb.on", rev_on, 0, 1, 0), CK("reverb.size", rev_size, 0, 1, 0.6f), CK("reverb.damp", rev_damp, 0, 1, 0.4f),
    CK("reverb.pre", rev_pre, 0, 200, 20), CK("reverb.mix", rev_mix, 0, 1, 0.2f),
    CK("out.db", out_db, -24, 24, 0),
    CK("vol", vol, 0, 2, 1), CK("mute", mute, 0, 1, 0),
};
#undef CK
#define CHAIN_NKEYS (sizeof kChainKeys / sizeof kChainKeys[0])

static inline float *chain_field(chain_params *p, const chain_key *k) { return (float *)((char *)p + k->off); }

static inline void chain_defaults(chain_params *p) {
    for (size_t i = 0; i < CHAIN_NKEYS; i++) *chain_field(p, &kChainKeys[i]) = kChainKeys[i].def;
}
static inline bool chain_set(chain_params *p, const char *key, float v) {
    for (size_t i = 0; i < CHAIN_NKEYS; i++) if (!strcmp(kChainKeys[i].key, key)) {
        if (v < kChainKeys[i].min) v = kChainKeys[i].min;
        if (v > kChainKeys[i].max) v = kChainKeys[i].max;
        *chain_field(p, &kChainKeys[i]) = v;
        return true;
    }
    return false;
}
static inline float chain_get(const chain_params *p, const char *key) {
    for (size_t i = 0; i < CHAIN_NKEYS; i++) if (!strcmp(kChainKeys[i].key, key)) return *chain_field((chain_params *)p, &kChainKeys[i]);
    return 0;
}
// Anything switched on at all?
static inline bool chain_active(const chain_params *p) {
    if (p->on < 0.5f) return false;
    bool eq = false; for (int b = 0; b < CHAIN_BANDS; b++) if (p->eq_on[b] > 0.5f) eq = true;
    return p->gate_on > 0.5f || p->hpf_on > 0.5f || p->lpf_on > 0.5f || p->eq_solo >= 1 || eq || p->ds_on > 0.5f || p->comp_on > 0.5f || p->tube_model >= 1 || p->out_db != 0
        || p->pitch_on > 0.5f || p->lofi_on > 0.5f || p->cho_on > 0.5f || p->dly_on > 0.5f || p->rev_on > 0.5f;
}

// ---------------------------------------------------------------- file: [voice] / [app <bundle>]

#define CHAIN_MAX 32
#define CHAIN_PLUGS 8
// An Audio Unit effect after the built-in chain. id names its saved state file
// (~/.config/mona/plugins/<id>.plist); type/sub/manu are the component's four-char codes.
typedef struct { uint32_t id, type, sub, manu; int on; } chain_plug;
typedef struct { char name[256]; chain_params p; chain_plug plug[CHAIN_PLUGS]; int nplug; } chain_entry;   // name "voice" or the bundle id
typedef struct { chain_entry e[CHAIN_MAX]; int n; } chain_file;

static inline chain_entry *chain_entry_find(chain_file *f, const char *name, bool create) {
    for (int i = 0; i < f->n; i++) if (!strcmp(f->e[i].name, name)) return &f->e[i];
    if (!create || f->n == CHAIN_MAX) return NULL;
    chain_entry *e = &f->e[f->n++];
    memset(e, 0, sizeof *e);
    snprintf(e->name, sizeof e->name, "%s", name);
    chain_defaults(&e->p);
    return e;
}
static inline chain_params *chain_find(chain_file *f, const char *name, bool create) {
    chain_entry *e = chain_entry_find(f, name, create);
    return e ? &e->p : NULL;
}
// Identity of the plugin list (ignores the on/off switches, which change in place).
static inline uint64_t chain_plug_sig(const chain_entry *e) {
    uint64_t h = 1469598103934665603ull;
    for (int i = 0; e && i < e->nplug; i++) {
        uint32_t v[4] = {e->plug[i].id, e->plug[i].type, e->plug[i].sub, e->plug[i].manu};
        for (int k = 0; k < 4; k++) { h ^= v[k]; h *= 1099511628211ull; }
    }
    return h;
}

static inline void chain_parse(chain_file *f, const char *text) {
    memset(f, 0, sizeof *f);
    chain_entry *cur = NULL;
    const char *s = text;
    while (*s) {
        const char *e = strchr(s, '\n'); size_t len = e ? (size_t)(e - s) : strlen(s);
        char line[512]; if (len >= sizeof line) len = sizeof line - 1;
        memcpy(line, s, len); line[len] = 0;
        s = e ? e + 1 : s + len;
        char *l = line; while (*l == ' ' || *l == '\t') l++;
        if (*l == '#' || !*l) continue;
        if (*l == '[') {
            char *r = strchr(l, ']'); if (!r) continue; *r = 0; l++;
            if (!strncmp(l, "app ", 4)) l += 4;
            cur = chain_entry_find(f, l, true);
            continue;
        }
        char *eq = strchr(l, '='); if (!eq || !cur) continue;
        *eq = 0; char *k = l, *v = eq + 1;
        for (char *t = k + strlen(k); t > k && (t[-1] == ' ' || t[-1] == '\t'); ) *--t = 0;
        if (!strcmp(k, "plugin")) {
            unsigned id, ty, su, ma; int on = 1;
            if (cur->nplug < CHAIN_PLUGS && sscanf(v, " %x %x %x %x %d", &id, &ty, &su, &ma, &on) >= 4)
                cur->plug[cur->nplug++] = (chain_plug){id, ty, su, ma, on};
            continue;
        }
        chain_set(&cur->p, k, (float)atof(v));
    }
}

// Only values that differ from the defaults are written.
static inline size_t chain_write(const chain_file *f, char *out, size_t cap) {
    size_t n = 0;
    n += (size_t)snprintf(out + n, cap - n, "# Mona processing chains - written by the settings window\n");
    for (int i = 0; i < f->n && n < cap; i++) {
        const chain_entry *e = &f->e[i];
        n += (size_t)snprintf(out + n, cap - n, strcmp(e->name, "voice") ? "\n[app %s]\n" : "\n[%s]\n", e->name);
        for (size_t k = 0; k < CHAIN_NKEYS && n < cap; k++) {
            float v = *chain_field((chain_params *)&e->p, &kChainKeys[k]);
            if (v != kChainKeys[k].def) n += (size_t)snprintf(out + n, cap - n, "%s = %g\n", kChainKeys[k].key, v);
        }
        for (int k = 0; k < e->nplug && n < cap; k++)
            n += (size_t)snprintf(out + n, cap - n, "plugin = %08x %08x %08x %08x %d\n", e->plug[k].id, e->plug[k].type, e->plug[k].sub, e->plug[k].manu, e->plug[k].on);
    }
    return n < cap ? n : cap - 1;
}

// ---------------------------------------------------------------- DSP

// Butterworth sections for 12 / 24 / 48 dB per octave and their Q values.
static inline int chain_sections(float slope) { return slope >= 36 ? 4 : slope >= 18 ? 2 : 1; }
static inline double chain_bw_q(int n, int k) {
    static const double q2[] = {0.5412, 1.3066}, q4[] = {0.5098, 0.6013, 0.9000, 2.5629};
    return n == 1 ? 0.7071 : n == 2 ? q2[k] : q4[k];
}
static inline void chain_lowpass(fx_biquad *f, double rate, double hz, double q) {
    double w = 2 * M_PI * hz / rate, c = cos(w), al = sin(w) / (2 * q);
    fx_set(f, (1 - c) / 2, 1 - c, (1 - c) / 2, 1 + al, -2 * c, 1 - al);
}
static inline void chain_bandpass(fx_biquad *f, double rate, double hz, double q) {   // 0 dB at the centre
    double w = 2 * M_PI * hz / rate, c = cos(w), al = sin(w) / (2 * q);
    fx_set(f, al, 0, -al, 1 + al, -2 * c, 1 - al);
}
// RBJ shelf with a Q (0.707 = the usual slope S = 1).
static inline void chain_shelf_q(fx_biquad *f, double rate, double hz, double q, double db, bool high) {
    double A = pow(10, db / 40), w = 2 * M_PI * hz / rate, c = cos(w), s = sin(w);
    double al = s / (2 * q), k = 2 * sqrt(A) * al;
    if (high) fx_set(f, A * ((A + 1) + (A - 1) * c + k), -2 * A * ((A - 1) + (A + 1) * c), A * ((A + 1) + (A - 1) * c - k),
                     (A + 1) - (A - 1) * c + k, 2 * ((A - 1) - (A + 1) * c), (A + 1) - (A - 1) * c - k);
    else      fx_set(f, A * ((A + 1) - (A - 1) * c + k), 2 * A * ((A - 1) - (A + 1) * c), A * ((A + 1) - (A - 1) * c - k),
                     (A + 1) + (A - 1) * c + k, -2 * ((A - 1) + (A + 1) * c), (A + 1) + (A - 1) * c - k);
}
static inline void chain_band(fx_biquad *f, double rate, int type, double hz, double q, double db) {
    if (type == EQ_LOWSHELF) chain_shelf_q(f, rate, hz, q, db, false);
    else if (type == EQ_HIGHSHELF) chain_shelf_q(f, rate, hz, q, db, true);
    else fx_peak(f, rate, hz, q, db);
}
// What a band listens to (dynamic detector, solo): its own region of the spectrum.
static inline void chain_band_sc(fx_biquad *f, double rate, int type, double hz, double q) {
    if (type == EQ_LOWSHELF) chain_lowpass(f, rate, hz, 0.7071);
    else if (type == EQ_HIGHSHELF) fx_highpass(f, rate, hz, 0.7071);
    else chain_bandpass(f, rate, hz, fmax(q, 0.3));
}
// Dynamic EQ: above the threshold the band's gain moves toward gain + range, 1 dB per 2 dB over.
static inline float chain_dyn_db(float envLin, float thr, float range) {
    float o = 20.0f * log10f(envLin + 1e-9f) - thr;
    if (o <= 0) return 0;
    float d = o * 0.5f, r = fabsf(range);
    if (d > r) d = r;
    return range < 0 ? -d : d;
}

typedef struct {                       // designed from chain_params for one sample rate
    bool active, gate, hpf, lpf, eq[CHAIN_BANDS], dyn[CHAIN_BANDS], ds, comp;
    int nhp, nlp, solo;                // Butterworth sections; solo band index + 1 (0 = none)
    fx_biquad hp[4], lp[4], band[CHAIN_BANDS], sc[CHAIN_BANDS], sib;   // coefficients only (z unused here)
    float rate, bHz[CHAIN_BANDS], bQ[CHAIN_BANDS], bDb[CHAIN_BANDS], bRange[CHAIN_BANDS], bThr[CHAIN_BANDS], bAtt[CHAIN_BANDS], bRel[CHAIN_BANDS];
    int bType[CHAIN_BANDS];
    float gThr, gOpen, gClose, gEnvRel; uint32_t gHold;
    float dsThr, dsAtt, dsRel;
    float cThr, cRatio, cKnee, cMakeup, cAtt, cRel;
    int tube; tube_params tp;
    bool pitch, lofi, cho, dly, rev;
    float pStep, pWin;                 // pitch: window phase step, window length (samples)
    float lStep, lQ;                   // lo-fi: hold phase step, quantiser steps
    float cBase, cDepth, cLfo, cFb, cMix;      // chorus: samples, samples, phase step, feedback, wet
    float dLen, dFb, dTone, dMix;              // delay: samples, feedback, one-pole coef, wet
    float rFb, rDamp, rMix; uint32_t rPre;     // reverb
    float out;
} chain_coefs;

// Delay memory of one channel; sizes for the rate given to chain_reset.
#define CH_PITCH_LEN   16384           // power of two, > 60 ms at 192 kHz
#define CH_CHORUS_LEN  8192            // > 40 ms at 192 kHz
static const int kCombTune[8] = {1116, 1188, 1277, 1356, 1422, 1491, 1557, 1617};   // Freeverb, at 44.1 kHz
static const int kApTune[4] = {556, 441, 341, 225};

typedef struct {                       // per channel
    float hp[4][2], lp[4][2], band[CHAIN_BANDS][2], sc[CHAIN_BANDS][2], solo[2], sib[2];
    float bEnv[CHAIN_BANDS], bDyn[CHAIN_BANDS];   // dynamic EQ: detector (linear), gain change in use (dB)
    fx_biquad bLive[CHAIN_BANDS];      // coefficients of dynamic bands, redesigned every 16 samples
    uint32_t bTick;
    float gEnv, gGain; uint32_t gHoldLeft;
    float dsEnv, cEnv;
    tube_comp tube;                    // only its detector / DC state is used
    float lastGrDb, dsGrDb;
    // time-based effects: one heap block, cleared when an effect is switched on
    float *mem; size_t memN;
    float *pBuf, *cBuf, *dBuf, *rPre, *comb[8], *ap[4];
    uint32_t dCap, rPreCap, combN[8], apN[4];
    uint32_t pW, cW, dW, rPreW, combI[8], apI[4];
    float pPhase, cPhase, lPhase, lHold, dLp, combLp[8];
    bool was[5];                       // pitch, chorus, delay, reverb, lo-fi on in the last sample
} chain_state;

static inline void chain_design(chain_coefs *c, const chain_params *p, double rate) {
    memset(c, 0, sizeof *c);
    c->active = chain_active(p);
    if (!c->active) { c->out = 1; return; }
    c->gate = p->gate_on > 0.5f;
    c->gThr = powf(10, p->gate_thr / 20); c->gHold = (uint32_t)(p->gate_hold * 0.001 * rate);
    c->gOpen = (float)(1 / (0.002 * rate)); c->gClose = (float)(1 / (p->gate_rel * 0.001 * rate));
    c->gEnvRel = (float)(1 - 1 / (0.05 * rate));
    c->rate = (float)rate;
    c->hpf = p->hpf_on > 0.5f; c->nhp = chain_sections(p->hpf_slope);
    c->lpf = p->lpf_on > 0.5f; c->nlp = chain_sections(p->lpf_slope);
    for (int k = 0; k < c->nhp; k++) fx_highpass(&c->hp[k], rate, fmin(p->hpf_hz, 0.45 * rate), chain_bw_q(c->nhp, k));
    for (int k = 0; k < c->nlp; k++) chain_lowpass(&c->lp[k], rate, fmin(p->lpf_hz, 0.45 * rate), chain_bw_q(c->nlp, k));
    for (int b = 0; b < CHAIN_BANDS; b++) {
        int ty = (int)(p->eq_type[b] + 0.5f);
        double hz = fmin(p->eq_hz[b], 0.45 * rate);
        c->bType[b] = ty; c->bHz[b] = (float)hz; c->bQ[b] = p->eq_q[b]; c->bDb[b] = p->eq_db[b];
        c->bRange[b] = p->eq_range[b]; c->bThr[b] = p->eq_thr[b];
        c->bAtt[b] = fx_coef(rate, p->eq_att[b] * 0.001); c->bRel[b] = fx_coef(rate, p->eq_rel[b] * 0.001);
        c->dyn[b] = p->eq_on[b] > 0.5f && p->eq_range[b] != 0;
        c->eq[b] = p->eq_on[b] > 0.5f && (p->eq_db[b] != 0 || c->dyn[b]);
        chain_band(&c->band[b], rate, ty, hz, p->eq_q[b], p->eq_db[b]);
        chain_band_sc(&c->sc[b], rate, ty, hz, p->eq_q[b]);
    }
    int so = (int)(p->eq_solo + 0.5f);
    c->solo = so >= 1 && so <= CHAIN_BANDS ? so : 0;
    c->ds = p->ds_on > 0.5f;
    fx_highpass(&c->sib, rate, fmin(p->ds_hz, 0.45 * rate), 0.707);
    c->dsThr = powf(10, p->ds_thr / 20); c->dsAtt = fx_coef(rate, 0.0005); c->dsRel = fx_coef(rate, 0.06);
    c->comp = p->comp_on > 0.5f;
    c->cThr = p->comp_thr; c->cRatio = p->comp_ratio; c->cKnee = p->comp_knee; c->cMakeup = powf(10, p->comp_makeup / 20);
    c->cAtt = fx_coef(rate, p->comp_att * 0.001); c->cRel = fx_coef(rate, p->comp_rel * 0.001);
    c->tube = (int)(p->tube_model + 0.5f);
    if (c->tube > 0 && c->tube < TUBE_COUNT) {
        tube_comp t; tube_init(&t, rate);
        c->tp = t.p[c->tube];
        c->tp.drive *= powf(10, p->tube_drive / 20);
        c->tp.mix = p->tube_mix;
    } else c->tube = 0;
    c->pitch = p->pitch_on > 0.5f && p->pitch_st != 0;
    c->pWin = (float)fmin(0.04 * rate, CH_PITCH_LEN - 8);
    c->pStep = (1.0f - powf(2.0f, p->pitch_st / 12.0f)) / c->pWin;
    c->lofi = p->lofi_on > 0.5f;
    c->lStep = (float)fmin(1.0, p->lofi_hz / rate); c->lQ = powf(2.0f, p->lofi_bits - 1);
    c->cho = p->cho_on > 0.5f;
    c->cBase = (float)(0.007 * rate); c->cDepth = (float)(p->cho_depth * 0.001 * rate);
    if (c->cBase + c->cDepth > CH_CHORUS_LEN - 8) c->cDepth = CH_CHORUS_LEN - 8 - c->cBase;
    c->cLfo = (float)(p->cho_rate / rate); c->cFb = p->cho_fb; c->cMix = p->cho_mix;
    c->dly = p->dly_on > 0.5f;
    c->dLen = (float)fmin(p->dly_ms * 0.001 * rate, 2.0 * rate);
    c->dFb = p->dly_fb; c->dMix = p->dly_mix;
    c->dTone = (float)(1.0 - exp(-2.0 * M_PI * fmin(p->dly_tone, 0.45 * rate) / rate));
    c->rev = p->rev_on > 0.5f;
    c->rFb = p->rev_size * 0.28f + 0.7f; c->rDamp = p->rev_damp * 0.4f; c->rMix = p->rev_mix;
    c->rPre = (uint32_t)(p->rev_pre * 0.001 * rate);
    c->out = powf(10, p->out_db / 20);
}

// side 1 = the right channel of a stereo pair: other reverb tuning, chorus LFO a quarter turn on.
// Allocates (engine thread only, never while an IOProc uses the state); s must be zeroed or reset before.
static inline void chain_reset_side(chain_state *s, double rate, int side) {
    free(s->mem);
    memset(s, 0, sizeof *s);
    s->gGain = 1;
    tube_init(&s->tube, rate);
    double k = rate / 44100.0;
    s->dCap = (uint32_t)(2.0 * rate) + 8;
    s->rPreCap = (uint32_t)(0.2 * rate) + 8;
    size_t n = CH_PITCH_LEN + CH_CHORUS_LEN + s->dCap + s->rPreCap;
    for (int i = 0; i < 8; i++) { s->combN[i] = (uint32_t)((kCombTune[i] + 23 * side) * k); n += s->combN[i]; }
    for (int i = 0; i < 4; i++) { s->apN[i] = (uint32_t)((kApTune[i] + 23 * side) * k); n += s->apN[i]; }
    s->mem = calloc(n, sizeof(float));               // untouched pages stay free until an effect is used
    if (!s->mem) return;
    s->memN = n;
    float *m = s->mem;
    s->pBuf = m; m += CH_PITCH_LEN;
    s->cBuf = m; m += CH_CHORUS_LEN;
    s->dBuf = m; m += s->dCap;
    s->rPre = m; m += s->rPreCap;
    for (int i = 0; i < 8; i++) { s->comb[i] = m; m += s->combN[i]; }
    for (int i = 0; i < 4; i++) { s->ap[i] = m; m += s->apN[i]; }
    s->cPhase = side ? 0.25f : 0;
}
static inline void chain_reset(chain_state *s, double rate) { chain_reset_side(s, rate, 0); }
static inline void chain_free(chain_state *s) { free(s->mem); memset(s, 0, sizeof *s); }

static inline float chain_bq(const fx_biquad *f, float z[2], float x) {
    float y = f->b0 * x + z[0];
    z[0] = f->b1 * x - f->a1 * y + z[1];
    z[1] = f->b2 * x - f->a2 * y;
    return y;
}

// Read a ring at a fractional delay d (samples) behind the write index w (linear interpolation).
static inline float ch_tap(const float *buf, uint32_t mask, uint32_t w, float d) {
    float pos = (float)w - d; while (pos < 0) pos += (float)(mask + 1);
    uint32_t i = (uint32_t)pos; float f = pos - (float)i;
    return buf[i & mask] * (1 - f) + buf[(i + 1) & mask] * f;
}

// Pitch shift: two taps sliding through a 40 ms window, crossfaded with sin^2 windows (sum = 1).
static inline float chain_pitch(const chain_coefs *c, chain_state *s, float x) {
    if (!s->was[0]) { memset(s->pBuf, 0, CH_PITCH_LEN * sizeof(float)); s->pPhase = 0; s->was[0] = true; }
    const uint32_t mask = CH_PITCH_LEN - 1;
    s->pBuf[s->pW & mask] = x;
    float ph = s->pPhase, ph2 = ph + 0.5f; if (ph2 >= 1) ph2 -= 1;
    float g1 = sinf((float)M_PI * ph); g1 *= g1;
    float y = g1 * ch_tap(s->pBuf, mask, s->pW, 1 + ph * c->pWin) + (1 - g1) * ch_tap(s->pBuf, mask, s->pW, 1 + ph2 * c->pWin);
    ph += c->pStep; if (ph >= 1) ph -= 1; else if (ph < 0) ph += 1;
    s->pPhase = ph; s->pW++;
    return y;
}

static inline float chain_time_fx(const chain_coefs *c, chain_state *s, float x) {
    if (c->lofi) {                                  // sample-and-hold + bit reduction
        s->lPhase += c->lStep;
        if (s->lPhase >= 1 || !s->was[4]) { s->lPhase -= floorf(s->lPhase); s->lHold = x; s->was[4] = true; }
        x = roundf(s->lHold * c->lQ) / c->lQ;
    } else s->was[4] = false;
    if (c->cho) {                                   // one modulated tap, optional feedback (flanger)
        const uint32_t mask = CH_CHORUS_LEN - 1;
        if (!s->was[1]) { memset(s->cBuf, 0, CH_CHORUS_LEN * sizeof(float)); s->was[1] = true; }
        float lfo = 0.5f + 0.5f * sinf(2 * (float)M_PI * s->cPhase);
        s->cPhase += c->cLfo; if (s->cPhase >= 1) s->cPhase -= 1;
        float d = ch_tap(s->cBuf, mask, s->cW, c->cBase + c->cDepth * lfo);
        s->cBuf[s->cW & mask] = x + c->cFb * d; s->cW++;
        x = x * (1 - c->cMix) + d * c->cMix;
    } else s->was[1] = false;
    if (c->dly) {                                   // echo with a darkening feedback path
        if (!s->was[2]) { memset(s->dBuf, 0, s->dCap * sizeof(float)); s->dLp = 0; s->dW = 0; s->was[2] = true; }
        float pos = (float)s->dW - c->dLen; if (pos < 0) pos += (float)s->dCap;
        uint32_t i = (uint32_t)pos; float f = pos - (float)i;
        float d = s->dBuf[i % s->dCap] * (1 - f) + s->dBuf[(i + 1) % s->dCap] * f;
        s->dLp += c->dTone * (d - s->dLp);
        s->dBuf[s->dW] = x + c->dFb * s->dLp; if (++s->dW == s->dCap) s->dW = 0;
        x = x * (1 - c->dMix) + d * c->dMix;
    } else s->was[2] = false;
    if (c->rev) {                                   // Freeverb: pre-delay, 8 damped combs, 4 allpasses
        if (!s->was[3]) {
            memset(s->rPre, 0, s->rPreCap * sizeof(float)); s->rPreW = 0;
            for (int k = 0; k < 8; k++) { memset(s->comb[k], 0, s->combN[k] * sizeof(float)); s->combI[k] = 0; s->combLp[k] = 0; }
            for (int k = 0; k < 4; k++) { memset(s->ap[k], 0, s->apN[k] * sizeof(float)); s->apI[k] = 0; }
            s->was[3] = true;
        }
        uint32_t rp = s->rPreW + s->rPreCap - (c->rPre < s->rPreCap - 1 ? c->rPre : s->rPreCap - 1);
        float in = s->rPre[rp % s->rPreCap] * 0.015f;
        s->rPre[s->rPreW] = x; if (++s->rPreW == s->rPreCap) s->rPreW = 0;
        float out = 0;
        for (int k = 0; k < 8; k++) {
            float *b = s->comb[k]; uint32_t j = s->combI[k];
            float y = b[j];
            s->combLp[k] = y * (1 - c->rDamp) + s->combLp[k] * c->rDamp;
            b[j] = in + s->combLp[k] * c->rFb;
            if (++j == s->combN[k]) j = 0;
            s->combI[k] = j;
            out += y;
        }
        for (int k = 0; k < 4; k++) {
            float *b = s->ap[k]; uint32_t j = s->apI[k];
            float bo = b[j];
            b[j] = out + bo * 0.5f;
            out = bo - out;
            if (++j == s->apN[k]) j = 0;
            s->apI[k] = j;
        }
        x = x * (1 - c->rMix) + out * 3.0f * c->rMix;
    } else s->was[3] = false;
    return x;
}

static inline float chain_run(const chain_coefs *c, chain_state *s, float x) {
    if (!c->active) return x;
    if (c->gate) {
        float a = fabsf(x);
        s->gEnv = a > s->gEnv ? a : s->gEnv * c->gEnvRel;
        if (s->gEnv > c->gThr) s->gHoldLeft = c->gHold + 1; else if (s->gHoldLeft) s->gHoldLeft--;
        if (s->gHoldLeft) { s->gGain += c->gOpen; if (s->gGain > 1) s->gGain = 1; }
        else { s->gGain -= c->gClose; if (s->gGain < 0) s->gGain = 0; }
        x *= s->gGain;
    }
    if (c->pitch && s->mem) x = chain_pitch(c, s, x); else s->was[0] = false;
    if (c->hpf) for (int k = 0; k < c->nhp; k++) x = chain_bq(&c->hp[k], s->hp[k], x);
    if (c->lpf) for (int k = 0; k < c->nlp; k++) x = chain_bq(&c->lp[k], s->lp[k], x);
    float eqIn = x;
    bool redesign = (s->bTick++ & 15) == 0;
    for (int b = 0; b < CHAIN_BANDS; b++) {
        if (!c->eq[b]) { s->bDyn[b] = 0; continue; }
        if (c->dyn[b]) {
            float v = fabsf(chain_bq(&c->sc[b], s->sc[b], x));       // the band's own level
            s->bEnv[b] += (v > s->bEnv[b] ? c->bAtt[b] : c->bRel[b]) * (v - s->bEnv[b]);
            if (redesign) {
                float d = chain_dyn_db(s->bEnv[b], c->bThr[b], c->bRange[b]);
                if (fabsf(d - s->bDyn[b]) > 0.05f || s->bLive[b].b0 == 0) {
                    s->bDyn[b] = d;
                    chain_band(&s->bLive[b], c->rate, c->bType[b], c->bHz[b], c->bQ[b], c->bDb[b] + d);
                }
            }
            x = chain_bq(&s->bLive[b], s->band[b], x);
        } else { s->bDyn[b] = 0; x = chain_bq(&c->band[b], s->band[b], x); }
    }
    if (c->solo) x = chain_bq(&c->sc[c->solo - 1], s->solo, eqIn) * 2.0f;   // only that band (+6 dB, it is a narrow slice)
    if (c->ds) {
        float v = fabsf(chain_bq(&c->sib, s->sib, x));
        s->dsEnv += (v > s->dsEnv ? c->dsAtt : c->dsRel) * (v - s->dsEnv);
        s->dsGrDb = 0;
        if (s->dsEnv > c->dsThr) { float g = sqrtf(c->dsThr / s->dsEnv); if (g < 0.316f) g = 0.316f; x *= g; s->dsGrDb = -20.0f * log10f(g); }
    }
    s->lastGrDb = 0;
    if (c->comp) {
        float a = fabsf(x);
        s->cEnv += (a > s->cEnv ? c->cAtt : c->cRel) * (a - s->cEnv);
        float o = 20.0f * log10f(s->cEnv + 1e-9f) - c->cThr, gr = 0, k = c->cKnee, r = c->cRatio;
        if (o > k / 2) gr = o * (1 - 1 / r);
        else if (k > 0 && o > -k / 2) { float t = o + k / 2; gr = (1 - 1 / r) * t * t / (2 * k); }
        s->lastGrDb = gr;
        x *= c->cMakeup * powf(10.0f, -gr / 20.0f);
    }
    if (c->tube) x = tube_run_p(&s->tube, &c->tp, x);
    if (s->mem) x = chain_time_fx(c, s, x);
    return x * c->out;
}

// ---------------------------------------------------------------- presets (menu)

enum { CHAIN_PRESET_OFF, CHAIN_PRESET_NATURAL, CHAIN_PRESET_STREAM, CHAIN_PRESET_PODCAST, CHAIN_PRESET_RADIO, CHAIN_PRESET_COUNT };

// Sets the switches and values of a preset; gate, tube and output are left as they are.
static inline void chain_apply_preset(chain_params *p, int preset) {
    chain_params d; chain_defaults(&d);
    p->hpf_on = 0; p->ds_on = 0; p->comp_on = 0;
    for (int b = 0; b < CHAIN_BANDS; b++) {
        p->eq_on[b] = 0; p->eq_hz[b] = d.eq_hz[b]; p->eq_db[b] = d.eq_db[b]; p->eq_q[b] = d.eq_q[b]; p->eq_type[b] = d.eq_type[b];
        p->eq_range[b] = d.eq_range[b]; p->eq_thr[b] = d.eq_thr[b]; p->eq_att[b] = d.eq_att[b]; p->eq_rel[b] = d.eq_rel[b];
    }
    p->lpf_on = 0; p->lpf_hz = d.lpf_hz; p->lpf_slope = d.lpf_slope; p->hpf_slope = d.hpf_slope;
    p->hpf_hz = d.hpf_hz; p->ds_hz = d.ds_hz; p->ds_thr = d.ds_thr;
    p->comp_thr = d.comp_thr; p->comp_ratio = d.comp_ratio; p->comp_att = d.comp_att; p->comp_rel = d.comp_rel;
    p->comp_knee = d.comp_knee; p->comp_makeup = d.comp_makeup;
    if (preset >= CHAIN_PRESET_NATURAL) { p->hpf_on = 1; p->ds_on = 1; }
    if (preset >= CHAIN_PRESET_STREAM)  { p->eq_on[3] = 1; p->comp_on = 1; }
    if (preset >= CHAIN_PRESET_PODCAST) { p->eq_on[0] = 1; p->eq_on[4] = 1; }
    if (preset >= CHAIN_PRESET_RADIO)   { p->comp_thr = -30; p->comp_ratio = 6; p->comp_makeup = 12; }
}
// Which preset the parameters match (-1 = hand-tuned).
static inline int chain_which_preset(const chain_params *p) {
    for (int i = 0; i < CHAIN_PRESET_COUNT; i++) {
        chain_params q = *p; chain_apply_preset(&q, i);
        if (!memcmp(&q, p, sizeof q)) return i;
    }
    return -1;
}
