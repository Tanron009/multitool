import SwiftUI

// Everything the player draws itself: icons, sliders, switch, spinner, button feel.
// No system symbols, no system sliders, no system switches, no blur or glass materials.

/// Icons drawn from plain lines and shapes.
struct PIcon: View {
    enum Kind: Equatable {
        case back, rotate, captions, play, pause, replay, skipBack, skipForward, next, check, plus, chevronLeft, chevronRight
        case close, folder, tray, dots, info
        case edit, photo, refresh, trash
        case volume(Int)   // 0 = muted, 1...3 = louder
        case warning
    }

    let kind: Kind
    var size: CGFloat = 20
    var color: Color = .white

    var body: some View {
        ZStack {
            Canvas { context, canvas in
                PIcon.draw(kind, &context, canvas, color)
            }
            if kind == .skipBack || kind == .skipForward {
                Text("10")
                    .font(.system(size: size * 0.34, weight: .bold, design: .rounded))
                    .foregroundColor(color)
                    .offset(y: size * 0.04)
            }
        }
        .frame(width: size, height: size)
    }

    private static func draw(_ kind: Kind, _ context: inout GraphicsContext, _ canvas: CGSize, _ color: Color) {
        let w = canvas.width, h = canvas.height
        func pt(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x * w, y: y * h) }
        let line = StrokeStyle(lineWidth: w * 0.09, lineCap: .round, lineJoin: .round)
        let shade = GraphicsContext.Shading.color(color)

        func arc(_ path: inout Path, _ cx: CGFloat, _ cy: CGFloat, _ r: CGFloat, _ from: Double, _ to: Double) {
            let steps = max(8, Int(abs(to - from) / 6))
            for i in 0...steps {
                let a = (from + (to - from) * Double(i) / Double(steps)) * Double.pi / 180
                let p = pt(cx + r * CGFloat(cos(a)), cy + r * CGFloat(sin(a)))
                if i == 0 { path.move(to: p) } else { path.addLine(to: p) }
            }
        }

        /// A clockwise circular arrow that is open at the top right, with its head pointing right at the top.
        func circularArrow(_ context: inout GraphicsContext) {
            var path = Path()
            arc(&path, 0.5, 0.56, 0.34, -40, 260)
            let end = 260.0 * Double.pi / 180
            let tip = CGPoint(x: (0.5 + 0.34 * CGFloat(cos(end))) * w, y: (0.56 + 0.34 * CGFloat(sin(end))) * h)
            let dir = (x: -sin(end), y: cos(end))   // direction of travel at the end
            let back = atan2(-dir.y, -dir.x)
            for spread in [0.6, -0.6] {
                let a = back + spread
                let head = CGPoint(x: tip.x + CGFloat(cos(a)) * w * 0.17, y: tip.y + CGFloat(sin(a)) * w * 0.17)
                path.move(to: tip)
                path.addLine(to: head)
            }
            context.stroke(path, with: shade, style: line)
        }

