/* Runs a Mac app on a simulated iPad the way the iPad app runs it (ios/Henge/Native/henge-tl-app.m), on iOS's own
   libraries: what the tests on a Mac cannot show, such as a library that only iOS lacks. It is an app for the iOS
   Simulator, built and started by tests/godot/sim.sh:

   test_tl_sim APP   loads APP and runs it (HENGE_TL_EXTRA_ARGS: more switches for it, space-separated)
   test_tl_sim       says what the simulated iPad has by itself: an AudioUnit library, and sound at all

   TEST_TL_BARE=1 runs it as a lone program (simctl spawn), for a simulator that does not get round to starting apps. */
#import <AVFAudio/AVFAudio.h>
#import <AudioToolbox/AudioToolbox.h>
#import <UIKit/UIKit.h>
#include <dlfcn.h>
#include <stdatomic.h>
#include <string.h>
#include <unistd.h>

#include "henge-ios-jit.h"
#include "henge-tl.h"
#include "jit_region.h"

static HvJitRegion jit;
static HengeDualMapping mapping;
static const char *g_app;

/* What the iPad app's other parts answer: no virtual Mac runs, and no large blocks of addresses are held. */
_Atomic int henge_tl_ran;
int henge_vm_state(void) { return 0; }
HengeDualMapping *henge_ios_jit_get_mapping(void) { return &mapping; }
int henge_ios_take_high_room(void **base, size_t *bytes) { return 0; }
void henge_ios_release_high_hold(void) {}

/* ---- iOS's own sound, with nothing of iDream's in between: a Mac on GitHub might have none ---- */

static _Atomic unsigned g_frames;

static OSStatus silence(void *context, AudioUnitRenderActionFlags *flags, const AudioTimeStamp *time, UInt32 bus,
                        UInt32 frames, AudioBufferList *output) {
    atomic_fetch_add(&g_frames, frames);
    for (UInt32 i = 0; output && i < output->mNumberBuffers; i++)
        if (output->mBuffers[i].mData) memset(output->mBuffers[i].mData, 0, output->mBuffers[i].mDataByteSize);
    return noErr;
}

static void say_what_it_has(void) {
    void *library = dlopen("/System/Library/Frameworks/AudioUnit.framework/AudioUnit", RTLD_LAZY);
    [[AVAudioSession sharedInstance] setActive:YES error:NULL];
    AudioComponentDescription want = {.componentType = kAudioUnitType_Output,
                                      .componentSubType = kAudioUnitSubType_RemoteIO,
                                      .componentManufacturer = kAudioUnitManufacturer_Apple};
    AURenderCallbackStruct callback = {.inputProc = silence};
    AudioComponent component = AudioComponentFindNext(NULL, &want);
    AudioUnit unit = NULL;
    OSStatus status = component ? AudioComponentInstanceNew(component, &unit) : -1;
    if (status == noErr)
        status = AudioUnitSetProperty(unit, kAudioUnitProperty_SetRenderCallback, kAudioUnitScope_Input, 0, &callback, sizeof callback);
    if (status == noErr) status = AudioUnitInitialize(unit);
    if (status == noErr) status = AudioOutputUnitStart(unit);
    sleep(1);
    fprintf(stderr, "test_tl_sim: iOS %s has %s AudioUnit library; its own sound: status %d, %u frames in a second\n",
            [NSProcessInfo processInfo].operatingSystemVersionString.UTF8String, library ? "an" : "no", (int)status,
            atomic_load(&g_frames));
    if (unit) {
        AudioOutputUnitStop(unit);
        AudioComponentInstanceDispose(unit);
    }
}

/* ---- the app ---- */

static void changed(void) { fprintf(stderr, "test_tl_sim: %d windows\n", henge_tl_app_window_count()); }

static void finished(int rc) {
    fprintf(stderr, "test_tl_sim: the app returned %d\n", rc);
    exit(rc);
}

/* The steps HengeApp.swift and MacAppScreen (MacScreen.swift) take, on the threads they take them on. */
static void begin(void) {
    [[AVAudioSession sharedInstance] setCategory:AVAudioSessionCategoryPlayback
                                     withOptions:AVAudioSessionCategoryOptionMixWithOthers
                                           error:NULL];
    henge_tl_app_set_screen(1366, 1024, 2);
    henge_tl_app_on_change(changed);
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        if (!g_app) {
            say_what_it_has();
            exit(0);
        }
        char err[512] = "";
        if (henge_tl_app_load(g_app, err, sizeof err)) {
            fprintf(stderr, "test_tl_sim: %s\n", err);
            exit(1);
        }
        dispatch_async(dispatch_get_main_queue(), ^{ henge_tl_app_run_soon(finished); });
    });
}

@interface SimDelegate : UIResponder <UIApplicationDelegate>
@end

@implementation SimDelegate
- (BOOL)application:(UIApplication *)application didFinishLaunchingWithOptions:(NSDictionary *)options {
    fprintf(stderr, "test_tl_sim: iOS has started it\n");
    begin();
    return YES;
}
@end

int main(int argc, char **argv) {
    setvbuf(stdout, NULL, _IOLBF, 0); /* sim.sh reads a file: what was said before a crash should be in it */
    fprintf(stderr, "test_tl_sim: here\n");
    if (hv_jit_region_open(&jit, (size_t)1536 << 20)) { /* the iPad app's largest code cache */
        fprintf(stderr, "test_tl_sim: no memory for the app's code\n");
        return 1;
    }
    mapping = (HengeDualMapping){.rx_addr = (uint8_t *)jit.base, .rw_addr = (uint8_t *)jit.base + jit.rw_diff, .size = jit.capacity * 4};
    g_app = argc > 1 ? argv[1] : NULL;
    if (getenv("TEST_TL_BARE")) {
        begin();
        CFRunLoopRun();
    }
    @autoreleasepool {
        return UIApplicationMain(argc, argv, nil, @"SimDelegate");
    }
}
