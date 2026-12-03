import Combine
import Foundation
import Network

private final class UdpAudioReceiver: @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.myaudiocast.udp", qos: .userInteractive)
    private var connection: NWConnection?
    private var helloTimer: DispatchSourceTimer?
    private var clientId: String = ""
    private var didAck: Bool = false
    private var isBackgroundMode: Bool = false
    private var onPacket: ((Data) -> Void)?
    private var onAck: (() -> Void)?

    func start(
        host: String,
        port: Int,
        clientId: String,
        onPacket: @escaping (Data) -> Void,
        onAck: @escaping () -> Void
    ) {
        queue.async { [weak self] in
            guard let self = self else { return }
            self.stopInternal()
            guard let nwPort = NWEndpoint.Port(rawValue: UInt16(clamping: port)), port > 0 else {
                return
            }
            self.clientId = clientId
            self.didAck = false
            self.onPacket = onPacket
            self.onAck = onAck

            let conn = NWConnection(host: NWEndpoint.Host(host), port: nwPort, using: .udp)
            self.connection = conn
            conn.stateUpdateHandler = { [weak self, weak conn] state in
                guard let self = self, let conn = conn, self.connection === conn else { return }
                if case .ready = state {
                    self.sendHello(on: conn)
                    self.queue.asyncAfter(deadline: .now() + 0.25) { [weak self, weak conn] in
                        guard let self = self, let conn = conn, self.connection === conn, !self.didAck else { return }
                        self.sendHello(on: conn)
                    }
                    self.queue.asyncAfter(deadline: .now() + 0.70) { [weak self, weak conn] in
                        guard let self = self, let conn = conn, self.connection === conn, !self.didAck else { return }
                        self.sendHello(on: conn)
                    }
                    self.startHelloTimer(on: conn)
                    self.receiveNext(on: conn)
                }
            }
            conn.start(queue: self.queue)
        }
    }

    func stop() {
        queue.async { [weak self] in
            self?.stopInternal()
        }
    }

    private func stopInternal() {
        helloTimer?.cancel()
        helloTimer = nil
        connection?.cancel()
        connection = nil
        didAck = false
        onPacket = nil
        onAck = nil
    }

    private func sendHello(on conn: NWConnection) {
        guard !clientId.isEmpty else { return }
        var payload = Data([0xAD])
        payload.append(Data(clientId.utf8))
        conn.send(content: payload, completion: .contentProcessed({ _ in }))
    }

    func setBackgroundMode(_ bg: Bool) {
        queue.async { [weak self] in
            guard let self = self, self.isBackgroundMode != bg else { return }
            self.isBackgroundMode = bg
            if let conn = self.connection {
                self.startHelloTimer(on: conn)
            }
        }
    }

    private func startHelloTimer(on conn: NWConnection) {
        helloTimer?.cancel()
        let interval: Double = isBackgroundMode ? 5.0 : 2.5
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + interval, repeating: interval)
        timer.setEventHandler { [weak self, weak conn] in
            guard let self = self, let conn = conn, self.connection === conn else { return }
            self.sendHello(on: conn)
        }
        timer.resume()
        helloTimer = timer
    }

    private func receiveNext(on conn: NWConnection) {
        conn.receiveMessage { [weak self, weak conn] content, _, _, error in
            guard let self = self, let conn = conn, self.connection === conn else { return }
            if let data = content, let first = data.first {
                if first == 0xAE {
                    if !self.didAck {
                        self.didAck = true
                        self.onAck?()
                    }
                } else if first == 0xAC {
                    if !self.didAck {
                        self.didAck = true
                        self.onAck?()
                    }
                    self.onPacket?(data)
                }
            }
            if error == nil {
                self.receiveNext(on: conn)
            }
        }
    }
}

@MainActor
final class AudioCastClient: ObservableObject {
    private struct ResolvedEndpoint {
        let wsURL: URL
        let displayHost: String
        let displayLabel: String
        let udpHost: String?
        let port: Int
        let route: ConnectionRoute
    }

    @Published var host: String {
        didSet { UserDefaults.standard.set(host, forKey: "last_host") }
    }
    @Published var port: Int {
        didSet { UserDefaults.standard.set(port, forKey: "last_port") }
    }

    @Published var savedLanEndpoint: String {
        didSet { UserDefaults.standard.set(savedLanEndpoint, forKey: "saved_lan_ep") }
    }
    @Published var savedTailscaleEndpoint: String {
        didSet { UserDefaults.standard.set(savedTailscaleEndpoint, forKey: "saved_ts_ep") }
    }
    @Published var savedPublicUrl: String {
        didSet { UserDefaults.standard.set(savedPublicUrl, forKey: "saved_pub_url") }
    }

