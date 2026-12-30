/* Mac sound on the iPad's output. A Mac program plays sound through CoreAudio's device calls (AudioObjectGetPropertyData,
   AudioDeviceCreateIOProcID...) or an output unit only macOS has (kAudioUnitSubType_HALOutput and its relatives, which
   Godot asks for). iOS gives apps neither, so such a program stays silent. Here it finds one pair of speakers and one
   microphone, and those output units are iOS's own, RemoteIO.

   Programs take the output units' calls from the AudioUnit library, which iOS lacks too: AudioToolbox has them there.

   From MacRunner by lunarduststudiodev-rgb (https://github.com/lunarduststudiodev-rgb/MacRunner, GPL-3.0-or-later),
   tl/shim/appkit/HKCoreAudio.m at commit f62c072. Changed for iDream on 2026-12-29 and 30: used only once
   hk_use_mac_audio turns it on; the buffer size a program wants is asked of the audio session and never lowers the
   unit's own limit (iOS renders nothing through a unit whose limit is below what it asks for at once); the microphone
   has no output channels; the clock calls are left out; the AudioUnit library's other calls are found. */
#import "HKShim.h"
#include <TargetConditionals.h>

#if !TARGET_OS_IPHONE
/* On a Mac (the tests) a program's sound calls reach the Mac's own CoreAudio. */
void hk_use_mac_audio(BOOL on) { (void)on; }
void *hk_audio_lookup(const char *install_name, const char *symbol) { return NULL; }
#else

#import <AVFAudio/AVFAudio.h>
#import <AudioToolbox/AudioToolbox.h>
#include <dlfcn.h>
#include <pthread.h>
#include <stdlib.h>
#include <string.h>

/* CoreAudio's device types and constants (AudioHardware.h), which the iOS SDK leaves out. */
typedef uint32_t HKAudioObjectID;
typedef struct {
    uint32_t mSelector, mScope, mElement;
} HKAudioObjectPropertyAddress;
typedef struct {
    double mMinimum, mMaximum;
} HKAudioValueRange;
typedef OSStatus (*HKAudioDeviceIOProc)(HKAudioObjectID device, const AudioTimeStamp *now, const AudioBufferList *input,
                                        const AudioTimeStamp *inputTime, AudioBufferList *output,
                                        const AudioTimeStamp *outputTime, void *clientData);
typedef void (^HKAudioDeviceIOBlock)(const AudioTimeStamp *now, const AudioBufferList *input, const AudioTimeStamp *inputTime,
                                     AudioBufferList *output, const AudioTimeStamp *outputTime);

enum {
    kHKSystemObject = 1, kHKSpeakers = 100, kHKMicrophone = 101, kHKStream = 200,
    kHKCurrentDevice = 2000, /* kAudioOutputUnitProperty_CurrentDevice */
};
enum { kHKUnknownProperty = 'who?', kHKBadObject = '!obj', kHKBadPropertySize = '!siz', kHKNoMemory = -108 };

/* A stand-in's own name is static, with a ca_ in front: hk_audio_lookup's table finds it by the name it stands in for. */
#define CA_FN(ret, name, args) static ret ca_##name args

static pthread_mutex_t g_lock = PTHREAD_MUTEX_INITIALIZER;
static double g_sample_rate = 48000;
static uint32_t g_buffer_frames = 512;

/* The app has set the session's category at launch; only an active session knows the hardware's sample rate. */
static void activate_session(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSError *error = nil;
        if (![[AVAudioSession sharedInstance] setActive:YES error:&error])
            hk_log("sound: the audio session did not start: %s", error.localizedDescription.UTF8String);
    });
}

static double sample_rate(void) {
    double rate = [AVAudioSession sharedInstance].sampleRate;
    return rate >= 8000 && rate <= 192000 ? rate : g_sample_rate;
}

/* How many frames a program wants to be asked for at once: a wish, which the session weighs against the hardware's. */
static void want_buffer_frames(uint32_t frames) {
    if (frames < 64 || frames > 4096) return;
    g_buffer_frames = frames;
    [[AVAudioSession sharedInstance] setPreferredIOBufferDuration:frames / sample_rate() error:NULL];
}

