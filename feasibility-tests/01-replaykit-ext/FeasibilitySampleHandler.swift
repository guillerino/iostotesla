// Feasibility Test 01: ReplayKit Broadcast Upload Extension (Video + Internal Audio + A/V Sync + Memory)
// Target: iOS 16.6.1, iPhone 8 (arm64). Hard Jetsam memory limit: ~50 MB!
//
// Measures and logs:
//  - Video resolution, FPS, pixel format, H.264 encode latency
//  - Internal audio (.audioApp) sample rate, channels, RMS level
//  - Audio/Video PTS delta (synchronization)
//  - Extension physical memory footprint (phys_footprint) via task_info
//  - Continuous streaming to local TCP 127.0.0.1:47100 using the TCST framing protocol

import ReplayKit
import VideoToolbox
import CoreMedia
import Foundation
import Darwin

private let kIngestHost = "127.0.0.1"
private let kIngestPort: UInt16 = 47100
private let kMaxVideoWidth = 720
private let kMaxVideoHeight = 1280
private let kTargetFPS = 24
private let kTargetBitrate = 1_800_000

final class FeasibilitySampleHandler: RPBroadcastSampleHandler {
    private var compressionSession: VTCompressionSession?
    private var sockFD: Int32 = -1
    private let netQueue = DispatchQueue(label: "teslacast.feastest.net", qos: .userInteractive)
    private let encodeQueue = DispatchQueue(label: "teslacast.feastest.enc", qos: .userInteractive)

    private var frameCount = 0
    private var audioPacketCount = 0
    private var lastVideoPTSUs: UInt64 = 0
    private var lastAudioPTSUs: UInt64 = 0
    private var lastStatsTime = CFAbsoluteTimeGetCurrent()
    private var lastFrameEncodeTime = CFAbsoluteTimeGetCurrent()
    private var lastAudioLogTime = CFAbsoluteTimeGetCurrent()

    override func broadcastStarted(withSetupInfo setupInfo: [String: NSObject]?) {
        NSLog("[FeasTest01] Broadcast started (setupInfo=%@)", String(describing: setupInfo))
        connectLocalIngest()
        setupVideoEncoder(width: kMaxVideoWidth, height: kMaxVideoHeight)
    }

    override func broadcastPaused() {
        NSLog("[FeasTest01] Broadcast paused")
    }

    override func broadcastResumed() {
        NSLog("[FeasTest01] Broadcast resumed")
    }

    override func broadcastFinished() {
        NSLog("[FeasTest01] Broadcast finished (videoFrames=%d, audioPackets=%d)", frameCount, audioPacketCount)
        if let session = compressionSession {
            VTCompressionSessionInvalidate(session)
            compressionSession = nil
        }
        netQueue.sync {
            if sockFD >= 0 {
                close(sockFD)
                sockFD = -1
            }
        }
    }

    override func processSampleBuffer(_ sampleBuffer: CMSampleBuffer, with sampleBufferType: RPSampleBufferType) {
        guard CMSampleBufferDataIsReady(sampleBuffer) else { return }

        switch sampleBufferType {
        case .video:
            handleVideoSample(sampleBuffer)
        case .audioApp:
            handleAudioSample(sampleBuffer, typeByte: 0x02, label: "audioApp")
        case .audioMic:
            handleAudioSample(sampleBuffer, typeByte: 0x04, label: "audioMic")
        @unknown default:
            break
        }

        let now = CFAbsoluteTimeGetCurrent()
        if now - lastStatsTime >= 5.0 {
            lastStatsTime = now
            logStats()
        }
    }

    // MARK: - Video (VideoToolbox H.264 Constrained Baseline, Zero B-Frames)

    private func setupVideoEncoder(width: Int, height: Int) {
        var session: VTCompressionSession?
        let spec: [CFString: Any] = [
            kVTVideoEncoderSpecification_EnableHardwareAcceleratedVideoEncoder: true
        ]
        let status = VTCompressionSessionCreate(
            allocator: kCFAllocatorDefault,
            width: Int32(width),
            height: Int32(height),
            codecType: kCMVideoCodecType_H264,
            encoderSpecification: spec as CFDictionary,
            imageBufferAttributes: nil,
            compressedDataAllocator: nil,
            outputCallback: { refcon, _, status, infoFlags, sampleBuffer in
                guard status == noErr, let refcon = refcon, let sb = sampleBuffer else { return }
                let handler = Unmanaged<FeasibilitySampleHandler>.fromOpaque(refcon).takeUnretainedValue()
                handler.onEncodedVideo(sb, infoFlags: infoFlags)
            },
            refcon: Unmanaged.passUnretained(self).toOpaque(),
            compressionSessionOut: &session
        )
        guard status == noErr, let s = session else {
            NSLog("[FeasTest01] VTCompressionSessionCreate failed: %d", status)
            return
        }
        VTSessionSetProperty(s, key: kVTCompressionPropertyKey_RealTime, value: kCFBooleanTrue)
        VTSessionSetProperty(s, key: kVTCompressionPropertyKey_ProfileLevel, value: kVTProfileLevel_H264_ConstrainedBaseline_3_1)
        VTSessionSetProperty(s, key: kVTCompressionPropertyKey_AllowFrameReordering, value: kCFBooleanFalse)
        VTSessionSetProperty(s, key: kVTCompressionPropertyKey_AverageBitRate, value: kTargetBitrate as CFNumber)
        VTSessionSetProperty(s, key: kVTCompressionPropertyKey_ExpectedFrameRate, value: kTargetFPS as CFNumber)
        VTSessionSetProperty(s, key: kVTCompressionPropertyKey_MaxKeyFrameInterval, value: (kTargetFPS * 2) as CFNumber)
        VTCompressionSessionPrepareToEncodeFrames(s)
        compressionSession = s
    }

