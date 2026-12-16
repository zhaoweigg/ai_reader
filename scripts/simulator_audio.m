// simulator_audio: host output devices and one simulator's guest audio route, for scripts/simulator_job.py.
//
//   simulator_audio hosts                      JSON list of host output devices
//   simulator_audio mute HOST_UID 0|1           set one host output's mute, then print it
//   simulator_audio route UDID                  JSON route of the simulator's guest output
//   simulator_audio route UDID HOST_UID         route the guest output to HOST_UID, a saved value,
//                                               or "default" (follow the Mac's default output)
//
// Route scopes are a bit mask: 1 is the guest's input, 2 its output. Routing to nil
// pins the Mac's current default device; the follow-the-default setting is the
// "__sim__hostUseSystemDefaultDeviceUID" value, so "default" sends that.
//
// The guest route uses CoreSimulator's private SimAudioHostRoutable port (what
// Simulator's I/O > Audio Output menu uses). Build: clang -fobjc-arc
// -framework Foundation -framework CoreAudio simulator_audio.m -o simulator_audio
#import <CoreAudio/CoreAudio.h>
#import <Foundation/Foundation.h>
#import <dlfcn.h>
#import <objc/message.h>

#define JSON_BOOL(x) ((x) ? @YES : @NO)

static void emit(id value) {
    NSData *data = [NSJSONSerialization dataWithJSONObject:value options:NSJSONWritingSortedKeys error:nil];
    printf("%s\n", [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding].UTF8String);
}

static int fail(NSString *message) {
    fprintf(stderr, "simulator_audio: %s\n", message.UTF8String);
    return 1;
}

static BOOL getProperty(AudioObjectID object, AudioObjectPropertySelector selector, AudioObjectPropertyScope scope,
                        UInt32 element, void *value, UInt32 size) {
    AudioObjectPropertyAddress address = {selector, scope, element};
    if (!AudioObjectHasProperty(object, &address)) return NO;
    return AudioObjectGetPropertyData(object, &address, 0, NULL, &size, value) == noErr;
}

static NSString *stringProperty(AudioObjectID object, AudioObjectPropertySelector selector) {
    CFStringRef value = NULL;
    if (!getProperty(object, selector, kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain,
                     &value, sizeof(value)) || !value) return nil;
    return (__bridge_transfer NSString *)value;
}

static BOOL hasOutputStreams(AudioObjectID device) {
    AudioObjectPropertyAddress address = {kAudioDevicePropertyStreams, kAudioDevicePropertyScopeOutput,
                                          kAudioObjectPropertyElementMain};
    UInt32 size = 0;
    return AudioObjectGetPropertyDataSize(device, &address, 0, NULL, &size) == noErr && size > 0;
}

static BOOL muteSettable(AudioObjectID device) {
    AudioObjectPropertyAddress address = {kAudioDevicePropertyMute, kAudioDevicePropertyScopeOutput,
                                          kAudioObjectPropertyElementMain};
    Boolean settable = false;
    return AudioObjectHasProperty(device, &address)
        && AudioObjectIsPropertySettable(device, &address, &settable) == noErr && settable;
}

