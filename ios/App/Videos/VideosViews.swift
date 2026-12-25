import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

// The Videos tool, dressed as its own streaming service ("marquee") instead of looking like the rest of Multitool:
// a featured banner, rows of posters, a series page with episodes. Everything is plain folders in Files (VideoLibrary.swift).
// No system navigation bar, alerts, menus or symbols: navigation, sheets and name prompts are drawn here.

enum VTheme {
    static let bg = Color(hex: 0x07080C)
    static let surface = Color(hex: 0x12141B)
    static let raised = Color(hex: 0x1D2029)
    static let accent = Color(hex: 0xFFB400)
    static let dim = Color.white.opacity(0.62)
    static let danger = Color(hex: 0xFF6B5E)

    static func serif(_ size: CGFloat, _ weight: Font.Weight = .black) -> Font {
        .system(size: size, weight: weight, design: .serif)
    }

    /// A color pair picked from the folder's name, shown until the folder gets a cover.
    static func gradient(for name: String) -> LinearGradient {
        var hash: UInt64 = 5381
        for scalar in name.unicodeScalars { hash = (hash &* 33) &+ UInt64(scalar.value) }
        let hue = Double(hash % 360) / 360
        let other = (hue + 0.08).truncatingRemainder(dividingBy: 1)
        return LinearGradient(
            colors: [Color(hue: hue, saturation: 0.5, brightness: 0.55), Color(hue: other, saturation: 0.7, brightness: 0.2)],
            startPoint: .topLeading, endPoint: .bottomTrailing)
    }
}

struct PlayRequest: Identifiable {
    let id = UUID()
    let episodes: [Episode]
    let index: Int
}

private func coverStamp(of folder: URL) -> Date? {
    (try? FileManager.default.attributesOfItem(atPath: VideoFS.coverURL(for: folder).path))?[.modificationDate] as? Date
}

struct FolderArt: View {
    let name: String
    let coverURL: URL
    let stamp: Date?

    var body: some View {
        ZStack {
            VTheme.gradient(for: name)
            CoverImage(url: coverURL, stamp: stamp)
        }
    }
}

// MARK: - Data

struct ContinueItem: Identifiable {
    let episode: Episode
    let entry: WatchEntry
    let folderURL: URL?
    let stamp: Date?
    var id: String { episode.id }
}

struct Shelf: Identifiable {
    let category: VideoFolder
    let series: [VideoFolder]
    var id: String { category.id }
}

/// What the big banner on the home screen shows.
struct HeroState {
    let folder: URL
    let name: String
    let coverStamp: Date?
    let episodeURL: URL?
    let episodeKey: String?
    /// 1 = first episode (the banner shows the show's cover); later ones show a picture from the episode.
    let number: Int
    let line: String
    let label: String
}

@MainActor
final class StreamStore: ObservableObject {
    @Published var shelves: [Shelf] = []
    @Published var continueItems: [ContinueItem] = []
    @Published var hero: HeroState?
    @Published var frameVersion = 0
    @Published var loaded = false
    private var frameJobs = Set<String>()
    private var failedFrames = Set<String>()

    func reload() async {
        VideoFS.ensureRoot()
        let root = VideoFS.root
        let found: [Shelf] = await Task.detached(priority: .userInitiated) {
            VideoFS.subfolders(of: root).map { category in
                Shelf(
                    category: VideoFS.folderInfo(category, countEpisodes: false),
                    series: VideoFS.subfolders(of: category).map { VideoFS.folderInfo($0, countEpisodes: false) })
            }
        }.value
        let items: [ContinueItem] = WatchStore.shared.continueWatching().map { pair in
            let folder = videoFolderURL(forRelativePath: pair.episode.relativePath)
            return ContinueItem(episode: pair.episode, entry: pair.entry, folderURL: folder, stamp: folder.flatMap { coverStamp(of: $0) })
        }
        let entries = WatchStore.shared.entries
        let banner: HeroState? = await Task.detached(priority: .userInitiated) {
            StreamStore.computeHero(shelves: found, entries: entries)
        }.value
        shelves = found
        continueItems = items
        hero = banner
        loaded = true

        // In the background: covers for shows that have none, and the banner picture for the episode you are on.
        CoverService.shared.scan(found) { [weak self] in
            Task { await self?.reload() }
        }
        makeFrameIfNeeded(for: banner)
    }

    /// The episode the banner offers. Found by matching saved progress against the episodes on disk
    /// (not by stored paths), so it works however the folder path is spelled.
    nonisolated static func computeHero(shelves: [Shelf], entries: [String: WatchEntry]) -> HeroState? {
        struct Candidate {
            let folder: VideoFolder
            let episodes: [Episode]
            let index: Int
            let entry: WatchEntry
        }
        let all = shelves.flatMap { $0.series }
        var candidates: [Candidate] = []
        for series in all {
            let episodes = VideoFS.episodes(under: series.url)
            for (index, episode) in episodes.enumerated() {
                guard let entry = entries[episode.key], entry.watched || entry.seconds > 5 else { continue }
                candidates.append(Candidate(folder: series, episodes: episodes, index: index, entry: entry))
            }
        }
        candidates.sort { $0.entry.updated > $1.entry.updated }

        for c in candidates {
            var index = c.index
            if c.entry.watched {
                // Finished: offer the next episode that isn't watched yet.
                guard let next = c.episodes.indices.first(where: { $0 > c.index && entries[c.episodes[$0].key]?.watched != true }) else { continue }
                index = next
            }
            let episode = c.episodes[index]
            var line = "Episode \(index + 1)  ·  \(episode.title)"
            if index == c.index, !c.entry.watched, c.entry.duration > 0 {
                let left = Int((c.entry.duration - c.entry.seconds) / 60)
                if left > 0 { line += "  ·  \(left) min left" }
            }
            return HeroState(
                folder: c.folder.url, name: c.folder.name, coverStamp: c.folder.coverStamp, episodeURL: episode.url,
                episodeKey: episode.key, number: index + 1, line: line, label: "Continue")
        }
        // Nothing started yet: the first show with a cover.
        guard let pick = all.first(where: { $0.coverStamp != nil }) ?? all.first else { return nil }
        return HeroState(
            folder: pick.url, name: pick.name, coverStamp: pick.coverStamp, episodeURL: nil, episodeKey: nil,
            number: 1, line: "", label: "Play")
    }