        switch kind {
        case .back, .chevronLeft:
            var p = Path()
            p.move(to: pt(0.62, 0.2)); p.addLine(to: pt(0.34, 0.5)); p.addLine(to: pt(0.62, 0.8))
            context.stroke(p, with: shade, style: line)
        case .chevronRight:
            var p = Path()
            p.move(to: pt(0.38, 0.2)); p.addLine(to: pt(0.66, 0.5)); p.addLine(to: pt(0.38, 0.8))
            context.stroke(p, with: shade, style: line)
        case .rotate:
            let body = Path(roundedRect: CGRect(x: 0.2 * w, y: 0.4 * h, width: 0.5 * w, height: 0.46 * h), cornerRadius: 0.08 * w)
            context.stroke(body, with: shade, style: line)
            var p = Path()
            p.move(to: pt(0.3, 0.26)); p.addQuadCurve(to: pt(0.74, 0.24), control: pt(0.52, 0.0))
            p.move(to: pt(0.74, 0.24)); p.addLine(to: pt(0.62, 0.12))
            p.move(to: pt(0.74, 0.24)); p.addLine(to: pt(0.86, 0.36))
            context.stroke(p, with: shade, style: line)
        case .captions:
            let bubble = Path(roundedRect: CGRect(x: 0.1 * w, y: 0.2 * h, width: 0.8 * w, height: 0.55 * h), cornerRadius: 0.1 * w)
            context.stroke(bubble, with: shade, style: line)
            var p = Path()
            p.move(to: pt(0.26, 0.42)); p.addLine(to: pt(0.44, 0.42))
            p.move(to: pt(0.54, 0.42)); p.addLine(to: pt(0.74, 0.42))
            p.move(to: pt(0.26, 0.58)); p.addLine(to: pt(0.5, 0.58))
            p.move(to: pt(0.6, 0.58)); p.addLine(to: pt(0.74, 0.58))
            p.move(to: pt(0.34, 0.76)); p.addLine(to: pt(0.3, 0.9)); p.addLine(to: pt(0.5, 0.76))
            context.stroke(p, with: shade, style: line)
        case .play:
            var p = Path()
            p.move(to: pt(0.3, 0.14)); p.addLine(to: pt(0.3, 0.86)); p.addLine(to: pt(0.86, 0.5)); p.closeSubpath()
            context.fill(p, with: shade)
            context.stroke(p, with: shade, style: StrokeStyle(lineWidth: w * 0.07, lineJoin: .round))
        case .pause:
            context.fill(Path(roundedRect: CGRect(x: 0.2 * w, y: 0.14 * h, width: 0.21 * w, height: 0.72 * h), cornerRadius: 0.06 * w), with: shade)
            context.fill(Path(roundedRect: CGRect(x: 0.59 * w, y: 0.14 * h, width: 0.21 * w, height: 0.72 * h), cornerRadius: 0.06 * w), with: shade)
        case .skipForward:
            circularArrow(&context)
        case .skipBack, .replay:
            context.translateBy(x: w, y: 0)
            context.scaleBy(x: -1, y: 1)
            circularArrow(&context)
        case .next:
            var p = Path()
            p.move(to: pt(0.16, 0.18)); p.addLine(to: pt(0.16, 0.82)); p.addLine(to: pt(0.66, 0.5)); p.closeSubpath()
            context.fill(p, with: shade)
            context.stroke(p, with: shade, style: StrokeStyle(lineWidth: w * 0.06, lineJoin: .round))
            context.fill(Path(roundedRect: CGRect(x: 0.74 * w, y: 0.18 * h, width: 0.11 * w, height: 0.64 * h), cornerRadius: 0.04 * w), with: shade)
        case .check:
            var p = Path()
            p.move(to: pt(0.18, 0.54)); p.addLine(to: pt(0.4, 0.74)); p.addLine(to: pt(0.82, 0.28))
            context.stroke(p, with: shade, style: StrokeStyle(lineWidth: w * 0.12, lineCap: .round, lineJoin: .round))
        case .plus:
            var p = Path()
            p.move(to: pt(0.5, 0.2)); p.addLine(to: pt(0.5, 0.8))
            p.move(to: pt(0.2, 0.5)); p.addLine(to: pt(0.8, 0.5))
            context.stroke(p, with: shade, style: StrokeStyle(lineWidth: w * 0.11, lineCap: .round))
        case .volume(let level):
            var body = Path()
            body.move(to: pt(0.08, 0.4)); body.addLine(to: pt(0.26, 0.4)); body.addLine(to: pt(0.48, 0.2))
            body.addLine(to: pt(0.48, 0.8)); body.addLine(to: pt(0.26, 0.6)); body.addLine(to: pt(0.08, 0.6))
            body.closeSubpath()
            context.fill(body, with: shade)
            context.stroke(body, with: shade, style: StrokeStyle(lineWidth: w * 0.04, lineJoin: .round))
            if level <= 0 {
                var x = Path()
                x.move(to: pt(0.62, 0.38)); x.addLine(to: pt(0.88, 0.62))
                x.move(to: pt(0.88, 0.38)); x.addLine(to: pt(0.62, 0.62))
                context.stroke(x, with: shade, style: line)
            } else {
                var waves = Path()
                if level >= 1 { arc(&waves, 0.46, 0.5, 0.2, -45, 45) }
                if level >= 2 { arc(&waves, 0.46, 0.5, 0.34, -45, 45) }
                if level >= 3 { arc(&waves, 0.46, 0.5, 0.48, -45, 45) }
                context.stroke(waves, with: shade, style: line)
            }
        case .edit:
            var p = Path()
            p.move(to: pt(0.2, 0.8)); p.addLine(to: pt(0.27, 0.56)); p.addLine(to: pt(0.66, 0.17))
            p.addLine(to: pt(0.83, 0.34)); p.addLine(to: pt(0.44, 0.73)); p.closeSubpath()
            p.move(to: pt(0.58, 0.25)); p.addLine(to: pt(0.75, 0.42))
            context.stroke(p, with: shade, style: line)
        case .photo:
            context.stroke(Path(roundedRect: CGRect(x: 0.1 * w, y: 0.2 * h, width: 0.8 * w, height: 0.6 * h), cornerRadius: 0.08 * w), with: shade, style: line)
            context.fill(Path(ellipseIn: CGRect(x: 0.26 * w, y: 0.32 * h, width: 0.14 * w, height: 0.14 * h)), with: shade)
            var hills = Path()
            hills.move(to: pt(0.12, 0.74)); hills.addLine(to: pt(0.38, 0.52)); hills.addLine(to: pt(0.56, 0.68))
            hills.addLine(to: pt(0.68, 0.57)); hills.addLine(to: pt(0.88, 0.74))
            context.stroke(hills, with: shade, style: line)
        case .refresh:
            circularArrow(&context)
        case .trash:
            var p = Path()
            p.move(to: pt(0.16, 0.27)); p.addLine(to: pt(0.84, 0.27))
            p.move(to: pt(0.38, 0.27)); p.addLine(to: pt(0.38, 0.15)); p.addLine(to: pt(0.62, 0.15)); p.addLine(to: pt(0.62, 0.27))
            p.move(to: pt(0.24, 0.27)); p.addLine(to: pt(0.29, 0.86)); p.addLine(to: pt(0.71, 0.86)); p.addLine(to: pt(0.76, 0.27))
            context.stroke(p, with: shade, style: line)
        case .close:
            var p = Path()
            p.move(to: pt(0.26, 0.26)); p.addLine(to: pt(0.74, 0.74))
            p.move(to: pt(0.74, 0.26)); p.addLine(to: pt(0.26, 0.74))
            context.stroke(p, with: shade, style: line)
        case .folder:
            var p = Path()
            p.move(to: pt(0.1, 0.26)); p.addLine(to: pt(0.4, 0.26)); p.addLine(to: pt(0.5, 0.38)); p.addLine(to: pt(0.9, 0.38))
            p.addLine(to: pt(0.9, 0.8)); p.addLine(to: pt(0.1, 0.8)); p.closeSubpath()
            context.stroke(p, with: shade, style: line)
        case .tray:
            var p = Path()
            p.move(to: pt(0.5, 0.1)); p.addLine(to: pt(0.5, 0.56))
            p.move(to: pt(0.3, 0.38)); p.addLine(to: pt(0.5, 0.58)); p.addLine(to: pt(0.7, 0.38))
            p.move(to: pt(0.14, 0.62)); p.addLine(to: pt(0.14, 0.86)); p.addLine(to: pt(0.86, 0.86)); p.addLine(to: pt(0.86, 0.62))
            context.stroke(p, with: shade, style: line)
        case .dots:
            for x in [0.2, 0.5, 0.8] {
                context.fill(Path(ellipseIn: CGRect(x: (x - 0.075) * w, y: 0.425 * h, width: 0.15 * w, height: 0.15 * h)), with: shade)
            }
        case .info:
            context.stroke(Path(ellipseIn: CGRect(x: 0.1 * w, y: 0.1 * h, width: 0.8 * w, height: 0.8 * h)), with: shade, style: line)
            var p = Path()
            p.move(to: pt(0.5, 0.46)); p.addLine(to: pt(0.5, 0.7))
            context.stroke(p, with: shade, style: line)
            context.fill(Path(ellipseIn: CGRect(x: 0.455 * w, y: 0.27 * h, width: 0.09 * w, height: 0.09 * h)), with: shade)
        case .warning:
            var p = Path()
            p.move(to: pt(0.5, 0.1)); p.addLine(to: pt(0.93, 0.86)); p.addLine(to: pt(0.07, 0.86)); p.closeSubpath()
            context.fill(p, with: shade)
            context.stroke(p, with: shade, style: StrokeStyle(lineWidth: w * 0.08, lineJoin: .round))
            var mark = Path()
            mark.move(to: pt(0.5, 0.38)); mark.addLine(to: pt(0.5, 0.6))
            context.stroke(mark, with: .color(.black), style: StrokeStyle(lineWidth: w * 0.09, lineCap: .round))
            context.fill(Path(ellipseIn: CGRect(x: 0.455 * w, y: 0.69 * h, width: 0.09 * w, height: 0.09 * h)), with: .color(.black))
        }
    }
}

