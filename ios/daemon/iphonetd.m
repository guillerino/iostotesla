// iphonetd — TeslaCast RootHide HID Touch Injection, Keep-Awake & Telemetry Daemon
// Target: iPhone 8 (iPhone10,4), iOS 16.6.1, arm64, Dopamine RootHide
// Listens ONLY on 127.0.0.1:47102 (NDJSON protocol). Never exposed directly to network.

#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>
#import <mach/mach.h>
#import <mach/mach_time.h>
#import <dlfcn.h>
#import <sys/socket.h>
#import <netinet/in.h>
#import <arpa/inet.h>
#import <unistd.h>
#import <signal.h>
#import <roothide.h>

typedef CFTypeRef IOHIDEventRef;
typedef CFTypeRef IOHIDEventSystemClientRef;

enum {
    kIOHIDDigitizerTransducerTypeHand = 3,
    kIOHIDDigitizerEventRange = 1 << 0,
    kIOHIDDigitizerEventTouch = 1 << 1,
    kIOHIDDigitizerEventPosition = 1 << 2,
    kIOHIDDigitizerEventCancel = 1 << 15,
    kIOHIDEventFieldDigitizerIsDisplayIntegrated = (11 << 16) | 25,
    kIOHIDEventFieldDigitizerCollection = (11 << 16) | 18
};

typedef uint32_t IOPMAssertionID;
typedef int32_t IOReturn;
static const IOPMAssertionID kIOPMNullAssertionID = 0;

// Dynamic IOKit / BackBoardServices symbols
static IOHIDEventSystemClientRef (*fn_ClientCreate)(CFAllocatorRef) = NULL;
static void (*fn_DispatchEvent)(IOHIDEventSystemClientRef, IOHIDEventRef) = NULL;
static IOHIDEventRef (*fn_CreateDigitizer)(CFAllocatorRef, uint64_t, uint32_t, uint32_t, uint32_t, uint32_t, uint32_t, CGFloat, CGFloat, CGFloat, CGFloat, CGFloat, Boolean, Boolean, uint32_t) = NULL;
static IOHIDEventRef (*fn_CreateFinger)(CFAllocatorRef, uint64_t, uint32_t, uint32_t, uint32_t, CGFloat, CGFloat, CGFloat, CGFloat, CGFloat, Boolean, Boolean, uint32_t) = NULL;
static IOHIDEventRef (*fn_CreateKeyboard)(CFAllocatorRef, uint64_t, uint32_t, uint32_t, Boolean, uint32_t) = NULL;
static void (*fn_AppendEvent)(IOHIDEventRef, IOHIDEventRef) = NULL;
static void (*fn_SetInt)(IOHIDEventRef, uint32_t, CFIndex) = NULL;
static IOReturn (*fn_IOPMAssertionCreate)(CFStringRef, uint32_t, CFStringRef, IOPMAssertionID *) = NULL;
static IOReturn (*fn_IOPMAssertionRelease)(IOPMAssertionID) = NULL;
static void (*fn_BKSDisplayServicesSetBrightness)(float) = NULL;

static IOHIDEventSystemClientRef gHIDClient = NULL;
static IOPMAssertionID gAssertionID = kIOPMNullAssertionID;
static volatile sig_atomic_t gRunning = 1;
static NSString *gIPCToken = nil;
static BOOL gKeepAwakeEnabled = YES;

typedef struct {
    BOOL active;
    CGFloat x;
    CGFloat y;
} FingerState;

static FingerState gFingers[10];
static dispatch_queue_t gHIDQueue;

static void handleSignal(int sig) {
    gRunning = 0;
}

