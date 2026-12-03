import AVKit
import SwiftUI
import UIKit

private struct AudioRoutePickerView: UIViewRepresentable {
    func makeUIView(context: Context) -> AVRoutePickerView {
        let picker = AVRoutePickerView()
        picker.tintColor = .secondaryLabel
        picker.activeTintColor = .systemBlue
        picker.prioritizesVideoDevices = false
        return picker
    }

    func updateUIView(_ uiView: AVRoutePickerView, context: Context) {}
}

struct ContentView: View {
    @StateObject private var client = AudioCastClient()
    @StateObject private var bonjour = BonjourBrowser()
    @Environment(\.scenePhase) private var scenePhase

    @State private var portInput: String = "8765"
    @State private var showScanner = false
    @State private var showSettings = false
    @State private var showConnectionEditor = false

    private var surfaceBg: Color { Color(uiColor: .systemGroupedBackground) }
    private var cardBg: Color { Color(uiColor: .secondarySystemGroupedBackground) }
    private var subtleFill: Color { Color(uiColor: .tertiarySystemFill) }

    private var isUrlHost: Bool {
        let lower = client.host.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return lower.contains("://") || lower.contains(".trycloudflare.com")
    }

    private var shouldActivateGameMode: Bool {
        client.isListening && client.isBluetoothOutput && client.btProfile == .a2dpGame
    }

