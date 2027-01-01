// mona - CLI and background bridge for the Mona virtual microphone.
//
//   source interface (any channels) --IOProc--> pick/mix channel, gain, limiter
//        --> lock-free ring --> adaptive resampler --IOProc--> "Mona Feed"
//   driver loops Feed back into "Mona" (1 ch) which Discord records.
//
// The bridge only runs audio while some app actually records from
// Mona, and it never changes the source interface's settings.

#include <CoreAudio/CoreAudio.h>
#include <CoreFoundation/CoreFoundation.h>
#include <signal.h>
#include <stdarg.h>
#include <sys/stat.h>
#include <time.h>
#include <unistd.h>

#include "config.h"
#include "dsp.h"
#include "mona.h"
#include "apps.h"
#include "extras.h"
#include "chain.h"
#include "meters.h"
#include "plughost.h"

#define CM_VERSION      "1.3.0"
#define kMonoUID        "Mona_UID"
#define kFeedUID        "Mona_Feed_UID"
#define kStereoUID      "Mona_Stereo_UID"
#define kDriverBundleID "com.github.mona.driver"
#define kAgentLabel     "com.github.mona.bridge"
#define kAgentPlist     "/Library/LaunchAgents/com.github.mona.bridge.plist"

int  cm_mic_status(void);    // mic_permission.m: 0 undetermined, 1 restricted, 2 denied, 3 authorized
void cm_mic_request(void);

// ------------------------------------------------------------------ logging

static FILE *gLog = NULL;
static void level_check(void);
static void logf_(const char *fmt, ...) {
    char ts[32]; time_t t = time(NULL); strftime(ts, sizeof ts, "%Y-%m-%d %H:%M:%S", localtime(&t));
    va_list ap;
    va_start(ap, fmt); fprintf(stderr, "[%s] ", ts); vfprintf(stderr, fmt, ap); fputc('\n', stderr); va_end(ap);
    if (gLog) { va_start(ap, fmt); fprintf(gLog, "[%s] ", ts); vfprintf(gLog, fmt, ap); fputc('\n', gLog); fflush(gLog); va_end(ap); }
}

void logf_ext(const char *fmt, ...) {   // for apps.m
    char msg[1024]; va_list ap; va_start(ap, fmt); vsnprintf(msg, sizeof msg, fmt, ap); va_end(ap);
    logf_("%s", msg);
}

// ------------------------------------------------------------------ HAL helpers

static AudioObjectPropertyAddress addr(AudioObjectPropertySelector s, AudioObjectPropertyScope sc) {
    AudioObjectPropertyAddress a = { s, sc, kAudioObjectPropertyElementMain };
    return a;
}

static UInt32 get_u32(AudioObjectID o, AudioObjectPropertySelector s, AudioObjectPropertyScope sc, UInt32 def) {
    AudioObjectPropertyAddress a = addr(s, sc); UInt32 v = def, sz = sizeof v;
    if (AudioObjectGetPropertyData(o, &a, 0, NULL, &sz, &v) != noErr) return def;
    return v;
}
static Float64 get_f64(AudioObjectID o, AudioObjectPropertySelector s, Float64 def) {
    AudioObjectPropertyAddress a = addr(s, kAudioObjectPropertyScopeGlobal); Float64 v = def; UInt32 sz = sizeof v;
    if (AudioObjectGetPropertyData(o, &a, 0, NULL, &sz, &v) != noErr) return def;
    return v;
}
static void cfstr_to_c(CFStringRef s, char *out, size_t n) {
    out[0] = 0;
    if (s) CFStringGetCString(s, out, (CFIndex)n, kCFStringEncodingUTF8);
}
static bool get_str(AudioObjectID o, AudioObjectPropertySelector s, char *out, size_t n) {
    AudioObjectPropertyAddress a = addr(s, kAudioObjectPropertyScopeGlobal);
    CFStringRef v = NULL; UInt32 sz = sizeof v; out[0] = 0;
    if (AudioObjectGetPropertyData(o, &a, 0, NULL, &sz, &v) != noErr || !v) return false;
    cfstr_to_c(v, out, n); CFRelease(v);
    return true;
}
static void channel_name(AudioObjectID dev, UInt32 ch, char *out, size_t n) {
    AudioObjectPropertyAddress a = { kAudioObjectPropertyElementName, kAudioObjectPropertyScopeInput, ch };
    CFStringRef v = NULL; UInt32 sz = sizeof v; out[0] = 0;
    if (AudioObjectGetPropertyData(dev, &a, 0, NULL, &sz, &v) == noErr && v) { cfstr_to_c(v, out, n); CFRelease(v); }
}

static UInt32 input_channels(AudioObjectID dev) {
    AudioObjectPropertyAddress a = addr(kAudioDevicePropertyStreamConfiguration, kAudioObjectPropertyScopeInput);
    UInt32 sz = 0;
    if (AudioObjectGetPropertyDataSize(dev, &a, 0, NULL, &sz) != noErr || sz == 0) return 0;
    AudioBufferList *bl = malloc(sz);
    UInt32 total = 0;
    if (AudioObjectGetPropertyData(dev, &a, 0, NULL, &sz, bl) == noErr)
        for (UInt32 i = 0; i < bl->mNumberBuffers; i++) total += bl->mBuffers[i].mNumberChannels;
    free(bl);
    return total;
}

static UInt32 output_channels(AudioObjectID dev) {
    AudioObjectPropertyAddress a = addr(kAudioDevicePropertyStreamConfiguration, kAudioObjectPropertyScopeOutput);
    UInt32 sz = 0;
    if (AudioObjectGetPropertyDataSize(dev, &a, 0, NULL, &sz) != noErr || sz == 0) return 0;
    AudioBufferList *bl = malloc(sz);
    UInt32 total = 0;
    if (AudioObjectGetPropertyData(dev, &a, 0, NULL, &sz, bl) == noErr)
        for (UInt32 i = 0; i < bl->mNumberBuffers; i++) total += bl->mBuffers[i].mNumberChannels;
    free(bl);
    return total;
}

// All input streams must be Float32 for the IOProc to read them directly.
static bool input_is_float32(AudioObjectID dev) {
    AudioObjectPropertyAddress a = addr(kAudioDevicePropertyStreams, kAudioObjectPropertyScopeInput);
    UInt32 sz = 0;
    if (AudioObjectGetPropertyDataSize(dev, &a, 0, NULL, &sz) != noErr || sz == 0) return false;
    UInt32 n = sz / sizeof(AudioObjectID);
    AudioObjectID ids[64]; if (n > 64) n = 64; sz = n * sizeof(AudioObjectID);
    if (AudioObjectGetPropertyData(dev, &a, 0, NULL, &sz, ids) != noErr) return false;
    for (UInt32 i = 0; i < n; i++) {
        AudioObjectPropertyAddress fa = addr(kAudioStreamPropertyVirtualFormat, kAudioObjectPropertyScopeGlobal);
        AudioStreamBasicDescription f; UInt32 fsz = sizeof f;
        if (AudioObjectGetPropertyData(ids[i], &fa, 0, NULL, &fsz, &f) != noErr) return false;
        if (f.mFormatID != kAudioFormatLinearPCM || !(f.mFormatFlags & kAudioFormatFlagIsFloat) ||
            f.mBitsPerChannel != 32 || (f.mFormatFlags & kAudioFormatFlagIsNonInterleaved && f.mChannelsPerFrame != 1))
            return false;
    }
    return true;
}

static UInt32 list_devices(AudioObjectID *out, UInt32 cap) {
    AudioObjectPropertyAddress a = addr(kAudioHardwarePropertyDevices, kAudioObjectPropertyScopeGlobal);
    UInt32 sz = cap * sizeof(AudioObjectID);
    if (AudioObjectGetPropertyData(kAudioObjectSystemObject, &a, 0, NULL, &sz, out) != noErr) return 0;
    return sz / sizeof(AudioObjectID);
}

