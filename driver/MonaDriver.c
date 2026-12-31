// Mona AudioServerPlugIn
//
// Publishes three devices that share one clock and one ring buffer:
//   * "Mona Mono"   - visible, input only, 1 channel Float32 (44.1/48 kHz), for calls
//   * "Mona Stereo" - visible, input only, 2 channels, for streaming and recording
//   * "Mona Feed"   - hidden, output only, 3 channels: 1 = mono, 2-3 = stereo L/R
// Whatever is played into Feed at sample time T is read back by Mono/Stereo at the
// same sample time T. The user-space bridge (mona) captures the chosen
// channel of a real interface and plays it into Feed. This avoids any IPC with
// the coreaudiod sandbox: the plug-in never touches other hardware.

#include <CoreAudio/AudioServerPlugIn.h>
#include <CoreFoundation/CoreFoundation.h>
#include <mach/mach_time.h>
#include <pthread.h>
#include <stdatomic.h>
#include <stdbool.h>
#include <string.h>
#include <stddef.h>

#ifndef MONA_FEED_HIDDEN
#define MONA_FEED_HIDDEN 1
#endif

#define kManufacturer    "Mona"
#define kMonoName        "Mona Mono"
#define kStereoName      "Mona Stereo"
#define kStereoUID       "Mona_Stereo_UID"
#define kMonoUID         "Mona_UID"
#define kFeedName        "Mona Feed"
#define kFeedUID         "Mona_Feed_UID"
#define kModelUID        "Mona_Model_UID"

enum {
    kObjPlugIn     = kAudioObjectPlugInObject, // 1
    kObjMono       = 2,
    kObjMonoStream = 3,
    kObjFeed       = 4,
    kObjFeedStream = 5,
    kObjStereo     = 6,
    kObjStereoStream = 7,
};
#define kFeedChannels 3

#define kRingFrames      65536u              // power of two, ~1.36 s at 48 kHz
#define kPeriodFrames    16384u              // zero time stamp period
#define kDefaultRate     48000.0

static const Float64 kRates[] = { 44100.0, 48000.0 };
#define kRateCount (sizeof(kRates) / sizeof(kRates[0]))

// ---------------------------------------------------------------------------
// State

static AudioServerPlugInHostRef gHost = NULL;
static pthread_mutex_t gLock = PTHREAD_MUTEX_INITIALIZER;
static UInt32  gRefCount = 0;
static Float64 gHostTicksPerSec = 0;
static UInt64  gAnchorHostTime = 0;

typedef struct {
    Float64 rate;
    UInt32  ioCount;      // StartIO nesting
    bool    streamActive;
} DeviceState;

static DeviceState gMono = { kDefaultRate, 0, true };
static DeviceState gFeed = { kDefaultRate, 0, true };
static DeviceState gStereo = { kDefaultRate, 0, true };

static float gRing[kRingFrames * kFeedChannels];   // interleaved like Feed
static _Atomic SInt64 gWriteEnd = 0;   // sample time just after the last frame Feed wrote (0 = nothing)

static DeviceState *StateFor(AudioObjectID dev) {
    if (dev == kObjMono) return &gMono;
    if (dev == kObjFeed) return &gFeed;
    if (dev == kObjStereo) return &gStereo;
    return NULL;
}
static AudioObjectID StreamFor(AudioObjectID dev) {
    return dev == kObjMono ? kObjMonoStream : dev == kObjStereo ? kObjStereoStream : kObjFeedStream;
}
static AudioObjectID DeviceForStream(AudioObjectID s) {
    return s == kObjMonoStream ? kObjMono : s == kObjStereoStream ? kObjStereo : kObjFeed;
}
static bool IsDevice(AudioObjectID o) { return o == kObjMono || o == kObjFeed || o == kObjStereo; }
static bool IsStream(AudioObjectID o) { return o == kObjMonoStream || o == kObjFeedStream || o == kObjStereoStream; }
static UInt32 ChannelsOf(AudioObjectID dev) { return dev == kObjMono ? 1 : dev == kObjStereo ? 2 : kFeedChannels; }

static void FillASBD(AudioStreamBasicDescription *f, Float64 rate, UInt32 ch) {
    memset(f, 0, sizeof(*f));
    f->mSampleRate       = rate;
    f->mFormatID         = kAudioFormatLinearPCM;
    f->mFormatFlags      = kAudioFormatFlagIsFloat | kAudioFormatFlagsNativeEndian | kAudioFormatFlagIsPacked;
    f->mBytesPerPacket   = 4 * ch;
    f->mFramesPerPacket  = 1;
    f->mBytesPerFrame    = 4 * ch;
    f->mChannelsPerFrame = ch;
    f->mBitsPerChannel   = 32;
}

