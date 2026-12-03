import Foundation

enum AudioCodec: String, CaseIterable, Identifiable, Sendable {
    case opus
    case pcm
    case pcm24

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .opus: return "Opus"
        case .pcm: return "PCM 16-bit"
        case .pcm24: return "Hi-Res 24-bit"
        }
    }

    var detailName: String {
        switch self {
        case .opus: return "Opus (저지연 · 패킷 복구)"
        case .pcm: return "PCM 16-bit 무손실 (48kHz)"
        case .pcm24: return "Hi-Res 24-bit 무손실 (USB DAC · 최대 192kHz)"
        }
    }
}

enum LatencyMode: String, CaseIterable, Identifiable, Sendable {
    case game
    case auto
    case music

    var id: String { rawValue }

    var title: String {
        switch self {
        case .game: return "게임"
        case .auto: return "자동"
        case .music: return "음악"
        }
    }

    var subtitle: String {
        switch self {
        case .game: return "반응속도 최우선 (5ms 프레임 · 같은 Wi-Fi 권장)"
        case .auto: return "영상·일상 균형 (10ms 프레임 · 기본 추천)"
        case .music: return "끊김 방지 최우선 (20ms 프레임 · 외부망 권장)"
        }
    }

    var frameMs: Int {
        switch self {
        case .game: return 5
        case .auto: return 10
        case .music: return 20
        }
    }

    var preferredIOBufferDuration: TimeInterval {
        switch self {
        case .game: return 0.0029
        case .auto: return 0.005
        case .music: return 0.010
        }
    }

    var targetBufferMs: Int {
        switch self {
        case .game: return 10
        case .auto: return 22
        case .music: return 70
        }
    }

    var maxBufferMs: Int {
        switch self {
        case .game: return 28
        case .auto: return 55
        case .music: return 140
        }
    }

    var externalTargetBufferMs: Int {
        switch self {
        case .game: return 35
        case .auto: return 80
        case .music: return 220
        }
    }

    var externalMaxBufferMs: Int {
        switch self {
        case .game: return 100
        case .auto: return 220
        case .music: return 520
        }
    }
}

enum BluetoothProfile: String, CaseIterable, Identifiable, Sendable {
    case a2dpGame
    case lowLatencyHFP

    var id: String { rawValue }

    var title: String {
        switch self {
        case .a2dpGame: return "고음질 (게임모드)"
        case .lowLatencyHFP: return "초저지연 (HFP)"
        }
    }

    var subtitle: String {
        switch self {
        case .a2dpGame: return "스테레오 원음 유지 · 에어팟 iOS 게임모드 가속"
        case .lowLatencyHFP: return "약 70ms 지연 · 통화용 모노 음질로 전환"
        }
    }
}

enum AudioTransport: String, CaseIterable, Identifiable, Sendable {
    case udp
    case tcp

    var id: String { rawValue }

    var title: String {
        switch self {
        case .udp: return "UDP (저지연)"
        case .tcp: return "TCP (안정)"
        }
    }

    var subtitle: String {
        switch self {
        case .udp: return "재전송 없는 실시간 전송 · 차단 시 TCP 자동 전환"
        case .tcp: return "방화벽·외부망에서도 안정적인 WebSocket 전송"
        }
    }
}

enum ConnectionRoute: String, Sendable {
    case lan
    case tailscale
    case tunnel
    case direct

    var label: String {
        switch self {
        case .lan: return "Wi-Fi"
        case .tailscale: return "Tailscale"
        case .tunnel: return "외부망"
        case .direct: return "직접 연결"
        }
    }

    var symbolName: String {
        switch self {
        case .lan: return "wifi"
        case .tailscale: return "lock.shield"
        case .tunnel: return "globe"
        case .direct: return "network"
        }
    }
}

enum AudioSourceMode: String, CaseIterable, Identifiable, Sendable {
    case all
    case include
    case exclude

    var id: String { rawValue }

