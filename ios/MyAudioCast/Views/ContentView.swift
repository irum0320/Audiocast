import SwiftUI

struct ContentView: View {
    @StateObject private var client = AudioCastClient()
    @StateObject private var bonjour = BonjourBrowser()

    @State private var portInput: String = "8765"
    @State private var showScanner = false

    private let bitrates = [64_000, 128_000, 192_000, 256_000, 320_000]
    private let bg = Color(red: 8/255, green: 12/255, blue: 20/255)
    private let cardBg = Color(red: 17/255, green: 24/255, blue: 39/255)
    private let cyan = Color(red: 6/255, green: 182/255, blue: 212/255)
    private let emerald = Color(red: 16/255, green: 185/255, blue: 129/255)

    var body: some View {
        ZStack {
            GameModeActivatorView()
                .frame(width: 1, height: 1)
                .allowsHitTesting(false)

            ScrollView {
                VStack(spacing: 16) {
                    headerView
                    connectionCard
                    listenHeroCard
                    if client.isListening && client.isSpatialAudioActive && client.btProfile == .a2dpGame {
                        spatialWarningCard
                    }
                    mediaControlCard
                    qualityCard
                    statsBar
                }
                .padding(16)
            }
        }
        .background(bg.ignoresSafeArea())
        .onAppear {
            portInput = String(client.port)
            bonjour.startBrowsing()
        }
        .sheet(isPresented: $showScanner) {
            QRScannerView(
                onScan: { code in
                    showScanner = false
                    client.applyQRCode(code)
                    portInput = String(client.port)
                },
                onCancel: {
                    showScanner = false
                }
            )
            .ignoresSafeArea()
        }
    }

    private var headerView: some View {
        HStack {
            VStack(alignment: .leading, spacing: 3) {
                Text("MyAudioCast")
                    .font(.title2.bold())
                    .foregroundColor(.white)
                Text(client.statusText)
                    .font(.caption)
                    .foregroundColor(client.isConnected ? emerald : .gray)
                    .lineLimit(1)
            }
            Spacer()
            Text("\(client.isUsingTunnel ? "WSS" : ((client.transport == .udp && !client.tcpFallbackActive) ? "UDP" : "TCP")) · \(client.codec == .pcm ? "PCM" : "OPUS \(client.bitrate / 1000)k")")
                .font(.caption2.bold().monospaced())
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(cyan.opacity(0.18))
                .foregroundColor(cyan)
                .clipShape(Capsule())
        }
    }

    private var connectionCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("PC 연결")
                    .font(.subheadline.weight(.semibold))
                    .foregroundColor(.gray)
                Spacer()
                Button {
                    bonjour.refresh()
                } label: {
                    Label("재검색", systemImage: "arrow.clockwise")
                        .font(.caption.weight(.semibold))
                }
                .foregroundColor(cyan)

