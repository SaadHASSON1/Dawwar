import SwiftUI
import UniformTypeIdentifiers

// MARK: - Theme  ("Aurora": deep night + violet / cyan / mint light)

enum Theme {
    // Simple modern palette: neutral graphite + one clean accent per wheel.
    static let night = Color(red: 0.08, green: 0.08, blue: 0.09)
    static let blue = Color(red: 0.25, green: 0.52, blue: 1.0)      // formats
    static let teal = Color(red: 0.13, green: 0.78, blue: 0.62)     // tools
    static let coral = Color(red: 1.0, green: 0.44, blue: 0.35)     // actions
    // Older names used around the app, mapped onto the new palette.
    static let violet = blue
    static let cyan = Color(red: 0.42, green: 0.64, blue: 1.0)
    static let mint = teal
    static let rose = coral

    static let rim = LinearGradient(colors: [.white.opacity(0.22), .white.opacity(0.06)],
                                    startPoint: .top, endPoint: .bottom)

    static func accent(_ m: WheelMode) -> Color {
        switch m { case .formats: blue; case .tools: teal; case .actions: coral }
    }
    /// Near-flat: a whisper of lightness on top so fills don't look dead.
    static func colors(_ m: WheelMode) -> [Color] {
        let c = accent(m)
        return [c.mix(with: .white, by: 0.12), c]
    }
    static func gradient(_ m: WheelMode) -> LinearGradient {
        LinearGradient(colors: colors(m), startPoint: .topLeading, endPoint: .bottomTrailing)
    }
    static func emptyIcon(_ m: WheelMode) -> String {
        switch m {
        case .formats: "arrow.triangle.2.circlepath"
        case .tools: "wand.and.stars"
        case .actions: "bolt.fill"
        }
    }
}

// MARK: - Geometry

struct WheelGeometry {
    let size: CGFloat
    let count: Int
    var center: CGPoint { CGPoint(x: size / 2, y: size / 2) }
    var outer: CGFloat { size / 2 - size * 0.03 }
    var inner: CGFloat { size * 0.25 }
    var span: Double { 2 * .pi / Double(max(count, 1)) }

    func midAngle(_ i: Int) -> Double { -.pi / 2 + Double(i) * span }

    func index(at p: CGPoint) -> Int? {
        let dx = p.x - center.x, dy = p.y - center.y
        let r = hypot(dx, dy)
        guard r >= inner, r <= outer + 8, count > 0 else { return nil }
        var a = atan2(dy, dx) + .pi / 2 + span / 2
        a = a.truncatingRemainder(dividingBy: 2 * .pi)
        if a < 0 { a += 2 * .pi }
        return min(Int(a / span), count - 1)
    }

    func isCenter(_ p: CGPoint) -> Bool { hypot(p.x - center.x, p.y - center.y) < inner }
}

/// Rounded annular slice: inset outline unioned with its own fat round-joined stroke.
struct Slice: Shape {
    var start: Double
    var end: Double
    var inner: CGFloat
    var outer: CGFloat
    var corner: CGFloat = 12
    var gap: CGFloat = 6

    func path(in rect: CGRect) -> Path {
        let c = CGPoint(x: rect.midX, y: rect.midY)
        let ro = outer - corner, ri = inner + corner
        let pad = gap / 2 + corner
        func pt(_ a: Double, _ r: CGFloat) -> CGPoint { CGPoint(x: c.x + cos(a) * r, y: c.y + sin(a) * r) }
        var p = Path()
        let steps = 40
        let os = start + Double(pad / ro), oe = end - Double(pad / ro)
        let iS = start + Double(pad / ri), iE = end - Double(pad / ri)
        for k in 0...steps {
            let a = os + (oe - os) * Double(k) / Double(steps)
            k == 0 ? p.move(to: pt(a, ro)) : p.addLine(to: pt(a, ro))
        }
        for k in (0...steps).reversed() { p.addLine(to: pt(iS + (iE - iS) * Double(k) / Double(steps), ri)) }
        p.closeSubpath()
        return p.union(p.strokedPath(StrokeStyle(lineWidth: corner * 2, lineCap: .round, lineJoin: .round)))
    }
}