static bool RateSupported(Float64 r) {
    for (UInt32 i = 0; i < kRateCount; i++) if (kRates[i] == r) return true;
    return false;
}

// ---------------------------------------------------------------------------
// COM boilerplate

static HRESULT CM_QueryInterface(void *drv, REFIID iid, LPVOID *out);
static ULONG   CM_AddRef(void *drv);
static ULONG   CM_Release(void *drv);
static OSStatus CM_Initialize(AudioServerPlugInDriverRef drv, AudioServerPlugInHostRef host);
static OSStatus CM_CreateDevice(AudioServerPlugInDriverRef, CFDictionaryRef, const AudioServerPlugInClientInfo *, AudioObjectID *);
static OSStatus CM_DestroyDevice(AudioServerPlugInDriverRef, AudioObjectID);
static OSStatus CM_AddDeviceClient(AudioServerPlugInDriverRef, AudioObjectID, const AudioServerPlugInClientInfo *);
static OSStatus CM_RemoveDeviceClient(AudioServerPlugInDriverRef, AudioObjectID, const AudioServerPlugInClientInfo *);
static OSStatus CM_PerformConfigChange(AudioServerPlugInDriverRef, AudioObjectID, UInt64, void *);
static OSStatus CM_AbortConfigChange(AudioServerPlugInDriverRef, AudioObjectID, UInt64, void *);
static Boolean  CM_HasProperty(AudioServerPlugInDriverRef, AudioObjectID, pid_t, const AudioObjectPropertyAddress *);
static OSStatus CM_IsPropertySettable(AudioServerPlugInDriverRef, AudioObjectID, pid_t, const AudioObjectPropertyAddress *, Boolean *);
static OSStatus CM_GetPropertyDataSize(AudioServerPlugInDriverRef, AudioObjectID, pid_t, const AudioObjectPropertyAddress *, UInt32, const void *, UInt32 *);
static OSStatus CM_GetPropertyData(AudioServerPlugInDriverRef, AudioObjectID, pid_t, const AudioObjectPropertyAddress *, UInt32, const void *, UInt32, UInt32 *, void *);
static OSStatus CM_SetPropertyData(AudioServerPlugInDriverRef, AudioObjectID, pid_t, const AudioObjectPropertyAddress *, UInt32, const void *, UInt32, const void *);
static OSStatus CM_StartIO(AudioServerPlugInDriverRef, AudioObjectID, UInt32);
static OSStatus CM_StopIO(AudioServerPlugInDriverRef, AudioObjectID, UInt32);
static OSStatus CM_GetZeroTimeStamp(AudioServerPlugInDriverRef, AudioObjectID, UInt32, Float64 *, UInt64 *, UInt64 *);
static OSStatus CM_WillDoIOOperation(AudioServerPlugInDriverRef, AudioObjectID, UInt32, UInt32, Boolean *, Boolean *);
static OSStatus CM_BeginIOOperation(AudioServerPlugInDriverRef, AudioObjectID, UInt32, UInt32, UInt32, const AudioServerPlugInIOCycleInfo *);
static OSStatus CM_DoIOOperation(AudioServerPlugInDriverRef, AudioObjectID, AudioObjectID, UInt32, UInt32, UInt32, const AudioServerPlugInIOCycleInfo *, void *, void *);
static OSStatus CM_EndIOOperation(AudioServerPlugInDriverRef, AudioObjectID, UInt32, UInt32, UInt32, const AudioServerPlugInIOCycleInfo *);

static AudioServerPlugInDriverInterface gInterface = {
    NULL,
    CM_QueryInterface, CM_AddRef, CM_Release,
    CM_Initialize, CM_CreateDevice, CM_DestroyDevice,
    CM_AddDeviceClient, CM_RemoveDeviceClient,
    CM_PerformConfigChange, CM_AbortConfigChange,
    CM_HasProperty, CM_IsPropertySettable, CM_GetPropertyDataSize,
    CM_GetPropertyData, CM_SetPropertyData,
    CM_StartIO, CM_StopIO, CM_GetZeroTimeStamp,
    CM_WillDoIOOperation, CM_BeginIOOperation, CM_DoIOOperation, CM_EndIOOperation,
};
static AudioServerPlugInDriverInterface *gInterfacePtr = &gInterface;
static AudioServerPlugInDriverRef gDriverRef = &gInterfacePtr;

