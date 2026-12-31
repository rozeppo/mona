// Loads the built Mona.driver outside coreaudiod with a mock host and
// checks what the HAL would see: devices, channel counts, formats, hidden
// feed, sample-rate change and the Feed -> Mono loopback.
#include <CoreAudio/AudioServerPlugIn.h>
#include <dlfcn.h>
#include <stdio.h>
#include <string.h>

static int fails = 0;
#define CHECK(c, ...) do { if (c) printf("PASS  "); else { printf("FAIL  "); fails++; } printf(__VA_ARGS__); printf("\n"); } while (0)

static AudioObjectID reqDev[8]; static UInt64 reqAct[8]; static int reqN = 0;
static OSStatus h_changed(AudioServerPlugInHostRef h, AudioObjectID o, UInt32 n, const AudioObjectPropertyAddress *a) { (void)h;(void)o;(void)n;(void)a; return 0; }
static OSStatus h_copy(AudioServerPlugInHostRef h, CFStringRef k, CFPropertyListRef *d) { (void)h;(void)k; *d = NULL; return 0; }
static OSStatus h_write(AudioServerPlugInHostRef h, CFStringRef k, CFPropertyListRef d) { (void)h;(void)k;(void)d; return 0; }
static OSStatus h_delete(AudioServerPlugInHostRef h, CFStringRef k) { (void)h;(void)k; return 0; }
static OSStatus h_request(AudioServerPlugInHostRef h, AudioObjectID dev, UInt64 act, void *info) {
    (void)h; (void)info; if (reqN < 8) { reqDev[reqN] = dev; reqAct[reqN] = act; reqN++; } return 0;
}
static AudioServerPlugInHostInterface host = { h_changed, h_copy, h_write, h_delete, h_request };

static AudioServerPlugInDriverInterface **D;
static AudioObjectPropertyAddress A(AudioObjectPropertySelector s, AudioObjectPropertyScope sc) {
    AudioObjectPropertyAddress a = { s, sc, kAudioObjectPropertyElementMain }; return a;
}
static OSStatus get(AudioObjectID o, AudioObjectPropertySelector s, AudioObjectPropertyScope sc, void *out, UInt32 *sz) {
    AudioObjectPropertyAddress a = A(s, sc);
    return (*D)->GetPropertyData(D, o, 0, &a, 0, NULL, *sz, sz, out);
}
static UInt32 u32(AudioObjectID o, AudioObjectPropertySelector s, AudioObjectPropertyScope sc) {
    UInt32 v = 0xFFFFFFFF, sz = sizeof v; get(o, s, sc, &v, &sz); return v;
}
static void str(AudioObjectID o, AudioObjectPropertySelector s, char *out) {
    CFStringRef v = NULL; UInt32 sz = sizeof v; out[0] = 0;
    if (get(o, s, kAudioObjectPropertyScopeGlobal, &v, &sz) == 0 && v) CFStringGetCString(v, out, 256, kCFStringEncodingUTF8);
}

