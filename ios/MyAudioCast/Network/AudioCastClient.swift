import Combine
import Foundation

@MainActor
final class AudioCastClient: ObservableObject {
    @Published var host: String {
        didSet { UserDefaults.standard.set(host, forKey: "last_host") }
    }
    @Published var port: Int {
        didSet { UserDefaults.standard.set(port, forKey: "last_port") }
    }

    @Published var isConnected = false
    @Published var isListening = false
    @Published var statusText = "연결할 PC를 선택하거나 QR을 스캔하세요"

    @Published var codec: AudioCodec = .opus
    @Published var bitrate: Int = 128_000
    @Published var frameMs: Int = 20
    @Published var latencyMode: LatencyMode = .auto
    @Published var mixWithOthers = false

    @Published var localVolume: Float = 1.0 {
        didSet { player.setLocalVolume(localVolume) }
    }
    @Published var pcVolume: Float = 1.0
    @Published var pcMuted = false
    @Published var nowPlaying: NowPlayingInfo?

    @Published var rttMs: Int?
    @Published var bufferedMs: Int = 0
    @Published var packetCount: Int = 0
    @Published var fecCount: Int = 0

    private let player = AudioPlayerEngine()
    private let nowPlayingMgr = NowPlayingManager()

    private var urlSession: URLSession?
    private var wsTask: URLSessionWebSocketTask?
    private var pingTimer: Timer?
    private var pingStartTimes: [String: Date] = [:]

    private var rawPacketCounter = 0
    private var rawFecCounter = 0
    private var pendingAutoListen = false

    init() {
        self.host = UserDefaults.standard.string(forKey: "last_host") ?? ""
        let savedPort = UserDefaults.standard.integer(forKey: "last_port")
        self.port = savedPort > 0 ? savedPort : 8765

        nowPlayingMgr.configure { [weak self] action in
            Task { @MainActor in
                self?.sendMediaAction(action)
            }
        }
    }

    func connect(host: String? = nil, port: Int? = nil, autoListen: Bool = false) {
        if let h = host?.trimmingCharacters(in: .whitespacesAndNewlines), !h.isEmpty {
            self.host = h
        }
        if let p = port, p > 0 {
            self.port = p
        }
        guard !self.host.isEmpty else {
            statusText = "PC IP 주소를 입력하거나 QR을 스캔하세요"
            return
        }

        disconnect(stopAudio: false)
        guard let url = URL(string: "ws://\(self.host):\(self.port)/ws/receiver") else {
            statusText = "잘못된 주소 형식입니다"
            return
        }

        statusText = "\(self.host):\(self.port) 연결 중..."
        pendingAutoListen = autoListen
        let session = URLSession(configuration: .default)
        let task = session.webSocketTask(with: url)
        self.urlSession = session
        self.wsTask = task
        task.resume()

        receiveLoop(for: task)
        startPingTimer()
    }

    func disconnect(stopAudio: Bool = true) {
        pingTimer?.invalidate()
        pingTimer = nil
        wsTask?.cancel(with: .goingAway, reason: nil)
        wsTask = nil
        urlSession?.invalidateAndCancel()
        urlSession = nil
        isConnected = false
        if stopAudio {
            stopListening()
            statusText = "연결 종료됨"
        }
    }

    func toggleListening() {
        if isListening {
            stopListening()
        } else {
            startListening()
        }
    }

    func startListening() {
        guard isConnected else { return }
        rawPacketCounter = 0
        rawFecCounter = 0
        packetCount = 0
        fecCount = 0
        player.start(
            frameMs: frameMs,
            latencyMode: latencyMode,
            mixWithOthers: mixWithOthers,
            volume: localVolume
        )
        isListening = true
        sendJSON(["type": "listen", "enabled": true])
        nowPlayingMgr.update(nowPlaying: nowPlaying, isListening: true)
    }

    func stopListening() {
        isListening = false
        sendJSON(["type": "listen", "enabled": false])
        player.stop()
        bufferedMs = 0
        nowPlayingMgr.clear()
    }

    func setCodec(_ newCodec: AudioCodec) {
        codec = newCodec
        sendJSON(["type": "settings", "codec": newCodec.rawValue])
    }

    func setBitrate(_ newBitrate: Int) {
        codec = .opus
        bitrate = newBitrate
        sendJSON(["type": "settings", "codec": "opus", "bitrate": newBitrate])
    }

    func setLatencyMode(_ mode: LatencyMode) {
        latencyMode = mode
        frameMs = mode.frameMs
        player.updateSettings(frameMs: frameMs, latencyMode: mode, mixWithOthers: mixWithOthers)
        sendJSON(["type": "latency_mode", "mode": mode.rawValue])
    }

    func setMixWithOthers(_ mix: Bool) {
        mixWithOthers = mix
        player.updateSettings(frameMs: frameMs, latencyMode: latencyMode, mixWithOthers: mix)
    }

    func setPCVolume(_ level: Float) {
        pcVolume = level
        sendJSON(["type": "volume", "level": Double(level)])
    }

    func togglePCMute() {
        pcMuted.toggle()
        sendJSON(["type": "volume", "muted": pcMuted])
    }

    func sendMediaAction(_ action: String) {
        sendJSON(["type": "media_control", "action": action])
    }