extension View {
    /// Liquid Glass on macOS 26+, frosted material before that.
    @ViewBuilder
    func glass<S: Shape>(_ shape: S, tint: Color? = nil) -> some View {
        if #available(macOS 26.0, *), !AppModel.snapshotting {
            self.glassEffect(tint.map { Glass.regular.tint($0) } ?? .regular, in: shape)
        } else {
            self.background(shape.fill(.ultraThinMaterial))
        }
    }
}

// MARK: - Wheel

struct WheelView: View {
    @Bindable var model: AppModel
    var size: CGFloat = 300

    var body: some View {
        let g = WheelGeometry(size: size, count: model.targets.count)
        ZStack {
            // Dark glass disc with a faint mode-coloured halo
            Circle()
                .fill(Theme.night.opacity(0.35))
                .glass(Circle(), tint: Theme.night.opacity(0.5))
                .overlay(Circle().strokeBorder(Theme.rim, lineWidth: 1))
                .background(
                    RadialGradient(colors: [Theme.accent(model.mode).opacity(0.16), .clear],
                                   center: .center, startRadius: size * 0.3, endRadius: size * 0.62)
                        .frame(width: size * 1.25, height: size * 1.25)
                )
                .shadow(color: .black.opacity(0.35), radius: 22, y: 12)
                .scaleEffect(model.bloomed ? 1 : 0.5)
                .opacity(model.bloomed ? 1 : 0)
                .animation(.spring(response: 0.42, dampingFraction: 0.72), value: model.bloomed)
                .animation(.easeInOut(duration: 0.35), value: model.mode)

            ForEach(Array(model.targets.enumerated()), id: \.element.id) { i, target in
                SliceView(model: model, index: i, target: target, g: g)
                    .transition(.asymmetric(
                        insertion: .scale(scale: 0.55).combined(with: .opacity),
                        removal: .scale(scale: 1.15).combined(with: .opacity)))
            }

            CenterView(model: model, diameter: g.inner * 2 - size * 0.05)
                .scaleEffect(model.bloomed ? (model.dropTargeted && model.hovered == nil ? 1.06 : 1) : 0.4)
                .opacity(model.bloomed ? 1 : 0)
                .animation(.spring(response: 0.38, dampingFraction: 0.65), value: model.bloomed)
                .animation(.spring(response: 0.3, dampingFraction: 0.6), value: model.dropTargeted)
        }
        .frame(width: size, height: size)
        .overlay { if !AppModel.snapshotting { WheelDropZone(model: model, geometry: g) } }   // drops, hover, clicks
        .animation(.spring(response: 0.42, dampingFraction: 0.74), value: model.targets)
    }
}

struct SliceView: View {
    @Bindable var model: AppModel
    let index: Int
    let target: Target
    let g: WheelGeometry

    var body: some View {
        let mid = g.midAngle(index)
        let hot = model.hovered == index
        let active = model.activeIndex == index
        let lit = hot || active
        let dimmed = model.activeIndex != nil && !active
        let s = g.size / 300
        let shape = Slice(start: mid - g.span / 2, end: mid + g.span / 2, inner: g.inner, outer: g.outer,
                          corner: 11 * s, gap: 5.5 * s)
        let r = (g.inner + g.outer) / 2 + 1
        let lift: CGFloat = hot ? 6 * s : (active ? 3 * s : 0)
        let delay = Double(index) * 0.026
        let empty = model.files.isEmpty

        ZStack {
            shape.fill(.white.opacity(0.085))
            shape.fill(Theme.gradient(model.mode)).opacity(lit ? 1 : 0)
            shape.fill(.white.opacity(lit ? 0 : 0.02))
            shape.stroke(Theme.rim, lineWidth: 0.8)

            label(s)
                .foregroundStyle(.white.opacity(empty ? 0.55 : (lit ? 1 : 0.88)))
                .shadow(color: .black.opacity(lit ? 0.25 : 0), radius: 3, y: 1)
                .scaleEffect(hot ? 1.1 : 1)
                .position(x: g.center.x + cos(mid) * r, y: g.center.y + sin(mid) * r)
        }
        .frame(width: g.size, height: g.size)
        .modifier(LitGlow(on: lit, color: Theme.accent(model.mode)))
        .offset(x: cos(mid) * lift, y: sin(mid) * lift)
        .scaleEffect(hot ? 1.035 : 1)
        .opacity(dimmed ? 0.3 : 1)
        .animation(.spring(response: 0.26, dampingFraction: 0.62), value: hot)
        .animation(.spring(response: 0.35, dampingFraction: 0.7), value: model.activeIndex)
        .scaleEffect(model.bloomed ? 1 : 0.3)
        .rotationEffect(.degrees(model.bloomed ? 0 : -50))
        .opacity(model.bloomed ? 1 : 0)
        .animation(.spring(response: 0.48, dampingFraction: 0.72).delay(model.bloomed ? delay : 0), value: model.bloomed)
        .allowsHitTesting(false)
    }