__attribute__((visibility("default")))
void *Mona_Create(CFAllocatorRef alloc, CFUUIDRef typeUUID) {
    (void)alloc;
    if (CFEqual(typeUUID, kAudioServerPlugInTypeUUID)) return gDriverRef;
    return NULL;
}

static HRESULT CM_QueryInterface(void *drv, REFIID iid, LPVOID *out) {
    if (drv != gDriverRef || !out) return kAudioHardwareIllegalOperationError;
    CFUUIDRef req = CFUUIDCreateFromUUIDBytes(NULL, iid);
    HRESULT r = E_NOINTERFACE;
    if (CFEqual(req, IUnknownUUID) || CFEqual(req, kAudioServerPlugInDriverInterfaceUUID)) {
        pthread_mutex_lock(&gLock); gRefCount++; pthread_mutex_unlock(&gLock);
        *out = gDriverRef;
        r = S_OK;
    }
    CFRelease(req);
    return r;
}
static ULONG CM_AddRef(void *drv) {
    if (drv != gDriverRef) return 0;
    pthread_mutex_lock(&gLock); ULONG r = ++gRefCount; pthread_mutex_unlock(&gLock);
    return r;
}
static ULONG CM_Release(void *drv) {
    if (drv != gDriverRef) return 0;
    pthread_mutex_lock(&gLock); if (gRefCount) gRefCount--; ULONG r = gRefCount; pthread_mutex_unlock(&gLock);
    return r;
}

static OSStatus CM_Initialize(AudioServerPlugInDriverRef drv, AudioServerPlugInHostRef host) {
    if (drv != gDriverRef) return kAudioHardwareBadObjectError;
    gHost = host;
    mach_timebase_info_data_t tb; mach_timebase_info(&tb);
    gHostTicksPerSec = 1e9 * (Float64)tb.denom / (Float64)tb.numer;
    gAnchorHostTime = mach_absolute_time();
    memset(gRing, 0, sizeof(gRing));
    atomic_store(&gWriteEnd, 0);
    return 0;
}

static OSStatus CM_CreateDevice(AudioServerPlugInDriverRef d, CFDictionaryRef desc, const AudioServerPlugInClientInfo *ci, AudioObjectID *out) {
    (void)d; (void)desc; (void)ci; (void)out; return kAudioHardwareUnsupportedOperationError;
}
static OSStatus CM_DestroyDevice(AudioServerPlugInDriverRef d, AudioObjectID dev) {
    (void)d; (void)dev; return kAudioHardwareUnsupportedOperationError;
}
static OSStatus CM_AddDeviceClient(AudioServerPlugInDriverRef d, AudioObjectID dev, const AudioServerPlugInClientInfo *ci) {
    (void)d; (void)dev; (void)ci; return 0;
}
static OSStatus CM_RemoveDeviceClient(AudioServerPlugInDriverRef d, AudioObjectID dev, const AudioServerPlugInClientInfo *ci) {
    (void)d; (void)dev; (void)ci; return 0;
}

// The change action carries the new sample rate (in Hz).
static OSStatus CM_PerformConfigChange(AudioServerPlugInDriverRef d, AudioObjectID dev, UInt64 action, void *info) {
    (void)d; (void)info;
    DeviceState *st = StateFor(dev);
    if (!st) return kAudioHardwareBadObjectError;
    Float64 rate = (Float64)action;
    if (!RateSupported(rate)) return kAudioHardwareIllegalOperationError;
    pthread_mutex_lock(&gLock);
    st->rate = rate;
    atomic_store(&gWriteEnd, 0);
    pthread_mutex_unlock(&gLock);
    return 0;
}
static OSStatus CM_AbortConfigChange(AudioServerPlugInDriverRef d, AudioObjectID dev, UInt64 a, void *info) {
    (void)d; (void)dev; (void)a; (void)info; return 0;
}

// ---------------------------------------------------------------------------
// Properties
//
// One routine answers both "size" and "data" queries; size queries pass a
// scratch buffer. Returns kAudioHardwareUnknownPropertyError for unknown ones.

#define PUT(T, v) do { if (inSize < sizeof(T)) return kAudioHardwareBadPropertySizeError; \
                       *(T *)out = (v); *outSize = sizeof(T); return 0; } while (0)