/* Stereo, 32-bit float, interleaved: what a Mac's devices take. */
static AudioStreamBasicDescription stream_format(void) {
    return (AudioStreamBasicDescription){
        .mSampleRate = sample_rate(),
        .mFormatID = kAudioFormatLinearPCM,
        .mFormatFlags = kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
        .mBytesPerPacket = 8,
        .mFramesPerPacket = 1,
        .mBytesPerFrame = 8,
        .mChannelsPerFrame = 2,
        .mBitsPerChannel = 32,
    };
}

/* ---- the devices and what they answer ---- */

static CFStringRef device_text(uint32_t selector, int microphone) {
    if (selector == 'lnam') return microphone ? CFSTR("iPad Microphone") : CFSTR("iPad Speakers");
    if (selector == 'lmak') return CFSTR("Apple Inc.");
    return microphone ? CFSTR("iDream.audio.in") : CFSTR("iDream.audio.out"); /* 'uid ', 'muid' */
}

static int is_running(void);

CA_FN(OSStatus, AudioObjectGetPropertyDataSize, (HKAudioObjectID object, const HKAudioObjectPropertyAddress *address,
                                                 uint32_t qualifierSize, const void *qualifier, uint32_t *size)) {
    if (!address || !size) return kHKBadObject;
    switch (address->mSelector) {
    case 'dOut': case 'sOut': case 'dIn ': /* the default devices */
    case 'stm#':                           /* a device's streams */
        *size = sizeof(HKAudioObjectID);
        return noErr;
    case 'dev#': /* every device */
        *size = 2 * sizeof(HKAudioObjectID);
        return noErr;
    case 'nsrt': /* the sample rate */
        *size = sizeof(double);
        return noErr;
    case 'nsr#': /* the sample rates it can have */
        *size = 2 * sizeof(HKAudioValueRange);
        return noErr;
    case 'fsz#': /* the buffer sizes it can have */
        *size = sizeof(HKAudioValueRange);
        return noErr;
    case 'slay': /* its channels, as a buffer list */
        *size = sizeof(AudioBufferList);
        return noErr;
    case 'sfmt': case 'pft ': /* a stream's format */
        *size = sizeof(AudioStreamBasicDescription);
        return noErr;
    case 'fsiz':                           /* the buffer size, in frames */
    case 'livn': case 'gone':              /* whether it is connected, and running */
    case 'ltnc': case 'saft':              /* its latency and safety offset */
        *size = sizeof(uint32_t);
        return noErr;
    case 'lnam': case 'uid ': case 'muid': case 'lmak': /* its name, identifiers and maker */
        *size = sizeof(CFStringRef);
        return noErr;
    default:
        *size = 0;
        return kHKUnknownProperty;
    }
}

CA_FN(OSStatus, AudioObjectGetPropertyData, (HKAudioObjectID object, const HKAudioObjectPropertyAddress *address,
                                             uint32_t qualifierSize, const void *qualifier, uint32_t *size, void *data)) {
    if (!address || !size || !data) return kHKBadObject;
    uint32_t selector = address->mSelector, need, room = *size;
    int microphone = object == kHKMicrophone;
    OSStatus known = ca_AudioObjectGetPropertyDataSize(object, address, 0, NULL, &need);
    if (known != noErr) {
        *size = 0;
        return known;
    }
    /* A list may be asked for in part, down to one item. */
    uint32_t item = selector == 'dev#' ? sizeof(HKAudioObjectID) : selector == 'nsr#' ? sizeof(HKAudioValueRange) : need;
    if (room < item) return kHKBadPropertySize;
    uint32_t items = (room < need ? room : need) / item;
    *size = items * item;

    switch (selector) {
    case 'dOut': case 'sOut': *(HKAudioObjectID *)data = kHKSpeakers; break;
    case 'dIn ': *(HKAudioObjectID *)data = kHKMicrophone; break;
    case 'stm#': *(HKAudioObjectID *)data = kHKStream; break;
    case 'dev#':
        for (uint32_t i = 0; i < items; i++) ((HKAudioObjectID *)data)[i] = i ? kHKMicrophone : kHKSpeakers;
        break;
    case 'nsrt': *(double *)data = sample_rate(); break;
    case 'nsr#':
        for (uint32_t i = 0; i < items; i++) ((HKAudioValueRange *)data)[i] = i ? (HKAudioValueRange){48000, 48000} : (HKAudioValueRange){44100, 44100};
        break;
    case 'fsz#': *(HKAudioValueRange *)data = (HKAudioValueRange){64, 4096}; break;
    case 'slay': {
        int silent = microphone ? address->mScope == 'outp' : address->mScope == 'inpt'; /* no channels that way */
        *(AudioBufferList *)data = (AudioBufferList){.mNumberBuffers = silent ? 0 : 1, .mBuffers = {{.mNumberChannels = silent ? 0 : 2}}};
        break;
    }
    case 'sfmt': case 'pft ': *(AudioStreamBasicDescription *)data = stream_format(); break;
    case 'fsiz': *(uint32_t *)data = g_buffer_frames; break;
    case 'livn': *(uint32_t *)data = 1; break;
    case 'gone': *(uint32_t *)data = (uint32_t)is_running(); break;
    case 'ltnc': case 'saft': *(uint32_t *)data = 0; break;
    default: *(CFStringRef *)data = CFRetain(device_text(selector, microphone)); break; /* the caller releases it */
    }
    return noErr;
}

