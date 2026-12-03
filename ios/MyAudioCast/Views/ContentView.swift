import AVKit
import SwiftUI
import UIKit

private struct AudioRoutePickerView: UIViewRepresentable {
    func makeUIView(context: Context) -> AVRoutePickerView {
        let picker = AVRoutePickerView()
        picker.tintColor = UIColor(red: 0.643, green: 0.682, blue: 0.812, alpha: 1.0)
        picker.activeTintColor = UIColor(red: 0.369, green: 0.918, blue: 0.831, alpha: 1.0)
        picker.prioritizesVideoDevices = false
        return picker
    }

    func updateUIView(_ uiView: AVRoutePickerView, context: Context) {}
}

struct ContentView: View {
    @StateObject private var client = AudioCastClient()
    @StateObject private var bonjour = BonjourBrowser()
    @StateObject private var pixelFX = PixelFXManager()
    @Environment(\.scenePhase) private var scenePhase

    @State private var portInput: String = "8765"
    @State private var showScanner = false
    @State private var showSettings = false
    @State private var showConnectionSheet = false

    private var isForeground: Bool {
        scenePhase == .active
    }

    private var isStageAnimating: Bool {
        isForeground && !showSettings && !showConnectionSheet && !showScanner
    }

    private var isUrlHost: Bool {
        let lower = client.host.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return lower.contains("://") || lower.contains(".trycloudflare.com")
    }

    private var shouldActivateGameMode: Bool {
        client.isListening && client.isBluetoothOutput && client.btProfile == .a2dpGame
    }