static OSStatus PutIDs(const AudioObjectID *ids, UInt32 n, UInt32 inSize, UInt32 *outSize, void *out) {
    UInt32 cap = inSize / sizeof(AudioObjectID);
    if (n > cap) n = cap;
    if (n) memcpy(out, ids, n * sizeof(AudioObjectID));
    *outSize = n * sizeof(AudioObjectID);
    return 0;
}

static OSStatus GetPlugInProp(const AudioObjectPropertyAddress *a, UInt32 qSize, const void *q,
                              UInt32 inSize, UInt32 *outSize, void *out) {
    static const AudioObjectID devs[] = { kObjMono, kObjFeed, kObjStereo };
    switch (a->mSelector) {
    case kAudioObjectPropertyBaseClass:    PUT(AudioClassID, kAudioObjectClassID);
    case kAudioObjectPropertyClass:        PUT(AudioClassID, kAudioPlugInClassID);
    case kAudioObjectPropertyOwner:        PUT(AudioObjectID, kAudioObjectUnknown);
    case kAudioObjectPropertyManufacturer: PUT(CFStringRef, CFSTR(kManufacturer));
    case kAudioObjectPropertyOwnedObjects:
    case kAudioPlugInPropertyDeviceList:   return PutIDs(devs, 3, inSize, outSize, out);
    case kAudioPlugInPropertyBoxList:      *outSize = 0; return 0;
    case kAudioPlugInPropertyResourceBundle: PUT(CFStringRef, CFSTR(""));
    case kAudioPlugInPropertyTranslateUIDToDevice: {
        AudioObjectID r = kAudioObjectUnknown;
        if (q && qSize == sizeof(CFStringRef)) {
            CFStringRef uid = *(const CFStringRef *)q;
            if (uid && CFEqual(uid, CFSTR(kMonoUID))) r = kObjMono;
            else if (uid && CFEqual(uid, CFSTR(kFeedUID))) r = kObjFeed;
            else if (uid && CFEqual(uid, CFSTR(kStereoUID))) r = kObjStereo;
        }
        PUT(AudioObjectID, r);
    }
    }
    return kAudioHardwareUnknownPropertyError;
}