static BOOL loadSymbols(void) {
    void *iokit = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_LAZY);
    if (!iokit) return NO;
    fn_ClientCreate      = dlsym(iokit, "IOHIDEventSystemClientCreate");
    fn_DispatchEvent     = dlsym(iokit, "IOHIDEventSystemClientDispatchEvent");
    fn_CreateDigitizer   = dlsym(iokit, "IOHIDEventCreateDigitizerEvent");
    fn_CreateFinger      = dlsym(iokit, "IOHIDEventCreateDigitizerFingerEvent");
    fn_CreateKeyboard    = dlsym(iokit, "IOHIDEventCreateKeyboardEvent");
    fn_AppendEvent       = dlsym(iokit, "IOHIDEventAppendEvent");
    fn_SetInt            = dlsym(iokit, "IOHIDEventSetIntegerValue");
    fn_IOPMAssertionCreate  = dlsym(iokit, "IOPMAssertionCreateWithName");
    fn_IOPMAssertionRelease = dlsym(iokit, "IOPMAssertionRelease");

    void *bks = dlopen("/System/Library/PrivateFrameworks/BackBoardServices.framework/BackBoardServices", RTLD_LAZY);
    if (bks) {
        fn_BKSDisplayServicesSetBrightness = dlsym(bks, "BKSDisplayServicesSetBrightness");
    }
    return (fn_ClientCreate && fn_DispatchEvent && fn_CreateDigitizer && fn_CreateFinger && fn_AppendEvent && fn_SetInt);
}

static CGFloat clamp01(CGFloat v) {
    if (v < 0.0) return 0.0;
    if (v > 1.0) return 1.0;
    return v;
}

static void sendTouchEventInternal(uint32_t fingerID, NSString *phase, CGFloat nx, CGFloat ny) {
    if (!gHIDClient || fingerID >= 10) return;
    nx = clamp01(nx);
    ny = clamp01(ny);

    BOOL isDown = [phase isEqualToString:@"down"];
    BOOL isMove = [phase isEqualToString:@"move"];
    BOOL isUp = [phase isEqualToString:@"up"];
    BOOL isCancel = [phase isEqualToString:@"cancel"];

    if (isDown || isMove) {
        gFingers[fingerID].active = YES;
        gFingers[fingerID].x = nx;
        gFingers[fingerID].y = ny;
    } else if (isUp || isCancel) {
        gFingers[fingerID].active = NO;
        gFingers[fingerID].x = nx;
        gFingers[fingerID].y = ny;
    } else {
        return;
    }

    uint64_t ts = mach_absolute_time();
    uint32_t mask = isCancel
        ? kIOHIDDigitizerEventCancel
        : (isMove ? kIOHIDDigitizerEventPosition
                  : (kIOHIDDigitizerEventRange | kIOHIDDigitizerEventTouch | kIOHIDDigitizerEventPosition));

    BOOL anyTouching = NO;
    for (int i = 0; i < 10; i++) {
        if (gFingers[i].active) { anyTouching = YES; break; }
    }

    IOHIDEventRef parent = fn_CreateDigitizer(
        kCFAllocatorDefault, ts,
        kIOHIDDigitizerTransducerTypeHand,
        0, 0, mask, 0,
        0, 0, 0, 0, 0,
        false, anyTouching, 0
    );
    if (!parent) return;
    fn_SetInt(parent, kIOHIDEventFieldDigitizerIsDisplayIntegrated, 1);

    IOHIDEventRef child = fn_CreateFinger(
        kCFAllocatorDefault, ts,
        fingerID + 1, 2, mask,
        nx, ny, 0, 0, 0,
        (isDown || isMove), (isDown || isMove), 0
    );
    if (child) {
        fn_AppendEvent(parent, child);
        CFRelease(child);
    }

    fn_DispatchEvent(gHIDClient, parent);
    CFRelease(parent);
}

static void pressUsageButton(uint32_t usagePage, uint32_t usage, useconds_t holdUs) {
    if (!gHIDClient || !fn_CreateKeyboard) return;
    uint64_t ts = mach_absolute_time();
    IOHIDEventRef down = fn_CreateKeyboard(kCFAllocatorDefault, ts, usagePage, usage, true, 0);
    if (down) {
        fn_DispatchEvent(gHIDClient, down);
        CFRelease(down);
    }
    usleep(holdUs);
    IOHIDEventRef up = fn_CreateKeyboard(kCFAllocatorDefault, mach_absolute_time(), usagePage, usage, false, 0);
    if (up) {
        fn_DispatchEvent(gHIDClient, up);
        CFRelease(up);
    }
}

