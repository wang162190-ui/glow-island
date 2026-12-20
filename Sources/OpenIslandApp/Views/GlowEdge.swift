import SwiftUI

/// Decorative only. The host keeps the original hit testing and geometry.
struct GlowEdge<S: Shape>: View {
    let shape: S
    let mode: UnifiedBars.Mode
    let finished: Bool
    var showIdle = false
    var finishTint: Color = .mint
    var sweepTint: Color = .cyan
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var start = Date()
    @State private var swept = false

    var body: some View {
        if finished {
            shape.stroke(LinearGradient(colors: [.clear, finishTint.opacity(0.48)], startPoint: .top, endPoint: .bottom), lineWidth: 2.8)
                .overlay {
                    GeometryReader { geo in
                        LinearGradient(stops: [
                            .init(color: .clear, location: 0.20),
                            .init(color: sweepTint, location: 0.37),
                            .init(color: .white, location: 0.46),
                            .init(color: finishTint, location: 0.55),
                            .init(color: .clear, location: 0.80)
                        ], startPoint: UnitPoint(x: -0.04, y: 0), endPoint: UnitPoint(x: 1.04, y: 1))
                            .offset(x: geo.size.width * (swept ? 0.96 : -0.95))
                    }
                    .mask(shape.stroke(lineWidth: 2.8))
                }
                .mask(LinearGradient(colors: [.clear, .white], startPoint: .top, endPoint: UnitPoint(x: 0.5, y: 0.12)))
                .allowsHitTesting(false)
                .onAppear {
                    if !reduceMotion { withAnimation(.timingCurve(0.25, 0.1, 0.25, 1, duration: 1.5).delay(0.15)) { swept = true } }
                }
        } else if mode != .idle || showIdle {
            let idle = mode == .idle
            let ice = Color(red: 0.52, green: 0.88, blue: 1)
            let lilac = Color(red: 0.75, green: 0.55, blue: 1)
            let colors = mode == .waiting
                ? [Color.orange.opacity(0.4), .yellow, .orange.opacity(0.4)]
                : [lilac.opacity(0.45), ice, .indigo, lilac, ice.opacity(0.6), lilac.opacity(0.45)]
            if idle && !reduceMotion {
                IdleEdge(shape: shape, colors: colors, ice: ice, lilac: lilac)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            } else {
                TimelineView(.animation(minimumInterval: 1.0 / 24, paused: reduceMotion)) { tick in
                    let t = max(0, tick.date.timeIntervalSince(start))
                    let shift: CGFloat = reduceMotion ? 0 : sin(t * (idle ? 0.62 : 1.25))
                    let radius: CGFloat = 0.83
                    let center: CGFloat = 0.5 + shift * 0.52
                    shape.stroke(LinearGradient(colors: colors,
                        startPoint: UnitPoint(x: center - radius, y: 0.4),
                        endPoint: UnitPoint(x: center + radius, y: 0.6)), lineWidth: 1.55)
                        .mask(LinearGradient(colors: [.clear, .white, .white],
                                             startPoint: .top, endPoint: UnitPoint(x: 0.5, y: 0.48)))
                        .shadow(color: (mode == .waiting ? .orange : ice).opacity(0.85), radius: 2)
                        .shadow(color: (mode == .waiting ? .orange : lilac).opacity(0.81), radius: 6)
                        .opacity(idle ? 0.68 + 0.10 * shift : (mode == .waiting ? 0.56 : 1))
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
                .onAppear { start = Date() }
            }
        }
    }
}

/// Animate the existing sine wave in the compositor while the list is idle.
private struct IdleEdge<S: Shape>: NSViewRepresentable {
    let shape: S
    let colors: [Color]
    let ice: Color
    let lilac: Color

