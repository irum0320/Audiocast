import AVFoundation
import Foundation
import os

struct AudioStats: Sendable {
    let bufferedMs: Int
    let packetCount: Int
    let fecCount: Int
    let outputLatencyMs: Int
    let isBluetooth: Bool
    let isSpatialAudioActive: Bool
    let btPortLabel: String
    let routeName: String
}

/// Lock-protected, real-time safe stereo ring buffer with adaptive drift rate matching.
private final class StereoRingBuffer: @unchecked Sendable {
    private let capacity = 32768
    private let mask = 32767
    private let lock: UnsafeMutablePointer<os_unfair_lock>
    private let leftBuf: UnsafeMutablePointer<Float>
    private let rightBuf: UnsafeMutablePointer<Float>

    private var writeCount: UInt64 = 0
    private var readPos: Double = 0.0
    private var primed = false
    private var targetSamples: Int = 1440
    private var maxSamples: Int = 2880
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

    func clear() {
        os_unfair_lock_lock(lock)
        writeCount = 0
        readPos = 0.0
        primed = false
        lastL = 0.0
        lastR = 0.0
        fadeSamplesRemaining = 0
        os_unfair_lock_unlock(lock)
    }

    func setTarget(targetMs: Int, maxMs: Int) {
        os_unfair_lock_lock(lock)
        targetSamples = max(192, targetMs * 48)
        maxSamples = max(targetSamples + 384, maxMs * 48)
        os_unfair_lock_unlock(lock)
    }

    func setGain(_ value: Float) {
        let clamped = max(0.0, min(1.0, value))
        os_unfair_lock_lock(lock)
        gain = clamped
        os_unfair_lock_unlock(lock)
    }

