// plughost.c - hosting Audio Unit effects in the bridge (see plughost.h).
#include "plughost.h"
#include "config.h"
#include "meters.h"
#include <AudioToolbox/AudioToolbox.h>
#include <CoreFoundation/CoreFoundation.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <time.h>

void logf_ext(const char *fmt, ...);

#define PH_MAXF 4096

typedef struct {
    AudioUnit u;
    uint32_t id; int idx;           // plugin id, index in the chain entry
    _Atomic int on;
    _Atomic int pos;                 // built-in stages before it (chain_plug.pos); changes in place, like on
    int ch;                          // channels the unit runs with
    float *in[2], *out[2];
    AudioBufferList *abl;
    Float64 sampleTime;
    int64_t stateTime;               // mtime of the state file last loaded
} ph_unit;

struct ph_chain { int n; ph_unit *units[CHAIN_PLUGS]; double retiredAt; ph_chain *next; };

static ph_holder *gHolders[64];
static int gNH;
static ph_chain *gRetired;

static double now_s(void) { return (double)clock_gettime_nsec_np(CLOCK_UPTIME_RAW) / 1e9; }
static int64_t mtime_ns(const char *p) { struct stat st; if (stat(p, &st)) return 0; return (int64_t)st.st_mtimespec.tv_sec * 1000000000LL + st.st_mtimespec.tv_nsec; }

void ph_state_path(uint32_t id, char *out, size_t n) {
    char d[1024]; cfg_dir(d, sizeof d);
    snprintf(out, n, "%s/plugins/%08x.plist", d, id);
}

static void load_state(ph_unit *pu) {
    char p[1200]; ph_state_path(pu->id, p, sizeof p);
    int64_t mt = mtime_ns(p);
    pu->stateTime = mt;
    if (!mt) return;
    FILE *f = fopen(p, "rb"); if (!f) return;
    fseek(f, 0, SEEK_END); long sz = ftell(f); fseek(f, 0, SEEK_SET);
    if (sz <= 0 || sz > 64 << 20) { fclose(f); return; }
    UInt8 *buf = malloc((size_t)sz);
    size_t got = fread(buf, 1, (size_t)sz, f); fclose(f);
    CFDataRef data = CFDataCreate(NULL, buf, (CFIndex)got); free(buf);
    CFPropertyListRef pl = CFPropertyListCreateWithData(NULL, data, kCFPropertyListImmutable, NULL, NULL);
    CFRelease(data);
    if (!pl) return;
    OSStatus st = AudioUnitSetProperty(pu->u, kAudioUnitProperty_ClassInfo, kAudioUnitScope_Global, 0, &pl, sizeof pl);
    CFRelease(pl);
    if (st) logf_ext("plugin %08x: state not accepted (%d)", pu->id, (int)st);
}

static OSStatus ph_input(void *ref, AudioUnitRenderActionFlags *fl, const AudioTimeStamp *ts, UInt32 bus, UInt32 n, AudioBufferList *io) {
    (void)fl; (void)ts; (void)bus;
    ph_unit *pu = ref;
    for (UInt32 b = 0; b < io->mNumberBuffers; b++) {
        float *src = pu->in[b < 2 ? b : 1];
        if (!io->mBuffers[b].mData) io->mBuffers[b].mData = src;
        else memcpy(io->mBuffers[b].mData, src, n * sizeof(float));
        io->mBuffers[b].mDataByteSize = n * sizeof(float);
    }
    return noErr;
}

static void unit_free(ph_unit *pu) {
    if (!pu) return;
    if (pu->u) { AudioUnitUninitialize(pu->u); AudioComponentInstanceDispose(pu->u); }
    for (int i = 0; i < 2; i++) { free(pu->in[i]); free(pu->out[i]); }
    free(pu->abl); free(pu);
}

