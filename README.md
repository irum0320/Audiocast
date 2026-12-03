# MyAudioCast

Windows PC 오디오를 **가상 드라이버 없이** iPhone(및 웹 브라우저)으로 초저지연 스트리밍하는 네이티브 Rust + SwiftUI 앱입니다.

## 다운로드 (다른 PC / iPhone에서 바로 실행)

👉 **[최신 릴리스 다운로드 (GitHub Releases)](https://github.com/irum0320/Audiocast/releases/latest)**

- **Windows PC (`MyAudioCast.exe`)**: 단일 실행파일(정적 CRT 링크 · 별도 설치 및 VC++ 런타임 불필요). 실행 시 검은 콘솔창 없이 시스템 트레이에 상주하며, 트레이 우클릭 메뉴에서 **Windows 시작 시 자동 실행**을 켤 수 있습니다.
- **iPhone 앱 (`MyAudioCast-unsigned.ipa`)**: AltStore / SideStore / Sideloadly / TrollStore 등으로 설치하세요.

## 주요 기능

- **음질 & 코덱**: `Opus` (저지연 + 패킷 손실 복구 FEC) · `PCM 16-bit` (48kHz 무손실) · `Hi-Res 24-bit` (USB DAC용 최대 192kHz 원본 샘플레이트)
- **다중 경로 자동 연결**: 집 Wi-Fi · Tailscale · 외부망 터널 (`cloudflared` 설치 시 포트포워딩 없이 자동 생성)
- **iPhone 편의 기능**: 백그라운드 재생, 잠금화면·에어팟 PC 미디어 제어, PC/폰 볼륨 제어, Wi-Fi↔외부망 자동 재연결, 실시간 전송 비트레이트 표기

## 외부망 터널 사용 시 (선택)

다른 PC에서 Tailscale 없이 외부망 터널(LTE/5G·카페/회사 Wi-Fi 등)을 쓰려면 Cloudflare `cloudflared`만 한 번 설치하거나 `MyAudioCast.exe`와 같은 폴더에 `cloudflared.exe`를 두면 됩니다.

```powershell
winget install Cloudflare.cloudflared
```
