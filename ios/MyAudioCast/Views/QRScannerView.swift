import AVFoundation
import SwiftUI
import UIKit

struct QRScannerView: UIViewControllerRepresentable {
    let onScan: (String) -> Void
    let onCancel: () -> Void

    func makeUIViewController(context: Context) -> ScannerVC {
        let vc = ScannerVC()
        vc.onScan = onScan
        vc.onCancel = onCancel
        return vc
    }

    func updateUIViewController(_ uiViewController: ScannerVC, context: Context) {}

    final class ScannerVC: UIViewController, AVCaptureMetadataOutputObjectsDelegate {
        var onScan: ((String) -> Void)?
        var onCancel: (() -> Void)?

        private let session = AVCaptureSession()
        private let sessionQueue = DispatchQueue(label: "com.myaudiocast.qr.session")
        private var previewLayer: AVCaptureVideoPreviewLayer?
        private var didEmit = false

        override func viewDidLoad() {
            super.viewDidLoad()
            view.backgroundColor = .black
            setupCancelButton()
            requestCameraAndStart()
        }

        override func viewDidLayoutSubviews() {
            super.viewDidLayoutSubviews()
            previewLayer?.frame = view.bounds
        }

        override func viewWillDisappear(_ animated: Bool) {
            super.viewWillDisappear(animated)
            sessionQueue.async { [weak self] in
                guard let self = self, self.session.isRunning else { return }
                self.session.stopRunning()
            }
        }

        private func requestCameraAndStart() {
            switch AVCaptureDevice.authorizationStatus(for: .video) {
            case .authorized:
                configureCameraSession()
            case .notDetermined:
                AVCaptureDevice.requestAccess(for: .video) { [weak self] granted in
                    DispatchQueue.main.async {
                        if granted {
                            self?.configureCameraSession()
                        } else {
                            self?.showUnavailableLabel("카메라 권한이 필요합니다.\n설정에서 카메라 접근을 허용해 주세요.")
                        }
                    }
                }
            default:
                showUnavailableLabel("카메라 권한이 거부되었습니다.\n설정에서 허용하거나 주소를 직접 입력해 주세요.")
            }
        }

        private func configureCameraSession() {
            sessionQueue.async { [weak self] in
                guard let self = self else { return }
                self.session.beginConfiguration()
                guard let device = AVCaptureDevice.default(for: .video),
                      let input = try? AVCaptureDeviceInput(device: device),
                      self.session.canAddInput(input)
                else {
                    self.session.commitConfiguration()
                    DispatchQueue.main.async {
                        self.showUnavailableLabel("카메라를 사용할 수 없습니다.\n주소를 직접 입력해 주세요.")
                    }
                    return
                }
                self.session.addInput(input)

                let output = AVCaptureMetadataOutput()
                guard self.session.canAddOutput(output) else {
                    self.session.commitConfiguration()
                    DispatchQueue.main.async {
                        self.showUnavailableLabel("QR 인식을 초기화할 수 없습니다.")
                    }
                    return
                }
                self.session.addOutput(output)
                output.setMetadataObjectsDelegate(self, queue: DispatchQueue.main)
                output.metadataObjectTypes = [.qr]
                self.session.commitConfiguration()

                DispatchQueue.main.async {
                    let layer = AVCaptureVideoPreviewLayer(session: self.session)
                    layer.videoGravity = .resizeAspectFill
                    layer.frame = self.view.bounds
                    self.view.layer.insertSublayer(layer, at: 0)
                    self.previewLayer = layer
                }

                self.session.startRunning()
            }
        }

        private func setupCancelButton() {
            let btn = UIButton(type: .system)
            btn.setTitle("닫기", for: .normal)
            btn.titleLabel?.font = .systemFont(ofSize: 15, weight: .semibold)
            btn.tintColor = .white
            btn.backgroundColor = UIColor.black.withAlphaComponent(0.55)
            btn.layer.cornerRadius = 18
            btn.translatesAutoresizingMaskIntoConstraints = false
            btn.addTarget(self, action: #selector(cancelTapped), for: .touchUpInside)
            view.addSubview(btn)

            NSLayoutConstraint.activate([
                btn.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 14),
                btn.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -16),
                btn.widthAnchor.constraint(equalToConstant: 68),
                btn.heightAnchor.constraint(equalToConstant: 36),
            ])
        }

        private func showUnavailableLabel(_ text: String) {
            let lbl = UILabel()
            lbl.text = text
            lbl.textColor = .secondaryLabel
            lbl.font = .systemFont(ofSize: 15)
            lbl.numberOfLines = 0
            lbl.textAlignment = .center
            lbl.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(lbl)
            NSLayoutConstraint.activate([
                lbl.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 32),
                lbl.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -32),
                lbl.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            ])
        }

        @objc private func cancelTapped() {
            onCancel?()
        }

        func metadataOutput(
            _ output: AVCaptureMetadataOutput,
            didOutput metadataObjects: [AVMetadataObject],
            from connection: AVCaptureConnection
        ) {
            guard !didEmit,
                  let obj = metadataObjects.first as? AVMetadataMachineReadableCodeObject,
                  let value = obj.stringValue
            else { return }
            didEmit = true
            sessionQueue.async { [weak self] in
                self?.session.stopRunning()
            }
            onScan?(value)
        }
    }
}