// Hidden devices are not in the device list, so look them up by UID: first
// through the HAL, then by asking our plug-in directly.
static AudioObjectID device_by_uid(const char *uid) {
    CFStringRef u = CFStringCreateWithCString(NULL, uid, kCFStringEncodingUTF8);
    AudioObjectID dev = kAudioObjectUnknown; UInt32 sz = sizeof dev;
    AudioObjectPropertyAddress a = addr(kAudioHardwarePropertyTranslateUIDToDevice, kAudioObjectPropertyScopeGlobal);
    AudioObjectGetPropertyData(kAudioObjectSystemObject, &a, sizeof u, &u, &sz, &dev);
    if (dev == kAudioObjectUnknown) {
        CFStringRef bid = CFSTR(kDriverBundleID);
        AudioObjectID plug = kAudioObjectUnknown; sz = sizeof plug;
        a = addr(kAudioHardwarePropertyTranslateBundleIDToPlugIn, kAudioObjectPropertyScopeGlobal);
        if (AudioObjectGetPropertyData(kAudioObjectSystemObject, &a, sizeof bid, &bid, &sz, &plug) == noErr &&
            plug != kAudioObjectUnknown) {
            a = addr(kAudioPlugInPropertyTranslateUIDToDevice, kAudioObjectPropertyScopeGlobal);
            sz = sizeof dev;
            AudioObjectGetPropertyData(plug, &a, sizeof u, &u, &sz, &dev);
        }
    }
    CFRelease(u);
    return dev;
}

static bool is_ours(AudioObjectID dev) {
    char uid[256]; get_str(dev, kAudioDevicePropertyDeviceUID, uid, sizeof uid);
    return !strcmp(uid, kMonoUID) || !strcmp(uid, kFeedUID) || !strcmp(uid, kStereoUID);
}

// Config "device": exact UID, then exact name (case-insensitive), then substring.
static AudioObjectID resolve_source(const char *want) {
    if (!want[0]) {
        AudioObjectID d = get_u32(kAudioObjectSystemObject, kAudioHardwarePropertyDefaultInputDevice,
                                  kAudioObjectPropertyScopeGlobal, kAudioObjectUnknown);
        return (d != kAudioObjectUnknown && !is_ours(d)) ? d : kAudioObjectUnknown;
    }
    AudioObjectID devs[128]; UInt32 n = list_devices(devs, 128);
    AudioObjectID byName = kAudioObjectUnknown, bySub = kAudioObjectUnknown;
    for (UInt32 i = 0; i < n; i++) {
        if (is_ours(devs[i]) || input_channels(devs[i]) == 0) continue;
        char uid[256], name[256];
        get_str(devs[i], kAudioDevicePropertyDeviceUID, uid, sizeof uid);
        get_str(devs[i], kAudioObjectPropertyName, name, sizeof name);
        if (!strcmp(uid, want)) return devs[i];
        if (!strcasecmp(name, want) && !byName) byName = devs[i];
        if (strcasestr(name, want) && !bySub) bySub = devs[i];
    }
    return byName ? byName : bySub;
}

// ------------------------------------------------------------------ bridge

typedef struct {
    AudioObjectID src, feed;
    AudioDeviceIOProcID srcProc, feedProc;
    int ch0, ch1;                      // 0-based, ch1 = -1 when not mixing
    int lb0, lb1;                      // input channels named "Loopback 3" / "Loopback 4" (the card's return), -1: none
    cm_shaper shaper;
    cm_ring ring;
    cm_resampler rs;
    _Atomic uint32_t overruns, peakBits;
    _Atomic uint64_t srcCycles, feedCycles;
    bool running;
    double srcRate, dstRate;
    UInt32 srcBuf, dstBuf;
    char srcName[256], srcUID[256];
    cm_shaper outM, outL, outR;        // final limiters of Mona Mono and Mona Stereo L/R
    // live settings (written by the engine thread, read by the IOProcs)
    volatile bool muted, stereoVoice;
    float inGain;                      // input gain (linear), before the chain
    chain_coefs vco[2];                // voice chain, double-buffered: the engine designs the idle one
    _Atomic int vci;
    chain_state vst;                   // IOProc state
    float voiceGain;                   // mute ramp
} Bridge;

static Bridge gB;

static inline void note_peak(float p) {
    uint32_t bits; memcpy(&bits, &p, 4);
    uint32_t cur = atomic_load_explicit(&gB.peakBits, memory_order_relaxed);
    float curf; memcpy(&curf, &cur, 4);
    if (p > curf) atomic_store_explicit(&gB.peakBits, bits, memory_order_relaxed);
}

// Locate a 0-based channel in an AudioBufferList (handles multi-stream devices).
static inline bool locate(const AudioBufferList *bl, int ch, const float **ptr, UInt32 *stride, UInt32 *frames) {
    UInt32 base = 0;
    for (UInt32 b = 0; b < bl->mNumberBuffers; b++) {
        UInt32 nch = bl->mBuffers[b].mNumberChannels;
        if ((UInt32)ch < base + nch) {
            if (!bl->mBuffers[b].mData || nch == 0) return false;
            *ptr = (const float *)bl->mBuffers[b].mData + (ch - base);
            *stride = nch;
            *frames = bl->mBuffers[b].mDataByteSize / (sizeof(float) * nch);
            return true;
        }
        base += nch;
    }
    return false;
}

static ph_holder gVPlug;               // the voice's Audio Unit effects (outside gB: bridge_start clears gB)

static OSStatus src_proc(AudioObjectID dev, const AudioTimeStamp *now, const AudioBufferList *in,
                         const AudioTimeStamp *inTime, AudioBufferList *out, const AudioTimeStamp *outTime, void *ctx) {
    (void)dev; (void)now; (void)inTime; (void)out; (void)outTime; (void)ctx;
    const float *a, *b = NULL; UInt32 sa, sb = 0, fa, fb = 0;
    if (!in || !locate(in, gB.ch0, &a, &sa, &fa)) return noErr;
    if (gB.ch1 >= 0 && locate(in, gB.ch1, &b, &sb, &fb) && fb < fa) fa = fb;
    atomic_fetch_add_explicit(&gB.srcCycles, 1, memory_order_relaxed);
    float tmp[1024], pre[1024], peak = 0;
    const chain_coefs *vc = &gB.vco[atomic_load_explicit(&gB.vci, memory_order_acquire)];
    const float ig = gB.inGain;
    float opk = 0, ims = 0, oms = 0;
    mona_meters *mm = gMM;
    for (UInt32 done = 0; done < fa;) {
        UInt32 n = fa - done; if (n > 1024) n = 1024;
        for (UInt32 i = 0; i < n; i++) {
            float x = a[(done + i) * sa];
            if (b) x = 0.5f * (x + b[(done + i) * sb]);
            float ax = fabsf(x); if (ax > peak) peak = ax;
            x *= ig; ims += x * x;
            pre[i] = x;
            tmp[i] = x;
        }
        ph_chain_mono(&gVPlug, vc, &gB.vst, tmp, n);   // gate, pitch, EQ, de-esser, compressor, tube, effects and the user's plugins, in the user's order
        for (UInt32 i = 0; i < n; i++) {
            tmp[i] = cm_shape(&gB.shaper, tmp[i]);      // limiter
            float ay = fabsf(tmp[i]); if (ay > opk) opk = ay; oms += tmp[i] * tmp[i];
        }
        if (mm) {
            uint32_t rw = atomic_load_explicit(&mm->ring_w, memory_order_relaxed);
            for (UInt32 i = 0; i < n; i++) { mm->ring[(rw + i) % MM_RING] = tmp[i]; mm->ring_pre[(rw + i) % MM_RING] = pre[i]; }
            atomic_store_explicit(&mm->ring_w, rw + n, memory_order_release);
        }
        UInt32 w = cm_ring_write(&gB.ring, tmp, n);
        if (w < n) atomic_fetch_add_explicit(&gB.overruns, 1, memory_order_relaxed);
        done += n;
    }
    note_peak(peak);
    if (mm && fa && gB.lb0 >= 0) {                                      // what the card really plays (its loopback)
        float cp = 0; const float *q; UInt32 qs, qf;
        for (int k = 0; k < 2; k++) if (locate(in, k ? gB.lb1 : gB.lb0, &q, &qs, &qf)) { UInt32 m = qf < fa ? qf : fa; for (UInt32 i = 0; i < m; i++) { float v = fabsf(q[i * qs]); if (v > cp) cp = v; } }
        mm_peak(&mm->card_pk, cp, fa, (float)gB.srcRate); mm->card_t = mm_now();
    }
    if (mm && fa) {
        float r = (float)gB.srcRate;
        mm->rate = r;
        mm_peak(&mm->in_pk, peak * ig, fa, r); mm_ms(&mm->in_rms, ims / fa, fa, r);
        mm_peak(&mm->out_pk, opk, fa, r);      mm_ms(&mm->out_rms, oms / fa, fa, r);
        mm->comp_in = 20.0f * log10f(gB.vst.cEnv + 1e-9f);
        mm->comp_gr = vc->comp ? gB.vst.lastGrDb : 0;
        mm->tube_gr = vc->tube ? gB.vst.tube.lastGrDb : 0;
        mm->ds_gr = vc->ds ? gB.vst.dsGrDb : 0;
        mm->gate = vc->gate ? gB.vst.gGain : 1;
        for (int b = 0; b < MM_BANDS; b++) { mm->eq_dyn[b] = vc->dyn[b] ? gB.vst.bDyn[b] : 0; mm->eq_lvl[b] = vc->dyn[b] ? 20.0f * log10f(gB.vst.bEnv[b] + 1e-9f) : -120; }
        mm->t = mm_now();
    }
    return noErr;
}

