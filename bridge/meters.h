// meters.h - live levels shared from the bridge (writer) to the UI (reader) through a
// small memory-mapped file, ~/.config/mona/meters.bin. The bridge writes from its IOProcs
// (plain stores, no locks); the UI polls at screen rate. Values are visual only, so torn
// reads are harmless.
#pragma once
#include <stdatomic.h>
#include <stdbool.h>
#include <stdint.h>
#include <string.h>

#define MM_MAGIC   0x414e4f4du      // "MONA"
#define MM_VERSION 10
#define MM_BANDS   24               // = CHAIN_BANDS
#define MM_RING    8192             // processed voice, for the spectrum
#define MM_ENTRIES 28               // 12 app mixes + 16 routes

typedef struct {
    char bundle[128];
    float pk;                       // processed, linear, decaying peak
    float comp_gr, tube_gr;         // dB
    float eq_dyn[MM_BANDS];         // dynamic EQ gain change per band, dB
    float eq_lvl[MM_BANDS];         // dynamic EQ detector per band, dBFS (-120 = not dynamic)
    uint64_t t;                     // last write, ns (CLOCK_UPTIME_RAW)
} mm_entry;

// Plugin parameter changes from the UI's editor instance to the bridge's playing instance.
#define MM_CMDS 512
typedef struct { uint32_t id, param, scope, element; float value; uint32_t pad; } mm_cmd;

// A spectrum tap: the UI names an app (bundle), the bridge copies that app's sound before and after its
// chain (mono) here. Slot 0 feeds an app page's own analyser, slot 1 the external spectrum.
#define MM_TAPS 2
typedef struct {
    char bundle[128];               // written by the UI; "" = off
    float rate;
    _Atomic uint32_t w;
    uint64_t t;                     // last write, ns
    float ring[MM_RING], pre[MM_RING];
} mm_tap;

// Listening only: the open settings window names apps that play but have no tap of their own (no effects,
// volume 100 %, not in the mic), the bridge taps each without muting or changing it and writes its level here,
// so the sidebar shows every playing app's level. Dropped when the window closes or the app stops.
#define MM_PEEKS 12
typedef struct {
    char bundle[128];               // written by the bridge: whose level this is
    float pk;                       // linear, decaying peak
    float rate;
    uint64_t t;                     // last write, ns
} mm_peek;

typedef struct {
    uint32_t magic, version, size, pad;
    uint64_t t;                     // last voice block, ns
    float rate;                     // voice rate
    float in_pk, in_rms;            // voice before the chain, linear, smoothed
    float out_pk, out_rms;          // voice after the chain
    float comp_in;                  // compressor detector, dBFS
    float comp_gr, tube_gr, ds_gr;  // dB
    float gate;                     // gate gain 0..1
    float eq_dyn[MM_BANDS];         // voice dynamic EQ gain change per band, dB
    float eq_lvl[MM_BANDS];         // voice dynamic EQ detector per band, dBFS (-120 = not dynamic)
    _Atomic uint32_t ring_w;
    float ring[MM_RING];            // after the chain
    float ring_pre[MM_RING];        // before it (same write index), for the analyser's "pre" view
    mm_entry e[MM_ENTRIES];
    _Atomic uint32_t cmd_w;         // written by the UI
    mm_cmd cmd[MM_CMDS];
    _Atomic uint64_t ui_live;       // written by the open settings window every frame, ns: keeps the mic running
    mm_tap tap[MM_TAPS];
    char peek_want[MM_PEEKS][128];  // written by the UI: apps to listen to ("" = free)
    mm_peek peek[MM_PEEKS];         // written by the bridge
    float mix_pk, mix_rate;         // what Mona's microphone sends: the voice plus the apps sent to it, linear peak
    uint64_t mix_t;                 // last write, ns
    // The interface's own digital return of its output (E2x2: "Loopback 3"/"Loopback 4" set to Playback 1/2 in its
    // control panel): what really plays, bit for bit, to check Mona's meters against. card_t = 0: no such channels.
    float card_pk;
    uint64_t card_t;
} mona_meters;

// Writer (bridge): creates the file. Reader (UI): read-only map, NULL until the bridge made it.
mona_meters *mm_open_writer(void);
const mona_meters *mm_open_reader(void);
mona_meters *mm_open_ui(void);      // read-write mapping for the UI (parameter commands); NULL until the bridge made it
void mm_send_param(uint32_t id, uint32_t param, uint32_t scope, uint32_t element, float value);
uint64_t mm_now(void);
void mm_ui_alive(void);             // UI: "a window is showing live levels" (the bridge runs the mic for ~3 s after)
static inline bool mm_ui_wants(const mona_meters *mm) { return mm && mm->ui_live && mm_now() - mm->ui_live < 3000000000ull; }

extern mona_meters *gMM;            // the bridge's mapping (NULL in the UI)

// Bridge: copy one block of an app into the taps that ask for it. post = false writes the "before" ring
// at the current index; post = true writes the "after" ring and moves the index on (call pre first).
static inline void mm_tap_feed(mona_meters *mm, const char *bundle, const float *l, const float *r, uint32_t n, uint32_t stride, float rate, bool post) {
    if (!mm || !n) return;
    for (int k = 0; k < MM_TAPS; k++) {
        mm_tap *t = &mm->tap[k];
        if (!t->bundle[0] || strncmp(t->bundle, bundle, sizeof t->bundle)) continue;
        uint32_t w = atomic_load_explicit(&t->w, memory_order_relaxed);
        float *dst = post ? t->ring : t->pre;
        for (uint32_t i = 0; i < n; i++) dst[(w + i) % MM_RING] = r ? 0.5f * (l[i * stride] + r[i * stride]) : l[i * stride];
        if (post) { t->rate = rate; t->t = mm_now(); atomic_store_explicit(&t->w, w + n, memory_order_release); }
    }
}

// Smoothing for one block of n frames: decaying peak and a 300 ms mean square.
static inline void mm_peak(float *slot, float blockPeak, uint32_t n, float rate) {
    float d = 1.0f - (float)n / (0.3f * rate); if (d < 0) d = 0;
    float v = *slot * d; *slot = blockPeak > v ? blockPeak : v;
}
static inline void mm_ms(float *slot, float blockMs, uint32_t n, float rate) {
    float a = (float)n / (0.3f * rate); if (a > 1) a = 1;
    *slot += a * (blockMs - *slot);
}