    private func makeFrameIfNeeded(for hero: HeroState?) {
        guard let hero, hero.number > 1, let key = hero.episodeKey, let url = hero.episodeURL else { return }
        guard !FrameStore.exists(key: key), !frameJobs.contains(key), !failedFrames.contains(key), !CoverService.shared.playerOpen else { return }
        frameJobs.insert(key)
        Task.detached(priority: .utility) { [weak self] in
            let ok = FrameStore.make(episodeURL: url, key: key)
            await MainActor.run {
                guard let self else { return }
                self.frameJobs.remove(key)
                if ok { self.frameVersion += 1 } else { self.failedFrames.insert(key) }
            }
        }
    }
}

enum VRoute: Hashable {
    case category(URL, String)
    case series(URL, String)

    var url: URL {
        switch self {
        case .category(let url, _), .series(let url, _): return url
        }
    }
}

struct SheetAction: Identifiable {
    let id = UUID()
    let title: String
    var destructive = false
    var icon: PIcon.Kind? = nil
    let run: () -> Void
}

struct SheetArt {
    let name: String
    let coverURL: URL
    let stamp: Date?
}

struct SheetContent: Identifiable {
    let id = UUID()
    let title: String
    var message = ""
    let actions: [SheetAction]
    var art: SheetArt? = nil
}

struct PromptContent: Identifiable {
    let id = UUID()
    let title: String
    let message: String
    let confirm: String
    let text: String
    let run: (String) -> Void
}

/// Shared state of the whole Videos tool: where you are, which sheet or prompt is open, what is playing.
@MainActor
final class StreamHub: ObservableObject {
    let store = StreamStore()
    @Published var stack: [VRoute] = []
    @Published var sheet: SheetContent?
    @Published var prompt: PromptContent?
    @Published var play: PlayRequest? {
        didSet { CoverService.shared.playerOpen = play != nil }
    }
    @Published var toast: String?
    private var toastToken = 0
    @Published var showFolderPicker = false
    @Published var showCoverPicker = false
    @Published var revision = 0
    var coverTarget: VideoFolder?

    func push(_ route: VRoute) {
        withAnimation(.easeOut(duration: 0.28)) { stack.append(route) }
    }

    func pop() {
        guard !stack.isEmpty else { return }
        withAnimation(.easeOut(duration: 0.28)) { _ = stack.removeLast() }
    }

    func refresh() {
        revision += 1
        Task { await store.reload() }
    }

    func showToast(_ text: String, seconds: Double = 3) {
        toast = text
        toastToken += 1
        let token = toastToken
        guard seconds > 0 else { return }
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            if let self, self.toastToken == token { self.toast = nil }
        }
    }

    func showError(_ text: String) {
        sheet = SheetContent(title: "Couldn't do that", message: text, actions: [])
    }

    // MARK: Playing

    func resume(_ item: ContinueItem) {
        guard let folder = item.folderURL else { return }
        let episodes = VideoFS.episodes(under: folder)
        guard !episodes.isEmpty else { return }
        let index = episodes.firstIndex { $0.key == item.episode.key } ?? 0
        play = PlayRequest(episodes: episodes, index: index)
    }

    func playHero(_ hero: HeroState) {
        guard let key = hero.episodeKey else { playFirst(in: hero.folder); return }
        let episodes = VideoFS.episodes(under: hero.folder)
        guard !episodes.isEmpty else { return }
        play = PlayRequest(episodes: episodes, index: episodes.firstIndex { $0.key == key } ?? 0)
    }

    func playFirst(in folder: URL) {
        let episodes = VideoFS.episodes(under: folder)
        guard !episodes.isEmpty else { return }
        let watch = WatchStore.shared
        let index = episodes.firstIndex { !watch.isWatched($0) } ?? 0
        play = PlayRequest(episodes: episodes, index: index)
    }

    // MARK: Making and changing folders

    private func askName(title: String, message: String, confirm: String, initial: String, run: @escaping (String) throws -> Void) {
        prompt = PromptContent(title: title, message: message, confirm: confirm, text: initial) { [weak self] text in
            do {
                try run(text)
                self?.refresh()
            } catch {
                self?.showError(error.localizedDescription)
            }
        }
    }

    func newCategory() {
        askName(title: "New category", message: "Pick any name, for example Anime, Movies or Series.", confirm: "Create", initial: "") { text in
            _ = try VideoFS.createFolder(named: text, in: VideoFS.root)
        }
    }

    func newSeries(in category: URL) {
        askName(title: "New folder", message: "Usually the name of the show or movie.", confirm: "Create", initial: "") { text in
            _ = try VideoFS.createFolder(named: text, in: category)
        }
    }

    func rename(_ folder: VideoFolder) {
        askName(title: "Rename", message: "The folder is renamed in Files too.", confirm: "Rename", initial: folder.name) { [weak self] text in
            try VideoFS.rename(folder.url, to: text)
            self?.forget(folder.url)
        }
    }

    /// Looks for the cover again (inside the file first, then the internet), even if it was looked for before.
    func getCover(_ folder: VideoFolder) {
        showToast("Getting the cover for \(folder.name)…", seconds: 0)
        let category = folder.url.deletingLastPathComponent().lastPathComponent
        Task {
            CoverService.clearMarker(folder.url)
            let outcome = await CoverService.find(folder: folder.url, category: category)
            switch outcome {
            case .saved: showToast("Got the cover for \(folder.name)")
            case .notFound: showToast("Couldn't find a cover for \(folder.name). You can add your own.", seconds: 4)
            case .offline: showToast("Couldn't reach the internet. Try again when you're online.", seconds: 4)
            }
            refresh()
        }
    }

    func changeCover(_ folder: VideoFolder) {
        coverTarget = folder
        showCoverPicker = true
    }

    func confirmDelete(_ folder: VideoFolder) {
        sheet = SheetContent(
            title: "Delete \"\(folder.name)\"?",
            message: "This removes the folder and everything inside it from your phone.",
            actions: [SheetAction(title: "Delete folder and videos", destructive: true, run: { [weak self] in
                VideoFS.delete(folder.url)
                self?.forget(folder.url)
                self?.refresh()
            })])
    }

    /// Drops pages of a folder that was renamed or deleted.
    private func forget(_ url: URL) {
        stack.removeAll { $0.url.path.hasPrefix(url.path) }
    }

    func folderMenu(_ folder: VideoFolder, isCategory: Bool) {
        var actions: [SheetAction] = [SheetAction(title: "Rename", icon: .edit, run: { [weak self] in self?.rename(folder) })]
        if !isCategory {
            actions.append(SheetAction(title: "Get cover", icon: .refresh, run: { [weak self] in self?.getCover(folder) }))
        }
        actions.append(SheetAction(title: isCategory ? "Change cover" : "Add custom cover", icon: .photo, run: { [weak self] in self?.changeCover(folder) }))
        if folder.coverStamp != nil {
            actions.append(SheetAction(title: "Remove cover", icon: .close, run: { [weak self] in
                VideoFS.removeCover(for: folder.url)
                if !isCategory { CoverService.markNoCover(folder.url) }
                self?.refresh()
            }))
        }
        actions.append(SheetAction(title: "Open in Files", icon: .folder, run: { VideoFS.openInFiles(folder.url) }))
        actions.append(SheetAction(title: "Delete", destructive: true, icon: .trash, run: { [weak self] in self?.confirmDelete(folder) }))
        sheet = SheetContent(
            title: folder.name, message: isCategory ? "Category" : "Series", actions: actions,
            art: SheetArt(name: folder.name, coverURL: folder.coverURL, stamp: folder.coverStamp))
    }
}