CA_FN(Boolean, AudioObjectHasProperty, (HKAudioObjectID object, const HKAudioObjectPropertyAddress *address)) {
    uint32_t size;
    return ca_AudioObjectGetPropertyDataSize(object, address, 0, NULL, &size) == noErr;
}

CA_FN(OSStatus, AudioObjectIsPropertySettable, (HKAudioObjectID object, const HKAudioObjectPropertyAddress *address, Boolean *settable)) {
    if (!address || !settable) return kHKBadObject;
    *settable = address->mSelector == 'fsiz' || address->mSelector == 'nsrt';
    return noErr;
}

CA_FN(OSStatus, AudioObjectSetPropertyData, (HKAudioObjectID object, const HKAudioObjectPropertyAddress *address,
                                             uint32_t qualifierSize, const void *qualifier, uint32_t size, const void *data)) {
    if (!address || !data) return kHKBadObject;
    if (address->mSelector == 'fsiz' && size >= sizeof(uint32_t)) want_buffer_frames(*(const uint32_t *)data);
    if (address->mSelector == 'nsrt' && size >= sizeof(double)) {
        double rate = *(const double *)data;
        if (rate >= 8000 && rate <= 192000) g_sample_rate = rate;
    }
    return noErr;
}

/* The devices never change, so nobody is ever told. */
CA_FN(OSStatus, AudioObjectAddPropertyListener, (HKAudioObjectID object, const HKAudioObjectPropertyAddress *address, void *listener, void *data)) {
    return noErr;
}
CA_FN(OSStatus, AudioObjectRemovePropertyListener, (HKAudioObjectID object, const HKAudioObjectPropertyAddress *address, void *listener, void *data)) {
    return noErr;
}
CA_FN(OSStatus, AudioObjectAddPropertyListenerBlock, (HKAudioObjectID object, const HKAudioObjectPropertyAddress *address, dispatch_queue_t queue, void *listener)) {
    return noErr;
}
CA_FN(OSStatus, AudioObjectRemovePropertyListenerBlock, (HKAudioObjectID object, const HKAudioObjectPropertyAddress *address, dispatch_queue_t queue, void *listener)) {
    return noErr;
}

/* The same, by the names before Mac OS X 10.6. */
CA_FN(OSStatus, AudioHardwareGetProperty, (uint32_t property, uint32_t *size, void *data)) {
    HKAudioObjectPropertyAddress address = {property, 'glob', 0};
    return ca_AudioObjectGetPropertyData(kHKSystemObject, &address, 0, NULL, size, data);
}
CA_FN(OSStatus, AudioHardwareGetPropertyInfo, (uint32_t property, uint32_t *size, Boolean *writable)) {
    HKAudioObjectPropertyAddress address = {property, 'glob', 0};
    uint32_t unused;
    if (writable) *writable = false;
    return ca_AudioObjectGetPropertyDataSize(kHKSystemObject, &address, 0, NULL, size ? size : &unused);
}

/* ---- a program's own callback on the speakers: a RemoteIO unit each ---- */

typedef struct IOProc {
    HKAudioDeviceIOProc proc;
    void *clientData;
    HKAudioDeviceIOBlock block; /* or this */
    int running;
    AudioUnit unit;
    struct IOProc *next;
} IOProc;
static IOProc *g_io_procs;

