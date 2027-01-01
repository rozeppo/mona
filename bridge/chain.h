// chain.h - the hand-tunable processing chain used for the voice and for every app:
// gate -> pitch -> high-pass / low-pass -> 24-band EQ (Pro-Q 3 style shapes, slopes, dynamics,
// per-band stereo placement) -> de-esser -> compressor -> tube -> lo-fi ->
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

#define CHAIN_BANDS 24
// The built-in stages, in their default order. ord.N in chains.conf says which stage runs N-th; a plugin's pos
// says how many stages run before it (CHAIN_STAGES = after all of them, where plugins always used to be).
enum { ST_GATE, ST_PITCH, ST_CUT, ST_EQ, ST_DS, ST_COMP, ST_TUBE, ST_LOFI, ST_CHO, ST_DLY, ST_REV, CHAIN_STAGES };
#define CH_SEC 12                      // biquad sections per EQ band at most (a 144 dB/oct cut)
// Band shapes; the first three keep their old numbers so older chains.conf files read the same.
enum { EQ_BELL, EQ_LOWSHELF, EQ_HIGHSHELF, EQ_LOWCUT, EQ_HIGHCUT, EQ_NOTCH, EQ_BANDPASS, EQ_TILT, EQ_FLATTILT, EQ_TYPES };
enum { EQ_STEREO, EQ_LEFT, EQ_RIGHT, EQ_MID, EQ_SIDE, EQ_PLACES };   // which part of a stereo pair a band works on
#define EQ_BRICKWALL 144               // slope value of the steepest cut

typedef struct {
    float on;                                     // whole chain on/off
    float gate_on, gate_thr, gate_hold, gate_rel; // dBFS, ms, ms
    float hpf_on, hpf_hz, hpf_slope;              // slope 6 … 96 dB per octave, 144 = brickwall
    float lpf_on, lpf_hz, lpf_slope;
    float eq_on[CHAIN_BANDS], eq_hz[CHAIN_BANDS], eq_db[CHAIN_BANDS], eq_q[CHAIN_BANDS], eq_type[CHAIN_BANDS];   // EQ_*
    float eq_range[CHAIN_BANDS], eq_thr[CHAIN_BANDS];   // dynamic: dB (0 = static), dBFS. Attack / release follow the program, as in Pro-Q 3
                                                  // (old eqN.att / eqN.rel lines in chains.conf are skipped)
    float eq_slope[CHAIN_BANDS];                  // dB per octave, 6 … 96, 144 = brickwall (cuts)
    float eq_gq[CHAIN_BANDS];                     // gain-Q interaction (bell): Q narrows as the gain grows
    float eq_auto[CHAIN_BANDS];                   // dynamic: threshold, attack and release follow the band's own signal
    float eq_dynoff[CHAIN_BANDS];                 // dynamic behaviour bypassed (the band stays static)
    float eq_place[CHAIN_BANDS];                  // EQ_STEREO / LEFT / RIGHT / MID / SIDE (stereo chains)
    float eq_act[CHAIN_BANDS];                    // 0 = bypassed (the band stays on the display); eq_on 0 = a free band
    float eq_solo;                                // 1..24: hear only that band (set by the window while held)
    float eq_sololvl;                             // solo listening level, dB (dragging the solo button up / down, as in Pro-Q 3)
    float eq_scale, eq_autogain, eq_natural;      // gain scale of all bands (%), level compensation 0/1, analog-matched bells and shelves 0/1
    float ds_on, ds_hz, ds_thr;                   // de-esser: band edge (Hz), threshold (dBFS)
    float comp_on, comp_thr, comp_ratio, comp_att, comp_rel, comp_knee, comp_makeup;      // dB, x:1, ms, ms, dB, dB
    float tube_model, tube_drive, tube_mix;       // TUBE_*, extra drive dB, wet 0..1
    float pitch_on, pitch_st;                     // semitones
    float lofi_on, lofi_bits, lofi_hz;            // bit depth, sample-and-hold rate
    float cho_on, cho_rate, cho_depth, cho_fb, cho_mix;          // Hz, ms, 0..0.9, 0..1
    float dly_on, dly_ms, dly_fb, dly_tone, dly_mix;             // ms, 0..0.95, Hz (low-pass on the repeats), 0..1
    float rev_on, rev_size, rev_damp, rev_pre, rev_mix;          // 0..1, 0..1, ms, 0..1
    float out_db, out_inv, out_pan, out_panms;    // output level, phase invert 0/1, balance -1..1 (stereo); panms 1: pan is mid / side (- more mid, + more side), as in Pro-Q 3
    float ord[CHAIN_STAGES];                      // processing order: the stage (ST_*) at each place
    float vol, mute;                              // app on the Mac's output: 0..2 (1 = as the app plays), mute 0/1; not part of the chain
} chain_params;