// MARK: - Entry point

struct VideosHomeView: View {
    @StateObject private var hub = StreamHub()
    @ObservedObject private var importCenter = VideoImportCenter.shared
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @State private var pickedCover: PhotosPickerItem?

    var body: some View {
        ZStack {
            VTheme.bg.ignoresSafeArea()
            StreamHomeScreen(store: hub.store, close: { dismiss() })
            ForEach(Array(hub.stack.enumerated()), id: \.offset) { entry in
                routeView(entry.element)
                    .transition(.move(edge: .trailing))
                    .zIndex(Double(entry.offset + 1))
            }
            if !hub.stack.isEmpty { edgeSwipe.zIndex(100) }
            overlays.zIndex(200)
        }
        .environmentObject(hub)
        .preferredColorScheme(.dark)
        .task { await hub.store.reload() }
        .onChange(of: scenePhase) { phase in
            if phase == .active { hub.refresh() }
        }
        .onChange(of: importCenter.movedCount) { _ in hub.refresh() }
        // A folder shared from the Files app, or picked with the import button.
        .sheet(item: $importCenter.pending) { pending in
            MoveFolderSheet(pending: pending)
        }
        .fileImporter(isPresented: $hub.showFolderPicker, allowedContentTypes: [.folder], allowsMultipleSelection: true) { result in
            if case .success(let urls) = result, !urls.isEmpty { VideoImportCenter.shared.receivePicked(urls) }
        }
        .photosPicker(isPresented: $hub.showCoverPicker, selection: $pickedCover, matching: .images)
        .onChange(of: pickedCover) { item in
            guard let item, let target = hub.coverTarget else { return }
            Task {
                if let data = try? await item.loadTransferable(type: Data.self), let image = UIImage(data: data) {
                    VideoFS.setCover(image, for: target.url)
                    hub.refresh()
                }
                pickedCover = nil
            }
        }
        .fullScreenCover(item: $hub.play, onDismiss: { hub.refresh() }) { request in
            VideoPlayerScreen(episodes: request.episodes, startIndex: request.index)
        }
    }

    @ViewBuilder private func routeView(_ route: VRoute) -> some View {
        switch route {
        case .category(let url, let name): CategoryScreen(url: url, name: name)
        case .series(let url, let name): SeriesScreen(folder: url, name: name)
        }
    }

    private var edgeSwipe: some View {
        Color.clear
            .frame(width: 22)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 20).onEnded { drag in
                if drag.translation.width > 60 { hub.pop() }
            })
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }

    private var overlays: some View {
        ZStack {
            if let content = hub.sheet {
                Color.black.opacity(0.6).ignoresSafeArea().onTapGesture { hub.sheet = nil }.transition(.opacity)
                VSheetCard(content: content, close: { hub.sheet = nil })
                    .frame(maxHeight: .infinity, alignment: .bottom)
                    .transition(.move(edge: .bottom))
            }
            if let toast = hub.toast {
                Text(toast)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.white)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 18).padding(.vertical, 12)
                    .background(VTheme.raised, in: Capsule())
                    .overlay(Capsule().stroke(Color.white.opacity(0.1)))
                    .padding(.horizontal, 24)
                    .frame(maxHeight: .infinity, alignment: .bottom)
                    .padding(.bottom, 44)
                    .allowsHitTesting(false)
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
            }
            if let content = hub.prompt {
                Color.black.opacity(0.6).ignoresSafeArea().onTapGesture { hub.prompt = nil }.transition(.opacity)
                VPromptCard(content: content, close: { hub.prompt = nil })
                    .frame(maxHeight: .infinity, alignment: .top)
                    .padding(.top, 110)
                    .transition(.opacity.combined(with: .scale(scale: 0.96)))
            }
        }
        .animation(.easeOut(duration: 0.22), value: hub.sheet?.id)
        .animation(.easeOut(duration: 0.2), value: hub.prompt?.id)
        .animation(.easeOut(duration: 0.2), value: hub.toast)
    }
}

