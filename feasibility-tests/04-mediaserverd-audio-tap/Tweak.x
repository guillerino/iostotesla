// Feasibility Test 04: Fallback internal audio tap inside mediaserverd
// Modeled after the MIT-licensed AudioSnapshotServer2 pattern by Ryan Nair.
// Note: Audit confirmed /rootfs/usr/sbin/mediaserverd is the active audio daemon on iOS 16.6.1.
// Sends raw int16 LE PCM frames via UDP to 127.0.0.1:47101 ONLY when enabled/reachable.
//
// IMPORTANT: Must be tested on the real iPhone 8 with caution; disabling/uninstalling
// removes the dylib from /usr/lib/TweakInject and restarts mediaserverd cleanly.

#import <Foundation/Foundation.h>
#import <AudioToolbox/AudioToolbox.h>
#import <sys/socket.h>
#import <netinet/in.h>
#import <arpa/inet.h>
#import <unistd.h>
#import <roothide.h>

static int gUdpFD = -1;
static struct sockaddr_in gDest;
static BOOL gEnabled = NO;

static void ensureSocket(void) {
    if (gUdpFD >= 0) return;
    gUdpFD = socket(AF_INET, SOCK_DGRAM, 0);
    if (gUdpFD < 0) return;
    memset(&gDest, 0, sizeof(gDest));
    gDest.sin_family = AF_INET;
    gDest.sin_port = htons(47101);
    inet_pton(AF_INET, "127.0.0.1", &gDest.sin_addr);
    gEnabled = (access(jbroot("/var/tmp/teslacast_audio_tap.on"), F_OK) == 0);
}

static void emitPCMFromBufferList(const AudioBufferList *ioData, UInt32 inNumberFrames) {
    if (!gEnabled || !ioData || ioData->mNumberBuffers == 0 || inNumberFrames == 0) return;
    const AudioBuffer *buf = &ioData->mBuffers[0];
    if (!buf->mData || buf->mDataByteSize == 0) return;

    // Limit single UDP packet to avoid fragmentation (max ~1400 bytes payload)
    size_t copyBytes = MIN((size_t)buf->mDataByteSize, (size_t)1280);
    uint8_t pkt[4 + 1280];
    pkt[0] = 'T'; pkt[1] = 'P'; pkt[2] = 'C'; pkt[3] = 'M';
    memcpy(pkt + 4, buf->mData, copyBytes);
    sendto(gUdpFD, pkt, 4 + copyBytes, MSG_DONTWAIT, (struct sockaddr *)&gDest, sizeof(gDest));
}

%hookf(OSStatus, AudioUnitRender, AudioUnit inUnit, AudioUnitRenderActionFlags *ioActionFlags, const AudioTimeStamp *inTimeStamp, UInt32 inOutputBusNumber, UInt32 inNumberFrames, AudioBufferList *ioData) {
    OSStatus status = %orig(inUnit, ioActionFlags, inTimeStamp, inOutputBusNumber, inNumberFrames, ioData);
    if (status == noErr && inOutputBusNumber == 0) {
        static int tick = 0;
        if ((tick++ % 500) == 0) {
            gEnabled = (access(jbroot("/var/tmp/teslacast_audio_tap.on"), F_OK) == 0);
        }
        if (gEnabled) emitPCMFromBufferList(ioData, inNumberFrames);
    }
    return status;
}

%ctor {
    ensureSocket();
    NSLog(@"[TeslaCastAudioTap] Loaded inside mediaserverd (enabled=%d)", gEnabled);
}
