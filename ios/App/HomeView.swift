import SwiftUI

// The Multitool home screen: one tile per tool. To add a tool, add a case to `Tool`,
// give it a title, caption, symbol and colors, and return its screen from `HomeView.screen(for:)`.

enum Tool: String, CaseIterable, Identifiable {
    case recipes, gallery, torrents, importer, videos, browser

    var id: String { rawValue }

    var title: String {
        switch self {
        case .recipes: return "Recipes"
        case .gallery: return "Gallery cleaner"
        case .torrents: return "Torrents"
        case .importer: return "App Importer"
        case .videos: return "Videos"
        case .browser: return "Browser"
        }
    }

    var caption: String {
        switch self {
        case .recipes: return "Save recipes from TikTok and Instagram"
        case .gallery: return "Swipe through photos and delete the ones you don't want"
        case .torrents: return "Download .torrent files to your phone"
        case .importer: return "Import .ipa files and check what this phone supports"
        case .videos: return "Watch any video file, with subtitles and where you left off"
        case .browser: return "Browse torrent sites with the popups and redirects blocked"
        }
    }

    var symbol: String {
        switch self {
        case .recipes: return "fork.knife"
        case .gallery: return "photo.stack.fill"
        case .torrents: return "arrow.down.circle.fill"
        case .importer: return "shippingbox.fill"
        case .videos: return "play.rectangle.fill"
        case .browser: return "safari.fill"
        }
    }

    /// The color used for buttons, progress bars and highlights inside this tool (matches the tile).
    var accent: Color {
        switch self {
        case .recipes: return Theme.defaultAccent
        case .gallery: return Theme.dynamic(0x3A7BD5, 0x6CC1E8)
        case .torrents: return Theme.dynamic(0x3E8E6F, 0x7BC4A0)
        case .importer: return Theme.dynamic(0x6B5BD6, 0xB28DFF)
        case .videos: return Theme.dynamic(0xC2365A, 0xFF6B8A)
        case .browser: return Theme.dynamic(0xC77700, 0xFFB84D)
        }
    }

    var colors: [Color] {
        switch self {
        case .recipes: return [Color(hex: 0xFF9A5C), Color(hex: 0xE8553D)]
        case .gallery: return [Color(hex: 0x6CC1E8), Color(hex: 0x3A7BD5)]
        case .torrents: return [Color(hex: 0x7BC4A0), Color(hex: 0x3E8E6F)]
        case .importer: return [Color(hex: 0xB28DFF), Color(hex: 0x6B5BD6)]
        case .videos: return [Color(hex: 0xFF8FA3), Color(hex: 0xD6456B)]
        case .browser: return [Color(hex: 0xFFD27A), Color(hex: 0xD98200)]
        }
    }
}

/// A tool's logo: its symbol on its own color. Used on the home screen and reusable on a tool's own page.
struct ToolLogo: View {
    let tool: Tool
    var size: CGFloat = 64