    var title: String {
        switch self {
        case .all: return "PC 전체"
        case .include: return "특정 앱만"
        case .exclude: return "특정 앱 제외"
        }
    }
}

struct PCAudioApp: Identifiable, Hashable, Sendable {
    var id: String { exe }
    let exe: String
    let name: String
    let pid: Int
    let active: Bool
}

struct NowPlayingInfo: Codable, Equatable, Sendable {
    let title: String
    let artist: String
    let album: String
    let playing: Bool
}

struct DiscoveredPC: Identifiable, Hashable {
    let id: String
    let name: String
    let host: String
    let port: Int
}

struct AudioPacket: Sendable {
    static let magicByte: UInt8 = 0xAC
    static let typeOpus: UInt8 = 0x01
    static let typePCM: UInt8 = 0x02
    static let typePCM24: UInt8 = 0x03
    static let headerSize = 16

    let pktType: UInt8
    let seq: UInt32
    let timestampUs: UInt64
    let sampleRate: Int?
    let payload: Data
    let fecPayload: Data?

    static func parse(_ data: Data) -> AudioPacket? {
        guard data.count >= headerSize else { return nil }
        return data.withUnsafeBytes { raw -> AudioPacket? in
            guard let base = raw.baseAddress?.assumingMemoryBound(to: UInt8.self) else {
                return nil
            }
            guard base[0] == magicByte else { return nil }
            let pktType = base[1]
            let seq = readUInt32LE(base, offset: 2)
            let timestampUs = readUInt64LE(base, offset: 6)
            let payloadLen = Int(readUInt16LE(base, offset: 14))
            let payloadEnd = headerSize + payloadLen
            guard data.count >= payloadEnd else { return nil }

            var parsedSampleRate: Int? = nil
            let payload: Data
            if pktType == typePCM24 {
                guard payloadLen >= 4 else { return nil }
                parsedSampleRate = Int(readUInt32LE(base, offset: headerSize))
                let s = data.index(data.startIndex, offsetBy: headerSize + 4)
                let e = data.index(data.startIndex, offsetBy: payloadEnd)
                payload = data[s..<e]
            } else {
                let s = data.index(data.startIndex, offsetBy: headerSize)
                let e = data.index(data.startIndex, offsetBy: payloadEnd)
                payload = data[s..<e]
            }

            var fecPayload: Data? = nil
            if pktType == typeOpus, data.count >= payloadEnd + 3 {
                let hasFec = base[payloadEnd]
                let fecLen = Int(readUInt16LE(base, offset: payloadEnd + 1))
                let fecStart = payloadEnd + 3
                if hasFec == 1, fecLen > 0, data.count >= fecStart + fecLen {
                    let fs = data.index(data.startIndex, offsetBy: fecStart)
                    let fe = data.index(data.startIndex, offsetBy: fecStart + fecLen)
                    fecPayload = data[fs..<fe]
                }
            }
            return AudioPacket(
                pktType: pktType,
                seq: seq,
                timestampUs: timestampUs,
                sampleRate: parsedSampleRate,
                payload: payload,
                fecPayload: fecPayload
            )
        }
    }

    private static func readUInt16LE(_ ptr: UnsafePointer<UInt8>, offset: Int) -> UInt16 {
        UInt16(ptr[offset]) | (UInt16(ptr[offset + 1]) << 8)
    }

    private static func readUInt32LE(_ ptr: UnsafePointer<UInt8>, offset: Int) -> UInt32 {
        UInt32(ptr[offset])
            | (UInt32(ptr[offset + 1]) << 8)
            | (UInt32(ptr[offset + 2]) << 16)
            | (UInt32(ptr[offset + 3]) << 24)
    }

    private static func readUInt64LE(_ ptr: UnsafePointer<UInt8>, offset: Int) -> UInt64 {
        var val: UInt64 = 0
        for i in 0..<8 {
            val |= UInt64(ptr[offset + i]) << (UInt64(i) * 8)
        }
        return val
    }
}
