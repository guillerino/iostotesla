// SampleHandler.swift — Production ReplayKit Broadcast Upload Extension
// Captures system screen (.video) + internal audio (.audioApp) + optional mic (.audioMic)
// Encodes H.264 Constrained Baseline (zero B-frames) using hardware VideoToolbox (A11 Bionic)
// Streams framed TCST packets to local teslacast-server on 127.0.0.1:47100.
// Enforces a strict memory guard to stay safely below iOS 16's ~50 MB extension Jetsam limit.

import ReplayKit
import VideoToolbox
import AVFoundation
import CoreMedia
import Foundation
import Darwin

final class SampleHandler: RPBroadcastSampleHandler {
    private let ingestHost = "127.0.0.1"
    private let ingestPort: UInt16 = 47100
    private let maxLongEdge = 1280
    private let baseFPS = 24
    private let baseBitrate = 1_800_000

    private let appGroupID = "group.com.teslacast.shared"
    private let encodeQueue = DispatchQueue(label: "com.teslacast.broadcast.enc", qos: .userInteractive)
    private let netQueue = DispatchQueue(label: "com.teslacast.broadcast.net", qos: .userInteractive)

    private var vtSession: VTCompressionSession?
    private var transferSession: VTPixelTransferSession?
    private var pool: CVPixelBufferPool?
    private var encoderWidth = 0
    private var encoderHeight = 0

    private var audioConverter: AVAudioConverter?
    private var targetAudioFormat: AVAudioFormat?
    private var sendMicAudio = false

    private var sockFD: Int32 = -1
    private var lastConnectAttempt = 0.0
    private var lastFrameSentTime = 0.0
    private var lastTelemetryTime = 0.0
    private var currentFPS = 24
    private var forceNextKeyframe = false
    private var frameCount: UInt64 = 0
    private var audioPackets: UInt64 = 0

    override func broadcastStarted(withSetupInfo setupInfo: [String: NSObject]?) {
        let defaults = UserDefaults(suiteName: appGroupID)
        sendMicAudio = defaults?.bool(forKey: "includeMicAudio") ?? false
        currentFPS = max(10, min(30, defaults?.integer(forKey: "targetFPS") ?? baseFPS))
        if currentFPS == 0 { currentFPS = baseFPS }

        targetAudioFormat = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 48000, channels: 1, interleaved: true)
        VTPixelTransferSessionCreate(allocator: kCFAllocatorDefault, pixelTransferSessionOut: &transferSession)