// Feed channel 1 = Mona Mono, 2-3 = Mona Stereo L/R (a 1-channel Feed is an older driver).
static OSStatus feed_proc(AudioObjectID dev, const AudioTimeStamp *now, const AudioBufferList *in,
                          const AudioTimeStamp *inTime, AudioBufferList *out, const AudioTimeStamp *outTime, void *ctx) {
    (void)dev; (void)now; (void)in; (void)inTime; (void)outTime; (void)ctx;
    if (!out || out->mNumberBuffers == 0) return noErr;
    AudioBuffer *ob = &out->mBuffers[0];
    UInt32 nch = ob->mNumberChannels ? ob->mNumberChannels : 1;
    UInt32 frames = ob->mDataByteSize / (sizeof(float) * nch);
    float *dst = ob->mData;
    if (!dst) return noErr;
    atomic_fetch_add_explicit(&gB.feedCycles, 1, memory_order_relaxed);
    float v[512], mono[512], lr[1024], mpk = 0;
    const float target = gB.muted ? 0.0f : 1.0f, ramp = 1.0f / (0.01f * (float)gB.dstRate);   // 10 ms mute ramp
    const bool sv = gB.stereoVoice;
    for (UInt32 done = 0; done < frames;) {
        UInt32 n = frames - done; if (n > 512) n = 512;
        cm_rs_pull(&gB.rs, &gB.ring, v, n);
        for (UInt32 i = 0; i < n; i++) {
            if (gB.voiceGain < target) { gB.voiceGain += ramp; if (gB.voiceGain > target) gB.voiceGain = target; }
            else if (gB.voiceGain > target) { gB.voiceGain -= ramp; if (gB.voiceGain < target) gB.voiceGain = target; }
            float x = v[i] * gB.voiceGain;
            mono[i] = x; lr[2 * i] = lr[2 * i + 1] = sv ? x : 0.0f;
        }
        mona_mon_push(mono, n);                      // hear yourself: voice only, after mute
        bool apps = mona_apps_mix(mono, lr, n);
        for (UInt32 i = 0; i < n; i++) {
            float *f = dst + (size_t)(done + i) * nch;
            f[0] = apps ? cm_shape(&gB.outM, mono[i]) : mono[i];
            if (fabsf(f[0]) > mpk) mpk = fabsf(f[0]);
            if (nch >= 3) { float s = fmaxf(fabsf(lr[2 * i]), fabsf(lr[2 * i + 1])); if (s > mpk) mpk = s; }
            if (nch >= 3) {
                f[1] = apps ? cm_shape(&gB.outL, lr[2 * i]) : lr[2 * i];
                f[2] = apps ? cm_shape(&gB.outR, lr[2 * i + 1]) : lr[2 * i + 1];
                for (UInt32 c = 3; c < nch; c++) f[c] = 0;
            } else for (UInt32 c = 1; c < nch; c++) f[c] = mono[i];
            if (nch >= 3) { lr[2 * i] = f[1]; lr[2 * i + 1] = f[2]; }
        }
        mona_rec_push(lr, n);
        done += n;
    }
    mona_meters *mm = gMM;
    if (mm && frames) { mm_peak(&mm->mix_pk, mpk, frames, (float)gB.dstRate); mm->mix_rate = (float)gB.dstRate; mm->mix_t = mm_now(); }
    return noErr;
}

// Settings that apply without restarting the bridge.
static void bridge_live(const cm_config *c) {
    gB.muted = c->muted;
    gB.stereoVoice = c->stereo_voice;
}

// Nanosecond mtime: menu clicks can rewrite the config several times a second.
static int64_t file_mtime(const char *p) {
    struct stat st;
    if (stat(p, &st) != 0) return 0;
    return (int64_t)st.st_mtimespec.tv_sec * 1000000000LL + st.st_mtimespec.tv_nsec;
}

// chains.conf: the hand-tuned processing of the voice and of the apps.
static chain_file gChains;
static int64_t gChainsTime = -1;
static void chains_apply(void) {
    mona_apps_set_chains(&gChains);                 // routes run without the voice bridge too
    if (!gB.running) return;
    chain_entry *ve = chain_entry_find(&gChains, "voice", false);
    chain_params *v = ve ? &ve->p : NULL, d;
    if (!v) { chain_defaults(&d); v = &d; }
    ph_update(&gVPlug, ve, gB.srcRate, 1);
    int idle = 1 - atomic_load(&gB.vci);
    chain_design(&gB.vco[idle], v, gB.srcRate);
    atomic_store_explicit(&gB.vci, idle, memory_order_release);
}
static void chains_poll(bool force) {
    char path[1100]; cfg_path(path, sizeof path, "chains.conf");
    int64_t mt = file_mtime(path);
    if (mt == gChainsTime && !force) return;
    gChainsTime = mt;
    char *txt = calloc(1, 65536);
    FILE *f = fopen(path, "r");
    if (f) { fread(txt, 1, 65535, f); fclose(f); }
    chain_parse(&gChains, txt);
    free(txt);
    chains_apply();
    logf_("processing chains loaded (%d)", gChains.n);
}

static void bridge_stop(void) {
    if (!gB.running) return;
    mona_apps_stop();
    mona_mon_stop();
    mona_rec_stop();
    if (gB.srcProc) { AudioDeviceStop(gB.src, gB.srcProc); AudioDeviceDestroyIOProcID(gB.src, gB.srcProc); }
    if (gB.feedProc) { AudioDeviceStop(gB.feed, gB.feedProc); AudioDeviceDestroyIOProcID(gB.feed, gB.feedProc); }
    gB.srcProc = gB.feedProc = NULL;
    ph_release(&gVPlug);
    cm_ring_free(&gB.ring);
    gB.running = false;
    logf_("bridge stopped");
}

