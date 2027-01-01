// apps.m - per-app sound in the bridge process (headless: Foundation + CoreAudio only).
//  * apps into the mics: a private, unmuted tap per app; its L/R goes through rings and is
//    pulled, drift-corrected, by the Feed IOProc in main.c into Mona Mono and/or Mona Stereo;
//  * routes: per app a private tap that mutes the app while tapped, inside an aggregate
//    whose main device is the chosen output; the IOProc copies the tap to that output.
// Core Audio process taps need macOS 14.2; on older systems everything here is a no-op.
#import <Foundation/Foundation.h>
#import <CoreAudio/CoreAudio.h>
#import <CoreAudio/CATapDescription.h>
#import <CoreAudio/AudioHardwareTapping.h>
#include <stdatomic.h>
#include <unistd.h>
#include <math.h>
#include "dsp.h"
#include "chain.h"
#include "meters.h"
#include "plughost.h"
#include "apps.h"

void logf_ext(const char *fmt, ...);   // main.c

static UInt32 prop_u32(AudioObjectID o, AudioObjectPropertySelector s) {
    AudioObjectPropertyAddress a = {s, kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain};
    UInt32 v = 0, z = sizeof v;
    return AudioObjectGetPropertyData(o, &a, 0, NULL, &z, &v) ? 0 : v;
}

// Process objects whose bundle ID equals one of `ids` or starts with "<id>." (helpers).
static NSArray<NSNumber *> *process_objects(NSArray<NSString *> *ids) API_AVAILABLE(macos(14.2)) {
    NSMutableArray *out = [NSMutableArray array];
    if (!ids.count) return out;
    AudioObjectPropertyAddress a = {kAudioHardwarePropertyProcessObjectList, kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain};
    UInt32 z = 0;
    if (AudioObjectGetPropertyDataSize(kAudioObjectSystemObject, &a, 0, NULL, &z) || !z) return out;
    AudioObjectID *objs = malloc(z);
    if (!AudioObjectGetPropertyData(kAudioObjectSystemObject, &a, 0, NULL, &z, objs)) {
        pid_t me = getpid();
        for (UInt32 i = 0; i < z / sizeof *objs; i++) {
            if ((pid_t)prop_u32(objs[i], kAudioProcessPropertyPID) == me) continue;
            AudioObjectPropertyAddress ba = {kAudioProcessPropertyBundleID, kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain};
            CFStringRef cb = NULL; UInt32 bz = sizeof cb;
            if (AudioObjectGetPropertyData(objs[i], &ba, 0, NULL, &bz, &cb) || !cb) continue;
            NSString *bid = (__bridge_transfer NSString *)cb;
            for (NSString *want in ids)
                if ([bid isEqualToString:want] || [bid hasPrefix:[want stringByAppendingString:@"."]]) { [out addObject:@(objs[i])]; break; }
        }
    }
    free(objs);
    return out;
}