static NSArray<NSDictionary *> *hostOutputs(void) {
    AudioObjectPropertyAddress address = {kAudioHardwarePropertyDevices, kAudioObjectPropertyScopeGlobal,
                                          kAudioObjectPropertyElementMain};
    UInt32 size = 0;
    AudioObjectGetPropertyDataSize(kAudioObjectSystemObject, &address, 0, NULL, &size);
    NSMutableData *buffer = [NSMutableData dataWithLength:size];
    AudioObjectGetPropertyData(kAudioObjectSystemObject, &address, 0, NULL, &size, buffer.mutableBytes);
    AudioObjectID defaultOutput = 0, systemOutput = 0;
    getProperty(kAudioObjectSystemObject, kAudioHardwarePropertyDefaultOutputDevice, kAudioObjectPropertyScopeGlobal,
                kAudioObjectPropertyElementMain, &defaultOutput, sizeof(defaultOutput));
    getProperty(kAudioObjectSystemObject, kAudioHardwarePropertyDefaultSystemOutputDevice,
                kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain, &systemOutput, sizeof(systemOutput));
    NSMutableArray *outputs = [NSMutableArray array];
    const AudioObjectID *ids = buffer.bytes;
    for (UInt32 index = 0; index < size / sizeof(AudioObjectID); index++) {
        AudioObjectID device = ids[index];
        if (!hasOutputStreams(device)) continue;
        NSString *uid = stringProperty(device, kAudioDevicePropertyDeviceUID);
        if (!uid) continue;
        UInt32 mute = 0, running = 0, transport = 0;
        BOOL hasMute = getProperty(device, kAudioDevicePropertyMute, kAudioDevicePropertyScopeOutput,
                                   kAudioObjectPropertyElementMain, &mute, sizeof(mute));
        getProperty(device, kAudioDevicePropertyDeviceIsRunningSomewhere, kAudioObjectPropertyScopeGlobal,
                    kAudioObjectPropertyElementMain, &running, sizeof(running));
        getProperty(device, kAudioDevicePropertyTransportType, kAudioObjectPropertyScopeGlobal,
                    kAudioObjectPropertyElementMain, &transport, sizeof(transport));
        char fourcc[5] = {(char)(transport >> 24), (char)(transport >> 16), (char)(transport >> 8), (char)transport, 0};
        [outputs addObject:@{
            @"uid": uid,
            @"name": stringProperty(device, kAudioObjectPropertyName) ?: @"?",
            @"default": JSON_BOOL(device == defaultOutput),
            @"system_default": JSON_BOOL(device == systemOutput),
            @"mute": hasMute ? JSON_BOOL(mute != 0) : [NSNull null],
            @"mute_settable": JSON_BOOL(muteSettable(device)),
            @"running": JSON_BOOL(running != 0),
            @"transport": transport ? @(fourcc) : @"",
        }];
    }
    return outputs;
}

static int setMute(NSString *uid, BOOL mute) {
    AudioObjectPropertyAddress address = {kAudioHardwarePropertyTranslateUIDToDevice, kAudioObjectPropertyScopeGlobal,
                                          kAudioObjectPropertyElementMain};
    CFStringRef cfUID = (__bridge CFStringRef)uid;
    AudioObjectID device = kAudioObjectUnknown;
    UInt32 size = sizeof(device);
    if (AudioObjectGetPropertyData(kAudioObjectSystemObject, &address, sizeof(cfUID), &cfUID, &size, &device) != noErr
        || device == kAudioObjectUnknown) return fail([@"no host output " stringByAppendingString:uid]);
    UInt32 value = mute ? 1 : 0;
    AudioObjectPropertyAddress muteAddress = {kAudioDevicePropertyMute, kAudioDevicePropertyScopeOutput,
                                              kAudioObjectPropertyElementMain};
    OSStatus status = AudioObjectSetPropertyData(device, &muteAddress, 0, NULL, sizeof(value), &value);
    UInt32 actual = 2;
    getProperty(device, kAudioDevicePropertyMute, kAudioDevicePropertyScopeOutput, kAudioObjectPropertyElementMain,
                &actual, sizeof(actual));
    emit(@{@"uid": uid, @"status": @(status), @"mute": JSON_BOOL(actual == 1)});
    return status == noErr && (actual == 1) == mute ? 0 : 1;
}

