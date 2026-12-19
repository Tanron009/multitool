import SwiftUI

// The Multitool home screen: one tile per tool. To add a tool, add a case to `Tool`,
// give it a title, caption, symbol and colors, and return its screen from `HomeView.screen(for:)`.

enum Tool: String, CaseIterable, Identifiable {
    case recipes, gallery, torrents, importer

    var id: String { rawValue }

    var title: String {
        switch self {
        case .recipes: return "Recipes"
        case .gallery: return "Gallery cleaner"
        case .torrents: return "Torrents"
        case .importer: return "App Importer"
        }
    }

    var caption: String {
        switch self {
        case .recipes: return "Save recipes from TikTok and Instagram"
        case .gallery: return "Swipe through photos and delete the ones you don't want"
        case .torrents: return "Download .torrent files to your phone"
        case .importer: return "Import .ipa files and check what this phone supports"
        }
    }

    var symbol: String {
        switch self {
        case .recipes: return "fork.knife"
        case .gallery: return "photo.stack.fill"
        case .torrents: return "arrow.down.circle.fill"
        case .importer: return "shippingbox.fill"
        }
    }

    var colors: [Color] {
        switch self {
        case .recipes: return [Color(hex: 0xFF9A5C), Color(hex: 0xE8553D)]
        case .gallery: return [Color(hex: 0x6CC1E8), Color(hex: 0x3A7BD5)]
        case .torrents: return [Color(hex: 0x7BC4A0), Color(hex: 0x3E8E6F)]
        case .importer: return [Color(hex: 0xB28DFF), Color(hex: 0x6B5BD6)]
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

struct HomeView: View {
    @ObservedObject private var torrents = TorrentStore.shared
    @State private var open: Tool?
    @State private var launchError: String?

    private let columns = [GridItem(.flexible(), spacing: 16), GridItem(.flexible(), spacing: 16)]

    var body: some View {
        ZStack {
            Theme.background.ignoresSafeArea()
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Multitool").font(Theme.serif(40)).foregroundStyle(Theme.ink)
                        Text("Pick a tool").font(.subheadline).foregroundStyle(Theme.inkSoft)
                    }
                    .padding(.top, 12)

                    LazyVGrid(columns: columns, spacing: 16) {
                        ForEach(Tool.allCases) { tool in
                            Button {
                                Haptics.light()
                                open = tool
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
        }
        .fullScreenCover(item: $open) { tool in screen(for: tool) }
        .onAppear { launchError = RSLauncherTakeError() }
        .alert("The app did not start", isPresented: Binding(get: { launchError != nil }, set: { if !$0 { launchError = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(launchError ?? "") }
        // A .torrent file or magnet link opened with the app jumps straight to Torrents.
        .onChange(of: torrents.showScreen) { show in
            guard show else { return }
            open = .torrents
            torrents.showScreen = false
        }
    }

    @ViewBuilder
    private func screen(for tool: Tool) -> some View {
        switch tool {
        case .recipes: RecipeListView().tint(Theme.accent)
        case .gallery: PhotoCleanerView().tint(Theme.accent)
        case .torrents: TorrentsView().tint(Theme.accent)
        case .importer: AppImporterView().tint(Theme.accent)
        }
    }

    private func tile(_ tool: Tool) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            ToolLogo(tool: tool, size: 60)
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