static const char *bridge_start(const cm_config *c, AudioObjectID src, AudioObjectID feed) {
    UInt32 chans = input_channels(src);
    if ((UInt32)c->channel > chans) return "channel is out of range for this device";
    if (c->mix_channel && (UInt32)c->mix_channel > chans) return "mix_channel is out of range for this device";
    if (!input_is_float32(src)) return "source input format is not Float32";

    memset(&gB, 0, sizeof gB);
    gB.src = src; gB.feed = feed;
    gB.ch0 = c->channel - 1;
    gB.ch1 = c->mix_channel ? c->mix_channel - 1 : -1;
    gB.lb0 = gB.lb1 = -1;
    for (UInt32 k = 0; k < chans && k < 32; k++) {                  // the interface's return of its output, by name
        AudioObjectPropertyAddress pn = {kAudioObjectPropertyElementName, kAudioObjectPropertyScopeInput, k + 1};
        CFStringRef nm = NULL; UInt32 z = sizeof nm; char b[64] = "";
        if (!AudioObjectGetPropertyData(src, &pn, 0, NULL, &z, &nm) && nm) { CFStringGetCString(nm, b, sizeof b, kCFStringEncodingUTF8); CFRelease(nm); }
        if (!strcmp(b, "Loopback 3")) gB.lb0 = (int)k;
        if (!strcmp(b, "Loopback 4")) gB.lb1 = (int)k;
    }
    get_str(src, kAudioObjectPropertyName, gB.srcName, sizeof gB.srcName);
    get_str(src, kAudioDevicePropertyDeviceUID, gB.srcUID, sizeof gB.srcUID);
    gB.srcRate = get_f64(src, kAudioDevicePropertyNominalSampleRate, 48000);
    gB.dstRate = get_f64(feed, kAudioDevicePropertyNominalSampleRate, 48000);

    // Fixed buffer on our own virtual device only; the source keeps its settings.
    AudioObjectPropertyAddress bfa = addr(kAudioDevicePropertyBufferFrameSize, kAudioObjectPropertyScopeGlobal);
    UInt32 bf = (UInt32)c->buffer_frames;
    AudioObjectSetPropertyData(feed, &bfa, 0, NULL, sizeof bf, &bf);
    gB.dstBuf = get_u32(feed, kAudioDevicePropertyBufferFrameSize, kAudioObjectPropertyScopeGlobal, bf);
    gB.srcBuf = get_u32(src, kAudioDevicePropertyBufferFrameSize, kAudioObjectPropertyScopeGlobal, 512);

    // Target fill: one source block + one feed block (in source frames), x1.5, + 2 ms.
    double target = 1.5 * (gB.srcBuf + gB.dstBuf * gB.srcRate / gB.dstRate) + 0.002 * gB.srcRate;
    cm_shaper_init(&gB.shaper, 0, c->limiter, gB.srcRate);   // limiter only; the gain goes before the chain
    gB.inGain = (float)pow(10.0, c->gain_db / 20.0);
    cm_shaper_init(&gB.outM, 0, c->limiter, gB.dstRate);
    cm_shaper_init(&gB.outL, 0, c->limiter, gB.dstRate);
    cm_shaper_init(&gB.outR, 0, c->limiter, gB.dstRate);
    chain_reset(&gB.vst, gB.srcRate);
    { chain_params d; chain_defaults(&d); chain_design(&gB.vco[0], &d, gB.srcRate); chain_design(&gB.vco[1], &d, gB.srcRate); }
    bridge_live(c);
    gB.voiceGain = c->muted ? 0 : 1;
    cm_rs_init(&gB.rs, gB.srcRate, gB.dstRate, target);
    if (!cm_ring_init(&gB.ring, 32768)) return "out of memory";

    OSStatus e;
    if ((e = AudioDeviceCreateIOProcID(src, src_proc, NULL, &gB.srcProc)) != noErr) { gB.srcProc = NULL; goto fail; }
    if ((e = AudioDeviceCreateIOProcID(feed, feed_proc, NULL, &gB.feedProc)) != noErr) { gB.feedProc = NULL; goto fail; }
    gB.running = true;
    if ((e = AudioDeviceStart(src, gB.srcProc)) != noErr) goto fail;
    if ((e = AudioDeviceStart(feed, gB.feedProc)) != noErr) goto fail;
    char chs[32];
    if (gB.ch1 >= 0) snprintf(chs, sizeof chs, "%d+%d", c->channel, c->mix_channel);
    else snprintf(chs, sizeof chs, "%d", c->channel);
    chains_apply();
    logf_("bridge started: \"%s\" ch %s @ %.0f Hz (buf %u) -> Mona @ %.0f Hz (buf %u), target %.1f ms",
          gB.srcName, chs,
          gB.srcRate, gB.srcBuf, gB.dstRate, gB.dstBuf, target * 1000.0 / gB.srcRate);
    return NULL;
fail:
    gB.running = true; bridge_stop();
    static char msg[96]; snprintf(msg, sizeof msg, "CoreAudio error %d while starting", (int)e);
    return msg;
}

// ------------------------------------------------------------------ daemon


static const char *perm_name(int s) {
    switch (s) { case 0: return "not-determined"; case 1: return "restricted"; case 2: return "denied"; case 3: return "authorized"; }
    return "unknown";
}

static void write_status(const char *state, const char *detail, const cm_config *c, float peak, int perm) {
    char path[1100]; cfg_path(path, sizeof path, "status.json");
    char dir[1024]; cfg_dir(dir, sizeof dir); mkdir_p(dir);
    char name[600], uid[600], det[600];
    json_escape(gB.srcName, name, sizeof name); json_escape(gB.srcUID, uid, sizeof uid);
    json_escape(detail ? detail : "", det, sizeof det);
    double fill_ms = gB.running ? cm_ring_avail(&gB.ring) * 1000.0 / gB.srcRate : 0;
    double target_ms = gB.running ? gB.rs.target * 1000.0 / gB.srcRate : 0;
    double peak_db = peak > 0 ? 20.0 * log10(peak) : -200.0;
    char rec[2100]; json_escape(mona_rec_file(), rec, sizeof rec);
    char js[6144];
    snprintf(js, sizeof js,
             "{\n  \"state\": \"%s\",\n  \"detail\": \"%s\",\n  \"pid\": %d,\n  \"updated\": %ld,\n"
             "  \"source_name\": \"%s\",\n  \"source_uid\": \"%s\",\n  \"channel\": %d,\n  \"mix_channel\": %d,\n"
             "  \"gain_db\": %.1f,\n  \"limiter\": %s,\n"
             "  \"source_rate\": %.0f,\n  \"virtual_rate\": %.0f,\n  \"source_buffer\": %u,\n  \"virtual_buffer\": %u,\n"
             "  \"fill_ms\": %.2f,\n  \"target_ms\": %.2f,\n  \"drift_correction_ppm\": %.0f,\n"
             "  \"underruns\": %u,\n  \"overruns\": %u,\n  \"resyncs\": %u,\n  \"input_peak_dbfs\": %.1f,\n"
             "  \"mic_permission\": \"%s\",\n  \"record_file\": \"%s\",\n  \"record_seconds\": %.0f\n}\n",
             state, det, (int)getpid(), (long)time(NULL), name, uid, c->channel, c->mix_channel,
             c->gain_db, c->limiter ? "true" : "false",
             gB.srcRate, gB.dstRate, gB.srcBuf, gB.dstBuf, fill_ms, target_ms, gB.rs.corr * 1e6,
             atomic_load(&gB.rs.underruns), atomic_load(&gB.overruns), atomic_load(&gB.rs.resets), peak_db,
             perm_name(perm), rec, mona_rec_seconds());
    write_file_atomic(path, js);
}

// Engine: driven by a 200 ms timer from the menu bar app (menubar.m) or by
// the headless loop below. All functions run on the main thread.

typedef struct {
    cm_config cfg;
    char cfgPath[1100];
    int64_t cfgTime;
    time_t lastStatus, silentSince, retryAfter;
    const char *state, *detail;
    char err[160];
    float peak, lastPeak;
    int perm;
} Engine;
static Engine gE;

void mona_engine_init(void) {
    mm_open_writer();
    char logp[1100]; const char *home = getenv("HOME");
    snprintf(logp, sizeof logp, "%s/Library/Logs/Mona.log", home ? home : "/tmp");
    {   // at most ~4 MB on disk: past 2 MB the log becomes Mona.log.1 (the one before is dropped) and starts over
        struct stat ls;
        if (stat(logp, &ls) == 0 && ls.st_size > 2 * 1024 * 1024) { char old[1100]; snprintf(old, sizeof old, "%s.1", logp); rename(logp, old); }
    }
    gLog = fopen(logp, "a");

    // Let the HAL deliver notifications on its own thread; we poll anyway.
    AudioObjectPropertyAddress rl = addr(kAudioHardwarePropertyRunLoop, kAudioObjectPropertyScopeGlobal);
    CFRunLoopRef none = NULL;
    AudioObjectSetPropertyData(kAudioObjectSystemObject, &rl, 0, NULL, sizeof none, &none);

    memset(&gE, 0, sizeof gE);
    gE.perm = cm_mic_status();
    if (gE.perm == 0) { logf_("requesting microphone permission"); cm_mic_request(); }
    cfg_path(gE.cfgPath, sizeof gE.cfgPath, "config.json");
    if (!cfg_load(&gE.cfg)) {
        // First run: use the current system input (if it is a real device).
        AudioObjectID d = resolve_source("");
        if (d) {
            get_str(d, kAudioDevicePropertyDeviceUID, gE.cfg.device, sizeof gE.cfg.device);
            char name[256]; get_str(d, kAudioObjectPropertyName, name, sizeof name);
            logf_("first run: using \"%s\" channel 1", name);
        }
        cfg_save(&gE.cfg);
    }
    gE.cfgTime = file_mtime(gE.cfgPath);
    gE.state = "idle"; gE.detail = "";
    logf_("mona %s bridge running (device \"%s\", channel %d, %s)", CM_VERSION, gE.cfg.device, gE.cfg.channel,
          gE.cfg.enabled ? "enabled" : "disabled");
}