    @ViewBuilder
    func label(_ s: CGFloat) -> some View {
        if let icon = target.icon {
            VStack(spacing: 3 * s) {
                Image(systemName: icon).font(.system(size: 17 * s, weight: .semibold))
                    .frame(height: 20 * s)
                Text(target.label).font(.system(size: 9.5 * s, weight: .semibold))
                    .lineLimit(1).minimumScaleFactor(0.7)
                    .frame(maxWidth: 62 * s)
            }
        } else {
            Text(target.label)
                .font(.system(size: (target.label.count > 4 ? 11.5 : 13) * s, weight: .bold, design: .rounded))
                .kerning(0.4)
        }
    }
}

// MARK: - Mode bar

struct ModeBar: View {
    @Bindable var model: AppModel
    var interactive = true

    var body: some View {
        HStack(spacing: 4) {
            ForEach(WheelMode.allCases, id: \.self) { m in
                let on = model.mode == m
                HStack(spacing: 4) {
                    Text(m.key).font(.system(size: 11, weight: .bold, design: .rounded)).opacity(0.75)
                    Text(m.title).font(.system(size: 11.5, weight: .semibold))
                }
                .foregroundStyle(.white.opacity(on ? 1 : 0.6))
                .padding(.horizontal, 10).padding(.vertical, 5)
                .background(Capsule().fill(Theme.gradient(m)).opacity(on ? 1 : 0))
                .contentShape(Capsule())
                .onTapGesture {
                    guard interactive else { return }
                    withAnimation(.spring(response: 0.4, dampingFraction: 0.75)) { model.mode = m }
                }
            }
        }
        .padding(3)
        .glass(Capsule(), tint: Theme.night.opacity(0.5))
        .overlay(Capsule().strokeBorder(Theme.rim, lineWidth: 0.8))
        .environment(\.layoutDirection, .leftToRight)
        .animation(.spring(response: 0.35, dampingFraction: 0.75), value: model.mode)
    }
}

// MARK: - Center

struct CenterView: View {
    @Bindable var model: AppModel
    let diameter: CGFloat

    var isDone: Bool { if case .done = model.status { true } else { false } }