static OSStatus GetDeviceProp(AudioObjectID dev, const AudioObjectPropertyAddress *a,
                              UInt32 inSize, UInt32 *outSize, void *out) {
    DeviceState *st = StateFor(dev);
    bool mono = dev == kObjMono, stereo = dev == kObjStereo, input = mono || stereo;
    // Mono and Stereo have only an input stream, Feed only an output stream.
    bool scopeOK = a->mScope == kAudioObjectPropertyScopeGlobal ||
                   (input ? a->mScope == kAudioObjectPropertyScopeInput : a->mScope == kAudioObjectPropertyScopeOutput);
    switch (a->mSelector) {
    case kAudioObjectPropertyBaseClass:    PUT(AudioClassID, kAudioObjectClassID);
    case kAudioObjectPropertyClass:        PUT(AudioClassID, kAudioDeviceClassID);
    case kAudioObjectPropertyOwner:        PUT(AudioObjectID, kObjPlugIn);
    case kAudioObjectPropertyName:         PUT(CFStringRef, mono ? CFSTR(kMonoName) : stereo ? CFSTR(kStereoName) : CFSTR(kFeedName));
    case kAudioObjectPropertyManufacturer: PUT(CFStringRef, CFSTR(kManufacturer));
    case kAudioObjectPropertyOwnedObjects:
    case kAudioDevicePropertyStreams: {
        AudioObjectID s = StreamFor(dev);
        return PutIDs(&s, scopeOK ? 1 : 0, inSize, outSize, out);
    }
    case kAudioObjectPropertyControlList:  *outSize = 0; return 0;
    case kAudioDevicePropertyDeviceUID:    PUT(CFStringRef, mono ? CFSTR(kMonoUID) : stereo ? CFSTR(kStereoUID) : CFSTR(kFeedUID));
    case kAudioDevicePropertyModelUID:     PUT(CFStringRef, CFSTR(kModelUID));
    case kAudioDevicePropertyTransportType: PUT(UInt32, kAudioDeviceTransportTypeVirtual);
    case kAudioDevicePropertyRelatedDevices: return PutIDs(&dev, 1, inSize, outSize, out);
    case kAudioDevicePropertyClockDomain:  PUT(UInt32, 0);
    case kAudioDevicePropertyDeviceIsAlive: PUT(UInt32, 1);
    case kAudioDevicePropertyDeviceIsRunning: {
        pthread_mutex_lock(&gLock); UInt32 r = st->ioCount > 0; pthread_mutex_unlock(&gLock);
        PUT(UInt32, r);
    }
    case kAudioDevicePropertyDeviceCanBeDefaultDevice:
        PUT(UInt32, (input && a->mScope == kAudioObjectPropertyScopeInput) ? 1 : 0);
    case kAudioDevicePropertyDeviceCanBeDefaultSystemDevice: PUT(UInt32, 0);
    case kAudioDevicePropertyLatency:      PUT(UInt32, 0);
    case kAudioDevicePropertySafetyOffset: PUT(UInt32, 0);
    case kAudioDevicePropertyNominalSampleRate: {
        pthread_mutex_lock(&gLock); Float64 r = st->rate; pthread_mutex_unlock(&gLock);
        PUT(Float64, r);
    }
    case kAudioDevicePropertyAvailableNominalSampleRates: {
        UInt32 n = inSize / sizeof(AudioValueRange);
        if (n > kRateCount) n = kRateCount;
        AudioValueRange *r = out;
        for (UInt32 i = 0; i < n; i++) { r[i].mMinimum = kRates[i]; r[i].mMaximum = kRates[i]; }
        *outSize = n * sizeof(AudioValueRange);
        return 0;
    }
    case kAudioDevicePropertyIsHidden:     PUT(UInt32, input ? 0 : MONA_FEED_HIDDEN);
    case kAudioDevicePropertyZeroTimeStampPeriod: PUT(UInt32, kPeriodFrames);
    case kAudioDevicePropertyClockIsStable: PUT(UInt32, 1);
    case kAudioDevicePropertyConfigurationApplication: PUT(CFStringRef, CFSTR("com.apple.audio.AudioMIDISetup"));
    case kAudioDevicePropertyPreferredChannelsForStereo: {
        if (inSize < 2 * sizeof(UInt32)) return kAudioHardwareBadPropertySizeError;
        ((UInt32 *)out)[0] = 1; ((UInt32 *)out)[1] = mono ? 1 : 2;
        *outSize = 2 * sizeof(UInt32);
        return 0;
    }
    case kAudioDevicePropertyPreferredChannelLayout: {
        UInt32 nch = ChannelsOf(dev);
        UInt32 sz = (UInt32)(offsetof(AudioChannelLayout, mChannelDescriptions) + nch * sizeof(AudioChannelDescription));
        if (inSize < sz) return kAudioHardwareBadPropertySizeError;
        AudioChannelLayout *l = out;
        memset(l, 0, sz);
        l->mChannelLayoutTag = kAudioChannelLayoutTag_UseChannelDescriptions;
        l->mNumberChannelDescriptions = nch;
        static const AudioChannelLabel feedLabels[kFeedChannels] = { kAudioChannelLabel_Mono, kAudioChannelLabel_Left, kAudioChannelLabel_Right };
        for (UInt32 i = 0; i < nch; i++)
            l->mChannelDescriptions[i].mChannelLabel = mono ? kAudioChannelLabel_Mono : stereo ? (i ? kAudioChannelLabel_Right : kAudioChannelLabel_Left) : feedLabels[i];
        *outSize = sz;
        return 0;
    }
    }
    return kAudioHardwareUnknownPropertyError;
}