// Every 25 ms: knob moves in the settings window reach the sound at once.
void mona_engine_fast(void) { chains_poll(false); ph_tick(); }

void mona_engine_tick(void) {
    int64_t mt = file_mtime(gE.cfgPath);
    bool reload = mt != gE.cfgTime, restart = false;
    if (reload) {
        cm_config old = gE.cfg;
        gE.cfgTime = mt; cfg_load(&gE.cfg); gE.retryAfter = 0;
        // Only these need a new bridge; apps, routes, mute, gate and stereo voice apply live.
        restart = strcmp(old.device, gE.cfg.device) || old.channel != gE.cfg.channel || old.mix_channel != gE.cfg.mix_channel ||
                  old.gain_db != gE.cfg.gain_db || old.limiter != gE.cfg.limiter || old.buffer_frames != gE.cfg.buffer_frames ||
                  old.enabled != gE.cfg.enabled;
        if (gB.running) bridge_live(&gE.cfg);
        logf_("config reloaded%s", restart ? "" : " (live)");
    }

    AudioObjectID mono = device_by_uid(kMonoUID), feed = device_by_uid(kFeedUID), stereo = device_by_uid(kStereoUID);
    AudioObjectID src = (mono && feed) ? resolve_source(gE.cfg.device) : kAudioObjectUnknown;
    bool wanted = gE.cfg.enabled && mono && (gE.cfg.record || gE.cfg.monitor[0] || mm_ui_wants(gMM) ||
                  get_u32(mono, kAudioDevicePropertyDeviceIsRunningSomewhere, kAudioObjectPropertyScopeGlobal, 0) ||
                   (stereo && get_u32(stereo, kAudioDevicePropertyDeviceIsRunningSomewhere, kAudioObjectPropertyScopeGlobal, 0)));
    // Recording, monitoring and an open settings window keep the bridge running even when no app has a Mona mic open.

    if (gB.running) {
        bool srcAlive = get_u32(gB.src, kAudioDevicePropertyDeviceIsAlive, kAudioObjectPropertyScopeGlobal, 0);
        bool changed = restart || !srcAlive || src != gB.src || feed != gB.feed ||
                       get_f64(gB.src, kAudioDevicePropertyNominalSampleRate, 0) != gB.srcRate ||
                       get_f64(gB.feed, kAudioDevicePropertyNominalSampleRate, 0) != gB.dstRate;
        if (!wanted || changed) bridge_stop();
    }

    if (!gE.cfg.enabled) { gE.state = "disabled"; gE.detail = "turned off by the user"; }
    else if (!mono || !feed) { gE.state = "driver-missing"; gE.detail = "Mona.driver is not loaded (run install.sh)"; }
    else if (!src) { gE.state = "source-missing"; gE.detail = "configured input device is not connected"; }
    else if (!wanted) { gE.state = "idle"; gE.detail = "waiting for an app to use Mona"; }
    else if (!gB.running) {
        if (time(NULL) >= gE.retryAfter) {
            const char *e = bridge_start(&gE.cfg, src, feed);
            if (e) { snprintf(gE.err, sizeof gE.err, "%s", e); logf_("start failed: %s", e); gE.retryAfter = time(NULL) + 5; }
            else gE.err[0] = 0;
        }
        gE.state = gB.running ? "running" : "error"; gE.detail = gE.err;
    }

    if (gB.running) {
        uint32_t bits = atomic_exchange(&gB.peakBits, 0);
        float p; memcpy(&p, &bits, 4); if (p > gE.peak) gE.peak = p;
        gE.state = "running"; gE.detail = "";
        if (p == 0.0f) {
            if (!gE.silentSince) gE.silentSince = time(NULL);
            if (time(NULL) - gE.silentSince >= 3) {
                gE.state = "running-silent";
                gE.detail = "source delivers pure zeros: check Microphone permission for Mona";
            }
        } else gE.silentSince = 0;
    } else gE.silentSince = 0;

    // Per-app sound, re-checked once a second (apps start and quit; the list is cheap to read).
    if (time(NULL) != gE.lastStatus || reload) {
        mona_apps_update(gE.cfg.apps, gB.dstRate, gB.running && gE.cfg.apps[0]);
        mona_routes_update(gE.cfg.routes);
        mona_peeks_update();
        level_check();
        mona_mon_update(gE.cfg.monitor, gB.dstRate, gB.running && gE.cfg.monitor[0]);
    }
    mona_rec_tick(gB.running && gE.cfg.record, gB.dstRate);

    if (time(NULL) != gE.lastStatus) {
        gE.perm = cm_mic_status();
        write_status(gE.state, gE.detail, &gE.cfg, gE.peak, gE.perm);
        gE.lastStatus = time(NULL); gE.lastPeak = gE.peak; gE.peak = 0;
    }
}

// Every 3 s while the card's return plays: its level next to Mona's own meters, in Mona.log, so a gap between
// what Mona shows and what the interface plays is a number (route = Mona's output for an app it plays,
// listen = the level Mona reads from an app it does not touch, mic = what the microphone sends).
// Off unless ~/.config/mona/level-check exists (looked for once a minute): it writes a line every 3 s.
static void level_check(void) {
    static time_t last, looked; static bool on;
    if (time(NULL) - looked >= 60) { looked = time(NULL); char f[1100]; cfg_path(f, sizeof f, "level-check"); on = access(f, F_OK) == 0; }
    if (!on) return;
    mona_meters *mm = gMM; uint64_t ns = mm_now();
    if (!mm || !mm->card_t || ns - mm->card_t > 400000000ull || time(NULL) - last < 3) return;
    float card = mm->card_pk > 1e-6f ? 20 * log10f(mm->card_pk) : -120;
    if (card < -60) return;
    last = time(NULL);
    char b[1024]; size_t o = 0;
    for (int i = 0; i < MM_ENTRIES && o < sizeof b - 200; i++) {
        const mm_entry *e = &mm->e[i];
        if (!e->bundle[0] || ns - e->t > 400000000ull) continue;
        o += (size_t)snprintf(b + o, sizeof b - o, " | %s %s %.1f", i < 12 ? "mix" : "route", e->bundle, e->pk > 1e-6f ? 20 * log10f(e->pk) : -120);
    }
    for (int i = 0; i < MM_PEEKS && o < sizeof b - 200; i++) {
        const mm_peek *pe = &mm->peek[i];
        if (!pe->bundle[0] || ns - pe->t > 400000000ull) continue;
        o += (size_t)snprintf(b + o, sizeof b - o, " | listen %s %.1f", pe->bundle, pe->pk > 1e-6f ? 20 * log10f(pe->pk) : -120);
    }
    logf_("level check: card %.1f dBFS%s", card, o ? b : " | no app measured by Mona");
}

void mona_engine_shutdown(void) {
    bridge_stop();
    mona_routes_stop();
    mona_peeks_stop();
    mona_mon_stop();
    mona_rec_stop();
    write_status("stopped", "", &gE.cfg, 0, cm_mic_status());
    logf_("bridge exiting");
}

// ------------------------------------------------------------------ menu bar side
//
// The menu bar UI runs in its own process and never touches audio: macOS
// attenuates audio played by a process that is a GUI application while
// another app does voice processing (Discord), which made Mona nearly silent.
// The UI reads the bridge's status.json and changes settings via config.json.

typedef struct {
    cm_config cfg;
    char state[32], srcName[256];
    double peakDb, recSeconds;
    long updated;
} UIState;
static UIState gU;