    @Published var isConnected = false
    @Published var isConnecting = false
    @Published var isReconnecting = false
    @Published var isListening = false
    @Published var activeRoute: ConnectionRoute = .lan
    @Published var isUsingTunnel = false
    @Published var tcpFallbackActive = false
    @Published var statusText = "연결 대기 중"

    var isExternalNetwork: Bool {
        activeRoute == .tunnel || activeRoute == .tailscale || (rttMs ?? 0) >= 35
    }

    @Published var codec: AudioCodec = .opus
    @Published var bitrate: Int = 128_000
    @Published var frameMs: Int = 10
    @Published var latencyMode: LatencyMode = .auto
    @Published var transport: AudioTransport = .udp
    @Published var btProfile: BluetoothProfile = .a2dpGame
    @Published var mixWithOthers = false
    @Published var autoReconnect = true {
        didSet { UserDefaults.standard.set(autoReconnect, forKey: "auto_reconnect") }
    }
    @Published var pauseOnDisconnect = false {
        didSet {
            UserDefaults.standard.set(pauseOnDisconnect, forKey: "pause_on_disconnect")
            if isConnected {
                sendJSON(["type": "client_prefs", "pause_on_disconnect": pauseOnDisconnect])
            }
        }
    }

    @Published var localVolume: Float = 1.0 {
        didSet { player.setLocalVolume(localVolume) }
    }
    @Published var pcVolume: Float = 1.0
    @Published var pcMuted = false
    @Published var nowPlaying: NowPlayingInfo?

    @Published var audioSourceMode: AudioSourceMode = .all
    @Published var audioSourceExe: String = ""
    @Published var audioSourceName: String = ""
    @Published var pcAudioApps: [PCAudioApp] = []

    @Published var rttMs: Int?
    @Published var bufferedMs: Int = 0
    @Published var outputLatencyMs: Int = 0
    @Published var streamSampleRate: Int = 48_000
    @Published var hardwareSampleRate: Int = 48_000
    @Published var isBluetoothOutput: Bool = false
    @Published var isUsbAudioOutput: Bool = false
    @Published var isSpatialAudioActive: Bool = false
    @Published var btPortLabel: String = ""
    @Published var routeName: String = ""
    @Published var udpActive: Bool = false
    @Published var packetCount: Int = 0
    @Published var fecCount: Int = 0
    @Published var underrunCount: Int = 0
    @Published var receivedKbps: Int = 0

    private nonisolated let player = AudioPlayerEngine()
    private nonisolated let udpReceiver = UdpAudioReceiver()
    private let nowPlayingMgr = NowPlayingManager()
    private let pathMonitor = NWPathMonitor()
    private let pathQueue = DispatchQueue(label: "com.myaudiocast.netpath")

    private var urlSession: URLSession?
    private var wsTask: URLSessionWebSocketTask?
    private var pingTimer: Timer?
    private var statsTimer: Timer?
    private var connectTimeoutTimer: Timer?
    private var udpFallbackTimer: Timer?
    private var reconnectTimer: Timer?
    private var pathChangeDebounceTimer: Timer?
    private var pingStartTimes: [String: Date] = [:]
    private var lastPongDate: Date = Date()

    private var clientId: String = ""
    private var udpPort: Int = 8765
    private var activeUdpHost: String?
    private var activeDisplayLabel: String = ""
    private var pendingAutoListen = false
    private var shouldResumeListening = false
    private var userInitiatedDisconnect = false
    private var isInForeground = true
    private var isSettingsSheetOpen = false
    private var reconnectAttempt = 0
    private var fallbackQueue: [String] = []
    private var lastPathSignature: String?

    init() {
        self.host = UserDefaults.standard.string(forKey: "last_host") ?? ""
        let savedPort = UserDefaults.standard.integer(forKey: "last_port")
        self.port = savedPort > 0 ? savedPort : 8765
        self.savedLanEndpoint = UserDefaults.standard.string(forKey: "saved_lan_ep") ?? ""
        self.savedTailscaleEndpoint = UserDefaults.standard.string(forKey: "saved_ts_ep") ?? ""
        self.savedPublicUrl = UserDefaults.standard.string(forKey: "saved_pub_url") ?? ""

        if UserDefaults.standard.object(forKey: "auto_reconnect") != nil {
            self.autoReconnect = UserDefaults.standard.bool(forKey: "auto_reconnect")
        }
        self.pauseOnDisconnect = UserDefaults.standard.bool(forKey: "pause_on_disconnect")

        if let savedTransport = UserDefaults.standard.string(forKey: "audio_transport"),
           let parsed = AudioTransport(rawValue: savedTransport) {
            self.transport = parsed
        }
        if let savedBt = UserDefaults.standard.string(forKey: "bt_profile"),
           let parsedBt = BluetoothProfile(rawValue: savedBt) {
            self.btProfile = parsedBt
        }

        nowPlayingMgr.configure { [weak self] action in
            Task { @MainActor in
                self?.sendMediaAction(action)
            }
        }

        startPathMonitor()
    }

