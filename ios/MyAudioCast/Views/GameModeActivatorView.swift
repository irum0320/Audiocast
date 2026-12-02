import GameController
import Metal
import MetalKit
import SwiftUI
import UIKit

/// Minimal 1x1 Metal surface + GCController hook so iOS 18+ activates system Game Mode
/// (doubling Bluetooth polling rate and unlocking AirPods low-latency wireless audio).
struct GameModeActivatorView: UIViewRepresentable {
    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeUIView(context: Context) -> MTKView {
        GCController.startWirelessControllerDiscovery(completionHandler: nil)

        let device = MTLCreateSystemDefaultDevice()
        let mtkView = MTKView(frame: CGRect(x: 0, y: 0, width: 1, height: 1), device: device)
        mtkView.isOpaque = false
        mtkView.backgroundColor = .clear
        mtkView.clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        mtkView.preferredFramesPerSecond = 30
        mtkView.enableSetNeedsDisplay = false
        mtkView.isPaused = (device == nil)
        mtkView.isUserInteractionEnabled = false
        mtkView.alpha = 0.01

        context.coordinator.configure(device: device, view: mtkView)
        mtkView.delegate = context.coordinator
        return mtkView
    }

    func updateUIView(_ uiView: MTKView, context: Context) {}

    final class Coordinator: NSObject, MTKViewDelegate {
        private var commandQueue: MTLCommandQueue?
        private weak var mtkView: MTKView?
        private var activeObserver: NSObjectProtocol?
        private var resignObserver: NSObjectProtocol?

        override init() {
            super.init()
            let nc = NotificationCenter.default
            activeObserver = nc.addObserver(
                forName: UIApplication.didBecomeActiveNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                guard let self = self, self.commandQueue != nil else { return }
                self.mtkView?.isPaused = false
            }
            resignObserver = nc.addObserver(
                forName: UIApplication.willResignActiveNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                self?.mtkView?.isPaused = true
            }
        }

        deinit {
            if let obs = activeObserver {
                NotificationCenter.default.removeObserver(obs)
            }
            if let obs = resignObserver {
                NotificationCenter.default.removeObserver(obs)
            }
        }

        func configure(device: MTLDevice?, view: MTKView) {
            self.mtkView = view
            self.commandQueue = device?.makeCommandQueue()
        }

        func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

        func draw(in view: MTKView) {
            guard let queue = commandQueue,
                  let descriptor = view.currentRenderPassDescriptor,
                  let drawable = view.currentDrawable,
                  let buffer = queue.makeCommandBuffer(),
                  let encoder = buffer.makeRenderCommandEncoder(descriptor: descriptor)
            else {
                return
            }
            encoder.endEncoding()
            buffer.present(drawable)
            buffer.commit()
        }
    }
}
