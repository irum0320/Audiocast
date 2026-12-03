import AVFoundation
import Foundation
import os

struct AudioStats: Sendable {
    let bufferedMs: Int
    let packetCount: Int
    let fecCount: Int
    let underrunCount: Int
    let receivedKbps: Int
    let outputLatencyMs: Int
    let streamSampleRate: Int
    let hardwareSampleRate: Int
    let isBluetooth: Bool
    let isUsbAudio: Bool
    let isSpatialAudioActive: Bool
    let btPortLabel: String
    let routeName: String
}

/// Lock-protected, real-time safe stereo ring buffer with dynamic sample-rate (44.1kHz-192kHz) & adaptive jitter control.
private final class StereoRingBuffer: @unchecked Sendable {
    private let capacity = 131072
    private let mask = 131071
    private let lock: UnsafeMutablePointer<os_unfair_lock>
    private let leftBuf: UnsafeMutablePointer<Float>
    private let rightBuf: UnsafeMutablePointer<Float>

    private var writeCount: UInt64 = 0
    private var readPos: Double = 0.0
    private var primed = false
    private var didPlayOnce = false

    private var sampleRate: Double = 48000.0
    private var baseTargetSamples: Int = 1056
    private var baseMaxSamples: Int = 2640
    private var isExternalNet: Bool = false
    private var dynamicExtraSamples: Int = 0
    private var stableRendersSinceUnderrun: Int = 0
    private var underrunTotal: Int = 0

    private var gain: Float = 1.0
    private var currentGain: Float = 1.0
    private var lastL: Float = 0.0
    private var lastR: Float = 0.0
    private var fadeSamplesRemaining: Int = 0
    private var fadeTotalSamples: Int = 64

    init() {
        lock = UnsafeMutablePointer<os_unfair_lock>.allocate(capacity: 1)
        lock.initialize(to: os_unfair_lock())
        leftBuf = UnsafeMutablePointer<Float>.allocate(capacity: capacity)
        leftBuf.initialize(repeating: 0.0, count: capacity)
        rightBuf = UnsafeMutablePointer<Float>.allocate(capacity: capacity)
        rightBuf.initialize(repeating: 0.0, count: capacity)
    }

    deinit {
        leftBuf.deinitialize(count: capacity)
        leftBuf.deallocate()
        rightBuf.deinitialize(count: capacity)
        rightBuf.deallocate()
        lock.deinitialize(count: 1)
        lock.deallocate()
    }

    private func samplesForMsLocked(_ ms: Int) -> Int {
        Int((Double(ms) * sampleRate / 1000.0).rounded())
    }

    private func effectiveTarget() -> Int {
        baseTargetSamples + dynamicExtraSamples
    }

    private func effectiveMax() -> Int {
        let target = effectiveTarget()
        let pad = samplesForMsLocked(30)
        return min(capacity - 4096, max(target + pad, baseMaxSamples + dynamicExtraSamples * 2))
    }

    func clear() {
        os_unfair_lock_lock(lock)
        writeCount = 0
        readPos = 0.0
        primed = false
        didPlayOnce = false
        dynamicExtraSamples = 0
        stableRendersSinceUnderrun = 0
        underrunTotal = 0
        lastL = 0.0
        lastR = 0.0
        fadeSamplesRemaining = 0
        os_unfair_lock_unlock(lock)
    }

    func setTarget(targetMs: Int, maxMs: Int, sampleRate sr: Double, isExternal: Bool) {
        let clampedSr = max(44100.0, min(192000.0, sr))
        os_unfair_lock_lock(lock)
        sampleRate = clampedSr
        let minTarget = samplesForMsLocked(5)
        let minPad = samplesForMsLocked(12)
        baseTargetSamples = max(minTarget, samplesForMsLocked(targetMs))
        baseMaxSamples = max(baseTargetSamples + minPad, samplesForMsLocked(maxMs))
        isExternalNet = isExternal
        let maxDyn = isExternal ? samplesForMsLocked(180) : samplesForMsLocked(40)
        if dynamicExtraSamples > maxDyn {
            dynamicExtraSamples = maxDyn
        }
        os_unfair_lock_unlock(lock)
    }