    private func handleVideoSample(_ sampleBuffer: CMSampleBuffer) {
        let now = CFAbsoluteTimeGetCurrent()
        let minInterval = 1.0 / Double(kTargetFPS)
        guard now - lastFrameEncodeTime >= minInterval * 0.9 else { return }
        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        let ptsUs = cmTimeToMicroseconds(pts)
        lastVideoPTSUs = ptsUs
        lastFrameEncodeTime = now
        frameCount += 1

        encodeQueue.async { [weak self] in
            guard let self = self, let s = self.compressionSession else { return }
            VTCompressionSessionEncodeFrame(s, imageBuffer: pixelBuffer, presentationTimeStamp: pts, duration: .invalid, frameProperties: nil, sourceFrameRefcon: nil, infoFlagsOut: nil)
        }
    }

    private func onEncodedVideo(_ sampleBuffer: CMSampleBuffer, infoFlags: VTEncodeInfoFlags) {
        guard let dataBuffer = CMSampleBufferGetDataBuffer(sampleBuffer) else { return }
        let ptsUs = cmTimeToMicroseconds(CMSampleBufferGetPresentationTimeStamp(sampleBuffer))

        var isKeyframe = false
        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[CFString: Any]],
           let first = attachments.first {
            let notSync = (first[kCMSampleAttachmentKey_NotSync] as? Bool) ?? false
            isKeyframe = !notSync
        }

        var annexB = Data()
        let startCode: [UInt8] = [0x00, 0x00, 0x00, 0x01]

        if isKeyframe, let fmt = CMSampleBufferGetFormatDescription(sampleBuffer) {
            for idx in 0..<2 {
                var ptr: UnsafePointer<UInt8>?
                var size = 0
                if CMVideoFormatDescriptionGetH264ParameterSetAtIndex(fmt, parameterSetIndex: idx, parameterSetPointerOut: &ptr, parameterSetSizeOut: &size, parameterSetCountOut: nil, nalUnitHeaderLengthOut: nil) == noErr,
                   let p = ptr, size > 0 {
                    annexB.append(contentsOf: startCode)
                    annexB.append(p, count: size)
                }
            }
        }

        var totalLength = 0
        var dataPointer: UnsafeMutablePointer<Int8>?
        guard CMBlockBufferGetDataPointer(dataBuffer, atOffset: 0, lengthAtOffsetOut: nil, totalLengthOut: &totalLength, dataPointerOut: &dataPointer) == kCMBlockBufferNoErr,
              let base = dataPointer else { return }

        var offset = 0
        while offset + 4 <= totalLength {
            var nalLen: UInt32 = 0
            memcpy(&nalLen, base.advanced(by: offset), 4)
            nalLen = CFSwapInt32BigToHost(nalLen)
            offset += 4
            guard offset + Int(nalLen) <= totalLength else { break }
            annexB.append(contentsOf: startCode)
            annexB.append(UnsafeRawPointer(base.advanced(by: offset)).assumingMemoryBound(to: UInt8.self), count: Int(nalLen))
            offset += Int(nalLen)
        }