static int is_running(void) {
    int running = 0;
    pthread_mutex_lock(&g_lock);
    for (IOProc *e = g_io_procs; e; e = e->next) running |= e->running;
    pthread_mutex_unlock(&g_lock);
    return running;
}

static OSStatus render(void *context, AudioUnitRenderActionFlags *flags, const AudioTimeStamp *time, UInt32 bus, UInt32 frames,
                       AudioBufferList *output) {
    IOProc *e = context;
    if (!output) return noErr;
    for (UInt32 i = 0; i < output->mNumberBuffers; i++)
        if (output->mBuffers[i].mData) memset(output->mBuffers[i].mData, 0, output->mBuffers[i].mDataByteSize);
    if (!e->running) return noErr;
    AudioBufferList input = {.mNumberBuffers = 0};
    if (e->proc) return e->proc(kHKSpeakers, time, &input, time, output, time, e->clientData);
    e->block(time, &input, time, output, time);
    return noErr;
}

static OSStatus start_unit(IOProc *e) {
    if (e->unit) return AudioOutputUnitStart(e->unit);
    activate_session();
    AudioComponentDescription want = {.componentType = kAudioUnitType_Output,
                                      .componentSubType = kAudioUnitSubType_RemoteIO,
                                      .componentManufacturer = kAudioUnitManufacturer_Apple};
    AudioComponent component = AudioComponentFindNext(NULL, &want);
    if (!component) return kHKBadObject;
    AudioUnit unit = NULL;
    OSStatus status = AudioComponentInstanceNew(component, &unit);
    if (status != noErr) return status;
    AudioStreamBasicDescription format = stream_format();
    AURenderCallbackStruct callback = {.inputProc = render, .inputProcRefCon = e};
    if ((status = AudioUnitSetProperty(unit, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Input, 0, &format, sizeof format)) == noErr &&
        (status = AudioUnitSetProperty(unit, kAudioUnitProperty_SetRenderCallback, kAudioUnitScope_Input, 0, &callback, sizeof callback)) == noErr &&
        (status = AudioUnitInitialize(unit)) == noErr && (status = AudioOutputUnitStart(unit)) == noErr) {
        e->unit = unit;
        return noErr;
    }
    AudioComponentInstanceDispose(unit);
    return status;
}

static OSStatus add_io_proc(HKAudioDeviceIOProc proc, void *clientData, HKAudioDeviceIOBlock block, void **outID) {
    if ((!proc && !block) || !outID) return kHKBadObject;
    IOProc *e = calloc(1, sizeof *e);
    if (!e) return kHKNoMemory;
    e->proc = proc;
    e->clientData = clientData;
    e->block = [block copy];
    pthread_mutex_lock(&g_lock);
    e->next = g_io_procs;
    g_io_procs = e;
    pthread_mutex_unlock(&g_lock);
    *outID = e;
    return noErr;
}
CA_FN(OSStatus, AudioDeviceCreateIOProcID, (HKAudioObjectID device, HKAudioDeviceIOProc proc, void *clientData, void **outID)) {
    return add_io_proc(proc, clientData, nil, outID);
}
CA_FN(OSStatus, AudioDeviceCreateIOProcIDWithBlock, (void **outID, HKAudioObjectID device, dispatch_queue_t queue, HKAudioDeviceIOBlock block)) {
    return add_io_proc(NULL, NULL, block, outID);
}

CA_FN(OSStatus, AudioDeviceStart, (HKAudioObjectID device, void *procID)) {
    IOProc *e = procID;
    if (!e) return noErr;
    e->running = 1;
    OSStatus status = start_unit(e);
    if (status != noErr) e->running = 0;
    return status;
}

CA_FN(OSStatus, AudioDeviceStop, (HKAudioObjectID device, void *procID)) {
    IOProc *e = procID;
    if (!e) return noErr;
    e->running = 0;
    return e->unit ? AudioOutputUnitStop(e->unit) : noErr;
}

CA_FN(OSStatus, AudioDeviceDestroyIOProcID, (HKAudioObjectID device, void *procID)) {
    IOProc *e = procID;
    if (!e) return noErr;
    pthread_mutex_lock(&g_lock);
    for (IOProc **at = &g_io_procs; *at; at = &(*at)->next)
        if (*at == e) {
            *at = e->next;
            break;
        }
    pthread_mutex_unlock(&g_lock);
    e->running = 0;
    if (e->unit) {
        AudioOutputUnitStop(e->unit);
        AudioUnitUninitialize(e->unit);
        AudioComponentInstanceDispose(e->unit);
    }
    e->block = nil; /* free() does not release it */
    free(e);
    return noErr;
}