/// The feel of every button: it just dims a little while pressed.
struct PlainPress: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.opacity(configuration.isPressed ? 0.55 : 1)
    }
}

/// A slider drawn by us: a thin bar and a round handle that grows while you drag it.
struct PSlider: View {
    @Binding var value: Double
    var range: ClosedRange<Double>
    var step: Double? = nil
    var tint: Color = .white
    var onEditing: (Bool) -> Void = { _ in }

    @State private var dragging = false

    var body: some View {
        GeometryReader { geo in
            let width = max(geo.size.width, 1)
            let span = range.upperBound - range.lowerBound
            let fraction = span > 0 ? min(max((value - range.lowerBound) / span, 0), 1) : 0
            let handle: CGFloat = 14
            let barHeight: CGFloat = dragging ? 7 : 4
            let travel = max(width - handle, 1)
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.22)).frame(height: barHeight)
                Capsule().fill(tint).frame(width: travel * CGFloat(fraction) + handle / 2, height: barHeight)
                Circle().fill(Color.white)
                    .frame(width: handle, height: handle)
                    .scaleEffect(dragging ? 1.35 : 1)
                    .offset(x: travel * CGFloat(fraction))
            }
            .frame(width: width, height: geo.size.height)
            .contentShape(Rectangle())
            .animation(.easeOut(duration: 0.12), value: dragging)
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { drag in
                        if !dragging { dragging = true; onEditing(true) }
                        set(from: drag.location.x, travel: travel, handle: handle)
                    }
                    .onEnded { drag in
                        set(from: drag.location.x, travel: travel, handle: handle)
                        dragging = false
                        onEditing(false)
                    }
            )
        }
        .frame(height: 30)
    }

    private func set(from x: CGFloat, travel: CGFloat, handle: CGFloat) {
        let fraction = min(max(Double((x - handle / 2) / travel), 0), 1)
        var next = range.lowerBound + fraction * (range.upperBound - range.lowerBound)
        if let step, step > 0 { next = (next / step).rounded() * step }
        value = min(max(next, range.lowerBound), range.upperBound)
    }
}

/// An on/off switch drawn by us.
struct PSwitch: View {
    @Binding var isOn: Bool
    var tint: Color

    var body: some View {
        Button { isOn.toggle() } label: {
            ZStack(alignment: isOn ? .trailing : .leading) {
                Capsule().fill(isOn ? tint : Color.white.opacity(0.22)).frame(width: 48, height: 28)
                Circle().fill(Color.white).frame(width: 22, height: 22).padding(3)
            }
            .animation(.easeOut(duration: 0.15), value: isOn)
        }
        .buttonStyle(PlainPress())
    }
}

/// The loading ring.
struct PSpinner: View {
    @State private var spin = false

    var body: some View {
        Circle()
            .trim(from: 0.08, to: 0.75)
            .stroke(Color.white, style: StrokeStyle(lineWidth: 4, lineCap: .round))
            .frame(width: 46, height: 46)
            .rotationEffect(.degrees(spin ? 360 : 0))
            .onAppear {
                withAnimation(.linear(duration: 0.9).repeatForever(autoreverses: false)) { spin = true }
            }
    }
}
