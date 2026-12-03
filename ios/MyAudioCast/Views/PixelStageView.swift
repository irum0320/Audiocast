import SwiftUI
import UIKit

// MARK: - 16-bit Wuxia Pixel Palette

enum PixelPalette {
    static let bg = Color(red: 0.055, green: 0.067, blue: 0.125)         // #0E1120
    static let panel = Color(red: 0.094, green: 0.114, blue: 0.200)      // #181D33
    static let panelAlt = Color(red: 0.075, green: 0.090, blue: 0.165)   // #13172A
    static let well = Color(red: 0.047, green: 0.059, blue: 0.114)       // #0C0F1D
    static let border = Color(red: 0.200, green: 0.235, blue: 0.388)     // #333C63
    static let borderHi = Color(red: 0.306, green: 0.357, blue: 0.569)   // #4E5B91
    static let shadow = Color(red: 0.024, green: 0.031, blue: 0.063)     // #060810

    static let text = Color(red: 0.957, green: 0.941, blue: 0.906)       // #F4F0E7
    static let textMuted = Color(red: 0.643, green: 0.682, blue: 0.812)  // #A4AECF
    static let textDim = Color(red: 0.435, green: 0.478, blue: 0.620)    // #6F7A9E

    static let mint = Color(red: 0.369, green: 0.918, blue: 0.831)       // #5EEAD4
    static let mintBg = Color(red: 0.078, green: 0.224, blue: 0.231)     // #14393B
    static let cyan = Color(red: 0.220, green: 0.741, blue: 0.973)       // #38BDF8
    static let gold = Color(red: 0.984, green: 0.749, blue: 0.141)       // #FBBF24
    static let goldBright = Color(red: 0.996, green: 0.941, blue: 0.541) // #FEF08A
    static let goldBg = Color(red: 0.200, green: 0.153, blue: 0.078)     // #332714
    static let coral = Color(red: 0.984, green: 0.443, blue: 0.522)      // #FB7185
    static let coralBg = Color(red: 0.239, green: 0.094, blue: 0.145)    // #3D1825
    static let pink = Color(red: 0.957, green: 0.447, blue: 0.714)       // #F472B6
    static let lavender = Color(red: 0.769, green: 0.710, blue: 0.992)   // #C4B5FD
    static let lavenderBg = Color(red: 0.137, green: 0.098, blue: 0.239) // #23193D
    static let indigo = Color(red: 0.506, green: 0.549, blue: 0.973)     // #818CF8
    static let blush = Color(red: 0.992, green: 0.643, blue: 0.686)      // #FDA4AF
    static let crimson = Color(red: 0.957, green: 0.247, blue: 0.369)    // #F43F5E
    static let ice = Color(red: 0.490, green: 0.827, blue: 0.988)        // #7DD3FC
    static let silver = Color(red: 0.886, green: 0.910, blue: 0.941)     // #E2E8F0
    static let iceBg = Color(red: 0.063, green: 0.165, blue: 0.259)      // #102A42
    static let white = Color(red: 1.0, green: 0.992, blue: 0.969)        // #FFFDF7

    static let prism: [Color] = [
        gold, white, Color(red: 0.984, green: 0.573, blue: 0.235), Color(red: 0.204, green: 0.827, blue: 0.600), mint, gold
    ]

    static let disconnectPrism: [Color] = [
        cyan, ice, silver, indigo, ice, cyan
    ]
}

// MARK: - 16-bit Korean Pixel Font (Galmuri11)

enum PixelFont {
    static func regular(_ size: CGFloat) -> Font {
        Font.custom("Galmuri11-Regular", size: size)
    }

    static func bold(_ size: CGFloat) -> Font {
        Font.custom("Galmuri11-Bold", size: size)
    }
}

// MARK: - Tactile Pixel Box, Stepped Pixel-Dithered Gleam & Press Button Style

struct PixelBoxModifier: ViewModifier {
    var background: Color = PixelPalette.panel
    var border: Color = PixelPalette.border

    func body(content: Content) -> some View {
        content
            .background(background)
            .overlay(
                Rectangle()
                    .strokeBorder(border, lineWidth: 2)
            )
            .background(
                PixelPalette.shadow
                    .offset(x: 3, y: 3)
            )
    }
}

/// Authentic 16-bit stepped checkerboard-dithered pixel sheen (NO blurry smooth gradient!)
struct PixelShimmerModifier: ViewModifier {
    let active: Bool

    func body(content: Content) -> some View {
        content
            .overlay(
                Group {
                    if active {
                        TimelineView(.animation(minimumInterval: 0.13, paused: !active)) { context in
                            Canvas { ctx, size in
                                let cycle = 2.8
                                let t = context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: cycle) / cycle
                                guard t < 0.42 else { return }
                                let stepP = floor((t / 0.42) * 12.0) / 11.0
                                let px: Double = 3.0
                                let bandX = floor((stepP * (size.width + 96.0) - 48.0) / px) * px
                                let rows = Int(ceil(size.height / px))

                                for row in 0..<rows {
                                    let ry = Double(row) * px
                                    let diagShift = -Double(row / 2) * px
                                    let cx = bandX + diagShift

                                    ctx.fill(
                                        Path(CGRect(x: cx, y: ry, width: px * 3, height: px)),
                                        with: .color(PixelPalette.white.opacity(0.32))
                                    )
                                    if row % 2 == 0 {
                                        ctx.fill(Path(CGRect(x: cx - px, y: ry, width: px, height: px)), with: .color(PixelPalette.white.opacity(0.24)))
                                        ctx.fill(Path(CGRect(x: cx + px * 3, y: ry, width: px, height: px)), with: .color(PixelPalette.white.opacity(0.24)))
                                    } else {
                                        ctx.fill(Path(CGRect(x: cx - px * 2, y: ry, width: px, height: px)), with: .color(PixelPalette.white.opacity(0.18)))
                                        ctx.fill(Path(CGRect(x: cx + px * 4, y: ry, width: px, height: px)), with: .color(PixelPalette.white.opacity(0.18)))
                                    }
                                }
                            }
                        }
                        .clipped()
                        .allowsHitTesting(false)
                    }
                }
            )
    }
}

struct PixelBounceButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.96 : 1.0)
            .offset(x: configuration.isPressed ? 2 : 0, y: configuration.isPressed ? 2 : 0)
            .animation(.spring(response: 0.16, dampingFraction: 0.52), value: configuration.isPressed)
    }
}

/// Captures the exact .global CGRect of any button so pixel border shockwaves & sparks emit RIGHT FROM THE BUTTON!
struct PixelFXButton<Label: View>: View {
    @ObservedObject var fx: PixelFXManager
    var style: PixelBurstStyle = .tap
    var action: () -> Void
    @ViewBuilder var label: () -> Label

    @State private var globalFrame: CGRect = .zero

    var body: some View {
        Button {
            if globalFrame.width > 0 && globalFrame.height > 0 {
                fx.burstButton(globalFrame: globalFrame, style: style)
            }
            action()
        } label: {
            label()
                .background(
                    GeometryReader { geo in
                        Color.clear
                            .onAppear {
                                globalFrame = geo.frame(in: .global)
                            }
                            .onChange(of: geo.frame(in: .global)) { newFrame in
                                globalFrame = newFrame
                            }
                    }
                )
        }
        .buttonStyle(PixelBounceButtonStyle())
    }
}

extension View {
    func pixelBox(background: Color = PixelPalette.panel, border: Color = PixelPalette.border) -> some View {
        modifier(PixelBoxModifier(background: background, border: border))
    }

    func pixelShimmer(active: Bool) -> some View {
        modifier(PixelShimmerModifier(active: active))
    }
}

// MARK: - Pixel Particle, Rect Shockwave, Ring & Screen-Edge Cascade Models

enum PixelBurstStyle {
    case tap
    case major
    case connect
}

