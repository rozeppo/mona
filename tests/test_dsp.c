// Simulates the bridge for 60 s of audio: a source clock that drifts against
// the virtual device clock, different block sizes and rates. Passes when there
// are no underruns/resyncs after settling and no discontinuities (clicks).
#include "../bridge/dsp.h"
#include <stdio.h>

static int run(double fs, double fo, double drift_ppm, unsigned bs, unsigned bo, double seconds) {
    cm_ring q; cm_ring_init(&q, 32768);
    cm_resampler rs;
    double target = 1.5 * (bs + bo * fs / fo) + 0.002 * fs;
    cm_rs_init(&rs, fs, fo, target);
    const double f0 = 440.0, amp = 0.5;
    double fsReal = fs * (1.0 + drift_ppm * 1e-6);      // true source clock
    double tp = 0, tc = 0, phase = 0;
    float buf[4096];
    float prev = 0; double maxJump = 0; int settled = 0;
    unsigned overruns = 0;
    unsigned under0 = 0, reset0 = 0;
    while (tc < seconds) {
        if (tp <= tc) {                                  // producer block
            for (unsigned i = 0; i < bs; i++) { buf[i] = (float)(amp * sin(phase)); phase += 2 * M_PI * f0 / fs; }
            if (cm_ring_write(&q, buf, bs) < bs) overruns++;
            tp += bs / fsReal;
        } else {                                         // consumer block
            cm_rs_pull(&rs, &q, buf, bo);
            if (!settled && tc > 5.0) { settled = 1; under0 = rs.underruns; reset0 = rs.resets; }
            for (unsigned i = 0; i < bo; i++) {
                if (settled) { double j = fabs(buf[i] - prev); if (j > maxJump) maxJump = j; }
                prev = buf[i];
            }
            tc += bo / fo;
        }
    }
    // Largest legit step of the resampled sine at the output rate:
    double legit = amp * 2 * M_PI * f0 / fo;
    unsigned under = rs.underruns - under0, resets = rs.resets - reset0;
    double fill_ms = cm_ring_avail(&q) * 1000.0 / fs;
    int ok = under == 0 && resets == 0 && maxJump < legit * 1.05;
    printf("%s  %5.0f -> %5.0f Hz  drift %+5.0f ppm  blocks %u/%u : underruns %u resyncs %u overruns %u "
           "max step %.4f (sine %.4f) fill %.1f ms (target %.1f) corr %+.0f ppm\n",
           ok ? "PASS" : "FAIL", fs, fo, drift_ppm, bs, bo, under, resets, overruns, maxJump, legit,
           fill_ms, target * 1000 / fs, rs.corr * 1e6);
    cm_ring_free(&q);
    return ok ? 0 : 1;
}

int main(void) {
    int f = 0;
    f += run(48000, 48000,    0, 512, 256, 60);
    f += run(48000, 48000, +150, 512, 256, 60);
    f += run(48000, 48000, -150, 512, 256, 60);
    f += run(48000, 48000, +500, 256, 512, 60);
    f += run(44100, 48000, +100, 512, 256, 60);
    f += run(48000, 44100, -100, 480, 512, 60);
    f += run(96000, 48000,  +50, 1024, 256, 60);

    // Limiter: +20 dB on a full-scale sine must never exceed the ceiling much.
    cm_shaper s; cm_shaper_init(&s, 20.0, true, 48000);
    float mx = 0;
    for (int i = 0; i < 48000; i++) { float y = cm_shape(&s, (float)sin(i * 0.05)); if (fabsf(y) > mx) mx = fabsf(y); }
    int lok = mx <= 0.8913f + 1e-4f;
    printf("%s  limiter: +20 dB full-scale sine -> peak %.4f (ceiling 0.8913)\n", lok ? "PASS" : "FAIL", mx);
    f += !lok;
    printf(f ? "\n%d test(s) FAILED\n" : "\nall dsp tests passed\n", f);
    return f ? 1 : 0;
}
