// Per-app sound for the bridge (apps.m). Everything except mona_apps_mix runs on the
// engine thread; mona_apps_mix is real-time safe and called from the Feed IOProc.
#pragma once
#include <stdbool.h>
#include <stdint.h>
#include "chain.h"

// Keep one capture per entry of `spec` ("bundle,dest,gainDb;..." with dest m = Mona Mono,
// s = Mona Stereo, ms = both) for the apps that run, while `want`. Rebuilds an entry when
// it changes, when the app's processes change or when dstRate changes.
void mona_apps_update(const char *spec, double dstRate, bool want);
void mona_apps_stop(void);
// Adds n frames (n <= 512) of the apps at dstRate into mono[n] and interleaved lr[2n].
bool mona_apps_mix(float *mono, float *lr, uint32_t n);

// Apply "bundle=outputUID;..." routes for the apps that are running.
void mona_routes_update(const char *routes);
const char *mona_routes_effective(const char *routes);   // routes plus the volume routes (diagnostics; no taps)
void mona_routes_stop(void);
// Hand-tuned processing (chains.conf) for the apps; redesigns running chains.
void mona_apps_set_chains(const chain_file *f);
// IOProc cycles and input peak of all routes since the last call (diagnostics).
void mona_routes_stats(uint32_t *calls, float *peak);
// Listening taps for the sidebar levels (meters.h, MM_PEEKS): follow the window's list, once a second.
void mona_peeks_update(void);
void mona_peeks_stop(void);