private enum PixelParticleKind {
    case square
    case diamond
    case star
    case bigStar
    case petal
    case blossom
    case snow
    case note
    case heart
}

private struct PixelLightPillar {
    var normX: Double
    var width: Double
    var life: Double
    var maxLife: Double
    var color: Color
}

/// Particles use absolute global screen points (for button bursts) OR normalized 0..1 coords (for screen-edge cascades).
private struct PixelParticle {
    var x: Double
    var y: Double
    var prevX: Double
    var prevY: Double
    var vx: Double
    var vy: Double
    var gravity: Double
    var life: Double
    var maxLife: Double
    var size: Double
    var color: Color
    var kind: PixelParticleKind
    var trail: Bool
    var isGlobalPoints: Bool
}

private struct PixelRectWave {
    var globalFrame: CGRect
    var life: Double
    var maxLife: Double
    var expand: Double
    var color: Color
}

private struct PixelRing {
    var x: Double
    var y: Double
    var r: Double
    var maxR: Double
    var life: Double
    var maxLife: Double
    var color: Color
    var isGlobalPoints: Bool
}

private struct PixelEdgeCascade {
    var life: Double
    var maxLife: Double
    var emitAccum: Double
    var hitTopCorners: Bool
    var hitBottomCorners: Bool
    var hitBottomMerge: Bool
    var reverse: Bool
}

// MARK: - Global Full-Screen Pixel FX Manager (Exact Button Rect Shockwaves + Connect/Disconnect Edge Cascades)

final class PixelFXManager: ObservableObject {
    @Published fileprivate var particles: [PixelParticle] = []
    @Published fileprivate var rectWaves: [PixelRectWave] = []
    @Published fileprivate var rings: [PixelRing] = []
    @Published fileprivate var cascades: [PixelEdgeCascade] = []
    @Published fileprivate var lightPillars: [PixelLightPillar] = []
    @Published fileprivate var flashAlpha: Double = 0
    @Published fileprivate var flashColor: Color = PixelPalette.blush
    @Published var stageCelebrationTick: Int = 0

    var isActive: Bool {
        !particles.isEmpty || !rectWaves.isEmpty || !rings.isEmpty || !cascades.isEmpty || !lightPillars.isEmpty || flashAlpha > 0.005
    }

    private var lastTickDate: Date?

    /// Emits pixel sparks + expanding pixel rectangle border shockwaves directly from the tapped button's exact CGRect!
    func burstButton(globalFrame: CGRect, style: PixelBurstStyle = .tap) {
        UIImpactFeedbackGenerator(style: style == .tap ? .light : .medium).impactOccurred()

        // 1. Expanding pixel border shockwave tightly hugging the button's exact 4 edges!
        rectWaves.append(PixelRectWave(
            globalFrame: globalFrame,
            life: 0,
            maxLife: style == .major ? 0.38 : 0.26,
            expand: style == .major ? 22 : 12,
            color: style == .major ? PixelPalette.gold : PixelPalette.mint
        ))
        if style == .major || style == .connect {
            rectWaves.append(PixelRectWave(
                globalFrame: globalFrame,
                life: -0.055,
                maxLife: 0.36,
                expand: 34,
                color: PixelPalette.mint
            ))
        }

        // 2. Sparks erupting directly from the button's exact perimeter & corners!
        let count = style == .major ? 26 : 16
        let cx = Double(globalFrame.midX)
        let cy = Double(globalFrame.midY)
        let halfW = Double(globalFrame.width) * 0.5
        let halfH = Double(globalFrame.height) * 0.5

        for i in 0..<count {
            let t = Double(i) / Double(count)
            // Sample evenly around the button's 4 edges!
            let px: Double
            let py: Double
            let dirX: Double
            let dirY: Double
            if t < 0.25 {
                let u = t / 0.25
                px = Double(globalFrame.minX) + Double(globalFrame.width) * u
                py = Double(globalFrame.minY)
                dirX = (u - 0.5) * 1.4
                dirY = -1.0
            } else if t < 0.5 {
                let u = (t - 0.25) / 0.25
                px = Double(globalFrame.maxX)
                py = Double(globalFrame.minY) + Double(globalFrame.height) * u
                dirX = 1.0
                dirY = (u - 0.5) * 1.4
            } else if t < 0.75 {
                let u = (t - 0.5) / 0.25
                px = Double(globalFrame.maxX) - Double(globalFrame.width) * u
                py = Double(globalFrame.maxY)
                dirX = (0.5 - u) * 1.4
                dirY = 1.0
            } else {
                let u = (t - 0.75) / 0.25
                px = Double(globalFrame.minX)
                py = Double(globalFrame.maxY) - Double(globalFrame.height) * u
                dirX = -1.0
                dirY = (0.5 - u) * 1.4
            }

            let baseA = atan2(dirY, dirX) + Double.random(in: -0.35...0.35)
            let speed = style == .major ? Double.random(in: 70...170) : Double.random(in: 45...115)
            let roll = Double.random(in: 0...1)
            let kind: PixelParticleKind = roll < 0.30 ? .star : (roll < 0.58 ? .diamond : .square)

            particles.append(PixelParticle(
                x: px,
                y: py,
                prevX: px,
                prevY: py,
                vx: cos(baseA) * speed,
                vy: sin(baseA) * speed - 22.0,
                gravity: 170.0,
                life: 0,
                maxLife: Double.random(in: style == .major ? 0.36...0.64 : 0.26...0.48),
                size: Double.random(in: 0...1) < 0.55 ? 5 : 3,
                color: PixelPalette.prism[i % PixelPalette.prism.count],
                kind: kind,
                trail: style == .major && i % 2 == 0,
                isGlobalPoints: true
            ))
        }

        if style == .major {
            rings.append(PixelRing(
                x: cx,
                y: cy,
                r: min(halfW, halfH) * 0.5,
                maxR: max(halfW, halfH) + 28,
                life: 0,
                maxLife: 0.34,
                color: PixelPalette.pink,
                isGlobalPoints: true
            ))
        }

        lastTickDate = Date()
    }

    /// Octopath Traveler MAX BOOST + Golden Bardic Melody Cascade + Golden Light Pillars!
    func celebrateConnection() {
        stageCelebrationTick &+= 1
        UIImpactFeedbackGenerator(style: .heavy).impactOccurred()

        flashAlpha = 0.20
        flashColor = PixelPalette.gold

        cascades.append(PixelEdgeCascade(
            life: 0,
            maxLife: 1.70,
            emitAccum: 0,
            hitTopCorners: false,
            hitBottomCorners: false,
            hitBottomMerge: false,
            reverse: false
        ))
        spawnEdgeBurst(nx: 0.5, ny: 0.01, dirX: 0, dirY: 1, count: 24, reverse: false)

        let amber = Color(red: 0.984, green: 0.573, blue: 0.235)
        let xs: [Double] = [0.05, 0.14, 0.86, 0.95, 0.28, 0.72]
        let pCols: [Color] = [PixelPalette.gold, amber, PixelPalette.gold, amber, PixelPalette.white, PixelPalette.mint]
        for i in 0..<xs.count {
            lightPillars.append(PixelLightPillar(
                normX: xs[i],
                width: i < 4 ? 10 : 6,
                life: -Double(i) * 0.04,
                maxLife: 0.60 + Double(i % 2) * 0.14,
                color: pCols[i]
            ))
        }

        // Flowing golden musical notes & lantern stars sweeping across screen!
        let emerald = Color(red: 0.204, green: 0.827, blue: 0.600)
        let melodyCols: [Color] = [PixelPalette.gold, PixelPalette.white, amber, emerald, PixelPalette.mint]
        for i in 0..<32 {
            let fromLeft = (i % 2 == 0)
            let sx = fromLeft ? -0.02 : 1.02
            let sy = Double.random(in: 0.12...0.88)
            let vx = (fromLeft ? 1.0 : -1.0) * Double.random(in: 0.30...0.74)
            let vy = -Double.random(in: 0.06...0.22)
            particles.append(PixelParticle(
                x: sx,
                y: sy,
                prevX: sx,
                prevY: sy,
                vx: vx,
                vy: vy,
                gravity: 0.05,
                life: -Double.random(in: 0...0.42),
                maxLife: Double.random(in: 0.95...1.60),
                size: 5,
                color: melodyCols[i % melodyCols.count],
                kind: i % 3 == 0 ? .note : (i % 3 == 1 ? .star : .diamond),
                trail: i % 2 == 0,
                isGlobalPoints: false
            ))
        }

        lastTickDate = Date()
    }

