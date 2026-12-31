// extras.c - recording Mona Stereo to a WAV file, and "hear yourself" monitoring.
// Both are fed from the Feed IOProc (main.c) through lock-free rings; files and devices
// are handled on the engine thread.
#include <CoreAudio/CoreAudio.h>
#include <CoreFoundation/CoreFoundation.h>
#include <pwd.h>
#include <stdio.h>
#include <sys/stat.h>
#include <time.h>
#include <unistd.h>
#include "dsp.h"
#include "extras.h"

void logf_ext(const char *fmt, ...);   // main.c

// ------------------------------------------------------------------ recording

static struct {
    cm_ring ring;                 // interleaved L/R
    _Atomic bool on;
    FILE *f;
    uint64_t frames;
    double rate;
    time_t lastHeader;
    char path[1024];
} gRec;

void mona_rec_push(const float *lr, uint32_t n) {
    if (!atomic_load_explicit(&gRec.on, memory_order_acquire)) return;
    cm_ring_write(&gRec.ring, lr, 2 * n);   // always even, so L/R pairs never split
}

static void wav_header(FILE *f, double rate, uint64_t frames) {
    uint32_t data = (uint32_t)(frames * 8 > 0xFFFFFFF0u ? 0xFFFFFFF0u : frames * 8);
    uint32_t sr = (uint32_t)rate, br = sr * 8, riff = 36 + 14 + data;   // + fact chunk (12) + 2 cbSize
    uint8_t h[58]; uint8_t *p = h;
#define U32(v) do { uint32_t _v = (v); memcpy(p, &_v, 4); p += 4; } while (0)
#define U16(v) do { uint16_t _v = (v); memcpy(p, &_v, 2); p += 2; } while (0)
    memcpy(p, "RIFF", 4); p += 4; U32(riff); memcpy(p, "WAVE", 4); p += 4;
    memcpy(p, "fmt ", 4); p += 4; U32(18); U16(3); U16(2); U32(sr); U32(br); U16(8); U16(32); U16(0);
    memcpy(p, "fact", 4); p += 4; U32(4); U32((uint32_t)frames);
    memcpy(p, "data", 4); p += 4; U32(data);
#undef U32
#undef U16
    long pos = ftell(f);
    fseek(f, 0, SEEK_SET); fwrite(h, 1, sizeof h, f); fflush(f);
    if (pos > (long)sizeof h) fseek(f, pos, SEEK_SET);
}

static void rec_drain(void) {
    float buf[8192];
    for (;;) {
        uint32_t n = cm_ring_avail(&gRec.ring) & ~1u;
        if (!n) break;
        if (n > 8192) n = 8192;
        for (uint32_t i = 0; i < n; i++) buf[i] = cm_ring_pop(&gRec.ring);
        fwrite(buf, sizeof(float), n, gRec.f);
        gRec.frames += n / 2;
    }
}

static void rec_close(void) {
    if (!gRec.f) return;
    atomic_store(&gRec.on, false);
    usleep(20000);
    rec_drain();
    wav_header(gRec.f, gRec.rate, gRec.frames);
    fclose(gRec.f); gRec.f = NULL;
    cm_ring_free(&gRec.ring);
    logf_ext("recording saved: %s (%.1f s)", gRec.path, gRec.frames / gRec.rate);
}

void mona_rec_dir(char *out, size_t n) {
    const char *home = getenv("HOME");
    if (!home || !home[0]) { struct passwd *pw = getpwuid(getuid()); home = pw ? pw->pw_dir : "/tmp"; }
    snprintf(out, n, "%s/Music/Mona", home);
}

void mona_rec_tick(bool want, double rate) {
    if (gRec.f && (!want || rate != gRec.rate)) rec_close();
    if (want && !gRec.f && rate > 0) {
        char dir[900]; mona_rec_dir(dir, sizeof dir);
        char music[900]; snprintf(music, sizeof music, "%.*s", (int)(strrchr(dir, '/') - dir), dir);
        mkdir(music, 0755); mkdir(dir, 0755);
        char ts[64]; time_t t = time(NULL); strftime(ts, sizeof ts, "%Y-%m-%d %H-%M-%S", localtime(&t));
        snprintf(gRec.path, sizeof gRec.path, "%s/Mona %s.wav", dir, ts);
        if (!cm_ring_init(&gRec.ring, 1u << 21)) return;          // ~21 s of stereo at 48 kHz
        gRec.f = fopen(gRec.path, "wb");
        if (!gRec.f) { cm_ring_free(&gRec.ring); logf_ext("cannot create %s", gRec.path); return; }
        gRec.rate = rate; gRec.frames = 0; gRec.lastHeader = time(NULL);
        wav_header(gRec.f, rate, 0);
        fseek(gRec.f, 58, SEEK_SET);
        atomic_store(&gRec.on, true);
        logf_ext("recording to %s", gRec.path);
    }
    if (gRec.f) {
        rec_drain();
        if (time(NULL) != gRec.lastHeader) { wav_header(gRec.f, gRec.rate, gRec.frames); gRec.lastHeader = time(NULL); }
    }
}

const char *mona_rec_file(void) { return gRec.f ? gRec.path : ""; }
double mona_rec_seconds(void) { return gRec.f ? gRec.frames / gRec.rate : 0; }
void mona_rec_stop(void) { rec_close(); }