void mona_ui_poll(void) {
    cfg_load(&gU.cfg);
    char path[1100]; cfg_path(path, sizeof path, "status.json");
    gU.state[0] = 0; gU.srcName[0] = 0; gU.peakDb = -200; gU.updated = 0; gU.recSeconds = 0;
    FILE *f = fopen(path, "r");
    if (!f) return;
    char js[8192]; size_t n = fread(js, 1, sizeof js - 1, f); js[n] = 0; fclose(f);
    json_str(js, "state", gU.state, sizeof gU.state);
    json_str(js, "source_name", gU.srcName, sizeof gU.srcName);
    json_num(js, "input_peak_dbfs", &gU.peakDb);
    json_num(js, "record_seconds", &gU.recSeconds);
    double upd = 0; json_num(js, "updated", &upd); gU.updated = (long)upd;
}

const char *mona_state(void) {
    if (!gU.state[0] || time(NULL) - gU.updated > 4 || !strcmp(gU.state, "stopped")) return "stopped";
    return gU.state;
}
bool mona_enabled(void)       { return gU.cfg.enabled; }
int  mona_channel(void)       { return gU.cfg.channel; }
int  mona_mix_channel(void)   { return gU.cfg.mix_channel; }
double mona_gain(void)        { return gU.cfg.gain_db; }
bool mona_limiter(void)       { return gU.cfg.limiter; }
float mona_level_db(void) {
    if (strncmp(mona_state(), "running", 7) || gU.peakDb <= -199) return -200.0f;
    double db = gU.peakDb + gU.cfg.gain_db;           // after gain
    if (gU.cfg.limiter && db > -1) db = -1;
    return (float)(db > 0 ? 0 : db);
}
const char *mona_device(void) {
    static char name[256];
    AudioObjectID d = resolve_source(gU.cfg.device);
    if (d) { get_str(d, kAudioObjectPropertyName, name, sizeof name); return name; }
    return gU.srcName[0] ? gU.srcName : gU.cfg.device;   // not connected: show what is configured
}
const char *mona_source_uid(void) {
    static char uid[256];
    AudioObjectID d = resolve_source(gU.cfg.device);
    uid[0] = 0;
    if (d) get_str(d, kAudioDevicePropertyDeviceUID, uid, sizeof uid);
    return uid;
}

unsigned mona_device_for_uid(const char *uid) { return (unsigned)resolve_source(uid); }

int mona_list_inputs(mona_input *out, int cap) {
    AudioObjectID devs[128]; UInt32 n = list_devices(devs, 128);
    int k = 0;
    for (UInt32 i = 0; i < n && k < cap; i++) {
        UInt32 ch = input_channels(devs[i]);
        if (ch == 0 || is_ours(devs[i])) continue;
        get_str(devs[i], kAudioObjectPropertyName, out[k].name, sizeof out[k].name);
        get_str(devs[i], kAudioDevicePropertyDeviceUID, out[k].uid, sizeof out[k].uid);
        out[k].channels = (int)ch;
        out[k].float32 = input_is_float32(devs[i]);
        k++;
    }
    return k;
}

void mona_input_channel_name(const char *uid, int ch, char *out, int n) {
    out[0] = 0;
    AudioObjectID d = resolve_source(uid);
    if (d) channel_name(d, (UInt32)ch, out, (size_t)n);
}

// Settings changes: write the config; the bridge reloads it within 200 ms.
static void update_cfg(void (^change)(cm_config *c)) {
    cm_config c; cfg_load(&c);
    change(&c);
    cfg_sanitize(&c);
    cfg_save(&c);
    gU.cfg = c;
}
void mona_set_enabled(bool on) { update_cfg(^(cm_config *c) { c->enabled = on; }); }
void mona_set_source(const char *uid) {
    update_cfg(^(cm_config *c) { snprintf(c->device, sizeof c->device, "%s", uid); c->channel = 1; c->mix_channel = 0; });
}
void mona_set_channel(int ch)   { update_cfg(^(cm_config *c) { c->channel = ch; if (c->mix_channel == ch) c->mix_channel = 0; }); }
void mona_set_mix(int ch)       { update_cfg(^(cm_config *c) { c->mix_channel = ch; }); }
void mona_set_gain(double db)   { update_cfg(^(cm_config *c) { c->gain_db = db; }); }
void mona_set_limiter(bool on)  { update_cfg(^(cm_config *c) { c->limiter = on; }); }

const char *mona_apps(void)     { return gU.cfg.apps; }
const char *mona_routes(void)   { return gU.cfg.routes; }
bool mona_stereo_voice(void)    { return gU.cfg.stereo_voice; }
bool mona_muted(void)           { return gU.cfg.muted; }
void mona_set_apps(const char *spec)  { update_cfg(^(cm_config *c) { snprintf(c->apps, sizeof c->apps, "%s", spec); }); }
void mona_set_routes(const char *r)   { update_cfg(^(cm_config *c) { snprintf(c->routes, sizeof c->routes, "%s", r); }); }
void mona_set_stereo_voice(bool on)   { update_cfg(^(cm_config *c) { c->stereo_voice = on; }); }
void mona_set_muted(bool on)          { update_cfg(^(cm_config *c) { c->muted = on; }); }
bool mona_recording(void)             { return gU.cfg.record; }
// chains.conf for the UI (the bridge picks changes up within 200 ms)
void mona_chains_load(chain_file *f) {
    char path[1100]; cfg_path(path, sizeof path, "chains.conf");
    char *txt = calloc(1, 65536);
    FILE *fp = fopen(path, "r");
    if (fp) { fread(txt, 1, 65535, fp); fclose(fp); }
    chain_parse(f, txt);
    free(txt);
}
int64_t mona_chains_mtime(void) {
    char path[1100]; cfg_path(path, sizeof path, "chains.conf");
    return file_mtime(path);
}
void mona_chains_save(const chain_file *f) {
    char path[1100]; cfg_path(path, sizeof path, "chains.conf");
    char dir[1024]; cfg_dir(dir, sizeof dir); mkdir_p(dir);
    char *txt = calloc(1, 65536);
    chain_write(f, txt, 65536);
    write_file_atomic(path, txt);
    free(txt);
}
double mona_record_seconds(void)      { return gU.recSeconds; }
const char *mona_monitor(void)        { return gU.cfg.monitor; }
void mona_set_recording(bool on)      { update_cfg(^(cm_config *c) { c->record = on; }); }
void mona_set_monitor(const char *uid) { update_cfg(^(cm_config *c) { snprintf(c->monitor, sizeof c->monitor, "%s", uid); }); }
void mona_record_dir(char *out, int n) { mona_rec_dir(out, (size_t)n); }

int mona_list_outputs(mona_input *out, int cap) {
    AudioObjectID devs[128]; UInt32 n = list_devices(devs, 128);
    int k = 0;
    for (UInt32 i = 0; i < n && k < cap; i++) {
        UInt32 ch = output_channels(devs[i]);
        if (ch == 0 || is_ours(devs[i])) continue;
        char uid[256]; get_str(devs[i], kAudioDevicePropertyDeviceUID, uid, sizeof uid);
        if (strstr(uid, "CADefaultDeviceAggregate") || !strncmp(uid, "Mona", 4)) continue;
        get_str(devs[i], kAudioObjectPropertyName, out[k].name, sizeof out[k].name);
        snprintf(out[k].uid, sizeof out[k].uid, "%s", uid);
        out[k].channels = (int)ch; out[k].float32 = true;
        k++;
    }
    return k;
}

// ------------------------------------------------------------------ agent (bridge process)
//
// "mona run" is what the LaunchAgent starts: the audio bridge (no AppKit) plus
// the menu bar UI as a child process. UI exit codes: 0 = user chose Quit (the
// bridge exits too), 3 = another UI already runs (leave it), else = crash (respawn).

#include <mach-o/dyld.h>
#include <spawn.h>
#include <sys/wait.h>
extern char **environ;

static volatile sig_atomic_t gQuit = 0;
static void on_signal(int s) { (void)s; gQuit = 1; }

static pid_t spawn_ui(void) {
    char path[4096]; uint32_t sz = sizeof path;
    if (_NSGetExecutablePath(path, &sz) != 0) return 0;
    char *args[] = { path, "menubar", NULL };
    pid_t pid = 0;
    if (posix_spawn(&pid, path, NULL, NULL, args, environ) != 0) return 0;
    return pid;
}