    var body: some View {
        ZStack {
            PixelPalette.bg.ignoresSafeArea()

            GameModeActivatorView(isActive: shouldActivateGameMode)
                .frame(width: 1, height: 1)
                .allowsHitTesting(false)

            VStack(spacing: 10) {
                topBar

                // Shared fixed-height Pixel Stage (identical size in Standby & Connected — zero size jump!)
                GoblinPixelStageView(
                    isListening: client.isConnected && client.isListening,
                    isPlayingMedia: client.isConnected && (client.nowPlaying?.playing ?? false),
                    receivedKbps: client.isConnected ? client.receivedKbps : 0,
                    isForeground: isStageAnimating,
                    formatBadge: client.isConnected ? stageFormatBadge : "STANDBY",
                    sourceBadge: client.isConnected ? stageSourceBadge : "PC 대기 중",
                    celebrationTick: pixelFX.stageCelebrationTick,
                    onPreviewConnectFX: { pixelFX.celebrateConnection() },
                    onPreviewDisconnectFX: { pixelFX.triggerDisconnect() }
                )
                .frame(height: 264)

                if client.isConnected {
                    connectedBody
                } else {
                    disconnectedBody
                }
            }
            .padding(.horizontal, 12)
            .padding(.top, 6)
            .padding(.bottom, 10)

            PixelBurstOverlay(fx: pixelFX, isForeground: isForeground)
                .ignoresSafeArea()
        }
        .preferredColorScheme(.dark)
        .onAppear {
            portInput = String(client.port)
            if !client.isConnected {
                bonjour.startBrowsing()
            }
        }
        .onChange(of: scenePhase) { phase in
            let active = (phase == .active)
            client.setForeground(active)
            if !active {
                pixelFX.clearAll()
            }
            if active && !client.isConnected {
                bonjour.startBrowsing()
            } else {
                bonjour.stopBrowsing()
            }
        }
        .onChange(of: client.isConnected) { connected in
            if connected {
                bonjour.stopBrowsing()
                showConnectionSheet = false
                pixelFX.celebrateConnection()
            } else {
                pixelFX.triggerDisconnect()
                if scenePhase == .active {
                    bonjour.startBrowsing()
                }
            }
        }
        .onChange(of: client.isListening) { listening in
            if listening {
                pixelFX.celebrateConnection()
            } else if client.isConnected {
                pixelFX.triggerDisconnect()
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
        .sheet(isPresented: $showConnectionSheet) {
            connectionManagerSheet
        }
    }

    // MARK: - Top Pixel Header Bar

    private var topBar: some View {
        HStack(spacing: 8) {
            PixelFXButton(fx: pixelFX, style: .tap) {
                if client.isConnected {
                    showConnectionSheet = true
                } else {
                    bonjour.refresh()
                }
            } label: {
                HStack(spacing: 8) {
                    Rectangle()
                        .fill(statusDotColor)
                        .frame(width: 9, height: 9)
                    Text(headerStatusTitle)
                        .font(PixelFont.bold(11.5))
                        .foregroundColor(PixelPalette.text)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if client.isConnected {
                        Image(systemName: "chevron.down")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundColor(PixelPalette.textMuted)
                    }
                }
                .padding(.horizontal, 11)
                .frame(height: 36)
                .pixelBox(background: PixelPalette.panel, border: client.isConnected ? PixelPalette.mint : PixelPalette.border)
                .pixelShimmer(active: isForeground && client.isConnected)
            }

            Spacer(minLength: 6)

            PixelFXButton(fx: pixelFX, style: .tap) {
                showScanner = true
            } label: {
                Image(systemName: "qrcode.viewfinder")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundColor(PixelPalette.gold)
                    .frame(width: 36, height: 36)
                    .pixelBox(background: PixelPalette.panel, border: PixelPalette.border)
            }
            .accessibilityLabel("QR 스캔")

            PixelFXButton(fx: pixelFX, style: .tap) {
                showSettings = true
            } label: {
                Image(systemName: "slider.horizontal.3")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundColor(PixelPalette.mint)
                    .frame(width: 36, height: 36)
                    .pixelBox(background: PixelPalette.panel, border: PixelPalette.border)
            }
            .accessibilityLabel("오디오 설정")
        }
    }

    private var statusDotColor: Color {
        if client.isConnected { return PixelPalette.mint }
        if client.isConnecting || client.isReconnecting { return PixelPalette.gold }
        return PixelPalette.textDim
    }

    private var headerStatusTitle: String {
        if client.isConnected {
            let shortHost = client.host
                .replacingOccurrences(of: "https://", with: "")
                .replacingOccurrences(of: "http://", with: "")
            return "\(client.activeRoute.label) · \(shortHost)"
        }
        if client.isReconnecting { return "재연결 중..." }
        if client.isConnecting { return "연결 중..." }
        return "AUDIOCAST · 오프라인"
    }

    // MARK: - Connected Balanced Deck (Matches Fixed-Height Pixel Stage Above!)

    private var connectedBody: some View {
        ScrollView(showsIndicators: false) {
            VStack(spacing: 10) {
                if client.isListening && client.isSpatialAudioActive && client.btProfile == .a2dpGame {
                    spatialAudioNotice
                }

                VStack(spacing: 12) {
                    HStack(spacing: 10) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(primaryTitle)
                                .font(PixelFont.bold(15))
                                .foregroundColor(PixelPalette.text)
                                .lineLimit(1)
                            Text(primarySubtitle)
                                .font(PixelFont.regular(11.5))
                                .foregroundColor(PixelPalette.textMuted)
                                .lineLimit(1)
                        }

                        Spacer(minLength: 8)

                        AudioRoutePickerView()
                            .frame(width: 34, height: 34)
                    }

                    // Transport + Listen ON/OFF (distinct Play ▶ vs Pause ⏸ icon & color!)
                    HStack(spacing: 8) {
                        pixelTransportButton(icon: "backward.fill", action: "prev")
                        pixelPlayPauseButton
                        pixelTransportButton(icon: "forward.fill", action: "next")

                        PixelFXButton(fx: pixelFX, style: .major) {
                            client.toggleListening()
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: client.isListening ? "stop.fill" : "play.fill")
                                    .font(.system(size: 13, weight: .bold))
                                Text(client.isListening ? "수신 중지" : "듣기 시작")
                                    .font(PixelFont.bold(12.5))
                                    .lineLimit(1)
                            }
                            .foregroundColor(client.isListening ? PixelPalette.coral : PixelPalette.mint)
                            .frame(maxWidth: .infinity)
                            .frame(height: 44)
                            .pixelBox(
                                background: client.isListening ? PixelPalette.coralBg : PixelPalette.mintBg,
                                border: client.isListening ? PixelPalette.coral : PixelPalette.mint
                            )
                            .pixelShimmer(active: isForeground)
                        }
                    }

                    // Single Clean PC Volume Bar
                    HStack(spacing: 10) {
                        PixelFXButton(fx: pixelFX, style: .tap) {
                            client.togglePCMute()
                        } label: {
                            Image(systemName: client.pcMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundColor(client.pcMuted ? PixelPalette.coral : PixelPalette.gold)
                                .frame(width: 32, height: 30)
                                .pixelBox(
                                    background: client.pcMuted ? PixelPalette.coralBg : PixelPalette.panelAlt,
                                    border: client.pcMuted ? PixelPalette.coral : PixelPalette.border
                                )
                        }
                        .accessibilityLabel("PC 음소거")

                        Slider(
                            value: Binding(
                                get: { Double(client.pcVolume) },
                                set: { client.setPCVolume(Float($0)) }
                            ),
                            in: 0...1
                        )
                        .tint(PixelPalette.gold)

                        Text("\(Int(client.pcVolume * 100))%")
                            .font(PixelFont.bold(11))
                            .foregroundColor(PixelPalette.textMuted)
                            .frame(width: 40, alignment: .trailing)
                    }
                }
                .padding(12)
                .pixelBox()

                pixelCodecBar

                pixelLatencyBar

                pixelTelemetryFooter
            }
            .padding(.bottom, 8)
        }
    }

    // MARK: - Disconnected Layout

    private var disconnectedBody: some View {
        ScrollView(showsIndicators: false) {
            VStack(spacing: 10) {
                PixelFXButton(fx: pixelFX, style: .major) {
                    showScanner = true
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: "qrcode.viewfinder")
                            .font(.system(size: 17, weight: .bold))
                        Text("PC 대시보드 QR 스캔으로 바로 연결")
                            .font(PixelFont.bold(13.5))
                    }
                    .foregroundColor(PixelPalette.mint)
                    .frame(maxWidth: .infinity)
                    .frame(height: 48)
                    .pixelBox(background: PixelPalette.mintBg, border: PixelPalette.mint)
                    .pixelShimmer(active: isForeground)
                }

                connectionControlsCard(closeSheetOnConnect: false)

                pixelLatencyBar
            }
            .padding(.bottom, 10)
        }
    }

    // MARK: - Connection Controls Card

    private func connectionControlsCard(closeSheetOnConnect: Bool) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("PC 연결 경로")
                    .font(PixelFont.bold(12))
                    .foregroundColor(PixelPalette.textMuted)
                Spacer()
                PixelFXButton(fx: pixelFX, style: .tap) {
                    bonjour.refresh()
                } label: {
                    Label("주변 검색", systemImage: "arrow.clockwise")
                        .font(PixelFont.bold(11))
                        .foregroundColor(PixelPalette.gold)
                }
            }

            if !bonjour.devices.isEmpty {
                VStack(spacing: 6) {
                    ForEach(bonjour.devices) { pc in
                        PixelFXButton(fx: pixelFX, style: .major) {
                            client.connect(host: pc.host, port: pc.port, autoListen: true)
                            portInput = String(pc.port)
                            if closeSheetOnConnect { showConnectionSheet = false }
                        } label: {
                            HStack(spacing: 10) {
                                Image(systemName: "desktopcomputer")
                                    .foregroundColor(PixelPalette.mint)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(pc.name)
                                        .font(PixelFont.bold(12.5))
                                        .foregroundColor(PixelPalette.text)
                                    Text("\(pc.host):\(pc.port)")
                                        .font(PixelFont.regular(10.5))
                                        .foregroundColor(PixelPalette.textMuted)
                                }
                                Spacer()
                                Text("연결")
                                    .font(PixelFont.bold(11))
                                    .foregroundColor(PixelPalette.mint)
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 9)
                            .pixelBox(background: PixelPalette.well, border: PixelPalette.border)
                        }
                    }
                }
            }

            if hasSavedRoutes {
                HStack(spacing: 8) {
                    if !client.savedLanEndpoint.isEmpty {
                        quickRouteButton(
                            title: "Wi-Fi",
                            symbol: "wifi",
                            target: client.savedLanEndpoint,
                            isSelected: client.isConnected && client.activeRoute == .lan,
                            closeSheet: closeSheetOnConnect
                        )
                    }
                    if !client.savedTailscaleEndpoint.isEmpty {
                        quickRouteButton(
                            title: "Tailscale",
                            symbol: "lock.shield",
                            target: client.savedTailscaleEndpoint,
                            isSelected: client.isConnected && client.activeRoute == .tailscale,
                            closeSheet: closeSheetOnConnect
                        )
                    }
                    if !client.savedPublicUrl.isEmpty {
                        quickRouteButton(
                            title: "외부망",
                            symbol: "globe",
                            target: client.savedPublicUrl,
                            isSelected: client.isConnected && client.activeRoute == .tunnel,
                            closeSheet: closeSheetOnConnect
                        )
                    }
                }
            }

            HStack(spacing: 8) {
                TextField("IP 또는 외부망 터널 주소", text: $client.host)
                    .keyboardType(.URL)
                    .submitLabel(.go)
                    .onSubmit {
                        client.connect(host: client.host, port: Int(portInput) ?? 8765, autoListen: true)
                        if closeSheetOnConnect { showConnectionSheet = false }
                    }
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .font(PixelFont.regular(12))
                    .foregroundColor(PixelPalette.text)
                    .padding(.horizontal, 10)
                    .frame(height: 40)
                    .background(PixelPalette.well)
                    .overlay(Rectangle().strokeBorder(PixelPalette.border, lineWidth: 2))

                if !isUrlHost {
                    TextField("포트", text: $portInput)
                        .keyboardType(.numberPad)
                        .font(PixelFont.regular(12))
                        .foregroundColor(PixelPalette.text)
                        .multilineTextAlignment(.center)
                        .frame(width: 62, height: 40)
                        .background(PixelPalette.well)
                        .overlay(Rectangle().strokeBorder(PixelPalette.border, lineWidth: 2))
                }

                PixelFXButton(fx: pixelFX, style: .major) {
                    client.connect(host: client.host, port: Int(portInput) ?? 8765, autoListen: true)
                    if closeSheetOnConnect { showConnectionSheet = false }
                } label: {
                    Text("연결")
                        .font(PixelFont.bold(12))
                        .foregroundColor(PixelPalette.gold)
                        .padding(.horizontal, 14)
                        .frame(height: 40)
                        .pixelBox(background: PixelPalette.goldBg, border: PixelPalette.gold)
                        .pixelShimmer(active: isForeground)
                }
            }
        }
        .padding(14)
        .pixelBox()
    }

    // MARK: - Connection Sheet

    private var connectionManagerSheet: some View {
        NavigationStack {
            ZStack {
                PixelPalette.bg.ignoresSafeArea()
                ScrollView {
                    VStack(spacing: 14) {
                        connectionControlsCard(closeSheetOnConnect: true)

                        if client.isConnected {
                            Button {
                                client.disconnect()
                                showConnectionSheet = false
                            } label: {
                                Text("현재 PC 연결 해제")
                                    .font(PixelFont.bold(13))
                                    .foregroundColor(PixelPalette.coral)
                                    .frame(maxWidth: .infinity)
                                    .frame(height: 44)
                                    .pixelBox(background: PixelPalette.coralBg, border: PixelPalette.coral)
                            }
                            .buttonStyle(PixelBounceButtonStyle())
                        }
                    }
                    .padding(16)
                }
            }
            .navigationTitle("PC 연결 관리")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("닫기") { showConnectionSheet = false }
                }
            }
        }
        .preferredColorScheme(.dark)
    }

    // MARK: - Subcomponents

    private var pixelPlayPauseButton: some View {
        let isPlaying = client.nowPlaying?.playing ?? false
        return PixelFXButton(fx: pixelFX, style: .major) {
            client.sendMediaAction("play_pause")
        } label: {
            Image(systemName: isPlaying ? "pause.fill" : "play.fill")
                .font(.system(size: 16, weight: .bold))
                .foregroundColor(isPlaying ? PixelPalette.mint : PixelPalette.gold)
                .frame(width: 52, height: 44)
                .pixelBox(
                    background: isPlaying ? PixelPalette.mintBg : PixelPalette.goldBg,
                    border: isPlaying ? PixelPalette.mint : PixelPalette.gold
                )
                .pixelShimmer(active: isForeground)
        }
        .accessibilityLabel(isPlaying ? "PC 미디어 일시정지" : "PC 미디어 재생")
    }

    private func pixelTransportButton(icon: String, action: String, prominent: Bool = false) -> some View {
        PixelFXButton(fx: pixelFX, style: prominent ? .major : .tap) {
            client.sendMediaAction(action)
        } label: {
            Image(systemName: icon)
                .font(.system(size: prominent ? 16 : 14, weight: .bold))
                .foregroundColor(prominent ? PixelPalette.gold : PixelPalette.text)
                .frame(width: prominent ? 52 : 44, height: 44)
                .pixelBox(
                    background: prominent ? PixelPalette.goldBg : PixelPalette.panelAlt,
                    border: prominent ? PixelPalette.gold : PixelPalette.border
                )
                .pixelShimmer(active: isForeground && prominent)
        }
    }

    private var pixelCodecBar: some View {
        let bitrates = [64_000, 128_000, 192_000, 256_000, 320_000]
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                ForEach(AudioCodec.allCases) { item in
                    let isSelected = client.codec == item
                    PixelFXButton(fx: pixelFX, style: .tap) {
                        client.setCodec(item)
                    } label: {
                        Text(item.displayName)
                            .font(PixelFont.bold(11))
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                            .foregroundColor(isSelected ? PixelPalette.mint : PixelPalette.textMuted)
                            .frame(maxWidth: .infinity)
                            .frame(height: 32)
                            .background(isSelected ? PixelPalette.mintBg : PixelPalette.well)
                            .overlay(
                                Rectangle()
                                    .strokeBorder(isSelected ? PixelPalette.mint : PixelPalette.border, lineWidth: 1.5)
                            )
                            .pixelShimmer(active: isForeground && isSelected)
                    }
                }
            }

            if client.codec == .opus {
                HStack(spacing: 5) {
                    ForEach(bitrates, id: \.self) { br in
                        let isSel = client.bitrate == br
                        PixelFXButton(fx: pixelFX, style: .tap) {
                            client.setBitrate(br)
                        } label: {
                            Text("\(br / 1000)k")
                                .font(PixelFont.bold(10.5))
                                .foregroundColor(isSel ? PixelPalette.gold : PixelPalette.textDim)
                                .frame(maxWidth: .infinity)
                                .frame(height: 26)
                                .background(isSel ? PixelPalette.goldBg : PixelPalette.well)
                                .overlay(
                                    Rectangle()
                                        .strokeBorder(isSel ? PixelPalette.gold : PixelPalette.border, lineWidth: 1.5)
                                )
                        }
                    }
                }
            }
        }
        .padding(11)
        .pixelBox()
    }

    private var pixelTelemetryFooter: some View {
        PixelFXButton(fx: pixelFX, style: .tap) {
            showSettings = true
        } label: {
            HStack(spacing: 6) {
                telemetryCell(label: "RTT", value: client.isListening ? (client.rttMs.map { "\($0)ms" } ?? "-") : "-", tint: PixelPalette.mint)
                telemetryCell(label: "BUF", value: client.isListening ? "\(client.bufferedMs)ms" : "-", tint: PixelPalette.cyan)
                telemetryCell(label: "RATE", value: client.isListening ? "\(client.receivedKbps)k" : "0k", tint: PixelPalette.gold)
                telemetryCell(label: "MODE", value: activeTransportBadge, tint: PixelPalette.lavender)
            }
            .padding(8)
            .pixelBox(background: PixelPalette.well, border: PixelPalette.border)
        }
    }

    private func telemetryCell(label: String, value: String, tint: Color) -> some View {
        VStack(spacing: 2) {
            Text(label)
                .font(PixelFont.bold(9))
                .foregroundColor(PixelPalette.textDim)
            Text(value)
                .font(PixelFont.bold(11.5))
                .foregroundColor(tint)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity)
    }

    private var pixelLatencyBar: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                ForEach(LatencyMode.allCases) { mode in
                    let isSelected = client.latencyMode == mode
                    PixelFXButton(fx: pixelFX, style: .tap) {
                        client.setLatencyMode(mode)
                    } label: {
                        Text(mode.title)
                            .font(PixelFont.bold(11.5))
                            .foregroundColor(isSelected ? PixelPalette.gold : PixelPalette.textMuted)
                            .frame(maxWidth: .infinity)
                            .frame(height: 34)
                            .background(isSelected ? PixelPalette.goldBg : PixelPalette.well)
                            .overlay(
                                Rectangle()
                                    .strokeBorder(isSelected ? PixelPalette.gold : PixelPalette.border, lineWidth: 1.5)
                            )
                            .pixelShimmer(active: isForeground && isSelected)
                    }
                }
            }

            Text(client.latencyMode.subtitle)
                .font(PixelFont.regular(10.5))
                .foregroundColor(PixelPalette.textDim)
                .lineLimit(1)
        }
        .padding(11)
        .pixelBox()
    }

    private var spatialAudioNotice: some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.caption)
                .foregroundColor(PixelPalette.gold)
            Text("제어센터에서 공간 음향을 끄면 블루투스 지연이 ~100ms 줄어듭니다.")
                .font(PixelFont.regular(10.5))
                .foregroundColor(PixelPalette.text)
                .lineLimit(2)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .pixelBox(background: PixelPalette.goldBg, border: PixelPalette.gold)
    }

    private func quickRouteButton(title: String, symbol: String, target: String, isSelected: Bool, closeSheet: Bool) -> some View {
        PixelFXButton(fx: pixelFX, style: .major) {
            client.connect(host: target, port: Int(portInput) ?? 8765, autoListen: true)
            if closeSheet { showConnectionSheet = false }
        } label: {
            Label(title, systemImage: symbol)
                .font(PixelFont.bold(11.5))
                .lineLimit(1)
                .foregroundColor(isSelected ? PixelPalette.mint : PixelPalette.text)
                .frame(maxWidth: .infinity)
                .frame(height: 36)
                .pixelBox(
                    background: isSelected ? PixelPalette.mintBg : PixelPalette.panelAlt,
                    border: isSelected ? PixelPalette.mint : PixelPalette.border
                )
                .pixelShimmer(active: isForeground && isSelected)
        }
    }

    // MARK: - Computed Labels

    private var hasSavedRoutes: Bool {
        !client.savedLanEndpoint.isEmpty
            || !client.savedTailscaleEndpoint.isEmpty
            || !client.savedPublicUrl.isEmpty
    }

    private var stageFormatBadge: String {
        let srKhz = client.streamSampleRate % 1000 == 0
            ? "\(client.streamSampleRate / 1000)kHz"
            : String(format: "%.1fkHz", Double(client.streamSampleRate) / 1000.0)
        switch client.codec {
        case .opus:
            return "OPUS \(client.bitrate / 1000)K"
        case .pcm:
            return "16-BIT · \(srKhz)"
        case .pcm24:
            return "24-BIT · \(srKhz)"
        }
    }

    private var stageSourceBadge: String {
        guard client.audioSourceMode != .all, !client.audioSourceName.isEmpty else {
            return "PC 전체"
        }
        return client.audioSourceMode == .include
            ? "\(client.audioSourceName)만"
            : "\(client.audioSourceName) 제외"
    }

    private var primaryTitle: String {
        if let title = client.nowPlaying?.title, !title.isEmpty {
            return title
        }
        return client.isListening ? "PC 오디오 수신 중" : "PC와 연결됨"
    }

    private var primarySubtitle: String {
        if let artist = client.nowPlaying?.artist, !artist.isEmpty {
            return artist
        }
        if !client.routeName.isEmpty {
            return "\(client.routeName) · 캐릭터를 탭해보세요"
        }
        return "캐릭터를 탭해보세요"
    }

    private var activeTransportBadge: String {
        if client.isUsingTunnel { return "WSS" }
        if client.transport == .udp {
            if client.udpActive { return "UDP" }
            if client.tcpFallbackActive { return "TCP" }
            return "UDP..."
        }
        return "TCP"
    }
}