    /// Ice-Moonlight Reverse-Frost Dissolve Edge Cascade (Disconnect / Stop Listening!)
    func triggerDisconnect() {
        UIImpactFeedbackGenerator(style: .soft).impactOccurred()

        flashAlpha = 0.14
        flashColor = PixelPalette.cyan

        cascades.append(PixelEdgeCascade(
            life: 0,
            maxLife: 1.32,
            emitAccum: 0,
            hitTopCorners: false,
            hitBottomCorners: false,
            hitBottomMerge: false,
            reverse: true
        ))
        spawnEdgeBurst(nx: 0.5, ny: 0.99, dirX: 0, dirY: -1, count: 22, reverse: true)
        lastTickDate = Date()
    }

    fileprivate func sampleHalfPerimeter(u: Double, side: Double) -> (x: Double, y: Double, nx: Double, ny: Double) {
        let hw = 0.5
        let h = 2.0
        let total = hw + h + hw
        let d = max(0, min(total, u * total))
        if d <= hw {
            let x = side > 0 ? (0.5 + d) : (0.5 - d)
            return (x, 0.008, 0, 1)
        } else if d <= hw + h {
            let y = (d - hw) / h
            return (side > 0 ? 0.992 : 0.008, y, side > 0 ? -1 : 1, 0)
        } else {
            let rem = d - (hw + h)
            let x = side > 0 ? (1.0 - rem) : rem
            return (x, 0.992, 0, -1)
        }
    }

    private func spawnEdgeBurst(nx: Double, ny: Double, dirX: Double, dirY: Double, count: Int, reverse: Bool) {
        let baseA = atan2(dirY, dirX)
        let palette = reverse ? PixelPalette.disconnectPrism : PixelPalette.prism
        for i in 0..<count {
            let a = baseA + Double.random(in: -0.95...0.95)
            let sp = reverse ? Double.random(in: 0.12...0.40) : Double.random(in: 0.18...0.64)
            let r = Double.random(in: 0...1)
            let kind: PixelParticleKind
            if reverse {
                kind = r < 0.36 ? .snow : (r < 0.65 ? .diamond : .square)
            } else if r < 0.28 {
                kind = .note
            } else if r < 0.54 {
                kind = .bigStar
            } else if r < 0.78 {
                kind = .star
            } else {
                kind = .diamond
            }

            particles.append(PixelParticle(
                x: nx,
                y: ny,
                prevX: nx,
                prevY: ny,
                vx: cos(a) * sp,
                vy: sin(a) * sp * 0.55,
                gravity: reverse ? 0.32 : 0.14,
                life: 0,
                maxLife: Double.random(in: reverse ? 0.52...1.05 : 0.48...1.02),
                size: Double.random(in: 0...1) < 0.6 ? 5 : 3,
                color: palette[i % palette.count],
                kind: kind,
                trail: Double.random(in: 0...1) < 0.45,
                isGlobalPoints: false
            ))
        }
        if !reverse {
            rings.append(PixelRing(
                x: nx,
                y: ny,
                r: 6,
                maxR: 68,
                life: 0,
                maxLife: 0.36,
                color: palette.randomElement() ?? PixelPalette.mint,
                isGlobalPoints: false
            ))
        }
    }

    func step(now: Date) {
        guard isActive else {
            lastTickDate = nil
            return
        }
        let dt = min(0.05, max(0.008, lastTickDate.map { now.timeIntervalSince($0) } ?? 0.016))
        lastTickDate = now

        for i in stride(from: cascades.count - 1, through: 0, by: -1) {
            cascades[i].life += dt
            if cascades[i].life >= cascades[i].maxLife {
                cascades.remove(at: i)
                continue
            }
            let p = cascades[i].life / cascades[i].maxLife
            let leadU = min(1.0, p / 0.68)
            let rev = cascades[i].reverse

            if !rev {
                if !cascades[i].hitTopCorners && leadU >= 0.167 {
                    cascades[i].hitTopCorners = true
                    spawnEdgeBurst(nx: 0.015, ny: 0.015, dirX: 1, dirY: 1, count: 16, reverse: false)
                    spawnEdgeBurst(nx: 0.985, ny: 0.015, dirX: -1, dirY: 1, count: 16, reverse: false)
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                }
                if !cascades[i].hitBottomCorners && leadU >= 0.833 {
                    cascades[i].hitBottomCorners = true
                    spawnEdgeBurst(nx: 0.015, ny: 0.985, dirX: 1, dirY: -1, count: 16, reverse: false)
                    spawnEdgeBurst(nx: 0.985, ny: 0.985, dirX: -1, dirY: -1, count: 16, reverse: false)
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                }
                if !cascades[i].hitBottomMerge && leadU >= 0.99 {
                    cascades[i].hitBottomMerge = true
                    spawnEdgeBurst(nx: 0.5, ny: 0.985, dirX: 0, dirY: -1, count: 24, reverse: false)
                    UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                }
            } else {
                if !cascades[i].hitBottomCorners && leadU >= 0.167 {
                    cascades[i].hitBottomCorners = true
                    spawnEdgeBurst(nx: 0.015, ny: 0.985, dirX: 1, dirY: -1, count: 14, reverse: true)
                    spawnEdgeBurst(nx: 0.985, ny: 0.985, dirX: -1, dirY: -1, count: 14, reverse: true)
                }
                if !cascades[i].hitTopCorners && leadU >= 0.833 {
                    cascades[i].hitTopCorners = true
                    spawnEdgeBurst(nx: 0.015, ny: 0.015, dirX: 1, dirY: 1, count: 14, reverse: true)
                    spawnEdgeBurst(nx: 0.985, ny: 0.015, dirX: -1, dirY: 1, count: 14, reverse: true)
                }
                if !cascades[i].hitBottomMerge && leadU >= 0.99 {
                    cascades[i].hitBottomMerge = true
                    spawnEdgeBurst(nx: 0.5, ny: 0.015, dirX: 0, dirY: 1, count: 16, reverse: true)
                }
            }

            if leadU < 1.0 {
                cascades[i].emitAccum += dt * (rev ? 46.0 : 64.0)
                let palette = rev ? PixelPalette.disconnectPrism : PixelPalette.prism
                while cascades[i].emitAccum >= 1.0 {
                    cascades[i].emitAccum -= 1.0
                    for side in [-1.0, 1.0] {
                        let sampleU = rev ? (1.0 - leadU) : leadU
                        let pt = sampleHalfPerimeter(u: sampleU, side: side)
                        let baseA = atan2(pt.ny, pt.nx) + Double.random(in: -0.65...0.65)
                        let sp = rev ? Double.random(in: 0.10...0.30) : Double.random(in: 0.14...0.48)
                        let r = Double.random(in: 0...1)
                        let kind: PixelParticleKind = rev
                            ? (r < 0.34 ? .snow : (r < 0.64 ? .diamond : .square))
                            : (r < 0.30 ? .note : (r < 0.60 ? .star : .diamond))
                        let colIdx = Int(cascades[i].life * 24.0 + Double.random(in: 0...3)) % palette.count
                        particles.append(PixelParticle(
                            x: pt.x,
                            y: pt.y,
                            prevX: pt.x,
                            prevY: pt.y,
                            vx: cos(baseA) * sp,
                            vy: sin(baseA) * sp * 0.55,
                            gravity: rev ? 0.30 : 0.10,
                            life: 0,
                            maxLife: Double.random(in: 0.38...0.80),
                            size: Double.random(in: 0...1) < 0.6 ? 5 : 3,
                            color: palette[colIdx],
                            kind: kind,
                            trail: Double.random(in: 0...1) < 0.4,
                            isGlobalPoints: false
                        ))
                    }
                }
            }
        }

        if flashAlpha > 0.005 {
            flashAlpha = max(0, flashAlpha - dt * 0.72)
        }

        for i in stride(from: lightPillars.count - 1, through: 0, by: -1) {
            lightPillars[i].life += dt
            if lightPillars[i].life >= lightPillars[i].maxLife {
                lightPillars.remove(at: i)
            }
        }

        for i in stride(from: rectWaves.count - 1, through: 0, by: -1) {
            rectWaves[i].life += dt
            if rectWaves[i].life >= rectWaves[i].maxLife {
                rectWaves.remove(at: i)
            }
        }

        for i in stride(from: rings.count - 1, through: 0, by: -1) {
            rings[i].life += dt
            if rings[i].life >= rings[i].maxLife {
                rings.remove(at: i)
            }
        }

        for i in stride(from: particles.count - 1, through: 0, by: -1) {
            particles[i].life += dt
            if particles[i].life < 0 { continue }
            if particles[i].life >= particles[i].maxLife {
                particles.remove(at: i)
                continue
            }
            particles[i].prevX = particles[i].x
            particles[i].prevY = particles[i].y
            particles[i].vy += particles[i].gravity * dt
            particles[i].vx *= 0.96
            particles[i].vy *= 0.975
            particles[i].x += particles[i].vx * dt
            particles[i].y += particles[i].vy * dt
        }
    }