static id routablePort(NSString *udid, NSString **problem) {
    if (!dlopen("/Library/Developer/PrivateFrameworks/CoreSimulator.framework/CoreSimulator", RTLD_NOW)) {
        *problem = @"CoreSimulator did not load";
        return nil;
    }
    NSString *developer = NSProcessInfo.processInfo.environment[@"DEVELOPER_DIR"];
    if (developer.length == 0) {
        NSTask *task = [NSTask new];
        NSPipe *pipe = [NSPipe pipe];
        task.executableURL = [NSURL fileURLWithPath:@"/usr/bin/xcode-select"];
        task.arguments = @[@"-p"];
        task.standardOutput = pipe;
        [task launchAndReturnError:nil];
        [task waitUntilExit];
        developer = [[[NSString alloc] initWithData:[pipe.fileHandleForReading readDataToEndOfFile]
                                           encoding:NSUTF8StringEncoding]
                     stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    }
    NSError *error = nil;
    id context = ((id (*)(id, SEL, id, NSError **))objc_msgSend)(
        NSClassFromString(@"SimServiceContext"), NSSelectorFromString(@"sharedServiceContextForDeveloperDir:error:"),
        developer, &error);
    id set = ((id (*)(id, SEL, NSError **))objc_msgSend)(context, NSSelectorFromString(@"defaultDeviceSetWithError:"),
                                                         &error);
    NSUUID *uuid = [[NSUUID alloc] initWithUUIDString:udid];
    id device = uuid ? [set valueForKey:@"devicesByUDID"][uuid] : nil;
    if (!device) {
        *problem = [NSString stringWithFormat:@"no simulator %@ (%@)", udid, error.localizedDescription ?: @"not found"];
        return nil;
    }
    for (id port in [[device valueForKey:@"io"] valueForKey:@"ioPorts"]) {
        id descriptor = ((id (*)(id, SEL))objc_msgSend)(port, NSSelectorFromString(@"descriptor"));
        if ([descriptor respondsToSelector:NSSelectorFromString(@"guestOutputHostDeviceUID")]) return descriptor;
    }
    *problem = @"the simulator has no audio route port";
    return nil;
}

static NSDictionary *routeState(id port) {
    id (*get)(id, SEL) = (id (*)(id, SEL))objc_msgSend;
    return @{
        @"output": get(port, NSSelectorFromString(@"guestOutputHostDeviceUID")) ?: [NSNull null],
        @"effective_output": get(port, NSSelectorFromString(@"effectiveDefaultOutputDeviceUID")) ?: [NSNull null],
    };
}

int main(int argc, const char **argv) {
    @autoreleasepool {
        NSString *command = argc > 1 ? @(argv[1]) : @"";
        if ([command isEqual:@"hosts"] && argc == 2) {
            emit(hostOutputs());
            return 0;
        }
        if ([command isEqual:@"mute"] && argc == 4) return setMute(@(argv[2]), strcmp(argv[3], "1") == 0);
        if ([command isEqual:@"route"] && (argc == 3 || argc == 4)) {
            NSString *problem = nil;
            id port = routablePort(@(argv[2]), &problem);
            if (!port) return fail(problem);
            if (argc == 4) {
                dispatch_semaphore_t done = dispatch_semaphore_create(0);
                __block NSError *routeError = nil;
                // Output only (scope 2); the guest's input keeps its own route.
                NSString *host = strcmp(argv[3], "default") == 0 ? @"__sim__hostUseSystemDefaultDeviceUID" : @(argv[3]);
                ((void (*)(id, SEL, unsigned long long, id, id, id))objc_msgSend)(
                    port, NSSelectorFromString(@"routeGuestDeviceScope:toHostDeviceUID:completionQueue:completionHandler:"),
                    2, host, dispatch_get_global_queue(0, 0), ^(NSError *error) {
                        routeError = error;
                        dispatch_semaphore_signal(done);
                    });
                if (dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, 15 * NSEC_PER_SEC)))
                    return fail(@"route change timed out");
                if (routeError) return fail(routeError.description);
            }
            emit(routeState(port));
            return 0;
        }
        fprintf(stderr, "usage: simulator_audio hosts | mute HOST_UID 0|1 | route UDID [HOST_UID]\n");
        return 2;
    }
}
