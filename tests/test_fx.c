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
    {                                                                    // a narrow bell at a few Hz keeps its frequency and depth (double biquads)
        const double rates[2] = {48000, 96000}, hzs[3] = {5.33, 10, 30};
        for (int r = 0; r < 2; r++) for (int k = 0; k < 3; k++) {
            chain_bandf f; chain_band_design(&f, rates[r], EQ_BELL, hzs[k], 9.77, -12.2, 12, false, false);
            double z[CH_SEC][2] = {{0}}, pk = 0; int N = (int)(rates[r] * 20);
            for (int n = 0; n < N; n++) { float y = chain_band_run(&f, z, (float)sin(2 * M_PI * hzs[k] * n / rates[r])); if (n > N / 2 && fabs(y) > pk) pk = fabs(y); }
            CHECK(fabs(20 * log10(pk) + 12.2) < 0.3, "bell -12.2 dB Q 9.77 at %.2f Hz, %.0f kHz: %.2f dB on the audio", hzs[k], rates[r] / 1000, 20 * log10(pk));
        }
    }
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
        {   // an app's compressor starts at 0 dB makeup (switching it on must not make the app louder); the voice keeps +6
            static chain_file m; chain_parse(&m, "[voice]\ncomp.on = 1\n[app com.x]\ncomp.on = 1\n");
            CHECK(chain_find(&m, "voice", false)->comp_makeup == 6 && chain_find(&m, "com.x", false)->comp_makeup == 0, "app compressor makeup defaults to 0 dB, voice to +6");
            static char t2[4096]; static chain_file m2; chain_find(&m, "com.x", false)->comp_makeup = 6; chain_write(&m, t2, sizeof t2); chain_parse(&m2, t2);
            CHECK(chain_find(&m2, "com.x", false)->comp_makeup == 6, "an app's +6 dB makeup survives a write and read");
        }
        chain_file f = {0}; chain_parse(&f, "[voice]\neq5.on = 1\neq5.db = -4\n");
        chain_params *v = chain_find(&f, "voice", false);
        CHECK(v && v->eq_type[4] == EQ_HIGHSHELF && v->eq_on[5] == 0, "old files: band 5 stays a high shelf, band 6 off");
    }
    {   // Pro-Q 3 style bands: 24 of them, nine shapes, any slope
        chain_params p; chain_defaults(&p);
        #define ONE(b, ty, hz, db, q, sl) do { chain_defaults(&p); p.eq_on[b] = 1; p.eq_type[b] = ty; p.eq_hz[b] = hz; p.eq_db[b] = db; p.eq_q[b] = q; p.eq_slope[b] = sl; } while (0)
        ONE(23, EQ_BELL, 1000, 9, 1, 12);
        double c = chain_gain_db(&p, 1000, 0.1), far = chain_gain_db(&p, 100, 0.1);
        CHECK(fabs(c - 9) < 0.3 && fabs(far) < 0.6, "band 24 bell +9: %.2f dB at 1 kHz, %.2f at 100 Hz", c, far);
        ONE(7, EQ_BELL, 1000, -24, 1, 48);
        double c48 = chain_gain_db(&p, 1000, 0.1), o48 = chain_gain_db(&p, 2000, 0.1);
        ONE(7, EQ_BELL, 1000, -24, 1, 12);
        double o12 = chain_gain_db(&p, 2000, 0.1);
        CHECK(fabs(c48 + 24) < 0.6 && o48 > o12 + 3, "steep bell keeps its centre (%.1f dB) and narrows its skirt (%.1f vs %.1f dB an octave up)", c48, o48, o12);
        ONE(2, EQ_LOWCUT, 200, 0, 1, 6);
        double l6 = chain_gain_db(&p, 50, 0.1);
        ONE(2, EQ_LOWCUT, 200, 0, 1, 96);
        double l96 = chain_gain_db(&p, 100, 0.1), pass = chain_gain_db(&p, 2000, 0.1);
        ONE(2, EQ_LOWCUT, 200, 0, 1, EQ_BRICKWALL);
        double lbw = chain_gain_db(&p, 150, 0.1);
        CHECK(l6 < -9 && l6 > -14 && l96 < -80 && fabs(pass) < 0.3 && lbw < l96 + 60 && lbw < -30,
              "low cut: 6 dB/oct %.1f dB two octaves down, 96 dB/oct %.0f dB an octave down, passband %.2f, brickwall %.0f dB at 150 Hz", l6, l96, pass, lbw);
        ONE(2, EQ_HIGHCUT, 2000, 0, 1, 24);
        double hc = chain_gain_db(&p, 4000, 0.1), hp2 = chain_gain_db(&p, 200, 0.1);
        CHECK(hc < -20 && fabs(hp2) < 0.3, "high cut 24 dB/oct: %.1f dB an octave up, %.2f dB below", hc, hp2);
        ONE(4, EQ_NOTCH, 1000, 0, 4, 12);
        double nc = chain_gain_db(&p, 1000, 0.1), no = chain_gain_db(&p, 500, 0.1);
        CHECK(nc < -30 && fabs(no) < 1, "notch: %.0f dB at the centre, %.2f dB an octave down", nc, no);
        ONE(4, EQ_BANDPASS, 1000, 0, 1, 12);
        double bc = chain_gain_db(&p, 1000, 0.1), bo = chain_gain_db(&p, 100, 0.1);
        CHECK(fabs(bc) < 0.4 && bo < -15, "band pass: %.2f dB at the centre, %.1f dB at 100 Hz", bc, bo);
        ONE(4, EQ_TILT, 1000, 12, 0.7071f, 12);
        double tl = chain_gain_db(&p, 30, 0.1), th = chain_gain_db(&p, 15000, 0.1);
        CHECK(fabs(tl + 6) < 0.8 && fabs(th - 6) < 0.8, "tilt shelf +12: %.1f dB low, %.1f dB high", tl, th);
        ONE(4, EQ_FLATTILT, 1000, 12, 1, 12);
        double f1 = chain_gain_db(&p, 1000, 0.1), f8 = chain_gain_db(&p, 8000, 0.1), f125 = chain_gain_db(&p, 125, 0.1);
        CHECK(fabs(f1) < 0.4 && f8 > 1.5 && f125 < -1.5 && fabs((f8 - f1) - (f1 - f125)) < 1.5, "flat tilt: 0 at 1 kHz, %+.1f at 8 kHz, %+.1f at 125 Hz", f8, f125);
        ONE(4, EQ_LOWSHELF, 200, 9, 0.7071f, 48);
        double s48lo = chain_gain_db(&p, 40, 0.1), s48hi = chain_gain_db(&p, 1000, 0.1);
        CHECK(fabs(s48lo - 9) < 0.6 && fabs(s48hi) < 0.6, "48 dB/oct low shelf: %.1f dB below, %.2f dB above", s48lo, s48hi);
        ONE(4, EQ_HIGHSHELF, 2000, -6, 0.7071f, 6);
        double s6 = chain_gain_db(&p, 18000, 0.1);
        CHECK(s6 < -4 && s6 > -6.5, "6 dB/oct high shelf -6: %.1f dB at 18 kHz", s6);
        ONE(4, EQ_BELL, 1000, 20, 1, 12); p.eq_gq[4] = 1;
        double gq = chain_gain_db(&p, 1500, 0.1);
        ONE(4, EQ_BELL, 1000, 20, 1, 12);
        double nogq = chain_gain_db(&p, 1500, 0.1);
        CHECK(gq < nogq - 1, "gain-Q interaction narrows a big boost (%.1f vs %.1f dB off the centre)", gq, nogq);
        ONE(4, EQ_BELL, 1000, 12, 1, 12); p.eq_autogain = 1;
        double ag = chain_gain_db(&p, 1000, 0.1);
        CHECK(ag < 11.5, "auto gain takes some level back (%.1f dB at the boost)", ag);
        ONE(4, EQ_BELL, 1000, 10, 1, 12); p.eq_scale = 50;
        double sc = chain_gain_db(&p, 1000, 0.1);
        CHECK(fabs(sc - 5) < 0.3, "gain scale 50%%: %.2f dB", sc);
        // auto threshold: a loud steady tone gets compressed only once it rises over its own level
        ONE(4, EQ_BELL, 1000, 0, 1, 12); p.eq_range[4] = -12; p.eq_auto[4] = 1;
        double au = chain_gain_db(&p, 1000, 0.1);
        CHECK(au > -3, "auto threshold: a steady tone is left (mostly) alone, %.1f dB", au);
        p.eq_dynoff[4] = 1;
        chain_coefs cc; chain_design(&cc, &p, 48000);
        CHECK(!cc.dyn[4], "bypass dynamics: the band is static");
        // per-band stereo placement
        ONE(4, EQ_BELL, 1000, -12, 1, 12);
        double gl[EQ_PLACES], gr2[EQ_PLACES];
        for (int pl = 0; pl < EQ_PLACES; pl++) {
            p.eq_place[4] = pl; chain_design(&cc, &p, 48000);
            chain_state a = {0}, b = {0}; chain_reset_side(&a, 48000, 0); chain_reset_side(&b, 48000, 1);
            double si = 0, ol = 0, orr = 0;
            for (int i = 0; i < 48000; i++) {
                float s1 = 0.1f * sinf(2 * (float)M_PI * 1000 * i / 48000.0f), l = s1, r = s1 * 0.5f;   // a partly-panned tone
                chain_run2(&cc, &a, &b, &l, &r);
                if (i >= 36000) { si += (double)s1 * s1; ol += (double)l * l; orr += (double)r * r; }
            }
            gl[pl] = 10 * log10(ol / si); gr2[pl] = 10 * log10(orr / (si * 0.25));
            chain_free(&a); chain_free(&b);
        }
        CHECK(fabs(gl[EQ_STEREO] + 12) < 0.4 && fabs(gr2[EQ_STEREO] + 12) < 0.4, "stereo band: both sides %.1f / %.1f dB", gl[EQ_STEREO], gr2[EQ_STEREO]);
        CHECK(fabs(gl[EQ_LEFT] + 12) < 0.4 && fabs(gr2[EQ_LEFT]) < 0.2, "left band: L %.1f, R %.2f dB", gl[EQ_LEFT], gr2[EQ_LEFT]);
        CHECK(fabs(gr2[EQ_RIGHT] + 12) < 0.4 && fabs(gl[EQ_RIGHT]) < 0.2, "right band: R %.1f, L %.2f dB", gr2[EQ_RIGHT], gl[EQ_RIGHT]);
        {                                                                // output pan, left / right and mid / side (Pro-Q 3)
            chain_params q; chain_defaults(&q); chain_coefs qc;
            float res[3][2];
            const float pans[3][2] = {{0.5f, 0}, {0.5f, 1}, {-1, 1}};   // L/R +0.5; M/S +0.5 (less mid); M/S -1 (no side)
            for (int k = 0; k < 3; k++) {
                q.out_pan = pans[k][0]; q.out_panms = pans[k][1]; chain_design(&qc, &q, 48000);
                chain_state a = {0}, b = {0}; chain_reset_side(&a, 48000, 0); chain_reset_side(&b, 48000, 1);
                float l = 0.4f, r = 0.2f; chain_run2(&qc, &a, &b, &l, &r); res[k][0] = l; res[k][1] = r;
                chain_free(&a); chain_free(&b);
            }
            CHECK(fabsf(res[0][0] - 0.2f) < 1e-4f && fabsf(res[0][1] - 0.2f) < 1e-4f, "pan L/R +0.5: left halved (%.2f / %.2f)", res[0][0], res[0][1]);
            CHECK(fabsf(res[1][0] - 0.25f) < 1e-4f && fabsf(res[1][1] - 0.05f) < 1e-4f, "pan M/S +0.5: mid halved, side kept (%.2f / %.2f)", res[1][0], res[1][1]);
            CHECK(fabsf(res[2][0] - 0.3f) < 1e-4f && fabsf(res[2][1] - 0.3f) < 1e-4f, "pan M/S -1: mono (%.2f / %.2f)", res[2][0], res[2][1]);
        }
        CHECK(gl[EQ_MID] < -6 && gr2[EQ_MID] > gl[EQ_MID] - 20, "mid band cuts the shared part (L %.1f, R %.1f dB)", gl[EQ_MID], gr2[EQ_MID]);
        CHECK(gl[EQ_SIDE] > -3 && gl[EQ_SIDE] < -0.2, "side band touches only the difference (L %.1f dB)", gl[EQ_SIDE]);
        // files: bands past 6 and new keys round-trip
        chain_file f = {0}; chain_parse(&f, "[voice]\neq17.on = 1\neq17.type = 5\neq17.slope = 48\neq17.place = 3\neq17.db = -27\nhpf.slope = 144\n");
        chain_params *v = chain_find(&f, "voice", false);
        CHECK(v && v->eq_on[16] == 1 && v->eq_type[16] == EQ_NOTCH && v->eq_slope[16] == 48 && v->eq_place[16] == EQ_MID && v->eq_db[16] == -27 && v->hpf_slope == EQ_BRICKWALL,
              "new keys: band 17 notch 48 dB/oct mid, -27 dB, brickwall high-pass");
        static char out[1 << 16]; chain_write(&f, out, sizeof out);
        CHECK(strstr(out, "eq17.place = 3") && !strstr(out, "eq18."), "written back: only what differs");
        // the old 12/24/48 cut slopes are still exactly Butterworth
        chain_defaults(&p); p.hpf_on = 1; p.hpf_hz = 100; p.hpf_slope = 24;
        double h24 = chain_gain_db(&p, 100, 0.1);
        CHECK(fabs(h24 + 3) < 0.3, "24 dB/oct high-pass: -3 dB at the corner (%.2f)", h24);
        // no NaN or blow-up when every band is on at extremes
        chain_defaults(&p);
        for (int b = 0; b < CHAIN_BANDS; b++) { p.eq_on[b] = 1; p.eq_type[b] = b % EQ_TYPES; p.eq_hz[b] = 10 * powf(3000, b / 23.0f); p.eq_db[b] = (b % 2 ? 30 : -30); p.eq_q[b] = b % 3 ? 40 : 0.025f; p.eq_slope[b] = b % 2 ? 96 : 6; p.eq_range[b] = b % 4 ? 0 : -30; }
        chain_design(&cc, &p, 44100);
        chain_state a = {0}; chain_reset(&a, 44100); bool fin = true;
        for (int i = 0; i < 44100; i++) { float y = chain_run(&cc, &a, 0.5f * sinf(i * 0.013f * (1 + i / 20000.0f))); if (!isfinite(y)) fin = false; }
        chain_free(&a);
        CHECK(fin, "24 bands at extreme settings stay finite");
        ONE(4, EQ_BELL, 1000, 9, 1, 12); p.eq_act[4] = 0;
        double by = chain_gain_db(&p, 1000, 0.1);
        CHECK(fabs(by) < 0.01, "bypassed band (act 0) does nothing: %.3f dB", by);
        // Natural: analog-matched bells and shelves, no cramping toward Nyquist
        ONE(4, EQ_BELL, 15000, 12, 1, 12);
        double dig = chain_gain_db(&p, 20000, 0.1);
        p.eq_natural = 1;
        double nat = chain_gain_db(&p, 20000, 0.1), natc = chain_gain_db(&p, 15000, 0.1), natl = chain_gain_db(&p, 1000, 0.1);
        double W = 20000 / 15000.0, A = pow(10, 12 / 40.0), an = 10 * log10((pow(1 - W * W, 2) + pow(W * A, 2)) / (pow(1 - W * W, 2) + pow(W / A, 2)));
        CHECK(fabs(nat - an) < 1.0 && fabs(dig - an) > 3 && fabs(natc - 12) < 0.4 && fabs(natl) < 0.3,
              "natural bell at 15 kHz: %.1f dB at 20 kHz (analog %.1f, plain %.1f), centre %.1f, 1 kHz %.2f", nat, an, dig, natc, natl);
        ONE(4, EQ_HIGHSHELF, 8000, 6, 0.7071f, 12); p.eq_natural = 1;
        double nh = chain_gain_db(&p, 22000, 0.1), nl = chain_gain_db(&p, 300, 0.1);
        CHECK(fabs(nh - 6) < 0.8 && fabs(nl) < 0.3, "natural high shelf: %.1f dB near Nyquist, %.2f dB low", nh, nl);
        ONE(4, EQ_LOWSHELF, 200, -9, 0.7071f, 12); p.eq_natural = 1;
        double ll = chain_gain_db(&p, 30, 0.1), lh = chain_gain_db(&p, 5000, 0.1);
        CHECK(fabs(ll + 9) < 0.5 && fabs(lh) < 0.3, "natural low shelf: %.1f dB low, %.2f dB high", ll, lh);
    }
    {   // processing order: the stages run in ord[], a bad order falls back to the default
        chain_params p; chain_defaults(&p); p.tube_model = 2; p.tube_drive = 12; p.lofi_on = 1; p.lofi_bits = 4;
        chain_params pt = p, pl = p; pt.lofi_on = 0; pl.tube_model = 0;              // each stage alone
        chain_coefs c, ct, cl; chain_design(&ct, &pt, 48000); chain_design(&cl, &pl, 48000);
        chain_state s = {0}, st = {0}, sl = {0}; chain_reset(&st, 48000); chain_reset(&sl, 48000);
        int8_t ord[CHAIN_STAGES]; for (int i = 0; i < CHAIN_STAGES; i++) ord[i] = (int8_t)i;
        ord[ST_TUBE] = ST_LOFI; ord[ST_LOFI] = ST_TUBE;                             // lo-fi before tube
        for (int i = 0; i < CHAIN_STAGES; i++) p.ord[i] = ord[i];
        chain_design(&c, &p, 48000); chain_reset(&s, 48000);
        double dmax = 0, ddef = 0; chain_params pd = p; for (int i = 0; i < CHAIN_STAGES; i++) pd.ord[i] = i;
        chain_coefs cd; chain_design(&cd, &pd, 48000); chain_state sd = {0}; chain_reset(&sd, 48000);
        for (int i = 0; i < 4800; i++) {
            float x = 0.6f * sinf(i * 0.02f);
            float y = chain_run(&c, &s, x), m = chain_run(&ct, &st, chain_run(&cl, &sl, x)), yd = chain_run(&cd, &sd, x);
            dmax = fmax(dmax, fabs((double)y - m)); ddef = fmax(ddef, fabs((double)y - yd));
        }
        CHECK(dmax < 1e-6 && ddef > 1e-3, "order: lo-fi moved before the tube runs first (%.2g from lo-fi then tube, %.3f from the default order)", dmax, ddef);
        p.ord[0] = p.ord[1] = 3; chain_design(&c, &p, 48000);
        int def = 1; for (int i = 0; i < CHAIN_STAGES; i++) if (c.ord[i] != i) def = 0;
        CHECK(def, "order: a broken order in the file falls back to the default");
        chain_free(&s); chain_free(&st); chain_free(&sl); chain_free(&sd);
    }
    printf(fails ? "\n%d fx check(s) FAILED\n" : "\nall fx checks passed\n", fails);
    return fails ? 1 : 0;
}
