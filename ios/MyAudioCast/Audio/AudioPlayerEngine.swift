import AVFoundation
import Foundation

/// Low-latency AVAudioEngine playback pipeline supporting background audio, Opus+FEC, and lossless PCM.
final class AudioPlayerEngine {
    private let audioQueue = DispatchQueue(label: "com.myaudiocast.audio", qos: .userInteractive)
    private let engine = AVAudioEngine()
    private let playerNode = AVAudioPlayerNode()
    private let opusDecoder = OpusPacketDecoder()

    private let pcmFormat = AVAudioFormat(
        commonFormat: .pcmFormatFloat32,
        sampleRate: 48000.0,
        channels: 2,
        interleaved: false
    )!

    private var isRunning = false
    private var currentLatencyMode: LatencyMode = .auto
    private var currentFrameMs: Int = 20
    private var currentMixWithOthers = false
    private var lastSeq: UInt32?
    private var queuedBuffers = 0
    private var startedPlayback = false

    private var interruptionObserver: NSObjectProtocol?
    private var routeObserver: NSObjectProtocol?

    init() {
        engine.attach(playerNode)
        engine.connect(playerNode, to: engine.mainMixerNode, format: pcmFormat)
        registerNotifications()
    }

    deinit {
        if let obs = interruptionObserver {
            NotificationCenter.default.removeObserver(obs)
        }
        if let obs = routeObserver {
            NotificationCenter.default.removeObserver(obs)
        }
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
                    self.configureSession(mixWithOthers: self.currentMixWithOthers, latencyMode: self.currentLatencyMode)
                    try? self.engine.start()
                    self.startedPlayback = false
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
                if self.isRunning && !self.engine.isRunning {
                    try? self.engine.start()
                    self.startedPlayback = false
                }
            }
        }
    }

    private func configureSession(mixWithOthers: Bool, latencyMode: LatencyMode) {
        let session = AVAudioSession.sharedInstance()
        let options: AVAudioSession.CategoryOptions = mixWithOthers ? [.mixWithOthers] : []
        do {
            try session.setCategory(.playback, mode: .default, options: options)
            try session.setPreferredSampleRate(48000.0)
            try session.setPreferredIOBufferDuration(latencyMode.preferredIOBufferDuration)
            try session.setActive(true)
        } catch {
            // Keep running best-effort if an option is rejected by current route
            try? session.setActive(true)
        }
    }

    func start(frameMs: Int, latencyMode: LatencyMode, mixWithOthers: Bool, volume: Float) {
        audioQueue.async { [weak self] in
            guard let self = self else { return }
            self.currentFrameMs = frameMs
            self.currentLatencyMode = latencyMode
            self.currentMixWithOthers = mixWithOthers
            self.lastSeq = nil
            self.queuedBuffers = 0
            self.startedPlayback = false

            self.configureSession(mixWithOthers: mixWithOthers, latencyMode: latencyMode)
            self.opusDecoder.configure(sampleRate: 48000.0, channels: 2, frameMs: frameMs)
            self.opusDecoder.reset()
            self.playerNode.volume = volume

            if !self.engine.isRunning {
                self.engine.prepare()
                try? self.engine.start()
            }
            self.isRunning = true
        }
    }

    func stop() {
        audioQueue.async { [weak self] in
            guard let self = self else { return }
            self.isRunning = false
            self.startedPlayback = false
            self.queuedBuffers = 0
            self.lastSeq = nil
            self.playerNode.stop()
            if self.engine.isRunning {
                self.engine.stop()
            }
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
    }

    func setLocalVolume(_ value: Float) {
        audioQueue.async { [weak self] in
            self?.playerNode.volume = max(0.0, min(1.0, value))
        }
    }

    func updateSettings(frameMs: Int, latencyMode: LatencyMode, mixWithOthers: Bool) {
        audioQueue.async { [weak self] in
            guard let self = self else { return }
            let needsSession = (mixWithOthers != self.currentMixWithOthers) || (latencyMode != self.currentLatencyMode)
            self.currentFrameMs = frameMs
            self.currentLatencyMode = latencyMode
            self.currentMixWithOthers = mixWithOthers
            self.opusDecoder.configure(sampleRate: 48000.0, channels: 2, frameMs: frameMs)
            if self.isRunning && needsSession {
                self.configureSession(mixWithOthers: mixWithOthers, latencyMode: latencyMode)
                if !self.engine.isRunning {
                    try? self.engine.start()
                }
            }
        }
    }

    func enqueue(packet: AudioPacket, completion: @escaping (_ queuedBuffers: Int, _ fecRecovered: Bool) -> Void) {
        audioQueue.async { [weak self] in
            guard let self = self, self.isRunning else { return }
            if !self.engine.isRunning {
                try? self.engine.start()
            }

            let isGap = self.lastSeq.map { packet.seq > ($0 &+ 1) } ?? false
            self.lastSeq = packet.seq
            var recovered = false

            if packet.pktType == AudioPacket.typeOpus {
                if isGap, let fecData = packet.fecPayload, let fecBuf = self.opusDecoder.decode(fecData) {
                    self.schedule(buffer: fecBuf)
                    recovered = true
                }
                if let buf = self.opusDecoder.decode(packet.payload) {
                    self.schedule(buffer: buf)
                }
            } else if packet.pktType == AudioPacket.typePCM {
                if let buf = self.pcmBuffer(from: packet.payload) {
                    self.schedule(buffer: buf)
                }
            }

            completion(self.queuedBuffers, recovered)
        }
    }

    private func schedule(buffer: AVAudioPCMBuffer) {
        // Bound latency by dropping incoming excess if queue grows beyond threshold
        if queuedBuffers >= currentLatencyMode.maxQueuedBuffers {
            return
        }
        queuedBuffers += 1
        playerNode.scheduleBuffer(buffer) { [weak self] in
            guard let self = self else { return }
            self.audioQueue.async {
                self.queuedBuffers = max(0, self.queuedBuffers - 1)
            }
        }

        if !startedPlayback && queuedBuffers >= currentLatencyMode.targetPrebufferFrames {
            if !playerNode.isPlaying {
                playerNode.play()
            }
            startedPlayback = true
        } else if startedPlayback && !playerNode.isPlaying {
            playerNode.play()
        }
    }

    private func pcmBuffer(from data: Data) -> AVAudioPCMBuffer? {
        let frameCount = data.count / 4  // 2 channels * 2 bytes (i16le)
        guard frameCount > 0,
              let buf = AVAudioPCMBuffer(pcmFormat: pcmFormat, frameCapacity: AVAudioFrameCount(frameCount)),
              let chData = buf.floatChannelData
        else {
            return nil
        }
        buf.frameLength = AVAudioFrameCount(frameCount)
        let left = chData[0]
        let right = chData[1]

        data.withUnsafeBytes { raw in
            guard let ptr = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else { return }
            for i in 0..<frameCount {
                let off = i * 4
                let lRaw = Int16(bitPattern: UInt16(ptr[off]) | (UInt16(ptr[off + 1]) << 8))
                let rRaw = Int16(bitPattern: UInt16(ptr[off + 2]) | (UInt16(ptr[off + 3]) << 8))
                left[i] = Float(lRaw) / 32768.0
                right[i] = Float(rRaw) / 32768.0
            }
        }
        return buf
    }
}
