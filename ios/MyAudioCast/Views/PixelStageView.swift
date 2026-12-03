import SwiftUI
import UIKit

// MARK: - 16-bit Goblin-World Pixel Palette

enum PixelPalette {
    static let bg = Color(red: 0.059, green: 0.071, blue: 0.129)         // #0F1221
    static let panel = Color(red: 0.098, green: 0.118, blue: 0.204)      // #191E34
    static let panelAlt = Color(red: 0.075, green: 0.090, blue: 0.161)   // #131729
    static let well = Color(red: 0.051, green: 0.063, blue: 0.114)       // #0D101D
    static let border = Color(red: 0.200, green: 0.235, blue: 0.388)     // #333C63
    static let borderHi = Color(red: 0.294, green: 0.341, blue: 0.541)   // #4B578A
    static let shadow = Color(red: 0.027, green: 0.035, blue: 0.071)     // #070912

    static let text = Color(red: 0.953, green: 0.937, blue: 0.902)       // #F3EFE6
    static let textMuted = Color(red: 0.635, green: 0.675, blue: 0.796)  // #A2ACCB
    static let textDim = Color(red: 0.435, green: 0.478, blue: 0.620)    // #6F7A9E

    static let mint = Color(red: 0.369, green: 0.918, blue: 0.831)       // #5EEAD4
    static let mintBg = Color(red: 0.090, green: 0.235, blue: 0.235)     // #173C3C
    static let gold = Color(red: 0.984, green: 0.749, blue: 0.141)       // #FBBF24
    static let goldBg = Color(red: 0.200, green: 0.153, blue: 0.078)     // #332714
    static let coral = Color(red: 0.984, green: 0.443, blue: 0.522)      // #FB7185
    static let coralBg = Color(red: 0.239, green: 0.094, blue: 0.145)    // #3D1825
    static let lavender = Color(red: 0.769, green: 0.710, blue: 0.992)   // #C4B5FD
    static let white = Color(red: 1.0, green: 0.992, blue: 0.969)        // #FFFDF7
}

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

extension View {
    func pixelBox(background: Color = PixelPalette.panel, border: Color = PixelPalette.border) -> some View {
        modifier(PixelBoxModifier(background: background, border: border))
    }
}

// MARK: - Pixel Particle Models & Global Burst Engine

enum PixelBurstStyle {
    case tap
    case major
    case connect
}

private enum PixelParticleKind {
    case square
    case star
    case note
    case heart
}

private struct PixelParticle {
    var x: Double
    var y: Double
    var vx: Double
    var vy: Double
    var gravity: Double
    var life: Double
    var maxLife: Double
    var size: Double
    var color: Color
    var kind: PixelParticleKind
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

final class PixelFXManager: ObservableObject {
    @Published fileprivate var particles: [PixelParticle] = []
    @Published fileprivate var rings: [PixelRing] = []
    @Published var stageCelebrationTick: Int = 0

    var isActive: Bool {
        !particles.isEmpty || !rings.isEmpty
    }

    private var lastTickDate: Date?

    func burst(atNormalized pt: CGPoint = CGPoint(x: 0.5, y: 0.5), style: PixelBurstStyle = .tap) {
        let generator = UIImpactFeedbackGenerator(style: style == .tap ? .light : .medium)
        generator.impactOccurred()

        let colors: [Color]
        let count: Int
        switch style {
        case .tap:
            colors = [PixelPalette.mint, PixelPalette.gold, PixelPalette.lavender, PixelPalette.white]
            count = 14
        case .major:
            colors = [PixelPalette.gold, PixelPalette.mint, PixelPalette.white, PixelPalette.lavender]
            count = 22
        case .connect:
            colors = [PixelPalette.mint, PixelPalette.gold, PixelPalette.lavender, PixelPalette.coral, PixelPalette.white]
            count = 40
        }

        for i in 0..<count {
            let angle = (Double.pi * 2.0 * Double(i) / Double(count)) + Double.random(in: -0.25...0.25)
            let speed: Double
            switch style {
            case .tap: speed = Double.random(in: 0.14...0.36)
            case .major: speed = Double.random(in: 0.22...0.52)
            case .connect: speed = Double.random(in: 0.26...0.74)
            }

            let roll = Double.random(in: 0...1)
            let kind: PixelParticleKind
            if style == .connect && roll < 0.25 {
                kind = .note
            } else if roll < 0.42 {
                kind = .star
            } else {
                kind = .square
            }

            particles.append(PixelParticle(
                x: Double(pt.x),
                y: Double(pt.y),
                vx: cos(angle) * speed,
                vy: sin(angle) * speed - (style == .connect ? 0.16 : 0.08),
                gravity: style == .connect ? 0.48 : 0.42,
                life: 0,
                maxLife: Double.random(in: style == .connect ? 0.45...0.92 : 0.32...0.60),
                size: Double.random(in: 0...1) < 0.5 ? 5 : 3,
                color: colors[i % colors.count],
                kind: kind
            ))
        }

        if style == .major || style == .connect {
            rings.append(PixelRing(
                x: Double(pt.x),
                y: Double(pt.y),
                r: 8,
                maxR: style == .connect ? 115 : 54,
                life: 0,
                maxLife: style == .connect ? 0.52 : 0.30,
                color: style == .connect ? PixelPalette.mint : PixelPalette.gold
            ))
            if style == .connect {
                rings.append(PixelRing(
                    x: Double(pt.x),
                    y: Double(pt.y),
                    r: 4,
                    maxR: 78,
                    life: 0,
                    maxLife: 0.40,
                    color: PixelPalette.gold
                ))
            }
        }
        lastTickDate = Date()
    }