    func makeNSView(context: Context) -> EdgeView {
        let view = EdgeView()
        view.wantsLayer = true
        let outer = view.outer
        view.layer?.addSublayer(outer)
        let glow = view.glow
        let fade = view.fade
        let gradient = view.gradient
        let outline = view.outline
        outer.addSublayer(glow)
        glow.addSublayer(gradient)
        gradient.mask = outline
        glow.mask = fade
        outline.fillColor = nil
        outline.strokeColor = NSColor.white.cgColor
        outline.lineWidth = 1.55
        fade.colors = [NSColor.clear.cgColor, NSColor.white.cgColor, NSColor.white.cgColor]
        fade.startPoint = CGPoint(x: 0.5, y: 0)
        fade.endPoint = CGPoint(x: 0.5, y: 0.48)
        gradient.colors = colors.map { NSColor($0).cgColor }
        for (layer, tint, radius, alpha) in [(glow, ice, 2.0, 0.85), (outer, lilac, 6.0, 0.81)] {
            layer.shadowColor = NSColor(tint).cgColor
            layer.shadowRadius = radius
            layer.shadowOpacity = Float(alpha)
            layer.shadowOffset = .zero
        }
        let duration = 2 * Double.pi / 0.62
        let count = Int((duration * 15).rounded())
        let phases = (0..<count).map { sin(Double($0) * 2 * .pi / Double(count)) }
        func animate(_ layer: CALayer, _ key: String, _ values: [Any]) {
            let animation = CAKeyframeAnimation(keyPath: key)
            animation.values = values
            animation.calculationMode = .discrete
            animation.duration = duration
            animation.repeatCount = .infinity
            layer.add(animation, forKey: key)
        }
        animate(gradient, "startPoint", phases.map { CGPoint(x: -0.33 + 0.52 * $0, y: 0.4) })
        animate(gradient, "endPoint", phases.map { CGPoint(x: 1.33 + 0.52 * $0, y: 0.6) })
        animate(outer, "opacity", phases.map { 0.68 + 0.10 * $0 })
        return view
    }

    func updateNSView(_ view: EdgeView, context: Context) {
        view.shape = shape
        view.needsLayout = true
    }

    final class EdgeView: NSView {
        var shape: S?
        let outer = CALayer()
        let glow = CALayer()
        let fade = CAGradientLayer()
        let gradient = CAGradientLayer()
        let outline = CAShapeLayer()
        override var isFlipped: Bool { true }

        override func layout() {
            super.layout()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            outer.frame = bounds
            glow.frame = outer.bounds.insetBy(dx: -1, dy: -1)
            fade.frame = glow.bounds
            gradient.frame = glow.bounds
            outline.frame = gradient.bounds
            outline.contentsScale = window?.backingScaleFactor ?? 2
            outline.path = shape?.path(in: gradient.bounds.insetBy(dx: 1, dy: 1)).cgPath
            CATransaction.commit()
        }
    }
}

struct GlowOrbit: View {
    let violet: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var spinning = false
    private var tint: Color { violet ? Color(red: 0.79, green: 0.69, blue: 1) : Color(red: 0.63, green: 0.87, blue: 1) }
    var body: some View {
        ZStack {
            ForEach(0..<2) { i in
                Circle()
                    .stroke(AngularGradient(colors: [tint.opacity(0.18), tint, tint.opacity(0.24)], center: .center),
                            style: StrokeStyle(lineWidth: 2.1, lineCap: .round, dash: [0.1, 4.0]))
                    .padding(i == 0 ? 2 : 8)
                    .rotationEffect(.degrees(spinning ? (i == 0 ? 360 : -360) : 0))
            }
            Image(systemName: "sparkle").font(.system(size: 9)).foregroundStyle(tint)
        }
        .frame(width: 38, height: 38)
        .background(RadialGradient(colors: [tint.opacity(0.17), .clear], center: .center, startRadius: 0, endRadius: 20))
        .onAppear {
            if !reduceMotion {
                withAnimation(.linear(duration: 8).repeatForever(autoreverses: false)) { spinning = true }
            }
        }
    }
}

extension AppModel {
    var finishTint: Color {
        if glowRemaining > 0 { return Color(red: 216/255, green: 173/255, blue: 1) }
        return glowResults.gold ? Color(red: 1, green: 228/255, blue: 178/255) : Color(red: 135/255, green: 245/255, blue: 206/255)
    }

    var sweepTint: Color {
        if glowRemaining > 0 { return Color(red: 130/255, green: 202/255, blue: 1) }
        return glowResults.gold ? Color(red: 1, green: 183/255, blue: 141/255) : Color(red: 114/255, green: 195/255, blue: 1)
    }
}

struct GlowDot: View {
    var size: CGFloat = 6
    var body: some View {
        Circle().fill(Color(red: 0.35, green: 1, blue: 0.67)).frame(width: size, height: size)
            .shadow(color: .green.opacity(0.7), radius: 3)
            .accessibilityLabel("有未查看的结果")
    }
}

struct GlowFinish: View {
    let tint: Color
    let rays: Bool
    var listRow = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var settled = false