static OSStatus GetStreamProp(AudioObjectID s, const AudioObjectPropertyAddress *a,
                              UInt32 inSize, UInt32 *outSize, void *out) {
    AudioObjectID dev = DeviceForStream(s);
    DeviceState *st = StateFor(dev);
    bool input = s != kObjFeedStream;
    switch (a->mSelector) {
    case kAudioObjectPropertyBaseClass:    PUT(AudioClassID, kAudioObjectClassID);
    case kAudioObjectPropertyClass:        PUT(AudioClassID, kAudioStreamClassID);
    case kAudioObjectPropertyOwner:        PUT(AudioObjectID, dev);
    case kAudioObjectPropertyOwnedObjects: *outSize = 0; return 0;
    case kAudioObjectPropertyName:         PUT(CFStringRef, s == kObjMonoStream ? CFSTR("Mono In") : s == kObjStereoStream ? CFSTR("Stereo In") : CFSTR("Feed Out"));
    case kAudioStreamPropertyIsActive: {
        pthread_mutex_lock(&gLock); UInt32 r = st->streamActive; pthread_mutex_unlock(&gLock);
        PUT(UInt32, r);
    }
    case kAudioStreamPropertyDirection:    PUT(UInt32, input ? 1 : 0);
    case kAudioStreamPropertyTerminalType: PUT(UInt32, input ? kAudioStreamTerminalTypeMicrophone : kAudioStreamTerminalTypeLine);
    case kAudioStreamPropertyStartingChannel: PUT(UInt32, 1);
    case kAudioStreamPropertyLatency:      PUT(UInt32, 0);
    case kAudioStreamPropertyVirtualFormat:
    case kAudioStreamPropertyPhysicalFormat: {
        if (inSize < sizeof(AudioStreamBasicDescription)) return kAudioHardwareBadPropertySizeError;
        pthread_mutex_lock(&gLock); Float64 r = st->rate; pthread_mutex_unlock(&gLock);
        FillASBD(out, r, ChannelsOf(dev));
        *outSize = sizeof(AudioStreamBasicDescription);
        return 0;
    }
    case kAudioStreamPropertyAvailableVirtualFormats:
    case kAudioStreamPropertyAvailablePhysicalFormats: {
        UInt32 n = inSize / sizeof(AudioStreamRangedDescription);
        if (n > kRateCount) n = kRateCount;
        AudioStreamRangedDescription *r = out;
        for (UInt32 i = 0; i < n; i++) {
            FillASBD(&r[i].mFormat, kRates[i], ChannelsOf(dev));
            r[i].mSampleRateRange.mMinimum = kRates[i];
            r[i].mSampleRateRange.mMaximum = kRates[i];
        }
        *outSize = n * sizeof(AudioStreamRangedDescription);
        return 0;
    }
    }
    return kAudioHardwareUnknownPropertyError;
}

static OSStatus GetProp(AudioObjectID obj, const AudioObjectPropertyAddress *a, UInt32 qSize, const void *q,
                        UInt32 inSize, UInt32 *outSize, void *out) {
    *outSize = 0;
    if (obj == kObjPlugIn) return GetPlugInProp(a, qSize, q, inSize, outSize, out);
    if (IsDevice(obj))     return GetDeviceProp(obj, a, inSize, outSize, out);
    if (IsStream(obj))     return GetStreamProp(obj, a, inSize, outSize, out);
    return kAudioHardwareBadObjectError;
}

static Boolean CM_HasProperty(AudioServerPlugInDriverRef d, AudioObjectID obj, pid_t pid, const AudioObjectPropertyAddress *a) {
    (void)pid;
    if (d != gDriverRef || !a) return false;
    UInt8 scratch[1024]; UInt32 sz = 0;
    CFStringRef dummy = CFSTR("");
    return GetProp(obj, a, sizeof(dummy), &dummy, sizeof(scratch), &sz, scratch) == 0;
}

static OSStatus CM_IsPropertySettable(AudioServerPlugInDriverRef d, AudioObjectID obj, pid_t pid,
                                      const AudioObjectPropertyAddress *a, Boolean *out) {
    if (d != gDriverRef || !a || !out) return kAudioHardwareIllegalOperationError;
    if (!CM_HasProperty(d, obj, pid, a)) return kAudioHardwareUnknownPropertyError;
    *out = false;
    if (IsDevice(obj) && a->mSelector == kAudioDevicePropertyNominalSampleRate) *out = true;
    if (IsStream(obj) && (a->mSelector == kAudioStreamPropertyIsActive ||
                          a->mSelector == kAudioStreamPropertyVirtualFormat ||
                          a->mSelector == kAudioStreamPropertyPhysicalFormat)) *out = true;
    return 0;
}

static OSStatus CM_GetPropertyDataSize(AudioServerPlugInDriverRef d, AudioObjectID obj, pid_t pid,
                                       const AudioObjectPropertyAddress *a, UInt32 qSize, const void *q, UInt32 *outSize) {
    (void)pid;
    if (d != gDriverRef || !a || !outSize) return kAudioHardwareIllegalOperationError;
    UInt8 scratch[1024];
    CFStringRef dummy = CFSTR("");
    if (!q) { q = &dummy; qSize = sizeof(dummy); }
    return GetProp(obj, a, qSize, q, sizeof(scratch), outSize, scratch);
}

static OSStatus CM_GetPropertyData(AudioServerPlugInDriverRef d, AudioObjectID obj, pid_t pid,
                                   const AudioObjectPropertyAddress *a, UInt32 qSize, const void *q,
                                   UInt32 inSize, UInt32 *outSize, void *out) {
    (void)pid;
    if (d != gDriverRef || !a || !outSize || !out) return kAudioHardwareIllegalOperationError;
    return GetProp(obj, a, qSize, q, inSize, outSize, out);
}