    var body: some View {
        NavigationStack {
            ZStack {
                GameModeActivatorView(isActive: shouldActivateGameMode)
                    .frame(width: 1, height: 1)
                    .allowsHitTesting(false)

                ScrollView {
                    VStack(spacing: 16) {
                        playbackCard

                        if client.isListening && client.isSpatialAudioActive && client.btProfile == .a2dpGame {
                            spatialAudioNotice
                        }

                        latencySection
                        connectionSection

                        if client.isListening {
                            telemetryFooter
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 12)
                    .padding(.bottom, 28)
                }
                .background(surfaceBg.ignoresSafeArea())
            }
            .navigationTitle("AudioCast")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItemGroup(placement: .navigationBarTrailing) {
                    Button {
                        showScanner = true
                    } label: {
                        Image(systemName: "qrcode.viewfinder")
                    }
                    .accessibilityLabel("QR 스캔")

                    Button {
                        showSettings = true
                    } label: {
                        Image(systemName: "slider.horizontal.3")
                    }
                    .accessibilityLabel("오디오 설정")
                }
            }
        }
        .onAppear {
            portInput = String(client.port)
            if !client.isConnected {
                bonjour.startBrowsing()
            }
        }
        .onChange(of: scenePhase) { phase in
            let active = (phase == .active)
            client.setForeground(active)
            if active && !client.isConnected {
                bonjour.startBrowsing()
            } else {
                bonjour.stopBrowsing()
            }
        }
        .onChange(of: client.isConnected) { connected in
            if connected {
                bonjour.stopBrowsing()
            } else if scenePhase == .active {
                bonjour.startBrowsing()
            }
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
        .sheet(isPresented: $showSettings) {
            SettingsSheetView(client: client)
        }
    }

    // MARK: - Top Status Indicator

    private var statusPill: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(statusDotColor)
                .frame(width: 8, height: 8)
            Text(shortStatusLabel)
                .font(.caption.weight(.medium))
                .foregroundColor(.secondary)
                .lineLimit(1)
        }
    }

    private var statusDotColor: Color {
        if client.isConnected { return .green }
        if client.isConnecting || client.isReconnecting { return .orange }
        return Color(uiColor: .tertiaryLabel)
    }

    private var shortStatusLabel: String {
        if client.isConnected { return client.activeRoute.label }
        if client.isReconnecting { return "재연결 중" }
        if client.isConnecting { return "연결 중" }
        return "오프라인"
    }

    // MARK: - Main Playback Card

    private var playbackCard: some View {
        VStack(spacing: 18) {
            HStack(spacing: 14) {
                ZStack {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(client.isListening ? Color.accentColor.opacity(0.14) : subtleFill)
                        .frame(width: 52, height: 52)
                    Image(systemName: client.isListening ? "waveform" : "hifispeaker.fill")
                        .font(.system(size: 22, weight: .medium))
                        .foregroundColor(client.isListening ? .accentColor : .secondary)
                }

                VStack(alignment: .leading, spacing: 3) {
                    Text(primaryTitle)
                        .font(.headline)
                        .foregroundColor(.primary)
                        .lineLimit(1)
                    Text(primarySubtitle)
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                }

                Spacer(minLength: 8)

                AudioRoutePickerView()
                    .frame(width: 34, height: 34)
            }

            Button {
                if client.isConnected {
                    client.toggleListening()
                } else {
                    client.connect(host: client.host, port: Int(portInput) ?? 8765, autoListen: true)
                }
            } label: {
                HStack(spacing: 8) {
                    if client.isConnecting || client.isReconnecting {
                        ProgressView()
                            .tint(.white)
                            .scaleEffect(0.85)
                    } else {
                        Image(systemName: client.isListening ? "stop.fill" : "play.fill")
                            .font(.subheadline.weight(.semibold))
                    }
                    Text(primaryButtonTitle)
                        .font(.body.weight(.semibold))
                }
                .frame(maxWidth: .infinity)
                .frame(height: 48)
                .background(primaryButtonColor)
                .foregroundColor(.white)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
            .disabled(!client.isConnected && client.host.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

            if client.isConnected {
                HStack(spacing: 0) {
                    mediaControlButton(icon: "backward.fill", action: "prev")
                    mediaControlButton(icon: "playpause.fill", action: "play_pause", prominent: true)
                    mediaControlButton(icon: "forward.fill", action: "next")
                }
                .padding(.vertical, 2)

                Divider()

                VStack(spacing: 12) {
                    HStack(spacing: 10) {
                        Button {
                            client.togglePCMute()
                        } label: {
                            Image(systemName: client.pcMuted ? "speaker.slash.fill" : "desktopcomputer")
                                .font(.subheadline)
                                .foregroundColor(client.pcMuted ? .red : .secondary)
                                .frame(width: 24)
                        }
                        .accessibilityLabel("PC 음소거")

                        Slider(
                            value: Binding(
                                get: { Double(client.pcVolume) },
                                set: { client.setPCVolume(Float($0)) }
                            ),
                            in: 0...1
                        )

                        Text("\(Int(client.pcVolume * 100))%")
                            .font(.caption.monospacedDigit())
                            .foregroundColor(.secondary)
                            .frame(width: 38, alignment: .trailing)
                    }

                    HStack(spacing: 10) {
                        Image(systemName: "iphone")
                            .font(.subheadline)
                            .foregroundColor(.secondary)
                            .frame(width: 24)

                        Slider(value: $client.localVolume, in: 0...1)

                        Text("\(Int(client.localVolume * 100))%")
                            .font(.caption.monospacedDigit())
                            .foregroundColor(.secondary)
                            .frame(width: 38, alignment: .trailing)
                    }
                }
            }
        }
        .padding(18)
        .background(cardBg)
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private var primaryTitle: String {
        if let title = client.nowPlaying?.title, !title.isEmpty {
            return title
        }
        return client.isConnected ? "PC 오디오" : "연결된 PC 없음"
    }

    private var activeSourceTag: String? {
        guard client.audioSourceMode != .all, !client.audioSourceName.isEmpty else { return nil }
        return client.audioSourceMode == .include
            ? "\(client.audioSourceName)만"
            : "\(client.audioSourceName) 제외"
    }

    private var primarySubtitle: String {
        if let artist = client.nowPlaying?.artist, !artist.isEmpty {
            if let tag = activeSourceTag {
                return "\(artist) · \(tag)"
            }
            return artist
        }
        if client.isListening {
            let srKhz = client.streamSampleRate % 1000 == 0
                ? "\(client.streamSampleRate / 1000)kHz"
                : String(format: "%.1fkHz", Double(client.streamSampleRate) / 1000.0)
            let fmtLabel = client.codec == .pcm24 ? "24-bit · \(srKhz)" : client.codec.displayName
            let suffix = activeSourceTag.map { "\(fmtLabel) · \($0)" } ?? fmtLabel
            if !client.routeName.isEmpty {
                return "\(client.routeName) · \(suffix)"
            }
            return "실시간 스트리밍 · \(suffix)"
        }
        return client.statusText
    }

    private var primaryButtonTitle: String {
        if client.isListening { return "수신 중지" }
        if client.isReconnecting { return "재연결 중..." }
        if client.isConnecting { return "연결 중..." }
        if client.isConnected { return "PC 오디오 듣기" }
        return "연결하고 듣기"
    }

    private var primaryButtonColor: Color {
        if client.isListening { return .red }
        return Color.accentColor
    }

    private func mediaControlButton(icon: String, action: String, prominent: Bool = false) -> some View {
        Button {
            client.sendMediaAction(action)
        } label: {
            Image(systemName: icon)
                .font(prominent ? .title3.weight(.semibold) : .body.weight(.medium))
                .foregroundColor(.primary)
                .frame(maxWidth: .infinity)
                .frame(height: 40)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: - Spatial Audio Contextual Notice

    private var spatialAudioNotice: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.subheadline)
                .foregroundColor(.orange)
                .padding(.top, 1)
            VStack(alignment: .leading, spacing: 2) {
                Text("스테레오 공간화 켜짐")
                    .font(.subheadline.weight(.semibold))
                    .foregroundColor(.primary)
                Text("제어센터 볼륨 길게 누르기에서 공간 음향을 끄면 블루투스 지연이 약 100ms 줄어듭니다.")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(cardBg)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    // MARK: - Latency Mode Selector

    private var latencySection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Picker("지연 모드", selection: Binding(
                get: { client.latencyMode },
                set: { client.setLatencyMode($0) }
            )) {
                ForEach(LatencyMode.allCases) { mode in
                    Text(mode.title).tag(mode)
                }
            }
            .pickerStyle(.segmented)

            Text(client.latencyMode.subtitle)
                .font(.footnote)
                .foregroundColor(.secondary)
                .padding(.horizontal, 2)
        }
        .padding(16)
        .background(cardBg)
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    // MARK: - Connection Section

    private var connectionSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                Text("PC 연결")
                    .font(.subheadline.weight(.semibold))
                    .foregroundColor(.secondary)
                statusPill
                Spacer()
                if client.isConnected {
                    Button(showConnectionEditor ? "접기" : "변경") {
                        withAnimation(.easeInOut(duration: 0.2)) {
                            showConnectionEditor.toggle()
                        }
                    }
                    .font(.subheadline)

                    Button("해제", role: .destructive) {
                        client.disconnect()
                    }
                    .font(.subheadline)
                    .padding(.leading, 8)
                } else {
                    Button {
                        bonjour.refresh()
                    } label: {
                        Label("주변 검색", systemImage: "arrow.clockwise")
                            .font(.caption.weight(.medium))
                    }
                }
            }

            if client.isConnected && !showConnectionEditor {
                HStack(spacing: 10) {
                    Image(systemName: client.activeRoute.symbolName)
                        .foregroundColor(.accentColor)
                        .frame(width: 22)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(client.host)
                            .font(.subheadline.monospaced())
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Text("\(client.activeRoute.label) · \(activeTransportBadge)")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                    Spacer()
                }
            } else {
                if !bonjour.devices.isEmpty {
                    VStack(spacing: 0) {
                        ForEach(Array(bonjour.devices.enumerated()), id: \.element.id) { idx, pc in
                            if idx > 0 {
                                Divider().padding(.leading, 34)
                            }
                            Button {
                                client.connect(host: pc.host, port: pc.port, autoListen: true)
                                portInput = String(pc.port)
                                showConnectionEditor = false
                            } label: {
                                HStack(spacing: 10) {
                                    Image(systemName: "desktopcomputer")
                                        .foregroundColor(.accentColor)
                                        .frame(width: 22)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(pc.name)
                                            .font(.subheadline.weight(.medium))
                                            .foregroundColor(.primary)
                                        Text("\(pc.host):\(pc.port)")
                                            .font(.caption.monospaced())
                                            .foregroundColor(.secondary)
                                    }
                                    Spacer()
                                    Image(systemName: "chevron.right")
                                        .font(.caption.weight(.semibold))
                                        .foregroundColor(Color(uiColor: .tertiaryLabel))
                                }
                                .padding(.vertical, 10)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 12)
                    .background(subtleFill.opacity(0.6))
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                }

                if hasSavedRoutes {
                    HStack(spacing: 8) {
                        if !client.savedLanEndpoint.isEmpty {
                            quickRouteButton(
                                title: "Wi-Fi",
                                symbol: "wifi",
                                target: client.savedLanEndpoint,
                                isSelected: client.isConnected && client.activeRoute == .lan
                            )
                        }
                        if !client.savedTailscaleEndpoint.isEmpty {
                            quickRouteButton(
                                title: "Tailscale",
                                symbol: "lock.shield",
                                target: client.savedTailscaleEndpoint,
                                isSelected: client.isConnected && client.activeRoute == .tailscale
                            )
                        }
                        if !client.savedPublicUrl.isEmpty {
                            quickRouteButton(
                                title: "외부망",
                                symbol: "globe",
                                target: client.savedPublicUrl,
                                isSelected: client.isConnected && client.activeRoute == .tunnel
                            )
                        }
                    }
                }

                HStack(spacing: 8) {
                    TextField("IP 또는 외부망 터널 주소", text: $client.host)
                        .keyboardType(.URL)
                        .submitLabel(.go)
                        .onSubmit {
                            client.connect(host: client.host, port: Int(portInput) ?? 8765)
                            showConnectionEditor = false
                        }
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .font(.subheadline.monospaced())
                        .padding(.horizontal, 12)
                        .frame(height: 40)
                        .background(subtleFill)
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))

                    if !isUrlHost {
                        TextField("포트", text: $portInput)
                            .keyboardType(.numberPad)
                            .font(.subheadline.monospaced())
                            .multilineTextAlignment(.center)
                            .frame(width: 64, height: 40)
                            .background(subtleFill)
                            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }

                    Button {
                        client.connect(host: client.host, port: Int(portInput) ?? 8765)
                        showConnectionEditor = false
                    } label: {
                        Text("연결")
                            .font(.subheadline.weight(.semibold))
                            .padding(.horizontal, 14)
                            .frame(height: 40)
                            .background(Color.accentColor)
                            .foregroundColor(.white)
                            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }
                }
            }
        }
        .padding(16)
        .background(cardBg)
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private var hasSavedRoutes: Bool {
        !client.savedLanEndpoint.isEmpty
            || !client.savedTailscaleEndpoint.isEmpty
            || !client.savedPublicUrl.isEmpty
    }

    private func quickRouteButton(title: String, symbol: String, target: String, isSelected: Bool) -> some View {
        Button {
            client.connect(host: target, port: Int(portInput) ?? 8765, autoListen: true)
            showConnectionEditor = false
        } label: {
            Label(title, systemImage: symbol)
                .font(.caption.weight(.medium))
                .lineLimit(1)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 9)
                .background(isSelected ? Color.accentColor.opacity(0.16) : subtleFill)
                .foregroundColor(isSelected ? .accentColor : .primary)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    // MARK: - Quiet Live Telemetry Footer

    private var activeTransportBadge: String {
        if client.isUsingTunnel { return "WSS" }
        if client.transport == .udp {
            if client.udpActive { return "UDP" }
            if client.tcpFallbackActive { return "TCP(자동)" }
            return "UDP 대기"
        }
        return "TCP"
    }

    private var telemetryFooter: some View {
        HStack(spacing: 10) {
            Text("RTT \(client.rttMs.map { "\($0)ms" } ?? "-")")
            Text("·")
            Text("버퍼 \(client.bufferedMs)ms")
            Text("·")
            Text("\(client.receivedKbps) kbps")
            Text("·")
            Text(activeTransportBadge)
        }
        .font(.caption2.monospacedDigit())
        .foregroundColor(.secondary)
        .frame(maxWidth: .infinity)
        .padding(.top, 2)
    }
}