    func clearAll() {
        particles.removeAll()
        rectWaves.removeAll()
        rings.removeAll()
        cascades.removeAll()
        lightPillars.removeAll()
        flashAlpha = 0
        lastTickDate = nil
    }
}

// MARK: - Crisp Pixel Drawing Primitives

private func drawPixelRectOutline(ctx: inout GraphicsContext, rect: CGRect, thick: Double, color: Color) {
    let rx = floor(Double(rect.minX) / 2.0) * 2.0
    let ry = floor(Double(rect.minY) / 2.0) * 2.0
    let rw = floor(Double(rect.width) / 2.0) * 2.0
    let rh = floor(Double(rect.height) / 2.0) * 2.0
    ctx.fill(Path(CGRect(x: rx, y: ry, width: rw, height: thick)), with: .color(color))
    ctx.fill(Path(CGRect(x: rx, y: ry + rh - thick, width: rw, height: thick)), with: .color(color))
    ctx.fill(Path(CGRect(x: rx, y: ry, width: thick, height: rh)), with: .color(color))
    ctx.fill(Path(CGRect(x: rx + rw - thick, y: ry, width: thick, height: rh)), with: .color(color))
    // Bright pixel corner accents!
    let cSize = thick * 2.0
    ctx.fill(Path(CGRect(x: rx - 1, y: ry - 1, width: cSize, height: cSize)), with: .color(PixelPalette.white.opacity(0.85)))
    ctx.fill(Path(CGRect(x: rx + rw - cSize + 1, y: ry - 1, width: cSize, height: cSize)), with: .color(PixelPalette.white.opacity(0.85)))
    ctx.fill(Path(CGRect(x: rx - 1, y: ry + rh - cSize + 1, width: cSize, height: cSize)), with: .color(PixelPalette.white.opacity(0.85)))
    ctx.fill(Path(CGRect(x: rx + rw - cSize + 1, y: ry + rh - cSize + 1, width: cSize, height: cSize)), with: .color(PixelPalette.white.opacity(0.85)))
}

private func drawPixelDiamond(ctx: inout GraphicsContext, x: Double, y: Double, px: Double, color: Color) {
    let rx = floor(x / px) * px
    let ry = floor(y / px) * px
    ctx.fill(Path(CGRect(x: rx, y: ry - px, width: px, height: px * 3)), with: .color(color))
    ctx.fill(Path(CGRect(x: rx - px, y: ry, width: px * 3, height: px)), with: .color(color))
}

private func drawPixelStar(ctx: inout GraphicsContext, x: Double, y: Double, px: Double, color: Color) {
    let rx = floor(x / px) * px
    let ry = floor(y / px) * px
    ctx.fill(Path(CGRect(x: rx, y: ry - px * 2, width: px, height: px * 5)), with: .color(color))
    ctx.fill(Path(CGRect(x: rx - px * 2, y: ry, width: px * 5, height: px)), with: .color(color))
}

private func drawPixelBigStar(ctx: inout GraphicsContext, x: Double, y: Double, px: Double, color: Color) {
    let rx = floor(x / px) * px
    let ry = floor(y / px) * px
    ctx.fill(Path(CGRect(x: rx, y: ry - px * 3, width: px, height: px * 7)), with: .color(color))
    ctx.fill(Path(CGRect(x: rx - px * 3, y: ry, width: px * 7, height: px)), with: .color(color))
    ctx.fill(Path(CGRect(x: rx - px, y: ry - px, width: px * 3, height: px * 3)), with: .color(color))
}

private func drawPixelPetal(ctx: inout GraphicsContext, x: Double, y: Double, px: Double, color: Color) {
    let rx = floor(x / px) * px
    let ry = floor(y / px) * px
    ctx.fill(Path(CGRect(x: rx - px, y: ry, width: px * 3, height: px)), with: .color(color))
    ctx.fill(Path(CGRect(x: rx, y: ry - px, width: px * 2, height: px)), with: .color(color))
}

private func drawPixelBlossom(ctx: inout GraphicsContext, x: Double, y: Double, px: Double, color: Color) {
    let rx = floor(x / px) * px
    let ry = floor(y / px) * px
    ctx.fill(Path(CGRect(x: rx, y: ry - px * 2, width: px, height: px)), with: .color(color))
    ctx.fill(Path(CGRect(x: rx, y: ry + px * 2, width: px, height: px)), with: .color(color))
    ctx.fill(Path(CGRect(x: rx - px * 2, y: ry, width: px, height: px)), with: .color(color))
    ctx.fill(Path(CGRect(x: rx + px * 2, y: ry, width: px, height: px)), with: .color(color))
    ctx.fill(Path(CGRect(x: rx - px, y: ry - px, width: px, height: px)), with: .color(color))
    ctx.fill(Path(CGRect(x: rx + px, y: ry - px, width: px, height: px)), with: .color(color))
    ctx.fill(Path(CGRect(x: rx - px, y: ry + px, width: px, height: px)), with: .color(color))
    ctx.fill(Path(CGRect(x: rx + px, y: ry + px, width: px, height: px)), with: .color(color))
    ctx.fill(Path(CGRect(x: rx, y: ry, width: px, height: px)), with: .color(PixelPalette.gold))
}

private func drawPixelSnow(ctx: inout GraphicsContext, x: Double, y: Double, px: Double, color: Color) {
    let rx = floor(x / px) * px
    let ry = floor(y / px) * px
    ctx.fill(Path(CGRect(x: rx, y: ry - px * 2, width: px, height: px * 5)), with: .color(color))
    ctx.fill(Path(CGRect(x: rx - px * 2, y: ry, width: px * 5, height: px)), with: .color(color))
    ctx.fill(Path(CGRect(x: rx - px * 2, y: ry - px * 2, width: px, height: px)), with: .color(color))
    ctx.fill(Path(CGRect(x: rx + px * 2, y: ry - px * 2, width: px, height: px)), with: .color(color))
    ctx.fill(Path(CGRect(x: rx - px * 2, y: ry + px * 2, width: px, height: px)), with: .color(color))
    ctx.fill(Path(CGRect(x: rx + px * 2, y: ry + px * 2, width: px, height: px)), with: .color(color))
}

