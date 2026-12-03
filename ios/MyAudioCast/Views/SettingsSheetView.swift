import SwiftUI

struct SettingsSheetView: View {
    @ObservedObject var client: AudioCastClient
    @Environment(\.dismiss) private var dismiss

    private let bitrates = [64_000, 128_000, 192_000, 256_000, 320_000]

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack(spacing: 12) {
                        Image(systemName: "iphone")
                            .foregroundColor(.secondary)
                        Slider(value: $client.localVolume, in: 0...1)
                        Text("\(Int(client.localVolume * 100))%")
                            .font(.caption.monospacedDigit())
                            .foregroundColor(.secondary)
                            .frame(width: 40, alignment: .trailing)
                    }
                } header: {
                    Text("앱 출력 볼륨")
                } footer: {
                    Text("아이폰 측면 볼륨 버튼 외에 앱 자체 출력 게인을 별도로 조절할 수 있습니다.")
                }

                if client.isConnected {
                    Section {
                        Picker("캡처 범위", selection: Binding(
                            get: { client.audioSourceMode },
                            set: { newMode in
                                if newMode == .all {
                                    client.setAudioSource(mode: .all)
                                } else {
                                    client.requestPCAudioApps()
                                    if let first = client.pcAudioApps.first(where: { $0.exe == client.audioSourceExe }) ?? client.pcAudioApps.first {
                                        client.setAudioSource(mode: newMode, exe: first.exe, name: first.name)
                                    } else {
                                        client.audioSourceMode = newMode
                                    }
                                }
                            }
                        )) {
                            ForEach(AudioSourceMode.allCases) { mode in
                                Text(mode.title).tag(mode)
                            }
                        }

                        if client.audioSourceMode != .all {
                            if client.pcAudioApps.isEmpty {
                                HStack {
                                    Text("재생 중인 PC 앱 없음")
                                        .foregroundColor(.secondary)
                                    Spacer()
                                    Button("새로고침") {
                                        client.requestPCAudioApps()
                                    }
                                }
                            } else {
                                Picker("대상 앱", selection: Binding(
                                    get: {
                                        client.audioSourceExe.isEmpty
                                            ? (client.pcAudioApps.first?.exe ?? "")
                                            : client.audioSourceExe
                                    },
                                    set: { newExe in
                                        let name = client.pcAudioApps.first(where: { $0.exe == newExe })?.name ?? newExe
                                        client.setAudioSource(mode: client.audioSourceMode, exe: newExe, name: name)
                                    }
                                )) {
                                    ForEach(client.pcAudioApps) { app in
                                        Text(app.active ? "\(app.name) (재생 중)" : app.name).tag(app.exe)
                                    }
                                }

                                Button {
                                    client.requestPCAudioApps()
                                } label: {
                                    Label("PC 앱 목록 새로고침", systemImage: "arrow.clockwise")
                                }
                            }
                        }
                    } header: {
                        Text("PC 오디오 소스")
                    } footer: {
                        Text(client.audioSourceMode == .all
                             ? "PC에서 나는 모든 소리를 전송합니다."
                             : (client.audioSourceMode == .include
                                ? "선택한 앱의 소리만 격리해 전송합니다. 카톡 알림음과 PC 음장·마스터 볼륨 간섭이 제거됩니다."
                                : "선택한 앱의 소리만 빼고 나머지 PC 소리를 전송합니다."))
                    }
                }

                Section {
                    Picker("오디오 코덱", selection: Binding(
                        get: { client.codec },
                        set: { client.setCodec($0) }
                    )) {
                        ForEach(AudioCodec.allCases) { item in
                            Text(item.detailName).tag(item)
                        }
                    }

                    if client.codec == .opus {
                        Picker("비트레이트", selection: Binding(
                            get: { client.bitrate },
                            set: { client.setBitrate($0) }
                        )) {
                            ForEach(bitrates, id: \.self) { br in
                                Text("\(br / 1000) kbps").tag(br)
                            }
                        }
                    }
                } header: {
                    Text("음질")
                } footer: {
                    Text(codecFooterText)
                }

                Section {
                    Picker("전송 프로토콜", selection: Binding(
                        get: { client.transport },
                        set: { client.setTransport($0) }
                    )) {
                        ForEach(AudioTransport.allCases) { item in
                            Text(item.title).tag(item)
                        }
                    }
                    .disabled(client.isUsingTunnel)

                    if client.isListening {
                        HStack {
                            Text("현재 전송 상태")
                            Spacer()
                            Text(activeTransportDescription)
                                .foregroundColor(.secondary)
                        }
                    }
                } header: {
                    Text("네트워크 전송")
                } footer: {
                    Text(client.isUsingTunnel
                         ? "외부망 터널 연결 시에는 WebSocket(WSS)으로 자동 전송됩니다."
                         : client.transport.subtitle)
                }

                Section {
                    Picker("블루투스 프로필", selection: Binding(
                        get: { client.btProfile },
                        set: { client.setBluetoothProfile($0) }
                    )) {
                        ForEach(BluetoothProfile.allCases) { item in
                            Text(item.title).tag(item)
                        }
                    }
                } header: {
                    Text("블루투스 지연 최적화")
                } footer: {
                    Text(client.btProfile.subtitle)
                }

                Section {
                    Toggle("자동 재연결", isOn: $client.autoReconnect)

                    Toggle("다른 앱 소리와 함께 재생", isOn: Binding(
                        get: { client.mixWithOthers },
                        set: { client.setMixWithOthers($0) }
                    ))

                    Toggle("연결 해제 시 PC 미디어 일시정지", isOn: $client.pauseOnDisconnect)
                } header: {
                    Text("동작")
                } footer: {
                    Text("다른 앱과 함께 재생을 끄면 잠금화면 및 에어팟 미디어 제어가 활성화됩니다.")
                }

                Section("저장된 PC 경로") {
                    endpointRow(title: "Wi-Fi", value: client.savedLanEndpoint)
                    endpointRow(title: "Tailscale", value: client.savedTailscaleEndpoint)
                    endpointRow(title: "외부망 터널", value: client.savedPublicUrl)
                }

                if client.isListening {
                    Section("실시간 진단") {
                        metricRow(title: "전송 포맷", value: streamFormatDescription)
                        metricRow(title: "출력 샘플레이트", value: hardwareRateDescription)
                        metricRow(title: "실시간 수신 비트레이트", value: "\(client.receivedKbps) kbps")
                        metricRow(title: "왕복 지연 (RTT)", value: client.rttMs.map { "\($0) ms" } ?? "-")
                        metricRow(title: "앱 지터 버퍼", value: "\(client.bufferedMs) ms")
                        metricRow(title: "iOS 오디오 출력 지연", value: "\(client.outputLatencyMs) ms")
                        metricRow(title: "패킷 복구 (FEC) / 끊김", value: "\(client.fecCount) / \(client.underrunCount)")
                        if !client.routeName.isEmpty {
                            metricRow(title: "출력 장치", value: client.routeName)
                        }
                    }
                }
            }
            .navigationTitle("오디오 설정")
            .navigationBarTitleDisplayMode(.inline)
            .onAppear {
                client.setSettingsSheetOpen(true)
                if client.isConnected {
                    client.requestPCAudioApps()
                }
            }
            .onDisappear {
                client.setSettingsSheetOpen(false)
            }
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("완료") {
                        dismiss()
                    }
                }
            }
        }
    }

    private var codecFooterText: String {
        switch client.codec {
        case .opus:
            return "Opus는 적은 데이터로 저지연·패킷 손실 복구(FEC)를 지원합니다."
        case .pcm:
            return client.isExternalNetwork
                ? "외부망·Tailscale 환경에서는 무손실 PCM(1.5Mbps) 대신 Opus 128~192kbps를 권장합니다."
                : "48kHz / 16-bit 스테레오 원음을 압축 없이 그대로 전송합니다."
        case .pcm24:
            return client.isExternalNetwork
                ? "Hi-Res 24-bit(최대 9.2Mbps)는 집 Wi-Fi + USB DAC 환경 전용입니다. 외부망에서는 Opus를 권장합니다."
                : "PC 사운드 장치의 원본 샘플레이트(최대 192kHz)를 24-bit 무손실로 전송합니다. USB DAC 연결 시 iOS가 네이티브 샘플레이트로 출력합니다."
        }
    }

    private func formatKhz(_ hz: Int) -> String {
        hz % 1000 == 0 ? "\(hz / 1000) kHz" : String(format: "%.1f kHz", Double(hz) / 1000.0)
    }

    private var streamFormatDescription: String {
        switch client.codec {
        case .opus: return "Opus · \(formatKhz(client.streamSampleRate))"
        case .pcm: return "16-bit PCM · \(formatKhz(client.streamSampleRate))"
        case .pcm24: return "24-bit Hi-Res · \(formatKhz(client.streamSampleRate))"
        }
    }

    private var hardwareRateDescription: String {
        let rate = formatKhz(client.hardwareSampleRate)
        return client.isUsbAudioOutput ? "\(rate) (USB DAC)" : rate
    }

    private var activeTransportDescription: String {
        if client.isUsingTunnel { return "WSS 외부 터널" }
        if client.transport == .udp {
            if client.udpActive { return "UDP 활성" }
            if client.tcpFallbackActive { return "TCP 자동 전환" }
            return "UDP 연결 중"
        }
        return "TCP WebSocket"
    }

    private func endpointRow(title: String, value: String) -> some View {
        HStack {
            Text(title)
            Spacer()
            Text(value.isEmpty ? "미등록" : value)
                .font(.footnote.monospaced())
                .foregroundColor(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
        }
    }

    private func metricRow(title: String, value: String) -> some View {
        HStack {
            Text(title)
            Spacer()
            Text(value)
                .font(.footnote.monospacedDigit())
                .foregroundColor(.secondary)
        }
    }
}