    func applyQRCode(_ rawValue: String) {
        let trimmed = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        if let url = URL(string: trimmed), let h = url.host {
            connect(host: h, port: url.port ?? 8765, autoListen: true)
            return
        }
        let parts = trimmed.split(separator: ":")
        if let first = parts.first {
            let parsedPort = parts.count > 1 ? Int(parts[1]) : 8765
            connect(host: String(first), port: parsedPort ?? 8765, autoListen: true)
        }
    }

    private func receiveLoop(for task: URLSessionWebSocketTask) {
        task.receive { [weak self] result in
            Task { @MainActor in
                guard let self = self, self.wsTask === task else { return }
                switch result {
                case .success(let message):
                    switch message {
                    case .data(let data):
                        self.handleBinaryFrame(data)
                    case .string(let text):
                        self.handleTextMessage(text)
                    @unknown default:
                        break
                    }
                    self.receiveLoop(for: task)
                case .failure(let error):
                    self.isConnected = false
                    self.statusText = "연결 끊김: \(error.localizedDescription)"
                    if self.isListening {
                        self.stopListening()
                    }
                }
            }
        }
    }

    private func handleBinaryFrame(_ data: Data) {
        guard isListening, let pkt = AudioPacket.parse(data) else { return }
        let frameDur = frameMs
        player.enqueue(packet: pkt) { [weak self] queued, recovered in
            Task { @MainActor in
                guard let self = self else { return }
                self.rawPacketCounter += 1
                if recovered {
                    self.rawFecCounter += 1
                }
                if self.rawPacketCounter % 5 == 0 {
                    self.packetCount = self.rawPacketCounter
                    self.fecCount = self.rawFecCounter
                    self.bufferedMs = queued * frameDur
                }
            }
        }
    }

    private func handleTextMessage(_ text: String) {
        guard let data = text.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let type = json["type"] as? String
        else {
            return
        }

        switch type {
        case "welcome":
            isConnected = true
            statusText = "\(host):\(port) 연결됨"
            if let c = json["codec"] as? String, let parsed = AudioCodec(rawValue: c) {
                codec = parsed
            }
            if let br = json["bitrate"] as? Int {
                bitrate = br
            }
            if let fms = json["frame_ms"] as? Int {
                frameMs = fms
            }
            if let lm = json["latency_mode"] as? String, let mode = LatencyMode(rawValue: lm) {
                latencyMode = mode
            }
            if let vol = json["volume"] as? Double {
                pcVolume = Float(vol)
            }
            if let muted = json["muted"] as? Bool {
                pcMuted = muted
            }
            parseNowPlaying(json["now_playing"])
            if pendingAutoListen {
                pendingAutoListen = false
                if !isListening {
                    startListening()
                }
            }

        case "pong":
            if let ts = json["ts"] as? String, let sent = pingStartTimes.removeValue(forKey: ts) {
                rttMs = Int(Date().timeIntervalSince(sent) * 1000.0)
            }

        case "settings_updated":
            if let c = json["codec"] as? String, let parsed = AudioCodec(rawValue: c) {
                codec = parsed
            }
            if let br = json["bitrate"] as? Int {
                bitrate = br
            }
            if let fms = json["frame_ms"] as? Int {
                frameMs = fms
            }

        case "latency_mode_updated":
            if let lm = json["latency_mode"] as? String, let mode = LatencyMode(rawValue: lm) {
                latencyMode = mode
                frameMs = mode.frameMs
                player.updateSettings(frameMs: frameMs, latencyMode: mode, mixWithOthers: mixWithOthers)
            }

        case "volume_updated":
            if let vol = json["volume"] as? Double {
                pcVolume = Float(vol)
            }
            if let muted = json["muted"] as? Bool {
                pcMuted = muted
            }

        case "now_playing":
            parseNowPlaying(json["now_playing"])
            if pendingAutoListen {
                pendingAutoListen = false
                if !isListening {
                    startListening()
                }
            }

        default:
            break
        }
    }

    private func parseNowPlaying(_ raw: Any?) {
        guard let dict = raw as? [String: Any],
              let data = try? JSONSerialization.data(withJSONObject: dict),
              let info = try? JSONDecoder().decode(NowPlayingInfo.self, from: data)
        else {
            nowPlaying = nil
            if isListening {
                nowPlayingMgr.update(nowPlaying: nil, isListening: true)
            }
            return
        }
        nowPlaying = info
        if isListening {
            nowPlayingMgr.update(nowPlaying: info, isListening: true)
        }
    }

    private func startPingTimer() {
        pingTimer?.invalidate()
        pingTimer = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self = self, self.isConnected else { return }
                let id = UUID().uuidString
                self.pingStartTimes[id] = Date()
                var msg: [String: Any] = ["type": "ping", "ts": id]
                if let rtt = self.rttMs {
                    msg["rtt_ms"] = rtt
                }
                self.sendJSON(msg)
            }
        }
    }

    private func sendJSON(_ payload: [String: Any]) {
        guard let task = wsTask,
              let data = try? JSONSerialization.data(withJSONObject: payload),
              let str = String(data: data, encoding: .utf8)
        else { return }
        task.send(.string(str)) { _ in }
    }
}