private func drawPixelNote(ctx: inout GraphicsContext, x: Double, y: Double, px: Double, color: Color) {
    let rx = floor(x / px) * px
    let ry = floor(y / px) * px
    ctx.fill(Path(CGRect(x: rx + px, y: ry - px * 2, width: px, height: px * 4)), with: .color(color))
    ctx.fill(Path(CGRect(x: rx + px * 2, y: ry - px * 2, width: px * 2, height: px)), with: .color(color))
    ctx.fill(Path(CGRect(x: rx + px * 3, y: ry - px, width: px, height: px)), with: .color(color))
    ctx.fill(Path(CGRect(x: rx - px, y: ry + px, width: px * 2, height: px * 2)), with: .color(color))
}

private func drawPixelHeart(ctx: inout GraphicsContext, x: Double, y: Double, px: Double, color: Color) {
    let rx = floor(x / px) * px
    let ry = floor(y / px) * px
    ctx.fill(Path(CGRect(x: rx - px * 2, y: ry - px, width: px * 2, height: px * 2)), with: .color(color))
    ctx.fill(Path(CGRect(x: rx + px, y: ry - px, width: px * 2, height: px * 2)), with: .color(color))
    ctx.fill(Path(CGRect(x: rx - px, y: ry, width: px * 3, height: px * 2)), with: .color(color))
    ctx.fill(Path(CGRect(x: rx, y: ry + px * 2, width: px, height: px)), with: .color(color))
}

private func drawPixelRing(ctx: inout GraphicsContext, cx: Double, cy: Double, radius: Double, px: Double, color: Color) {
    let steps = max(20, Int(radius * 0.9))
    for i in 0..<steps {
        let a = (Double(i) / Double(steps)) * Double.pi * 2.0
        let x = floor((cx + cos(a) * radius) / px) * px
        let y = floor((cy + sin(a) * radius) / px) * px
        ctx.fill(Path(CGRect(x: x, y: y, width: px, height: px)), with: .color(color))
    }
}

// MARK: - Full-Screen Overlay Rendering Edge Cascades + Exact Button Border Shockwaves

struct PixelBurstOverlay: View {
    @ObservedObject var fx: PixelFXManager
    let isForeground: Bool

    var body: some View {
        GeometryReader { overlayGeo in
            let origin = overlayGeo.frame(in: .global).origin

            TimelineView(.animation(minimumInterval: 0.030, paused: !isForeground || !fx.isActive)) { context in
                Canvas { ctx, size in
                    // 0. Rim Flash & Vertical Golden-Blossom Light Pillars
                    if fx.flashAlpha > 0.005 {
                        drawPixelRectOutline(ctx: &ctx, rect: CGRect(origin: .zero, size: size), thick: 12, color: fx.flashColor.opacity(fx.flashAlpha))
                        ctx.fill(Path(CGRect(origin: .zero, size: size)), with: .color(fx.flashColor.opacity(fx.flashAlpha * 0.30)))
                    }
                    for lp in fx.lightPillars {
                        guard lp.life >= 0 else { continue }
                        let p = lp.life / lp.maxLife
                        let env = p < 0.25 ? (p / 0.25) : (1.0 - (p - 0.25) / 0.75)
                        let cw = max(2.0, lp.width * env)
                        let lx = lp.normX * size.width
                        ctx.fill(Path(CGRect(x: lx - cw * 0.5, y: 0, width: cw, height: size.height)), with: .color(lp.color.opacity(env * 0.50)))
                        ctx.fill(Path(CGRect(x: lx - 1, y: 0, width: 2, height: size.height)), with: .color(PixelPalette.white.opacity(env * 0.85)))
                    }

                    // 1. ULTRA-CODE PRISMATIC EDGE PERIMETER CASCADE (Connect & Ice-Moonlight Disconnect)
                    for cascade in fx.cascades {
                        let p = cascade.life / cascade.maxLife
                        let leadU = min(1.0, p / 0.68)
                        let trailU = max(0.0, (p - 0.16) / 0.68)
                        let fade = p < 0.72 ? 1.0 : max(0.0, 1.0 - (p - 0.72) / 0.28)
                        let rev = cascade.reverse
                        let palette = rev ? PixelPalette.disconnectPrism : PixelPalette.prism
                        let steps = 96
                        let shift = Int(cascade.life * 22.0)

                        for side in [-1.0, 1.0] {
                            for s in 0...steps {
                                let u = (Double(s) / Double(steps)) * leadU
                                if u < trailU * 0.65 { continue }
                                let sampleU = rev ? (1.0 - u) : u
                                let pt = fx.sampleHalfPerimeter(u: sampleU, side: side)
                                let sx = pt.x * size.width
                                let sy = pt.y * size.height
                                let isHead = (leadU - u) < 0.045 && leadU < 1.0
                                let colIdx = (Int(Double(s) * 0.4) + shift) % palette.count
                                let col = isHead ? (rev ? PixelPalette.coral : PixelPalette.white) : palette[colIdx]

                                ctx.fill(
                                    Path(CGRect(x: sx - 4, y: sy - 4, width: 8, height: 8)),
                                    with: .color(col.opacity(fade * (isHead ? 1.0 : (rev ? 0.75 : 0.90))))
                                )
                                let nextCol = palette[(colIdx + 1) % palette.count]
                                ctx.fill(
                                    Path(CGRect(x: sx + pt.nx * 7 - 4, y: sy + pt.ny * 7 - 4, width: 8, height: 8)),
                                    with: .color(nextCol.opacity(fade * (isHead ? 0.60 : 0.30)))
                                )
                            }

                            if leadU < 1.0 {
                                let head = fx.sampleHalfPerimeter(u: rev ? (1.0 - leadU) : leadU, side: side)
                                if rev {
                                    drawPixelSnow(ctx: &ctx, x: head.x * size.width, y: head.y * size.height, px: 3.0, color: PixelPalette.silver)
                                } else {
                                    drawPixelBigStar(ctx: &ctx, x: head.x * size.width, y: head.y * size.height, px: 3.5, color: PixelPalette.white)
                                }
                            }
                        }
                    }

                    // 2. EXACT BUTTON-RECT EXPANDING PIXEL BORDER SHOCKWAVES!
                    for rw in fx.rectWaves {
                        guard rw.life >= 0 else { continue }
                        let p = rw.life / rw.maxLife
                        let pad = CGFloat(rw.expand * (1.0 - (1.0 - p) * (1.0 - p)))
                        let localRect = rw.globalFrame
                            .offsetBy(dx: -origin.x, dy: -origin.y)
                            .insetBy(dx: -pad, dy: -pad)
                        let alpha = max(0.0, (1.0 - p) * 0.95)
                        drawPixelRectOutline(ctx: &ctx, rect: localRect, thick: 2.5, color: rw.color.opacity(alpha))
                    }

                    // 3. Rings
                    for ring in fx.rings {
                        let p = ring.life / ring.maxLife
                        let r = ring.r + (ring.maxR - ring.r) * (1.0 - (1.0 - p) * (1.0 - p))
                        let alpha = max(0.0, 1.0 - p)
                        let cx = ring.isGlobalPoints ? (ring.x - Double(origin.x)) : (ring.x * size.width)
                        let cy = ring.isGlobalPoints ? (ring.y - Double(origin.y)) : (ring.y * size.height)
                        drawPixelRing(ctx: &ctx, cx: cx, cy: cy, radius: r, px: 3, color: ring.color.opacity(alpha))
                    }

                    // 4. Particles (exact button-origin OR screen-edge cascade!)
                    for pt in fx.particles {
                        guard pt.life >= 0 else { continue }
                        let alpha = max(0.0, 1.0 - pt.life / pt.maxLife)
                        if alpha < 0.22 && Int(pt.life * 30) % 2 == 0 { continue }
                        let px = pt.isGlobalPoints ? (pt.x - Double(origin.x)) : (pt.x * size.width)
                        let py = pt.isGlobalPoints ? (pt.y - Double(origin.y)) : (pt.y * size.height)
                        let col = pt.color.opacity(min(1.0, alpha * 1.35))

                        if pt.trail {
                            let tx = pt.isGlobalPoints ? (pt.prevX - Double(origin.x)) : (pt.prevX * size.width)
                            let ty = pt.isGlobalPoints ? (pt.prevY - Double(origin.y)) : (pt.prevY * size.height)
                            ctx.fill(Path(CGRect(x: tx, y: ty, width: 3, height: 3)), with: .color(pt.color.opacity(alpha * 0.45)))
                        }

                        switch pt.kind {
                        case .bigStar:
                            drawPixelBigStar(ctx: &ctx, x: px, y: py, px: 3, color: col)
                        case .star:
                            drawPixelStar(ctx: &ctx, x: px, y: py, px: 3, color: col)
                        case .petal:
                            drawPixelPetal(ctx: &ctx, x: px, y: py, px: 3, color: col)
                        case .blossom:
                            drawPixelBlossom(ctx: &ctx, x: px, y: py, px: 2.5, color: col)
                        case .snow:
                            drawPixelSnow(ctx: &ctx, x: px, y: py, px: 2.5, color: col)
                        case .diamond:
                            drawPixelDiamond(ctx: &ctx, x: px, y: py, px: 3, color: col)
                        case .note:
                            drawPixelNote(ctx: &ctx, x: px, y: py, px: 3, color: col)
                        case .heart:
                            drawPixelHeart(ctx: &ctx, x: px, y: py, px: 3, color: PixelPalette.coral.opacity(alpha))
                        case .square:
                            let sx = floor(px / 3.0) * 3.0
                            let sy = floor(py / 3.0) * 3.0
                            ctx.fill(Path(CGRect(x: sx, y: sy, width: pt.size, height: pt.size)), with: .color(col))
                        }
                    }
                }
                .onChange(of: context.date) { now in
                    fx.step(now: now)
                }
            }
        }
        .allowsHitTesting(false)
    }
}

