// Checks the voice chain (bridge/voicefx.h) with steady sines: filter gains at key
// frequencies, compressor level control and de-esser band.
#include <stdio.h>
#include "../bridge/chain.h"

static int fails = 0;
#define CHECK(c, ...) do { if (c) printf("PASS  "); else { printf("FAIL  "); fails++; } printf(__VA_ARGS__); printf("\n"); } while (0)

// Output level (dB) relative to input for a sine of `hz` at `amp`, after settling.
static double gain_db(unsigned fx, double hz, double amp) {
    fx_chain c; fx_init(&c, 48000);
    double pin = 0, pout = 0;
    for (int i = 0; i < 48000 * 2; i++) {
        float x = (float)(amp * sin(2 * M_PI * hz * i / 48000.0)), y = fx_run(&c, fx, x);
        if (i >= 48000) { pin += (double)x * x; pout += (double)y * y; }
    }
    return 10 * log10(pout / pin);
}

// Level change (dB) of a sine through a tube preset; optionally the 2nd harmonic relative to the fundamental.

// Steady-state level change of a sine through a chain (dB), last 0.25 s of 1 s.
static double chain_gain_db(const chain_params *p, double hz, double amp) {
    chain_coefs c; chain_design(&c, p, 48000);
    chain_state st = {0}; chain_reset(&st, 48000);
    double si = 0, so = 0;
    for (int i = 0; i < 48000; i++) {
        float x = (float)(amp * sin(2 * M_PI * hz * i / 48000.0)), y = chain_run(&c, &st, x);
        if (i >= 36000) { si += (double)x * x; so += (double)y * y; }
    }
    chain_free(&st);
    return 10 * log10(so / si);
}
static double tube_gain(int preset, double hz, double amp, double *h2db) {
    tube_comp t; tube_init(&t, 48000);
    double pin = 0, pout = 0, c1 = 0, s1 = 0, c2 = 0, s2 = 0;
    for (int i = 0; i < 48000 * 3; i++) {
        double ph = 2 * M_PI * hz * i / 48000.0;
        float x = (float)(amp * sin(ph)), y = tube_run(&t, preset, x);
        if (i >= 48000 * 2) { pin += (double)x * x; pout += (double)y * y; c1 += y * cos(ph); s1 += y * sin(ph); c2 += y * cos(2 * ph); s2 += y * sin(2 * ph); }
    }
    if (h2db) *h2db = 10 * log10((c2 * c2 + s2 * s2) / (c1 * c1 + s1 * s1));
    return 10 * log10(pout / pin);
}

