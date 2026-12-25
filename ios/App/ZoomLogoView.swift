import SwiftUI
import UIKit

/// The "logo flies toward the camera" part of the open transition, done with Core Animation.
///
/// Built from what a frame-by-frame look at a screen recording showed:
/// - The old version scaled a view that was clipped by rounded corners with a shadow. At 40x that is a huge
///   off-screen pass on every frame, and the screen froze for ~0.15 s right when the logo filled it. Now the logo
///   (shape, gradient, shadow) is drawn once into a bitmap, and the animation only moves that bitmap: no masks, no shadows.
/// - The white circle of the symbol filled the whole screen and flashed white. Now the symbol fades out early, so
///   the screen fills with the tool's own color, which then fades away.
struct ZoomLogo: UIViewRepresentable {
    let tool: Tool
    let size: CGFloat
    let onDone: () -> Void

    func makeUIView(context: Context) -> ZoomLogoUIView {
        ZoomLogoUIView(symbol: tool.symbol, colors: tool.colors.map { UIColor($0) }, logoSize: size, onDone: onDone)
    }

    func updateUIView(_ uiView: ZoomLogoUIView, context: Context) {}
}

final class ZoomLogoUIView: UIView {
    // Timeline, in seconds after the animation starts.
    private let zoomDuration = 0.6
    private let glyphFade = 0.22
    private let fadeStart = 0.34
    private let fadeDuration = 0.26
    private let maxScale: CGFloat = 16

    private let holder = UIView()
    private let glyph = UIImageView()
    private let onDone: () -> Void
    private var started = false

    init(symbol: String, colors: [UIColor], logoSize: CGFloat, onDone: @escaping () -> Void) {
        self.onDone = onDone
        super.init(frame: .zero)
        // Same colors as Theme.background, so the screen looks unchanged when this view appears.
        backgroundColor = UIColor { $0.userInterfaceStyle == .dark ? UIColor(hex: 0x14110F) : UIColor(hex: 0xFBF6EE) }

        let pad: CGFloat = 36 // room for the shadow
        let canvas = logoSize + pad * 2
        let art = ZoomLogoUIView.drawLogo(colors: colors, logoSize: logoSize, pad: pad)
        holder.frame = CGRect(x: 0, y: 0, width: canvas, height: canvas)

        let artView = UIImageView(image: art)
        artView.frame = holder.bounds
        holder.addSubview(artView)

        // The symbol is drawn larger than it is shown, so it stays sharp while it is scaled up.
        let glyphSide = logoSize * 0.46 * 1.6
        let config = UIImage.SymbolConfiguration(pointSize: logoSize * 0.46 * 6, weight: .semibold)
        glyph.image = UIImage(systemName: symbol, withConfiguration: config)?.withRenderingMode(.alwaysTemplate)
        glyph.tintColor = .white
        glyph.contentMode = .scaleAspectFit
        glyph.frame = CGRect(x: (canvas - glyphSide) / 2, y: (canvas - glyphSide) / 2, width: glyphSide, height: glyphSide)
        holder.addSubview(glyph)
        addSubview(holder)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    /// The logo tile with its shadow, drawn once at 8x so it stays reasonably sharp while it is enlarged.
    private static func drawLogo(colors: [UIColor], logoSize: CGFloat, pad: CGFloat) -> UIImage {
        let canvas = logoSize + pad * 2
        let box = CGRect(x: pad, y: pad, width: logoSize, height: logoSize)
        let radius = logoSize * 0.30

        let root = UIView(frame: CGRect(x: 0, y: 0, width: canvas, height: canvas))
        let shadow = UIView(frame: box)
        shadow.backgroundColor = colors.last ?? .gray
        shadow.layer.cornerRadius = radius
        shadow.layer.cornerCurve = .continuous
        shadow.layer.shadowColor = (colors.last ?? .gray).cgColor
        shadow.layer.shadowOpacity = 0.35
        shadow.layer.shadowRadius = 10
        shadow.layer.shadowOffset = CGSize(width: 0, height: 6)
        root.addSubview(shadow)

        let clip = UIView(frame: box)
        clip.layer.cornerRadius = radius
        clip.layer.cornerCurve = .continuous
        clip.clipsToBounds = true
        let gradient = CAGradientLayer()
        gradient.frame = clip.bounds
        gradient.colors = colors.map { $0.cgColor }
        gradient.startPoint = CGPoint(x: 0, y: 0)
        gradient.endPoint = CGPoint(x: 1, y: 1)
        clip.layer.addSublayer(gradient)
        root.addSubview(clip)

        let format = UIGraphicsImageRendererFormat()
        format.scale = 8
        format.opaque = false
        return UIGraphicsImageRenderer(size: root.bounds.size, format: format).image { ctx in
            root.layer.render(in: ctx.cgContext)
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        holder.center = CGPoint(x: bounds.midX, y: bounds.midY)
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        guard window != nil, !started else { return }
        started = true
        // Go straight away. Core Animation begins at the next screen update, after the tool underneath has been
        // built, and then keeps running smoothly whatever the main thread is doing.
        DispatchQueue.main.async { [weak self] in self?.run() }
    }

    private func run() {
        // Size: 1 -> 16, as 16^progress so equal steps look like equal steps of zooming. The progress keeps a steady,
        // fast speed for the first half and only then slows down (speed falls in a straight line to zero).
        let steps = 90
        let times = (0...steps).map { NSNumber(value: Double($0) / Double(steps)) }
        let hold = 0.5
        let total = hold + (1 - hold) / 2
        let scales = (0...steps).map { i -> NSNumber in
            let t = Double(i) / Double(steps)
            let distance = t <= hold ? t : hold + (t - hold) - pow(t - hold, 2) / (2 * (1 - hold))
            return NSNumber(value: pow(Double(maxScale), distance / total))
        }
        let zoom = CAKeyframeAnimation(keyPath: "transform.scale")
        zoom.values = scales
        zoom.keyTimes = times
        zoom.calculationMode = .linear
        zoom.duration = zoomDuration
        zoom.fillMode = .forwards
        zoom.isRemovedOnCompletion = false
        holder.layer.add(zoom, forKey: "zoom")

        // The symbol (a white disc and an arrow) would flood the screen white, so it fades out early.
        let g = CABasicAnimation(keyPath: "opacity")
        g.fromValue = 1
        g.toValue = 0
        g.duration = glyphFade
        g.timingFunction = CAMediaTimingFunction(name: .easeIn)
        g.fillMode = .forwards
        g.isRemovedOnCompletion = false
        glyph.layer.add(g, forKey: "glyph")

        // Then the whole thing (the screen full of the tool's color) fades to show the tool underneath.
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 1
        fade.toValue = 0
        fade.beginTime = CACurrentMediaTime() + fadeStart
        fade.duration = fadeDuration
        fade.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        fade.fillMode = .both
        fade.isRemovedOnCompletion = false
        layer.add(fade, forKey: "fade")

        DispatchQueue.main.asyncAfter(deadline: .now() + fadeStart + fadeDuration + 0.02) { [weak self] in
            self?.isHidden = true
            self?.onDone()
        }
    }
}
