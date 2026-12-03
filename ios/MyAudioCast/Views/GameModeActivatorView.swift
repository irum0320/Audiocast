import GameController
import Metal
import MetalKit
import SwiftUI
import UIKit

/// Minimal 1x1 Metal surface that activates iOS 18+ Game Mode ONLY while actively streaming over Bluetooth A2DP,
/// keeping idle battery usage and radio interference at zero.
struct GameModeActivatorView: UIViewRepresentable {
    let isActive: Bool

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeUIView(context: Context) -> MTKView {
        let device = MTLCreateSystemDefaultDevice()
        let mtkView = MTKView(frame: CGRect(x: 0, y: 0, width: 1, height: 1), device: device)
        mtkView.isOpaque = false
        mtkView.backgroundColor = .clear
        mtkView.clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        mtkView.preferredFramesPerSecond = 10
        mtkView.enableSetNeedsDisplay = false
        mtkView.isPaused = true
        mtkView.isUserInteractionEnabled = false
        mtkView.alpha = 0.01

        context.coordinator.configure(device: device, view: mtkView)
        context.coordinator.setActive(isActive)
        mtkView.delegate = context.coordinator
        return mtkView
    }

    func updateUIView(_ uiView: MTKView, context: Context) {
        context.coordinator.setActive(isActive)
    }

    final class Coordinator: NSObject, MTKViewDelegate {
        private var commandQueue: MTLCommandQueue?
        private weak var mtkView: MTKView?
        private var isForeground = true
        private var wantsActive = false
        private var didKickDiscovery = false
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
                guard let self = self else { return }
                self.isForeground = true
                self.syncPausedState()
            }
            resignObserver = nc.addObserver(
                forName: UIApplication.willResignActiveNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                guard let self = self else { return }
                self.isForeground = false
                self.syncPausedState()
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

        func setActive(_ active: Bool) {
            wantsActive = active
            if active && !didKickDiscovery {
                didKickDiscovery = true
                GCController.startWirelessControllerDiscovery(completionHandler: nil)
                DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) {
                    GCController.stopWirelessControllerDiscovery()
                }
            }
            syncPausedState()
        }

        private func syncPausedState() {
            let shouldRun = wantsActive && isForeground && (commandQueue != nil)
            mtkView?.isPaused = !shouldRun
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