    func setGain(_ value: Float) {
        let clamped = max(0.0, min(1.0, value))
        os_unfair_lock_lock(lock)
        gain = clamped
        os_unfair_lock_unlock(lock)
    }

    func snapshotBufferMetrics() -> (bufferedMs: Int, underruns: Int) {
        os_unfair_lock_lock(lock)
        let avail = max(0.0, Double(writeCount) - readPos)
        let sr = sampleRate
        let u = underrunTotal
        os_unfair_lock_unlock(lock)
        return (Int((avail * 1000.0 / sr).rounded()), u)
    }

    private func rebaseIfNeededLocked() {
        let rebaseBlock = UInt64(capacity * 4)
        if readPos >= Double(rebaseBlock) && writeCount >= rebaseBlock {
            readPos -= Double(rebaseBlock)
            writeCount -= rebaseBlock
        }
    }

    func write(left: UnsafePointer<Float>, right: UnsafePointer<Float>, count: Int) {
        guard count > 0 else { return }
        os_unfair_lock_lock(lock)
        var pos = writeCount
        for i in 0..<count {
            let idx = Int(pos & UInt64(mask))
            leftBuf[idx] = left[i]
            rightBuf[idx] = right[i]
            pos &+= 1
        }
        writeCount = pos
        let maxSafe = Double(capacity - 2048)
        if Double(writeCount) - readPos > maxSafe {
            readPos = Double(writeCount) - Double(effectiveTarget())
            fadeTotalSamples = 32
            fadeSamplesRemaining = 32
        }
        rebaseIfNeededLocked()
        os_unfair_lock_unlock(lock)
    }