    func bufferedMs() -> Int {
        os_unfair_lock_lock(lock)
        let avail = max(0.0, Double(writeCount) - readPos)
        os_unfair_lock_unlock(lock)
        return Int((avail / 48.0).rounded())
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
        let maxSafe = Double(capacity - 1024)
        if Double(writeCount) - readPos > maxSafe {
            readPos = Double(writeCount) - Double(targetSamples)
            fadeTotalSamples = 32
            fadeSamplesRemaining = 32
        }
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
        let maxSafe = Double(capacity - 1024)
        if Double(writeCount) - readPos > maxSafe {
            readPos = Double(writeCount) - Double(targetSamples)
            fadeTotalSamples = 32
            fadeSamplesRemaining = 32
        }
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
        var avail = Double(writeCount) - readPos

        if !primed {
            if avail >= Double(targetSamples) {
                primed = true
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
        if avail > Double(targetSamples) + 240.0 {
            step = min(1.02, 1.0 + ((avail - Double(targetSamples)) / 48000.0) * 0.35)
        } else if avail < Double(targetSamples) * 0.5 && avail > 192.0 {
            step = 0.996
        } else {
            step = 1.0
        }

        for i in 0..<frameCount {
            if Double(writeCount) - readPos < 2.0 {
                primed = false
                for j in i..<frameCount {
                    lastL *= 0.92
                    lastR *= 0.92
                    leftOut[j] = lastL
                    rightOut[j] = lastR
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

        os_unfair_lock_unlock(lock)
    }
}

/// Low-latency AVAudioSourceNode playback pipeline supporting background audio, Opus+FEC, and lossless PCM.
final class AudioPlayerEngine: @unchecked Sendable {
    private let audioQueue = DispatchQueue(label: "com.myaudiocast.audio", qos: .userInteractive)
    private let engine = AVAudioEngine()
    private let opusDecoder = OpusPacketDecoder()
    private let ring: StereoRingBuffer
    private let sourceNode: AVAudioSourceNode
    private let statsLock: UnsafeMutablePointer<os_unfair_lock>

    private let pcmFormat: AVAudioFormat

    private var isRunning = false
    private var currentLatencyMode: LatencyMode = .auto
    private var currentBtProfile: BluetoothProfile = .a2dpGame
    private var currentFrameMs: Int = 10
    private var currentMixWithOthers = false
    private var lastSeq: UInt32?
    private var packetCount = 0
    private var fecCount = 0

    private var interruptionObserver: NSObjectProtocol?
    private var routeObserver: NSObjectProtocol?
    private var configChangeObserver: NSObjectProtocol?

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
        self.sourceNode = AVAudioSourceNode(format: fmt) { [weak ringBuffer] _, _, frameCount, audioBufferList -> OSStatus in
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

        engine.attach(sourceNode)
        engine.connect(sourceNode, to: engine.mainMixerNode, format: fmt)
        registerNotifications()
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
                if type == .ended && self.isRunning {
                    self.configureSession(
                        mixWithOthers: self.currentMixWithOthers,
                        latencyMode: self.currentLatencyMode,
                        btProfile: self.currentBtProfile
                    )
                    self.rebuildGraphAndStart()
                }
            }
        }

        routeObserver = nc.addObserver(
            forName: AVAudioSession.routeChangeNotification,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            guard let self = self else { return }
            self.audioQueue.async {
                if self.isRunning {
                    self.configureSession(
                        mixWithOthers: self.currentMixWithOthers,
                        latencyMode: self.currentLatencyMode,
                        btProfile: self.currentBtProfile
                    )
                    if !self.engine.isRunning {
                        self.rebuildGraphAndStart()
                    }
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
                if self.isRunning {
                    self.rebuildGraphAndStart()
                }
            }
        }
    }

    private func rebuildGraphAndStart() {
        if engine.isRunning {
            engine.stop()
        }
        engine.disconnectNodeOutput(sourceNode)
        engine.connect(sourceNode, to: engine.mainMixerNode, format: pcmFormat)
        engine.prepare()
        try? engine.start()
    }

    private func configureSession(
        mixWithOthers: Bool,
        latencyMode: LatencyMode,
        btProfile: BluetoothProfile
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
            try session.setPreferredSampleRate(48000.0)
            try session.setPreferredIOBufferDuration(latencyMode.preferredIOBufferDuration)
            try session.setActive(true)
        } catch {
            try? session.setActive(true)
        }
    }

    func start(
        frameMs: Int,
        latencyMode: LatencyMode,
        btProfile: BluetoothProfile,
        mixWithOthers: Bool,
        volume: Float
    ) {
        audioQueue.async { [weak self] in
            guard let self = self else { return }
            self.currentFrameMs = frameMs
            self.currentLatencyMode = latencyMode
            self.currentBtProfile = btProfile
            self.currentMixWithOthers = mixWithOthers
            self.lastSeq = nil

            os_unfair_lock_lock(self.statsLock)
            self.packetCount = 0
            self.fecCount = 0
            os_unfair_lock_unlock(self.statsLock)

            self.ring.clear()
            self.ring.setTarget(targetMs: latencyMode.targetBufferMs, maxMs: latencyMode.maxBufferMs)
            self.ring.setGain(volume)

            if self.engine.isRunning {
                self.engine.stop()
            }
            self.configureSession(mixWithOthers: mixWithOthers, latencyMode: latencyMode, btProfile: btProfile)
            self.opusDecoder.configure(sampleRate: 48000.0, channels: 2, frameMs: frameMs)
            self.opusDecoder.reset()

            self.rebuildGraphAndStart()
            self.isRunning = true
        }
    }

    func stop() {
        audioQueue.async { [weak self] in
            guard let self = self else { return }
            self.isRunning = false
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
        latencyMode: LatencyMode,
        btProfile: BluetoothProfile,
        mixWithOthers: Bool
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
            self.ring.setTarget(targetMs: latencyMode.targetBufferMs, maxMs: latencyMode.maxBufferMs)
            self.opusDecoder.configure(sampleRate: 48000.0, channels: 2, frameMs: frameMs)
            if self.isRunning && needsSession {
                if profileChanged {
                    if self.engine.isRunning {
                        self.engine.stop()
                    }
                    self.ring.clear()
                }
                self.configureSession(mixWithOthers: mixWithOthers, latencyMode: latencyMode, btProfile: btProfile)
                if profileChanged || !self.engine.isRunning {
                    self.rebuildGraphAndStart()
                }
            }
        }
    }

    func enqueueRawData(_ data: Data) {
        guard let packet = AudioPacket.parse(data) else { return }
        audioQueue.async { [weak self] in
            guard let self = self, self.isRunning else { return }
            if !self.engine.isRunning {
                try? self.engine.start()
            }

            let isGap = self.lastSeq.map { packet.seq > ($0 &+ 1) } ?? false
            self.lastSeq = packet.seq
            var recovered = false

            if packet.pktType == AudioPacket.typeOpus {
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
                self.ring.writeInterleavedPCM16(packet.payload)
            }

            os_unfair_lock_lock(self.statsLock)
            self.packetCount += 1
            if recovered {
                self.fecCount += 1
            }
            os_unfair_lock_unlock(self.statsLock)
        }
    }

    func snapshotStats() -> AudioStats {
        os_unfair_lock_lock(statsLock)
        let pkts = packetCount
        let fec = fecCount
        os_unfair_lock_unlock(statsLock)

        let session = AVAudioSession.sharedInstance()
        let outMs = Int(((session.outputLatency + session.ioBufferDuration) * 1000.0).rounded())
        let outputs = session.currentRoute.outputs
        let isBT = outputs.contains {
            $0.portType == .bluetoothA2DP || $0.portType == .bluetoothLE || $0.portType == .bluetoothHFP
        }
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
            bufferedMs: ring.bufferedMs(),
            packetCount: pkts,
            fecCount: fec,
            outputLatencyMs: outMs,
            isBluetooth: isBT,
            isSpatialAudioActive: isSpatial,
            btPortLabel: btPortLabel,
            routeName: routeName
        )
    }
}