static int cmd_run_agent(bool withUI) {
    signal(SIGTERM, on_signal); signal(SIGINT, on_signal);
    mona_engine_init();
    pid_t ui = withUI ? spawn_ui() : 0;
    int crashes = 0; time_t crashWindow = time(NULL), respawnAt = 0;
    for (unsigned it = 0; !gQuit; it++) {
        mona_engine_fast();
        if (it % 8) { usleep(25 * 1000); continue; }
        mona_engine_tick();
        if (ui > 0) {
            int st = 0;
            if (waitpid(ui, &st, WNOHANG) == ui) {
                ui = 0;
                if (WIFEXITED(st) && WEXITSTATUS(st) == 0) { logf_("quit from the menu bar"); gQuit = 1; break; }
                if (!(WIFEXITED(st) && WEXITSTATUS(st) == 3)) {
                    if (time(NULL) - crashWindow > 60) { crashWindow = time(NULL); crashes = 0; }
                    if (++crashes <= 5) { logf_("menu bar exited unexpectedly, restarting"); respawnAt = time(NULL) + 2; }
                }
            }
        } else if (withUI && respawnAt && time(NULL) >= respawnAt) { respawnAt = 0; ui = spawn_ui(); }
        usleep(25 * 1000);
    }
    if (ui > 0) { kill(ui, SIGTERM); waitpid(ui, NULL, 0); }
    mona_engine_shutdown();
    return 0;
}

// Opened from Finder/Launchpad: make sure the agent (bridge + menu bar) runs, then ask the
// menu bar to open the Mona window (again after a moment, in case the agent was just starting).
static int cmd_launch(void) {
    char cmd[512]; int uid = (int)getuid();
    snprintf(cmd, sizeof cmd, "launchctl print gui/%d/%s >/dev/null 2>&1 || launchctl bootstrap gui/%d '%s' >/dev/null 2>&1; "
             "launchctl kickstart gui/%d/%s >/dev/null 2>&1", uid, kAgentLabel, uid, kAgentPlist, uid, kAgentLabel);
    system(cmd);
    CFNotificationCenterRef dc = CFNotificationCenterGetDistributedCenter();
    for (int i = 0; i < 2; i++) {
        CFNotificationCenterPostNotification(dc, CFSTR("com.github.mona.open"), NULL, NULL, true);
        if (!i) sleep(2);
    }
    return 0;
}

// ------------------------------------------------------------------ CLI

static int cmd_list(void) {
    AudioObjectID devs[128]; UInt32 n = list_devices(devs, 128);
    int shown = 0;
    for (UInt32 i = 0; i < n; i++) {
        UInt32 ch = input_channels(devs[i]);
        if (ch == 0 || is_ours(devs[i])) continue;
        char name[256], uid[256];
        get_str(devs[i], kAudioObjectPropertyName, name, sizeof name);
        get_str(devs[i], kAudioDevicePropertyDeviceUID, uid, sizeof uid);
        printf("%s\n  uid:      %s\n  channels: %u in\n  rate:     %.0f Hz (available:",
               name, uid, ch, get_f64(devs[i], kAudioDevicePropertyNominalSampleRate, 0));
        AudioObjectPropertyAddress a = addr(kAudioDevicePropertyAvailableNominalSampleRates, kAudioObjectPropertyScopeGlobal);
        AudioValueRange r[32]; UInt32 sz = sizeof r;
        if (AudioObjectGetPropertyData(devs[i], &a, 0, NULL, &sz, r) == noErr)
            for (UInt32 k = 0; k < sz / sizeof(AudioValueRange); k++) {
                if (r[k].mMinimum == r[k].mMaximum) printf(" %.0f", r[k].mMinimum);
                else printf(" %.0f-%.0f", r[k].mMinimum, r[k].mMaximum);
            }
        printf(")\n  format:   %s\n", input_is_float32(devs[i]) ? "Float32" : "not Float32 (unsupported)");
        for (UInt32 c = 1; c <= ch; c++) {
            char cn[256]; channel_name(devs[i], c, cn, sizeof cn);
            printf("    ch %-2u %s\n", c, cn[0] ? cn : "");
        }
        shown++;
    }
    if (!shown) printf("no input devices found\n");
    return 0;
}

static void usage(void) {
    printf("mona %s - clean 1-channel virtual microphone for any audio interface\n\n"
           "usage:\n"
           "  mona list                       input devices, channels and rates\n"
           "  mona set [options]              change settings (applied live)\n"
           "      --device <name|uid>             source device (\"\" = system default input)\n"
           "      --channel <n>                   1-based input channel\n"
           "      --mix <n|off>                   also average channel n into the mono signal\n"
           "      --gain <dB>                     -60..+40\n"
           "      --limiter <on|off>              soft peak limiter at -1 dBFS\n"
           "      --buffer <256|512>              virtual device IO buffer\n"
           "  mona status                     driver, bridge and audio health\n"
           "  mona start | stop               start/stop the background bridge\n"
           "  mona meter [seconds]            record from Mona and show levels\n"
           "  mona on | off                    turn the bridge on/off (same as the menu bar switch)\n"
           "  mona update [--check]           get the latest GitHub release (asks for the password to install)\n"
           "  mona run [--headless]            run the bridge (menu bar icon unless --headless)\n", CM_VERSION);
}

static int cmd_set(int argc, char **argv) {
    cm_config c; cfg_load(&c);
    for (int i = 0; i < argc; i += 2) {
        const char *k = argv[i], *v = i + 1 < argc ? argv[i + 1] : NULL;
        if (!v) { fprintf(stderr, "missing value for %s\n", k); return 2; }
        if (!strcmp(k, "--device")) snprintf(c.device, sizeof c.device, "%s", v);
        else if (!strcmp(k, "--channel")) c.channel = atoi(v);
        else if (!strcmp(k, "--mix")) c.mix_channel = strcmp(v, "off") ? atoi(v) : 0;
        else if (!strcmp(k, "--gain")) c.gain_db = atof(v);
        else if (!strcmp(k, "--limiter")) c.limiter = !strcmp(v, "on") || !strcmp(v, "true") || !strcmp(v, "1");
        else if (!strcmp(k, "--buffer")) c.buffer_frames = atoi(v);
        else { fprintf(stderr, "unknown option %s\n", k); return 2; }
    }
    if (c.buffer_frames != 256 && c.buffer_frames != 512) { fprintf(stderr, "--buffer must be 256 or 512\n"); return 2; }
    if (c.channel < 1) { fprintf(stderr, "--channel is 1-based\n"); return 2; }
    AudioObjectID src = resolve_source(c.device);
    if (src) {
        UInt32 ch = input_channels(src);
        char name[256]; get_str(src, kAudioObjectPropertyName, name, sizeof name);
        if ((UInt32)c.channel > ch || (UInt32)c.mix_channel > ch) {
            fprintf(stderr, "\"%s\" has only %u input channels\n", name, ch); return 2;
        }
        char cn[256]; channel_name(src, (UInt32)c.channel, cn, sizeof cn);
        printf("source: %s, channel %d%s%s%s\n", name, c.channel, cn[0] ? " (" : "", cn, cn[0] ? ")" : "");
    } else {
        printf("warning: device \"%s\" is not connected now; saved anyway\n", c.device);
    }
    cfg_sanitize(&c);
    if (!cfg_save(&c)) { perror("save config"); return 1; }
    printf("saved: device=\"%s\" channel=%d mix=%d gain=%.1f dB limiter=%s buffer=%d\n",
           c.device, c.channel, c.mix_channel, c.gain_db, c.limiter ? "on" : "off", c.buffer_frames);
    return 0;
}

static bool agent_loaded(void) {
    char cmd[256]; snprintf(cmd, sizeof cmd, "launchctl print gui/%d/%s >/dev/null 2>&1", (int)getuid(), kAgentLabel);
    return system(cmd) == 0;
}