static void setKeepAwake(BOOL enabled) {
    gKeepAwakeEnabled = enabled;
    const char *flagPath = jbroot("/var/tmp/teslacast_keepawake.on");
    if (enabled) {
        FILE *f = fopen(flagPath, "w");
        if (f) { fputs("1\n", f); fclose(f); }
        if (gAssertionID == kIOPMNullAssertionID && fn_IOPMAssertionCreate) {
            fn_IOPMAssertionCreate(
                CFSTR("PreventUserIdleDisplaySleep"),
                255, // kIOPMAssertionLevelOn
                CFSTR("TeslaCast Remote Session"),
                &gAssertionID
            );
        }
    } else {
        unlink(flagPath);
        if (gAssertionID != kIOPMNullAssertionID && fn_IOPMAssertionRelease) {
            fn_IOPMAssertionRelease(gAssertionID);
            gAssertionID = kIOPMNullAssertionID;
        }
    }
}

static double freeMemoryMB(void) {
    vm_statistics64_data_t vmStat;
    mach_msg_type_number_t count = HOST_VM_INFO64_COUNT;
    vm_size_t pageSize = 16384;
    host_page_size(mach_host_self(), &pageSize);
    if (host_statistics64(mach_host_self(), HOST_VM_INFO64, (host_info64_t)&vmStat, &count) == KERN_SUCCESS) {
        uint64_t avail = (uint64_t)(vmStat.free_count + vmStat.inactive_count) * (uint64_t)pageSize;
        return (double)avail / (1024.0 * 1024.0);
    }
    return -1.0;
}

static NSString *thermalStateName(void) {
    if (@available(iOS 11.0, *)) {
        switch (NSProcessInfo.processInfo.thermalState) {
            case NSProcessInfoThermalStateNominal:  return @"nominal";
            case NSProcessInfoThermalStateFair:     return @"fair";
            case NSProcessInfoThermalStateSerious:  return @"serious";
            case NSProcessInfoThermalStateCritical: return @"critical";
        }
    }
    return @"unknown";
}