// MARK: - Wuxia Live Pixel Diorama Stage (Cute SD Chibi Girl + Plum Petals)

private final class GoblinStageEngine: ObservableObject {
    @Published var charNormX: Double = 0.44
    @Published var swayX: Double = 0
    @Published var facingRight: Bool = true
    @Published var frameIndex: Int = 0 // 0=idle, 1=breathe, 2=blink, 3..6=calm 4-frame stroll
    @Published var bobY: Double = 0
    @Published var time: Double = 0
    @Published var eqBars: [Double] = Array(repeating: 0, count: 16)
    @Published var eqPeaks: [Double] = Array(repeating: 0, count: 16)
    @Published fileprivate var particles: [PixelParticle] = []

    private var targetNormX: Double = 0.64
    private var velNormX: Double = 0
    private var walkBlend: Double = 0
    private var mode: String = "walk"
    private var modeTimer: Double = 2.6
    private var walkPhase: Double = 0
    private var blinkTimer: Double = 0
    private var nextBlinkIn: Double = 2.8
    private var nodTimer: Double = 0
    private var noteCooldown: Double = 0.4
    private var lastTick: Date?

    func tap(atNormalizedX nx: Double) {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        if abs(nx - charNormX) < 0.16 {
            blinkTimer = 0.16
            nodTimer = 0.35
            spawnNote()
            spawnNote()
        } else {
            targetNormX = min(0.86, max(0.14, nx))
            facingRight = targetNormX >= charNormX
            mode = "walk"
            modeTimer = 5.0
        }
    }

    func reactConnect() {
        blinkTimer = 0.16
        nodTimer = 0.40
    }

    func reactCharacterSwitch() {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        blinkTimer = 0.14
        nodTimer = 0.28
    }

    private func spawnNote() {
        particles.append(PixelParticle(
            x: charNormX + Double.random(in: -0.05...0.05),
            y: 0.52 + Double.random(in: -0.04...0.04),
            prevX: charNormX,
            prevY: 0.52,
            vx: Double.random(in: -0.06...0.06),
            vy: Double.random(in: -0.22 ... -0.12),
            gravity: -0.04,
            life: 0,
            maxLife: Double.random(in: 1.05...1.55),
            size: 3,
            color: PixelPalette.prism.randomElement() ?? PixelPalette.mint,
            kind: Double.random(in: 0...1) < 0.72 ? .note : .star,
            trail: false,
            isGlobalPoints: false
        ))
    }

    func tick(now: Date, isListening: Bool, isPlayingMedia: Bool, kbps: Int) {
        let dt = min(0.12, max(0.016, lastTick.map { now.timeIntervalSince($0) } ?? 0.05))
        lastTick = now
        time += dt

        let activeMusic = isListening && (isPlayingMedia || kbps > 20)
        let energy = activeMusic ? min(1.0, max(0.45, Double(kbps) / 280.0)) : (isListening ? 0.28 : 0.0)

        for i in 0..<eqBars.count {
            let centerWeight = 1.0 - abs((Double(i) / Double(max(1, eqBars.count - 1))) - 0.5) * 0.42
            let wave = 0.42 + 0.58 * abs(sin(time * (2.5 + Double(i % 5) * 0.48) + Double(i) * 0.68))
            let target = activeMusic ? min(1.0, energy * centerWeight * (0.68 + wave * 0.65)) : 0.0
            let rate = target > eqBars[i] ? 9.5 : 5.2
            eqBars[i] += (target - eqBars[i]) * min(1.0, dt * rate)
            if eqBars[i] >= eqPeaks[i] {
                eqPeaks[i] = eqBars[i]
            } else {
                eqPeaks[i] = max(eqBars[i], eqPeaks[i] - dt * 0.34)
            }
        }

        if blinkTimer > 0 {
            blinkTimer = max(0, blinkTimer - dt)
        } else {
            nextBlinkIn -= dt
            if nextBlinkIn <= 0 {
                blinkTimer = 0.13
                nextBlinkIn = Double.random(in: 2.6...5.4)
            }
        }
        if nodTimer > 0 { nodTimer = max(0, nodTimer - dt) }

        modeTimer -= dt
        if mode == "walk" {
            let maxSpeed = activeMusic ? 0.125 : 0.100
            let dx = targetNormX - charNormX
            let dist = abs(dx)
            if dist < 0.008 {
                charNormX = targetNormX
                velNormX *= 0.5
                mode = activeMusic ? "dance" : "idle"
                modeTimer = activeMusic ? Double.random(in: 3.0...5.0) : Double.random(in: 2.6...4.6)
            } else {
                facingRight = dx > 0
                let desired = maxSpeed * min(1.0, max(0.24, dist / 0.08))
                let targetVel = (dx > 0 ? 1.0 : -1.0) * desired
                velNormX += (targetVel - velNormX) * min(1.0, dt * 8.0)
                charNormX += velNormX * dt
                walkPhase += abs(velNormX * dt) * 52.0
            }
        } else {
            velNormX += (0 - velNormX) * min(1.0, dt * 10.0)
            if activeMusic && mode == "idle" { mode = "dance" }
            else if !activeMusic && mode == "dance" { mode = "idle" }
            if modeTimer <= 0 {
                var nextX = Double.random(in: 0.16...0.84)
                if abs(nextX - charNormX) < 0.18 {
                    nextX = charNormX > 0.5 ? Double.random(in: 0.16...0.40) : Double.random(in: 0.60...0.84)
                }
                targetNormX = nextX
                facingRight = nextX >= charNormX
                mode = "walk"
                modeTimer = 7.0
            }
        }

        let targetBlend = (mode == "walk" && abs(velNormX) > 0.012) ? 1.0 : 0.0
        walkBlend += (targetBlend - walkBlend) * min(1.0, dt * 10.0)

        if blinkTimer > 0 {
            frameIndex = 2
            bobY = 0
            swayX = 0
        } else if walkBlend > 0.20 {
            frameIndex = 3 + (Int(walkPhase) % 4)
            bobY = round(-abs(sin((walkPhase / 2.0) * Double.pi)) * 1.5)
            swayX = 0
        } else if mode == "dance" {
            // Planted boots, calm musical breathing (NO wriggling sway or bob!)
            frameIndex = sin(time * 2.0) > 0.30 ? 1 : 0
            bobY = 0
            swayX = 0
        } else {
            frameIndex = sin(time * 1.45) > 0.35 ? 1 : 0
            bobY = 0
            swayX = 0
        }
        if nodTimer > 0 {
            frameIndex = 1
            bobY += 1.5
        }

        if activeMusic {
            noteCooldown -= dt
            if noteCooldown <= 0 {
                noteCooldown = Double.random(in: 0.55...1.05)
                spawnNote()
            }
        }

        for i in stride(from: particles.count - 1, through: 0, by: -1) {
            particles[i].life += dt
            if particles[i].life >= particles[i].maxLife {
                particles.remove(at: i)
                continue
            }
            particles[i].vy += particles[i].gravity * dt
            particles[i].x += particles[i].vx * dt
            particles[i].y += particles[i].vy * dt
        }
    }
}