static ph_unit *unit_new(const chain_plug *pl, int idx, double rate, int want) {
    AudioComponentDescription d = {pl->type, pl->sub, pl->manu, 0, 0};
    AudioComponent comp = AudioComponentFindNext(NULL, &d);
    if (!comp) { logf_ext("plugin %08x not installed", pl->id); return NULL; }
    ph_unit *pu = calloc(1, sizeof *pu);
    if (AudioComponentInstanceNew(comp, &pu->u)) { logf_ext("plugin %08x: cannot open", pl->id); pu->u = NULL; unit_free(pu); return NULL; }
    UInt32 maxF = PH_MAXF;
    AudioUnitSetProperty(pu->u, kAudioUnitProperty_MaximumFramesPerSlice, kAudioUnitScope_Global, 0, &maxF, sizeof maxF);
    for (int c = want; c <= 2 && !pu->ch; c++) {
        AudioStreamBasicDescription f = {rate, kAudioFormatLinearPCM, kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked | kAudioFormatFlagIsNonInterleaved,
                                         4, 1, 4, (UInt32)c, 32, 0};
        if (!AudioUnitSetProperty(pu->u, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Input, 0, &f, sizeof f) &&
            !AudioUnitSetProperty(pu->u, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Output, 0, &f, sizeof f)) pu->ch = c;
    }
    if (!pu->ch) { logf_ext("plugin %08x: no mono/stereo float format", pl->id); unit_free(pu); return NULL; }
    AURenderCallbackStruct cb = {ph_input, pu};
    AudioUnitSetProperty(pu->u, kAudioUnitProperty_SetRenderCallback, kAudioUnitScope_Input, 0, &cb, sizeof cb);
    if (AudioUnitInitialize(pu->u)) { logf_ext("plugin %08x: initialise failed", pl->id); unit_free(pu); return NULL; }
    for (int i = 0; i < 2; i++) { pu->in[i] = calloc(PH_MAXF, sizeof(float)); pu->out[i] = calloc(PH_MAXF, sizeof(float)); }
    pu->abl = calloc(1, sizeof(AudioBufferList) + sizeof(AudioBuffer));
    pu->id = pl->id; pu->idx = idx; atomic_store(&pu->on, pl->on);
    load_state(pu);
    return pu;
}

static void retire(ph_chain *c) {
    if (!c) return;
    c->retiredAt = now_s(); c->next = gRetired; gRetired = c;
}

static void reg(ph_holder *h) {
    for (int i = 0; i < gNH; i++) if (gHolders[i] == h) return;
    if (gNH < 64) gHolders[gNH++] = h;
}
static void unreg(ph_holder *h) {
    for (int i = 0; i < gNH; i++) if (gHolders[i] == h) { gHolders[i] = gHolders[--gNH]; return; }
}

void ph_update(ph_holder *h, const chain_entry *e, double rate, int nch) {
    uint64_t sig = (e && e->nplug) ? chain_plug_sig(e) ^ ((uint64_t)rate << 8) ^ (uint64_t)nch : 0;
    ph_chain *c = atomic_load(&h->cur);
    if (sig == h->sig) {                                  // same plugins: only the switches may have changed
        if (c) for (int i = 0; i < c->n; i++) { atomic_store(&c->units[i]->on, e->plug[c->units[i]->idx].on); atomic_store(&c->units[i]->pos, e->plug[c->units[i]->idx].pos); }
        return;
    }
    h->sig = sig;
    ph_chain *nc = NULL;
    if (sig) {
        reg(h);
        nc = calloc(1, sizeof *nc);
        for (int i = 0; i < e->nplug; i++) {
            ph_unit *pu = unit_new(&e->plug[i], i, rate, nch);
            if (pu) { atomic_store(&pu->pos, e->plug[i].pos); nc->units[nc->n++] = pu; }
        }
        logf_ext("plugins for %s: %d of %d loaded (%d ch @ %.0f Hz)", e->name, nc->n, e->nplug, nch, rate);
    } else unreg(h);
    atomic_store_explicit(&h->cur, nc, memory_order_release);
    retire(c);
}

void ph_release(ph_holder *h) {
    ph_chain *c = atomic_exchange(&h->cur, NULL);
    h->sig = 0; unreg(h);
    retire(c);
}

// The plugins at one place of the chain (pos < 0: all of them), in their order, in place.
static void process_at(ph_chain *c, float *const *io, int nch, uint32_t n, int at) {
    for (uint32_t off = 0; off < n; off += PH_MAXF) {
        uint32_t m = n - off < PH_MAXF ? n - off : PH_MAXF;
        for (int k = 0; k < c->n; k++) {
            ph_unit *pu = c->units[k];
            if (!atomic_load_explicit(&pu->on, memory_order_relaxed)) continue;
            if (at >= 0 && atomic_load_explicit(&pu->pos, memory_order_relaxed) != at) continue;
            memcpy(pu->in[0], io[0] + off, m * sizeof(float));
            memcpy(pu->in[1], io[nch > 1 ? 1 : 0] + off, m * sizeof(float));
            pu->abl->mNumberBuffers = (UInt32)pu->ch;
            for (int b = 0; b < pu->ch; b++) {
                pu->abl->mBuffers[b].mNumberChannels = 1;
                pu->abl->mBuffers[b].mData = pu->out[b];
                pu->abl->mBuffers[b].mDataByteSize = m * sizeof(float);
            }
            AudioTimeStamp ts; memset(&ts, 0, sizeof ts);
            ts.mSampleTime = pu->sampleTime; ts.mFlags = kAudioTimeStampSampleTimeValid;
            AudioUnitRenderActionFlags fl = 0;
            pu->sampleTime += m;
            if (AudioUnitRender(pu->u, &fl, &ts, 0, m, pu->abl) != noErr) continue;
            const float *L = pu->abl->mBuffers[0].mData, *R = pu->ch > 1 ? pu->abl->mBuffers[1].mData : L;
            if (nch == 1) {
                if (pu->ch > 1) for (uint32_t i = 0; i < m; i++) io[0][off + i] = 0.5f * (L[i] + R[i]);
                else memcpy(io[0] + off, L, m * sizeof(float));
            } else {
                memcpy(io[0] + off, L, m * sizeof(float));
                memcpy(io[1] + off, R, m * sizeof(float));
            }
        }
    }
}