static NSDictionary *handleCommand(NSDictionary *msg) {
    if (gIPCToken.length > 0) {
        NSString *provided = [msg objectForKey:@"token"];
        if (![provided isKindOfClass:[NSString class]] || ![provided isEqualToString:gIPCToken]) {
            return @{@"ok": @NO, @"error": @"unauthorized"};
        }
    }

    NSString *cmd = msg[@"cmd"];
    if (![cmd isKindOfClass:[NSString class]]) {
        return @{@"ok": @NO, @"error": @"missing_cmd"};
    }

    if ([cmd isEqualToString:@"touch"]) {
        uint32_t fid = (uint32_t)([msg[@"id"] unsignedIntValue] % 10);
        NSString *phase = msg[@"phase"] ?: @"up";
        CGFloat x = [msg[@"x"] doubleValue];
        CGFloat y = [msg[@"y"] doubleValue];
        dispatch_async(gHIDQueue, ^{
            sendTouchEventInternal(fid, phase, x, y);
        });
        return @{@"ok": @YES};
    }

    if ([cmd isEqualToString:@"tap"] || [cmd isEqualToString:@"longpress"]) {
        CGFloat x = [msg[@"x"] doubleValue];
        CGFloat y = [msg[@"y"] doubleValue];
        int defaultMs = [cmd isEqualToString:@"longpress"] ? 650 : 60;
        int ms = msg[@"durationMs"] ? [msg[@"durationMs"] intValue] : defaultMs;
        ms = MAX(20, MIN(ms, 3000));
        dispatch_async(gHIDQueue, ^{
            sendTouchEventInternal(0, @"down", x, y);
            usleep((useconds_t)(ms * 1000));
            sendTouchEventInternal(0, @"up", x, y);
        });
        return @{@"ok": @YES};
    }

    if ([cmd isEqualToString:@"swipe"]) {
        CGFloat x1 = [msg[@"x1"] doubleValue], y1 = [msg[@"y1"] doubleValue];
        CGFloat x2 = [msg[@"x2"] doubleValue], y2 = [msg[@"y2"] doubleValue];
        int ms = msg[@"durationMs"] ? [msg[@"durationMs"] intValue] : 260;
        ms = MAX(60, MIN(ms, 2000));
        int steps = MAX(8, ms / 16);
        dispatch_async(gHIDQueue, ^{
            sendTouchEventInternal(0, @"down", x1, y1);
            for (int i = 1; i <= steps; i++) {
                usleep((useconds_t)((ms * 1000) / steps));
                CGFloat t = (CGFloat)i / (CGFloat)steps;
                sendTouchEventInternal(0, @"move", x1 + (x2 - x1) * t, y1 + (y2 - y1) * t);
            }
            sendTouchEventInternal(0, @"up", x2, y2);
        });
        return @{@"ok": @YES};
    }

    if ([cmd isEqualToString:@"scroll"]) {
        CGFloat x = msg[@"x"] ? [msg[@"x"] doubleValue] : 0.5;
        CGFloat y = msg[@"y"] ? [msg[@"y"] doubleValue] : 0.5;
        CGFloat dx = [msg[@"dx"] doubleValue] / 1200.0;
        CGFloat dy = [msg[@"dy"] doubleValue] / 1200.0;
        CGFloat x2 = clamp01(x + dx);
        CGFloat y2 = clamp01(y + dy);
        dispatch_async(gHIDQueue, ^{
            int steps = 10;
            sendTouchEventInternal(0, @"down", x, y);
            for (int i = 1; i <= steps; i++) {
                usleep(12000);
                CGFloat t = (CGFloat)i / (CGFloat)steps;
                sendTouchEventInternal(0, @"move", x + (x2 - x) * t, y + (y2 - y) * t);
            }
            sendTouchEventInternal(0, @"up", x2, y2);
        });
        return @{@"ok": @YES};
    }

    if ([cmd isEqualToString:@"button"]) {
        NSString *name = msg[@"name"] ?: @"";
        dispatch_async(gHIDQueue, ^{
            if ([name isEqualToString:@"home"]) {
                pressUsageButton(0x0C, 0x40, 80000); // Consumer Menu (Home)
            } else if ([name isEqualToString:@"switcher"]) {
                pressUsageButton(0x0C, 0x40, 60000);
                usleep(90000);
                pressUsageButton(0x0C, 0x40, 60000);
            } else if ([name isEqualToString:@"lock"] || [name isEqualToString:@"wake"]) {
                pressUsageButton(0x0C, 0x30, 80000); // Power
            } else if ([name isEqualToString:@"volup"]) {
                pressUsageButton(0x0C, 0xE9, 60000);
            } else if ([name isEqualToString:@"voldown"]) {
                pressUsageButton(0x0C, 0xEA, 60000);
            }
        });
        return @{@"ok": @YES};
    }

    if ([cmd isEqualToString:@"brightness"]) {
        float val = (float)clamp01([msg[@"value"] doubleValue]);
        if (fn_BKSDisplayServicesSetBrightness) {
            fn_BKSDisplayServicesSetBrightness(val);
            return @{@"ok": @YES, @"brightness": @(val)};
        }
        return @{@"ok": @NO, @"error": @"brightness_api_unavailable"};
    }

    if ([cmd isEqualToString:@"keepawake"]) {
        BOOL enabled = msg[@"enabled"] ? [msg[@"enabled"] boolValue] : YES;
        setKeepAwake(enabled);
        return @{@"ok": @YES, @"keepawake": @(gKeepAwakeEnabled)};
    }

    if ([cmd isEqualToString:@"status"]) {
        return @{
            @"ok": @YES,
            @"width": @750,
            @"height": @1334,
            @"keepawake": @(gKeepAwakeEnabled),
            @"thermal": thermalStateName(),
            @"ramFreeMB": @(round(freeMemoryMB() * 10.0) / 10.0)
        };
    }

    return @{@"ok": @NO, @"error": @"unknown_cmd"};
}