    var body: some View {
        Image(systemName: tool.symbol)
            .font(.system(size: size * 0.46, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(
                LinearGradient(colors: tool.colors, startPoint: .topLeading, endPoint: .bottomTrailing),
                in: RoundedRectangle(cornerRadius: size * 0.30, style: .continuous)
            )
            .shadow(color: tool.colors.last?.opacity(0.35) ?? .clear, radius: 10, x: 0, y: 6)
    }
}

// MARK: - Open transition
// Tapping a tile: the other tiles fade away while its logo glides to the middle of the screen. The tool is then
// opened underneath without animation, and the logo zooms toward the camera until it fills the screen and fades
// out, so the finished tool is already there when the logo disappears.

private struct LogoFramesKey: PreferenceKey {
    static var defaultValue: [Tool: CGRect] = [:]
    static func reduce(value: inout [Tool: CGRect], nextValue: () -> [Tool: CGRect]) {
        value.merge(nextValue()) { $1 }
    }
}

private struct FlyingLogoState {
    let tool: Tool
    let frame: CGRect
}

/// The size the logo has while it sits in the middle of the screen.
private let centerLogoSize: CGFloat = 96

/// Step 1, drawn over the home screen: the tapped logo glides from its tile to the middle.
private struct FlyingLogo: View {
    let state: FlyingLogoState
    @State private var arrived = false

    var body: some View {
        GeometryReader { geo in
            let origin = geo.frame(in: .global).origin
            let start = CGPoint(x: state.frame.midX - origin.x, y: state.frame.midY - origin.y)
            let end = CGPoint(x: geo.size.width / 2, y: geo.size.height / 2)
            ToolLogo(tool: state.tool, size: state.frame.width)
                .scaleEffect(arrived ? centerLogoSize / state.frame.width : 1)
                .position(arrived ? end : start)
                .onAppear {
                    withAnimation(.timingCurve(0.22, 1, 0.36, 1, duration: 0.52)) { arrived = true }
                }
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
    }
}

/// Step 2, drawn over the opened tool: the logo (already in the middle) zooms toward the camera until it covers
/// the screen, then fades out. The animation itself is in ZoomLogoView.swift (Core Animation, so it stays smooth).
private struct ZoomIntro: View {
    let tool: Tool
    @State private var gone = false

    var body: some View {
        if !gone {
            ZoomLogo(tool: tool, size: centerLogoSize) { gone = true }
                .ignoresSafeArea()
        }
    }
}

/// Makes everything inside use the opened tool's accent color (Theme.accent). It is set before the tool's views
/// are built and put back to the default when the tool closes.
private struct ToolHost<Content: View>: View {
    let content: Content
    init(tool: Tool, @ViewBuilder content: () -> Content) {
        Theme.accentOverride = tool == .recipes ? nil : tool.accent
        self.content = content()
    }
    var body: some View { content }
}

struct HomeView: View {
    @ObservedObject private var torrents = TorrentStore.shared
    @ObservedObject private var videoImport = VideoImportCenter.shared
    @State private var open: Tool?
    @State private var showSettings = false
    @State private var launchError: String?
    @State private var logoFrames: [Tool: CGRect] = [:]
    @State private var flying: FlyingLogoState?
    @State private var departing = false
    @State private var intro = false
    @State private var homeTick = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private let columns = [GridItem(.flexible(), spacing: 16), GridItem(.flexible(), spacing: 16)]

    var body: some View {
        ZStack {
            Theme.background.ignoresSafeArea()
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    HStack(alignment: .top) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Multitool").font(Theme.serif(40)).foregroundStyle(Theme.ink)
                            Text("Pick a tool").font(.subheadline).foregroundStyle(Theme.inkSoft)
                        }
                        Spacer(minLength: 12)
                        // Where you enter your own Worker address, token and AI key (the same screen as in Recipes).
                        Button { showSettings = true } label: {
                            Image(systemName: "gearshape")
                                .font(.system(size: 20, weight: .semibold))
                                .foregroundStyle(Theme.ink)
                                .frame(width: 44, height: 44)
                                .background(Theme.ink.opacity(0.08), in: Circle())
                        }
                        .buttonStyle(PressableStyle())
                        .accessibilityLabel("Settings")
                    }
                    .padding(.top, 12)

                    LazyVGrid(columns: columns, spacing: 16) {
                        ForEach(Tool.allCases) { tool in
                            Button {
                                start(tool)
                            } label: {
                                tile(tool)
                            }
                            .buttonStyle(PressableStyle())
                        }
                    }
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 40)
            }
            .opacity(departing ? 0 : 1)
            .accessibilityHidden(homeTick < 0) // reads homeTick so the home screen redraws in orange after a tool closes
            .scaleEffect(departing ? 0.94 : 1)
            .allowsHitTesting(!departing)
            if let flying { FlyingLogo(state: flying) }
        }
        .onPreferenceChange(LogoFramesKey.self) { logoFrames = $0 }
        .sheet(isPresented: $showSettings) { SettingsView() }
        .fullScreenCover(item: $open, onDismiss: {
            Theme.accentOverride = nil
            homeTick += 1
        }) { tool in
            ToolHost(tool: tool) {
                ZStack {
                    screen(for: tool)
                    if intro { ZoomIntro(tool: tool) }
                }
            }
        }
        // Back on the home screen: bring the tiles back.
        .onChange(of: open) { tool in
            guard tool == nil else { return }
            intro = false
            flying = nil
            withAnimation(.easeOut(duration: 0.35)) { departing = false }
        }
        .onAppear { launchError = RSLauncherTakeError() }
        .alert("The app did not start", isPresented: Binding(get: { launchError != nil }, set: { if !$0 { launchError = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(launchError ?? "") }
        // A .torrent file or magnet link opened with the app jumps straight to Torrents.
        // A folder shared from the Files app opens Videos, which then asks where to move it.
        .onChange(of: videoImport.showScreen) { show in
            guard show else { return }
            open = .videos
            videoImport.showScreen = false
        }
        .onChange(of: torrents.showScreen) { show in
            guard show else { return }
            open = .torrents
            torrents.showScreen = false
        }
    }

    private func start(_ tool: Tool) {
        Haptics.light()
        guard !reduceMotion, flying == nil, let frame = logoFrames[tool] else {
            open = tool
            return
        }
        flying = FlyingLogoState(tool: tool, frame: frame)
        withAnimation(.easeOut(duration: 0.34)) { departing = true }
        // The glide is almost still after 0.34 s, so open the tool underneath it without the usual slide-up.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.34) {
            intro = true
            var t = Transaction()
            t.disablesAnimations = true
            withTransaction(t) { open = tool }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { flying = nil }
        }
    }

    @ViewBuilder
    private func screen(for tool: Tool) -> some View {
        switch tool {
        case .recipes: RecipeListView().tint(tool.accent)
        case .gallery: PhotoCleanerView().tint(tool.accent)
        case .torrents: TorrentsView().tint(tool.accent)
        case .importer: AppImporterView().tint(tool.accent)
        case .videos: VideosHomeView().tint(tool.accent)
        case .browser: BrowserView().tint(tool.accent)
        }
    }

    private func tile(_ tool: Tool) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            ToolLogo(tool: tool, size: 60)
                .background(GeometryReader { geo in
                    Color.clear.preference(key: LogoFramesKey.self, value: [tool: geo.frame(in: .global)])
                })
            VStack(alignment: .leading, spacing: 4) {
                Text(tool.title)
                    .font(Theme.serif(19))
                    .foregroundStyle(Theme.ink)
                    .multilineTextAlignment(.leading)
                Text(liveCaption(tool))
                    .font(.footnote)
                    .foregroundStyle(Theme.inkSoft)
                    .multilineTextAlignment(.leading)
                    .lineLimit(3)
            }
            Spacer(minLength: 0)
        }
        .padding(16)
        .frame(maxWidth: .infinity, minHeight: 176, alignment: .topLeading)
        .cardStyle(radius: 26)
    }

    /// The Torrents tile shows what is downloading right now.
    private func liveCaption(_ tool: Tool) -> String {
        guard tool == .torrents else { return tool.caption }
        let active = torrents.items.filter { !$0.paused && !$0.finished }
        guard !active.isEmpty else { return tool.caption }
        let rate = active.reduce(0) { $0 + Int($1.downRate) }
        return rate > 0 ? "\(active.count) downloading, \(Fmt.speed(rate))" : "\(active.count) downloading"
    }
}