    var body: some View {
        ZStack {
            Circle().fill(RadialGradient(colors: [tint.opacity(0.20), .clear], center: .center, startRadius: 0, endRadius: 26))
            ForEach(0..<30, id: \.self) { i in
                Capsule().fill(tint)
                    .frame(width: rays ? 1.5 : 2.4, height: rays ? 6 : 2.4)
                    .offset(y: settled || reduceMotion ? (rays ? -19 : -20.8) : -43)
                    .rotationEffect(.degrees(Double(i * 12)))
                    .opacity(settled || reduceMotion ? 0.3 + Double(i) / 44 : 0)
                    .animation(reduceMotion ? nil : .timingCurve(0.15, 0.7, 0.22, 1.18, duration: 0.8).delay(Double(i) * 0.009), value: settled)
            }
            let check = Path { path in
                path.move(to: CGPoint(x: 16, y: 26))
                path.addLine(to: CGPoint(x: 23, y: 33))
                path.addLine(to: CGPoint(x: 37, y: 18))
            }
            if listRow {
                // Keep a legible mark while the animated stroke is waiting to start.
                check.stroke(tint.opacity(0.68), style: StrokeStyle(lineWidth: 2.6, lineCap: .round, lineJoin: .round))
            }
            check
            .trim(to: settled || reduceMotion ? 1 : 0)
            .stroke(tint, style: StrokeStyle(lineWidth: 2.6, lineCap: .round, lineJoin: .round))
            .shadow(color: tint, radius: 4)
            .animation(reduceMotion ? nil : .timingCurve(0.25, 0.1, 0.25, 1, duration: 0.48).delay(0.53), value: settled)
        }
        .frame(width: 52, height: 52)
        .accessibilityHidden(true)
        .task {
            guard !reduceMotion else { return }
            do { try await Task.sleep(for: .milliseconds(16)) } catch { return }
            settled = true
        }
    }
}

struct GlowSignalView: View {
    let signal: GlowSignal
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 8) {
            if signal.hasDots {
                VStack(spacing: 5) {
                    if signal.unread { GlowDot(size: 5) }
                    if signal.waiting > 0 {
                        TimelineView(.animation(minimumInterval: 1.0 / 15, paused: reduceMotion)) { tick in
                            let phase = tick.date.timeIntervalSinceReferenceDate * 2 * Double.pi / 3
                            Circle().fill(Color(red: 1, green: 0.72, blue: 0.42))
                                .shadow(color: .orange.opacity(0.7), radius: 3)
                                .opacity(reduceMotion ? 1 : 0.82 + 0.18 * sin(phase))
                        }
                        .frame(width: 5, height: 5)
                    }
                }
            }
            if signal.running > 0 {
                Text(String(signal.running))
                    .font(.system(size: 11, weight: .semibold)).monospacedDigit()
                    .foregroundStyle(Color(red: 0.96, green: 0.97, blue: 1))
                    .contentTransition(.numericText())
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: signal.running)
                    .frame(width: signal.ringWidth, height: 22)
                    .background(Capsule().fill(Color(red: 0.05, green: 0.06, blue: 0.10)))
                    .overlay {
                        TimelineView(.animation(minimumInterval: 1.0 / 15, paused: reduceMotion)) { tick in
                            let angle = reduceMotion ? 0 : tick.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 6) * 60
                            Capsule().strokeBorder(AngularGradient(colors: [
                                Color(red: 0.79, green: 0.86, blue: 1),
                                Color(red: 0.65, green: 0.65, blue: 1),
                                .indigo.opacity(0.52), .blue.opacity(0.28), .cyan.opacity(0.78),
                                Color(red: 0.79, green: 0.86, blue: 1)
                            ], center: .center, angle: .degrees(angle)), lineWidth: 1.15)
                        }
                    }
            }
        }
        .frame(width: signal.width, height: 22)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(signal.label)
        .help(signal.label)
    }
}