    func writeInterleavedPCM16(_ data: Data) {
        let count = data.count / 4
        guard count > 0 else { return }
        os_unfair_lock_lock(lock)
        data.withUnsafeBytes { raw in
            guard let ptr = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return }
            var pos = writeCount
            for i in 0..<count {
                let off = i * 4
                let lRaw = Int16(bitPattern: UInt16(ptr[off]) | (UInt16(ptr[off + 1]) << 8))
                let rRaw = Int16(bitPattern: UInt16(ptr[off + 2]) | (UInt16(ptr[off + 3]) << 8))
                let idx = Int(pos & UInt64(mask))
                leftBuf[idx] = Float(lRaw) / 32768.0
                rightBuf[idx] = Float(rRaw) / 32768.0
                pos &+= 1
            }
            writeCount = pos
        }
        let maxSafe = Double(capacity - 2048)
        if Double(writeCount) - readPos > maxSafe {
            readPos = Double(writeCount) - Double(effectiveTarget())
            fadeTotalSamples = 32
            fadeSamplesRemaining = 32
        }
        rebaseIfNeededLocked()
        os_unfair_lock_unlock(lock)
    }

    func writeInterleavedPCM24(_ data: Data) {
        let count = data.count / 6
        guard count > 0 else { return }
        os_unfair_lock_lock(lock)
        data.withUnsafeBytes { raw in
            guard let ptr = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return }
            var pos = writeCount
            for i in 0..<count {
                let off = i * 6
                let lRaw = Int32(ptr[off])
                    | (Int32(ptr[off + 1]) << 8)
                    | (Int32(Int8(bitPattern: ptr[off + 2])) << 16)
                let rRaw = Int32(ptr[off + 3])
                    | (Int32(ptr[off + 4]) << 8)
                    | (Int32(Int8(bitPattern: ptr[off + 5])) << 16)
                let idx = Int(pos & UInt64(mask))
                leftBuf[idx] = Float(lRaw) / 8_388_608.0
                rightBuf[idx] = Float(rRaw) / 8_388_608.0
                pos &+= 1
            }
            writeCount = pos
        }
        let maxSafe = Double(capacity - 2048)
        if Double(writeCount) - readPos > maxSafe {
            readPos = Double(writeCount) - Double(effectiveTarget())
            fadeTotalSamples = 32
            fadeSamplesRemaining = 32
        }
        rebaseIfNeededLocked()
        os_unfair_lock_unlock(lock)
    }

    func render(into ablPointer: UnsafeMutableAudioBufferListPointer, frameCount: Int) {
        guard ablPointer.count >= 2,
              let leftOut = ablPointer[0].mData?.assumingMemoryBound(to: Float.self),
              let rightOut = ablPointer[1].mData?.assumingMemoryBound(to: Float.self)
        else {
            for b in 0..<ablPointer.count {
                if let ptr = ablPointer[b].mData {
                    memset(ptr, 0, Int(ablPointer[b].mDataByteSize))
                }
            }
            return
        }

        os_unfair_lock_lock(lock)
        let targetSamples = effectiveTarget()
        let maxSamples = effectiveMax()
        let driftThreshold = Double(samplesForMsLocked(5))
        let minSlowFloor = Double(samplesForMsLocked(4))
        var avail = Double(writeCount) - readPos

        if !primed {
            let primeThreshold = didPlayOnce ? Double(targetSamples) * 0.70 : Double(targetSamples)
            if avail >= primeThreshold {
                primed = true
                didPlayOnce = true
                fadeTotalSamples = 64
                fadeSamplesRemaining = 64
            } else {
                os_unfair_lock_unlock(lock)
                memset(leftOut, 0, frameCount * MemoryLayout<Float>.size)
                memset(rightOut, 0, frameCount * MemoryLayout<Float>.size)
                return
            }
        }

        if avail > Double(maxSamples) {
            readPos = Double(writeCount) - Double(targetSamples)
            avail = Double(targetSamples)
            fadeTotalSamples = 32
            fadeSamplesRemaining = 32
        }

        let step: Double
        if avail > Double(targetSamples) + driftThreshold {
            step = min(1.015, 1.0 + ((avail - Double(targetSamples)) / sampleRate) * 0.30)
        } else if avail < Double(targetSamples) * 0.65 && avail > minSlowFloor {
            step = 0.996
        } else {
            step = 1.0
        }

        for i in 0..<frameCount {
            if Double(writeCount) - readPos < 2.0 {
                primed = false
                underrunTotal &+= 1
                stableRendersSinceUnderrun = 0
                let bump = isExternalNet ? samplesForMsLocked(30) : samplesForMsLocked(10)
                let cap = isExternalNet ? samplesForMsLocked(180) : samplesForMsLocked(40)
                dynamicExtraSamples = min(cap, dynamicExtraSamples + bump)
                // Smooth reversed-tail micro-fadeout to suppress audible "tick/pop" on micro-underrun
                let anchor = Int(readPos)
                let rem = frameCount - i
                let fadeLen = min(rem, max(32, samplesForMsLocked(3)))
                for k in 0..<rem {
                    if k < fadeLen {
                        let gainFade = 1.0 - Float(k + 1) / Float(fadeLen)
                        let revIdx = (anchor - 1 - k) & mask
                        let sL = leftBuf[revIdx] * currentGain * gainFade
                        let sR = rightBuf[revIdx] * currentGain * gainFade
                        leftOut[i + k] = sL
                        rightOut[i + k] = sR
                        lastL = sL
                        lastR = sR
                    } else {
                        leftOut[i + k] = 0.0
                        rightOut[i + k] = 0.0
                        lastL = 0.0
                        lastR = 0.0
                    }
                }
                os_unfair_lock_unlock(lock)
                return
            }

            let base = Int(readPos)
            let frac = Float(readPos - Double(base))
            let i0 = base & mask
            let i1 = (base + 1) & mask

            currentGain += (gain - currentGain) * 0.01
            var outL = (leftBuf[i0] + (leftBuf[i1] - leftBuf[i0]) * frac) * currentGain
            var outR = (rightBuf[i0] + (rightBuf[i1] - rightBuf[i0]) * frac) * currentGain

            if fadeSamplesRemaining > 0 {
                let t = Float(fadeTotalSamples - fadeSamplesRemaining + 1) / Float(fadeTotalSamples)
                outL = lastL + (outL - lastL) * t
                outR = lastR + (outR - lastR) * t
                fadeSamplesRemaining -= 1
            }

            leftOut[i] = outL
            rightOut[i] = outR
            lastL = outL
            lastR = outR
            readPos += step
        }

        if dynamicExtraSamples > 0 {
            stableRendersSinceUnderrun += frameCount
            let relaxInterval = Int(sampleRate) * (isExternalNet ? 15 : 8)
            if stableRendersSinceUnderrun >= relaxInterval {
                stableRendersSinceUnderrun = 0
                let relaxStep = isExternalNet ? samplesForMsLocked(8) : samplesForMsLocked(4)
                dynamicExtraSamples = max(0, dynamicExtraSamples - relaxStep)
            }
        }
        rebaseIfNeededLocked()
        os_unfair_lock_unlock(lock)
    }
}