// ------------------------------------------------------------------ monitoring

static struct {
    AudioObjectID dev;
    AudioDeviceIOProcID proc;
    cm_ring ring;
    cm_resampler rs;
    _Atomic bool on;
    double srcRate;
    char uid[256];
} gMon;

void mona_mon_push(const float *v, uint32_t n) {
    if (atomic_load_explicit(&gMon.on, memory_order_acquire)) cm_ring_write(&gMon.ring, v, n);
}

static OSStatus mon_proc(AudioObjectID dev, const AudioTimeStamp *now, const AudioBufferList *in, const AudioTimeStamp *it,
                         AudioBufferList *out, const AudioTimeStamp *ot, void *ctx) {
    (void)dev; (void)now; (void)in; (void)it; (void)ot; (void)ctx;
    if (!out || !out->mNumberBuffers) return noErr;
    for (UInt32 b = 0; b < out->mNumberBuffers; b++) if (out->mBuffers[b].mData) memset(out->mBuffers[b].mData, 0, out->mBuffers[b].mDataByteSize);
    AudioBuffer *ob = &out->mBuffers[0];
    UInt32 nch = ob->mNumberChannels ? ob->mNumberChannels : 1, frames = ob->mDataByteSize / (4 * nch);
    float *dst = ob->mData, tmp[1024];
    if (!dst) return noErr;
    for (UInt32 done = 0; done < frames;) {
        UInt32 n = frames - done; if (n > 1024) n = 1024;
        cm_rs_pull(&gMon.rs, &gMon.ring, tmp, n);
        for (UInt32 i = 0; i < n; i++) {
            float *f = dst + (size_t)(done + i) * nch;
            f[0] = tmp[i]; if (nch > 1) f[1] = tmp[i];
        }
        done += n;
    }
    // non-interleaved devices: right channel in the second buffer
    if (out->mNumberBuffers > 1 && ob->mNumberChannels == 1 && out->mBuffers[1].mData)
        memcpy(out->mBuffers[1].mData, dst, (out->mBuffers[1].mDataByteSize < ob->mDataByteSize ? out->mBuffers[1].mDataByteSize : ob->mDataByteSize));
    return noErr;
}

static AudioObjectID dev_for_uid(const char *uid) {
    CFStringRef u = CFStringCreateWithCString(NULL, uid, kCFStringEncodingUTF8);
    AudioObjectPropertyAddress a = {kAudioHardwarePropertyTranslateUIDToDevice, kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain};
    AudioObjectID d = 0; UInt32 z = sizeof d;
    if (AudioObjectGetPropertyData(kAudioObjectSystemObject, &a, sizeof u, &u, &z, &d)) d = 0;
    CFRelease(u);
    return d;
}

void mona_mon_stop(void) {
    if (!gMon.dev) return;
    atomic_store(&gMon.on, false);
    AudioDeviceStop(gMon.dev, gMon.proc); AudioDeviceDestroyIOProcID(gMon.dev, gMon.proc);
    cm_ring_free(&gMon.ring);
    logf_ext("monitoring stopped");
    gMon.dev = 0; gMon.proc = NULL; gMon.uid[0] = 0;
}

static char gMonFailed[256];   // a device that refused; retried only when the choice changes

void mona_mon_update(const char *uid, double srcRate, bool want) {
    AudioObjectID d = (want && uid[0]) ? dev_for_uid(uid) : 0;
    if (!want || strcmp(uid, gMonFailed)) gMonFailed[0] = 0;
    if (gMon.dev && (gMon.dev != d || srcRate != gMon.srcRate)) mona_mon_stop();
    if (gMon.dev || !d || gMonFailed[0]) return;
    AudioObjectPropertyAddress ra = {kAudioDevicePropertyNominalSampleRate, kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain};
    Float64 rate = 48000; UInt32 z = sizeof rate; AudioObjectGetPropertyData(d, &ra, 0, NULL, &z, &rate);
    AudioObjectPropertyAddress ba = {kAudioDevicePropertyBufferFrameSize, kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain};
    UInt32 buf = 512; z = sizeof buf; AudioObjectGetPropertyData(d, &ba, 0, NULL, &z, &buf);
    if (!cm_ring_init(&gMon.ring, 32768)) return;
    // cushion in source frames: one device block + one feed block, x1.5, + 2 ms
    cm_rs_init(&gMon.rs, srcRate, rate, 1.5 * (buf * srcRate / rate + 256) + 0.002 * srcRate);
    gMon.proc = NULL;
    if (AudioDeviceCreateIOProcID(d, mon_proc, NULL, &gMon.proc) || AudioDeviceStart(d, gMon.proc)) {
        if (gMon.proc) AudioDeviceDestroyIOProcID(d, gMon.proc);
        gMon.proc = NULL; cm_ring_free(&gMon.ring);
        snprintf(gMonFailed, sizeof gMonFailed, "%s", uid);
        logf_ext("monitoring failed on %s", uid);
        return;
    }
    gMon.dev = d; gMon.srcRate = srcRate; snprintf(gMon.uid, sizeof gMon.uid, "%s", uid);
    atomic_store(&gMon.on, true);
    logf_ext("monitoring on %s (%.0f Hz, buf %u)", uid, rate, buf);
}