static NSArray<NSString *> *split(const char *s, NSString *sep) {
    NSMutableArray *out = [NSMutableArray array];
    for (NSString *p in [[NSString stringWithUTF8String:s ?: ""] componentsSeparatedByString:sep]) {
        NSString *t = [p stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
        if (t.length) [out addObject:t];
    }
    return out;
}

typedef struct { AudioObjectID tap, agg; AudioDeviceIOProcID proc; } TapRig;

static void rig_destroy(TapRig *r) {
    if (r->agg && r->proc) { AudioDeviceStop(r->agg, r->proc); AudioDeviceDestroyIOProcID(r->agg, r->proc); }
    if (r->agg) AudioHardwareDestroyAggregateDevice(r->agg);
    if (r->tap) { if (@available(macOS 14.2, *)) AudioHardwareDestroyProcessTap(r->tap); }
    memset(r, 0, sizeof *r);
}

// Tap on `objs`; aggregate with `mainUID` as clock and output (NULL = tap only).
static bool device_exists(NSString *uid) {
    AudioObjectPropertyAddress a = {kAudioHardwarePropertyTranslateUIDToDevice, kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain};
    CFStringRef u = (__bridge CFStringRef)uid; AudioObjectID d = 0; UInt32 z = sizeof d;
    return !AudioObjectGetPropertyData(kAudioObjectSystemObject, &a, sizeof u, &u, &z, &d) && d;
}

// The default output when it has more than two channels (the E2x2 shows macOS six). A stereo mixdown tap of an
// app playing there came out 6 dB below what the app really plays (measured: peek −17.5 vs the interface's −12,
// and a route at the same meter reading −6 dB in the headphones), so on such a device the tap takes the app's
// audio in the device's own format instead; channels 1 and 2 are then its stereo pair, as macOS plays stereo.
static NSString *multichannel_output_uid(void) {
    AudioObjectPropertyAddress a = {kAudioHardwarePropertyDefaultOutputDevice, kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain};
    AudioObjectID dev = 0; UInt32 z = sizeof dev;
    if (AudioObjectGetPropertyData(kAudioObjectSystemObject, &a, 0, NULL, &z, &dev) || !dev) return nil;
    AudioObjectPropertyAddress c = {kAudioDevicePropertyStreamConfiguration, kAudioObjectPropertyScopeOutput, kAudioObjectPropertyElementMain};
    if (AudioObjectGetPropertyDataSize(dev, &c, 0, NULL, &z) || z < sizeof(AudioBufferList)) return nil;
    AudioBufferList *bl = malloc(z); UInt32 ch0 = 0, nb = 0;
    if (!AudioObjectGetPropertyData(dev, &c, 0, NULL, &z, bl) && bl->mNumberBuffers) { nb = bl->mNumberBuffers; ch0 = bl->mBuffers[0].mNumberChannels; }
    free(bl);
    UInt32 st[2] = {1, 2}; z = sizeof st;
    AudioObjectPropertyAddress ps = {kAudioDevicePropertyPreferredChannelsForStereo, kAudioObjectPropertyScopeOutput, kAudioObjectPropertyElementMain};
    AudioObjectGetPropertyData(dev, &ps, 0, NULL, &z, st);
    if (ch0 <= 2 || st[0] != 1 || st[1] != 2) return nil;            // stereo devices (and odd layouts): the mixdown
    (void)nb;
    AudioObjectPropertyAddress u = {kAudioDevicePropertyDeviceUID, kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain};
    CFStringRef s = NULL; z = sizeof s;
    if (AudioObjectGetPropertyData(dev, &u, 0, NULL, &z, &s) || !s) return nil;
    NSString *r = (__bridge_transfer NSString *)s;
    return [r hasPrefix:@"Mona_"] ? nil : r;
}
static bool rig_create(TapRig *r, NSArray<NSNumber *> *objs, BOOL mute, NSString *mainUID, AudioDeviceIOProc proc, void *ctx) API_AVAILABLE(macos(14.2)) {
    memset(r, 0, sizeof *r);
    if (mainUID && !device_exists(mainUID)) return false;   // never mute an app towards a device that is not there
    NSString *mc = getenv("MONA_TAP_MIXDOWN") ? nil : multichannel_output_uid();
    CATapDescription *td = mc ? [[CATapDescription alloc] initWithProcesses:objs andDeviceUID:mc withStream:0]
                              : [[CATapDescription alloc] initStereoMixdownOfProcesses:objs];
    td.name = @"Mona"; td.privateTap = YES;
    td.muteBehavior = mute ? CATapMutedWhenTapped : CATapUnmuted;   // muted only while we read it
    if (AudioHardwareCreateProcessTap(td, &r->tap) != noErr) { r->tap = 0; return false; }
    NSMutableDictionary *d = [@{ @kAudioAggregateDeviceNameKey: @"Mona app audio",
                                 @kAudioAggregateDeviceUIDKey: [NSUUID UUID].UUIDString,
                                 @kAudioAggregateDeviceIsPrivateKey: @YES,
                                 @kAudioAggregateDeviceTapAutoStartKey: @NO,   // YES waits for the app to play and never runs while it is paused
                                 @kAudioAggregateDeviceTapListKey: @[ @{ @kAudioSubTapUIDKey: td.UUID.UUIDString,
                                                                         @kAudioSubTapDriftCompensationKey: @YES } ] } mutableCopy];
    if (mainUID) {
        d[@kAudioAggregateDeviceMainSubDeviceKey] = mainUID;
        d[@kAudioAggregateDeviceSubDeviceListKey] = @[ @{ @kAudioSubDeviceUIDKey: mainUID } ];
    }
    if (AudioHardwareCreateAggregateDevice((__bridge CFDictionaryRef)d, &r->agg) != noErr) { r->agg = 0; rig_destroy(r); return false; }
    if (AudioDeviceCreateIOProcID(r->agg, proc, ctx, &r->proc) != noErr) { r->proc = NULL; rig_destroy(r); return false; }
    if (AudioDeviceStart(r->agg, r->proc) != noErr) { rig_destroy(r); return false; }
    return true;
}

// The tap is always the last input buffer of the aggregate (device inputs come first).
static inline const AudioBuffer *tap_buffer(const AudioBufferList *in) {
    return (in && in->mNumberBuffers) ? &in->mBuffers[in->mNumberBuffers - 1] : NULL;
}

// ------------------------------------------------------------------ hand-tuned processing per app

static chain_file gCh;                 // last chains.conf the engine handed over

static const chain_entry *entry_for(const char *bundle) {
    for (int i = 0; i < gCh.n; i++) if (!strcmp(gCh.e[i].name, bundle)) return &gCh.e[i];
    return NULL;
}

// Design the chain of `bundle` for `rate` into the idle half of co[] and publish it.
static void design_chain(const char *bundle, double rate, chain_coefs co[2], _Atomic int *ci) {
    chain_params *p = NULL, d;
    for (int i = 0; i < gCh.n; i++) if (!strcmp(gCh.e[i].name, bundle)) p = &gCh.e[i].p;
    if (!p) { chain_defaults_for(&d, true); p = &d; }
    int idle = 1 - atomic_load(ci);
    chain_design(&co[idle], p, rate);
    atomic_store_explicit(ci, idle, memory_order_release);
}

// ------------------------------------------------------------------ apps into Mona Mono / Mona Stereo
//
// One tap per app, so every app has its own level and destination. The IOProc of the
// tap writes L and R into two rings; the Feed IOProc in main.c pulls both through two
// drift-correcting resamplers (fed and drained identically, so they stay in step).

#define MAX_APPS 12
typedef struct {
    TapRig rig;
    cm_ring rl, rr;
    cm_resampler sl, sr;
    _Atomic bool on;
    float gain;
    bool toMono, toStereo;
    char key[1024];          // spec entry + process objects + rate
    char bundle[256];
    double rate;             // Mona Feed rate the chain runs at
    chain_coefs co[2]; _Atomic int ci;
    chain_state st[2];       // L, R
    ph_holder plug;          // the user's Audio Unit effects
} AppSrc;
static AppSrc gA[MAX_APPS];

static OSStatus app_proc(AudioObjectID dev, const AudioTimeStamp *now, const AudioBufferList *in, const AudioTimeStamp *it,
                         AudioBufferList *out, const AudioTimeStamp *ot, void *ctx) {
    (void)dev; (void)now; (void)it; (void)out; (void)ot;
    AppSrc *a = ctx;
    const AudioBuffer *b = tap_buffer(in);
    if (!b || !b->mData || !b->mNumberChannels) return noErr;
    UInt32 nch = b->mNumberChannels, frames = b->mDataByteSize / (4 * nch);
    const float *x = b->mData;
    float l[512], r[512];
    for (UInt32 done = 0; done < frames;) {
        UInt32 n = MIN(frames - done, 512u);
        for (UInt32 i = 0; i < n; i++) {
            const float *f = x + (size_t)(done + i) * nch;
            l[i] = f[0]; r[i] = nch > 1 ? f[1] : f[0];
        }
        cm_ring_write(&a->rl, l, n); cm_ring_write(&a->rr, r, n);
        done += n;
    }
    return noErr;
}

static void app_stop(AppSrc *a) {
    if (!a->key[0]) return;
    atomic_store(&a->on, false);
    usleep(30000);                                   // let a running Feed IOProc finish its pull
    rig_destroy(&a->rig);
    cm_ring_free(&a->rl); cm_ring_free(&a->rr);
    ph_release(&a->plug);
    a->key[0] = 0;
    if (gMM) memset(&gMM->e[a - gA], 0, sizeof(mm_entry));
}

// Level of one processed block for the settings window.
static void meter_entry(int slot, const char *bundle, const float *l, const float *r, uint32_t n, UInt32 stride, double rate, const chain_state *st, const chain_coefs *c) {
    mona_meters *mm = gMM;
    if (!mm || slot < 0 || slot >= MM_ENTRIES || !n) return;
    mm_entry *e = &mm->e[slot];
    float pk = 0;
    for (uint32_t i = 0; i < n; i++) { float a = fabsf(l[i * stride]), b = r ? fabsf(r[i * stride]) : 0; if (a > pk) pk = a; if (b > pk) pk = b; }
    if (strcmp(e->bundle, bundle)) snprintf(e->bundle, sizeof e->bundle, "%s", bundle);
    mm_peak(&e->pk, pk, n, (float)rate);
    e->comp_gr = c->comp ? st->lastGrDb : 0;
    e->tube_gr = c->tube ? st->tube.lastGrDb : 0;
    for (int b = 0; b < MM_BANDS; b++) { e->eq_dyn[b] = c->dyn[b] ? st->bDyn[b] : 0; e->eq_lvl[b] = c->dyn[b] ? 20.0f * log10f(st->bEnv[b] + 1e-9f) : -120; }
    e->t = mm_now();
}

void mona_apps_update(const char *spec, double dstRate, bool want) {
    if (@available(macOS 14.2, *)) {
        // wanted entries: "bundle,dest,gainDb" with dest m / s / ms
        NSMutableArray *keys = [NSMutableArray array], *ents = [NSMutableArray array];
        if (want) for (NSString *e in split(spec, @";")) {
            NSArray *f = [e componentsSeparatedByString:@","];
            if (f.count < 2 || ![f[1] length]) continue;
            NSArray *objs = process_objects(@[f[0]]);
            if (!objs.count) continue;
            [keys addObject:[NSString stringWithFormat:@"%@|%@|%.0f", e, [objs componentsJoinedByString:@","], dstRate]];
            [ents addObject:@[f, objs]];
            if (keys.count == MAX_APPS) break;
        }
        for (int i = 0; i < MAX_APPS; i++)
            if (gA[i].key[0] && ![keys containsObject:[NSString stringWithUTF8String:gA[i].key]]) {
                logf_ext("app sound stopped: %s", gA[i].key); app_stop(&gA[i]);
            }
        for (NSUInteger k = 0; k < keys.count; k++) {
            BOOL have = NO; int freeSlot = -1;
            for (int i = 0; i < MAX_APPS; i++) {
                if (!strcmp(gA[i].key, [keys[k] UTF8String])) have = YES;
                if (!gA[i].key[0] && freeSlot < 0) freeSlot = i;
            }
            if (have || freeSlot < 0) continue;
            AppSrc *a = &gA[freeSlot];
            NSArray *f = ents[k][0];
            a->toMono = [f[1] containsString:@"m"]; a->toStereo = [f[1] containsString:@"s"];
            a->gain = (float)pow(10.0, (f.count > 2 ? [f[2] doubleValue] : -6.0) / 20.0);
            if (!cm_ring_init(&a->rl, 32768) || !cm_ring_init(&a->rr, 32768)) { cm_ring_free(&a->rl); cm_ring_free(&a->rr); continue; }
            if (!rig_create(&a->rig, ents[k][1], NO, nil, app_proc, a)) {
                cm_ring_free(&a->rl); cm_ring_free(&a->rr);
                logf_ext("app capture failed for %s (audio recording permission?)", [f[0] UTF8String]); continue;
            }
            double rate = 48000;
            AudioObjectPropertyAddress fa = {kAudioDevicePropertyNominalSampleRate, kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain};
            Float64 sr = 0; UInt32 z = sizeof sr;
            if (!AudioObjectGetPropertyData(a->rig.agg, &fa, 0, NULL, &z, &sr) && sr > 0) rate = sr;
            cm_rs_init(&a->sl, rate, dstRate, 0.02 * rate);   // ~20 ms cushion
            cm_rs_init(&a->sr, rate, dstRate, 0.02 * rate);
            snprintf(a->bundle, sizeof a->bundle, "%s", [f[0] UTF8String]);
            a->rate = dstRate;
            chain_reset_side(&a->st[0], dstRate, 0); chain_reset_side(&a->st[1], dstRate, 1);
            design_chain(a->bundle, dstRate, a->co, &a->ci);
            ph_update(&a->plug, entry_for(a->bundle), dstRate, 2);
            snprintf(a->key, sizeof a->key, "%s", [keys[k] UTF8String]);
            atomic_store(&a->on, true);
            logf_ext("app sound on: %s (%.0f Hz)", [[keys[k] componentsSeparatedByString:@"|"][0] UTF8String], rate);
        }
    } else (void)spec, (void)dstRate, (void)want;
}

void mona_apps_stop(void) { for (int i = 0; i < MAX_APPS; i++) app_stop(&gA[i]); }

bool mona_apps_mix(float *mono, float *lr, uint32_t n) {
    bool any = false;
    float l[512], r[512];
    if (n > 512) n = 512;
    for (int k = 0; k < MAX_APPS; k++) {
        AppSrc *a = &gA[k];
        if (!atomic_load_explicit(&a->on, memory_order_acquire)) continue;
        cm_rs_pull(&a->sl, &a->rl, l, n); cm_rs_pull(&a->sr, &a->rr, r, n);
        const chain_coefs *c = &a->co[atomic_load_explicit(&a->ci, memory_order_acquire)];
        mm_tap_feed(gMM, a->bundle, l, r, n, 1, (float)a->rate, false);
        ph_chain_stereo(&a->plug, c, &a->st[0], &a->st[1], l, r, n);   // built-in effects and plugins, in the user's order
        mm_tap_feed(gMM, a->bundle, l, r, n, 1, (float)a->rate, true);
        meter_entry(k, a->bundle, l, r, n, 1, a->rate, &a->st[0], c);
        float g = a->gain;
        for (uint32_t i = 0; i < n; i++) {
            if (a->toMono) mono[i] += g * 0.5f * (l[i] + r[i]);
            if (a->toStereo) { lr[2 * i] += g * l[i]; lr[2 * i + 1] += g * r[i]; }
        }
        any = true;
    }
    return any;
}

// ------------------------------------------------------------------ routes

#define MAX_ROUTES 16
// Fixed slots (key[0] == 0 = free): a running IOProc keeps a pointer to its slot.
typedef struct {
    TapRig rig; char key[1024]; char bundle[256]; double rate;
    chain_coefs co[2]; _Atomic int ci; chain_state st[2];
    ph_holder plug;
    volatile float gain; float g;              // app volume target (UI) and the smoothed value (IOProc)
    _Atomic uint32_t chMask;                   // device-format tap: the channels the app plays on (bit c)
    _Atomic uint32_t chPk[8];                  // their peaks since the last log, float bits
    uint32_t logged;                           // chMask last written to the log
} Route;
static Route gR[MAX_ROUTES];
static _Atomic uint32_t gRouteCalls, gRoutePeakBits;

static OSStatus route_proc(AudioObjectID dev, const AudioTimeStamp *now, const AudioBufferList *in, const AudioTimeStamp *it,
                           AudioBufferList *out, const AudioTimeStamp *ot, void *ctx) {
    (void)dev; (void)now; (void)it; (void)ot;
    Route *rt = ctx;
    if (!out) return noErr;
    for (UInt32 b = 0; b < out->mNumberBuffers; b++) if (out->mBuffers[b].mData) memset(out->mBuffers[b].mData, 0, out->mBuffers[b].mDataByteSize);
    const AudioBuffer *t = tap_buffer(in);
    if (!t || !t->mData || !t->mNumberChannels || !out->mNumberBuffers) return noErr;
    UInt32 tch = t->mNumberChannels, frames = t->mDataByteSize / (4 * tch);
    const float *x = t->mData;
    float pk = 0; for (UInt32 i = 0; i < frames * tch; i++) pk = fmaxf(pk, fabsf(x[i]));
    // A tap in the device's format (multichannel outputs, see multichannel_output_uid): macOS may play the app's
    // stereo on more than channels 1-2, and the interface then hears them all. The processed left / right go to
    // every channel the app has played on (odd = left, even = right), so nothing of it is lost or left dry.
    uint32_t mask = atomic_load_explicit(&rt->chMask, memory_order_relaxed);
    if (tch > 2) for (UInt32 c = 0; c < tch && c < 8; c++) {
        float cp = 0; for (UInt32 i = 0; i < frames; i++) cp = fmaxf(cp, fabsf(x[(size_t)i * tch + c]));
        if (cp > 1e-4f) mask |= 1u << c;
        uint32_t cb; memcpy(&cb, &cp, 4); if (cb > atomic_load_explicit(&rt->chPk[c], memory_order_relaxed)) atomic_store_explicit(&rt->chPk[c], cb, memory_order_relaxed);
    }
    atomic_store_explicit(&rt->chMask, mask, memory_order_relaxed);
    uint32_t pb; memcpy(&pb, &pk, 4); if (pb > atomic_load_explicit(&gRoutePeakBits, memory_order_relaxed)) atomic_store_explicit(&gRoutePeakBits, pb, memory_order_relaxed);
    atomic_fetch_add_explicit(&gRouteCalls, 1, memory_order_relaxed);
    const chain_coefs *c = &rt->co[atomic_load_explicit(&rt->ci, memory_order_acquire)];
    // left -> first output channel, right -> second (interleaved or one buffer per channel)
    float *dst[2] = {NULL, NULL}; UInt32 stride[2] = {1, 1}, cap = UINT32_MAX;
    for (int side = 0; side < 2; side++) {
        UInt32 base = 0;
        for (UInt32 b = 0; b < out->mNumberBuffers; b++) {
            UInt32 nch = out->mBuffers[b].mNumberChannels;
            if ((UInt32)side < base + nch) { dst[side] = (float *)out->mBuffers[b].mData + (side - base); stride[side] = nch; cap = MIN(cap, out->mBuffers[b].mDataByteSize / (4 * nch)); break; }
            base += nch;
        }
    }
    if (!dst[0]) return noErr;
    UInt32 total = MIN(frames, cap);
    float L[1024], Rr[1024];
    for (UInt32 done = 0; done < total;) {
        UInt32 n = MIN(total - done, 1024u);
        mm_tap_feed(gMM, rt->bundle, x + (size_t)done * tch, tch > 1 ? x + (size_t)done * tch + 1 : NULL, n, tch, (float)rt->rate, false);
        for (UInt32 i = 0; i < n; i++) {
            const float *f = x + (size_t)(done + i) * tch;
            float l = f[0], r = tch > 1 ? f[1] : f[0];
            L[i] = l; Rr[i] = r;
        }
        ph_chain_stereo(&rt->plug, c, &rt->st[0], &rt->st[1], L, Rr, n);
        mm_tap_feed(gMM, rt->bundle, L, Rr, n, 1, (float)rt->rate, true);
        {                                                                   // app volume, 20 ms glide: no clicks
            float gt = rt->gain, g = rt->g, k = 1.0f - expf(-1.0f / (0.02f * (float)rt->rate));
            for (UInt32 i = 0; i < n; i++) { g += (gt - g) * k; L[i] *= g; Rr[i] *= g; }
            rt->g = g;
        }
        for (UInt32 i = 0; i < n; i++) {
            dst[0][(done + i) * stride[0]] = L[i];
            if (dst[1]) dst[1][(done + i) * stride[1]] = Rr[i];
        }
        if (tch > 2 && out->mNumberBuffers == 1 && stride[0] == out->mBuffers[0].mNumberChannels && dst[0] == out->mBuffers[0].mData)
            for (UInt32 c = 2; c < stride[0] && c < 8; c++) if (mask & (1u << c))
                for (UInt32 i = 0; i < n; i++) dst[0][(done + i) * stride[0] + c] = (c & 1) ? Rr[i] : L[i];
        done += n;
    }
    // both channels, as the interface meters them (it read the left one only)
    meter_entry(MAX_APPS + (int)(rt - gR), rt->bundle, dst[0], dst[1] && stride[1] == stride[0] ? dst[1] : NULL, total, stride[0], rt->rate, &rt->st[0], c);
    return noErr;
}

static float route_gain(const char *bundle) {
    const chain_entry *e = entry_for(bundle);
    if (!e) return 1;
    return e->p.mute > 0.5f ? 0 : fminf(fmaxf(e->p.vol, 0), 2);
}
static NSString *default_output_uid(void) {
    AudioObjectPropertyAddress a = {kAudioHardwarePropertyDefaultOutputDevice, kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain};
    AudioObjectID dev = 0; UInt32 z = sizeof dev;
    if (AudioObjectGetPropertyData(kAudioObjectSystemObject, &a, 0, NULL, &z, &dev) || !dev) return nil;
    AudioObjectPropertyAddress u = {kAudioDevicePropertyDeviceUID, kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain};
    CFStringRef s = NULL; z = sizeof s;
    if (AudioObjectGetPropertyData(dev, &u, 0, NULL, &z, &s) || !s) return nil;
    NSString *r = (__bridge_transfer NSString *)s;
    return [r hasPrefix:@"Mona_"] ? nil : r;        // never route an app into our own devices
}
// Apps whose volume is not 100 % (or muted) and that have no route of their own play through a route to
// the system output, which follows the default device. At 100 % nothing is tapped: no added latency.
static NSString *routes_with_volume(const char *routes) {
    NSMutableArray *out = [NSMutableArray arrayWithArray:split(routes, @";")];
    NSMutableSet *routed = [NSMutableSet set];
    for (NSString *r in out) { NSRange eq = [r rangeOfString:@"="]; if (eq.location != NSNotFound) [routed addObject:[r substringToIndex:eq.location]]; }
    NSString *def = nil;
    for (int i = 0; i < gCh.n; i++) {
        const chain_entry *e = &gCh.e[i];
        // The app plays through Mona (and you hear its effects) when its volume is changed, it is muted, or any
        // effect or plugin of its chain is on; otherwise its sound goes straight to the output, untouched.
        bool plug = false; for (int k = 0; k < e->nplug; k++) if (e->plug[k].on && e->p.on > 0.5f) plug = true;
        if (!strcmp(e->name, "voice") || (e->p.vol == 1 && e->p.mute < 0.5f && !chain_active(&e->p) && !plug)) continue;
        NSString *b = [NSString stringWithUTF8String:e->name];
        if ([routed containsObject:b]) continue;
        if (!def && !(def = default_output_uid())) break;
        [out addObject:[NSString stringWithFormat:@"%@=%@", b, def]];
    }
    return [out componentsJoinedByString:@";"];
}

const char *mona_routes_effective(const char *routes) {
    static char buf[8192];
    snprintf(buf, sizeof buf, "%s", routes_with_volume(routes).UTF8String);
    return buf;
}

void mona_routes_update(const char *routesSpec) {
    for (int i = 0; i < MAX_ROUTES; i++) {                      // which channels an app plays on (multichannel outputs), once when it changes
        Route *rt = &gR[i]; if (!rt->key[0]) continue;
        uint32_t m = atomic_load_explicit(&rt->chMask, memory_order_relaxed);
        if (!m || m == rt->logged) continue;
        char b[256]; size_t o = 0;
        for (int c = 0; c < 8; c++) { uint32_t v = atomic_exchange(&rt->chPk[c], 0); float f; memcpy(&f, &v, 4);
            if (m & (1u << c)) o += (size_t)snprintf(b + o, sizeof b - o, " %d:%.1f", c + 1, 20 * log10f(f + 1e-9f)); }
        logf_ext("route channels: %s plays on%s (dBFS)", rt->bundle, b);
        rt->logged = m;
    }
    if (@available(macOS 14.2, *)) {
        NSString *all = routes_with_volume(routesSpec);
        const char *routes = all.UTF8String;
        // wanted: one rig per "bundle=uid" whose app is running
        NSMutableArray<NSString *> *keys = [NSMutableArray array];
        NSMutableArray *objsFor = [NSMutableArray array], *uids = [NSMutableArray array], *names = [NSMutableArray array];
        for (NSString *r in split(routes, @";")) {
            NSRange eq = [r rangeOfString:@"="];
            if (eq.location == NSNotFound) continue;
            NSString *bid = [r substringToIndex:eq.location], *uid = [r substringFromIndex:eq.location + 1];
            NSArray *objs = process_objects(@[bid]);
            if (!objs.count || !uid.length) continue;
            [keys addObject:[NSString stringWithFormat:@"%@=%@|%@", bid, uid, [objs componentsJoinedByString:@","]]];
            [objsFor addObject:objs]; [uids addObject:uid]; [names addObject:bid];
            if (keys.count == MAX_ROUTES) break;
        }
        for (int i = 0; i < MAX_ROUTES; i++)                       // drop rigs that are no longer wanted
            if (gR[i].key[0] && ![keys containsObject:[NSString stringWithUTF8String:gR[i].key]]) {
                rig_destroy(&gR[i].rig); ph_release(&gR[i].plug); logf_ext("route stopped: %s", gR[i].key);
                gR[i].key[0] = 0;
                if (gMM) memset(&gMM->e[MAX_APPS + i], 0, sizeof(mm_entry));
            }
        for (NSUInteger k = 0; k < keys.count; k++) {               // start new ones
            int freeSlot = -1; BOOL have = NO;
            for (int i = 0; i < MAX_ROUTES; i++) {
                if (gR[i].key[0] && !strcmp(gR[i].key, keys[k].UTF8String)) have = YES;
                if (!gR[i].key[0] && freeSlot < 0) freeSlot = i;
            }
            if (have || freeSlot < 0) continue;
            Route *r = &gR[freeSlot];
            snprintf(r->bundle, sizeof r->bundle, "%s", [names[k] UTF8String]);
            r->rate = 48000;
            atomic_store(&r->chMask, 0); r->logged = 0; for (int c = 0; c < 8; c++) atomic_store(&r->chPk[c], 0);
            AudioObjectID dev = 0;
            {   AudioObjectPropertyAddress a = {kAudioHardwarePropertyTranslateUIDToDevice, kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain};
                CFStringRef u = (__bridge CFStringRef)uids[k]; UInt32 z = sizeof dev;
                if (AudioObjectGetPropertyData(kAudioObjectSystemObject, &a, sizeof u, &u, &z, &dev)) dev = 0; }
            if (dev) { AudioObjectPropertyAddress fa = {kAudioDevicePropertyNominalSampleRate, kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain};
                       Float64 sr = 0; UInt32 z = sizeof sr; if (!AudioObjectGetPropertyData(dev, &fa, 0, NULL, &z, &sr) && sr > 0) r->rate = sr; }
            chain_reset_side(&r->st[0], r->rate, 0); chain_reset_side(&r->st[1], r->rate, 1);
            r->gain = r->g = route_gain(r->bundle);
            design_chain(r->bundle, r->rate, r->co, &r->ci);
            ph_update(&r->plug, entry_for(r->bundle), r->rate, 2);
            if (!rig_create(&r->rig, objsFor[k], YES, uids[k], route_proc, r)) { logf_ext("route failed: %s", keys[k].UTF8String); ph_release(&r->plug); continue; }
            snprintf(r->key, sizeof r->key, "%s", keys[k].UTF8String);
            logf_ext("route started: %s -> %s", [names[k] UTF8String], [uids[k] UTF8String]);
        }
    } else (void)routesSpec;
}

void mona_routes_stop(void) {
    for (int i = 0; i < MAX_ROUTES; i++) if (gR[i].key[0]) { rig_destroy(&gR[i].rig); ph_release(&gR[i].plug); gR[i].key[0] = 0; }
}

// New chains.conf: redesign every running app chain (mixes and routes).
void mona_apps_set_chains(const chain_file *f) {
    gCh = *f;
    for (int i = 0; i < MAX_APPS; i++) if (gA[i].key[0]) { design_chain(gA[i].bundle, gA[i].rate, gA[i].co, &gA[i].ci); ph_update(&gA[i].plug, entry_for(gA[i].bundle), gA[i].rate, 2); }
    for (int i = 0; i < MAX_ROUTES; i++) if (gR[i].key[0]) { design_chain(gR[i].bundle, gR[i].rate, gR[i].co, &gR[i].ci); ph_update(&gR[i].plug, entry_for(gR[i].bundle), gR[i].rate, 2); gR[i].gain = route_gain(gR[i].bundle); }
}

void mona_routes_stats(uint32_t *calls, float *peak) {
    *calls = atomic_exchange(&gRouteCalls, 0);
    uint32_t b = atomic_exchange(&gRoutePeakBits, 0); memcpy(peak, &b, 4);
}

// ------------------------------------------------------------------ listening taps (sidebar levels)
// An app that plays with no effects, at 100 % and not into the mic has no tap: nothing of Mona touches its sound.
// While the settings window is open it names such apps (peek_want); each gets an unmuted private tap that only
// measures (no output device, nothing changed, no latency added), and its level goes to peek[]. An app that already
// has a mix or a route is measured there; so it is skipped here.
typedef struct { TapRig rig; char bundle[128]; int slot; double rate; } Peek;
static Peek gP[MM_PEEKS];

static OSStatus peek_proc(AudioObjectID dev, const AudioTimeStamp *now, const AudioBufferList *in, const AudioTimeStamp *it,
                          AudioBufferList *out, const AudioTimeStamp *ot, void *ctx) {
    (void)dev; (void)now; (void)it; (void)out; (void)ot;
    Peek *p = ctx; mona_meters *mm = gMM;
    const AudioBuffer *b = tap_buffer(in);
    if (!mm || !b || !b->mData || !b->mNumberChannels) return noErr;
    UInt32 nch = b->mNumberChannels, frames = b->mDataByteSize / (4 * nch);
    const float *x = b->mData; float pk = 0;
    for (UInt32 i = 0; i < frames * nch; i++) pk = fmaxf(pk, fabsf(x[i]));
    mm_peek *e = &mm->peek[p->slot];
    mm_peak(&e->pk, pk, frames, (float)p->rate);
    e->t = mm_now();
    return noErr;
}
static void peek_stop(Peek *p) {
    if (!p->bundle[0]) return;
    rig_destroy(&p->rig);
    if (gMM) memset(&gMM->peek[p->slot], 0, sizeof(mm_peek));
    p->bundle[0] = 0;
}
static bool tapped_elsewhere(const char *bundle) {
    for (int i = 0; i < MAX_APPS; i++) if (gA[i].key[0] && !strcmp(gA[i].bundle, bundle)) return true;
    for (int i = 0; i < MAX_ROUTES; i++) if (gR[i].key[0] && !strcmp(gR[i].bundle, bundle)) return true;
    return false;
}
void mona_peeks_update(void) {
    if (@available(macOS 14.2, *)) {
        mona_meters *mm = gMM;
        bool on = mm && mm_ui_wants(mm);
        char want[MM_PEEKS][128]; int nw = 0;
        if (on) for (int i = 0; i < MM_PEEKS; i++) {
            char b[128]; memcpy(b, mm->peek_want[i], sizeof b); b[127] = 0;
            if (b[0] && !tapped_elsewhere(b)) { memcpy(want[nw], b, sizeof b); nw++; }
        }
        for (int i = 0; i < MM_PEEKS; i++) {                  // stop what is no longer wanted
            if (!gP[i].bundle[0]) continue;
            bool keep = false; for (int k = 0; k < nw; k++) if (!strcmp(want[k], gP[i].bundle)) keep = true;
            if (!keep) peek_stop(&gP[i]);
        }
        int made = 0;
        for (int k = 0; k < nw && made < 3; k++) {            // start the new ones (a few a second: each makes a device)
            bool have = false; for (int i = 0; i < MM_PEEKS; i++) if (!strcmp(gP[i].bundle, want[k])) have = true;
            if (have) continue;
            int slot = -1; for (int i = 0; i < MM_PEEKS; i++) if (!gP[i].bundle[0]) { slot = i; break; }
            if (slot < 0) break;
            NSArray<NSNumber *> *objs = process_objects(@[@(want[k])]);
            if (!objs.count) continue;
            Peek *p = &gP[slot]; p->slot = slot; p->rate = 48000;
            snprintf(mm->peek[slot].bundle, sizeof mm->peek[slot].bundle, "%s", want[k]);
            mm->peek[slot].pk = 0; mm->peek[slot].t = 0;
            if (!rig_create(&p->rig, objs, NO, nil, peek_proc, p)) { memset(&mm->peek[slot], 0, sizeof(mm_peek)); continue; }
            Float64 sr = 0; UInt32 z = sizeof sr; AudioObjectPropertyAddress a = {kAudioDevicePropertyNominalSampleRate, kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain};
            if (!AudioObjectGetPropertyData(p->rig.agg, &a, 0, NULL, &z, &sr) && sr > 0) p->rate = sr;
            snprintf(p->bundle, sizeof p->bundle, "%s", want[k]);
            mm->peek[slot].rate = (float)p->rate;
            made++;
        }
    }
}
void mona_peeks_stop(void) { for (int i = 0; i < MM_PEEKS; i++) peek_stop(&gP[i]); }