/// Low-latency AVAudioSourceNode playback pipeline supporting background audio, Opus+FEC, 16-bit PCM,
/// and Hi-Res 24-bit native sample-rate (44.1-192kHz) output to USB DACs.
final class AudioPlayerEngine: @unchecked Sendable {
    private let audioQueue = DispatchQueue(label: "com.myaudiocast.audio", qos: .userInteractive)
    private let engine = AVAudioEngine()
    private let opusDecoder = OpusPacketDecoder()
    private let ring: StereoRingBuffer
    private let statsLock: UnsafeMutablePointer<os_unfair_lock>

    private var pcmFormat: AVAudioFormat
    private var sourceNode: AVAudioSourceNode

    private var isRunning = false
    private var isInterrupted = false
    private var isTunnelMode = false
    private var currentSampleRate: Double = 48000.0
    private var currentLatencyMode: LatencyMode = .auto
    private var currentBtProfile: BluetoothProfile = .a2dpGame
    private var currentFrameMs: Int = 10
    private var currentMixWithOthers = false
    private var lastSeq: UInt32?
    private var lastEngineRecoveryAt: Date = .distantPast
    private var pendingRebuildWork: DispatchWorkItem?

    private var packetCount = 0
    private var fecCount = 0
    private var rxBytesWindow = 0
    private var currentRxKbps = 0
    private var reportedStreamSampleRate = 48000
    private var lastBitrateSampleAt = Date()

    private var interruptionObserver: NSObjectProtocol?
    private var routeObserver: NSObjectProtocol?
    private var configChangeObserver: NSObjectProtocol?
    private var mediaResetObserver: NSObjectProtocol?

    init() {
        let fmt = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: 48000.0,
            channels: 2,
            interleaved: false
        )!
        let ringBuffer = StereoRingBuffer()
        let lockPtr = UnsafeMutablePointer<os_unfair_lock>.allocate(capacity: 1)
        lockPtr.initialize(to: os_unfair_lock())

        self.pcmFormat = fmt
        self.ring = ringBuffer
        self.statsLock = lockPtr
        self.sourceNode = Self.makeSourceNode(format: fmt, ringBuffer: ringBuffer)

