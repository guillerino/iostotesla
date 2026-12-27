// Feasibility Test 03: Fallback Screen Capture via CARenderServerRenderDisplay + IOSurface
// Use ONLY if ReplayKit Broadcast Extension cannot run persistently on iOS 16.6.1.
// Measures single-frame capture latency and output pixel buffer dimensions.

#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>
#import <IOSurface/IOSurfaceRef.h>
#import <QuartzCore/QuartzCore.h>
#import <dlfcn.h>
#import <mach/mach_time.h>

extern void CARenderServerRenderDisplay(kern_return_t a, CFStringRef b, IOSurfaceRef surface, int x, int y);

static IOSurfaceRef createBGRA8Surface(size_t w, size_t h) {
    size_t bpe = 4;
    size_t bpr = IOSurfaceAlignProperty(kIOSurfaceBytesPerRow, w * bpe);
    size_t total = IOSurfaceAlignProperty(kIOSurfaceAllocSize, bpr * h);
    NSDictionary *props = @{
        (__bridge NSString *)kIOSurfaceWidth: @(w),
        (__bridge NSString *)kIOSurfaceHeight: @(h),
        (__bridge NSString *)kIOSurfaceBytesPerElement: @(bpe),
        (__bridge NSString *)kIOSurfaceBytesPerRow: @(bpr),
        (__bridge NSString *)kIOSurfaceAllocSize: @(total),
        (__bridge NSString *)kIOSurfacePixelFormat: @(0x42475241) // 'BGRA'
    };
    return IOSurfaceCreate((__bridge CFDictionaryRef)props);
}

int main(int argc, char *argv[]) {
    @autoreleasepool {
        size_t w = 750, h = 1334;
        IOSurfaceRef surf = createBGRA8Surface(w, h);
        if (!surf) {
            fprintf(stderr, "ERROR: IOSurfaceCreate failed\n");
            return 1;
        }
        mach_timebase_info_data_t tb;
        mach_timebase_info(&tb);

        void *qc = dlopen("/System/Library/Frameworks/QuartzCore.framework/QuartzCore", RTLD_LAZY);
        void (*fnRender)(kern_return_t, CFStringRef, IOSurfaceRef, int, int) = dlsym(qc, "CARenderServerRenderDisplay");
        if (!fnRender) {
            fprintf(stderr, "ERROR: CARenderServerRenderDisplay symbol not found\n");
            CFRelease(surf);
            return 2;
        }

        const int iterations = 10;
        uint64_t t0 = mach_absolute_time();
        for (int i = 0; i < iterations; i++) {
            fnRender(0, CFSTR("LCD"), surf, 0, 0);
        }
        uint64_t t1 = mach_absolute_time();
        double ms = (double)((t1 - t0) * tb.numer / tb.denom) / 1e6;

        IOSurfaceLock(surf, kIOSurfaceLockReadOnly, NULL);
        uint8_t *px = (uint8_t *)IOSurfaceGetBaseAddress(surf);
        uint64_t nonZero = 0;
        size_t sampleLen = MIN(IOSurfaceGetAllocSize(surf), (size_t)65536);
        for (size_t i = 0; i < sampleLen; i++) if (px[i] != 0) nonZero++;
        IOSurfaceUnlock(surf, kIOSurfaceLockReadOnly, NULL);

        printf("OK: captured %d frames (%zux%zu) avg=%.2fms nonZeroSampleBytes=%llu/%zu\n",
               iterations, w, h, ms / iterations, nonZero, sampleLen);
        CFRelease(surf);
        return (nonZero > 0) ? 0 : 3;
    }
}