static void handleClient(int fd) {
    NSMutableData *buf = [NSMutableData data];
    uint8_t tmp[4096];

    while (gRunning) {
        ssize_t n = recv(fd, tmp, sizeof(tmp), 0);
        if (n <= 0) break;
        [buf appendBytes:tmp length:(NSUInteger)n];

        while (YES) {
            const uint8_t *bytes = buf.bytes;
            void *nl = memchr(bytes, '\n', buf.length);
            if (!nl) break;
            NSUInteger lineLen = (NSUInteger)((uint8_t *)nl - bytes);
            NSData *lineData = [buf subdataWithRange:NSMakeRange(0, lineLen)];
            [buf replaceBytesInRange:NSMakeRange(0, lineLen + 1) withBytes:NULL length:0];

            if (lineLen == 0) continue;
            NSError *err = nil;
            id obj = [NSJSONSerialization JSONObjectWithData:lineData options:0 error:&err];
            NSDictionary *resp;
            if (!err && [obj isKindOfClass:[NSDictionary class]]) {
                resp = handleCommand((NSDictionary *)obj);
            } else {
                resp = @{@"ok": @NO, @"error": @"invalid_json"};
            }
            NSData *outData = [NSJSONSerialization dataWithJSONObject:resp options:0 error:nil];
            if (outData) {
                NSMutableData *line = [outData mutableCopy];
                [line appendBytes:"\n" length:1];
                send(fd, line.bytes, line.length, MSG_NOSIGNAL);
            }
        }
    }
    close(fd);
}

int main(int argc, char *argv[]) {
    @autoreleasepool {
        uint16_t port = 47102;
        for (int i = 1; i < argc - 1; i++) {
            if (strcmp(argv[i], "--port") == 0) port = (uint16_t)atoi(argv[i + 1]);
        }

        const char *envTok = getenv("TESLACAST_IPC_TOKEN");
        if (envTok && strlen(envTok) > 0) gIPCToken = [NSString stringWithUTF8String:envTok];

        signal(SIGINT, handleSignal);
        signal(SIGTERM, handleSignal);
        signal(SIGPIPE, SIG_IGN);

        gHIDQueue = dispatch_queue_create("com.teslacast.hid", DISPATCH_QUEUE_SERIAL);
        if (!loadSymbols()) {
            fprintf(stderr, "[iphonetd] FATAL: Failed to load IOKit symbols\n");
            return 1;
        }
        gHIDClient = fn_ClientCreate(kCFAllocatorDefault);
        if (!gHIDClient) {
            fprintf(stderr, "[iphonetd] FATAL: IOHIDEventSystemClientCreate returned NULL\n");
            return 2;
        }

        setKeepAwake(YES);

        int serverFD = socket(AF_INET, SOCK_STREAM, 0);
        if (serverFD < 0) {
            perror("[iphonetd] socket");
            return 3;
        }
        int opt = 1;
        setsockopt(serverFD, SOL_SOCKET, SO_REUSEADDR, &opt, sizeof(opt));

        struct sockaddr_in addr;
        memset(&addr, 0, sizeof(addr));
        addr.sin_family = AF_INET;
        addr.sin_addr.s_addr = inet_addr("127.0.0.1"); // Loopback ONLY
        addr.sin_port = htons(port);

        if (bind(serverFD, (struct sockaddr *)&addr, sizeof(addr)) != 0) {
            perror("[iphonetd] bind");
            close(serverFD);
            return 4;
        }
        if (listen(serverFD, 8) != 0) {
            perror("[iphonetd] listen");
            close(serverFD);
            return 5;
        }

        fprintf(stdout, "[iphonetd] Listening on 127.0.0.1:%u (keepawake=ON, thermal=%s)\n",
                port, [thermalStateName() UTF8String]);
        fflush(stdout);

        while (gRunning) {
            struct sockaddr_in cli;
            socklen_t len = sizeof(cli);
            int cfd = accept(serverFD, (struct sockaddr *)&cli, &len);
            if (cfd < 0) continue;
            dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
                handleClient(cfd);
            });
        }

        setKeepAwake(NO);
        close(serverFD);
        if (gHIDClient) CFRelease(gHIDClient);
        return 0;
    }
}
