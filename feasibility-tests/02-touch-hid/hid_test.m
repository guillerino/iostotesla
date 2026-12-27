// Feasibility Test 02: System-Wide HID Touch Injection on iOS 16.6.1 (iPhone 8, arm64)
// Compiles with roothide/theos (ARCHS=arm64, THEOS_PACKAGE_SCHEME=roothide)
// Usage on iPhone: sudo hid_test tap 0.5 0.5
//                  sudo hid_test swipe 0.5 0.8 0.5 0.2 300
//                  sudo hid_test longpress 0.5 0.5 650

#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>
#import <mach/mach_time.h>
#import <dlfcn.h>
#import <unistd.h>

typedef CFTypeRef IOHIDEventRef;
typedef CFTypeRef IOHIDEventSystemClientRef;

enum {
    kIOHIDDigitizerTransducerTypeHand = 3,
    kIOHIDDigitizerEventRange = 1 << 0,
    kIOHIDDigitizerEventTouch = 1 << 1,
    kIOHIDDigitizerEventPosition = 1 << 2,
    kIOHIDEventFieldDigitizerIsDisplayIntegrated = (11 << 16) | 25
};

static IOHIDEventSystemClientRef (*fn_ClientCreate)(CFAllocatorRef) = NULL;
static void (*fn_DispatchEvent)(IOHIDEventSystemClientRef, IOHIDEventRef) = NULL;
static IOHIDEventRef (*fn_CreateDigitizer)(CFAllocatorRef, uint64_t, uint32_t, uint32_t, uint32_t, uint32_t, uint32_t, CGFloat, CGFloat, CGFloat, CGFloat, CGFloat, Boolean, Boolean, uint32_t) = NULL;
static IOHIDEventRef (*fn_CreateFinger)(CFAllocatorRef, uint64_t, uint32_t, uint32_t, uint32_t, CGFloat, CGFloat, CGFloat, CGFloat, CGFloat, Boolean, Boolean, uint32_t) = NULL;
static void (*fn_AppendEvent)(IOHIDEventRef, IOHIDEventRef) = NULL;
static void (*fn_SetInt)(IOHIDEventRef, uint32_t, CFIndex) = NULL;

static BOOL loadIOKitSymbols(void) {
    void *h = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_LAZY);
    if (!h) return NO;
    fn_ClientCreate   = dlsym(h, "IOHIDEventSystemClientCreate");
    fn_DispatchEvent  = dlsym(h, "IOHIDEventSystemClientDispatchEvent");
    fn_CreateDigitizer = dlsym(h, "IOHIDEventCreateDigitizerEvent");
    fn_CreateFinger   = dlsym(h, "IOHIDEventCreateDigitizerFingerEvent");
    fn_AppendEvent    = dlsym(h, "IOHIDEventAppendEvent");
    fn_SetInt         = dlsym(h, "IOHIDEventSetIntegerValue");
    return (fn_ClientCreate && fn_DispatchEvent && fn_CreateDigitizer && fn_CreateFinger && fn_AppendEvent && fn_SetInt);
}

static void dispatchTouch(IOHIDEventSystemClientRef client, uint32_t fingerID, BOOL isTouching, BOOL isMove, CGFloat nx, CGFloat ny) {
    uint64_t ts = mach_absolute_time();
    uint32_t mask = isMove
        ? kIOHIDDigitizerEventPosition
        : (kIOHIDDigitizerEventRange | kIOHIDDigitizerEventTouch | kIOHIDDigitizerEventPosition);

    IOHIDEventRef parent = fn_CreateDigitizer(
        kCFAllocatorDefault, ts,
        kIOHIDDigitizerTransducerTypeHand,
        0, 0, mask, 0,
        0, 0, 0, 0, 0,
        false, isTouching, 0
    );
    fn_SetInt(parent, kIOHIDEventFieldDigitizerIsDisplayIntegrated, 1);

    IOHIDEventRef child = fn_CreateFinger(
        kCFAllocatorDefault, ts,
        fingerID, 2, mask,
        nx, ny, 0, 0, 0,
        isTouching, isTouching, 0
    );
    fn_AppendEvent(parent, child);
    fn_DispatchEvent(client, parent);

    CFRelease(child);
    CFRelease(parent);
}

int main(int argc, char *argv[]) {
    @autoreleasepool {
        if (argc < 2) {
            fprintf(stderr, "Usage:\n  %s tap <nx> <ny> [ms]\n  %s longpress <nx> <ny> [ms]\n  %s swipe <x1> <y1> <x2> <y2> [ms]\n", argv[0], argv[0], argv[0]);
            return 1;
        }
        if (!loadIOKitSymbols()) {
            fprintf(stderr, "ERROR: Failed to resolve IOHIDEvent symbols from IOKit.framework\n");
            return 2;
        }
        IOHIDEventSystemClientRef client = fn_ClientCreate(kCFAllocatorDefault);
        if (!client) {
            fprintf(stderr, "ERROR: IOHIDEventSystemClientCreate returned NULL (missing entitlements or root?)\n");
            return 3;
        }

        NSString *cmd = [NSString stringWithUTF8String:argv[1]];
        if ([cmd isEqualToString:@"tap"] && argc >= 4) {
            CGFloat x = atof(argv[2]), y = atof(argv[3]);
            int ms = argc >= 5 ? atoi(argv[4]) : 60;
            dispatchTouch(client, 1, YES, NO, x, y);
            usleep((useconds_t)(ms * 1000));
            dispatchTouch(client, 1, NO, NO, x, y);
            printf("OK: tap (%.3f, %.3f) %dms\n", x, y, ms);
        } else if ([cmd isEqualToString:@"longpress"] && argc >= 4) {
            CGFloat x = atof(argv[2]), y = atof(argv[3]);
            int ms = argc >= 5 ? atoi(argv[4]) : 650;
            dispatchTouch(client, 1, YES, NO, x, y);
            usleep((useconds_t)(ms * 1000));
            dispatchTouch(client, 1, NO, NO, x, y);
            printf("OK: longpress (%.3f, %.3f) %dms\n", x, y, ms);
        } else if ([cmd isEqualToString:@"swipe"] && argc >= 6) {
            CGFloat x1 = atof(argv[2]), y1 = atof(argv[3]);
            CGFloat x2 = atof(argv[4]), y2 = atof(argv[5]);
            int ms = argc >= 7 ? atoi(argv[6]) : 300;
            int steps = MAX(10, ms / 16);
            dispatchTouch(client, 1, YES, NO, x1, y1);
            for (int i = 1; i <= steps; i++) {
                usleep((useconds_t)((ms * 1000) / steps));
                CGFloat t = (CGFloat)i / (CGFloat)steps;
                dispatchTouch(client, 1, YES, YES, x1 + (x2 - x1) * t, y1 + (y2 - y1) * t);
            }
            dispatchTouch(client, 1, NO, NO, x2, y2);
            printf("OK: swipe (%.3f,%.3f)->(%.3f,%.3f) %dms\n", x1, y1, x2, y2, ms);
        } else {
            fprintf(stderr, "ERROR: Invalid arguments\n");
            CFRelease(client);
            return 1;
        }
        CFRelease(client);
        return 0;
    }
}