// MARK: - Pieces used on every page

struct BarButton: View {
    let kind: PIcon.Kind
    var filled = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            PIcon(kind: kind, size: 20, color: filled ? .black : .white)
                .frame(width: 40, height: 40)
                .background(filled ? VTheme.accent : Color.black.opacity(0.45), in: Circle())
        }
        .buttonStyle(PlainPress())
    }
}

struct PosterCard: View {
    let folder: VideoFolder
    var caption: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            Color.clear
                .aspectRatio(2.0 / 3.0, contentMode: .fit)
                .overlay { FolderArt(name: folder.name, coverURL: folder.coverURL, stamp: folder.coverStamp) }
                .overlay(alignment: .bottomLeading) {
                    if folder.coverStamp == nil {
                        Text(folder.name)
                            .font(VTheme.serif(16))
                            .foregroundStyle(.white)
                            .lineLimit(4)
                            .multilineTextAlignment(.leading)
                            .padding(10)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            Text(folder.name)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.white)
                .lineLimit(2)
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
            if let caption {
                Text(caption).font(.system(size: 12)).foregroundStyle(VTheme.dim)
            }
        }
    }
}

/// A rounded top edge only, so the sheet can sit flush against the bottom of the screen.
private struct TopRounded: Shape {
    var radius: CGFloat
    func path(in rect: CGRect) -> Path {
        Path(UIBezierPath(roundedRect: rect, byRoundingCorners: [.topLeft, .topRight], cornerRadii: CGSize(width: radius, height: radius)).cgPath)
    }
}

struct VSheetCard: View {
    let content: SheetContent
    let close: () -> Void
    @State private var drag: CGFloat = 0

    private var normal: [SheetAction] { content.actions.filter { !$0.destructive } }
    private var risky: [SheetAction] { content.actions.filter { $0.destructive } }