        engine.attach(sourceNode)
        engine.connect(sourceNode, to: engine.mainMixerNode, format: fmt)
        registerNotifications()
    }

    private static func makeSourceNode(format: AVAudioFormat, ringBuffer: StereoRingBuffer) -> AVAudioSourceNode {
        AVAudioSourceNode(format: format) { [weak ringBuffer] _, _, frameCount, audioBufferList -> OSStatus in
            let abl = UnsafeMutableAudioBufferListPointer(audioBufferList)
            guard let ringBuffer = ringBuffer else {
                for b in 0..<abl.count {
                    if let ptr = abl[b].mData {
                        memset(ptr, 0, Int(abl[b].mDataByteSize))
                    }
                }
                return noErr
            }
            ringBuffer.render(into: abl, frameCount: Int(frameCount))
            return noErr
        }
    }

    deinit {
        if let obs = interruptionObserver {
            NotificationCenter.default.removeObserver(obs)
        }
        if let obs = routeObserver {
            NotificationCenter.default.removeObserver(obs)
        }
        if let obs = configChangeObserver {
            NotificationCenter.default.removeObserver(obs)
        }
        if let obs = mediaResetObserver {
            NotificationCenter.default.removeObserver(obs)
        }
        statsLock.deinitialize(count: 1)
        statsLock.deallocate()
    }

    private func registerNotifications() {
        let nc = NotificationCenter.default
        interruptionObserver = nc.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: nil,
            queue: nil
        ) { [weak self] note in
            guard let self = self,
                  let info = note.userInfo,
                  let typeVal = info[AVAudioSessionInterruptionTypeKey] as? UInt,
                  let type = AVAudioSession.InterruptionType(rawValue: typeVal)
            else { return }
            self.audioQueue.async {
                if type == .began {
                    self.isInterrupted = true
                    if self.engine.isRunning {
                        self.engine.pause()
                    }
                    self.ring.clear()
                } else if type == .ended {
                    self.isInterrupted = false
                    if self.isRunning {
                        self.configureSession(
                            mixWithOthers: self.currentMixWithOthers,
                            latencyMode: self.currentLatencyMode,
                            btProfile: self.currentBtProfile,
                            sampleRate: self.currentSampleRate
                        )
                        self.scheduleRebuild(delay: 0.05)
                    }
                }
            }
        }

        routeObserver = nc.addObserver(
            forName: AVAudioSession.routeChangeNotification,
            object: nil,
            queue: nil
        ) { [weak self] note in
            guard let self = self,
                  let info = note.userInfo,
                  let reasonVal = info[AVAudioSessionRouteChangeReasonKey] as? UInt,
                  let reason = AVAudioSession.RouteChangeReason(rawValue: reasonVal)
            else { return }
            guard reason == .newDeviceAvailable
                || reason == .oldDeviceUnavailable
                || reason == .routeConfigurationChange
            else { return }

            self.audioQueue.async {
                if self.isRunning && !self.isInterrupted {
                    // Re-apply preferred sample rate when a USB DAC is plugged in
                    try? AVAudioSession.sharedInstance().setPreferredSampleRate(self.currentSampleRate)
                    self.scheduleRebuild(delay: 0.15)
                }
            }
        }

        configChangeObserver = nc.addObserver(
            forName: .AVAudioEngineConfigurationChange,
            object: engine,
            queue: nil
        ) { [weak self] _ in
            guard let self = self else { return }
            self.audioQueue.async {
                if self.isRunning && !self.isInterrupted {
                    self.scheduleRebuild(delay: 0.12)
                }
            }
        }

        mediaResetObserver = nc.addObserver(
            forName: AVAudioSession.mediaServicesWereResetNotification,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            guard let self = self else { return }
            self.audioQueue.async {
                self.isInterrupted = false
                if self.isRunning {
                    self.configureSession(
                        mixWithOthers: self.currentMixWithOthers,
                        latencyMode: self.currentLatencyMode,
                        btProfile: self.currentBtProfile,
                        sampleRate: self.currentSampleRate
                    )
                    self.rebuildGraphAndStart(reattach: true)
                }
            }
        }
    }

    private func scheduleRebuild(delay: TimeInterval) {
        pendingRebuildWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self = self, self.isRunning, !self.isInterrupted else { return }
            self.rebuildGraphAndStart(reattach: false)
        }
        pendingRebuildWork = work
        audioQueue.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func applySampleRateLocked(_ newRate: Double) {
        let clamped = max(44100.0, min(192000.0, newRate))
        guard abs(clamped - currentSampleRate) >= 1.0 else { return }

        currentSampleRate = clamped
        os_unfair_lock_lock(statsLock)
        reportedStreamSampleRate = Int(clamped.rounded())
        os_unfair_lock_unlock(statsLock)

        if engine.isRunning {
            engine.stop()
        }
        engine.disconnectNodeOutput(sourceNode)
        if sourceNode.engine != nil {
            engine.detach(sourceNode)
        }

        guard let newFmt = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: clamped,
            channels: 2,
            interleaved: false
        ) else { return }

        pcmFormat = newFmt
        sourceNode = Self.makeSourceNode(format: newFmt, ringBuffer: ring)
        engine.attach(sourceNode)

        ring.clear()
        ring.setTarget(
            targetMs: isTunnelMode ? currentLatencyMode.externalTargetBufferMs : currentLatencyMode.targetBufferMs,
            maxMs: isTunnelMode ? currentLatencyMode.externalMaxBufferMs : currentLatencyMode.maxBufferMs,
            sampleRate: clamped,
            isExternal: isTunnelMode
        )

        configureSession(
            mixWithOthers: currentMixWithOthers,
            latencyMode: currentLatencyMode,
            btProfile: currentBtProfile,
            sampleRate: clamped
        )
        rebuildGraphAndStart(reattach: false)
    }

    private func rebuildGraphAndStart(reattach: Bool, retryCount: Int = 0) {
        if engine.isRunning {
            engine.stop()
        }
        if reattach {
            if sourceNode.engine == nil {
                engine.attach(sourceNode)
            }
        }
        engine.disconnectNodeOutput(sourceNode)
        engine.connect(sourceNode, to: engine.mainMixerNode, format: pcmFormat)
        engine.prepare()
        do {
            try engine.start()
            lastEngineRecoveryAt = Date()
        } catch {
            lastEngineRecoveryAt = Date()
            if retryCount < 3 {
                audioQueue.asyncAfter(deadline: .now() + 0.18) { [weak self] in
                    guard let self = self, self.isRunning, !self.isInterrupted else { return }
                    self.configureSession(
                        mixWithOthers: self.currentMixWithOthers,
                        latencyMode: self.currentLatencyMode,
                        btProfile: self.currentBtProfile,
                        sampleRate: self.currentSampleRate
                    )
                    self.engine.reset()
                    self.rebuildGraphAndStart(reattach: true, retryCount: retryCount + 1)
                }
            }
        }
    }

    private func configureSession(
        mixWithOthers: Bool,
        latencyMode: LatencyMode,
        btProfile: BluetoothProfile,
        sampleRate: Double
    ) {
        let session = AVAudioSession.sharedInstance()
        do {
            if btProfile == .lowLatencyHFP {
                var options: AVAudioSession.CategoryOptions = [.allowBluetooth, .defaultToSpeaker]
                if mixWithOthers {
                    options.insert(.mixWithOthers)
                }
                try session.setCategory(.playAndRecord, mode: .voiceChat, options: options)
                try? session.setAllowHapticsAndSystemSoundsDuringRecording(true)
            } else {
                let options: AVAudioSession.CategoryOptions = mixWithOthers ? [.mixWithOthers] : []
                try session.setCategory(.playback, mode: .default, options: options)
                try? session.setSupportsMultichannelContent(false)
                try? session.setPrefersNoInterruptionsFromSystemAlerts(true)
            }
            try session.setPreferredSampleRate(sampleRate)
            try session.setPreferredIOBufferDuration(latencyMode.preferredIOBufferDuration)
            try session.setActive(true)
        } catch {
            try? session.setActive(true)
        }
    }

    func start(
        frameMs: Int,
        sampleRate: Double,
        latencyMode: LatencyMode,
        btProfile: BluetoothProfile,
        mixWithOthers: Bool,
        isTunnel: Bool,
        volume: Float
    ) {
        audioQueue.async { [weak self] in
            guard let self = self else { return }
            self.pendingRebuildWork?.cancel()
            self.isInterrupted = false
            self.currentFrameMs = frameMs
            self.currentLatencyMode = latencyMode
            self.currentBtProfile = btProfile
            self.currentMixWithOthers = mixWithOthers
            self.isTunnelMode = isTunnel
            self.lastSeq = nil

            let targetSr = max(44100.0, min(192000.0, sampleRate))
            os_unfair_lock_lock(self.statsLock)
            self.packetCount = 0
            self.fecCount = 0
            self.rxBytesWindow = 0
            self.currentRxKbps = 0
            self.reportedStreamSampleRate = Int(targetSr.rounded())
            self.lastBitrateSampleAt = Date()
            os_unfair_lock_unlock(self.statsLock)

            if abs(targetSr - self.currentSampleRate) >= 1.0 {
                if self.engine.isRunning {
                    self.engine.stop()
                }
                self.engine.disconnectNodeOutput(self.sourceNode)
                if self.sourceNode.engine != nil {
                    self.engine.detach(self.sourceNode)
                }
                if let newFmt = AVAudioFormat(
                    commonFormat: .pcmFormatFloat32,
                    sampleRate: targetSr,
                    channels: 2,
                    interleaved: false
                ) {
                    self.pcmFormat = newFmt
                    self.sourceNode = Self.makeSourceNode(format: newFmt, ringBuffer: self.ring)
                    self.engine.attach(self.sourceNode)
                    self.currentSampleRate = targetSr
                }
            }

            self.ring.clear()
            self.ring.setTarget(
                targetMs: isTunnel ? latencyMode.externalTargetBufferMs : latencyMode.targetBufferMs,
                maxMs: isTunnel ? latencyMode.externalMaxBufferMs : latencyMode.maxBufferMs,
                sampleRate: self.currentSampleRate,
                isExternal: isTunnel
            )
            self.ring.setGain(volume)

            if self.engine.isRunning {
                self.engine.stop()
            }
            self.configureSession(
                mixWithOthers: mixWithOthers,
                latencyMode: latencyMode,
                btProfile: btProfile,
                sampleRate: self.currentSampleRate
            )
            self.opusDecoder.configure(sampleRate: 48000.0, channels: 2, frameMs: frameMs)
            self.opusDecoder.reset()

            self.rebuildGraphAndStart(reattach: true)
            self.isRunning = true
        }
    }

    func stop() {
        audioQueue.async { [weak self] in
            guard let self = self else { return }
            self.pendingRebuildWork?.cancel()
            self.isRunning = false
            self.isInterrupted = false
            self.lastSeq = nil
            self.ring.clear()
            if self.engine.isRunning {
                self.engine.stop()
            }
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
    }

    func setLocalVolume(_ value: Float) {
        ring.setGain(value)
    }

    func updateSettings(
        frameMs: Int,
        sampleRate: Double? = nil,
        latencyMode: LatencyMode,
        btProfile: BluetoothProfile,
        mixWithOthers: Bool,
        isTunnel: Bool
    ) {
        audioQueue.async { [weak self] in
            guard let self = self else { return }
            let profileChanged = (btProfile != self.currentBtProfile)
            let needsSession = profileChanged
                || (mixWithOthers != self.currentMixWithOthers)
                || (latencyMode != self.currentLatencyMode)
            self.currentFrameMs = frameMs
            self.currentLatencyMode = latencyMode
            self.currentBtProfile = btProfile
            self.currentMixWithOthers = mixWithOthers
            self.isTunnelMode = isTunnel

            if let sr = sampleRate, abs(sr - self.currentSampleRate) >= 1.0, self.isRunning {
                self.applySampleRateLocked(sr)
                return
            }

            self.ring.setTarget(
                targetMs: isTunnel ? latencyMode.externalTargetBufferMs : latencyMode.targetBufferMs,
                maxMs: isTunnel ? latencyMode.externalMaxBufferMs : latencyMode.maxBufferMs,
                sampleRate: self.currentSampleRate,
                isExternal: isTunnel
            )
            self.opusDecoder.configure(sampleRate: 48000.0, channels: 2, frameMs: frameMs)
            if self.isRunning && !self.isInterrupted && needsSession {
                if profileChanged {
                    if self.engine.isRunning {
                        self.engine.stop()
                    }
                    self.ring.clear()
                }
                self.configureSession(
                    mixWithOthers: mixWithOthers,
                    latencyMode: latencyMode,
                    btProfile: btProfile,
                    sampleRate: self.currentSampleRate
                )
                if profileChanged || !self.engine.isRunning {
                    self.rebuildGraphAndStart(reattach: false)
                }
            }
        }
    }

    func enqueueRawData(_ data: Data) {
        let wireBytes = data.count
        guard let packet = AudioPacket.parse(data) else { return }
        audioQueue.async { [weak self] in
            guard let self = self, self.isRunning, !self.isInterrupted else { return }
            if !self.engine.isRunning {
                let now = Date()
                if now.timeIntervalSince(self.lastEngineRecoveryAt) >= 1.5 {
                    self.lastEngineRecoveryAt = now
                    try? self.engine.start()
                }
            }

            var isGap = false
            if let prev = self.lastSeq {
                let delta = Int32(bitPattern: packet.seq &- prev)
                if delta <= 0 && delta > -500 {
                    return
                } else if delta > 500 || delta <= -500 {
                    self.opusDecoder.reset()
                } else if delta > 1 {
                    isGap = true
                }
            }
            self.lastSeq = packet.seq
            var recovered = false

            if packet.pktType == AudioPacket.typePCM24 {
                if let sr = packet.sampleRate, (44100...192000).contains(sr),
                   abs(Double(sr) - self.currentSampleRate) >= 1.0
                {
                    self.applySampleRateLocked(Double(sr))
                }
                self.ring.writeInterleavedPCM24(packet.payload)
            } else if packet.pktType == AudioPacket.typeOpus {
                if abs(self.currentSampleRate - 48000.0) >= 1.0 {
                    self.applySampleRateLocked(48000.0)
                }
                if isGap, let fecData = packet.fecPayload, let fecBuf = self.opusDecoder.decode(fecData),
                   let ch = fecBuf.floatChannelData
                {
                    self.ring.write(left: ch[0], right: ch[1], count: Int(fecBuf.frameLength))
                    recovered = true
                }
                if let buf = self.opusDecoder.decode(packet.payload), let ch = buf.floatChannelData {
                    self.ring.write(left: ch[0], right: ch[1], count: Int(buf.frameLength))
                }
            } else if packet.pktType == AudioPacket.typePCM {
                if abs(self.currentSampleRate - 48000.0) >= 1.0 {
                    self.applySampleRateLocked(48000.0)
                }
                self.ring.writeInterleavedPCM16(packet.payload)
            }

            os_unfair_lock_lock(self.statsLock)
            self.packetCount += 1
            self.rxBytesWindow += wireBytes
            if recovered {
                self.fecCount += 1
            }
            os_unfair_lock_unlock(self.statsLock)
        }
    }

    func snapshotStats() -> AudioStats {
        let now = Date()
        os_unfair_lock_lock(statsLock)
        let pkts = packetCount
        let fec = fecCount
        let streamSr = reportedStreamSampleRate
        let elapsed = now.timeIntervalSince(lastBitrateSampleAt)
        if elapsed >= 0.5 {
            currentRxKbps = Int((Double(rxBytesWindow * 8) / (elapsed * 1000.0)).rounded())
            rxBytesWindow = 0
            lastBitrateSampleAt = now
        }
        let kbps = currentRxKbps
        os_unfair_lock_unlock(statsLock)

        let bufMetrics = ring.snapshotBufferMetrics()
        let session = AVAudioSession.sharedInstance()
        let outMs = Int(((session.outputLatency + session.ioBufferDuration) * 1000.0).rounded())
        let hwSr = Int(session.sampleRate.rounded())
        let outputs = session.currentRoute.outputs
        let isBT = outputs.contains {
            $0.portType == .bluetoothA2DP || $0.portType == .bluetoothLE || $0.portType == .bluetoothHFP
        }
        let isUsb = outputs.contains { $0.portType == .usbAudio }
        let isSpatial = outputs.contains { $0.isSpatialAudioEnabled }
        let btPortLabel: String
        if outputs.contains(where: { $0.portType == .bluetoothHFP }) {
            btPortLabel = "HFP"
        } else if outputs.contains(where: { $0.portType == .bluetoothLE }) {
            btPortLabel = "BLE"
        } else if outputs.contains(where: { $0.portType == .bluetoothA2DP }) {
            btPortLabel = "BT"
        } else {
            btPortLabel = ""
        }
        let routeName = outputs.first?.portName ?? ""

        return AudioStats(
            bufferedMs: bufMetrics.bufferedMs,
            packetCount: pkts,
            fecCount: fec,
            underrunCount: bufMetrics.underruns,
            receivedKbps: kbps,
            outputLatencyMs: outMs,
            streamSampleRate: streamSr,
            hardwareSampleRate: hwSr,
            isBluetooth: isBT,
            isUsbAudio: isUsb,
            isSpatialAudioActive: isSpatial,
            btPortLabel: btPortLabel,
            routeName: routeName
        )
    }
}
