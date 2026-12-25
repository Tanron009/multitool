import Combine
import SwiftUI
import WebKit

// The Browser tool's shared state: open tabs, the search engine, starred sites, and the "download this torrent?" flow.
// The web pages themselves are drawn by Apple's WebKit (WKWebView); everything around them is ours.

enum SearchEngine: String, CaseIterable, Identifiable {
    case duckduckgo, google

    var id: String { rawValue }
    var name: String { self == .duckduckgo ? "DuckDuckGo" : "Google" }

    func searchURL(for query: String) -> URL? {
        var components = URLComponents(string: self == .duckduckgo ? "https://duckduckgo.com/" : "https://www.google.com/search")
        components?.queryItems = [URLQueryItem(name: "q", value: query)]
        return components?.url
    }
}

enum BrowserURL {
    /// What was typed in the address bar: a full address, something that looks like a website, or a search.
    static func resolve(_ raw: String, engine: SearchEngine) -> URL? {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        let lower = text.lowercased()
        if lower.hasPrefix("http://") || lower.hasPrefix("https://") || lower.hasPrefix("magnet:") { return URL(string: text) }
        if !text.contains(" "), looksLikeHost(text), let url = URL(string: "https://" + text) { return url }
        return engine.searchURL(for: text)
    }

    private static func looksLikeHost(_ text: String) -> Bool {
        let hostPart = text.split(separator: "/").first.map(String.init) ?? text
        let withoutPort = hostPart.split(separator: ":").first.map(String.init) ?? hostPart
        let labels = withoutPort.split(separator: ".")
        guard labels.count >= 2, let last = labels.last, last.count >= 2 else { return false }
        let isDomain = last.allSatisfy { $0.isLetter }
        let isIPv4 = labels.count == 4 && labels.allSatisfy { $0.allSatisfy { $0.isNumber } }
        return isDomain || isIPv4
    }

    /// The part of an address shown in the bar when it is not being edited.
    static func display(_ url: URL?) -> String {
        guard let url else { return "" }
        var host = url.host ?? url.absoluteString
        if host.hasPrefix("www.") { host.removeFirst(4) }
        return host
    }
}

// MARK: - Starred sites

struct StarredSite: Codable, Identifiable, Hashable {
    var id = UUID()
    var title: String
    var url: String
}

/// Starred sites live in Application Support/browser-stars.json. Nothing resets them: if the file can't be read, it is
/// copied aside and left alone instead of being overwritten.
@MainActor
final class StarStore: ObservableObject {
    static let shared = StarStore()

    @Published private(set) var sites: [StarredSite] = []
    private var safeToSave = true

    private static var fileURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("browser-stars.json")
    }

    private init() {
        let url = Self.fileURL
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        do {
            sites = try JSONDecoder().decode([StarredSite].self, from: Data(contentsOf: url))
        } catch {
            safeToSave = false
            try? FileManager.default.copyItem(at: url, to: url.appendingPathExtension("unreadable"))
        }
    }

    private func save() {
        guard safeToSave else { return }
        let url = Self.fileURL
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(sites) { try? data.write(to: url, options: .atomic) }
    }

    static func key(_ url: URL) -> String {
        var host = (url.host ?? "").lowercased()
        if host.hasPrefix("www.") { host.removeFirst(4) }
        var path = url.path
        while path.hasSuffix("/") { path.removeLast() }
        return host + path + (url.query.map { "?" + $0 } ?? "")
    }

    func contains(_ url: URL?) -> Bool {
        guard let url else { return false }
        let key = Self.key(url)
        return sites.contains { site in URL(string: site.url).map { Self.key($0) == key } ?? false }
    }

    func toggle(title: String, url: URL) {
        let key = Self.key(url)
        if let index = sites.firstIndex(where: { site in URL(string: site.url).map { Self.key($0) == key } ?? false }) {
            sites.remove(at: index)
        } else {
            let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
            sites.append(StarredSite(title: name.isEmpty ? BrowserURL.display(url) : name, url: url.absoluteString))
        }
        save()
    }

    func remove(_ site: StarredSite) {
        sites.removeAll { $0.id == site.id }
        save()
    }

    func remove(atOffsets offsets: IndexSet) {
        sites.remove(atOffsets: offsets)
        save()
    }
}

// MARK: - Model

struct BrowserToast: Identifiable {
    let id = UUID()
    let text: String
    /// Shown as an "Allow" button when something was blocked, so a wrong guess is one tap to undo.
    let allow: (() -> Void)?
}

struct TorrentPrompt: Identifiable {
    let id = UUID()
    let name: String
    let file: URL?
    let magnet: String?
}