int main(int argc, char **argv) {
    char path[1024]; snprintf(path, sizeof path, "%s/Contents/MacOS/Mona", argc > 1 ? argv[1] : "build.noindex/Mona.driver");
    void *lib = dlopen(path, RTLD_NOW | RTLD_LOCAL);
    CHECK(lib != NULL, "dlopen %s", path);
    if (!lib) return 1;
    void *(*create)(CFAllocatorRef, CFUUIDRef) = dlsym(lib, "Mona_Create");
    CHECK(create != NULL, "factory Mona_Create exported (matches Info.plist)");
    CHECK(create(NULL, kAudioServerPlugInTypeUUID) != NULL, "factory accepts AudioServerPlugIn type");
    void *ref = create(NULL, kAudioServerPlugInTypeUUID);
    void *iface = NULL;
    (*(AudioServerPlugInDriverInterface **)ref)->QueryInterface(ref, CFUUIDGetUUIDBytes(kAudioServerPlugInDriverInterfaceUUID), &iface);
    D = iface;
    CHECK(D != NULL, "QueryInterface(AudioServerPlugInDriverInterface)");
    CHECK((*D)->Initialize(D, &host) == 0, "Initialize");

    AudioObjectID devs[8]; UInt32 sz = sizeof devs;
    get(kAudioObjectPlugInObject, kAudioPlugInPropertyDeviceList, kAudioObjectPropertyScopeGlobal, devs, &sz);
    CHECK(sz / 4 == 3, "plug-in publishes 3 devices (got %u)", sz / 4);
    AudioObjectID mono = devs[0], feed = devs[1], stereo = devs[2];
    char s[256];
    str(mono, kAudioObjectPropertyName, s); CHECK(!strcmp(s, "Mona Mono"), "device 1 name \"%s\"", s);
    str(feed, kAudioObjectPropertyName, s); CHECK(!strcmp(s, "Mona Feed"), "device 2 name \"%s\"", s);
    str(stereo, kAudioObjectPropertyName, s); CHECK(!strcmp(s, "Mona Stereo"), "device 3 name \"%s\"", s);
    str(mono, kAudioDevicePropertyDeviceUID, s); CHECK(!strcmp(s, "Mona_UID"), "Mono keeps UID Mona_UID (apps keep their choice)");

    AudioObjectID st[4];
    sz = sizeof st; get(mono, kAudioDevicePropertyStreams, kAudioObjectPropertyScopeInput, st, &sz);
    CHECK(sz / 4 == 1, "Mono: 1 input stream");
    AudioObjectID monoStream = st[0];
    sz = sizeof st; get(mono, kAudioDevicePropertyStreams, kAudioObjectPropertyScopeOutput, st, &sz);
    CHECK(sz == 0, "Mono: 0 output streams");
    sz = sizeof st; get(feed, kAudioDevicePropertyStreams, kAudioObjectPropertyScopeOutput, st, &sz);
    CHECK(sz / 4 == 1, "Feed: 1 output stream");
    sz = sizeof st; get(feed, kAudioDevicePropertyStreams, kAudioObjectPropertyScopeInput, st, &sz);
    CHECK(sz == 0, "Feed: 0 input streams");

    AudioStreamBasicDescription f; sz = sizeof f;
    get(monoStream, kAudioStreamPropertyVirtualFormat, kAudioObjectPropertyScopeGlobal, &f, &sz);
    CHECK(f.mChannelsPerFrame == 1 && f.mBitsPerChannel == 32 && (f.mFormatFlags & kAudioFormatFlagIsFloat) && f.mSampleRate == 48000,
          "Mono stream: %u ch, %u-bit %s, %.0f Hz", f.mChannelsPerFrame, f.mBitsPerChannel,
          (f.mFormatFlags & kAudioFormatFlagIsFloat) ? "float" : "int", f.mSampleRate);
    AudioObjectID stStream = 0; sz = sizeof stStream; get(stereo, kAudioDevicePropertyStreams, kAudioObjectPropertyScopeInput, &stStream, &sz);
    sz = sizeof f; get(stStream, kAudioStreamPropertyVirtualFormat, kAudioObjectPropertyScopeGlobal, &f, &sz);
    CHECK(f.mChannelsPerFrame == 2 && f.mBytesPerFrame == 8, "Stereo stream: %u ch", f.mChannelsPerFrame);
    AudioObjectID fdStream = 0; sz = sizeof fdStream; get(feed, kAudioDevicePropertyStreams, kAudioObjectPropertyScopeOutput, &fdStream, &sz);
    sz = sizeof f; get(fdStream, kAudioStreamPropertyVirtualFormat, kAudioObjectPropertyScopeGlobal, &f, &sz);
    CHECK(f.mChannelsPerFrame == 3, "Feed stream: %u ch", f.mChannelsPerFrame);
    CHECK(u32(stereo, kAudioDevicePropertyIsHidden, kAudioObjectPropertyScopeGlobal) == 0, "Stereo visible");
    CHECK(u32(monoStream, kAudioStreamPropertyDirection, kAudioObjectPropertyScopeGlobal) == 1, "Mono stream direction = input");
    CHECK(u32(mono, kAudioDevicePropertyIsHidden, kAudioObjectPropertyScopeGlobal) == 0, "Mono visible");
    CHECK(u32(feed, kAudioDevicePropertyIsHidden, kAudioObjectPropertyScopeGlobal) == 1, "Feed hidden");
    CHECK(u32(mono, kAudioDevicePropertyDeviceCanBeDefaultDevice, kAudioObjectPropertyScopeInput) == 1, "Mono can be default input");
    CHECK(u32(feed, kAudioDevicePropertyDeviceCanBeDefaultDevice, kAudioObjectPropertyScopeOutput) == 0, "Feed never default output");

    AudioValueRange r[4]; sz = sizeof r;
    get(mono, kAudioDevicePropertyAvailableNominalSampleRates, kAudioObjectPropertyScopeGlobal, r, &sz);
    CHECK(sz / sizeof(AudioValueRange) == 2 && r[0].mMinimum == 44100 && r[1].mMinimum == 48000, "rates: 44100, 48000");

    CFStringRef uid = CFSTR("Mona_Feed_UID"); AudioObjectID got = 0; sz = sizeof got;
    AudioObjectPropertyAddress ta = A(kAudioPlugInPropertyTranslateUIDToDevice, kAudioObjectPropertyScopeGlobal);
    (*D)->GetPropertyData(D, kAudioObjectPlugInObject, 0, &ta, sizeof uid, &uid, sz, &sz, &got);
    CHECK(got == feed, "plug-in translates Feed UID");

    AudioObjectPropertyAddress bogus = A('zzzz', kAudioObjectPropertyScopeGlobal);
    CHECK(!(*D)->HasProperty(D, mono, 0, &bogus), "unknown property not claimed");
    UInt32 dsz = 0; AudioObjectPropertyAddress la = A(kAudioDevicePropertyPreferredChannelLayout, kAudioObjectPropertyScopeInput);
    (*D)->GetPropertyDataSize(D, mono, 0, &la, 0, NULL, &dsz);
    CHECK(dsz == offsetof(AudioChannelLayout, mChannelDescriptions) + sizeof(AudioChannelDescription), "channel layout size (mono)");

    // Sample-rate change on Mono must be requested for both devices.
    Float64 nr = 44100; AudioObjectPropertyAddress ra = A(kAudioDevicePropertyNominalSampleRate, kAudioObjectPropertyScopeGlobal);
    (*D)->SetPropertyData(D, mono, 0, &ra, 0, NULL, sizeof nr, &nr);
    CHECK(reqN == 3 && reqAct[0] == 44100 && reqAct[1] == 44100 && reqAct[2] == 44100, "rate change requested for all devices (%d requests)", reqN);
    for (int i = 0; i < reqN; i++) (*D)->PerformDeviceConfigurationChange(D, reqDev[i], reqAct[i], NULL);
    Float64 mr = 0; sz = sizeof mr; get(mono, kAudioDevicePropertyNominalSampleRate, kAudioObjectPropertyScopeGlobal, &mr, &sz);
    CHECK(mr == 44100, "Mono now %.0f Hz", mr);
    nr = 48000; reqN = 0;
    (*D)->SetPropertyData(D, feed, 0, &ra, 0, NULL, sizeof nr, &nr);
    for (int i = 0; i < reqN; i++) (*D)->PerformDeviceConfigurationChange(D, reqDev[i], reqAct[i], NULL);

    // Clock: identical for both devices, aligned to the period.
    Float64 t1, t2; UInt64 h1, h2, seed;
    (*D)->GetZeroTimeStamp(D, mono, 0, &t1, &h1, &seed);
    (*D)->GetZeroTimeStamp(D, feed, 0, &t2, &h2, &seed);
    CHECK(t1 == t2 && h1 == h2, "Mono and Feed share one clock");

    // Loopback.
    (*D)->StartIO(D, mono, 1); (*D)->StartIO(D, feed, 2);
    float w[512], rd[512], w3[512 * 3], rs[1024];
    for (int i = 0; i < 512; i++) { w[i] = (float)i / 512.0f; w3[3 * i] = w[i]; w3[3 * i + 1] = -w[i]; w3[3 * i + 2] = 0.5f * w[i]; }
    AudioServerPlugInIOCycleInfo ci; memset(&ci, 0, sizeof ci);
    ci.mOutputTime.mSampleTime = 1000000; ci.mInputTime.mSampleTime = 1000000;
    Boolean will = 0, inplace = 0;
    (*D)->WillDoIOOperation(D, mono, 1, kAudioServerPlugInIOOperationReadInput, &will, &inplace);
    CHECK(will && inplace, "Mono does ReadInput in place");
    (*D)->DoIOOperation(D, feed, feed + 1, 2, kAudioServerPlugInIOOperationWriteMix, 512, &ci, w3, NULL);
    (*D)->DoIOOperation(D, mono, mono + 1, 1, kAudioServerPlugInIOOperationReadInput, 512, &ci, rd, NULL);
    CHECK(!memcmp(w, rd, sizeof w), "Feed ch1 -> Mono loopback is bit-exact");
    (*D)->DoIOOperation(D, stereo, stStream, 3, kAudioServerPlugInIOOperationReadInput, 512, &ci, rs, NULL);
    int stok = 1; for (int i = 0; i < 512; i++) if (rs[2 * i] != -w[i] || rs[2 * i + 1] != 0.5f * w[i]) stok = 0;
    CHECK(stok, "Feed ch2-3 -> Stereo L/R is bit-exact");
    ci.mInputTime.mSampleTime = 1000512;
    for (int i = 0; i < 512; i++) rd[i] = 1;
    (*D)->DoIOOperation(D, mono, mono + 1, 1, kAudioServerPlugInIOOperationReadInput, 512, &ci, rd, NULL);
    int zeros = 1; for (int i = 0; i < 512; i++) if (rd[i] != 0) zeros = 0;
    CHECK(zeros, "frames not yet written read as silence");
    (*D)->StopIO(D, feed, 2);
    ci.mInputTime.mSampleTime = 1000000;
    (*D)->DoIOOperation(D, mono, mono + 1, 1, kAudioServerPlugInIOOperationReadInput, 512, &ci, rd, NULL);
    zeros = 1; for (int i = 0; i < 512; i++) if (rd[i] != 0) zeros = 0;
    CHECK(zeros, "after Feed stops, Mono reads silence (no stale audio)");
    (*D)->StopIO(D, mono, 1);

    printf(fails ? "\n%d check(s) FAILED\n" : "\nall driver checks passed\n", fails);
    return fails ? 1 : 0;
}
