#import <Foundation/Foundation.h>
#import <AudioToolbox/AudioToolbox.h>
#import <CoreHaptics/CoreHaptics.h>
#import <mach/mach_time.h>
#import <sys/utsname.h>
#import <os/lock.h>
#import <notify.h>
#import <stdatomic.h>
#import "dsp.h"

#define N_EVENT "com.rad.musichaptics16.event"
#define N_GATE  "com.rad.musichaptics16.gate"
#define N_PREFS "com.rad.musichaptics16.prefs"
#define kInfo 4

static double now(void) {
    static mach_timebase_info_data_t tb;
    if (!tb.denom) mach_timebase_info(&tb);
    return mach_absolute_time() * (double)tb.numer / tb.denom / 1e9;
}

/* ===== audio server: capture ===== */
static atomic_bool gOff;
static int gEventToken;
static dispatch_source_t gSend;
static AudioUnit gUnit, gSkip[8];
static unsigned gSkipAt;
static double gLastSound, gRate;
static UInt32 gBits;
static BOOL gFloat;
static MH gDSP;
static atomic_bool gLogUnit;

static void emit(int kind, float i, float s) {
    uint64_t v = kind | ((uint64_t)(fminf(i, 1) * 255) << 8) | ((uint64_t)(fminf(s, 1) * 255) << 16);
    dispatch_source_merge_data(gSend, v);
}

static inline float sampleAt(const void *p, UInt32 i) {
    if (gBits == 16) return ((const int16_t *)p)[i] / 32768.f;
    if (gFloat) return ((const float *)p)[i];
    return ((const int32_t *)p)[i] / 16777216.f; // 8.24 fixed
}

static BOOL nonZero(const AudioBuffer *b) {
    const uint32_t *w = b->mData;
    for (UInt32 k = 0; k < b->mDataByteSize / 4; k += 16) if (w[k]) return YES;
    return NO;
}

// pick one output/mixer unit; rejected ones are remembered so they aren't queried again
static void probe(AudioUnit unit, double t) {
    for (int k = 0; k < 8; k++) if (gSkip[k] == unit) return;
    AudioComponentDescription d = {0};
    AudioStreamBasicDescription f = {0};
    UInt32 size = sizeof(f);
    AudioComponentGetDescription(AudioComponentInstanceGetComponent(unit), &d);
    if ((d.componentType != kAudioUnitType_Output && d.componentType != kAudioUnitType_Mixer) ||
        AudioUnitGetProperty(unit, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Output, 0, &f, &size) ||
        f.mFormatID != kAudioFormatLinearPCM || (f.mBitsPerChannel != 16 && f.mBitsPerChannel != 32) ||
        f.mSampleRate < 8000) {
        gSkip[gSkipAt++ % 8] = unit;
        return;
    }
    gUnit = unit;
    gBits = f.mBitsPerChannel;
    gFloat = (f.mFormatFlags & kAudioFormatFlagIsFloat) != 0;
    gRate = f.mSampleRate;
    gLastSound = t;
    memset(gSkip, 0, sizeof(gSkip));
    mh_setup(&gDSP, gRate / MAX(1u, (UInt32)(gRate / 11000)));
    atomic_store(&gLogUnit, true); // logged off the audio thread
    dispatch_source_merge_data(gSend, kInfo);
}

%group Audio
%hookf(OSStatus, AudioUnitRender, AudioUnit unit, AudioUnitRenderActionFlags *flags, const AudioTimeStamp *ts, UInt32 bus, UInt32 frames, AudioBufferList *data) {
    OSStatus r = %orig;
    if (r || bus || !frames || atomic_load(&gOff) || !data || !data->mNumberBuffers || !data->mBuffers[0].mData) return r;
    static os_unfair_lock lock = OS_UNFAIR_LOCK_INIT;
    if (!os_unfair_lock_trylock(&lock)) return r; // never block audio

    double t = now();
    const AudioBuffer *buf = &data->mBuffers[0];
    if (unit != gUnit && t - gLastSound > 1.0 && nonZero(buf)) probe(unit, t);
    if (unit == gUnit) {
        UInt32 ch = MAX(buf->mNumberChannels, 1u);
        if (buf->mDataByteSize == frames * ch * (gBits / 8)) {
            UInt32 step = MAX(1u, (UInt32)(gRate / 11000)); // ~11-12 kHz is enough
            for (UInt32 k = 0; k < frames; k += step) {
                float v = sampleAt(buf->mData, k * ch);
                if (fabsf(v) > 0.001f) gLastSound = t;
                mh_feed(&gDSP, v, emit);
            }
        } else gUnit = NULL; // format changed, probe again
    }
    os_unfair_lock_unlock(&lock);
    return r;
}
%end

/* ===== SpringBoard: playback ===== */
@interface SBMediaController : NSObject
+ (instancetype)sharedInstance;
- (BOOL)isPlaying;
@end

static dispatch_queue_t gQ; // all state below lives on this queue, not the UI thread
static CHHapticEngine *gEngine;
static NSMutableDictionary *gPlayers;
static BOOL gRunning, gPlaying, gEnabled;
static double gChecked, gStrength, gDelay;