    func celebrateConnection() {
        stageCelebrationTick &+= 1
        burst(atNormalized: CGPoint(x: 0.5, y: 0.36), style: .connect)
    }

    func step(now: Date) {
        guard isActive else {
            lastTickDate = nil
            return
        }
        let dt = min(0.05, max(0.008, lastTickDate.map { now.timeIntervalSince($0) } ?? 0.016))
        lastTickDate = now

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
            particles[i].vy += particles[i].gravity * dt
            particles[i].vx *= 0.96
            particles[i].x += particles[i].vx * dt
            particles[i].y += particles[i].vy * dt
        }
    }

    func clearAll() {
        particles.removeAll()
        rings.removeAll()
        lastTickDate = nil
    }
}

// MARK: - Pixel Drawing Helpers

private func drawPixelStar(ctx: inout GraphicsContext, x: Double, y: Double, px: Double, color: Color) {
    let rx = floor(x / px) * px
    let ry = floor(y / px) * px
    ctx.fill(Path(CGRect(x: rx, y: ry - px * 2, width: px, height: px * 5)), with: .color(color))
    ctx.fill(Path(CGRect(x: rx - px * 2, y: ry, width: px * 5, height: px)), with: .color(color))
}

private func drawPixelNote(ctx: inout GraphicsContext, x: Double, y: Double, px: Double, color: Color) {
    let rx = floor(x / px) * px
    let ry = floor(y / px) * px
    // Stem + flag + note head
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
    let steps = max(18, Int(radius * 0.9))
    for i in 0..<steps {
        let a = (Double(i) / Double(steps)) * Double.pi * 2.0
        let x = floor((cx + cos(a) * radius) / px) * px
        let y = floor((cy + sin(a) * radius) / px) * px
        ctx.fill(Path(CGRect(x: x, y: y, width: px, height: px)), with: .color(color))
    }
}

// MARK: - Full-Screen Overlay for Button & Connect Pixel Sparks

struct PixelBurstOverlay: View {
    @ObservedObject var fx: PixelFXManager
    let isForeground: Bool