// All devices must run at the same rate for the loopback to line up, so a
// rate change on any one is requested for all.
static OSStatus RequestRate(Float64 rate) {
    if (!RateSupported(rate)) return kAudioDeviceUnsupportedFormatError;
    if (!gHost) return kAudioHardwareNotRunningError;
    pthread_mutex_lock(&gLock);
    bool monoDiff = gMono.rate != rate, feedDiff = gFeed.rate != rate, stDiff = gStereo.rate != rate;
    pthread_mutex_unlock(&gLock);
    if (monoDiff) gHost->RequestDeviceConfigurationChange(gHost, kObjMono, (UInt64)rate, NULL);
    if (feedDiff) gHost->RequestDeviceConfigurationChange(gHost, kObjFeed, (UInt64)rate, NULL);
    if (stDiff)   gHost->RequestDeviceConfigurationChange(gHost, kObjStereo, (UInt64)rate, NULL);
    return 0;
}

static OSStatus CM_SetPropertyData(AudioServerPlugInDriverRef d, AudioObjectID obj, pid_t pid,
                                   const AudioObjectPropertyAddress *a, UInt32 qSize, const void *q,
                                   UInt32 inSize, const void *in) {
    (void)pid; (void)qSize; (void)q;
    if (d != gDriverRef || !a || !in) return kAudioHardwareIllegalOperationError;
    if (IsDevice(obj) && a->mSelector == kAudioDevicePropertyNominalSampleRate) {
        if (inSize != sizeof(Float64)) return kAudioHardwareBadPropertySizeError;
        return RequestRate(*(const Float64 *)in);
    }
    if (IsStream(obj) && a->mSelector == kAudioStreamPropertyIsActive) {
        if (inSize != sizeof(UInt32)) return kAudioHardwareBadPropertySizeError;
        DeviceState *st = StateFor(DeviceForStream(obj));
        pthread_mutex_lock(&gLock); st->streamActive = *(const UInt32 *)in != 0; pthread_mutex_unlock(&gLock);
        AudioObjectPropertyAddress ch = { kAudioStreamPropertyIsActive, kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain };
        if (gHost) gHost->PropertiesChanged(gHost, obj, 1, &ch);
        return 0;
    }
    if (IsStream(obj) && (a->mSelector == kAudioStreamPropertyVirtualFormat ||
                          a->mSelector == kAudioStreamPropertyPhysicalFormat)) {
        if (inSize != sizeof(AudioStreamBasicDescription)) return kAudioHardwareBadPropertySizeError;
        const AudioStreamBasicDescription *f = in;
        if (f->mFormatID != kAudioFormatLinearPCM || f->mChannelsPerFrame != ChannelsOf(DeviceForStream(obj)) || f->mBitsPerChannel != 32 ||
            (f->mFormatFlags & kAudioFormatFlagIsFloat) == 0)
            return kAudioDeviceUnsupportedFormatError;
        return RequestRate(f->mSampleRate);
    }
    return kAudioHardwareUnknownPropertyError;
}

// ---------------------------------------------------------------------------
// IO

static OSStatus CM_StartIO(AudioServerPlugInDriverRef d, AudioObjectID dev, UInt32 client) {
    (void)client;
    DeviceState *st = StateFor(dev);
    if (d != gDriverRef || !st) return kAudioHardwareBadObjectError;
    pthread_mutex_lock(&gLock);
    // Fresh feed: forget old audio so Mono never replays stale frames.
    if (st->ioCount++ == 0 && dev == kObjFeed) atomic_store(&gWriteEnd, 0);
    pthread_mutex_unlock(&gLock);
    return 0;
}

static OSStatus CM_StopIO(AudioServerPlugInDriverRef d, AudioObjectID dev, UInt32 client) {
    (void)client;
    DeviceState *st = StateFor(dev);
    if (d != gDriverRef || !st) return kAudioHardwareBadObjectError;
    pthread_mutex_lock(&gLock);
    if (st->ioCount) st->ioCount--;
    if (st->ioCount == 0 && dev == kObjFeed) atomic_store(&gWriteEnd, 0);
    pthread_mutex_unlock(&gLock);
    return 0;
}