        connectIfNeeded(force: true)
        NSLog("[TeslaCastBroadcast] Started (fps=%d, mic=%d)", currentFPS, sendMicAudio ? 1 : 0)
    }

    override func broadcastPaused() {
        NSLog("[TeslaCastBroadcast] Paused")
    }

    override func broadcastResumed() {
        forceNextKeyframe = true
        NSLog("[TeslaCastBroadcast] Resumed")
    }

    override func broadcastFinished() {
        encodeQueue.sync {
            teardownVideoPipeline()
        }
        netQueue.sync {
            if sockFD >= 0 {
                close(sockFD)
                sockFD = -1
            }
        }
        if let ts = transferSession {
            VTPixelTransferSessionInvalidate(ts)
            transferSession = nil
        }
        NSLog("[TeslaCastBroadcast] Finished (video=%llu, audio=%llu)", frameCount, audioPackets)
    }

    override func processSampleBuffer(_ sampleBuffer: CMSampleBuffer, with sampleBufferType: RPSampleBufferType) {
        guard CMSampleBufferDataIsReady(sampleBuffer) else { return }

        connectIfNeeded(force: false)

        switch sampleBufferType {
        case .video:
            processVideo(sampleBuffer)
        case .audioApp:
            processAudio(sampleBuffer, typeByte: 0x02)
        case .audioMic:
            if sendMicAudio {
                processAudio(sampleBuffer, typeByte: 0x04)
            }
        @unknown default:
            break
        }

        let now = CFAbsoluteTimeGetCurrent()
        if now - lastTelemetryTime >= 2.0 {
            lastTelemetryTime = now
            emitTelemetry()
        }
    }

    // MARK: - Video Pipeline (Scale + H.264 Hardware Encode)

    private func processVideo(_ sampleBuffer: CMSampleBuffer) {
        let now = CFAbsoluteTimeGetCurrent()
        let memMB = currentMemoryFootprintMB()
        // Memory guard: throttle FPS if Jetsam 50 MB ceiling is getting close
        let effectiveFPS = memMB > 38.0 ? 8 : (memMB > 32.0 ? 15 : currentFPS)
        let minInterval = 1.0 / Double(effectiveFPS)
        guard now - lastFrameSentTime >= minInterval * 0.9 else { return }

        guard let srcBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        let srcW = CVPixelBufferGetWidth(srcBuffer)
        let srcH = CVPixelBufferGetHeight(srcBuffer)
        let (dstW, dstH) = computeScaledDimensions(srcW: srcW, srcH: srcH, maxLongEdge: maxLongEdge)

        let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        lastFrameSentTime = now
        frameCount += 1

        CVPixelBufferRetain(srcBuffer)
        encodeQueue.async { [weak self] in
            defer { CVPixelBufferRelease(srcBuffer) }
            guard let self = self else { return }

            if self.vtSession == nil || self.encoderWidth != dstW || self.encoderHeight != dstH {
                self.teardownVideoPipeline()
                self.setupVideoPipeline(width: dstW, height: dstH)
            }
            guard let session = self.vtSession else { return }

            let inputBuffer: CVPixelBuffer
            if let scaled = self.scaleIfNeeded(srcBuffer, targetW: dstW, targetH: dstH) {
                inputBuffer = scaled
            } else {
                inputBuffer = srcBuffer
            }

            var frameProps: [CFString: Any]? = nil
            if self.forceNextKeyframe {
                frameProps = [kVTEncodeFrameOptionKey_ForceKeyFrame: true]
                self.forceNextKeyframe = false
            }

            VTCompressionSessionEncodeFrame(
                session,
                imageBuffer: inputBuffer,
                presentationTimeStamp: pts,
                duration: .invalid,
                frameProperties: frameProps as CFDictionary?,
                sourceFrameRefcon: nil,
                infoFlagsOut: nil
            )
        }
    }

    private func computeScaledDimensions(srcW: Int, srcH: Int, maxLongEdge: Int) -> (Int, Int) {
        let longEdge = max(srcW, srcH)
        guard longEdge > maxLongEdge else {
            return (srcW & ~1, srcH & ~1)
        }
        let scale = Double(maxLongEdge) / Double(longEdge)
        let w = max(2, Int((Double(srcW) * scale).rounded()) & ~1)
        let h = max(2, Int((Double(srcH) * scale).rounded()) & ~1)
        return (w, h)
    }

    private func scaleIfNeeded(_ src: CVPixelBuffer, targetW: Int, targetH: Int) -> CVPixelBuffer? {
        if CVPixelBufferGetWidth(src) == targetW && CVPixelBufferGetHeight(src) == targetH {
            return src
        }
        guard let ts = transferSession, let pool = pool else { return nil }
        var dst: CVPixelBuffer?
        guard CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &dst) == kCVReturnSuccess,
              let outBuf = dst else { return nil }
        let st = VTPixelTransferSessionTransferImage(ts, from: src, to: outBuf)
        return st == noErr ? outBuf : nil
    }

    private func setupVideoPipeline(width: Int, height: Int) {
        let poolAttrs: [CFString: Any] = [
            kCVPixelBufferPoolMinimumBufferCountKey: 3
        ]
        let pixAttrs: [CFString: Any] = [
            kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
            kCVPixelBufferWidthKey: width,
            kCVPixelBufferHeightKey: height,
            kCVPixelBufferIOSurfacePropertiesKey: [:] as [CFString: Any]
        ]
        CVPixelBufferPoolCreate(kCFAllocatorDefault, poolAttrs as CFDictionary, pixAttrs as CFDictionary, &pool)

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
            outputCallback: { refcon, _, status, _, sb in
                guard status == noErr, let refcon = refcon, let sb = sb else { return }
                let me = Unmanaged<SampleHandler>.fromOpaque(refcon).takeUnretainedValue()
                me.handleEncodedH264(sb)
            },
            refcon: Unmanaged.passUnretained(self).toOpaque(),
            compressionSessionOut: &session
        )
        guard status == noErr, let s = session else { return }

        let defaults = UserDefaults(suiteName: appGroupID)
        let configuredBitrate = defaults?.integer(forKey: "targetBitrate") ?? baseBitrate
        let bitrate = configuredBitrate > 250_000 ? configuredBitrate : baseBitrate

        VTSessionSetProperty(s, key: kVTCompressionPropertyKey_RealTime, value: kCFBooleanTrue)
        VTSessionSetProperty(s, key: kVTCompressionPropertyKey_ProfileLevel, value: kVTProfileLevel_H264_ConstrainedBaseline_3_1)
        VTSessionSetProperty(s, key: kVTCompressionPropertyKey_AllowFrameReordering, value: kCFBooleanFalse)
        VTSessionSetProperty(s, key: kVTCompressionPropertyKey_AverageBitRate, value: bitrate as CFNumber)
        VTSessionSetProperty(s, key: kVTCompressionPropertyKey_ExpectedFrameRate, value: currentFPS as CFNumber)
        VTSessionSetProperty(s, key: kVTCompressionPropertyKey_MaxKeyFrameInterval, value: (currentFPS * 2) as CFNumber)
        VTSessionSetProperty(s, key: kVTCompressionPropertyKey_MaxKeyFrameIntervalDuration, value: 2.0 as CFNumber)
        VTCompressionSessionPrepareToEncodeFrames(s)

        vtSession = s
        encoderWidth = width
        encoderHeight = height
        forceNextKeyframe = true
    }

    private func teardownVideoPipeline() {
        if let s = vtSession {
            VTCompressionSessionInvalidate(s)
            vtSession = nil
        }
        pool = nil
        encoderWidth = 0
        encoderHeight = 0
    }

    private func handleEncodedH264(_ sb: CMSampleBuffer) {
        guard let block = CMSampleBufferGetDataBuffer(sb) else { return }
        let ptsUs = cmTimeToUs(CMSampleBufferGetPresentationTimeStamp(sb))

        var isKey = false
        if let arr = CMSampleBufferGetSampleAttachmentsArray(sb, createIfNecessary: false) as? [[CFString: Any]],
           let first = arr.first {
            isKey = !((first[kCMSampleAttachmentKey_NotSync] as? Bool) ?? false)
        }

        var out = Data()
        let startCode: [UInt8] = [0x00, 0x00, 0x00, 0x01]

        if isKey, let fmt = CMSampleBufferGetFormatDescription(sb) {
            for idx in 0..<2 {
                var p: UnsafePointer<UInt8>?
                var sz = 0
                if CMVideoFormatDescriptionGetH264ParameterSetAtIndex(fmt, parameterSetIndex: idx, parameterSetPointerOut: &p, parameterSetSizeOut: &sz, parameterSetCountOut: nil, nalUnitHeaderLengthOut: nil) == noErr,
                   let ptr = p, sz > 0 {
                    out.append(contentsOf: startCode)
                    out.append(ptr, count: sz)
                }
            }
        }

        var total = 0
        var ptr: UnsafeMutablePointer<Int8>?
        guard CMBlockBufferGetDataPointer(block, atOffset: 0, lengthAtOffsetOut: nil, totalLengthOut: &total, dataPointerOut: &ptr) == kCMBlockBufferNoErr,
              let base = ptr else { return }

        var off = 0
        while off + 4 <= total {
            var nlen: UInt32 = 0
            memcpy(&nlen, base.advanced(by: off), 4)
            nlen = CFSwapInt32BigToHost(nlen)
            off += 4
            guard off + Int(nlen) <= total else { break }
            out.append(contentsOf: startCode)
            out.append(UnsafeRawPointer(base.advanced(by: off)).assumingMemoryBound(to: UInt8.self), count: Int(nlen))
            off += Int(nlen)
        }

        sendFrame(type: 0x01, flags: isKey ? 0x01 : 0x00, ptsUs: ptsUs, payload: out)
    }

    // MARK: - Audio Pipeline (Convert to 48 kHz int16 LE mono PCM for Tesla Web Audio)

    private func processAudio(_ sampleBuffer: CMSampleBuffer, typeByte: UInt8) {
        guard let targetFmt = targetAudioFormat,
              let fmtDesc = CMSampleBufferGetFormatDescription(sampleBuffer),
              let asbdPtr = CMAudioFormatDescriptionGetStreamBasicDescription(fmtDesc) else { return }

        let numSamples = AVAudioFrameCount(CMSampleBufferGetNumSamples(sampleBuffer))
        guard numSamples > 0, let srcFmt = AVAudioFormat(streamDescription: asbdPtr) else { return }

        var blockBuf: CMBlockBuffer?
        var abl = AudioBufferList()
        let st = CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(
            sampleBuffer,
            bufferListSizeNeededOut: nil,
            bufferListOut: &abl,
            bufferListSize: MemoryLayout<AudioBufferList>.size,
            blockBufferAllocator: nil,
            blockBufferMemoryAllocator: nil,
            flags: kCMSampleBufferFlag_AudioBufferList_Assure16ByteAlignment,
            blockBufferOut: &blockBuf
        )
        guard st == noErr, let srcPtr = abl.mBuffers.mData else { return }

        let ptsUs = cmTimeToUs(CMSampleBufferGetPresentationTimeStamp(sampleBuffer))
        audioPackets += 1

        // Fast-path when already int16 mono 48kHz
        if srcFmt.commonFormat == .pcmFormatInt16 && Int(srcFmt.sampleRate) == 48000 && srcFmt.channelCount == 1 {
            let data = Data(bytes: srcPtr, count: Int(abl.mBuffers.mDataByteSize))
            sendFrame(type: typeByte, flags: 0x00, ptsUs: ptsUs, payload: data)
            return
        }

        if audioConverter == nil || audioConverter?.inputFormat != srcFmt {
            audioConverter = AVAudioConverter(from: srcFmt, to: targetFmt)
        }
        guard let conv = audioConverter,
              let inBuf = AVAudioPCMBuffer(pcmFormat: srcFmt, frameCapacity: numSamples) else { return }
        inBuf.frameLength = numSamples

        let srcBytes = Int(abl.mBuffers.mDataByteSize)
        if let dstRaw = inBuf.audioBufferList.pointee.mBuffers.mData {
            memcpy(dstRaw, srcPtr, min(srcBytes, Int(inBuf.audioBufferList.pointee.mBuffers.mDataByteSize)))
        }

        let ratio = targetFmt.sampleRate / srcFmt.sampleRate
        let outCap = AVAudioFrameCount(ceil(Double(numSamples) * ratio) + 16)
        guard let outBuf = AVAudioPCMBuffer(pcmFormat: targetFmt, frameCapacity: outCap) else { return }

        var fed = false
        var err: NSError?
        conv.convert(to: outBuf, error: &err) { _, outStatus in
            if fed {
                outStatus.pointee = .noDataNow
                return nil
            }
            fed = true
            outStatus.pointee = .haveData
            return inBuf
        }
        guard err == nil, outBuf.frameLength > 0, let int16Ptr = outBuf.int16ChannelData?[0] else { return }
        let outBytes = Int(outBuf.frameLength) * MemoryLayout<Int16>.size
        let payload = Data(bytes: int16Ptr, count: outBytes)
        sendFrame(type: typeByte, flags: 0x00, ptsUs: ptsUs, payload: payload)
    }

    // MARK: - Networking & Telemetry

    private func connectIfNeeded(force: Bool) {
        let now = CFAbsoluteTimeGetCurrent()
        guard force || (sockFD < 0 && now - lastConnectAttempt >= 1.5) else { return }
        lastConnectAttempt = now

        netQueue.async { [weak self] in
            guard let self = self, self.sockFD < 0 else { return }
            let fd = socket(AF_INET, SOCK_STREAM, 0)
            guard fd >= 0 else { return }
            var yes: Int32 = 1
            setsockopt(fd, IPPROTO_TCP, TCP_NODELAY, &yes, socklen_t(MemoryLayout<Int32>.size))

            var addr = sockaddr_in()
            addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            addr.sin_family = sa_family_t(AF_INET)
            addr.sin_port = self.ingestPort.bigEndian
            addr.sin_addr.s_addr = inet_addr(self.ingestHost)
            let rc = withUnsafePointer(to: &addr) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
            if rc == 0 {
                self.sockFD = fd
                self.forceNextKeyframe = true
                NSLog("[TeslaCastBroadcast] Connected to %s:%u", self.ingestHost, self.ingestPort)
            } else {
                close(fd)
            }
        }
    }

    private func sendFrame(type: UInt8, flags: UInt8, ptsUs: UInt64, payload: Data) {
        netQueue.async { [weak self] in
            guard let self = self, self.sockFD >= 0 else { return }
            var hdr = Data(capacity: 18)
            hdr.append(contentsOf: [0x54, 0x43, 0x53, 0x54]) // "TCST"
            hdr.append(type)
            hdr.append(flags)
            var p = ptsUs.bigEndian
            withUnsafeBytes(of: &p) { hdr.append(contentsOf: $0) }
            var l = UInt32(payload.count).bigEndian
            withUnsafeBytes(of: &l) { hdr.append(contentsOf: $0) }

            if !self.sendAll(fd: self.sockFD, data: hdr) || !self.sendAll(fd: self.sockFD, data: payload) {
                close(self.sockFD)
                self.sockFD = -1
            }
        }
    }

    private func sendAll(fd: Int32, data: Data) -> Bool {
        data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return true }
            var sent = 0
            while sent < data.count {
                let n = Darwin.send(fd, base.advanced(by: sent), data.count - sent, MSG_NOSIGNAL)
                if n <= 0 { return false }
                sent += n
            }
            return true
        }
    }

    private func emitTelemetry() {
        let info: [String: Any] = [
            "width": encoderWidth,
            "height": encoderHeight,
            "fps": currentFPS,
            "extMemMB": (currentMemoryFootprintMB() * 10).rounded() / 10,
            "audioSampleRate": 48000,
            "audioChannels": 1,
            "audioSource": sendMicAudio ? "app+mic" : "app"
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: info) else { return }
        sendFrame(type: 0x10, flags: 0, ptsUs: 0, payload: data)
    }

    private func currentMemoryFootprintMB() -> Double {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size) / 4
        let kr = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        return kr == KERN_SUCCESS ? Double(info.phys_footprint) / (1024.0 * 1024.0) : -1.0
    }

    private func cmTimeToUs(_ t: CMTime) -> UInt64 {
        let s = CMTimeGetSeconds(t)
        return (s.isFinite && s >= 0) ? UInt64(s * 1_000_000.0) : 0
    }
}