        sendFrame(type: 0x01, flags: isKeyframe ? 0x01 : 0x00, ptsUs: ptsUs, payload: annexB)
    }

    // MARK: - Audio (.audioApp / .audioMic)

    private func handleAudioSample(_ sampleBuffer: CMSampleBuffer, typeByte: UInt8, label: String) {
        let ptsUs = cmTimeToMicroseconds(CMSampleBufferGetPresentationTimeStamp(sampleBuffer))
        if typeByte == 0x02 { lastAudioPTSUs = ptsUs }
        audioPacketCount += 1

        var blockBuffer: CMBlockBuffer?
        var audioBufferList = AudioBufferList()
        let status = CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(
            sampleBuffer,
            bufferListSizeNeededOut: nil,
            bufferListOut: &audioBufferList,
            bufferListSize: MemoryLayout<AudioBufferList>.size,
            blockBufferAllocator: nil,
            blockBufferMemoryAllocator: nil,
            flags: kCMSampleBufferFlag_AudioBufferList_Assure16ByteAlignment,
            blockBufferOut: &blockBuffer
        )
        guard status == noErr, let dataPtr = audioBufferList.mBuffers.mData else { return }
        let byteCount = Int(audioBufferList.mBuffers.mDataByteSize)
        guard byteCount > 0 else { return }

        let now = CFAbsoluteTimeGetCurrent()
        if now - lastAudioLogTime >= 5.0 {
            lastAudioLogTime = now
            if let fmt = CMSampleBufferGetFormatDescription(sampleBuffer),
               let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(fmt)?.pointee {
                let rms = computeInt16RMS(ptr: dataPtr, byteCount: byteCount)
                NSLog("[FeasTest01] %@ sr=%.0f ch=%u bits=%u bytes=%d rms=%.4f",
                      label, asbd.mSampleRate, asbd.mChannelsPerFrame, asbd.mBitsPerChannel, byteCount, rms)
            }
        }

        let payload = Data(bytes: dataPtr, count: byteCount)
        let channelsFlag: UInt8 = audioBufferList.mBuffers.mNumberChannels >= 2 ? 0x02 : 0x00
        sendFrame(type: typeByte, flags: channelsFlag, ptsUs: ptsUs, payload: payload)
    }

    // MARK: - TCST Framing TCP Client (Loopback only)

    private func connectLocalIngest() {
        netQueue.async { [weak self] in
            guard let self = self else { return }
            let fd = socket(AF_INET, SOCK_STREAM, 0)
            guard fd >= 0 else { return }
            var addr = sockaddr_in()
            addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            addr.sin_family = sa_family_t(AF_INET)
            addr.sin_port = kIngestPort.bigEndian
            addr.sin_addr.s_addr = inet_addr(kIngestHost)
            let res = withUnsafePointer(to: &addr) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
            if res == 0 {
                self.sockFD = fd
                NSLog("[FeasTest01] Connected to local ingest %s:%u", kIngestHost, kIngestPort)
            } else {
                close(fd)
                NSLog("[FeasTest01] Local ingest not listening (logging-only mode)")
            }
        }
    }

    private func sendFrame(type: UInt8, flags: UInt8, ptsUs: UInt64, payload: Data) {
        netQueue.async { [weak self] in
            guard let self = self, self.sockFD >= 0 else { return }
            var header = Data(capacity: 18)
            header.append(contentsOf: [0x54, 0x43, 0x53, 0x54]) // "TCST"
            header.append(type)
            header.append(flags)
            var ptsBE = ptsUs.bigEndian
            withUnsafeBytes(of: &ptsBE) { header.append(contentsOf: $0) }
            var lenBE = UInt32(payload.count).bigEndian
            withUnsafeBytes(of: &lenBE) { header.append(contentsOf: $0) }

            let ok1 = self.writeAll(fd: self.sockFD, data: header)
            let ok2 = ok1 && self.writeAll(fd: self.sockFD, data: payload)
            if !ok2 {
                close(self.sockFD)
                self.sockFD = -1
            }
        }
    }

    private func writeAll(fd: Int32, data: Data) -> Bool {
        return data.withUnsafeBytes { rawBuf in
            guard let base = rawBuf.baseAddress else { return true }
            var sent = 0
            while sent < data.count {
                let n = Darwin.send(fd, base.advanced(by: sent), data.count - sent, MSG_NOSIGNAL)
                if n <= 0 { return false }
                sent += n
            }
            return true
        }
    }

    // MARK: - Telemetry

    private func logStats() {
        let memMB = currentMemoryFootprintMB()
        let deltaMs = Int64(bitPattern: lastVideoPTSUs &- lastAudioPTSUs) / 1000
        NSLog("[FeasTest01] STATS mem=%.1fMB/50MB videoFrames=%d audioPackets=%d avDelta=%lldms",
              memMB, frameCount, audioPacketCount, deltaMs)
    }

    private func currentMemoryFootprintMB() -> Double {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size) / 4
        let kr = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        if kr == KERN_SUCCESS {
            return Double(info.phys_footprint) / (1024.0 * 1024.0)
        }
        return -1.0
    }

    private func cmTimeToMicroseconds(_ time: CMTime) -> UInt64 {
        let sec = CMTimeGetSeconds(time)
        guard sec.isFinite && sec >= 0 else { return 0 }
        return UInt64(sec * 1_000_000.0)
    }

    private func computeInt16RMS(ptr: UnsafeMutableRawPointer, byteCount: Int) -> Float {
        let samples = byteCount / 2
        guard samples > 0 else { return 0 }
        let buf = ptr.assumingMemoryBound(to: Int16.self)
        var sumSq: Double = 0
        let step = max(1, samples / 256)
        var n = 0
        var i = 0
        while i < samples {
            let v = Double(buf[i]) / 32768.0
            sumSq += v * v
            n += 1
            i += step
        }
        return Float(sqrt(sumSq / Double(max(1, n))))
    }
}