// Name, pointer offset, min, max, default - the one table used for parsing, writing and the UI.
typedef struct { const char *key; size_t off; float min, max, def; } chain_key;
#define CK(k, f, lo, hi, d) { k, offsetof(chain_params, f), lo, hi, d }
static const chain_key kChainKeys[] = {
    CK("on", on, 0, 1, 1),
    CK("gate.on", gate_on, 0, 1, 0), CK("gate.thr", gate_thr, -90, 0, -50), CK("gate.hold", gate_hold, 0, 2000, 250), CK("gate.rel", gate_rel, 5, 2000, 80),
    CK("hpf.on", hpf_on, 0, 1, 0), CK("hpf.hz", hpf_hz, 5, 2000, 80), CK("hpf.slope", hpf_slope, 6, EQ_BRICKWALL, 24),
    CK("lpf.on", lpf_on, 0, 1, 0), CK("lpf.hz", lpf_hz, 500, 30000, 18000), CK("lpf.slope", lpf_slope, 6, EQ_BRICKWALL, 24),
#define EQB(n, i, hz, db, q, ty) \
    CK("eq" #n ".on", eq_on[i], 0, 1, 0), CK("eq" #n ".hz", eq_hz[i], 5, 30000, hz), CK("eq" #n ".db", eq_db[i], -30, 30, db), \
    CK("eq" #n ".q", eq_q[i], 0.025f, 40, q), CK("eq" #n ".type", eq_type[i], 0, EQ_TYPES - 1, ty), \
    CK("eq" #n ".range", eq_range[i], -30, 30, 0), CK("eq" #n ".thr", eq_thr[i], -60, 0, -30), \
        CK("eq" #n ".slope", eq_slope[i], 6, EQ_BRICKWALL, 12), CK("eq" #n ".gq", eq_gq[i], 0, 1, 0), \
    CK("eq" #n ".auto", eq_auto[i], 0, 1, 0), CK("eq" #n ".dynoff", eq_dynoff[i], 0, 1, 0), \
    CK("eq" #n ".place", eq_place[i], 0, EQ_PLACES - 1, EQ_STEREO), CK("eq" #n ".act", eq_act[i], 0, 1, 1)
    EQB(1, 0, 180, 2.5f, 0.707f, EQ_LOWSHELF), EQB(2, 1, 400, -3, 1.2f, EQ_BELL), EQB(3, 2, 1500, 0, 1, EQ_BELL),
    EQB(4, 3, 3500, 3, 1, EQ_BELL), EQB(5, 4, 10000, 3, 0.707f, EQ_HIGHSHELF), EQB(6, 5, 800, 0, 1, EQ_BELL),
    EQB(7, 6, 120, 0, 1, EQ_BELL), EQB(8, 7, 250, 0, 1, EQ_BELL), EQB(9, 8, 600, 0, 1, EQ_BELL),
    EQB(10, 9, 2000, 0, 1, EQ_BELL), EQB(11, 10, 5000, 0, 1, EQ_BELL), EQB(12, 11, 7000, 0, 1, EQ_BELL),
    EQB(13, 12, 100, 0, 1, EQ_BELL), EQB(14, 13, 300, 0, 1, EQ_BELL), EQB(15, 14, 700, 0, 1, EQ_BELL),
    EQB(16, 15, 1200, 0, 1, EQ_BELL), EQB(17, 16, 2500, 0, 1, EQ_BELL), EQB(18, 17, 4000, 0, 1, EQ_BELL),
    EQB(19, 18, 6000, 0, 1, EQ_BELL), EQB(20, 19, 9000, 0, 1, EQ_BELL), EQB(21, 20, 12000, 0, 1, EQ_BELL),
    EQB(22, 21, 60, 0, 1, EQ_BELL), EQB(23, 22, 900, 0, 1, EQ_BELL), EQB(24, 23, 3000, 0, 1, EQ_BELL),
    CK("eq.solo", eq_solo, 0, CHAIN_BANDS, 0), CK("eq.sololvl", eq_sololvl, -24, 24, 0),
    CK("eq.scale", eq_scale, 0, 200, 100), CK("eq.autogain", eq_autogain, 0, 1, 0), CK("eq.natural", eq_natural, 0, 1, 0),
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
    CK("out.db", out_db, -24, 24, 0), CK("out.inv", out_inv, 0, 1, 0), CK("out.pan", out_pan, -1, 1, 0), CK("out.panms", out_panms, 0, 1, 0),
#define ORD(n) CK("ord." #n, ord[n], 0, CHAIN_STAGES - 1, n)
    ORD(0), ORD(1), ORD(2), ORD(3), ORD(4), ORD(5), ORD(6), ORD(7), ORD(8), ORD(9), ORD(10),
#undef ORD
    CK("vol", vol, 0, 2, 1), CK("mute", mute, 0, 1, 0),
};
#undef CK
#define CHAIN_NKEYS (sizeof kChainKeys / sizeof kChainKeys[0])

static inline float *chain_field(chain_params *p, const chain_key *k) { return (float *)((char *)p + k->off); }

static inline void chain_defaults(chain_params *p) {
    for (size_t i = 0; i < CHAIN_NKEYS; i++) *chain_field(p, &kChainKeys[i]) = kChainKeys[i].def;
}
// An app's sound is finished music or speech: its compressor's makeup starts at 0 dB, so switching the
// compressor on does not make it louder (the voice keeps +6 dB, which lifts a raw microphone).
static inline float chain_key_def(const chain_key *k, bool app) { return app && !strcmp(k->key, "comp.makeup") ? 0 : k->def; }
static inline bool chain_is_app(const char *name) { return name && strcmp(name, "voice") != 0; }
static inline void chain_defaults_for(chain_params *p, bool app) {
    for (size_t i = 0; i < CHAIN_NKEYS; i++) *chain_field(p, &kChainKeys[i]) = chain_key_def(&kChainKeys[i], app);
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
    bool eq = false; for (int b = 0; b < CHAIN_BANDS; b++) if (p->eq_on[b] > 0.5f && p->eq_act[b] > 0.5f) eq = true;
    return p->gate_on > 0.5f || p->hpf_on > 0.5f || p->lpf_on > 0.5f || p->eq_solo >= 1 || eq || p->ds_on > 0.5f || p->comp_on > 0.5f || p->tube_model >= 1 || p->out_db != 0
        || p->out_inv > 0.5f || p->out_pan != 0
        || p->pitch_on > 0.5f || p->lofi_on > 0.5f || p->cho_on > 0.5f || p->dly_on > 0.5f || p->rev_on > 0.5f;
}

// ---------------------------------------------------------------- file: [voice] / [app <bundle>]

#define CHAIN_MAX 32
#define CHAIN_PLUGS 10
// An Audio Unit effect after the built-in chain. id names its saved state file
// (~/.config/mona/plugins/<id>.plist); type/sub/manu are the component's four-char codes.
typedef struct { uint32_t id, type, sub, manu; int on, pos; } chain_plug;   // pos: built-in stages before it (CHAIN_STAGES = after all)
typedef struct { char name[256]; chain_params p; chain_plug plug[CHAIN_PLUGS]; int nplug; } chain_entry;   // name "voice" or the bundle id
typedef struct { chain_entry e[CHAIN_MAX]; int n; } chain_file;

static inline chain_entry *chain_entry_find(chain_file *f, const char *name, bool create) {
    for (int i = 0; i < f->n; i++) if (!strcmp(f->e[i].name, name)) return &f->e[i];
    if (!create || f->n == CHAIN_MAX) return NULL;
    chain_entry *e = &f->e[f->n++];
    memset(e, 0, sizeof *e);
    snprintf(e->name, sizeof e->name, "%s", name);
    chain_defaults_for(&e->p, chain_is_app(name));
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
            int pos = CHAIN_STAGES;
            if (cur->nplug < CHAIN_PLUGS && sscanf(v, " %x %x %x %x %d %d", &id, &ty, &su, &ma, &on, &pos) >= 4)
                cur->plug[cur->nplug++] = (chain_plug){id, ty, su, ma, on, pos < 0 ? 0 : pos > CHAIN_STAGES ? CHAIN_STAGES : pos};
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
            if (v != chain_key_def(&kChainKeys[k], chain_is_app(e->name))) n += (size_t)snprintf(out + n, cap - n, "%s = %g\n", kChainKeys[k].key, v);
        }
        for (int k = 0; k < e->nplug && n < cap; k++)
            n += (size_t)snprintf(out + n, cap - n, "plugin = %08x %08x %08x %08x %d %d\n", e->plug[k].id, e->plug[k].type, e->plug[k].sub, e->plug[k].manu, e->plug[k].on, e->plug[k].pos);
    }
    return n < cap ? n : cap - 1;
}

// ---------------------------------------------------------------- DSP

// Butterworth: Q of the k-th second-order pair of an order-N filter (a first-order section comes first when N is odd).
static inline double chain_bw_q(int N, int k) {
    double th = (N % 2) ? M_PI * (k + 1) / N : M_PI * (2 * k + 1) / (2.0 * N);
    return 1 / (2 * cos(th));
}
static inline int chain_order(float slope) { int N = (int)lroundf(slope / 6); return N < 1 ? 1 : N > 24 ? 24 : N; }   // 6 dB per order
static inline void chain_lowpass(fx_biquad *f, double rate, double hz, double q) {
    double w = 2 * M_PI * hz / rate, c = cos(w), al = sin(w) / (2 * q);
    fx_set(f, (1 - c) / 2, 1 - c, (1 - c) / 2, 1 + al, -2 * c, 1 - al);
}
static inline void chain_bandpass(fx_biquad *f, double rate, double hz, double q) {   // 0 dB at the centre
    double w = 2 * M_PI * hz / rate, c = cos(w), al = sin(w) / (2 * q);
    fx_set(f, al, 0, -al, 1 + al, -2 * c, 1 - al);
}
static inline void chain_first(fx_biquad *f, double rate, double hz, bool high) {      // 6 dB/oct
    double K = tan(M_PI * hz / rate);
    if (high) fx_set(f, 1, -1, 0, 1 + K, K - 1, 0); else fx_set(f, K, K, 0, 1 + K, K - 1, 0);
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

// One EQ band: a cascade of sections, optionally used in parallel with the dry signal
// (y = x + (A - 1) * cascade, for steep bells and notches), times g.
typedef struct { int n; bool par; float A, g; fx_biquad s[CH_SEC]; } chain_bandf;

// Butterworth cut of order N; q above 1 adds resonance to the last (sharpest) pair, below 1 softens the knee.
static inline void chain_cut(chain_bandf *f, double rate, double hz, float slope, double q, bool lowcut) {
    memset(f, 0, sizeof *f); f->g = 1;
    hz = fmin(fmax(hz, 5), 0.45 * rate);
    int N = slope >= EQ_BRICKWALL ? 24 : chain_order(slope);
    if (N % 2) chain_first(&f->s[f->n++], rate, hz, lowcut);
    for (int k = 0; k < N / 2 && f->n < CH_SEC; k++) {
        double qk = chain_bw_q(N, k);
        if (k == N / 2 - 1 && q > 0) qk *= q;                               // q 1 = plain Butterworth
        if (lowcut) fx_highpass(&f->s[f->n++], rate, hz, qk); else chain_lowpass(&f->s[f->n++], rate, hz, qk);
    }
}
// Shelf of order N (Holters & Zoelzer): gain G above hz (high) or below it (low), the half-way point at hz.
static inline void chain_shelf_n(chain_bandf *f, double rate, double hz, double db, int N, double q, bool high) {
    memset(f, 0, sizeof *f); f->g = 1;
    if (!high) { f->g = (float)pow(10, db / 20); db = -db; }                 // low shelf = G x high shelf of 1/G
    double V = pow(10, db / 20 / N), fp = fmin(hz * sqrt(V), 0.45 * rate), K = tan(M_PI * fp / rate);
    if (N % 2) fx_set(&f->s[f->n++], V + K, K - V, 0, 1 + K, K - 1, 0);
    for (int m = 1; m <= N / 2 && f->n < CH_SEC; m++) {
        double sm = cos((2 * m - 1) * M_PI / (2.0 * N));
        if (m == N / 2 && q > 0) sm *= 0.7071 / q;
        fx_set(&f->s[f->n++], V * V + 2 * V * sm * K + K * K, 2 * (K * K - V * V), V * V - 2 * V * sm * K + K * K,
               1 + 2 * sm * K + K * K, 2 * (K * K - 1), 1 - 2 * sm * K + K * K);
    }
}
// Band-pass of n identical sections with the -3 dB width of a single one at q.
static inline void chain_bp_n(chain_bandf *f, double rate, double hz, double q, int n) {
    double qs = q * sqrt(pow(2, 1.0 / n) - 1);
    for (int k = 0; k < n && f->n < CH_SEC; k++) chain_bandpass(&f->s[f->n++], rate, hz, qs);
}
static inline void chain_band_design(chain_bandf *f, double rate, int type, double hz, double q, double db, float slope, bool gq, bool nat);
// "Natural" (analog-matched) second-order section: poles by impulse invariance, zeros chosen so the magnitude
// equals the analog prototype's at DC, at the corner and at Nyquist. Analog prototype n(s)/d(s), s normalised to the
// corner: n2 s^2 + n1 s + n0 over d2 s^2 + d1 s + d0. No cramping near Nyquist; corners above it still work.
static inline double chain_an_mag2(const double n[3], const double d[3], double W) {
    double nr = n[0] - n[2] * W * W, ni = n[1] * W, dr = d[0] - d[2] * W * W, di = d[1] * W;
    return (nr * nr + ni * ni) / (dr * dr + di * di);
}
static inline void chain_matched(fx_biquad *f, double rate, double hz, const double n[3], const double d[3]) {
    double w0 = 2 * M_PI * hz / rate, Wp = sqrt(d[0] / d[2]), al = d[1] / d[2] / (2 * Wp), wp = w0 * Wp;
    double a1 = al <= 1 ? -2 * exp(-al * wp) * cos(sqrt(1 - al * al) * wp) : -2 * exp(-al * wp) * cosh(sqrt(al * al - 1) * wp), a2 = exp(-2 * al * wp);
    double A0 = (1 + a1 + a2) * (1 + a1 + a2), A1 = (1 - a1 + a2) * (1 - a1 + a2), A2 = -4 * a2;
    double wm = fmin(w0, 0.8 * M_PI), p1 = sin(wm / 2) * sin(wm / 2), p0 = 1 - p1, p2 = 4 * p0 * p1;
    double B0 = chain_an_mag2(n, d, 0) * A0, B1 = chain_an_mag2(n, d, M_PI / w0) * A1;
    double B2 = (chain_an_mag2(n, d, wm / w0) * (A0 * p0 + A1 * p1 + A2 * p2) - B0 * p0 - B1 * p1) / p2;
    double s0 = sqrt(fmax(B0, 0)), s1 = sqrt(fmax(B1, 0)), W = 0.5 * (s0 + s1);
    if (W * W + B2 < 0) B2 = -W * W;
    double b0 = 0.5 * (W + sqrt(W * W + B2)), b1 = 0.5 * (s0 - s1), b2 = W - b0;
    fx_set(f, b0, b1, b2, 1, a1, a2);
}
static inline void chain_nat_peak(fx_biquad *f, double rate, double hz, double q, double db) {
    double A = pow(10, db / 40), n[3] = {1, A / q, 1}, d[3] = {1, 1 / (A * q), 1};
    chain_matched(f, rate, hz, n, d);
}
static inline void chain_nat_shelf(fx_biquad *f, double rate, double hz, double q, double db, bool high) {
    double A = pow(10, db / 40), sA = sqrt(A);
    if (high) { double n[3] = {A, A * sA / q, A * A}, d[3] = {A, sA / q, 1}; chain_matched(f, rate, hz, n, d); }   // RBJ high shelf, n0 at DC
    else      { double n[3] = {A * A, A * sA / q, A}, d[3] = {1, sA / q, A}; chain_matched(f, rate, hz, n, d); }
}
// Complex response of a biquad at w (radians per sample).
static inline void chain_bq_c(const fx_biquad *f, double w, double *re, double *im) {
    double c1 = cos(w), s1 = sin(w), c2 = cos(2 * w), s2 = sin(2 * w);
    double nr = f->b0 + f->b1 * c1 + f->b2 * c2, ni = -(f->b1 * s1 + f->b2 * s2);
    double dr = 1 + f->a1 * c1 + f->a2 * c2, di = -(f->a1 * s1 + f->a2 * s2), d = dr * dr + di * di;
    *re = (nr * dr + ni * di) / d; *im = (ni * dr - nr * di) / d;
}
static inline double chain_bandf_mag(const chain_bandf *f, double w) {
    double r = 1, i = 0;
    for (int k = 0; k < f->n; k++) { double a, b; chain_bq_c(&f->s[k], w, &a, &b); double t = r * a - i * b; i = r * b + i * a; r = t; }
    if (f->par) { r = 1 + (f->A - 1) * r; i = (f->A - 1) * i; }
    return sqrt(r * r + i * i) * f->g;
}
static inline void chain_band_design(chain_bandf *f, double rate, int type, double hz, double q, double db, float slope, bool gq, bool nat) {
    memset(f, 0, sizeof *f); f->g = 1;
    if (q < 0.025) q = 0.025;
    int N0 = chain_order(slope);
    if (nat && N0 == 2 && (type == EQ_BELL || type == EQ_LOWSHELF || type == EQ_HIGHSHELF)) {   // analog-matched; may sit above Nyquist
        hz = fmin(fmax(hz, 5), 30000);
        if (type == EQ_BELL) chain_nat_peak(&f->s[0], rate, hz, gq ? q * pow(10, fabs(db) / 60) : q, db);
        else chain_nat_shelf(&f->s[0], rate, hz, q, db, type == EQ_HIGHSHELF);
        f->n = 1; return;
    }
    hz = fmin(fmax(hz, 5), 0.45 * rate);
    int N = chain_order(slope), n = N <= 2 ? 1 : (N + 1) / 2;
    switch (type) {
    case EQ_LOWCUT: case EQ_HIGHCUT: chain_cut(f, rate, hz, slope, q, type == EQ_LOWCUT); return;
    case EQ_LOWSHELF: case EQ_HIGHSHELF: case EQ_TILT: {
        bool high = type != EQ_LOWSHELF;
        if (N == 2) { chain_shelf_q(&f->s[0], rate, hz, q, db, high); f->n = 1; }
        else if (N == 1) {                                                   // first-order shelf
            double G = pow(10, (high ? db : -db) / 20), sg = sqrt(G), K = tan(M_PI * hz / rate);
            fx_set(&f->s[0], sg + K, K - sg, 0, 1 / sg + K, K - 1 / sg, 0); f->n = 1;
            if (!high) f->g = (float)pow(10, db / 20);
        } else chain_shelf_n(f, rate, hz, db, N, q, high);
        if (type == EQ_TILT) f->g *= (float)pow(10, -db / 40);              // tilts around hz: -db/2 below, +db/2 above
        return;
    }
    case EQ_FLATTILT: {                                                      // even dB/oct tilt over 20 Hz – 20 kHz (db end to end), 0 dB at hz
        for (int k = 0; k < 8; k++) {
            double fc = fmin(20 * pow(2, 1.25 * (k + 0.5)), 0.45 * rate), G = pow(10, db / 8 / 20), sg = sqrt(G), K = tan(M_PI * fc / rate);
            fx_set(&f->s[f->n++], sg + K, K - sg, 0, 1 / sg + K, K - 1 / sg, 0);
        }
        f->g = (float)(1 / chain_bandf_mag(f, 2 * M_PI * hz / rate));
        return;
    }
    case EQ_BANDPASS: chain_bp_n(f, rate, hz, q, n); return;
    case EQ_NOTCH:
        if (n == 1) {
            double w = 2 * M_PI * hz / rate, c = cos(w), al = sin(w) / (2 * q);
            fx_set(&f->s[0], 1, -2 * c, 1, 1 + al, -2 * c, 1 - al); f->n = 1;
        } else { chain_bp_n(f, rate, hz, q, n); f->par = true; f->A = 0; }
        return;
    default: {                                                               // bell
        if (gq) q *= pow(10, fabs(db) / 60);                                 // analog feel: narrower as it boosts or cuts more
        if (N <= 2) { fx_peak(&f->s[0], rate, hz, N == 1 ? q * 0.5 : q, db); f->n = 1; }
        else { chain_bp_n(f, rate, hz, q, n); f->par = true; f->A = (float)pow(10, db / 20); }
    }
    }
}
// What a band listens to (dynamic detector, solo): its own region of the spectrum; for a cut, what it removes.
static inline void chain_band_sc(fx_biquad *f, double rate, int type, double hz, double q) {
    hz = fmin(fmax(hz, 5), 0.45 * rate);
    if (type == EQ_LOWSHELF || type == EQ_LOWCUT) chain_lowpass(f, rate, hz, 0.7071);
    else if (type == EQ_HIGHSHELF || type == EQ_HIGHCUT) fx_highpass(f, rate, hz, 0.7071);
    else if (type == EQ_TILT || type == EQ_FLATTILT) chain_bandpass(f, rate, hz, 0.5);
    else chain_bandpass(f, rate, hz, fmax(q, 0.3));
}
static inline bool chain_has_gain(int type) { return type == EQ_BELL || type == EQ_LOWSHELF || type == EQ_HIGHSHELF || type == EQ_TILT || type == EQ_FLATTILT; }
static inline bool chain_can_dyn(int type) { return type == EQ_BELL || type == EQ_LOWSHELF || type == EQ_HIGHSHELF; }
// Dynamic EQ: above the threshold the band's gain moves toward gain + range, 1 dB per 2 dB over.
static inline float chain_dyn_db(float envLin, float thr, float range) {
    float o = 20.0f * log10f(envLin + 1e-9f) - thr;
    if (o <= 0) return 0;
    float d = o * 0.5f, r = fabsf(range);
    if (d > r) d = r;
    return range < 0 ? -d : d;
}

typedef struct {                       // designed from chain_params for one sample rate
    bool active, gate, hpf, lpf, eq[CHAIN_BANDS], dyn[CHAIN_BANDS], ds, comp, ms;   // ms: a band works on mid or side
    int solo;                          // solo band index + 1 (0 = none)
    float soloGain;                    // +6 dB (it is a narrow slice) plus the listening level
    chain_bandf hp, lp, band[CHAIN_BANDS];
    fx_biquad sc[CHAIN_BANDS], sib;    // coefficients only (z unused here)
    float rate, bHz[CHAIN_BANDS], bQ[CHAIN_BANDS], bDb[CHAIN_BANDS], bRange[CHAIN_BANDS], bThr[CHAIN_BANDS], bAtt[CHAIN_BANDS], bRel[CHAIN_BANDS];
    float bSlope[CHAIN_BANDS], slowCoef;
    int bType[CHAIN_BANDS], bPlace[CHAIN_BANDS];
    bool bGq[CHAIN_BANDS], bAuto[CHAIN_BANDS];
    float pan;                         // stereo balance -1..1 (left / right, or mid / side)
    bool panMS;
    bool nat;                          // analog-matched bells and shelves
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
    int8_t ord[CHAIN_STAGES];          // processing order (a valid permutation; the default when the file's is not)
} chain_coefs;
// The order of p as a permutation of the stages, or the default order.
static inline void chain_order_of(const chain_params *p, int8_t ord[CHAIN_STAGES]) {
    bool seen[CHAIN_STAGES] = {false}, ok = true;
    for (int i = 0; i < CHAIN_STAGES; i++) {
        int st = (int)lroundf(p->ord[i]);
        if (st < 0 || st >= CHAIN_STAGES || seen[st]) { ok = false; break; }
        seen[st] = true; ord[i] = (int8_t)st;
    }
    if (!ok) for (int i = 0; i < CHAIN_STAGES; i++) ord[i] = (int8_t)i;
}

// Delay memory of one channel; sizes for the rate given to chain_reset.
#define CH_PITCH_LEN   16384           // power of two, > 60 ms at 192 kHz
#define CH_CHORUS_LEN  8192            // > 40 ms at 192 kHz
static const int kCombTune[8] = {1116, 1188, 1277, 1356, 1422, 1491, 1557, 1617};   // Freeverb, at 44.1 kHz
static const int kApTune[4] = {556, 441, 341, 225};

typedef struct {                       // per channel
    double hp[CH_SEC][2], lp[CH_SEC][2], band[CHAIN_BANDS][CH_SEC][2], sc[CHAIN_BANDS][2], solo[2], sib[2];   // biquad state in double (see fx_biquad)
    float bEnv[CHAIN_BANDS], bDyn[CHAIN_BANDS], bSlow[CHAIN_BANDS];   // dynamic EQ: detector (linear), gain change in use (dB), long-term level (auto threshold)
    chain_bandf bLive[CHAIN_BANDS];    // dynamic bands, redesigned every 16 samples
    bool bLiveOk[CHAIN_BANDS];
    uint32_t bTick;
    int side;                          // 0 left (or mono), 1 right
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
    chain_order_of(p, c->ord);
    c->active = chain_active(p);
    if (!c->active) { c->out = 1; return; }
    c->gate = p->gate_on > 0.5f;
    c->gThr = powf(10, p->gate_thr / 20); c->gHold = (uint32_t)(p->gate_hold * 0.001 * rate);
    c->gOpen = (float)(1 / (0.002 * rate)); c->gClose = (float)(1 / (p->gate_rel * 0.001 * rate));
    c->gEnvRel = (float)(1 - 1 / (0.05 * rate));
    c->rate = (float)rate;
    c->hpf = p->hpf_on > 0.5f; c->lpf = p->lpf_on > 0.5f;
    chain_cut(&c->hp, rate, p->hpf_hz, p->hpf_slope, 1, true);
    chain_cut(&c->lp, rate, p->lpf_hz, p->lpf_slope, 1, false);
    float scale = p->eq_scale / 100;
    c->nat = p->eq_natural > 0.5f;
    c->slowCoef = fx_coef(rate, 1.5);
    for (int b = 0; b < CHAIN_BANDS; b++) {
        int ty = (int)(p->eq_type[b] + 0.5f);
        double hz = fmin(p->eq_hz[b], 0.45 * rate);
        bool gain = chain_has_gain(ty);
        c->bType[b] = ty; c->bHz[b] = p->eq_hz[b]; c->bQ[b] = p->eq_q[b]; c->bDb[b] = gain ? p->eq_db[b] * scale : 0;
        c->bRange[b] = p->eq_range[b] * scale; c->bThr[b] = p->eq_thr[b];
        c->bSlope[b] = p->eq_slope[b]; c->bGq[b] = p->eq_gq[b] > 0.5f; c->bAuto[b] = p->eq_auto[b] > 0.5f;
        c->bPlace[b] = (int)(p->eq_place[b] + 0.5f);
        {                                                                    // program dependent, auto or set threshold alike: a few cycles of the band's frequency
            double att = fmin(fmax(6.0 / hz, 0.001), 0.04), rel = fmin(fmax(att * 10 + 0.04, 0.05), 0.4) * (1 + fabsf(p->eq_range[b]) / 30);
            c->bAtt[b] = fx_coef(rate, att); c->bRel[b] = fx_coef(rate, rel);
        }
        bool on = p->eq_on[b] > 0.5f && p->eq_act[b] > 0.5f;
        c->dyn[b] = on && p->eq_range[b] != 0 && p->eq_dynoff[b] < 0.5f && chain_can_dyn(ty);
        c->eq[b] = on && (c->bDb[b] != 0 || c->dyn[b] || !gain);
        chain_band_design(&c->band[b], rate, ty, c->nat ? p->eq_hz[b] : hz, p->eq_q[b], c->bDb[b], p->eq_slope[b], c->bGq[b], c->nat);
        chain_band_sc(&c->sc[b], rate, ty, hz, p->eq_q[b]);
        if (c->eq[b] && (c->bPlace[b] == EQ_MID || c->bPlace[b] == EQ_SIDE)) c->ms = true;
    }
    int so = (int)(p->eq_solo + 0.5f);
    c->solo = so >= 1 && so <= CHAIN_BANDS ? so : 0;
    c->soloGain = 2.0f * powf(10, p->eq_sololvl / 20);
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
    c->out = powf(10, p->out_db / 20) * (p->out_inv > 0.5f ? -1 : 1);
    c->pan = p->out_pan; c->panMS = p->out_panms > 0.5f;
    if (p->eq_autogain > 0.5f) {                                             // level compensation: the EQ's average gain over 60 Hz – 12 kHz
        double sum = 0;
        for (int i = 0; i < 40; i++) {
            double w = 2 * M_PI * 60 * pow(200, i / 39.0) / rate, t = 0;
            for (int b = 0; b < CHAIN_BANDS; b++) if (c->eq[b]) t += 20 * log10(chain_bandf_mag(&c->band[b], w) + 1e-9);
            sum += t;
        }
        c->out *= powf(10, (float)(-sum / 40 / 20));
    }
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
    s->side = side;
}
static inline void chain_reset(chain_state *s, double rate) { chain_reset_side(s, rate, 0); }
static inline void chain_free(chain_state *s) { free(s->mem); memset(s, 0, sizeof *s); }

static inline float chain_bq(const fx_biquad *f, double z[2], float x) {
    double y = f->b0 * x + z[0];
    z[0] = f->b1 * x - f->a1 * y + z[1];
    z[1] = f->b2 * x - f->a2 * y;
    return (float)y;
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

static inline float chain_lofi(const chain_coefs *c, chain_state *s, float x) {
    if (c->lofi) {                                  // sample-and-hold + bit reduction
        s->lPhase += c->lStep;
        if (s->lPhase >= 1 || !s->was[4]) { s->lPhase -= floorf(s->lPhase); s->lHold = x; s->was[4] = true; }
        x = roundf(s->lHold * c->lQ) / c->lQ;
    } else s->was[4] = false;
    return x;
}
static inline float chain_cho(const chain_coefs *c, chain_state *s, float x) {
    if (c->cho) {                                   // one modulated tap, optional feedback (flanger)
        const uint32_t mask = CH_CHORUS_LEN - 1;
        if (!s->was[1]) { memset(s->cBuf, 0, CH_CHORUS_LEN * sizeof(float)); s->was[1] = true; }
        float lfo = 0.5f + 0.5f * sinf(2 * (float)M_PI * s->cPhase);
        s->cPhase += c->cLfo; if (s->cPhase >= 1) s->cPhase -= 1;
        float d = ch_tap(s->cBuf, mask, s->cW, c->cBase + c->cDepth * lfo);
        s->cBuf[s->cW & mask] = x + c->cFb * d; s->cW++;
        x = x * (1 - c->cMix) + d * c->cMix;
    } else s->was[1] = false;
    return x;
}
static inline float chain_dly(const chain_coefs *c, chain_state *s, float x) {
    if (c->dly) {                                   // echo with a darkening feedback path
        if (!s->was[2]) { memset(s->dBuf, 0, s->dCap * sizeof(float)); s->dLp = 0; s->dW = 0; s->was[2] = true; }
        float pos = (float)s->dW - c->dLen; if (pos < 0) pos += (float)s->dCap;
        uint32_t i = (uint32_t)pos; float f = pos - (float)i;
        float d = s->dBuf[i % s->dCap] * (1 - f) + s->dBuf[(i + 1) % s->dCap] * f;
        s->dLp += c->dTone * (d - s->dLp);
        s->dBuf[s->dW] = x + c->dFb * s->dLp; if (++s->dW == s->dCap) s->dW = 0;
        x = x * (1 - c->dMix) + d * c->dMix;
    } else s->was[2] = false;
    return x;
}
static inline float chain_rev(const chain_coefs *c, chain_state *s, float x) {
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

static inline float chain_band_run(const chain_bandf *f, double z[][2], float x) {
    float y = x;
    for (int k = 0; k < f->n; k++) y = chain_bq(&f->s[k], z[k], y);
    if (f->par) y = x + (f->A - 1) * y;
    return y * f->g;
}
static inline float chain_gate(const chain_coefs *c, chain_state *s, float x) {
    if (c->gate) {
        float a = fabsf(x);
        s->gEnv = a > s->gEnv ? a : s->gEnv * c->gEnvRel;
        if (s->gEnv > c->gThr) s->gHoldLeft = c->gHold + 1; else if (s->gHoldLeft) s->gHoldLeft--;
        if (s->gHoldLeft) { s->gGain += c->gOpen; if (s->gGain > 1) s->gGain = 1; }
        else { s->gGain -= c->gClose; if (s->gGain < 0) s->gGain = 0; }
        x *= s->gGain;
    }
    return x;
}
static inline float chain_cuts(const chain_coefs *c, chain_state *s, float x) {
    if (c->hpf) x = chain_band_run(&c->hp, s->hp, x);
    if (c->lpf) x = chain_band_run(&c->lp, s->lp, x);
    return x;
}
// One EQ band on one signal, with its dynamics; s holds that band's filter memory and detector.
static inline float chain_eq_band(const chain_coefs *c, chain_state *s, int b, float x, bool redesign) {
    if (!c->dyn[b]) { s->bDyn[b] = 0; return chain_band_run(&c->band[b], s->band[b], x); }
    float v = fabsf(chain_bq(&c->sc[b], s->sc[b], x));                  // the band's own level
    s->bEnv[b] += (v > s->bEnv[b] ? c->bAtt[b] : c->bRel[b]) * (v - s->bEnv[b]);
    float thr = c->bThr[b];
    if (c->bAuto[b]) {                                                   // auto threshold: a little above the band's long-term level
        s->bSlow[b] += c->slowCoef * (v - s->bSlow[b]);
        thr = 20.0f * log10f(s->bSlow[b] * 1.57f + 1e-9f) + 4;
    }
    if (redesign) {
        float d = chain_dyn_db(s->bEnv[b], thr, c->bRange[b]);
        if (fabsf(d - s->bDyn[b]) > 0.05f || !s->bLiveOk[b]) {
            float g = c->bDb[b] + d; if (g > 30) g = 30; if (g < -30) g = -30;
            s->bDyn[b] = d; s->bLiveOk[b] = true;
            chain_band_design(&s->bLive[b], c->rate, c->bType[b], c->bHz[b], c->bQ[b], g, c->bSlope[b], c->bGq[b], c->nat);
        }
    }
    return chain_band_run(&s->bLive[b], s->band[b], x);
}
static inline float chain_deess(const chain_coefs *c, chain_state *s, float x) {
    s->dsGrDb = 0;
    if (c->ds) {
        float v = fabsf(chain_bq(&c->sib, s->sib, x));
        s->dsEnv += (v > s->dsEnv ? c->dsAtt : c->dsRel) * (v - s->dsEnv);
        if (s->dsEnv > c->dsThr) { float g = sqrtf(c->dsThr / s->dsEnv); if (g < 0.316f) g = 0.316f; x *= g; s->dsGrDb = -20.0f * log10f(g); }
    }
    return x;
}
static inline float chain_comp(const chain_coefs *c, chain_state *s, float x) {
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
    return x;
}
// One stage other than the EQ, on one channel.
static inline float chain_stage(const chain_coefs *c, chain_state *s, int st, float x) {
    switch (st) {
    case ST_GATE:  return chain_gate(c, s, x);
    case ST_PITCH: if (c->pitch && s->mem) return chain_pitch(c, s, x); s->was[0] = false; return x;
    case ST_CUT:   return chain_cuts(c, s, x);
    case ST_DS:    return chain_deess(c, s, x);
    case ST_COMP:  return chain_comp(c, s, x);
    case ST_TUBE:  return c->tube ? tube_run_p(&s->tube, &c->tp, x) : x;
    case ST_LOFI:  return s->mem ? chain_lofi(c, s, x) : x;
    case ST_CHO:   return s->mem ? chain_cho(c, s, x) : x;
    case ST_DLY:   return s->mem ? chain_dly(c, s, x) : x;
    case ST_REV:   return s->mem ? chain_rev(c, s, x) : x;
    }
    return x;
}
// The EQ stage on one channel (mono: a band on Left / Right skips the other side, Side is silence); the solo band
// replaces the result while it is held.
static inline float chain_eq1(const chain_coefs *c, chain_state *s, float x) {
    float eqIn = x;
    bool redesign = (s->bTick++ & 15) == 0;
    for (int b = 0; b < CHAIN_BANDS; b++) {
        if (!c->eq[b]) { s->bDyn[b] = 0; continue; }
        int pl = c->bPlace[b];
        if ((pl == EQ_LEFT && s->side == 1) || (pl == EQ_RIGHT && s->side == 0) || pl == EQ_SIDE) continue;
        x = chain_eq_band(c, s, b, x, redesign);
    }
    if (c->solo) x = chain_bq(&c->sc[c->solo - 1], s->solo, eqIn) * c->soloGain;
    return x;
}
// Places from .. to-1 of the order on one channel; the output level comes after the last place.
static inline float chain_run_range(const chain_coefs *c, chain_state *s, float x, int from, int to) {
    if (!c->active) return x;
    for (int i = from; i < to; i++) x = c->ord[i] == ST_EQ ? chain_eq1(c, s, x) : chain_stage(c, s, c->ord[i], x);
    return to == CHAIN_STAGES ? x * c->out : x;
}
static inline float chain_run(const chain_coefs *c, chain_state *s, float x) { return chain_run_range(c, s, x, 0, CHAIN_STAGES); }
// A stereo pair over places from .. to-1: per-band left / right / mid / side placement, then (after the last place) the balance.
static inline void chain_run2_range(const chain_coefs *c, chain_state *sl, chain_state *sr, float *l, float *r, int from, int to) {
    if (!c->active) return;
    if (!c->ms) { *l = chain_run_range(c, sl, *l, from, to); *r = chain_run_range(c, sr, *r, from, to); }
    else {
        float L = *l, Rr = *r;
        for (int i = from; i < to; i++) {
            int st = c->ord[i];
            if (st != ST_EQ) { L = chain_stage(c, sl, st, L); Rr = chain_stage(c, sr, st, Rr); continue; }
            float inL = L, inR = Rr;
            bool rdL = (sl->bTick++ & 15) == 0, rdR = (sr->bTick++ & 15) == 0;
            for (int b = 0; b < CHAIN_BANDS; b++) {
                if (!c->eq[b]) { sl->bDyn[b] = sr->bDyn[b] = 0; continue; }
                switch (c->bPlace[b]) {
                case EQ_LEFT:  L = chain_eq_band(c, sl, b, L, rdL); break;
                case EQ_RIGHT: Rr = chain_eq_band(c, sr, b, Rr, rdR); break;
                case EQ_MID:  { float m = (L + Rr) * 0.5f, d = (L - Rr) * 0.5f; m = chain_eq_band(c, sl, b, m, rdL); L = m + d; Rr = m - d; break; }
                case EQ_SIDE: { float m = (L + Rr) * 0.5f, d = (L - Rr) * 0.5f; d = chain_eq_band(c, sr, b, d, rdR); L = m + d; Rr = m - d; break; }
                default: L = chain_eq_band(c, sl, b, L, rdL); Rr = chain_eq_band(c, sr, b, Rr, rdR);
                }
            }
            if (c->solo) { L = chain_bq(&c->sc[c->solo - 1], sl->solo, inL) * c->soloGain; Rr = chain_bq(&c->sc[c->solo - 1], sr->solo, inR) * c->soloGain; }
        }
        if (to == CHAIN_STAGES) { L *= c->out; Rr *= c->out; }
        *l = L; *r = Rr;
    }
    if (to != CHAIN_STAGES) return;
    if (c->panMS && c->pan != 0) {                                      // mid / side balance: + takes the mid down (wider), - the side (narrower)
        float m = (*l + *r) * 0.5f, d = (*l - *r) * 0.5f;
        if (c->pan > 0) m *= 1 - c->pan; else d *= 1 + c->pan;
        *l = m + d; *r = m - d;
    } else if (c->pan > 0) *l *= 1 - c->pan; else if (c->pan < 0) *r *= 1 + c->pan;
}
static inline void chain_run2(const chain_coefs *c, chain_state *sl, chain_state *sr, float *l, float *r) { chain_run2_range(c, sl, sr, l, r, 0, CHAIN_STAGES); }

// ---------------------------------------------------------------- presets (menu)

enum { CHAIN_PRESET_OFF, CHAIN_PRESET_NATURAL, CHAIN_PRESET_STREAM, CHAIN_PRESET_PODCAST, CHAIN_PRESET_RADIO, CHAIN_PRESET_COUNT };

// Sets the switches and values of a preset; gate, tube and output are left as they are.
static inline void chain_apply_preset(chain_params *p, int preset) {
    chain_params d; chain_defaults(&d);
    p->hpf_on = 0; p->ds_on = 0; p->comp_on = 0;
    for (int b = 0; b < CHAIN_BANDS; b++) {
        p->eq_on[b] = 0; p->eq_hz[b] = d.eq_hz[b]; p->eq_db[b] = d.eq_db[b]; p->eq_q[b] = d.eq_q[b]; p->eq_type[b] = d.eq_type[b];
        p->eq_range[b] = d.eq_range[b]; p->eq_thr[b] = d.eq_thr[b];
        p->eq_slope[b] = d.eq_slope[b]; p->eq_gq[b] = d.eq_gq[b]; p->eq_auto[b] = d.eq_auto[b]; p->eq_dynoff[b] = d.eq_dynoff[b]; p->eq_place[b] = d.eq_place[b]; p->eq_act[b] = d.eq_act[b];
    }
    p->eq_scale = d.eq_scale; p->eq_autogain = d.eq_autogain;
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