// Both devices derive time from the same host-time anchor, so at equal rates
// they report identical sample times. Stateless: n = floor(elapsed / period).
static OSStatus CM_GetZeroTimeStamp(AudioServerPlugInDriverRef d, AudioObjectID dev, UInt32 client,
                                    Float64 *outSample, UInt64 *outHost, UInt64 *outSeed) {
    (void)client;
    DeviceState *st = StateFor(dev);
    if (d != gDriverRef || !st) return kAudioHardwareBadObjectError;
    Float64 ticksPerPeriod = gHostTicksPerSec / st->rate * (Float64)kPeriodFrames;
    UInt64 now = mach_absolute_time();
    UInt64 n = (UInt64)((Float64)(now - gAnchorHostTime) / ticksPerPeriod);
    *outSample = (Float64)n * (Float64)kPeriodFrames;
    *outHost   = gAnchorHostTime + (UInt64)((Float64)n * ticksPerPeriod);
    *outSeed   = 1;
    return 0;
}

static OSStatus CM_WillDoIOOperation(AudioServerPlugInDriverRef d, AudioObjectID dev, UInt32 client, UInt32 op,
                                     Boolean *outWill, Boolean *outInPlace) {
    (void)client;
    if (d != gDriverRef || !IsDevice(dev)) return kAudioHardwareBadObjectError;
    bool will = ((dev == kObjMono || dev == kObjStereo) && op == kAudioServerPlugInIOOperationReadInput) ||
                (dev == kObjFeed && op == kAudioServerPlugInIOOperationWriteMix);
    if (outWill) *outWill = will;
    if (outInPlace) *outInPlace = true;
    return 0;
}

static OSStatus CM_BeginIOOperation(AudioServerPlugInDriverRef d, AudioObjectID dev, UInt32 c, UInt32 op, UInt32 n,
                                    const AudioServerPlugInIOCycleInfo *ci) {
    (void)d; (void)dev; (void)c; (void)op; (void)n; (void)ci; return 0;
}
static OSStatus CM_EndIOOperation(AudioServerPlugInDriverRef d, AudioObjectID dev, UInt32 c, UInt32 op, UInt32 n,
                                  const AudioServerPlugInIOCycleInfo *ci) {
    (void)d; (void)dev; (void)c; (void)op; (void)n; (void)ci; return 0;
}

static OSStatus CM_DoIOOperation(AudioServerPlugInDriverRef d, AudioObjectID dev, AudioObjectID stream, UInt32 client,
                                 UInt32 op, UInt32 frames, const AudioServerPlugInIOCycleInfo *ci,
                                 void *main, void *secondary) {
    (void)stream; (void)client; (void)secondary;
    if (d != gDriverRef || !ci || !main) return kAudioHardwareIllegalOperationError;
    float *buf = main;
    const UInt64 mask = kRingFrames - 1;

    if (dev == kObjFeed && op == kAudioServerPlugInIOOperationWriteMix) {
        SInt64 t = (SInt64)ci->mOutputTime.mSampleTime;
        SInt64 end = atomic_load(&gWriteEnd);
        if (end > 0 && t > end) {                       // gap since last write: silence it
            SInt64 gap = t - end; if (gap > (SInt64)kRingFrames) gap = kRingFrames;
            for (SInt64 i = 0; i < gap; i++)
                for (UInt32 c = 0; c < kFeedChannels; c++) gRing[((UInt64)(end + i) & mask) * kFeedChannels + c] = 0.0f;
        }
        for (UInt32 i = 0; i < frames; i++)
            for (UInt32 c = 0; c < kFeedChannels; c++) gRing[((UInt64)(t + i) & mask) * kFeedChannels + c] = buf[i * kFeedChannels + c];
        atomic_store(&gWriteEnd, t + (SInt64)frames);
        return 0;
    }

    if ((dev == kObjMono || dev == kObjStereo) && op == kAudioServerPlugInIOOperationReadInput) {
        SInt64 t = (SInt64)ci->mInputTime.mSampleTime;
        SInt64 end = atomic_load(&gWriteEnd);
        bool stereo = dev == kObjStereo;
        bool sameRate = (stereo ? gStereo.rate : gMono.rate) == gFeed.rate;
        SInt64 oldest = end - (SInt64)kRingFrames + 1024;
        for (UInt32 i = 0; i < frames; i++) {
            SInt64 f = t + (SInt64)i;
            bool ok = sameRate && end > 0 && f < end && f >= oldest;
            const float *fr = &gRing[((UInt64)f & mask) * kFeedChannels];
            if (stereo) { buf[2 * i] = ok ? fr[1] : 0.0f; buf[2 * i + 1] = ok ? fr[2] : 0.0f; }
            else buf[i] = ok ? fr[0] : 0.0f;
        }
        return 0;
    }
    return 0;
}