    deinit {
        pathMonitor.cancel()
    }

    private func startPathMonitor() {
        pathMonitor.pathUpdateHandler = { [weak self] path in
            let sig = "\(path.status)-\(path.usesInterfaceType(.wifi))-\(path.usesInterfaceType(.cellular))"
            let isSatisfied = (path.status == .satisfied)
            let hasWifi = path.usesInterfaceType(.wifi)
            Task { @MainActor [weak self] in
                guard let self = self else { return }
                guard self.lastPathSignature != nil else {
                    self.lastPathSignature = sig
                    return
                }
                guard self.lastPathSignature != sig else { return }
                self.lastPathSignature = sig
                self.handleNetworkPathChange(isSatisfied: isSatisfied, hasWifi: hasWifi)
            }
        }
        pathMonitor.start(queue: pathQueue)
    }

    private func handleNetworkPathChange(isSatisfied: Bool, hasWifi: Bool) {
        pathChangeDebounceTimer?.invalidate()
        guard isSatisfied, !userInitiatedDisconnect, autoReconnect else { return }
        pathChangeDebounceTimer = Timer.scheduledTimer(withTimeInterval: 0.7, repeats: false) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self = self, !self.userInitiatedDisconnect else { return }
                if self.isReconnecting {
                    self.reconnectAttempt = 0
                    self.triggerReconnectNow()
                } else if self.isConnected && self.activeRoute == .lan && !hasWifi {
                    // Switched from Wi-Fi to 5G cellular while connected to local LAN IP: failover immediately
                    self.shouldResumeListening = self.isListening
                    self.scheduleAutoReconnect(immediate: true, reason: "네트워크 전환 감지")
                }
            }
        }
    }

    func setSettingsSheetOpen(_ open: Bool) {
        isSettingsSheetOpen = open
        if open {
            if isListening {
                refreshStats()
            }
            statsTimer?.invalidate()
            statsTimer = nil
        } else {
            if isListening && isInForeground {
                refreshStats()
                startStatsTimer()
            }
        }
    }

    func refreshDiagnosticsOnce() {
        if isListening {
            refreshStats()
        }
    }

    func setForeground(_ active: Bool) {
        let changed = (isInForeground != active)
        isInForeground = active
        udpReceiver.setBackgroundMode(!active)

        if active {
            if isListening && statsTimer == nil {
                startStatsTimer()
            }
            if isConnected && changed {
                startPingTimer()
            }
            guard !userInitiatedDisconnect else { return }
            if isReconnecting {
                reconnectAttempt = 0
                triggerReconnectNow()
            } else if isConnected {
                sendPingNow()
            }
        } else {
            // Stop UI telemetry timer while backgrounded/locked to save battery & CPU wakeups
            statsTimer?.invalidate()
            statsTimer = nil
            if isConnected && changed {
                startPingTimer()
            }
        }
    }

    func requestPCAudioApps() {
        guard isConnected else { return }
        sendJSON(["type": "request_apps"])
    }

    func setAudioSource(mode: AudioSourceMode, exe: String? = nil, name: String? = nil) {
        audioSourceMode = mode
        if mode == .all {
            audioSourceExe = ""
            audioSourceName = ""
            sendJSON(["type": "audio_source", "mode": "all"])
        } else {
            let targetExe = (exe ?? audioSourceExe).trimmingCharacters(in: .whitespacesAndNewlines)
            let targetName = (name ?? audioSourceName).trimmingCharacters(in: .whitespacesAndNewlines)
            audioSourceExe = targetExe
            audioSourceName = targetName.isEmpty ? targetExe : targetName
            if !targetExe.isEmpty {
                sendJSON([
                    "type": "audio_source",
                    "mode": mode.rawValue,
                    "exe": targetExe,
                    "name": audioSourceName,
                ])
            }
        }
    }

    func connect(host: String? = nil, port: Int? = nil, autoListen: Bool = false, allowFallback: Bool = true) {
        userInitiatedDisconnect = false
        reconnectTimer?.invalidate()
        reconnectTimer = nil
        isReconnecting = false
        reconnectAttempt = 0

        let targetRaw: String
        if let h = host?.trimmingCharacters(in: .whitespacesAndNewlines), !h.isEmpty {
            targetRaw = h
        } else {
            targetRaw = self.host.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let fallbackPort = (port != nil && port! > 0) ? port! : self.port

        guard !targetRaw.isEmpty else {
            statusText = "PC 주소를 입력하거나 QR을 스캔하세요"
            return
        }

        guard let resolved = Self.resolveEndpoint(raw: targetRaw, fallbackPort: fallbackPort) else {
            statusText = "잘못된 주소 형식입니다"
            return
        }

        if allowFallback {
            fallbackQueue = buildFallbackCandidates(excluding: resolved)
        } else {
            fallbackQueue.removeAll()
        }

        pendingAutoListen = autoListen
        if autoListen {
            shouldResumeListening = true
        }
        openEndpoint(resolved)
    }

    private func openEndpoint(_ resolved: ResolvedEndpoint) {
        teardownSocket(stopAudio: false, clearFallback: false)

        self.host = resolved.displayHost
        if resolved.route != .tunnel {
            self.port = resolved.port
        }
        self.activeRoute = resolved.route
        self.isUsingTunnel = (resolved.route == .tunnel)
        self.activeUdpHost = resolved.udpHost
        self.activeDisplayLabel = resolved.displayLabel
        self.tcpFallbackActive = false
        self.isConnecting = true
        self.lastPongDate = Date()

        statusText = "\(resolved.route.label) 연결 중..."
        let session = URLSession(configuration: .default)
        let task = session.webSocketTask(with: resolved.wsURL)
        self.urlSession = session
        self.wsTask = task
        task.resume()

        receiveLoop(for: task)
        startPingTimer()

        let timeoutSec: TimeInterval = (resolved.route == .lan && !fallbackQueue.isEmpty) ? 2.2 : 5.5
        connectTimeoutTimer?.invalidate()
        connectTimeoutTimer = Timer.scheduledTimer(withTimeInterval: timeoutSec, repeats: false) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self = self, !self.isConnected else { return }
                self.tryNextFallbackOrFail(reason: "응답 시간 초과")
            }
        }
    }

    private func buildFallbackCandidates(excluding primary: ResolvedEndpoint) -> [String] {
        let rawList: [String]
        switch primary.route {
        case .tunnel:
            rawList = [savedTailscaleEndpoint, savedLanEndpoint]
        case .lan:
            rawList = [savedTailscaleEndpoint, savedPublicUrl]
        case .tailscale, .direct:
            rawList = [savedPublicUrl, savedLanEndpoint]
        }

        var seen = Set<String>([primary.wsURL.absoluteString])
        var result: [String] = []
        for candidate in rawList {
            let trimmed = candidate.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty,
                  let res = Self.resolveEndpoint(raw: trimmed, fallbackPort: self.port),
                  !seen.contains(res.wsURL.absoluteString)
            else { continue }
            seen.insert(res.wsURL.absoluteString)
            result.append(trimmed)
        }
        return result
    }

    private func tryNextFallbackOrFail(reason: String) {
        while !fallbackQueue.isEmpty {
            let nextRaw = fallbackQueue.removeFirst()
            if let nextResolved = Self.resolveEndpoint(raw: nextRaw, fallbackPort: self.port) {
                statusText = "\(nextResolved.route.label) 경로로 전환 중..."
                openEndpoint(nextResolved)
                return
            }
        }

        if autoReconnect && !userInitiatedDisconnect && shouldResumeListening {
            scheduleAutoReconnect(immediate: false, reason: reason)
        } else {
            teardownSocket(stopAudio: true, clearFallback: true)
            statusText = "연결 실패 · \(reason)"
        }
    }

    private func scheduleAutoReconnect(immediate: Bool, reason: String) {
        teardownSocket(stopAudio: true, clearFallback: true)
        guard autoReconnect, !userInitiatedDisconnect else {
            statusText = "연결 끊김 · \(reason)"
            return
        }

        isReconnecting = true
        reconnectAttempt += 1
        let delay: TimeInterval = immediate ? 0.4 : min(8.0, pow(1.8, Double(min(reconnectAttempt - 1, 4))))
        statusText = "재연결 대기 중..."

        reconnectTimer?.invalidate()
        reconnectTimer = Timer.scheduledTimer(withTimeInterval: delay, repeats: false) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.triggerReconnectNow()
            }
        }
    }

    private func triggerReconnectNow() {
        reconnectTimer?.invalidate()
        reconnectTimer = nil
        guard !userInitiatedDisconnect, !isConnected else { return }
        let target = !savedLanEndpoint.isEmpty ? savedLanEndpoint : host
        guard !target.isEmpty else {
            isReconnecting = false
            return
        }
        connect(host: target, port: port, autoListen: shouldResumeListening, allowFallback: true)
    }

    func disconnect(stopAudio: Bool = true) {
        userInitiatedDisconnect = true
        shouldResumeListening = false
        isReconnecting = false
        reconnectAttempt = 0
        reconnectTimer?.invalidate()
        reconnectTimer = nil
        teardownSocket(stopAudio: stopAudio, clearFallback: true)
        if stopAudio {
            statusText = "연결 해제됨"
        }
    }

    private func teardownSocket(stopAudio: Bool, clearFallback: Bool) {
        connectTimeoutTimer?.invalidate()
        connectTimeoutTimer = nil
        udpFallbackTimer?.invalidate()
        udpFallbackTimer = nil
        pingTimer?.invalidate()
        pingTimer = nil
        statsTimer?.invalidate()
        statsTimer = nil
        pingStartTimes.removeAll()
        if clearFallback {
            fallbackQueue.removeAll()
        }
        udpReceiver.stop()
        udpActive = false
        tcpFallbackActive = false
        clientId = ""
        isConnecting = false

        let oldTask = wsTask
        wsTask = nil
        oldTask?.cancel(with: .goingAway, reason: nil)

        let oldSession = urlSession
        urlSession = nil
        oldSession?.invalidateAndCancel()

        isConnected = false
        if stopAudio {
            stopListening(clearResumeIntent: false)
        }
    }

    func toggleListening() {
        if isListening {
            stopListening(clearResumeIntent: true)
        } else {
            startListening()
        }
    }

    func startListening() {
        guard isConnected else { return }
        shouldResumeListening = true
        packetCount = 0
        fecCount = 0
        underrunCount = 0
        receivedKbps = 0
        bufferedMs = 0
        udpActive = false
        tcpFallbackActive = false
        udpFallbackTimer?.invalidate()
        udpFallbackTimer = nil

        player.start(
            frameMs: frameMs,
            sampleRate: Double(streamSampleRate),
            latencyMode: latencyMode,
            btProfile: btProfile,
            mixWithOthers: mixWithOthers,
            isTunnel: isExternalNetwork,
            volume: localVolume
        )
        isListening = true

        if isUsingTunnel {
            sendJSON(["type": "listen", "enabled": true, "transport": "tcp"])
        } else {
            startUdpIfNeeded()
            sendJSON(["type": "listen", "enabled": true, "transport": transport.rawValue])
            scheduleUdpFallbackIfNeeded()
        }

        nowPlayingMgr.update(nowPlaying: nowPlaying, isListening: true)
        startStatsTimer()
    }

    func stopListening(clearResumeIntent: Bool = true) {
        if clearResumeIntent {
            shouldResumeListening = false
        }
        isListening = false
        udpFallbackTimer?.invalidate()
        udpFallbackTimer = nil
        statsTimer?.invalidate()
        statsTimer = nil
        udpReceiver.stop()
        udpActive = false
        tcpFallbackActive = false
        if isConnected {
            sendJSON(["type": "listen", "enabled": false])
        }
        player.stop()
        bufferedMs = 0
        receivedKbps = 0
        outputLatencyMs = 0
        isSpatialAudioActive = false
        btPortLabel = ""
        routeName = ""
        nowPlayingMgr.clear()
    }

    func setTransport(_ newTransport: AudioTransport) {
        transport = newTransport
        UserDefaults.standard.set(newTransport.rawValue, forKey: "audio_transport")
        udpFallbackTimer?.invalidate()
        udpFallbackTimer = nil
        tcpFallbackActive = false
        guard isListening else { return }

        if isUsingTunnel {
            udpReceiver.stop()
            udpActive = false
            sendJSON(["type": "listen", "enabled": true, "transport": "tcp"])
            return
        }

        if newTransport == .udp {
            udpActive = false
            startUdpIfNeeded()
            sendJSON(["type": "listen", "enabled": true, "transport": "udp"])
            scheduleUdpFallbackIfNeeded()
        } else {
            udpReceiver.stop()
            udpActive = false
            sendJSON(["type": "listen", "enabled": true, "transport": "tcp"])
        }
    }

    private func startUdpIfNeeded() {
        guard !isUsingTunnel,
              transport == .udp,
              let udpHost = activeUdpHost,
              !udpHost.isEmpty,
              !clientId.isEmpty,
              udpPort > 0
        else { return }

        udpReceiver.start(
            host: udpHost,
            port: udpPort,
            clientId: clientId,
            onPacket: { [weak self] data in
                self?.player.enqueueRawData(data)
            },
            onAck: { [weak self] in
                Task { @MainActor [weak self] in
                    guard let self = self else { return }
                    self.udpActive = true
                    self.tcpFallbackActive = false
                    self.udpFallbackTimer?.invalidate()
                    self.udpFallbackTimer = nil
                }
            }
        )
    }

    private func scheduleUdpFallbackIfNeeded() {
        udpFallbackTimer?.invalidate()
        udpFallbackTimer = nil
        guard !isUsingTunnel, transport == .udp else { return }

        udpFallbackTimer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: false) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self = self,
                      self.isListening,
                      !self.isUsingTunnel,
                      self.transport == .udp
                else { return }
                // Fall back to WebSocket/TCP if UDP handshake didn't complete OR zero audio packets arrived!
                let rxPackets = self.player.snapshotStats().packetCount
                guard !self.udpActive || rxPackets == 0 else { return }
                self.udpReceiver.stop()
                self.udpActive = false
                self.tcpFallbackActive = true
                self.sendJSON(["type": "listen", "enabled": true, "transport": "tcp"])
            }
        }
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
        player.updateSettings(
            frameMs: frameMs,
            latencyMode: mode,
            btProfile: btProfile,
            mixWithOthers: mixWithOthers,
            isTunnel: isExternalNetwork
        )
        sendJSON(["type": "latency_mode", "mode": mode.rawValue])
    }

    func setBluetoothProfile(_ profile: BluetoothProfile) {
        btProfile = profile
        UserDefaults.standard.set(profile.rawValue, forKey: "bt_profile")
        player.updateSettings(
            frameMs: frameMs,
            latencyMode: latencyMode,
            btProfile: profile,
            mixWithOthers: mixWithOthers,
            isTunnel: isExternalNetwork
        )
    }

    func setMixWithOthers(_ mix: Bool) {
        mixWithOthers = mix
        player.updateSettings(
            frameMs: frameMs,
            latencyMode: latencyMode,
            btProfile: btProfile,
            mixWithOthers: mix,
            isTunnel: isExternalNetwork
        )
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
        if let comp = URLComponents(string: trimmed) {
            if let items = comp.queryItems {
                for item in items {
                    guard let val = item.value?.trimmingCharacters(in: .whitespacesAndNewlines),
                          !val.isEmpty
                    else { continue }
                    switch item.name {
                    case "lan":
                        savedLanEndpoint = val
                    case "ts":
                        savedTailscaleEndpoint = val
                    case "pub":
                        savedPublicUrl = val
                    default:
                        break
                    }
                }
            }

            if let scheme = comp.scheme?.lowercased(), let h = comp.host, !h.isEmpty {
                if scheme == "https" || scheme == "wss" {
                    let target = (comp.port != nil && comp.port != 443)
                        ? "https://\(h):\(comp.port!)"
                        : "https://\(h)"
                    connect(host: target, port: self.port, autoListen: true, allowFallback: true)
                    return
                } else {
                    let p = comp.port ?? 8765
                    connect(host: h, port: p, autoListen: true, allowFallback: true)
                    return
                }
            }
        }

        connect(host: trimmed, port: self.port, autoListen: true, allowFallback: true)
    }

    private nonisolated func receiveLoop(for task: URLSessionWebSocketTask) {
        task.receive { [weak self] result in
            guard let self = self else { return }
            switch result {
            case .success(let message):
                switch message {
                case .data(let data):
                    self.player.enqueueRawData(data)
                case .string(let text):
                    Task { @MainActor [weak self] in
                        guard let self = self, self.wsTask === task else { return }
                        self.handleTextMessage(text)
                    }
                @unknown default:
                    break
                }
                self.receiveLoop(for: task)
            case .failure(let error):
                Task { @MainActor [weak self] in
                    guard let self = self, self.wsTask === task else { return }
                    self.handleSocketFailure(error)
                }
            }
        }
    }

    private func handleSocketFailure(_ error: Error) {
        let wasConnected = isConnected
        isConnected = false
        isConnecting = false
        connectTimeoutTimer?.invalidate()
        connectTimeoutTimer = nil

        if !wasConnected && !fallbackQueue.isEmpty {
            tryNextFallbackOrFail(reason: error.localizedDescription)
            return
        }

        if wasConnected && autoReconnect && !userInitiatedDisconnect {
            shouldResumeListening = isListening || shouldResumeListening
            scheduleAutoReconnect(immediate: false, reason: error.localizedDescription)
            return
        }

        if isListening {
            stopListening(clearResumeIntent: false)
        }
        statusText = "연결 끊김 · \(error.localizedDescription)"
    }

    private func startStatsTimer() {
        statsTimer?.invalidate()
        guard isInForeground, !isSettingsSheetOpen else {
            statsTimer = nil
            return
        }
        // 0.5s refresh keeps telemetry smooth with half the main-thread wakeups
        statsTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.refreshStats()
            }
        }
    }

    private func refreshStats() {
        guard isListening else { return }
        let snap = player.snapshotStats()
        bufferedMs = snap.bufferedMs
        packetCount = snap.packetCount
        fecCount = snap.fecCount
        underrunCount = snap.underrunCount
        receivedKbps = snap.receivedKbps
        outputLatencyMs = snap.outputLatencyMs
        streamSampleRate = snap.streamSampleRate
        hardwareSampleRate = snap.hardwareSampleRate
        isBluetoothOutput = snap.isBluetooth
        isUsbAudioOutput = snap.isUsbAudio
        isSpatialAudioActive = snap.isSpatialAudioActive
        btPortLabel = snap.btPortLabel
        routeName = snap.routeName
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
            connectTimeoutTimer?.invalidate()
            connectTimeoutTimer = nil
            reconnectTimer?.invalidate()
            reconnectTimer = nil
            fallbackQueue.removeAll()
            isConnected = true
            isConnecting = false
            isReconnecting = false
            reconnectAttempt = 0
            lastPongDate = Date()
            statusText = "\(activeRoute.label) 연결됨"

            if let cid = json["client_id"] as? String {
                clientId = cid
            }
            let srvPort = (json["port"] as? Int) ?? port
            if let lanIp = json["lan_ip"] as? String, !lanIp.isEmpty {
                savedLanEndpoint = "\(lanIp):\(srvPort)"
            }
            if let tsIp = json["tailscale_ip"] as? String, !tsIp.isEmpty {
                savedTailscaleEndpoint = "\(tsIp):\(srvPort)"
            }
            if let pubBase = json["public_base_url"] as? String, !pubBase.isEmpty {
                savedPublicUrl = pubBase
            }

            if let uport = json["udp_port"] as? Int, uport > 0 {
                udpPort = uport
            } else {
                udpPort = srvPort
            }
            if let c = json["codec"] as? String, let parsed = AudioCodec(rawValue: c) {
                codec = parsed
            }
            if let sr = json["sample_rate"] as? Int, sr > 0 {
                streamSampleRate = sr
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
            parseAudioSource(json["audio_source"])

            sendJSON(["type": "client_prefs", "pause_on_disconnect": pauseOnDisconnect])

            if pendingAutoListen {
                pendingAutoListen = false
                if !isListening {
                    startListening()
                }
            }

        case "pong":
            lastPongDate = Date()
            if let ts = json["ts"] as? String, let sent = pingStartTimes.removeValue(forKey: ts) {
                let measured = Int(Date().timeIntervalSince(sent) * 1000.0)
                if !isSettingsSheetOpen {
                    let prevExt = isExternalNetwork
                    rttMs = measured
                    if isListening && prevExt != isExternalNetwork {
                        player.updateSettings(
                            frameMs: frameMs,
                            latencyMode: latencyMode,
                            btProfile: btProfile,
                            mixWithOthers: mixWithOthers,
                            isTunnel: isExternalNetwork
                        )
                    }
                }
            }

        case "settings_updated":
            if let c = json["codec"] as? String, let parsed = AudioCodec(rawValue: c) {
                codec = parsed
            }
            if let sr = json["sample_rate"] as? Int, sr > 0 {
                streamSampleRate = sr
            }
            if let br = json["bitrate"] as? Int {
                bitrate = br
            }
            if let fms = json["frame_ms"] as? Int {
                frameMs = fms
            }
            player.updateSettings(
                frameMs: frameMs,
                sampleRate: Double(streamSampleRate),
                latencyMode: latencyMode,
                btProfile: btProfile,
                mixWithOthers: mixWithOthers,
                isTunnel: isExternalNetwork
            )

        case "latency_mode_updated":
            if let lm = json["latency_mode"] as? String, let mode = LatencyMode(rawValue: lm) {
                latencyMode = mode
                frameMs = mode.frameMs
                player.updateSettings(
                    frameMs: frameMs,
                    latencyMode: mode,
                    btProfile: btProfile,
                    mixWithOthers: mixWithOthers,
                    isTunnel: isExternalNetwork
                )
            }

        case "volume_updated":
            if let vol = json["volume"] as? Double {
                pcVolume = Float(vol)
            }
            if let muted = json["muted"] as? Bool {
                pcMuted = muted
            }

        case "audio_source_updated":
            parseAudioSource(json["audio_source"])

        case "audio_apps":
            if let arr = json["apps"] as? [[String: Any]] {
                pcAudioApps = arr.compactMap { item in
                    guard let exe = item["exe"] as? String, !exe.isEmpty else { return nil }
                    let name = (item["name"] as? String) ?? exe
                    let pid = (item["pid"] as? Int) ?? 0
                    let active = (item["active"] as? Bool) ?? false
                    return PCAudioApp(exe: exe, name: name, pid: pid, active: active)
                }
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

    private func parseAudioSource(_ raw: Any?) {
        guard let dict = raw as? [String: Any] else { return }
        let modeStr = (dict["mode"] as? String) ?? "all"
        audioSourceMode = AudioSourceMode(rawValue: modeStr) ?? .all
        audioSourceExe = (dict["exe"] as? String) ?? ""
        audioSourceName = (dict["name"] as? String) ?? audioSourceExe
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
        let interval: TimeInterval = isInForeground ? 3.0 : 6.0
        pingTimer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.pingTick()
            }
        }
    }

    private func pingTick() {
        guard isConnected else { return }
        let now = Date()
        let timeout: TimeInterval = isInForeground ? 9.0 : 16.0
        // Detect silently half-open sockets (e.g., Wi-Fi drop or carrier NAT timeout)
        if now.timeIntervalSince(lastPongDate) > timeout {
            shouldResumeListening = isListening || shouldResumeListening
            scheduleAutoReconnect(immediate: true, reason: "서버 응답 없음")
            return
        }
        pingStartTimes = pingStartTimes.filter { now.timeIntervalSince($0.value) < 12.0 }
        sendPingNow()
    }

    private func sendPingNow() {
        guard isConnected else { return }
        let id = UUID().uuidString
        pingStartTimes[id] = Date()
        var msg: [String: Any] = ["type": "ping", "ts": id]
        if let rtt = rttMs {
            msg["rtt_ms"] = rtt
        }
        sendJSON(msg)
    }

    private func sendJSON(_ payload: [String: Any]) {
        guard let task = wsTask,
              let data = try? JSONSerialization.data(withJSONObject: payload),
              let str = String(data: data, encoding: .utf8)
        else { return }
        task.send(.string(str)) { [weak self, weak task] error in
            guard let error = error else { return }
            Task { @MainActor [weak self] in
                guard let self = self, let task = task, self.wsTask === task else { return }
                self.handleSocketFailure(error)
            }
        }
    }

    private static func resolveEndpoint(raw: String, fallbackPort: Int) -> ResolvedEndpoint? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let lower = trimmed.lowercased()

        if lower.hasPrefix("https://")
            || lower.hasPrefix("wss://")
            || (!lower.contains("://") && lower.contains(".trycloudflare.com"))
        {
            let normalized = lower.contains("://") ? trimmed : "https://\(trimmed)"
            guard var comp = URLComponents(string: normalized),
                  let h = comp.host,
                  !h.isEmpty
            else { return nil }

            comp.scheme = "wss"
            comp.path = "/ws/receiver"
            comp.query = nil
            comp.fragment = nil
            guard let wsURL = comp.url else { return nil }

            let displayHost = (comp.port != nil && comp.port != 443)
                ? "https://\(h):\(comp.port!)"
                : "https://\(h)"
            return ResolvedEndpoint(
                wsURL: wsURL,
                displayHost: displayHost,
                displayLabel: h,
                udpHost: nil,
                port: fallbackPort,
                route: .tunnel
            )
        }

        if lower.hasPrefix("http://") || lower.hasPrefix("ws://") {
            guard var comp = URLComponents(string: trimmed),
                  let h = comp.host,
                  !h.isEmpty
            else { return nil }
            let p = comp.port ?? fallbackPort
            comp.scheme = "ws"
            comp.port = p
            comp.path = "/ws/receiver"
            comp.query = nil
            comp.fragment = nil
            guard let wsURL = comp.url else { return nil }
            return ResolvedEndpoint(
                wsURL: wsURL,
                displayHost: h,
                displayLabel: "\(h):\(p)",
                udpHost: h,
                port: p,
                route: classifyHostRoute(h)
            )
        }

        let noQuery = trimmed.split(separator: "?", maxSplits: 1).first.map(String.init) ?? trimmed
        let hostPort = noQuery.split(separator: "/", maxSplits: 1).first.map(String.init) ?? noQuery

        let h: String
        let p: Int
        if hostPort.filter({ $0 == ":" }).count == 1, let idx = hostPort.lastIndex(of: ":") {
            h = String(hostPort[..<idx])
            p = Int(hostPort[hostPort.index(after: idx)...]) ?? fallbackPort
        } else {
            h = hostPort
            p = fallbackPort
        }

        guard !h.isEmpty, let wsURL = URL(string: "ws://\(h):\(p)/ws/receiver") else {
            return nil
        }

        return ResolvedEndpoint(
            wsURL: wsURL,
            displayHost: h,
            displayLabel: "\(h):\(p)",
            udpHost: h,
            port: p,
            route: classifyHostRoute(h)
        )
    }

    private static func classifyHostRoute(_ host: String) -> ConnectionRoute {
        if host.hasPrefix("192.168.") || host.hasPrefix("10.") {
            return .lan
        }
        let parts = host.split(separator: ".")
        if parts.count == 4, let a = Int(parts[0]), let b = Int(parts[1]) {
            if a == 172 && (16...31).contains(b) {
                return .lan
            }
            if a == 100 && (64...127).contains(b) {
                return .tailscale
            }
        }
        if host.lowercased().hasSuffix(".ts.net") {
            return .tailscale
        }
        return .direct
    }
}