                Button {
                    showScanner = true
                } label: {
                    Label("QR 스캔", systemImage: "qrcode.viewfinder")
                        .font(.caption.weight(.semibold))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(cyan.opacity(0.18))
                        .clipShape(Capsule())
                }
                .foregroundColor(cyan)
            }

            if !bonjour.devices.isEmpty {
                VStack(spacing: 8) {
                    ForEach(bonjour.devices) { pc in
                        Button {
                            client.connect(host: pc.host, port: pc.port, autoListen: true)
                            portInput = String(pc.port)
                        } label: {
                            HStack {
                                Image(systemName: "desktopcomputer")
                                    .foregroundColor(cyan)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(pc.name)
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundColor(.white)
                                    Text("\(pc.host):\(pc.port)")
                                        .font(.caption2.monospaced())
                                        .foregroundColor(.gray)
                                }
                                Spacer()
                                Text("연결")
                                    .font(.caption.bold())
                                    .foregroundColor(cyan)
                            }
                            .padding(10)
                            .background(Color.black.opacity(0.28))
                            .cornerRadius(10)
                        }
                    }
                }
            }

            if !client.savedLanEndpoint.isEmpty || !client.savedTailscaleEndpoint.isEmpty || !client.savedPublicUrl.isEmpty {
                HStack(spacing: 6) {
                    if !client.savedLanEndpoint.isEmpty {
                        endpointPill(title: "🏠 Wi-Fi", target: client.savedLanEndpoint)
                    }
                    if !client.savedTailscaleEndpoint.isEmpty {
                        endpointPill(title: "🔒 Tailscale", target: client.savedTailscaleEndpoint)
                    }
                    if !client.savedPublicUrl.isEmpty {
                        endpointPill(title: "🌐 외부 5G", target: client.savedPublicUrl)
                    }
                }
            }

            HStack(spacing: 8) {
                TextField("PC IP · Tailscale IP · 5G 터널 URL", text: $client.host)
                    .keyboardType(.URL)
                    .submitLabel(.go)
                    .onSubmit {
                        client.connect(host: client.host, port: Int(portInput) ?? 8765)
                    }
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .padding(10)
                    .background(Color.black.opacity(0.32))
                    .cornerRadius(10)
                    .font(.subheadline.monospaced())

                TextField("포트", text: $portInput)
                    .keyboardType(.numberPad)
                    .frame(width: 72)
                    .padding(10)
                    .background(Color.black.opacity(0.32))
                    .cornerRadius(10)
                    .font(.subheadline.monospaced())

                Button {
                    if client.isConnected {
                        client.disconnect()
                    } else {
                        client.connect(host: client.host, port: Int(portInput) ?? 8765)
                    }
                } label: {
                    Text(client.isConnected ? "해제" : "연결")
                        .font(.subheadline.bold())
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                        .background(client.isConnected ? Color.red.opacity(0.85) : cyan)
                        .foregroundColor(client.isConnected ? .white : .black)
                        .cornerRadius(10)
                }
            }
        }
        .padding(16)
        .background(cardBg)
        .cornerRadius(16)
    }

    private func endpointPill(title: String, target: String) -> some View {
        Button {
            client.connect(host: target, port: Int(portInput) ?? 8765, autoListen: true)
        } label: {
            Text(title)
                .font(.caption2.bold())
                .lineLimit(1)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 7)
                .background(Color.black.opacity(0.32))
                .foregroundColor(cyan)
                .clipShape(Capsule())
        }
    }

    private var transportStatusText: String {
        if client.isUsingTunnel { return "WSS 외부 터널 활성" }
        if client.transport == .udp {
            if client.udpActive { return "UDP 연결 활성" }
            if client.tcpFallbackActive { return "UDP 차단 → TCP 자동 전환" }
            return "UDP 핸드셰이크 중..."
        }
        return "TCP WebSocket 활성"
    }

    private var listenHeroCard: some View {
        VStack(spacing: 14) {
            Button {
                client.toggleListening()
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: client.isListening ? "stop.fill" : "play.fill")
                    Text(client.isListening ? "수신 중 (탭하여 정지)" : "PC 오디오 듣기 (백그라운드 지원)")
                        .fontWeight(.bold)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 16)
                .background(
                    LinearGradient(
                        colors: client.isListening
                            ? [Color.pink, Color.red]
                            : [cyan, emerald],
                        startPoint: .leading,
                        endPoint: .trailing
                    )
                )
                .foregroundColor(client.isListening ? .white : .black)
                .cornerRadius(14)
            }
            .disabled(!client.isConnected)
            .opacity(client.isConnected ? 1.0 : 0.5)

            HStack(spacing: 10) {
                Text("📱 폰 볼륨")
                    .font(.caption)
                    .foregroundColor(.gray)
                Slider(value: $client.localVolume, in: 0...1)
                    .tint(cyan)
                Text("\(Int(client.localVolume * 100))%")
                    .font(.caption.monospaced())
                    .frame(width: 42, alignment: .trailing)
            }
        }
        .padding(16)
        .background(cardBg)
        .cornerRadius(16)
    }

    private var spatialWarningCard: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundColor(.orange)
            VStack(alignment: .leading, spacing: 4) {
                Text("공간 음향(스테레오 공간화) 켜짐 감지")
                    .font(.caption.bold())
                    .foregroundColor(.orange)
                Text("제어센터 → 볼륨 길게 누르기 → '스테레오 공간화'를 '끔'으로 바꾸면 블루투스 지연이 약 100~130ms 줄어듭니다.")
                    .font(.caption2)
                    .foregroundColor(.white.opacity(0.85))
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.orange.opacity(0.14))
        .cornerRadius(12)
    }

    private var mediaControlCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("PC 미디어 제어 (잠금화면·에어팟 연동)")
                .font(.subheadline.weight(.semibold))
                .foregroundColor(.gray)

            VStack(alignment: .leading, spacing: 2) {
                Text(client.nowPlaying?.title.isEmpty == false ? (client.nowPlaying?.title ?? "") : "재생 중인 미디어 없음")
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                Text(client.nowPlaying?.artist.isEmpty == false ? (client.nowPlaying?.artist ?? "") : "-")
                    .font(.caption)
                    .foregroundColor(.gray)
                    .lineLimit(1)
            }

            HStack(spacing: 12) {
                mediaButton(icon: "backward.fill", action: "prev")
                mediaButton(icon: "playpause.fill", action: "play_pause", primary: true)
                mediaButton(icon: "forward.fill", action: "next")
            }

            HStack(spacing: 10) {
                Button {
                    client.togglePCMute()
                } label: {
                    Image(systemName: client.pcMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                        .frame(width: 34, height: 34)
                        .background(Color.black.opacity(0.32))
                        .cornerRadius(8)
                        .foregroundColor(.white)
                }
                Slider(
                    value: Binding(
                        get: { Double(client.pcVolume) },
                        set: { client.setPCVolume(Float($0)) }
                    ),
                    in: 0...1
                )
                .tint(cyan)
                Text("\(Int(client.pcVolume * 100))%")
                    .font(.caption.monospaced())
                    .frame(width: 42, alignment: .trailing)
            }
        }
        .padding(16)
        .background(cardBg)
        .cornerRadius(16)
    }

    private func mediaButton(icon: String, action: String, primary: Bool = false) -> some View {
        Button {
            client.sendMediaAction(action)
        } label: {
            Image(systemName: icon)
                .font(.title3)
                .frame(maxWidth: .infinity)
                .frame(height: 44)
                .background(primary ? cyan.opacity(0.22) : Color.black.opacity(0.3))
                .foregroundColor(primary ? cyan : .white)
                .cornerRadius(10)
        }
    }

    private var qualityCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("음질 & 지연 모드")
                .font(.subheadline.weight(.semibold))
                .foregroundColor(.gray)

            HStack(spacing: 8) {
                ForEach(AudioCodec.allCases) { item in
                    Button {
                        client.setCodec(item)
                    } label: {
                        Text(item.displayName)
                            .font(.caption.bold())
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 10)
                            .background(client.codec == item ? cyan.opacity(0.22) : Color.black.opacity(0.3))
                            .foregroundColor(client.codec == item ? cyan : .white)
                            .cornerRadius(10)
                    }
                }
            }

            if client.codec == .opus {
                HStack(spacing: 6) {
                    ForEach(bitrates, id: \.self) { br in
                        Button {
                            client.setBitrate(br)
                        } label: {
                            Text("\(br / 1000)k")
                                .font(.caption2.bold())
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 7)
                                .background(client.bitrate == br ? cyan : Color.black.opacity(0.3))
                                .foregroundColor(client.bitrate == br ? .black : .gray)
                                .clipShape(Capsule())
                        }
                    }
                }
            }

            HStack(spacing: 8) {
                ForEach(LatencyMode.allCases) { mode in
                    Button {
                        client.setLatencyMode(mode)
                    } label: {
                        VStack(spacing: 2) {
                            Text(mode.title)
                                .font(.caption.bold())
                            Text(mode.subtitle)
                                .font(.caption2)
                                .foregroundColor(.gray)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                        .background(client.latencyMode == mode ? cyan.opacity(0.22) : Color.black.opacity(0.3))
                        .foregroundColor(client.latencyMode == mode ? cyan : .white)
                        .cornerRadius(10)
                    }
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("전송 프로토콜")
                        .font(.caption.weight(.semibold))
                        .foregroundColor(.gray)
                    Spacer()
                    if client.isListening {
                        Text(transportStatusText)
                            .font(.caption2.monospaced())
                            .foregroundColor(client.transport == .udp && client.udpActive ? emerald : cyan)
                    }
                }
                HStack(spacing: 8) {
                    ForEach(AudioTransport.allCases) { mode in
                        Button {
                            client.setTransport(mode)
                        } label: {
                            VStack(spacing: 2) {
                                Text(mode.title)
                                    .font(.caption.bold())
                                Text(mode.subtitle)
                                    .font(.caption2)
                                    .foregroundColor(.gray)
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 8)
                            .background(client.transport == mode ? cyan.opacity(0.22) : Color.black.opacity(0.3))
                            .foregroundColor(client.transport == mode ? cyan : .white)
                            .cornerRadius(10)
                        }
                    }
                }
            }

            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("블루투스 지연 모드")
                        .font(.caption.weight(.semibold))
                        .foregroundColor(.gray)
                    Spacer()
                    if client.isBluetoothOutput {
                        Text(client.btPortLabel == "HFP" ? "HFP 초저지연 활성" : "iOS 게임모드 가속")
                            .font(.caption2.monospaced())
                            .foregroundColor(emerald)
                    }
                }
                HStack(spacing: 8) {
                    ForEach(BluetoothProfile.allCases) { prof in
                        Button {
                            client.setBluetoothProfile(prof)
                        } label: {
                            VStack(spacing: 2) {
                                Text(prof.title)
                                    .font(.caption.bold())
                                Text(prof.subtitle)
                                    .font(.caption2)
                                    .foregroundColor(.gray)
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 8)
                            .background(client.btProfile == prof ? cyan.opacity(0.22) : Color.black.opacity(0.3))
                            .foregroundColor(client.btProfile == prof ? cyan : .white)
                            .cornerRadius(10)
                        }
                    }
                }
            }

            Toggle(isOn: Binding(
                get: { client.mixWithOthers },
                set: { client.setMixWithOthers($0) }
            )) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("다른 앱 소리와 함께 재생 (Mix)")
                        .font(.caption.weight(.semibold))
                    Text("끄면 잠금화면·에어팟 미디어 제어가 활성화됩니다")
                        .font(.caption2)
                        .foregroundColor(.gray)
                }
            }
            .tint(cyan)
        }
        .padding(16)
        .background(cardBg)
        .cornerRadius(16)
    }

    private var statsBar: some View {
        HStack {
            statCell(title: "RTT", value: client.rttMs.map { "\($0)ms" } ?? "-")
            statCell(title: "Buf", value: "\(client.bufferedMs)ms")
            statCell(title: "Out", value: "\(client.outputLatencyMs)ms\(client.btPortLabel.isEmpty ? "" : " \(client.btPortLabel)")")
            statCell(title: "FEC", value: "\(client.fecCount)")
        }
        .padding(12)
        .background(cardBg)
        .cornerRadius(14)
    }

    private func statCell(title: String, value: String) -> some View {
        VStack(spacing: 2) {
            Text(title)
                .font(.caption2)
                .foregroundColor(.gray)
            Text(value)
                .font(.caption.bold().monospaced())
                .foregroundColor(.white)
        }
        .frame(maxWidth: .infinity)
    }
}
