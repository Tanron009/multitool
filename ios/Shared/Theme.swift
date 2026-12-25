import SwiftUI
import UIKit

// MARK: - Colors

extension UIColor {
    convenience init(hex: UInt32) {
        self.init(
            red: CGFloat((hex >> 16) & 0xFF) / 255,
            green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255,
            alpha: 1
        )
    }
}

extension Color {
    init(hex: UInt32) { self.init(UIColor(hex: hex)) }
}

enum Theme {
    /// A color that switches between a light and a dark value with the system appearance.
    static func dynamic(_ light: UInt32, _ dark: UInt32) -> Color {
        Color(UIColor { $0.userInterfaceStyle == .dark ? UIColor(hex: dark) : UIColor(hex: light) })
    }

    static let background = dynamic(0xFBF6EE, 0x14110F)
    static let card = dynamic(0xFFFFFF, 0x211D1A)
    /// The app's own orange, used on the home screen and in Recipes.
    static let defaultAccent = dynamic(0xE8553D, 0xFF7A5C)
    /// Set while a tool is open so everything in it (`Theme.accent`) uses that tool's color. nil = the default orange.
    static var accentOverride: Color?
    static var accent: Color { accentOverride ?? defaultAccent }
    static let saffron = Color(hex: 0xF4B942)
    static let sage = dynamic(0x5E8B6A, 0x8DB596)
    static let ink = dynamic(0x2A211B, 0xF5EEE6)
    static let inkSoft = dynamic(0x7A6E65, 0xA89C92)

    private static let gradientHexes: [[UInt32]] = [
        [0xFF9A5C, 0xE8553D], [0xF4B942, 0xE8853D], [0x7BC4A0, 0x3E8E6F],
        [0xB28DFF, 0x6B5BD6], [0xFF8FA3, 0xD6456B], [0x6CC1E8, 0x3A7BD5],
    ]

    /// A stable gradient for a given string, used when a recipe has no thumbnail.
    static func gradient(for seed: String) -> LinearGradient {
        let hash = seed.unicodeScalars.reduce(5381) { ($0 &* 33) &+ Int($1.value) }
        let colors = gradientHexes[(hash & Int.max) % gradientHexes.count].map { Color(hex: $0) }
        return LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing)
    }

    static func serif(_ size: CGFloat, weight: Font.Weight = .bold) -> Font {
        .system(size: size, weight: weight, design: .serif)
    }
}

// MARK: - Haptics

enum Haptics {
    static func success() { UINotificationFeedbackGenerator().notificationOccurred(.success) }
    static func warning() { UINotificationFeedbackGenerator().notificationOccurred(.warning) }
    static func light() { UIImpactFeedbackGenerator(style: .light).impactOccurred() }
    static func select() { UISelectionFeedbackGenerator().selectionChanged() }
}

// MARK: - Button style and modifiers

/// Buttons squish slightly under the finger and spring back.
struct PressableStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.96 : 1)
            .animation(.spring(response: 0.3, dampingFraction: 0.65), value: configuration.isPressed)
    }
}

extension View {
    func cardStyle(radius: CGFloat = 24) -> some View {
        self
            .background(Theme.card, in: RoundedRectangle(cornerRadius: radius, style: .continuous))
            .shadow(color: .black.opacity(0.07), radius: 14, x: 0, y: 6)
    }

    /// Fades and floats the view in when it first appears (also when scrolled into view in a lazy stack).
    func appear(delay: Double = 0) -> some View { modifier(AppearModifier(delay: delay)) }

    func shimmer() -> some View { modifier(ShimmerModifier()) }
}

struct AppearModifier: ViewModifier {
    let delay: Double
    @State private var shown = false

    func body(content: Content) -> some View {
        content
            .opacity(shown ? 1 : 0)
            .offset(y: shown ? 0 : 22)
            .scaleEffect(shown ? 1 : 0.98)
            .onAppear {
                withAnimation(.spring(response: 0.55, dampingFraction: 0.82).delay(delay)) { shown = true }
            }
    }
}

struct ShimmerModifier: ViewModifier {
    @State private var phase: CGFloat = -1

    func body(content: Content) -> some View {
        content
            .overlay(
                GeometryReader { geo in
                    LinearGradient(colors: [.clear, .white.opacity(0.35), .clear], startPoint: .leading, endPoint: .trailing)
                        .frame(width: geo.size.width * 0.7)
                        .offset(x: phase * geo.size.width)
                }
                .clipped()
                .allowsHitTesting(false)
            )
            .onAppear {
                withAnimation(.linear(duration: 1.4).repeatForever(autoreverses: false)) { phase = 1.2 }
            }
    }
}

// MARK: - Reusable views

struct SpinnerRing: View {
    var size: CGFloat = 56
    var lineWidth: CGFloat = 5
    var color: Color = Theme.accent
    @State private var spin = false

    var body: some View {
        Circle()
            .trim(from: 0.05, to: 0.75)
            .stroke(color, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
            .frame(width: size, height: size)
            .rotationEffect(.degrees(spin ? 360 : 0))
            .onAppear {
                withAnimation(.linear(duration: 0.9).repeatForever(autoreverses: false)) { spin = true }
            }
    }
}

/// Cycles through lines of text with a soft slide/fade between them.
struct RotatingText: View {
    let lines: [String]
    @State private var index = 0
    @State private var timer = Timer.publish(every: 2.4, on: .main, in: .common).autoconnect()

    var body: some View {
        Text(lines.isEmpty ? "" : lines[index % lines.count])
            .id(index)
            .transition(.asymmetric(
                insertion: .move(edge: .bottom).combined(with: .opacity),
                removal: .move(edge: .top).combined(with: .opacity)
            ))
            .onReceive(timer) { _ in
                withAnimation(.spring(response: 0.5, dampingFraction: 0.85)) { index += 1 }
            }
            .clipped()
    }
}

struct Chip: View {
    let icon: String
    let text: String
    var tint: Color = Theme.accent

    var body: some View {
        Label(text, systemImage: icon)
            .font(.footnote.weight(.semibold))
            .foregroundStyle(tint)
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(tint.opacity(0.12), in: Capsule())
    }
}

/// Thumbnail with a fade-in, falling back to a colorful gradient (social thumbnails often expire).
struct HeroImage: View {
    let urlString: String?
    let seed: String

    var body: some View {
        ZStack {
            Theme.gradient(for: seed)
            Image(systemName: "fork.knife")
                .font(.system(size: 44, weight: .semibold))
                .foregroundStyle(.white.opacity(0.35))
            if let s = urlString, let url = URL(string: s) {
                AsyncImage(url: url, transaction: Transaction(animation: .easeOut(duration: 0.45))) { phase in
                    if let image = phase.image {
                        image.resizable().scaledToFill().transition(.opacity)
                    } else {
                        Color.clear
                    }
                }
            }
        }
        // A thumbnail scaled to fill spills past its frame. Clipping hides that but still lets it take
        // touches, which blocked the filter pills and other cards. The image never needs to be tapped.
        .allowsHitTesting(false)
    }
}