    var body: some View {
        let thumb = diameter * 0.44
        ZStack {
            Circle().fill(.white.opacity(model.dropTargeted && model.hovered == nil ? 0.2 : 0.07))
            Circle().strokeBorder(Theme.rim, lineWidth: 0.8)

            if model.files.isEmpty {
                VStack(spacing: 5) {
                    Image(systemName: Theme.emptyIcon(model.mode))
                        .font(.system(size: diameter * 0.2, weight: .semibold))
                        .foregroundStyle(Theme.gradient(model.mode))
                        .contentTransition(.symbolEffect(.replace))
                        .symbolEffect(.bounce, value: model.dropTargeted)
                    Text("اسحب ملف هون")
                        .font(.system(size: 10.5, weight: .semibold, design: .rounded))
                        .foregroundStyle(.white.opacity(0.6))
                }
                .transition(.scale(scale: 0.6).combined(with: .opacity))
            } else {
                // Everything sits inside the centre circle: thumbnail, size, name.
                VStack(spacing: diameter * 0.075) {
                    ZStack {
                        if let t = model.thumbnail {
                            Image(nsImage: t).resizable().scaledToFill()
                                .frame(width: thumb, height: thumb)
                                .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                                .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous)
                                    .strokeBorder(.white.opacity(0.5), lineWidth: 1))
                                .shadow(color: .black.opacity(0.35), radius: 5, y: 2)
                                .scaleEffect(model.isWorking ? 0.84 : 1)
                                .blur(radius: model.isWorking ? 1.5 : 0)
                        }
                        if isDone {
                            Image(systemName: "checkmark.circle.fill")
                                .font(.system(size: diameter * 0.26, weight: .semibold))
                                .symbolRenderingMode(.palette)
                                .foregroundStyle(.white, Theme.mint)
                                .shadow(color: Theme.mint.opacity(0.6), radius: 8)
                                .symbolEffect(.bounce.up, value: model.successTick)
                                .transition(.scale(scale: 0.3).combined(with: .opacity))
                        }
                    }
                    .overlay(alignment: .bottom) {
                        if !model.isWorking && !isDone {
                            Text(model.sizeText)
                                .font(.system(size: 9.5, weight: .semibold, design: .rounded))
                                .monospacedDigit()
                                .foregroundStyle(.white)
                                .padding(.horizontal, 7).padding(.vertical, 2.5)
                                .background(Capsule().fill(Theme.night.opacity(0.75)))
                                .overlay(Capsule().strokeBorder(Theme.rim, lineWidth: 0.6))
                                .fixedSize()
                                .offset(y: 8)
                                .transition(.opacity)
                        }
                    }
                    Text(model.nameText)
                        .font(.system(size: 10, weight: .semibold))
                        .lineLimit(1).truncationMode(.middle)
                        .foregroundStyle(.white.opacity(0.92))
                        .padding(.horizontal, 6).padding(.vertical, 1.5)
                        .background(RoundedRectangle(cornerRadius: 4).fill(Theme.violet.opacity(0.85)))
                        .frame(maxWidth: diameter * 0.68)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .offset(y: diameter * 0.03)
                .transition(.scale(scale: 0.5).combined(with: .opacity))

                if model.isWorking {
                    ProgressRing(diameter: diameter - 8, colors: Theme.colors(model.mode), progress: model.progress)
                        .transition(.opacity)
                    VStack(spacing: 2) {
                        if let p = model.progress {
                            Text("\(Int(p * 100))%")
                                .font(.system(size: diameter * 0.15, weight: .bold, design: .rounded))
                                .monospacedDigit()
                                .contentTransition(.numericText())
                                .animation(.snappy, value: Int(p * 100))
                        }
                        Text("كبسة للإلغاء").font(.system(size: 9, weight: .medium)).opacity(0.7)
                    }
                    .foregroundStyle(.white)
                    .shadow(color: .black.opacity(0.6), radius: 4)
                    .transition(.opacity)
                }
            }
        }
        .frame(width: diameter, height: diameter)
        .animation(.spring(response: 0.4, dampingFraction: 0.7), value: model.files)
        .animation(.spring(response: 0.4, dampingFraction: 0.65), value: model.status)
        .animation(.spring(response: 0.35, dampingFraction: 0.7), value: model.mode)
    }
}

struct ProgressRing: View {
    let diameter: CGFloat
    var colors: [Color] = [.white]
    var progress: Double? = nil
    var lineWidth: CGFloat = 3.5

    var body: some View {
        ZStack {
            Circle().stroke(.white.opacity(0.12), lineWidth: lineWidth)
            if let progress {
                // Determinate: fills clockwise from the top.
                Circle()
                    .trim(from: 0, to: max(progress, 0.02))
                    .stroke(LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing),
                            style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .shadow(color: (colors.first ?? .white).opacity(0.6), radius: 4)
                    .animation(.easeOut(duration: 0.25), value: progress)
            } else {
                TimelineView(.animation(minimumInterval: 1 / 30)) { ctx in
                    let t = ctx.date.timeIntervalSinceReferenceDate
                    Circle()
                        .trim(from: 0, to: 0.3 + 0.12 * sin(t * 2.2))
                        .stroke(AngularGradient(colors: [.clear] + colors, center: .center),
                                style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                        .rotationEffect(.radians(t * 5))
                }
            }
        }
        .frame(width: diameter, height: diameter)
    }
}

struct FileChip: View {
    let text: String
    var body: some View {
        Text(text)
            .font(.system(size: 11, weight: .semibold))
            .lineLimit(1).truncationMode(.middle)
            .foregroundStyle(.white)
            .padding(.horizontal, 7).padding(.vertical, 2)
            .background(RoundedRectangle(cornerRadius: 5).fill(Theme.violet))
            .frame(maxWidth: 170)
    }
}

/// Shadow + offscreen compositing cost GPU time, so only the highlighted slice pays for them.
struct LitGlow: ViewModifier {
    let on: Bool
    let color: Color
    func body(content: Content) -> some View {
        if on {
            content.compositingGroup().shadow(color: color.opacity(0.35), radius: 10)
        } else {
            content
        }
    }
}