void ph_process(ph_holder *h, float *const *io, int nch, uint32_t n) {
    ph_chain *c = atomic_load_explicit(&h->cur, memory_order_acquire);
    if (c && c->n) process_at(c, io, nch, n, -1);
}

// The built-in chain and the plugins in one order: the places between plugins run sample by sample, each
// plugin on the whole block where it stands. With no plugins this is the chain alone.
static uint32_t places_used(ph_chain *c) {                 // bit k: some plugin that is on stands at place k
    uint32_t m = 0;
    for (int k = 0; c && k < c->n; k++) if (atomic_load_explicit(&c->units[k]->on, memory_order_relaxed)) m |= 1u << atomic_load_explicit(&c->units[k]->pos, memory_order_relaxed);
    return m;
}
void ph_chain_mono(ph_holder *h, const chain_coefs *cc, chain_state *s, float *x, uint32_t n) {
    ph_chain *c = atomic_load_explicit(&h->cur, memory_order_acquire);
    uint32_t used = c && c->n ? places_used(c) : 0;
    int from = 0;
    for (int at = 0; at <= CHAIN_STAGES; at++) {
        if (at < CHAIN_STAGES && !(used & (1u << at))) continue;
        if (at > from) for (uint32_t i = 0; i < n; i++) x[i] = chain_run_range(cc, s, x[i], from, at);
        from = at;
        if (used & (1u << at)) { float *io[1] = {x}; process_at(c, io, 1, n, at); }
    }
}
void ph_chain_stereo(ph_holder *h, const chain_coefs *cc, chain_state *sl, chain_state *sr, float *l, float *r, uint32_t n) {
    ph_chain *c = atomic_load_explicit(&h->cur, memory_order_acquire);
    uint32_t used = c && c->n ? places_used(c) : 0;
    int from = 0;
    for (int at = 0; at <= CHAIN_STAGES; at++) {
        if (at < CHAIN_STAGES && !(used & (1u << at))) continue;
        if (at > from || at == CHAIN_STAGES) for (uint32_t i = 0; i < n; i++) chain_run2_range(cc, sl, sr, &l[i], &r[i], from, at);
        from = at;
        if (used & (1u << at)) { float *io[2] = {l, r}; process_at(c, io, 2, n, at); }
    }
}

void ph_tick(void) {
    if (gNH) CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0, true);   // some plugins post work to the main run loop
    mona_meters *mm = gMM;
    static uint32_t r; static bool started;
    if (mm) {                                             // parameter moves from the plugin windows
        uint32_t w = atomic_load_explicit(&mm->cmd_w, memory_order_acquire);
        if (!started) { r = w; started = true; }
        if (w - r > MM_CMDS) r = w - MM_CMDS;
        for (; r != w; r++) {
            mm_cmd c = mm->cmd[r % MM_CMDS];
            for (int i = 0; i < gNH; i++) {
                ph_chain *ch = atomic_load(&gHolders[i]->cur);
                for (int k = 0; ch && k < ch->n; k++)
                    if (ch->units[k]->id == c.id) AudioUnitSetParameter(ch->units[k]->u, c.param, c.scope, c.element, c.value, 0);
            }
        }
    }
    static double lastState;                              // full state saved by a plugin window
    double t = now_s();
    if (t - lastState > 0.5) {
        lastState = t;
        for (int i = 0; i < gNH; i++) {
            ph_chain *ch = atomic_load(&gHolders[i]->cur);
            for (int k = 0; ch && k < ch->n; k++) {
                ph_unit *pu = ch->units[k];
                char p[1200]; ph_state_path(pu->id, p, sizeof p);
                int64_t mt = mtime_ns(p);
                if (mt && mt != pu->stateTime) load_state(pu);
            }
        }
    }
    for (ph_chain **pp = &gRetired; *pp;) {               // dispose of chains no IOProc can still be in
        ph_chain *c = *pp;
        if (t - c->retiredAt > 1.5) {
            *pp = c->next;
            for (int k = 0; k < c->n; k++) unit_free(c->units[k]);
            free(c);
        } else pp = &c->next;
    }
}
