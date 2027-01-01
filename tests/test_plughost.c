// Hosting check: Apple's AUDelay (present on every Mac) through plughost, mono and stereo.
#include "../bridge/plughost.h"
#include "../bridge/meters.h"
#include <math.h>
#include <stdarg.h>
#include <stdio.h>
#include <string.h>
#include <unistd.h>
#include <stdlib.h>
#include <AudioToolbox/AudioToolbox.h>

void logf_ext(const char *fmt, ...) { va_list a; va_start(a, fmt); vprintf(fmt, a); va_end(a); printf("\n"); }

static int fails;
#define CHECK(c, msg) do { if (c) printf("PASS  %s\n", msg); else { printf("FAIL  %s\n", msg); fails++; } } while (0)

static int first_echo(float *x, int n, int from) { for (int i = from; i < n; i++) if (fabsf(x[i]) > 0.05f) return i; return -1; }

int main(void) {
    char home[] = "/tmp/mona-test-XXXXXX";               // never the real ~/.config/mona (the bridge's meters file)
    if (!mkdtemp(home)) return 1;
    setenv("HOME", home, 1);
    chain_entry e; memset(&e, 0, sizeof e); strcpy(e.name, "voice");
    e.plug[e.nplug++] = (chain_plug){0xfeed0001, 'aufx', 'dely', 'appl', 1, CHAIN_STAGES};
    static float buf[2][96000];
    for (int nch = 1; nch <= 2; nch++) {
        ph_holder h; memset(&h, 0, sizeof h);
        ph_update(&h, &e, 48000, nch);
        memset(buf, 0, sizeof buf);
        buf[0][0] = buf[1][0] = 1;
        float *io[2] = {buf[0], buf[1]};
        for (int off = 0; off < 96000; off += 480) { float *p[2] = {io[0] + off, io[1] + off}; ph_process(&h, p, nch, 480); }
        int echo = first_echo(buf[0], 96000, 100);   // AUDelay default: 1 s
        char m[96]; snprintf(m, sizeof m, "AUDelay echo through the host (%d ch), at sample %d", nch, echo);
        CHECK(echo > 1000, m);
        e.plug[0].on = 0; ph_update(&h, &e, 48000, nch);   // switch off in place: passes through untouched
        memset(buf, 0, sizeof buf); buf[0][0] = 1;
        for (int off = 0; off < 96000; off += 480) { float *p[2] = {io[0] + off, io[1] + off}; ph_process(&h, p, nch, 480); }
        CHECK(buf[0][0] == 1 && first_echo(buf[0], 96000, 1) < 0, "switched-off plugin passes the signal through");
        e.plug[0].on = 1;
        ph_release(&h);
    }
    {   // a parameter moved in the editor reaches the playing instance: AUDelay wet/dry (param 0) -> 0 % = no echo
        mm_open_writer();
        ph_holder h; memset(&h, 0, sizeof h);
        ph_update(&h, &e, 48000, 1);
        ph_tick();                                  // first tick only notes where the ring is
        mm_send_param(0xfeed0001, 0, kAudioUnitScope_Global, 0, 0.0f);
        ph_tick();
        memset(buf, 0, sizeof buf); buf[0][0] = 1;
        float *io[2] = {buf[0], buf[1]};
        for (int off = 0; off < 96000; off += 480) { float *p[2] = {io[0] + off, io[1] + off}; ph_process(&h, p, 1, 480); }
        CHECK(first_echo(buf[0], 96000, 1) < 0, "parameter command from the editor applied (wet 0 %: no echo)");
        ph_release(&h);
    }
    if (getenv("PH_EXTRA")) {                       // optional: any installed plugin, "type sub manu"
        unsigned t, su, ma; sscanf(getenv("PH_EXTRA"), "%x %x %x", &t, &su, &ma);
        chain_entry x; memset(&x, 0, sizeof x); strcpy(x.name, "extra");
        x.plug[x.nplug++] = (chain_plug){0xfeed0003, t, su, ma, 1, CHAIN_STAGES};
        ph_holder h; memset(&h, 0, sizeof h); ph_update(&h, &x, 48000, 2);
        float maxv = 0; int bad = 0;
        for (int off = 0; off < 96000; off += 480) {
            for (int i = 0; i < 480; i++) buf[0][off + i] = buf[1][off + i] = 0.3f * sinf(2 * 3.14159265f * 440 * (off + i) / 48000.0f);
            float *p[2] = {buf[0] + off, buf[1] + off}; ph_process(&h, p, 2, 480);
        }
        for (int i = 0; i < 96000; i++) { if (!isfinite(buf[0][i])) bad++; else if (fabsf(buf[0][i]) > maxv) maxv = fabsf(buf[0][i]); }
        printf("extra plugin: peak %.3f, non-finite %d\n", maxv, bad);
        CHECK(!bad && maxv > 0.01f, "installed third-party plugin renders");
        ph_release(&h); ph_tick();
    }
    {   // a plugin's place in the chain: at the end (as it always was) and before everything
        chain_params p; chain_defaults(&p); p.tube_model = 2; p.tube_drive = 18;   // a nonlinear stage: the order is heard
        chain_coefs c; chain_design(&c, &p, 48000);
        static float ref[96000], got[96000];
        for (int at = CHAIN_STAGES; at >= 0; at -= CHAIN_STAGES) {
            chain_entry x = e; x.plug[0].pos = at;
            ph_holder ha, hb; memset(&ha, 0, sizeof ha); memset(&hb, 0, sizeof hb);
            ph_update(&ha, &x, 48000, 1); ph_update(&hb, &x, 48000, 1);
            chain_state sa = {0}, sb = {0}; chain_reset(&sa, 48000); chain_reset(&sb, 48000);
            for (int i = 0; i < 96000; i++) ref[i] = got[i] = 0.5f * sinf(i * 0.01f) * (i < 4800);
            for (int off = 0; off < 96000; off += 480) {
                float *pa = ref + off, *io[1] = {pa};
                if (at == CHAIN_STAGES) { for (int i = 0; i < 480; i++) pa[i] = chain_run(&c, &sa, pa[i]); ph_process(&ha, io, 1, 480); }
                else { ph_process(&ha, io, 1, 480); for (int i = 0; i < 480; i++) pa[i] = chain_run(&c, &sa, pa[i]); }
                ph_chain_mono(&hb, &c, &sb, got + off, 480);
            }
            int same = !memcmp(ref, got, sizeof ref);
            char m[96]; snprintf(m, sizeof m, "plugin at place %d: chain and plugin run in that order", at);
            CHECK(same, m);
            chain_free(&sa); chain_free(&sb); ph_release(&ha); ph_release(&hb);
        }
    }
    chain_entry miss; memset(&miss, 0, sizeof miss); strcpy(miss.name, "x");
    miss.plug[miss.nplug++] = (chain_plug){0xfeed0002, 'aufx', 'zzzz', 'zzzz', 1, CHAIN_STAGES};
    ph_holder h2; memset(&h2, 0, sizeof h2); ph_update(&h2, &miss, 48000, 2);
    float a[64] = {0.5f}, b[64] = {0.25f}; float *io2[2] = {a, b}; ph_process(&h2, io2, 2, 64);
    CHECK(a[0] == 0.5f && b[0] == 0.25f, "a missing plugin is skipped, audio untouched");
    ph_release(&h2);
    printf(fails ? "\n%d plughost check(s) FAILED\n" : "all plughost checks passed\n", fails);
    return fails != 0;
}