struct GoblinPixelStageView: View {
    let isListening: Bool
    let isPlayingMedia: Bool
    let receivedKbps: Int
    let isForeground: Bool
    let formatBadge: String
    let sourceBadge: String
    let celebrationTick: Int
    var onPreviewConnectFX: (() -> Void)? = nil
    var onPreviewDisconnectFX: (() -> Void)? = nil

    @AppStorage("selectedPixelChar") private var selectedChar: Int = 2
    @AppStorage("selectedPixelBg") private var selectedBg: Int = 1
    @StateObject private var engine = GoblinStageEngine()

    private let wisps: [(bx: Double, by: Double, phase: Double, speed: Double, col: Color)] = [
        (0.16, 0.42, 0.2, 1.1, PixelPalette.gold),
        (0.34, 0.34, 1.8, 0.9, PixelPalette.blush),
        (0.68, 0.36, 3.1, 1.2, PixelPalette.coral),
        (0.84, 0.45, 4.5, 0.95, PixelPalette.gold),
        (0.50, 0.26, 2.4, 0.8, PixelPalette.white),
    ]

    var body: some View {
        let activeBg = (1...4).contains(selectedBg) ? selectedBg : 1
        let activeChar = (1...4).contains(selectedChar) ? selectedChar : 2

        VStack(spacing: 0) {
            TimelineView(.animation(minimumInterval: 0.016, paused: !isForeground)) { context in
                GeometryReader { geo in
                    let w = geo.size.width
                    let h = geo.size.height
                    let stoneFootY: CGFloat = h * 0.90

                    ZStack {
                        // Crisp 16-bit artist pixel art background (bg1..bg4, nearest-neighbor!)
                        Image("bg\(activeBg)")
                            .interpolation(.none)
                            .resizable()
                            .scaledToFill()
                            .frame(width: w, height: h, alignment: .bottom)
                            .clipped()

                        Canvas { ctx, size in
                            let t = engine.time

                            // Mood-matched subtle 16-bit atmosphere (Neon rain for city scenes, crimson motes for gothic!)
                            if activeBg == 3 {
                                for i in 0..<10 {
                                    let fi = Double(i)
                                    let px = ((fi * 0.13 + t * (0.022 + Double(i % 3) * 0.008) + sin(t * 1.4 + fi) * 0.02).truncatingRemainder(dividingBy: 1.0) + 1.0).truncatingRemainder(dividingBy: 1.0) * size.width
                                    let py = ((fi * 0.17 + t * (0.045 + Double(i % 4) * 0.012)).truncatingRemainder(dividingBy: 0.86)) * size.height
                                    let a = 0.25 + abs(sin(t * 1.8 + fi)) * 0.35
                                    ctx.fill(Path(CGRect(x: px - 1, y: py - 1, width: 3, height: 3)), with: .color(PixelPalette.pink.opacity(a * 0.45)))
                                    ctx.fill(Path(CGRect(x: px, y: py, width: 2, height: 2)), with: .color(PixelPalette.blush.opacity(a)))
                                }
                            } else {
                                let rainCol: Color = activeBg == 1 ? PixelPalette.ice.opacity(0.26) : (activeBg == 2 ? PixelPalette.mint.opacity(0.28) : PixelPalette.pink.opacity(0.26))
                                for i in 0..<16 {
                                    let fi = Double(i)
                                    let rx = ((fi * 0.067 + t * 0.08 + Double(i % 3) * 0.13).truncatingRemainder(dividingBy: 1.0)) * size.width
                                    let ry = ((fi * 0.11 + t * (0.48 + Double(i % 4) * 0.09)).truncatingRemainder(dividingBy: 0.90)) * size.height
                                    ctx.fill(Path(CGRect(x: rx, y: ry, width: 1.5, height: 7)), with: .color(rainCol))
                                }
                            }

                            let eqPal: [Color] = {
                                switch activeBg {
                                case 1:
                                    return [Color(red: 0.98, green: 0.45, blue: 0.09), PixelPalette.coral, PixelPalette.pink, PixelPalette.cyan, PixelPalette.white]
                                case 3:
                                    return [Color(red: 0.49, green: 0.13, blue: 0.81), Color(red: 0.75, green: 0.15, blue: 0.83), PixelPalette.crimson, PixelPalette.blush, PixelPalette.white]
                                case 4:
                                    return [Color(red: 0.49, green: 0.23, blue: 0.93), PixelPalette.pink, PixelPalette.coral, PixelPalette.goldBright, PixelPalette.white]
                                default:
                                    return [Color(red: 0.39, green: 0.40, blue: 0.95), PixelPalette.cyan, PixelPalette.lavender, PixelPalette.pink, PixelPalette.white]
                                }
                            }()
                            let barW: Double = 9
                            let gap: Double = 4
                            let maxSegs = 13
                            let totalW = Double(engine.eqBars.count) * (barW + gap) - gap
                            let startX = (size.width - totalW) / 2.0
                            let baseY = Double(stoneFootY) - 12
                            for idx in 0..<engine.eqBars.count {
                                let val = engine.eqBars[idx]
                                let peakVal = idx < engine.eqPeaks.count ? engine.eqPeaks[idx] : 0
                                guard val >= 0.035 || peakVal >= 0.05 else { continue }
                                let bx = startX + Double(idx) * (barW + gap)
                                let segs = val >= 0.035 ? max(2, min(maxSegs, Int(round(val * Double(maxSegs))))) : 0
                                if segs >= 2 {
                                    ctx.fill(Path(CGRect(x: bx, y: Double(stoneFootY) + 2, width: barW, height: 3)), with: .color(eqPal[1].opacity(0.24)))
                                }
                                for s in 0..<segs {
                                    let by = baseY - Double(s) * 6.5
                                    let ratio = Double(s) / Double(maxSegs - 1)
                                    let col: Color = ratio >= 0.78 ? eqPal[3] : (ratio >= 0.50 ? eqPal[2] : (ratio >= 0.24 ? eqPal[1] : eqPal[0]))
                                    ctx.fill(Path(CGRect(x: bx - 1, y: by - 1, width: barW + 2, height: 6.5)), with: .color(col.opacity(0.18)))
                                    ctx.fill(Path(CGRect(x: bx, y: by, width: barW, height: 4.5)), with: .color(col.opacity(0.68 + ratio * 0.16)))
                                    ctx.fill(Path(CGRect(x: bx, y: by, width: barW, height: 1.5)), with: .color(eqPal[4].opacity(0.32)))
                                }
                                if peakVal >= 0.08 {
                                    let pSeg = max(segs, min(maxSegs, Int(round(peakVal * Double(maxSegs)))))
                                    let py = baseY - Double(pSeg) * 6.5 + 1.5
                                    ctx.fill(Path(CGRect(x: bx, y: py, width: barW, height: 2.5)), with: .color(eqPal[4].opacity(0.88)))
                                }
                            }

                            for wisp in wisps {
                                let wx = wisp.bx * size.width + sin(t * wisp.speed + wisp.phase) * 8
                                let wy = wisp.by * size.height + cos(t * wisp.speed * 1.3 + wisp.phase) * 4
                                let pulse = 0.25 + abs(sin(t * 2.2 + wisp.phase)) * 0.45
                                ctx.fill(Path(CGRect(x: wx, y: wy, width: 2, height: 2)), with: .color(PixelPalette.white.opacity(pulse)))
                            }
                        }

                        // Chic Painterly Pixel Character standing cleanly on the unobstructed walkway!
                        let spriteH: CGFloat = min(168, max(126, h * 0.65))
                        let spriteW: CGFloat = spriteH * (84.0 / 128.0)
                        let charPosX = round(CGFloat(engine.charNormX) * w + CGFloat(engine.swayX))
                        Rectangle()
                            .fill(Color.black.opacity(0.44))
                            .frame(width: 36, height: 5)
                            .position(x: charPosX, y: stoneFootY)

                        Image("c\(activeChar)_\(engine.frameIndex)")
                            .interpolation(.none)
                            .resizable()
                            .scaledToFit()
                            .frame(width: spriteW, height: spriteH)
                            .scaleEffect(x: engine.facingRight ? 1 : -1, y: 1)
                            .position(
                                x: charPosX,
                                y: stoneFootY - spriteH * 0.485 + CGFloat(engine.bobY)
                            )

                        Canvas { ctx, size in
                            for pt in engine.particles {
                                let alpha = max(0.0, 1.0 - pt.life / pt.maxLife)
                                if alpha < 0.22 && Int(pt.life * 26) % 2 == 0 { continue }
                                let px = pt.x * size.width
                                let py = pt.y * size.height
                                let col = pt.color.opacity(min(1.0, alpha * 1.3))
                                switch pt.kind {
                                case .note:
                                    drawPixelNote(ctx: &ctx, x: px, y: py, px: 2.5, color: col)
                                case .star, .bigStar:
                                    drawPixelStar(ctx: &ctx, x: px, y: py, px: 2.5, color: col)
                                case .petal:
                                    drawPixelPetal(ctx: &ctx, x: px, y: py, px: 2.5, color: col)
                                case .blossom:
                                    drawPixelBlossom(ctx: &ctx, x: px, y: py, px: 2.5, color: col)
                                case .snow:
                                    drawPixelSnow(ctx: &ctx, x: px, y: py, px: 2.5, color: col)
                                case .diamond:
                                    drawPixelDiamond(ctx: &ctx, x: px, y: py, px: 2.5, color: col)
                                case .heart:
                                    drawPixelHeart(ctx: &ctx, x: px, y: py, px: 2.5, color: PixelPalette.coral.opacity(alpha))
                                case .square:
                                    ctx.fill(Path(CGRect(x: px, y: py, width: pt.size, height: pt.size)), with: .color(col))
                                }
                            }
                        }
                        .allowsHitTesting(false)

                        // Top HUD Chips only (bottom stays 100% clear for character boots & walkway!)
                        VStack {
                            HStack {
                                hudChip(formatBadge, tint: PixelPalette.mint)
                                Spacer()
                                hudChip(sourceBadge, tint: PixelPalette.gold)
                            }
                            .padding(8)
                            Spacer()
                        }
                        .allowsHitTesting(false)
                    }
                    .contentShape(Rectangle())
                    .gesture(
                        DragGesture(minimumDistance: 0)
                            .onEnded { value in
                                let nx = Double(value.location.x / max(1, w))
                                engine.tap(atNormalizedX: nx)
                            }
                    )
                }
                .onChange(of: context.date) { now in
                    engine.tick(
                        now: now,
                        isListening: isListening,
                        isPlayingMedia: isPlayingMedia,
                        kbps: receivedKbps
                    )
                }
            }

            Rectangle()
                .fill(PixelPalette.border)
                .frame(height: 2)

            // Dedicated Stage Footer Bar (Matches PC Dashboard — Zero Overlap with Character!)
            HStack(spacing: 6) {
                HStack(spacing: 3) {
                    ForEach(1...4, id: \.self) { cid in
                        let isSel = activeChar == cid
                        Button {
                            selectedChar = cid
                            engine.reactCharacterSwitch()
                        } label: {
                            Text("\(cid)")
                                .font(PixelFont.bold(10))
                                .foregroundColor(isSel ? PixelPalette.gold : PixelPalette.textMuted)
                                .frame(width: 22, height: 22)
                                .background(isSel ? Color(red: 0.19, green: 0.14, blue: 0.07) : PixelPalette.panelAlt)
                                .overlay(Rectangle().strokeBorder(isSel ? PixelPalette.gold : PixelPalette.border, lineWidth: 1.5))
                        }
                        .buttonStyle(PixelBounceButtonStyle())
                    }
                    Button {
                        selectedBg = (activeBg % 4) + 1
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    } label: {
                        Text("배경\(activeBg)")
                            .font(PixelFont.bold(9.5))
                            .foregroundColor(PixelPalette.mint)
                            .padding(.horizontal, 6)
                            .frame(height: 22)
                            .background(PixelPalette.mintBg)
                            .overlay(Rectangle().strokeBorder(PixelPalette.mint, lineWidth: 1.5))
                    }
                    .buttonStyle(PixelBounceButtonStyle())
                    .padding(.leading, 3)
                }
                Spacer(minLength: 4)
                if let onConnect = onPreviewConnectFX {
                    Button { onConnect() } label: {
                        Text("연결FX")
                            .font(PixelFont.bold(9.5))
                            .foregroundColor(PixelPalette.lavender)
                            .padding(.horizontal, 6)
                            .frame(height: 22)
                            .background(PixelPalette.lavenderBg)
                            .overlay(Rectangle().strokeBorder(PixelPalette.lavender, lineWidth: 1.5))
                    }
                    .buttonStyle(PixelBounceButtonStyle())
                }
                if let onDisconnect = onPreviewDisconnectFX {
                    Button { onDisconnect() } label: {
                        Text("해제FX")
                            .font(PixelFont.bold(9.5))
                            .foregroundColor(PixelPalette.cyan)
                            .padding(.horizontal, 6)
                            .frame(height: 22)
                            .background(PixelPalette.iceBg)
                            .overlay(Rectangle().strokeBorder(PixelPalette.cyan, lineWidth: 1.5))
                    }
                    .buttonStyle(PixelBounceButtonStyle())
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .background(PixelPalette.well)
        }
        .onChange(of: celebrationTick) { _ in
            engine.reactConnect()
        }
        .pixelBox(
            background: PixelPalette.well,
            border: isListening ? PixelPalette.prism[Int(engine.time * 2.5) % PixelPalette.prism.count] : PixelPalette.borderHi
        )
    }

    private func hudChip(_ text: String, tint: Color) -> some View {
        Text(text)
            .font(PixelFont.bold(10.5))
            .foregroundColor(tint)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(PixelPalette.well.opacity(0.86))
            .overlay(Rectangle().strokeBorder(tint.opacity(0.85), lineWidth: 1.5))
    }
}
