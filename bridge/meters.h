// meters.h - live levels shared from the bridge (writer) to the UI (reader) through a
// small memory-mapped file, ~/.config/mona/meters.bin. The bridge writes from its IOProcs
// (plain stores, no locks); the UI polls at screen rate. Values are visual only, so torn
// reads are harmless.
#pragma once
#include <stdatomic.h>
#include <stdbool.h>
#include <stdint.h>

#define MM_MAGIC   0x414e4f4du      // "MONA"
#define MM_VERSION 5
#define MM_RING    8192             // processed voice, for the spectrum
#define MM_ENTRIES 28               // 12 app mixes + 16 routes

typedef struct {
    char bundle[128];
    float pk;                       // processed, linear, decaying peak
    float comp_gr, tube_gr;         // dB
    float eq_dyn[6];                // dynamic EQ gain change per band, dB
    uint64_t t;                     // last write, ns (CLOCK_UPTIME_RAW)
} mm_entry;

// Plugin parameter changes from the UI's editor instance to the bridge's playing instance.
#define MM_CMDS 512
typedef struct { uint32_t id, param, scope, element; float value; uint32_t pad; } mm_cmd;

typedef struct {
    uint32_t magic, version, size, pad;
    uint64_t t;                     // last voice block, ns
    float rate;                     // voice rate
    float in_pk, in_rms;            // voice before the chain, linear, smoothed
    float out_pk, out_rms;          // voice after the chain
    float comp_in;                  // compressor detector, dBFS
    float comp_gr, tube_gr, ds_gr;  // dB
    float gate;                     // gate gain 0..1
    float eq_dyn[6];                // voice dynamic EQ gain change per band, dB
    _Atomic uint32_t ring_w;
    float ring[MM_RING];            // after the chain
    float ring_pre[MM_RING];        // before it (same write index), for the analyser's "pre" view
    mm_entry e[MM_ENTRIES];
    _Atomic uint32_t cmd_w;         // written by the UI
    mm_cmd cmd[MM_CMDS];
    _Atomic uint64_t ui_live;       // written by the open settings window every frame, ns: keeps the mic running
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

// Smoothing for one block of n frames: decaying peak and a 300 ms mean square.
static inline void mm_peak(float *slot, float blockPeak, uint32_t n, float rate) {
    float d = 1.0f - (float)n / (0.3f * rate); if (d < 0) d = 0;
    float v = *slot * d; *slot = blockPeak > v ? blockPeak : v;
}
static inline void mm_ms(float *slot, float blockMs, uint32_t n, float rate) {
    float a = (float)n / (0.3f * rate); if (a > 1) a = 1;
    *slot += a * (blockMs - *slot);
}
