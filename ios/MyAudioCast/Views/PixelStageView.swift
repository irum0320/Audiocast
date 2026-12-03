import SwiftUI
import UIKit

// MARK: - 16-bit Goblin-World Pixel Palette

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
    static let goldBg = Color(red: 0.200, green: 0.153, blue: 0.078)     // #332714
    static let coral = Color(red: 0.984, green: 0.443, blue: 0.522)      // #FB7185
    static let coralBg = Color(red: 0.239, green: 0.094, blue: 0.145)    // #3D1825
    static let pink = Color(red: 0.957, green: 0.447, blue: 0.714)       // #F472B6
    static let lavender = Color(red: 0.769, green: 0.710, blue: 0.992)   // #C4B5FD
    static let lavenderBg = Color(red: 0.137, green: 0.098, blue: 0.239) // #23193D
    static let white = Color(red: 1.0, green: 0.992, blue: 0.969)        // #FFFDF7

    static let prism: [Color] = [
        mint, cyan, lavender, pink, coral, gold, white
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
                                // Quantize sweep into 10 crisp retro pixel steps!
                                let stepP = floor((t / 0.42) * 10.0) / 10.0
                                let px: Double = 3.0
                                let bandX = floor((stepP * (size.width + 64.0) - 32.0) / px) * px
                                let rows = Int(ceil(size.height / px))

                                for row in 0..<rows {
                                    let ry = Double(row) * px
                                    // Crisp diagonal stair-step shift every 2 rows
                                    let diagShift = -Double(row / 2) * px
                                    let cx = bandX + diagShift

                                    // Solid bright pixel core (3px wide x 3px tall blocks)
                                    ctx.fill(
                                        Path(CGRect(x: cx, y: ry, width: px * 3, height: px)),
                                        with: .color(PixelPalette.white.opacity(0.32))
                                    )
                                    // Checkerboard dithered left & right pixel edges!
                                    if row % 2 == 0 {
                                        ctx.fill(
                                            Path(CGRect(x: cx - px, y: ry, width: px, height: px)),
                                            with: .color(PixelPalette.white.opacity(0.24))
                                        )
                                        ctx.fill(
                                            Path(CGRect(x: cx + px * 3, y: ry, width: px, height: px)),
                                            with: .color(PixelPalette.white.opacity(0.24))
                                        )
                                    } else {
                                        ctx.fill(
                                            Path(CGRect(x: cx - px * 2, y: ry, width: px, height: px)),
                                            with: .color(PixelPalette.white.opacity(0.18))
                                        )
                                        ctx.fill(
                                            Path(CGRect(x: cx + px * 4, y: ry, width: px, height: px)),
                                            with: .color(PixelPalette.white.opacity(0.18))
                                        )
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
            .animation(.spring(response: 0.18, dampingFraction: 0.55), value: configuration.isPressed)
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

// MARK: - Pixel Particle, Ring & Screen-Edge Cascade Models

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
    case note
    case heart
}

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
}

private struct PixelRing {
    var x: Double
    var y: Double
    var r: Double
    var maxR: Double
    var life: Double
    var maxLife: Double
    var color: Color
}

private struct PixelEdgeCascade {
    var life: Double
    var maxLife: Double
    var emitAccum: Double
    var hitTopCorners: Bool
    var hitBottomCorners: Bool
    var hitBottomMerge: Bool
}

// MARK: - Global Full-Screen Pixel FX Manager (Ultra-Code Perimeter Cascade!)

final class PixelFXManager: ObservableObject {
    @Published fileprivate var particles: [PixelParticle] = []
    @Published fileprivate var rings: [PixelRing] = []
    @Published fileprivate var cascades: [PixelEdgeCascade] = []
    @Published var stageCelebrationTick: Int = 0

    var isActive: Bool {
        !particles.isEmpty || !rings.isEmpty || !cascades.isEmpty
    }

    private var lastTickDate: Date?

    func burst(atNormalized pt: CGPoint = CGPoint(x: 0.5, y: 0.5), style: PixelBurstStyle = .tap) {
        let generator = UIImpactFeedbackGenerator(style: style == .tap ? .light : .medium)
        generator.impactOccurred()

        let count: Int
        switch style {
        case .tap: count = 16
        case .major: count = 28
        case .connect: count = 48
        }

        for i in 0..<count {
            let angle = (Double.pi * 2.0 * Double(i) / Double(count)) + Double.random(in: -0.25...0.25)
            let speed: Double
            switch style {
            case .tap: speed = Double.random(in: 0.16...0.40)
            case .major: speed = Double.random(in: 0.24...0.58)
            case .connect: speed = Double.random(in: 0.28...0.78)
            }

            let roll = Double.random(in: 0...1)
            let kind: PixelParticleKind
            if style == .connect && roll < 0.24 {
                kind = .note
            } else if roll < 0.36 {
                kind = .star
            } else if roll < 0.58 {
                kind = .diamond
            } else {
                kind = .square
            }

            particles.append(PixelParticle(
                x: Double(pt.x),
                y: Double(pt.y),
                prevX: Double(pt.x),
                prevY: Double(pt.y),
                vx: cos(angle) * speed,
                vy: sin(angle) * speed - (style == .connect ? 0.16 : 0.08),
                gravity: style == .connect ? 0.46 : 0.40,
                life: 0,
                maxLife: Double.random(in: style == .connect ? 0.48...0.95 : 0.32...0.62),
                size: Double.random(in: 0...1) < 0.55 ? 5 : 3,
                color: PixelPalette.prism[i % PixelPalette.prism.count],
                kind: kind,
                trail: style != .tap && i % 3 == 0
            ))
        }

        if style == .major || style == .connect {
            rings.append(PixelRing(
                x: Double(pt.x),
                y: Double(pt.y),
                r: 8,
                maxR: style == .connect ? 120 : 62,
                life: 0,
                maxLife: style == .connect ? 0.54 : 0.32,
                color: style == .connect ? PixelPalette.mint : PixelPalette.gold
            ))
            rings.append(PixelRing(
                x: Double(pt.x),
                y: Double(pt.y),
                r: 4,
                maxR: style == .connect ? 82 : 42,
                life: 0,
                maxLife: style == .connect ? 0.42 : 0.24,
                color: style == .connect ? PixelPalette.pink : PixelPalette.mint
            ))
        }
        lastTickDate = Date()
    }

    /// Ultra-Code style full-screen 4-edge prismatic cascade + inward starburst!
    func celebrateConnection() {
        stageCelebrationTick &+= 1
        let gen = UIImpactFeedbackGenerator(style: .heavy)
        gen.impactOccurred()

        cascades.append(PixelEdgeCascade(
            life: 0,
            maxLife: 1.55,
            emitAccum: 0,
            hitTopCorners: false,
            hitBottomCorners: false,
            hitBottomMerge: false
        ))
        spawnEdgeBurst(nx: 0.5, ny: 0.01, dirX: 0, dirY: 1, count: 22)
        lastTickDate = Date()
    }

    fileprivate func sampleHalfPerimeter(u: Double, side: Double) -> (x: Double, y: Double, nx: Double, ny: Double) {
        // Approximate iPhone portrait perimeter weighting (width=1, height=2)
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

    private func spawnEdgeBurst(nx: Double, ny: Double, dirX: Double, dirY: Double, count: Int) {
        let baseA = atan2(dirY, dirX)
        for i in 0..<count {
            let a = baseA + Double.random(in: -0.95...0.95)
            let sp = Double.random(in: 0.18...0.64)
            let r = Double.random(in: 0...1)
            let kind: PixelParticleKind
            if r < 0.15 { kind = .bigStar }
            else if r < 0.36 { kind = .star }
            else if r < 0.54 { kind = .note }
            else if r < 0.74 { kind = .diamond }
            else { kind = .square }

            particles.append(PixelParticle(
                x: nx,
                y: ny,
                prevX: nx,
                prevY: ny,
                vx: cos(a) * sp,
                vy: sin(a) * sp * 0.55,
                gravity: 0.14,
                life: 0,
                maxLife: Double.random(in: 0.48...1.02),
                size: Double.random(in: 0...1) < 0.6 ? 5 : 3,
                color: PixelPalette.prism[i % PixelPalette.prism.count],
                kind: kind,
                trail: Double.random(in: 0...1) < 0.45
            ))
        }
        rings.append(PixelRing(
            x: nx,
            y: ny,
            r: 6,
            maxR: 68,
            life: 0,
            maxLife: 0.36,
            color: PixelPalette.prism.randomElement() ?? PixelPalette.mint
        ))
    }

    func step(now: Date) {
        guard isActive else {
            lastTickDate = nil
            return
        }
        let dt = min(0.05, max(0.008, lastTickDate.map { now.timeIntervalSince($0) } ?? 0.016))
        lastTickDate = now

        // Update screen-edge cascades
        for i in stride(from: cascades.count - 1, through: 0, by: -1) {
            cascades[i].life += dt
            if cascades[i].life >= cascades[i].maxLife {
                cascades.remove(at: i)
                continue
            }
            let p = cascades[i].life / cascades[i].maxLife
            let leadU = min(1.0, p / 0.68)

            // Corner starburst milestones (hw=0.5, h=2.0, total=3.0 => top=0.167, bottom=0.833)
            if !cascades[i].hitTopCorners && leadU >= 0.167 {
                cascades[i].hitTopCorners = true
                spawnEdgeBurst(nx: 0.015, ny: 0.015, dirX: 1, dirY: 1, count: 16)
                spawnEdgeBurst(nx: 0.985, ny: 0.015, dirX: -1, dirY: 1, count: 16)
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
            }
            if !cascades[i].hitBottomCorners && leadU >= 0.833 {
                cascades[i].hitBottomCorners = true
                spawnEdgeBurst(nx: 0.015, ny: 0.985, dirX: 1, dirY: -1, count: 16)
                spawnEdgeBurst(nx: 0.985, ny: 0.985, dirX: -1, dirY: -1, count: 16)
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
            }
            if !cascades[i].hitBottomMerge && leadU >= 0.99 {
                cascades[i].hitBottomMerge = true
                spawnEdgeBurst(nx: 0.5, ny: 0.985, dirX: 0, dirY: -1, count: 24)
                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            }

            if leadU < 1.0 {
                cascades[i].emitAccum += dt * 64.0
                while cascades[i].emitAccum >= 1.0 {
                    cascades[i].emitAccum -= 1.0
                    for side in [-1.0, 1.0] {
                        let pt = sampleHalfPerimeter(u: leadU, side: side)
                        let baseA = atan2(pt.ny, pt.nx) + Double.random(in: -0.65...0.65)
                        let sp = Double.random(in: 0.14...0.48)
                        let r = Double.random(in: 0...1)
                        let kind: PixelParticleKind = r < 0.24 ? .star : (r < 0.44 ? .diamond : (r < 0.54 ? .note : .square))
                        let colIdx = Int(cascades[i].life * 26.0 + Double.random(in: 0...4)) % PixelPalette.prism.count
                        particles.append(PixelParticle(
                            x: pt.x,
                            y: pt.y,
                            prevX: pt.x,
                            prevY: pt.y,
                            vx: cos(baseA) * sp,
                            vy: sin(baseA) * sp * 0.55,
                            gravity: 0.10,
                            life: 0,
                            maxLife: Double.random(in: 0.36...0.78),
                            size: Double.random(in: 0...1) < 0.6 ? 5 : 3,
                            color: PixelPalette.prism[colIdx],
                            kind: kind,
                            trail: Double.random(in: 0...1) < 0.4
                        ))
                    }
                }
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
            if particles[i].life >= particles[i].maxLife {
                particles.remove(at: i)
                continue
            }
            particles[i].prevX = particles[i].x
            particles[i].prevY = particles[i].y
            particles[i].vy += particles[i].gravity * dt
            particles[i].vx *= 0.955
            particles[i].vy *= 0.975
            particles[i].x += particles[i].vx * dt
            particles[i].y += particles[i].vy * dt
        }
    }

    func clearAll() {
        particles.removeAll()
        rings.removeAll()
        cascades.removeAll()
        lastTickDate = nil
    }
}

// MARK: - Crisp Pixel Drawing Primitives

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

// MARK: - Full-Screen Overlay Rendering Edge Cascades + Button Bursts

struct PixelBurstOverlay: View {
    @ObservedObject var fx: PixelFXManager
    let isForeground: Bool

    var body: some View {
        TimelineView(.animation(minimumInterval: 0.030, paused: !isForeground || !fx.isActive)) { context in
            Canvas { ctx, size in
                // 1. ULTRA-CODE PRISMATIC EDGE PERIMETER CASCADE
                for cascade in fx.cascades {
                    let p = cascade.life / cascade.maxLife
                    let leadU = min(1.0, p / 0.68)
                    let trailU = max(0.0, (p - 0.16) / 0.68)
                    let fade = p < 0.72 ? 1.0 : max(0.0, 1.0 - (p - 0.72) / 0.28)
                    let steps = 96
                    let shift = Int(cascade.life * 22.0)

                    for side in [-1.0, 1.0] {
                        for s in 0...steps {
                            let u = (Double(s) / Double(steps)) * leadU
                            if u < trailU * 0.65 { continue }
                            let pt = fx.sampleHalfPerimeter(u: u, side: side)
                            let sx = pt.x * size.width
                            let sy = pt.y * size.height
                            let isHead = (leadU - u) < 0.045 && leadU < 1.0
                            let colIdx = (Int(Double(s) * 0.4) + shift) % PixelPalette.prism.count
                            let col = isHead ? PixelPalette.white : PixelPalette.prism[colIdx]

                            // Outer vivid chunky pixel rim
                            ctx.fill(
                                Path(CGRect(x: sx - 4, y: sy - 4, width: 8, height: 8)),
                                with: .color(col.opacity(fade * (isHead ? 1.0 : 0.9)))
                            )
                            // Inner chromatic pixel halo
                            let nextCol = PixelPalette.prism[(colIdx + 1) % PixelPalette.prism.count]
                            ctx.fill(
                                Path(CGRect(x: sx + pt.nx * 7 - 4, y: sy + pt.ny * 7 - 4, width: 8, height: 8)),
                                with: .color(nextCol.opacity(fade * (isHead ? 0.65 : 0.34)))
                            )
                        }

                        if leadU < 1.0 {
                            let head = fx.sampleHalfPerimeter(u: leadU, side: side)
                            drawPixelBigStar(
                                ctx: &ctx,
                                x: head.x * size.width,
                                y: head.y * size.height,
                                px: 3.5,
                                color: PixelPalette.white
                            )
                        }
                    }
                }

                // 2. Rings
                for ring in fx.rings {
                    let p = ring.life / ring.maxLife
                    let r = ring.r + (ring.maxR - ring.r) * (1.0 - (1.0 - p) * (1.0 - p))
                    let alpha = max(0.0, 1.0 - p)
                    drawPixelRing(
                        ctx: &ctx,
                        cx: ring.x * size.width,
                        cy: ring.y * size.height,
                        radius: r,
                        px: 3,
                        color: ring.color.opacity(alpha)
                    )
                }

                // 3. Particles
                for pt in fx.particles {
                    let alpha = max(0.0, 1.0 - pt.life / pt.maxLife)
                    if alpha < 0.22 && Int(pt.life * 30) % 2 == 0 { continue }
                    let px = pt.x * size.width
                    let py = pt.y * size.height
                    let col = pt.color.opacity(min(1.0, alpha * 1.35))

                    if pt.trail {
                        let tx = pt.prevX * size.width
                        let ty = pt.prevY * size.height
                        ctx.fill(Path(CGRect(x: tx, y: ty, width: 3, height: 3)), with: .color(pt.color.opacity(alpha * 0.45)))
                    }

                    switch pt.kind {
                    case .bigStar:
                        drawPixelBigStar(ctx: &ctx, x: px, y: py, px: 3, color: col)
                    case .star:
                        drawPixelStar(ctx: &ctx, x: px, y: py, px: 3, color: col)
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
        .allowsHitTesting(false)
    }
}

// MARK: - Goblin-World Live Pixel Diorama Stage (Uncropped + Black Ponytail Girl)

private final class GoblinStageEngine: ObservableObject {
    @Published var charNormX: Double = 0.44
    @Published var facingRight: Bool = true
    @Published var spriteName: String = "char_idle"
    @Published var jumpOffset: Double = 0
    @Published var bobY: Double = 0
    @Published var time: Double = 0
    @Published var eqBars: [Double] = Array(repeating: 0, count: 14)
    @Published fileprivate var particles: [PixelParticle] = []
    @Published fileprivate var rings: [PixelRing] = []

    private var targetNormX: Double = 0.68
    private var mode: String = "walk"
    private var modeTimer: Double = 2.6
    private var walkPhase: Double = 0
    private var jumpVel: Double = 0
    private var cheerTimer: Double = 0
    private var noteCooldown: Double = 0.3
    private var lastTick: Date?

    func tap(atNormalizedX nx: Double) {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        if abs(nx - charNormX) < 0.16 {
            jumpAndCheer(celebration: false)
        } else {
            targetNormX = min(0.86, max(0.14, nx))
            facingRight = targetNormX >= charNormX
            mode = "walk"
            modeTimer = 3.4
            spawnStageBurst(nx: nx, ny: 0.72, count: 12, withNotes: false)
        }
    }

    func jumpAndCheer(celebration: Bool) {
        jumpVel = celebration ? 156 : 116
        cheerTimer = celebration ? 1.65 : 0.90
        spawnStageBurst(nx: charNormX, ny: 0.64, count: celebration ? 34 : 16, withNotes: celebration)
        if celebration {
            rings.append(PixelRing(x: charNormX, y: 0.62, r: 8, maxR: 98, life: 0, maxLife: 0.65, color: PixelPalette.mint))
            rings.append(PixelRing(x: charNormX, y: 0.62, r: 4, maxR: 68, life: 0, maxLife: 0.50, color: PixelPalette.gold))
            rings.append(PixelRing(x: charNormX, y: 0.62, r: 2, maxR: 44, life: 0, maxLife: 0.38, color: PixelPalette.pink))
        }
    }

    private func spawnStageBurst(nx: Double, ny: Double, count: Int, withNotes: Bool) {
        for i in 0..<count {
            let a = (Double.pi * 2.0 * Double(i) / Double(count)) + Double.random(in: -0.3...0.3)
            let sp = Double.random(in: withNotes ? 0.18...0.56 : 0.12...0.32)
            let roll = Double.random(in: 0...1)
            let kind: PixelParticleKind
            if withNotes && roll < 0.28 { kind = .note }
            else if roll < 0.46 { kind = .star }
            else if roll < 0.60 { kind = .heart }
            else if roll < 0.78 { kind = .diamond }
            else { kind = .square }

            particles.append(PixelParticle(
                x: nx,
                y: ny,
                prevX: nx,
                prevY: ny,
                vx: cos(a) * sp,
                vy: sin(a) * sp - 0.18,
                gravity: (kind == .note || kind == .heart) ? -0.10 : 0.36,
                life: 0,
                maxLife: Double.random(in: 0.58...1.18),
                size: Double.random(in: 0...1) < 0.55 ? 4 : 3,
                color: PixelPalette.prism[i % PixelPalette.prism.count],
                kind: kind,
                trail: false
            ))
        }
    }

    private func spawnNote() {
        particles.append(PixelParticle(
            x: charNormX + Double.random(in: -0.05...0.05),
            y: 0.48 + Double.random(in: -0.04...0.04),
            prevX: charNormX,
            prevY: 0.48,
            vx: Double.random(in: -0.06...0.06),
            vy: Double.random(in: -0.22 ... -0.12),
            gravity: -0.04,
            life: 0,
            maxLife: Double.random(in: 1.05...1.55),
            size: 3,
            color: PixelPalette.prism.randomElement() ?? PixelPalette.mint,
            kind: Double.random(in: 0...1) < 0.72 ? .note : .star,
            trail: false
        ))
    }

    func tick(now: Date, isListening: Bool, isPlayingMedia: Bool, kbps: Int) {
        let dt = min(0.12, max(0.016, lastTick.map { now.timeIntervalSince($0) } ?? 0.05))
        lastTick = now
        time += dt

        let activeMusic = isListening && (isPlayingMedia || kbps > 20)
        let energy = activeMusic ? min(1.0, max(0.45, Double(kbps) / 280.0)) : (isListening ? 0.28 : 0.0)

        for i in 0..<eqBars.count {
            let wave = abs(sin(time * (3.1 + Double(i) * 0.42) + Double(i) * 0.75))
            let target = activeMusic ? min(1.0, energy * (0.55 + wave * 0.9)) : 0.0
            eqBars[i] += (target - eqBars[i]) * min(1.0, dt * 8.0)
        }

        if jumpOffset > 0 || jumpVel != 0 {
            jumpOffset += jumpVel * dt
            jumpVel -= 390 * dt
            if jumpOffset <= 0 {
                jumpOffset = 0
                jumpVel = 0
            }
        }

        if cheerTimer > 0 { cheerTimer = max(0, cheerTimer - dt) }

        modeTimer -= dt
        if cheerTimer <= 0 {
            if mode == "walk" {
                let speed = activeMusic ? 0.11 : 0.075
                let dx = targetNormX - charNormX
                if abs(dx) < 0.012 {
                    charNormX = targetNormX
                    mode = activeMusic ? "dance" : "idle"
                    modeTimer = activeMusic ? Double.random(in: 2.8...4.6) : Double.random(in: 1.8...3.2)
                } else {
                    facingRight = dx > 0
                    charNormX += (dx > 0 ? 1.0 : -1.0) * speed * dt
                    walkPhase += dt * (activeMusic ? 7.0 : 5.2)
                }
            } else {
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
                    modeTimer = 6.0
                }
            }
        }

        if cheerTimer > 0 {
            spriteName = "char_cheer"
            bobY = 0
        } else if mode == "walk" {
            let step = Int(walkPhase) % 2
            spriteName = step == 0 ? "char_walk" : "char_idle"
            bobY = step == 0 ? -2 : 0
        } else if mode == "dance" {
            let beat = Int(time * 4.5) % 2
            spriteName = beat == 0 ? "char_dance" : "char_idle"
            bobY = beat == 0 ? -3 : 0
        } else {
            spriteName = "char_idle"
            bobY = Int(time * 2.0) % 2 == 0 ? 0 : -1.5
        }

        if activeMusic {
            noteCooldown -= dt
            if noteCooldown <= 0 {
                noteCooldown = Double.random(in: 0.40...0.80)
                spawnNote()
            }
        }

        for i in stride(from: rings.count - 1, through: 0, by: -1) {
            rings[i].life += dt
            if rings[i].life >= rings[i].maxLife { rings.remove(at: i) }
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
    var onPreviewFX: (() -> Void)? = nil

    @StateObject private var engine = GoblinStageEngine()

    private let wisps: [(bx: Double, by: Double, phase: Double, speed: Double, col: Color)] = [
        (0.16, 0.42, 0.2, 1.1, PixelPalette.mint),
        (0.34, 0.34, 1.8, 0.9, PixelPalette.gold),
        (0.68, 0.36, 3.1, 1.2, PixelPalette.mint),
        (0.84, 0.45, 4.5, 0.95, PixelPalette.gold),
        (0.50, 0.26, 2.4, 0.8, PixelPalette.lavender),
    ]

    var body: some View {
        TimelineView(.animation(minimumInterval: isListening ? 0.055 : 0.095, paused: !isForeground)) { context in
            GeometryReader { geo in
                let w = geo.size.width
                let h = geo.size.height
                let spriteSize: CGFloat = min(124, max(92, h * 0.46))
                let grassFootY: CGFloat = h * 0.90

                ZStack {
                    // 1. Uncropped Crisp Wuxia Moonlit Bamboo Background
                    Image("goblin_bg")
                        .interpolation(.none)
                        .resizable()
                        .scaledToFill()
                        .frame(width: w, height: h, alignment: .bottom)
                        .clipped()

                    // 2. Animated Stars, Drifting Plum Petals, Prismatic EQ, Spirit Wisps & Magic Rings
                    Canvas { ctx, size in
                        let t = engine.time

                        for i in 0..<16 {
                            let sx = Double((i * 71 + 19) % 100) / 100.0 * size.width
                            let sy = Double((i * 37 + 9) % 34) / 100.0 * size.height
                            let tw = sin(t * 2.4 + Double(i) * 0.9)
                            if tw > 0.35 {
                                let c = tw > 0.8 ? PixelPalette.gold : PixelPalette.white
                                ctx.fill(Path(CGRect(x: sx, y: sy, width: 2.5, height: 2.5)), with: .color(c))
                            }
                        }

                        // Drifting Wuxia plum-blossom pixel petals (매화 꽃잎)
                        for i in 0..<9 {
                            let fi = Double(i)
                            let px = ((fi * 0.13 + t * (0.032 + Double(i % 3) * 0.012) + sin(t * 1.5 + fi) * 0.02).truncatingRemainder(dividingBy: 1.0) + 1.0).truncatingRemainder(dividingBy: 1.0) * size.width
                            let py = ((fi * 0.17 + t * (0.075 + Double(i % 4) * 0.018)).truncatingRemainder(dividingBy: 0.88)) * size.height
                            ctx.fill(Path(CGRect(x: px, y: py, width: 4, height: 2.5)), with: .color(Color(red: 0.988, green: 0.812, blue: 0.910)))
                            ctx.fill(Path(CGRect(x: px + 2, y: py + 2, width: 2.5, height: 2.5)), with: .color(PixelPalette.pink))
                        }

                        // Audio-reactive prismatic pixel equalizer
                        let barW: Double = 6
                        let gap: Double = 4
                        let totalW = Double(engine.eqBars.count) * (barW + gap) - gap
                        let startX = (size.width - totalW) / 2.0
                        let baseY = Double(grassFootY) - 6
                        for (idx, val) in engine.eqBars.enumerated() {
                            guard val > 0.04 else { continue }
                            let segs = max(1, min(9, Int(round(val * 9.0))))
                            let bx = startX + Double(idx) * (barW + gap)
                            for s in 0..<segs {
                                let by = baseY - Double(s) * 5.0
                                let col: Color = s >= 7 ? PixelPalette.pink : (s >= 5 ? PixelPalette.gold : (s >= 2 ? PixelPalette.mint : PixelPalette.mint.opacity(0.55)))
                                ctx.fill(Path(CGRect(x: bx, y: by, width: barW, height: 3)), with: .color(col))
                            }
                        }

                        // Floating spirit wisps
                        for wisp in wisps {
                            let wx = wisp.bx * size.width + sin(t * wisp.speed + wisp.phase) * 10
                            let wy = wisp.by * size.height + cos(t * wisp.speed * 1.3 + wisp.phase) * 6
                            ctx.fill(Path(CGRect(x: wx - 5, y: wy - 5, width: 11, height: 11)), with: .color(wisp.col.opacity(0.22)))
                            ctx.fill(Path(CGRect(x: wx - 2, y: wy - 3, width: 5, height: 6)), with: .color(wisp.col))
                            ctx.fill(Path(CGRect(x: wx, y: wy - 6, width: 2, height: 3)), with: .color(wisp.col))
                            ctx.fill(Path(CGRect(x: wx, y: wy - 1, width: 2, height: 2)), with: .color(PixelPalette.white))
                        }

                        for ring in engine.rings {
                            let p = ring.life / ring.maxLife
                            let r = ring.r + (ring.maxR - ring.r) * (1.0 - (1.0 - p) * (1.0 - p))
                            drawPixelRing(
                                ctx: &ctx,
                                cx: ring.x * size.width,
                                cy: ring.y * size.height,
                                radius: r,
                                px: 3,
                                color: ring.color.opacity(max(0, 1.0 - p))
                            )
                        }
                    }

                    // 3. Soft Ground Shadow + Black-Ponytail Pixel Girl Sprite
                    let charPosX = CGFloat(engine.charNormX) * w
                    let shadowScale = max(0.45, 1.0 - engine.jumpOffset / 65.0)
                    Rectangle()
                        .fill(Color.black.opacity(0.48))
                        .frame(width: 36 * shadowScale, height: 5)
                        .position(x: charPosX, y: grassFootY)

                    let shouldFlip = !engine.facingRight && engine.spriteName != "char_dance" && engine.spriteName != "char_cheer"
                    Image(engine.spriteName)
                        .interpolation(.none)
                        .resizable()
                        .scaledToFit()
                        .frame(width: spriteSize, height: spriteSize)
                        .scaleEffect(x: shouldFlip ? -1 : 1, y: 1)
                        .position(
                            x: charPosX,
                            y: grassFootY - spriteSize * 0.48 + CGFloat(engine.bobY - engine.jumpOffset)
                        )

                    // 4. Foreground Pixel Notes, Hearts, Diamonds & Sparkles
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

                    // 5. Crisp Top HUD Chips & Bottom-Right FX Trigger
                    VStack {
                        HStack {
                            hudChip(formatBadge, tint: PixelPalette.mint)
                            Spacer()
                            hudChip(sourceBadge, tint: PixelPalette.gold)
                        }
                        .padding(10)
                        Spacer()
                        if let onPreviewFX = onPreviewFX {
                            HStack {
                                Spacer()
                                Button {
                                    onPreviewFX()
                                } label: {
                                    Text("FX")
                                        .font(PixelFont.bold(10))
                                        .foregroundColor(PixelPalette.lavender)
                                        .padding(.horizontal, 7)
                                        .padding(.vertical, 3)
                                        .background(PixelPalette.lavenderBg.opacity(0.9))
                                        .overlay(Rectangle().strokeBorder(PixelPalette.lavender, lineWidth: 1.5))
                                }
                                .buttonStyle(PixelBounceButtonStyle())
                            }
                            .padding(.trailing, 8)
                            .padding(.bottom, 8)
                        }
                    }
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
        .onChange(of: celebrationTick) { _ in
            engine.jumpAndCheer(celebration: true)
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