static int cmd_status(void) {
    cm_config c; bool have = cfg_load(&c);
    AudioObjectID mono = device_by_uid(kMonoUID), feed = device_by_uid(kFeedUID);
    printf("driver:  %s\n", mono && feed ? "loaded (Mona + Feed)" : mono ? "partial (Feed missing)" : "NOT loaded");
    if (mono) printf("mono:    %u input ch, %.0f Hz, in use: %s\n", input_channels(mono),
                     get_f64(mono, kAudioDevicePropertyNominalSampleRate, 0),
                     get_u32(mono, kAudioDevicePropertyDeviceIsRunningSomewhere, kAudioObjectPropertyScopeGlobal, 0) ? "yes" : "no");
    printf("agent:   %s\n", agent_loaded() ? "loaded" : "not loaded");
    printf("config:  %s device=\"%s\" channel=%d mix=%d gain=%.1f dB limiter=%s buffer=%d\n",
           have ? "" : "(defaults)", c.device, c.channel, c.mix_channel, c.gain_db, c.limiter ? "on" : "off", c.buffer_frames);
    char path[1100]; cfg_path(path, sizeof path, "status.json");
    FILE *f = fopen(path, "r");
    if (f) {
        char js[4096]; size_t n = fread(js, 1, sizeof js - 1, f); js[n] = 0; fclose(f);
        double upd = 0; json_num(js, "updated", &upd);
        long age = (long)(time(NULL) - (time_t)upd);
        printf("bridge:  (status %lds old%s)\n%s", age, age > 5 ? ", bridge is probably not running" : "", js);
    } else printf("bridge:  no status yet\n");
    return 0;
}

static int cmd_start(void) {
    if (access(kAgentPlist, R_OK) != 0) { fprintf(stderr, "%s not found: run install.sh first\n", kAgentPlist); return 1; }
    char cmd[512]; int uid = (int)getuid();
    if (!agent_loaded()) {
        snprintf(cmd, sizeof cmd, "launchctl bootstrap gui/%d '%s'", uid, kAgentPlist);
        if (system(cmd) != 0) { fprintf(stderr, "launchctl bootstrap failed\n"); return 1; }
    }
    snprintf(cmd, sizeof cmd, "launchctl kickstart gui/%d/%s", uid, kAgentLabel);
    system(cmd);
    printf("bridge started\n");
    return 0;
}

static int cmd_stop(void) {
    if (!agent_loaded()) { printf("bridge is not running\n"); return 0; }
    char cmd[256]; snprintf(cmd, sizeof cmd, "launchctl bootout gui/%d/%s", (int)getuid(), kAgentLabel);
    int r = system(cmd);
    printf(r == 0 ? "bridge stopped (starts again at next login; use uninstall.sh to remove)\n" : "launchctl bootout failed\n");
    return r == 0 ? 0 : 1;
}

// meter: record Mona like Discord would and report levels/dropouts.
static _Atomic uint32_t mPeak, mSumBits, mFrames, mZeroBlocks, mBlocks;
static OSStatus meter_proc(AudioObjectID dev, const AudioTimeStamp *now, const AudioBufferList *in,
                           const AudioTimeStamp *inTime, AudioBufferList *out, const AudioTimeStamp *outTime, void *ctx) {
    (void)dev; (void)now; (void)inTime; (void)out; (void)outTime; (void)ctx;
    if (!in || !in->mNumberBuffers || !in->mBuffers[0].mData) return noErr;
    const float *x = in->mBuffers[0].mData;
    UInt32 n = in->mBuffers[0].mDataByteSize / sizeof(float);
    float pk = 0; double sum = 0; bool allZero = true;
    for (UInt32 i = 0; i < n; i++) { float a = fabsf(x[i]); if (a > pk) pk = a; sum += (double)x[i] * x[i]; if (x[i] != 0) allZero = false; }
    uint32_t pb; memcpy(&pb, &pk, 4);
    uint32_t cur = atomic_load(&mPeak); float cf; memcpy(&cf, &cur, 4);
    if (pk > cf) atomic_store(&mPeak, pb);
    float s = (float)sum; uint32_t sb = atomic_load(&mSumBits); float so; memcpy(&so, &sb, 4); so += s; memcpy(&sb, &so, 4);
    atomic_store(&mSumBits, sb);
    atomic_fetch_add(&mFrames, n); atomic_fetch_add(&mBlocks, 1);
    if (allZero) atomic_fetch_add(&mZeroBlocks, 1);
    return noErr;
}

static int cmd_meter(int seconds) {
    AudioObjectID mono = device_by_uid(kMonoUID);
    if (!mono) { fprintf(stderr, "Mona not found: is the driver installed?\n"); return 1; }
    AudioDeviceIOProcID pid = NULL;
    if (AudioDeviceCreateIOProcID(mono, meter_proc, NULL, &pid) != noErr || AudioDeviceStart(mono, pid) != noErr) {
        fprintf(stderr, "cannot record from Mona\n"); return 1;
    }
    printf("recording Mona for %d s (speak into the selected channel)\n", seconds);
    printf("  time   peak dBFS   rms dBFS   silent blocks\n");
    for (int t = 0; t < seconds * 2; t++) {
        usleep(500 * 1000);
        uint32_t pb = atomic_exchange(&mPeak, 0), sb = atomic_exchange(&mSumBits, 0);
        uint32_t fr = atomic_exchange(&mFrames, 0), zb = atomic_exchange(&mZeroBlocks, 0), bl = atomic_exchange(&mBlocks, 0);
        float pk, sum; memcpy(&pk, &pb, 4); memcpy(&sum, &sb, 4);
        double rms = fr ? sqrt(sum / fr) : 0;
        printf("  %4.1fs  %8.1f   %8.1f   %u/%u\n", (t + 1) * 0.5,
               pk > 0 ? 20 * log10(pk) : -200.0, rms > 0 ? 20 * log10(rms) : -200.0, zb, bl);
        fflush(stdout);
    }
    AudioDeviceStop(mono, pid); AudioDeviceDestroyIOProcID(mono, pid);
    return 0;
}

int main(int argc, char **argv) {
    // Launched from Finder/Launchpad: no arguments (or an old-style -psn_ one), no terminal.
    if (argc < 2 || !strncmp(argv[1], "-psn", 4)) {
        if (!isatty(STDIN_FILENO)) return cmd_launch();
        usage(); return 0;
    }
    const char *c = argv[1];
    if (!strcmp(c, "list"))   return cmd_list();
    if (!strcmp(c, "set"))    return cmd_set(argc - 2, argv + 2);
    if (!strcmp(c, "status")) return cmd_status();
    if (!strcmp(c, "start"))  return cmd_start();
    if (!strcmp(c, "stop"))   return cmd_stop();
    if (!strcmp(c, "run"))    return cmd_run_agent(!(argc > 2 && !strcmp(argv[2], "--headless")));
    if (!strcmp(c, "menubar")) return mona_menubar_main();
    if (!strcmp(c, "update")) { extern int mona_update_cli(int, char **); return mona_update_cli(argc, argv); }
    if (!strcmp(c, "scope"))   return mona_scope_main();
    if (!strcmp(c, "on") || !strcmp(c, "off")) { mona_set_enabled(!strcmp(c, "on")); printf("Mona %s\n", strcmp(c, "on") ? "off" : "on"); return 0; }
    if (!strcmp(c, "meter"))  return cmd_meter(argc > 2 ? atoi(argv[2]) : 10);
    if (!strcmp(c, "settings")) { extern int mona_settings_main(const char *); return mona_settings_main(argc > 2 ? argv[2] : "voice"); }
    if (!strcmp(c, "routes")) {                     // diagnostics: the routes the bridge would run now (no audio)
        chains_poll(true); cm_config cf; cfg_load(&cf);
        printf("%s\n", mona_routes_effective(cf.routes));
        return 0;
    }
    if (!strcmp(c, "menu-test")) { extern int mona_menu_test(void); return mona_menu_test(); }
    if (!strcmp(c, "menu-dump")) { extern int mona_menu_dump(const char *); return mona_menu_dump(argc > 2 ? argv[2] : NULL); }
    if (!strcmp(c, "version") || !strcmp(c, "--version")) { printf("%s\n", CM_VERSION); return 0; }
    usage();
    return strcmp(c, "help") && strcmp(c, "-h") && strcmp(c, "--help") ? 2 : 0;
}