    var body: some View {
        VStack(spacing: 0) {
            Capsule().fill(Color.white.opacity(0.22)).frame(width: 38, height: 5).padding(.top, 9).padding(.bottom, 14)
            header
            VStack(spacing: 10) {
                if !normal.isEmpty { group(normal) }
                if !risky.isEmpty { group(risky) }
                Button(action: close) {
                    Text(content.actions.isEmpty ? "OK" : "Close")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(Color.white.opacity(0.75))
                        .frame(maxWidth: .infinity)
                        .frame(height: 52)
                        .background(Color.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                        .contentShape(Rectangle())
                }
                .buttonStyle(PlainPress())
            }
            .padding(.horizontal, 14)
            .padding(.top, 14)
            .padding(.bottom, 10)
        }
        .frame(maxWidth: .infinity)
        .background(
            TopRounded(radius: 28).fill(VTheme.surface).ignoresSafeArea(edges: .bottom)
        )
        .overlay(
            TopRounded(radius: 28).stroke(Color.white.opacity(0.09), lineWidth: 1).ignoresSafeArea(edges: .bottom)
        )
        .offset(y: max(drag, 0))
        .gesture(
            DragGesture(minimumDistance: 8)
                .onChanged { drag = $0.translation.height }
                .onEnded { value in
                    if value.translation.height > 90 || value.predictedEndTranslation.height > 220 { close() }
                    withAnimation(.easeOut(duration: 0.2)) { drag = 0 }
                }
        )
    }

    private var header: some View {
        HStack(spacing: 14) {
            if let art = content.art {
                FolderArt(name: art.name, coverURL: art.coverURL, stamp: art.stamp)
                    .frame(width: 58, height: 58)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(Color.white.opacity(0.1)))
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(content.title).font(VTheme.serif(21)).foregroundStyle(.white).lineLimit(2).multilineTextAlignment(.leading)
                if !content.message.isEmpty {
                    Text(content.message).font(.system(size: 14)).foregroundStyle(VTheme.dim)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 20)
    }

    private func group(_ list: [SheetAction]) -> some View {
        VStack(spacing: 0) {
            ForEach(Array(list.enumerated()), id: \.element.id) { index, action in
                if index > 0 { Rectangle().fill(Color.white.opacity(0.07)).frame(height: 1).padding(.leading, action.icon == nil ? 18 : 54) }
                Button {
                    close()
                    DispatchQueue.main.async { action.run() }
                } label: {
                    HStack(spacing: 14) {
                        if let icon = action.icon {
                            PIcon(kind: icon, size: 22, color: action.destructive ? VTheme.danger : Color.white.opacity(0.85))
                                .frame(width: 24)
                        }
                        Text(action.title)
                            .font(.system(size: 17, weight: .medium))
                            .foregroundStyle(action.destructive ? VTheme.danger : Color.white)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 18)
                    .frame(height: 54)
                    .contentShape(Rectangle())
                }
                .buttonStyle(PlainPress())
            }
        }
        .background(VTheme.raised, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
    }
}

struct VPromptCard: View {
    let content: PromptContent
    let close: () -> Void
    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(content.title).font(VTheme.serif(22)).foregroundStyle(.white)
            if !content.message.isEmpty {
                Text(content.message).font(.system(size: 14)).foregroundStyle(VTheme.dim)
            }
            TextField("", text: $text, prompt: Text("Name").foregroundColor(Color.white.opacity(0.35)))
                .font(.system(size: 17))
                .foregroundStyle(.white)
                .focused($focused)
                .submitLabel(.done)
                .onSubmit { go() }
                .textInputAutocapitalization(.words)
                .padding(.horizontal, 14).padding(.vertical, 13)
                .background(VTheme.raised, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            HStack(spacing: 10) {
                Button(action: close) {
                    Text("Cancel").font(.system(size: 16, weight: .semibold)).foregroundStyle(.white)
                        .frame(maxWidth: .infinity).padding(.vertical, 13)
                        .background(VTheme.raised, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
                .buttonStyle(PlainPress())
                Button(action: go) {
                    Text(content.confirm).font(.system(size: 16, weight: .bold)).foregroundStyle(.black)
                        .frame(maxWidth: .infinity).padding(.vertical, 13)
                        .background(VTheme.accent, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
                .buttonStyle(PlainPress())
            }
        }
        .padding(20)
        .background(VTheme.surface, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).stroke(Color.white.opacity(0.08)))
        .padding(.horizontal, 22)
        .onAppear {
            text = content.text
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { focused = true }
        }
    }

    private func go() {
        let typed = text
        close()
        content.run(typed)
    }
}

// MARK: - Home

/// The small picture next to an episode: a moment from it, or a gradient until that picture exists.
private struct EpisodeThumb: View {
    let episode: Episode
    let version: Int
    @State private var image: UIImage?

    var body: some View {
        ZStack {
            VTheme.gradient(for: episode.title)
            if let image {
                Image(uiImage: image).resizable().scaledToFill().transition(.opacity)
                Color.black.opacity(0.22)
            }
        }
        .task(id: "\(episode.key)#\(version)") {
            guard image == nil else { return }
            let key = FrameStore.thumbKey(episode.key)
            let loaded = await Task.detached(priority: .utility) { FrameStore.load(key: key) }.value
            if let loaded { withAnimation(.easeOut(duration: 0.25)) { image = loaded } }
        }
    }
}

/// The banner picture: the show's cover, or (from episode 2 on) a picture taken from the episode you are on.
private struct HeroArt: View {
    let hero: HeroState
    let version: Int
    @State private var frame: UIImage?

    var body: some View {
        ZStack {
            FolderArt(name: hero.name, coverURL: VideoFS.coverURL(for: hero.folder), stamp: hero.coverStamp)
            if let frame {
                Image(uiImage: frame).resizable().scaledToFill().transition(.opacity)
            }
        }
        .task(id: "\(hero.episodeKey ?? "")#\(hero.number)#\(version)") {
            guard hero.number > 1, let key = hero.episodeKey else { frame = nil; return }
            let loaded = await Task.detached(priority: .utility) { FrameStore.load(key: key) }.value
            withAnimation(.easeOut(duration: 0.3)) { frame = loaded }
        }
    }
}

struct StreamHomeScreen: View {
    @EnvironmentObject private var hub: StreamHub
    @ObservedObject var store: StreamStore
    let close: () -> Void

    private let squareColumns = [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)]

    var body: some View {
        ZStack(alignment: .top) {
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 30) {
                    heroSection
                    if !store.continueItems.isEmpty { continueRail }
                    ForEach(store.shelves) { shelf in rail(shelf) }
                    if !store.shelves.isEmpty { categoryGrid }
                    if store.loaded && store.shelves.isEmpty { emptyState }
                }
                .padding(.bottom, 70)
            }
            .ignoresSafeArea(edges: .top)

            topBar
        }
    }

    private var topBar: some View {
        HStack(spacing: 10) {
            Spacer()
            BarButton(kind: .tray) { hub.showFolderPicker = true }
            BarButton(kind: .folder) { VideoFS.openInFiles(VideoFS.root) }
            BarButton(kind: .plus) { hub.newCategory() }
            BarButton(kind: .close, action: close)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(
            LinearGradient(colors: [Color.black.opacity(0.85), Color.black.opacity(0)], startPoint: .top, endPoint: .bottom)
                .ignoresSafeArea(edges: .top)
        )
    }

    // MARK: Featured banner

    @ViewBuilder private var heroSection: some View {
        if let info = store.hero {
            Color.clear
                .aspectRatio(0.82, contentMode: .fit)
                .overlay { HeroArt(hero: info, version: store.frameVersion) }
                .overlay {
                    LinearGradient(
                        stops: [
                            .init(color: Color.black.opacity(0.25), location: 0),
                            .init(color: Color.clear, location: 0.3),
                            .init(color: VTheme.bg.opacity(0.85), location: 0.78),
                            .init(color: VTheme.bg, location: 1),
                        ],
                        startPoint: .top, endPoint: .bottom)
                }
                .overlay(alignment: .bottomLeading) { heroText(info) }
                .clipped()
        } else {
            Color.clear.frame(height: 70)
        }
    }

    private func heroText(_ info: HeroState) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(info.name)
                .font(VTheme.serif(40))
                .foregroundStyle(.white)
                .lineLimit(3)
                .minimumScaleFactor(0.7)
                .shadow(color: .black.opacity(0.5), radius: 8, y: 2)
            if !info.line.isEmpty {
                Text(info.line).font(.system(size: 14, weight: .medium)).foregroundStyle(Color.white.opacity(0.78)).lineLimit(1)
            }
            HStack(spacing: 10) {
                Button {
                    hub.playHero(info)
                } label: {
                    HStack(spacing: 8) {
                        PIcon(kind: .play, size: 20, color: .black)
                        Text(info.label).font(.system(size: 17, weight: .bold))
                    }
                    .foregroundStyle(.black)
                    .padding(.horizontal, 26).padding(.vertical, 12)
                    .background(Color.white, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                .buttonStyle(PlainPress())
                Button {
                    hub.push(.series(info.folder, info.name))
                } label: {
                    HStack(spacing: 8) {
                        PIcon(kind: .info, size: 20)
                        Text("Details").font(.system(size: 17, weight: .semibold))
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 22).padding(.vertical, 12)
                    .background(Color.white.opacity(0.2), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                .buttonStyle(PlainPress())
            }
            .padding(.top, 4)
        }
        .padding(.horizontal, 18)
        .padding(.bottom, 8)
    }

    // MARK: Rows

    private func sectionTitle(_ text: String) -> some View {
        Text(text).font(VTheme.serif(22)).foregroundStyle(.white)
    }

    private var continueRail: some View {
        VStack(alignment: .leading, spacing: 12) {
            sectionTitle("Continue watching").padding(.horizontal, 18)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 12) {
                    ForEach(store.continueItems) { item in
                        continueCard(item)
                            .onTapGesture { hub.resume(item) }
                    }
                }
                .padding(.horizontal, 18)
            }
        }
    }

    private func continueCard(_ item: ContinueItem) -> some View {
        let folderName = item.folderURL?.lastPathComponent ?? ""
        return VStack(alignment: .leading, spacing: 8) {
            Color.clear
                .frame(width: 244, height: 137)
                .overlay {
                    if let url = item.folderURL {
                        FolderArt(name: folderName, coverURL: VideoFS.coverURL(for: url), stamp: item.stamp)
                    } else {
                        VTheme.gradient(for: item.episode.title)
                    }
                }
                .overlay { Color.black.opacity(0.28) }
                .overlay {
                    Circle().fill(Color.black.opacity(0.5)).frame(width: 46, height: 46)
                        .overlay(Circle().stroke(Color.white.opacity(0.85), lineWidth: 1.5))
                        .overlay(PIcon(kind: .play, size: 20).offset(x: 1))
                }
                .overlay(alignment: .bottom) {
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Rectangle().fill(Color.white.opacity(0.25))
                            Rectangle().fill(VTheme.accent).frame(width: geo.size.width * item.entry.fraction)
                        }
                    }
                    .frame(height: 4)
                }
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            Text(folderName).font(.system(size: 14, weight: .bold)).foregroundStyle(.white).lineLimit(1)
            Text(item.episode.title).font(.system(size: 12)).foregroundStyle(VTheme.dim).lineLimit(1)
        }
        .frame(width: 244, alignment: .leading)
    }

    private func rail(_ shelf: Shelf) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 4) {
                sectionTitle(shelf.category.name)
                PIcon(kind: .chevronRight, size: 18, color: VTheme.accent)
                Spacer()
            }
            .padding(.horizontal, 18)
            .contentShape(Rectangle())
            .onTapGesture { hub.push(.category(shelf.category.url, shelf.category.name)) }
            .onLongPressGesture(minimumDuration: 0.4) {
                Haptics.light()
                hub.folderMenu(shelf.category, isCategory: true)
            }