/* ---- output units ---- */

/* macOS's kinds ('ahal' plays to a chosen device, 'def ' to the default one, 'sys ' is for alerts) are all RemoteIO. */
CA_FN(AudioComponent, AudioComponentFindNext, (AudioComponent after, const AudioComponentDescription *want)) {
    if (want && want->componentType == kAudioUnitType_Output &&
        (want->componentSubType == 'ahal' || want->componentSubType == 'def ' || want->componentSubType == 'sys ')) {
        AudioComponentDescription ios = *want;
        ios.componentSubType = kAudioUnitSubType_RemoteIO;
        activate_session();
        return AudioComponentFindNext(after, &ios);
    }
    return AudioComponentFindNext(after, want);
}

/* What a program sets and reads on such a unit as if it were its device, which RemoteIO does not know. */
CA_FN(OSStatus, AudioUnitSetProperty, (AudioUnit unit, AudioUnitPropertyID property, AudioUnitScope scope,
                                       AudioUnitElement element, const void *data, UInt32 size)) {
    OSStatus status = AudioUnitSetProperty(unit, property, scope, element, data, size);
    if (status == noErr) return noErr;
    if (property == 'fsiz' && data && size >= sizeof(UInt32)) {
        want_buffer_frames(*(const UInt32 *)data);
        return noErr;
    }
    return property == 'nsrt' || property == kHKCurrentDevice ? noErr : status;
}

CA_FN(OSStatus, AudioUnitGetProperty, (AudioUnit unit, AudioUnitPropertyID property, AudioUnitScope scope,
                                       AudioUnitElement element, void *data, UInt32 *size)) {
    OSStatus status = AudioUnitGetProperty(unit, property, scope, element, data, size);
    if (status == noErr || !data || !size) return status;
    if (property == 'nsrt' && *size >= sizeof(double)) {
        *(double *)data = sample_rate();
        *size = sizeof(double);
        return noErr;
    }
    if ((property == 'fsiz' || property == kHKCurrentDevice) && *size >= sizeof(UInt32)) {
        *(UInt32 *)data = property == 'fsiz' ? g_buffer_frames : kHKSpeakers;
        *size = sizeof(UInt32);
        return noErr;
    }
    return status;
}

/* ---- finding them ---- */

static BOOL g_on;
void hk_use_mac_audio(BOOL on) { g_on = on; }

void *hk_audio_lookup(const char *install_name, const char *symbol) {
#define CA(name) {"_" #name, (void *)ca_##name}
    static const struct { const char *name; void *fn; } table[] = {
        CA(AudioObjectHasProperty), CA(AudioObjectIsPropertySettable), CA(AudioObjectGetPropertyDataSize),
        CA(AudioObjectGetPropertyData), CA(AudioObjectSetPropertyData), CA(AudioObjectAddPropertyListener),
        CA(AudioObjectRemovePropertyListener), CA(AudioObjectAddPropertyListenerBlock),
        CA(AudioObjectRemovePropertyListenerBlock), CA(AudioHardwareGetProperty), CA(AudioHardwareGetPropertyInfo),
        CA(AudioDeviceCreateIOProcID), CA(AudioDeviceCreateIOProcIDWithBlock), CA(AudioDeviceStart),
        CA(AudioDeviceStop), CA(AudioDeviceDestroyIOProcID), CA(AudioComponentFindNext), CA(AudioUnitSetProperty),
        CA(AudioUnitGetProperty),
    };
#undef CA
    if (!g_on) return NULL;
    for (size_t i = 0; i < sizeof table / sizeof *table; i++)
        if (!strcmp(symbol, table[i].name)) return table[i].fn;
    /* The calls without a stand-in (AudioComponentInstanceNew, AudioOutputUnitStart...). The loader cannot open an
       AudioUnit library on iOS, so without this they all answered 0 and did nothing: no unit, no sound, no error. */
    if (install_name && strstr(install_name, "/AudioUnit.framework/")) return dlsym(RTLD_DEFAULT, symbol + 1);
    return NULL;
}
#endif