static void reload(void) {
    NSUserDefaults *p = [[NSUserDefaults alloc] initWithSuiteName:@"com.rad.musichaptics16"];
    [p registerDefaults:@{@"enabled": @YES, @"strength": @1.0, @"delay": @0}];
    NSProcessInfo *pi = NSProcessInfo.processInfo;
    gEnabled = [p boolForKey:@"enabled"] && !pi.lowPowerModeEnabled &&
               pi.thermalState < NSProcessInfoThermalStateSerious;
    gStrength = [p doubleForKey:@"strength"];
    gDelay = [p doubleForKey:@"delay"];
    static int tok;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ notify_register_check(N_GATE, &tok); });
    notify_set_state(tok, !gEnabled); // also stops analysis in the audio server
    notify_post(N_GATE);
}

static void play(uint64_t v) {
    if (!gEnabled) return;
    double t = now();
    if (t - gChecked > 0.5) {
        gChecked = t;
        dispatch_async(dispatch_get_main_queue(), ^{
            BOOL p = [(SBMediaController *)[%c(SBMediaController) sharedInstance] isPlaying];
            dispatch_async(gQ, ^{ gPlaying = p; });
        });
    }
    if (!gPlaying) return;

    if (!gEngine) {
        gEngine = [[CHHapticEngine alloc] initAndReturnError:nil];
        gEngine.playsHapticsOnly = YES;
        gEngine.autoShutdownEnabled = YES;
        gEngine.stoppedHandler = ^(CHHapticEngineStoppedReason why) { dispatch_async(gQ, ^{ gRunning = NO; }); };
        gEngine.resetHandler = ^{ dispatch_async(gQ, ^{ gRunning = NO; }); };
    }
    if (!gRunning) {
        [gPlayers removeAllObjects];
        gRunning = [gEngine startAndReturnError:nil];
        if (!gRunning) return;
    }

    int kind = v & 0xFF;
    int li = (int)lround(fmin(((v >> 8) & 0xFF) / 255.0 * gStrength, 1) * 6);
    int ls = (int)lround(((v >> 16) & 0xFF) / 255.0 * 3);
    if (!li) return;
    NSNumber *key = @(kind * 100 + li * 10 + ls);
    id<CHHapticPatternPlayer> player = gPlayers[key]; // reuse instead of rebuilding every beat
    if (!player) {
        CHHapticEvent *ev = [[CHHapticEvent alloc]
            initWithEventType:kind == kTap ? CHHapticEventTypeHapticTransient : CHHapticEventTypeHapticContinuous
            parameters:@[
                [[CHHapticEventParameter alloc] initWithParameterID:CHHapticEventParameterIDHapticIntensity value:li / 6.f],
                [[CHHapticEventParameter alloc] initWithParameterID:CHHapticEventParameterIDHapticSharpness value:ls / 3.f]]
            relativeTime:0
            duration:kind == kDrop ? 0.35 : 0.12];
        CHHapticPattern *pat = [[CHHapticPattern alloc] initWithEvents:@[ev] parameters:@[] error:nil];
        player = [gEngine createPlayerWithPattern:pat error:nil];
        if (!player) return;
        gPlayers[key] = player;
    }
    [player startAtTime:0 error:nil];
}

%ctor {
    struct utsname u;
    uname(&u);
    if (strcmp(u.machine, "iPhone10,3") && strcmp(u.machine, "iPhone10,6")) return; // iPhone X only

    static int t1, t2;
    NSString *proc = NSProcessInfo.processInfo.processName;
    NSLog(@"[MH16] loaded in %@", proc);
    if ([proc isEqualToString:@"SpringBoard"]) {
        gQ = dispatch_queue_create("mh16", dispatch_queue_attr_make_with_qos_class(
            DISPATCH_QUEUE_SERIAL, QOS_CLASS_USER_INTERACTIVE, 0));
        gPlayers = [NSMutableDictionary new];
        dispatch_async(gQ, ^{ reload(); });
        notify_register_dispatch(N_EVENT, &t1, gQ, ^(int tok) {
            uint64_t v = 0;
            notify_get_state(tok, &v);
            if (gDelay < 1) play(v);
            else dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(gDelay * NSEC_PER_MSEC)), gQ, ^{ play(v); });
        });
        notify_register_dispatch(N_PREFS, &t2, gQ, ^(int tok) { reload(); });
        (void)NSProcessInfo.processInfo.thermalState; // must be read before observing
        for (NSString *name in @[NSProcessInfoPowerStateDidChangeNotification, NSProcessInfoThermalStateDidChangeNotification])
            [NSNotificationCenter.defaultCenter addObserverForName:name object:nil queue:nil
                usingBlock:^(NSNotification *note) { dispatch_async(gQ, ^{ reload(); }); }];
    } else {
        notify_register_check(N_EVENT, &gEventToken);
        dispatch_queue_t q = dispatch_get_global_queue(QOS_CLASS_USER_INTERACTIVE, 0);
        gSend = dispatch_source_create(DISPATCH_SOURCE_TYPE_DATA_REPLACE, 0, 0, q);
        dispatch_source_set_event_handler(gSend, ^{
            uint64_t v = dispatch_source_get_data(gSend);
            if (atomic_exchange(&gLogUnit, false)) NSLog(@"[MH16] tapping audio: %.0f Hz, %u-bit", gRate, (unsigned)gBits);
            if (v == kInfo) return;
            notify_set_state(gEventToken, v);
            notify_post(N_EVENT);
        });
        dispatch_resume(gSend);
        void (^readGate)(int) = ^(int tok) {
            uint64_t off = 0;
            notify_get_state(tok, &off);
            atomic_store(&gOff, off != 0);
        };
        notify_register_dispatch(N_GATE, &t1, q, readGate);
        readGate(t1);
        %init(Audio);
    }
}