            if shelf.series.isEmpty {
                Button { hub.newSeries(in: shelf.category.url) } label: {
                    HStack(spacing: 10) {
                        PIcon(kind: .plus, size: 18, color: VTheme.accent)
                        Text("Add a show or movie folder").font(.system(size: 15, weight: .semibold)).foregroundStyle(.white)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(16)
                    .background(VTheme.surface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                .buttonStyle(PlainPress())
                .padding(.horizontal, 18)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: 12) {
                        ForEach(shelf.series) { folder in
                            PosterCard(folder: folder)
                                .frame(width: 126)
                                .onTapGesture { hub.push(.series(folder.url, folder.name)) }
                                .onLongPressGesture(minimumDuration: 0.4) {
                                    Haptics.light()
                                    hub.folderMenu(folder, isCategory: false)
                                }
                        }
                    }
                    .padding(.horizontal, 18)
                }
            }
        }
    }

    private var categoryGrid: some View {
        VStack(alignment: .leading, spacing: 12) {
            sectionTitle("Categories").padding(.horizontal, 18)
            LazyVGrid(columns: squareColumns, spacing: 12) {
                ForEach(store.shelves) { shelf in
                    categoryTile(shelf.category)
                        .onTapGesture { hub.push(.category(shelf.category.url, shelf.category.name)) }
                        .onLongPressGesture(minimumDuration: 0.4) {
                            Haptics.light()
                            hub.folderMenu(shelf.category, isCategory: true)
                        }
                }
            }
            .padding(.horizontal, 18)
        }
    }

    private func categoryTile(_ folder: VideoFolder) -> some View {
        Color.clear
            .aspectRatio(1, contentMode: .fit)
            .overlay { FolderArt(name: folder.name, coverURL: folder.coverURL, stamp: folder.coverStamp) }
            .overlay { LinearGradient(colors: [.clear, Color.black.opacity(0.8)], startPoint: .center, endPoint: .bottom) }
            .overlay(alignment: .bottomLeading) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(folder.name).font(VTheme.serif(21)).lineLimit(2).multilineTextAlignment(.leading)
                    Text(folder.count == 1 ? "1 title" : "\(folder.count) titles")
                        .font(.system(size: 13, weight: .medium)).foregroundStyle(Color.white.opacity(0.75))
                }
                .foregroundStyle(.white)
                .padding(14)
            }
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private var emptyState: some View {
        VStack(spacing: 14) {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(VTheme.accent)
                .frame(width: 64, height: 64)
                .overlay(PIcon(kind: .play, size: 30, color: .black).offset(x: 2))
            Text("Nothing to watch yet").font(VTheme.serif(26)).foregroundStyle(.white)
            Text("Make a category like Anime or Movies, then put folders of videos in it. You can also drop them into Files, under On My iPhone > Multitool > Videos.")
                .font(.system(size: 15)).foregroundStyle(VTheme.dim).multilineTextAlignment(.center)
            Button { hub.newCategory() } label: {
                Text("New category").font(.system(size: 17, weight: .bold)).foregroundStyle(.black)
                    .padding(.horizontal, 26).padding(.vertical, 13)
                    .background(Color.white, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
            .buttonStyle(PlainPress())
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 30)
        .padding(.top, 40)
    }
}

// MARK: - A category

struct CategoryScreen: View {
    let url: URL
    let name: String

    @EnvironmentObject private var hub: StreamHub
    @State private var folders: [VideoFolder] = []
    @State private var loose = 0
    @State private var loaded = false

    private let columns = [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)]

    var body: some View {
        ZStack(alignment: .top) {
            VTheme.bg.ignoresSafeArea()
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 18) {
                    Color.clear.frame(height: 62)
                    if loose > 0 { looseBanner }
                    if folders.isEmpty && loaded { empty } else { grid }
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 60)
            }
            topBar
        }
        .task(id: hub.revision) { await reload() }
    }

    private var topBar: some View {
        HStack(spacing: 10) {
            BarButton(kind: .back) { hub.pop() }
            Text(name).font(VTheme.serif(26)).foregroundStyle(.white).lineLimit(1)
            Spacer()
            BarButton(kind: .folder) { VideoFS.openInFiles(url) }
            BarButton(kind: .plus) { hub.newSeries(in: url) }
            BarButton(kind: .dots) { hub.folderMenu(VideoFS.folderInfo(url, countEpisodes: false), isCategory: true) }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(VTheme.bg.opacity(0.94).ignoresSafeArea(edges: .top))
    }

    private var grid: some View {
        LazyVGrid(columns: columns, alignment: .leading, spacing: 18) {
            ForEach(folders) { folder in
                PosterCard(folder: folder, caption: folder.count == 1 ? "1 episode" : "\(folder.count) episodes")
                    .onTapGesture { hub.push(.series(folder.url, folder.name)) }
                    .onLongPressGesture(minimumDuration: 0.4) {
                        Haptics.light()
                        hub.folderMenu(folder, isCategory: false)
                    }
            }
        }
    }

    private var looseBanner: some View {
        HStack(alignment: .top, spacing: 12) {
            PIcon(kind: .warning, size: 22, color: VTheme.accent)
            Text("\(loose) video file\(loose == 1 ? " is" : "s are") sitting directly in this category. Move them into a folder in Files and they will show up.")
                .font(.system(size: 14)).foregroundStyle(Color.white.opacity(0.85))
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(VTheme.surface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private var empty: some View {
        VStack(spacing: 12) {
            Text("No folders yet").font(VTheme.serif(24)).foregroundStyle(.white)
            Text("Tap + to add a folder for a show or a movie, or drop folders into this category in Files.")
                .font(.system(size: 15)).foregroundStyle(VTheme.dim).multilineTextAlignment(.center)
            Button { hub.newSeries(in: url) } label: {
                Text("New folder").font(.system(size: 17, weight: .bold)).foregroundStyle(.black)
                    .padding(.horizontal, 26).padding(.vertical, 13)
                    .background(Color.white, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
            .buttonStyle(PlainPress())
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 70)
        .padding(.horizontal, 20)
    }

    private func reload() async {
        let url = url
        let result: ([VideoFolder], Int) = await Task.detached(priority: .userInitiated) {
            (VideoFS.subfolders(of: url).map { VideoFS.folderInfo($0, countEpisodes: true) }, VideoFS.looseVideos(in: url))
        }.value
        folders = result.0
        loose = result.1
        loaded = true
    }
}

// MARK: - A show: banner, play button, episodes

struct SeriesScreen: View {
    let folder: URL
    let name: String

    @EnvironmentObject private var hub: StreamHub
    @ObservedObject private var watch = WatchStore.shared
    @State private var episodes: [Episode] = []
    @State private var loaded = false
    @State private var stamp: Date?
    @State private var thumbVersion = 0

    var body: some View {
        ZStack(alignment: .top) {
            VTheme.bg.ignoresSafeArea()
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 0) {
                    banner
                    list
                }
            }
            .ignoresSafeArea(edges: .top)
            topBar
        }
        .task(id: hub.revision) {
            await reload()
            await makeThumbs()
        }
    }

    /// Makes the small picture for each episode that doesn't have one yet, two at a time, in the background.
    private func makeThumbs() async {
        let todo = episodes.filter {
            let key = FrameStore.thumbKey($0.key)
            return !FrameStore.exists(key: key) && !FrameStore.failedBefore(key: key)
        }
        var next = 0
        while next < todo.count {
            if Task.isCancelled { return }
            while CoverService.shared.playerOpen {
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                if Task.isCancelled { return }
            }
            let pair = Array(todo[next..<min(next + 2, todo.count)])
            next += pair.count
            await withTaskGroup(of: Void.self) { group in
                for episode in pair {
                    let url = episode.url
                    let key = FrameStore.thumbKey(episode.key)
                    group.addTask(priority: .utility) {
                        if !FrameStore.makeThumb(episodeURL: url, key: key) { FrameStore.markFailed(key: key) }
                    }
                }
            }
            thumbVersion += 1
        }
    }

    private var topBar: some View {
        HStack(spacing: 10) {
            BarButton(kind: .back) { hub.pop() }
            Spacer()
            BarButton(kind: .folder) { VideoFS.openInFiles(folder) }
            BarButton(kind: .dots) { more() }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
    }

    private var target: (index: Int, label: String) {
        if let partial = episodes.firstIndex(where: { watch.resumeSeconds(for: $0) > 0 }) { return (partial, "Resume") }
        if let fresh = episodes.firstIndex(where: { !watch.isWatched($0) }) {
            return (fresh, episodes.contains(where: { watch.isWatched($0) }) ? "Continue" : "Play")
        }
        return (0, "Watch again")
    }

    private var watchedCount: Int { episodes.filter { watch.isWatched($0) }.count }

    private var banner: some View {
        Color.clear
            .frame(height: 430)
            .overlay { FolderArt(name: name, coverURL: VideoFS.coverURL(for: folder), stamp: stamp) }
            .overlay {
                LinearGradient(
                    stops: [
                        .init(color: Color.black.opacity(0.35), location: 0),
                        .init(color: Color.clear, location: 0.3),
                        .init(color: VTheme.bg.opacity(0.9), location: 0.8),
                        .init(color: VTheme.bg, location: 1),
                    ],
                    startPoint: .top, endPoint: .bottom)
            }
            .overlay(alignment: .bottomLeading) { bannerText }
            .clipped()
    }

    private var bannerText: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(name)
                .font(VTheme.serif(38))
                .foregroundStyle(.white)
                .lineLimit(3)
                .minimumScaleFactor(0.7)
                .shadow(color: .black.opacity(0.5), radius: 8, y: 2)
            Text(episodes.isEmpty ? "No episodes" : "\(episodes.count) episode\(episodes.count == 1 ? "" : "s")  ·  \(watchedCount) watched")
                .font(.system(size: 14, weight: .medium)).foregroundStyle(Color.white.opacity(0.75))
            if !episodes.isEmpty {
                let go = target
                Button { play(go.index) } label: {
                    HStack(spacing: 10) {
                        PIcon(kind: .play, size: 22, color: .black)
                        Text(go.label).font(.system(size: 18, weight: .bold))
                    }
                    .foregroundStyle(.black)
                    .frame(maxWidth: .infinity).padding(.vertical, 14)
                    .background(Color.white, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                .buttonStyle(PlainPress())
                Text(episodes[go.index].title).font(.system(size: 13)).foregroundStyle(VTheme.dim).lineLimit(1)
            }
        }
        .padding(.horizontal, 18)
        .padding(.bottom, 8)
    }

    @ViewBuilder private var list: some View {
        if episodes.isEmpty && loaded {
            VStack(spacing: 12) {
                Text("No videos here yet").font(VTheme.serif(22)).foregroundStyle(.white)
                Text("Copy the episodes into this folder with the Files app. Folders inside it are fine.")
                    .font(.system(size: 14)).foregroundStyle(VTheme.dim).multilineTextAlignment(.center)
                Button { VideoFS.openInFiles(folder) } label: {
                    Text("Open in Files").font(.system(size: 16, weight: .bold)).foregroundStyle(.black)
                        .padding(.horizontal, 24).padding(.vertical, 12)
                        .background(Color.white, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                .buttonStyle(PlainPress())
            }
            .padding(.horizontal, 30).padding(.vertical, 40)
            .frame(maxWidth: .infinity)
        } else {
            VStack(alignment: .leading, spacing: 6) {
                Text("Episodes").font(VTheme.serif(22)).foregroundStyle(.white).padding(.bottom, 6)
                ForEach(Array(episodes.enumerated()), id: \.element.id) { index, episode in
                    row(index: index, episode: episode)
                        .onTapGesture { play(index) }
                        .onLongPressGesture(minimumDuration: 0.4) {
                            Haptics.light()
                            episodeMenu(episode)
                        }
                }
            }
            .padding(.horizontal, 18)
            .padding(.bottom, 60)
        }
    }

    private func row(index: Int, episode: Episode) -> some View {
        let entry = watch.entry(for: episode)
        let watched = entry?.watched ?? false
        let fraction = watched ? 1 : (entry?.fraction ?? 0)
        return HStack(spacing: 14) {
            Text("\(index + 1)")
                .font(VTheme.serif(20, .bold))
                .foregroundStyle(Color.white.opacity(0.4))
                .frame(width: 28)
            Color.clear
                .frame(width: 124, height: 70)
                .overlay { EpisodeThumb(episode: episode, version: thumbVersion) }
                .overlay { PIcon(kind: .play, size: 22, color: Color.white.opacity(0.9)).offset(x: 1) }
                .overlay(alignment: .bottom) {
                    if fraction > 0 {
                        GeometryReader { geo in
                            ZStack(alignment: .leading) {
                                Rectangle().fill(Color.black.opacity(0.55))
                                Rectangle().fill(VTheme.accent).frame(width: geo.size.width * fraction)
                            }
                        }
                        .frame(height: 3)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            VStack(alignment: .leading, spacing: 4) {
                Text(episode.title)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(watched ? Color.white.opacity(0.45) : Color.white)
                    .lineLimit(2).multilineTextAlignment(.leading)
                Text("\(episode.ext)  ·  \(ByteCountFormatter.string(fromByteCount: episode.size, countStyle: .file))")
                    .font(.system(size: 12)).foregroundStyle(Color.white.opacity(0.45))
            }
            Spacer(minLength: 6)
            if watched { PIcon(kind: .check, size: 20, color: VTheme.accent) }
        }
        .padding(.vertical, 6)
        .contentShape(Rectangle())
    }

    private func more() {
        let all = episodes
        hub.sheet = SheetContent(title: name, message: "", actions: [
            SheetAction(title: "Mark all as watched", icon: .check, run: { WatchStore.shared.setWatched(true, for: all) }),
            SheetAction(title: "Mark all as unwatched", icon: .close, run: { WatchStore.shared.setWatched(false, for: all) }),
            SheetAction(title: "Open in Files", icon: .folder, run: { VideoFS.openInFiles(folder) }),
        ])
    }

    private func episodeMenu(_ episode: Episode) {
        let watched = watch.isWatched(episode)
        hub.sheet = SheetContent(title: episode.title, message: "", actions: [
            SheetAction(title: watched ? "Mark as unwatched" : "Mark as watched", icon: watched ? .close : .check, run: { WatchStore.shared.setWatched(!watched, for: [episode]) }),
        ])
    }

    private func play(_ index: Int) {
        guard episodes.indices.contains(index) else { return }
        hub.play = PlayRequest(episodes: episodes, index: index)
    }

    private func reload() async {
        let folder = folder
        let found = await Task.detached(priority: .userInitiated) { VideoFS.episodes(under: folder) }.value
        episodes = found
        stamp = coverStamp(of: folder)
        loaded = true
    }
}