int main(void) {
    CHECK(gain_db(FX_HPF, 1000, 0.1) > -0.3, "high-pass passes 1 kHz (%.2f dB)", gain_db(FX_HPF, 1000, 0.1));
    CHECK(gain_db(FX_HPF, 30, 0.1) < -14, "high-pass cuts 30 Hz (%.1f dB)", gain_db(FX_HPF, 30, 0.1));
    CHECK(fabs(gain_db(FX_HPF, 80, 0.1) + 3) < 0.5, "high-pass -3 dB at 80 Hz (%.2f dB)", gain_db(FX_HPF, 80, 0.1));
    CHECK(fabs(gain_db(FX_PRESENCE, 3500, 0.1) - 3) < 0.2, "presence +3 dB at 3.5 kHz (%.2f dB)", gain_db(FX_PRESENCE, 3500, 0.1));
    CHECK(fabs(gain_db(FX_PRESENCE, 300, 0.1)) < 0.3, "presence leaves 300 Hz (%.2f dB)", gain_db(FX_PRESENCE, 300, 0.1));
    CHECK(fabs(gain_db(FX_AIR, 16000, 0.1) - 3) < 0.4, "air +3 dB at 16 kHz (%.2f dB)", gain_db(FX_AIR, 16000, 0.1));
    CHECK(fabs(gain_db(FX_WARM, 60, 0.1) - 2.5) < 0.3, "warmth +2.5 dB at 60 Hz (%.2f dB)", gain_db(FX_WARM, 60, 0.1));
    // compressor above the threshold: 3:1 turns 16 dB of input range into about 5.3 dB
    double lo = 20 * log10(0.12) + gain_db(FX_COMP, 1000, 0.12), hi = 20 * log10(0.75) + gain_db(FX_COMP, 1000, 0.75);
    CHECK(hi - lo > 4.5 && hi - lo < 7, "compressor 3:1: 15.9 dB in -> %.1f dB out", hi - lo);
    double slo = 20 * log10(0.06) + gain_db(FX_COMP | FX_STRONG, 1000, 0.06), shi = 20 * log10(0.75) + gain_db(FX_COMP | FX_STRONG, 1000, 0.75);
    CHECK(shi - slo > 2.5 && shi - slo < 5.5, "compressor 6:1: 21.9 dB in -> %.1f dB out", shi - slo);
    CHECK(gain_db(FX_COMP, 1000, 0.01) > 5.5, "quiet speech gets the makeup gain (%.1f dB)", gain_db(FX_COMP, 1000, 0.01));
    CHECK(gain_db(FX_DEESS, 7000, 0.5) < -3, "de-esser reduces loud 7 kHz (%.1f dB)", gain_db(FX_DEESS, 7000, 0.5));
    CHECK(gain_db(FX_DEESS, 500, 0.5) > -0.2, "de-esser leaves 500 Hz (%.2f dB)", gain_db(FX_DEESS, 500, 0.5));
    CHECK(gain_db(0, 1000, 0.1) == 0, "chain off is bit-transparent");
    // tube compressor: every preset compresses, the drive preset adds a 2nd harmonic
    for (int pr = TUBE_OPTO_SOFT; pr < TUBE_COUNT; pr++) {
        double lo = 20 * log10(0.05) + tube_gain(pr, 1000, 0.05, NULL), hi = 20 * log10(0.7) + tube_gain(pr, 1000, 0.7, NULL);
        CHECK(hi - lo < 18, "tube preset %d: 22.9 dB in -> %.1f dB out", pr, hi - lo);
    }
    double h2 = 0; tube_gain(TUBE_DRIVE, 1000, 0.5, &h2);
    CHECK(h2 > -40 && h2 < -10, "valve drive: 2nd harmonic at %.1f dB", h2);
    double h2c = 0; tube_gain(TUBE_OPTO_SOFT, 1000, 0.05, &h2c);
    CHECK(h2c < -45, "opto soft stays clean on quiet speech (2nd harmonic %.1f dB)", h2c);
    { tube_comp t; tube_init(&t, 48000); int ok = 1; for (int i = 0; i < 1000; i++) { float x = (float)sin(i * 0.1); if (tube_run(&t, TUBE_OFF, x) != x) ok = 0; }
      CHECK(ok, "tube off is bit-transparent"); }
    // hand-tunable chain: presets reproduce the fixed chain, defaults are transparent, the file round-trips
    {
        const unsigned bits[] = { FX_HPF | FX_DEESS, FX_HPF | FX_PRESENCE | FX_DEESS | FX_COMP,
                                  FX_HPF | FX_WARM | FX_PRESENCE | FX_AIR | FX_DEESS | FX_COMP,
                                  FX_HPF | FX_WARM | FX_PRESENCE | FX_AIR | FX_DEESS | FX_COMP | FX_STRONG };
        for (int pr = CHAIN_PRESET_NATURAL; pr <= CHAIN_PRESET_RADIO; pr++) {
            chain_params p; chain_defaults(&p); chain_apply_preset(&p, pr);
            chain_coefs c; chain_design(&c, &p, 48000); chain_state st = {0}; chain_reset(&st, 48000);
            fx_chain old; fx_init(&old, 48000);
            double maxd = 0;
            for (int i = 0; i < 48000; i++) {
                float x = (float)(0.3 * sin(2 * M_PI * 220 * i / 48000.0) + 0.2 * sin(2 * M_PI * 6500 * i / 48000.0) + 0.1 * sin(2 * M_PI * 40 * i / 48000.0));
                double d = fabs((double)chain_run(&c, &st, x) - fx_run(&old, bits[pr - 1], x)); if (d > maxd) maxd = d;
            }
            CHECK(maxd < 1e-4 && chain_which_preset(&p) == pr, "chain preset %d matches the fixed chain (max diff %.2g)", pr, maxd);
        }
        chain_params p; chain_defaults(&p);
        chain_coefs c; chain_design(&c, &p, 48000); chain_state st = {0}; chain_reset(&st, 48000);
        int same = 1; for (int i = 0; i < 1000; i++) { float x = (float)sin(i * 0.05); if (chain_run(&c, &st, x) != x) same = 0; }
        CHECK(same && !c.active, "default chain is off and bit-transparent");
        chain_file f; memset(&f, 0, sizeof f);
        chain_params *v = chain_find(&f, "voice", true); chain_apply_preset(v, CHAIN_PRESET_PODCAST); v->tube_model = TUBE_MU_WARM; v->gate_on = 1; v->eq_hz[2] = 2222;
        chain_params *a = chain_find(&f, "com.spotify.client", true); a->eq_on[0] = 1; a->eq_db[0] = -6; a->out_db = -3;
        char txt[8192]; chain_write(&f, txt, sizeof txt);
        chain_file g; chain_parse(&g, txt);
        CHECK(g.n == 2 && !memcmp(&g.e[0].p, v, sizeof *v) && !memcmp(&g.e[1].p, a, sizeof *a) && !strcmp(g.e[1].name, "com.spotify.client"),
              "chains.conf writes and reads back (%d sections)", g.n);
        chain_set(&p, "comp.ratio", 99); CHECK(p.comp_ratio == 20, "values are clamped to their range");
    }
    // ---- time effects
    {   const double R = 48000;
        chain_params p; chain_defaults(&p); chain_set(&p, "delay.on", 1); chain_set(&p, "delay.ms", 250); chain_set(&p, "delay.fb", 0.5f); chain_set(&p, "delay.mix", 0.5f); chain_set(&p, "delay.tone", 20000);
        chain_coefs c; chain_design(&c, &p, R); chain_state st = {0}; chain_reset(&st, R);
        int at = -1; float pk = 0;
        for (int i = 0; i < 24000; i++) { float y = chain_run(&c, &st, i == 0 ? 1.0f : 0.0f); if (i > 10 && fabsf(y) > pk) { pk = fabsf(y); at = i; } }
        CHECK(at == 12000 && pk > 0.45f, "delay: first echo at sample %d (want 12000), level %.2f", at, pk);
        chain_free(&st);
    }
    {   const double R = 48000;
        chain_params p; chain_defaults(&p); chain_set(&p, "reverb.on", 1); chain_set(&p, "reverb.mix", 1);
        chain_coefs c; chain_design(&c, &p, R); chain_state st = {0}; chain_reset(&st, R);
        double e1 = 0, e2 = 0;
        for (int i = 0; i < (int)(3 * R); i++) {
            float y = chain_run(&c, &st, i < 480 ? 0.5f * sinf(i * 0.3f) : 0);
            if (i > R * 0.1 && i < R * 0.3) e1 += y * y;
            if (i > R * 2.7) e2 += y * y;
        }
        CHECK(e1 > 1e-4 && e2 < e1 * 0.01, "reverb: tail present (%.2g) and decays (%.2g)", e1, e2);
        chain_free(&st);
    }
    for (int st_ = -5; st_ <= 7; st_ += 12) {
        const double R = 48000;
        chain_params p; chain_defaults(&p); chain_set(&p, "pitch.on", 1); chain_set(&p, "pitch.st", (float)st_);
        chain_coefs c; chain_design(&c, &p, R); chain_state st = {0}; chain_reset(&st, R);
        // estimate the output frequency by Goertzel peak search around the expected value
        enum { N = 48000 }; static float y[N];
        for (int i = 0; i < N; i++) y[i] = chain_run(&c, &st, sinf(2 * (float)M_PI * 300 * i / (float)R));
        double want = 300 * pow(2, st_ / 12.0), best = 0, bestf = 0;
        for (double f = 100; f < 900; f += 1) {
            double w = 2 * M_PI * f / R, s1 = 0, s2 = 0;
            for (int i = 4800; i < N; i++) { double s0 = y[i] + 2 * cos(w) * s1 - s2; s2 = s1; s1 = s0; }
            double pw = s1 * s1 + s2 * s2 - 2 * cos(w) * s1 * s2;
            if (pw > best) { best = pw; bestf = f; }
        }
        CHECK(fabs(bestf - want) < 4, "pitch %+d semitones: 300 Hz -> %.0f Hz (want %.0f)", st_, bestf, want);
        chain_free(&st);
    }
    {   const double R = 48000;
        chain_params p; chain_defaults(&p);
        const char *on[] = {"pitch.on", "lofi.on", "chorus.on", "delay.on", "reverb.on", "comp.on", "tube.model"};
        for (int i = 0; i < 7; i++) chain_set(&p, on[i], i == 6 ? 3 : 1);
        chain_set(&p, "chorus.fb", 0.9f); chain_set(&p, "delay.fb", 0.95f); chain_set(&p, "reverb.size", 1);
        chain_coefs c; chain_design(&c, &p, R); chain_state st = {0}; chain_reset_side(&st, R, 1);
        float mx = 0; bool fin = true;
        for (int i = 0; i < (int)(10 * R); i++) { float y = chain_run(&c, &st, 0.9f * sinf(i * 0.05f) * (i % 9600 < 4800)); if (!isfinite(y)) fin = false; if (fabsf(y) > mx) mx = fabsf(y); }
        CHECK(fin && mx < 8, "all effects at maximum feedback: finite and bounded (peak %.2f)", mx);
        chain_params q; chain_defaults(&q); chain_set(&q, "delay.on", 1); chain_set(&q, "reverb.on", 1);
        int pr = chain_which_preset(&q); chain_apply_preset(&q, CHAIN_PRESET_STREAM);
        CHECK(pr == CHAIN_PRESET_OFF && q.dly_on == 1 && q.rev_on == 1, "presets keep the time effects as they are");
        chain_free(&st);
    }
    {   chain_file f = {0}, g = {0}; static char txt[65536];
        chain_entry *e = chain_entry_find(&f, "com.spotify.client", true);
        e->plug[e->nplug++] = (chain_plug){0x1234abcd, 0x61756678, 0x41544e31, 0x416e6f62, 1};
        e->plug[e->nplug++] = (chain_plug){0x00000007, 0x61756678, 0x4c414c41, 0x416e6f62, 0};
        chain_write(&f, txt, sizeof txt); chain_parse(&g, txt);
        chain_entry *h = chain_entry_find(&g, "com.spotify.client", false);
        CHECK(h && h->nplug == 2 && h->plug[0].id == 0x1234abcd && h->plug[1].sub == 0x4c414c41 && h->plug[1].on == 0 && chain_plug_sig(h) == chain_plug_sig(e),
              "plugin lists write and read back");
    }
    {   chain_params p; chain_defaults(&p);
        p.lpf_on = 1; p.lpf_hz = 2000; p.lpf_slope = 48;
        double g4 = chain_gain_db(&p, 4000, 0.3); p.lpf_slope = 12; double g1 = chain_gain_db(&p, 4000, 0.3);
        CHECK(g4 < -40 && g1 > -13.5 && g1 < -11, "low-pass 2 kHz at 4 kHz: 48 dB/oct %.1f dB, 12 dB/oct %.1f dB", g4, g1);
        chain_defaults(&p); p.hpf_on = 1; p.hpf_hz = 200; p.hpf_slope = 48;
        double h = chain_gain_db(&p, 100, 0.3);
        CHECK(h < -22, "high-pass 200 Hz, 48 dB/oct at 100 Hz: %.1f dB", h);
        chain_defaults(&p); p.eq_on[5] = 1; p.eq_hz[5] = 1000; p.eq_db[5] = 0; p.eq_range[5] = -12; p.eq_thr[5] = -30;
        double loud = chain_gain_db(&p, 1000, 0.5), quiet = chain_gain_db(&p, 1000, 0.01), off = chain_gain_db(&p, 150, 0.5);
        CHECK(loud < -8 && fabs(quiet) < 0.3 && fabs(off) < 1.0, "dynamic band: loud 1 kHz %.1f dB, quiet %.2f dB, loud 150 Hz %.2f dB", loud, quiet, off);
        p.eq_range[5] = 6; p.eq_thr[5] = -40;
        double up = chain_gain_db(&p, 1000, 0.2);
        CHECK(up > 4 && up < 6.5, "dynamic band upward: +%.1f dB when loud", up);
        chain_defaults(&p); p.eq_on[2] = 1; p.eq_type[2] = EQ_HIGHSHELF; p.eq_hz[2] = 3000; p.eq_db[2] = -6;
        double hs = chain_gain_db(&p, 12000, 0.3), ls = chain_gain_db(&p, 200, 0.3);
        CHECK(hs < -5.5 && fabs(ls) < 0.3, "band type switch: band 3 as high shelf %.1f dB at 12 kHz, %.2f dB at 200 Hz", hs, ls);
        chain_defaults(&p); p.eq_on[3] = 1; p.eq_hz[3] = 1000; p.eq_q[3] = 2; p.eq_solo = 4;
        double in = chain_gain_db(&p, 1000, 0.1), outb = chain_gain_db(&p, 100, 0.1);
        CHECK(in > 4 && outb < -15, "solo band 4: centre %+.1f dB, 100 Hz %.1f dB", in, outb);
        chain_file f = {0}; chain_parse(&f, "[voice]\neq5.on = 1\neq5.db = -4\n");
        chain_params *v = chain_find(&f, "voice", false);
        CHECK(v && v->eq_type[4] == EQ_HIGHSHELF && v->eq_on[5] == 0, "old files: band 5 stays a high shelf, band 6 off");
    }
    printf(fails ? "\n%d fx check(s) FAILED\n" : "\nall fx checks passed\n", fails);
    return fails ? 1 : 0;
}