@MainActor
final class BrowserModel: ObservableObject {
    static let shared = BrowserModel()

    @Published private(set) var tabs: [BrowserTab] = []
    @Published var currentID: UUID?
    @Published var toast: BrowserToast?
    @Published var torrentPrompt: TorrentPrompt?
    @Published var trackedTorrentID: String?
    @Published var bannerVisible = false
    @Published var searchEngine: SearchEngine {
        didSet { UserDefaults.standard.set(searchEngine.rawValue, forKey: "browser.searchEngine") }
    }

    private var cancellables = Set<AnyCancellable>()
    private var toastTask: Task<Void, Never>?

    private init() {
        searchEngine = SearchEngine(rawValue: UserDefaults.standard.string(forKey: "browser.searchEngine") ?? "") ?? .duckduckgo
        // Whenever the ad filters finish loading, give them to every open tab.
        AdBlocker.shared.$ruleLists
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self else { return }
                for tab in self.tabs { tab.refreshBlocking(host: tab.webView.url?.host) }
            }
            .store(in: &cancellables)
    }

    var currentTab: BrowserTab? { tabs.first { $0.id == currentID } ?? tabs.last }

    func ensureTab() {
        if tabs.isEmpty { newTab() }
    }

    @discardableResult
    func newTab(_ url: URL? = nil) -> BrowserTab {
        currentTab?.takeSnapshot()
        let tab = BrowserTab(model: self)
        tabs.append(tab)
        currentID = tab.id
        if let url { tab.load(url) }
        return tab
    }

    func openTab(_ url: URL) { newTab(url) }

    func select(_ tab: BrowserTab) {
        if currentID != tab.id { currentTab?.takeSnapshot() }
        currentID = tab.id
    }

    func close(_ tab: BrowserTab) {
        guard let index = tabs.firstIndex(where: { $0.id == tab.id }) else { return }
        let wasCurrent = currentID == tab.id
        tab.shutDown()
        tabs.remove(at: index)
        if tabs.isEmpty {
            newTab()
        } else if wasCurrent {
            currentID = tabs[min(index, tabs.count - 1)].id
        }
    }

    /// Address bar: open an address or search for the text.
    func go(_ text: String) {
        guard let url = BrowserURL.resolve(text, engine: searchEngine) else { return }
        if url.scheme?.lowercased() == "magnet" { askMagnet(url); return }
        (currentTab ?? newTab()).load(url)
    }

    // MARK: Messages

    func showToast(_ text: String, allow: (() -> Void)? = nil) {
        toastTask?.cancel()
        withAnimation(.easeOut(duration: 0.2)) { toast = BrowserToast(text: text, allow: allow) }
        let seconds: UInt64 = allow == nil ? 3_500_000_000 : 6_000_000_000
        toastTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: seconds)
            guard !Task.isCancelled else { return }
            withAnimation(.easeIn(duration: 0.2)) { self?.toast = nil }
        }
    }

    func dismissToast() {
        toastTask?.cancel()
        withAnimation(.easeIn(duration: 0.2)) { toast = nil }
    }

    // MARK: Torrents

    /// A downloaded .torrent file: ask before adding it. Anything that isn't a torrent is thrown away.
    func askTorrent(file: URL) {
        let first = (try? FileHandle(forReadingFrom: file))?.readData(ofLength: 1)
        guard first == Data([0x64]) else {   // a .torrent file is a bencoded dictionary, which starts with "d"
            try? FileManager.default.removeItem(at: file.deletingLastPathComponent())
            showToast("That file isn't a torrent.")
            return
        }
        let name = file.deletingPathExtension().lastPathComponent
        torrentPrompt = TorrentPrompt(name: name.isEmpty ? "this torrent" : name, file: file, magnet: nil)
    }

    func askMagnet(_ url: URL) {
        let name = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "dn" }?.value
        torrentPrompt = TorrentPrompt(name: (name?.isEmpty == false ? name : nil) ?? "a magnet link", file: nil, magnet: url.absoluteString)
    }

    func confirmTorrent(_ prompt: TorrentPrompt) {
        let store = TorrentStore.shared
        store.message = nil
        if let file = prompt.file {
            store.addTorrentFile(file)
            try? FileManager.default.removeItem(at: file.deletingLastPathComponent())
        } else if let magnet = prompt.magnet {
            _ = store.addMagnet(magnet)
        }
        if let problem = store.message {
            store.message = nil
            showToast(problem)
            return
        }
        trackedTorrentID = store.lastAddedID
        withAnimation(.spring(response: 0.4, dampingFraction: 0.85)) { bannerVisible = true }
    }

    func declineTorrent(_ prompt: TorrentPrompt) {
        if let file = prompt.file { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
    }
}