    var body: some View {
        TimelineView(.animation(minimumInterval: 0.033, paused: !isForeground || !fx.isActive)) { context in
            Canvas { ctx, size in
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

                for pt in fx.particles {
                    let alpha = max(0.0, 1.0 - pt.life / pt.maxLife)
                    if alpha < 0.22 && Int(pt.life * 28) % 2 == 0 { continue }
                    let px = pt.x * size.width
                    let py = pt.y * size.height
                    let col = pt.color.opacity(min(1.0, alpha * 1.3))
                    switch pt.kind {
                    case .star:
                        drawPixelStar(ctx: &ctx, x: px, y: py, px: 3, color: col)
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

// MARK: - Goblin-World Live Pixel Diorama Stage

private final class GoblinStageEngine: ObservableObject {
    @Published var charNormX: Double = 0.42
    @Published var facingRight: Bool = true
    @Published var spriteName: String = "char_idle"
    @Published var jumpOffset: Double = 0
    @Published var bobY: Double = 0
    @Published var time: Double = 0
    @Published var eqBars: [Double] = Array(repeating: 0, count: 14)
    @Published fileprivate var particles: [PixelParticle] = []
    @Published fileprivate var rings: [PixelRing] = []

    private var targetNormX: Double = 0.68
    private var mode: String = "walk" // "walk" | "idle" | "dance"
    private var modeTimer: Double = 2.6
    private var walkPhase: Double = 0
    private var jumpVel: Double = 0
    private var cheerTimer: Double = 0
    private var noteCooldown: Double = 0.3
    private var lastTick: Date?

    func tap(atNormalizedX nx: Double) {
        let generator = UIImpactFeedbackGenerator(style: .light)
        generator.impactOccurred()

        if abs(nx - charNormX) < 0.16 {
            jumpAndCheer(celebration: false)
        } else {
            targetNormX = min(0.86, max(0.14, nx))
            facingRight = targetNormX >= charNormX
            mode = "walk"
            modeTimer = 3.2
            spawnStageBurst(nx: nx, ny: 0.72, count: 10, withNotes: false)
        }
    }

    func jumpAndCheer(celebration: Bool) {
        jumpVel = celebration ? 148 : 112
        cheerTimer = celebration ? 1.55 : 0.85
        spawnStageBurst(nx: charNormX, ny: 0.64, count: celebration ? 30 : 14, withNotes: celebration)
        if celebration {
            rings.append(PixelRing(x: charNormX, y: 0.64, r: 8, maxR: 92, life: 0, maxLife: 0.62, color: PixelPalette.mint))
            rings.append(PixelRing(x: charNormX, y: 0.64, r: 4, maxR: 62, life: 0, maxLife: 0.48, color: PixelPalette.gold))
        }
    }

    private func spawnStageBurst(nx: Double, ny: Double, count: Int, withNotes: Bool) {
        let cols: [Color] = [PixelPalette.mint, PixelPalette.gold, PixelPalette.lavender, PixelPalette.coral, PixelPalette.white]
        for i in 0..<count {
            let a = (Double.pi * 2.0 * Double(i) / Double(count)) + Double.random(in: -0.3...0.3)
            let sp = Double.random(in: withNotes ? 0.16...0.52 : 0.12...0.30)
            let roll = Double.random(in: 0...1)
            let kind: PixelParticleKind
            if withNotes && roll < 0.28 {
                kind = .note
            } else if roll < 0.45 {
                kind = .star
            } else if roll < 0.58 {
                kind = .heart
            } else {
                kind = .square
            }
            particles.append(PixelParticle(
                x: nx,
                y: ny,
                vx: cos(a) * sp,
                vy: sin(a) * sp - 0.18,
                gravity: (kind == .note || kind == .heart) ? -0.10 : 0.36,
                life: 0,
                maxLife: Double.random(in: 0.55...1.15),
                size: Double.random(in: 0...1) < 0.5 ? 4 : 3,
                color: cols[i % cols.count],
                kind: kind
            ))
        }
    }

    private func spawnNote() {
        let cols: [Color] = [PixelPalette.mint, PixelPalette.gold, PixelPalette.lavender, PixelPalette.coral]
        particles.append(PixelParticle(
            x: charNormX + Double.random(in: -0.05...0.05),
            y: 0.52 + Double.random(in: -0.04...0.04),
            vx: Double.random(in: -0.06...0.06),
            vy: Double.random(in: -0.22 ... -0.12),
            gravity: -0.04,
            life: 0,
            maxLife: Double.random(in: 1.05...1.55),
            size: 3,
            color: cols.randomElement() ?? PixelPalette.mint,
            kind: Double.random(in: 0...1) < 0.72 ? .note : .star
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

        // Jump physics
        if jumpOffset > 0 || jumpVel != 0 {
            jumpOffset += jumpVel * dt
            jumpVel -= 380 * dt
            if jumpOffset <= 0 {
                jumpOffset = 0
                jumpVel = 0
            }
        }

        if cheerTimer > 0 {
            cheerTimer = max(0, cheerTimer - dt)
        }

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
                if activeMusic && mode == "idle" {
                    mode = "dance"
                } else if !activeMusic && mode == "dance" {
                    mode = "idle"
                }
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

        // Choose sprite + retro 2-step bob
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
                noteCooldown = Double.random(in: 0.42...0.82)
                spawnNote()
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
                let spriteSize: CGFloat = min(92, max(70, h * 0.34))
                let grassFootY: CGFloat = h - max(22, h * 0.13)

                ZStack {
                    // 1. Crisp Pixel Forest Background (anchored to bottom so grass path is always framed)
                    Image("goblin_bg")
                        .interpolation(.none)
                        .resizable()
                        .scaledToFill()
                        .frame(width: w, height: h, alignment: .bottom)
                        .clipped()

                    // 2. Animated Stars, EQ, Spirit Wisps & Magic Rings
                    Canvas { ctx, size in
                        let t = engine.time

                        // Twinkling stars
                        for i in 0..<14 {
                            let sx = Double((i * 71 + 19) % 100) / 100.0 * size.width
                            let sy = Double((i * 37 + 9) % 34) / 100.0 * size.height
                            let tw = sin(t * 2.4 + Double(i) * 0.9)
                            if tw > 0.35 {
                                let c = tw > 0.8 ? PixelPalette.gold : PixelPalette.white
                                ctx.fill(Path(CGRect(x: sx, y: sy, width: 2.5, height: 2.5)), with: .color(c))
                            }
                        }

                        // Audio-reactive pixel horizon equalizer
                        let barW: Double = 6
                        let gap: Double = 4
                        let totalW = Double(engine.eqBars.count) * (barW + gap) - gap
                        let startX = (size.width - totalW) / 2.0
                        let baseY = Double(grassFootY) - 6
                        for (idx, val) in engine.eqBars.enumerated() {
                            guard val > 0.04 else { continue }
                            let segs = max(1, min(8, Int(round(val * 8.0))))
                            let bx = startX + Double(idx) * (barW + gap)
                            for s in 0..<segs {
                                let by = baseY - Double(s) * 5.0
                                let col: Color = s >= 6 ? PixelPalette.gold : (s >= 3 ? PixelPalette.mint : PixelPalette.mint.opacity(0.55))
                                ctx.fill(Path(CGRect(x: bx, y: by, width: barW, height: 3)), with: .color(col))
                            }
                        }

                        // Floating spirit wisps (도깨비불)
                        for wisp in wisps {
                            let wx = wisp.bx * size.width + sin(t * wisp.speed + wisp.phase) * 10
                            let wy = wisp.by * size.height + cos(t * wisp.speed * 1.3 + wisp.phase) * 6
                            ctx.fill(Path(CGRect(x: wx - 5, y: wy - 5, width: 11, height: 11)), with: .color(wisp.col.opacity(0.22)))
                            ctx.fill(Path(CGRect(x: wx - 2, y: wy - 3, width: 5, height: 6)), with: .color(wisp.col))
                            ctx.fill(Path(CGRect(x: wx, y: wy - 6, width: 2, height: 3)), with: .color(wisp.col))
                            ctx.fill(Path(CGRect(x: wx, y: wy - 1, width: 2, height: 2)), with: .color(PixelPalette.white))
                        }

                        // Magic rings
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

                    // 3. Pixel Ground Shadow + Goblin-World Girl Sprite
                    let charPosX = CGFloat(engine.charNormX) * w
                    let shadowScale = max(0.45, 1.0 - engine.jumpOffset / 65.0)
                    Rectangle()
                        .fill(Color.black.opacity(0.48))
                        .frame(width: 34 * shadowScale, height: 5)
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
                            y: grassFootY - spriteSize * 0.47 + CGFloat(engine.bobY - engine.jumpOffset)
                        )

                    // 4. Foreground Pixel Notes, Hearts & Sparkles
                    Canvas { ctx, size in
                        for pt in engine.particles {
                            let alpha = max(0.0, 1.0 - pt.life / pt.maxLife)
                            if alpha < 0.22 && Int(pt.life * 26) % 2 == 0 { continue }
                            let px = pt.x * size.width
                            let py = pt.y * size.height
                            let col = pt.color.opacity(min(1.0, alpha * 1.25))
                            switch pt.kind {
                            case .note:
                                drawPixelNote(ctx: &ctx, x: px, y: py, px: 2.5, color: col)
                            case .star:
                                drawPixelStar(ctx: &ctx, x: px, y: py, px: 2.5, color: col)
                            case .heart:
                                drawPixelHeart(ctx: &ctx, x: px, y: py, px: 2.5, color: PixelPalette.coral.opacity(alpha))
                            case .square:
                                ctx.fill(Path(CGRect(x: px, y: py, width: pt.size, height: pt.size)), with: .color(col))
                            }
                        }
                    }
                    .allowsHitTesting(false)

                    // 5. Crisp Top HUD Chips (Format & Source)
                    VStack {
                        HStack {
                            hudChip(formatBadge, tint: PixelPalette.mint)
                            Spacer()
                            hudChip(sourceBadge, tint: PixelPalette.gold)
                        }
                        .padding(10)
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
        .onChange(of: celebrationTick) { _ in
            engine.jumpAndCheer(celebration: true)
        }
        .pixelBox(background: PixelPalette.well, border: PixelPalette.borderHi)
    }

    private func hudChip(_ text: String, tint: Color) -> some View {
        Text(text)
            .font(.system(size: 11, weight: .bold, design: .monospaced))
            .foregroundColor(tint)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(PixelPalette.well.opacity(0.86))
            .overlay(Rectangle().strokeBorder(tint.opacity(0.85), lineWidth: 1.5))
    }
}
