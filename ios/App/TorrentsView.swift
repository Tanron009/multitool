import SwiftUI
import UIKit
import UniformTypeIdentifiers

// The Torrents screen: pick a .torrent file (or paste a magnet link) and it downloads to the Files app:
// On My iPhone > Multitool > Torrents. The engine itself is libtorrent, wrapped in Torrent/TorrentCore.cpp.
//
// iOS stops an app's network a few seconds after it leaves the screen, so a torrent only moves while this app is open.
// While anything is downloading the screen is kept awake so it does not lock mid-download.

extension RSTorrentItem: Identifiable {
    public var id: String { torrentID }
}

@MainActor
final class TorrentStore: ObservableObject {
    static let shared = TorrentStore()

    @Published private(set) var items: [RSTorrentItem] = []
    @Published var showScreen = false
    @Published var message: String?
    /// The id of the torrent that was added last (the Browser tool shows its progress).
    @Published var lastAddedID: String?

    private let engine = RSTorrentEngine.shared
    private var timer: Timer?
    private var backgroundTask: UIBackgroundTaskIdentifier = .invalid

    static var downloadsURL: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("Torrents", isDirectory: true)
    }

    private static var stateURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("torrent-state", isDirectory: true)
    }

    var totalDownRate: Int { items.filter { !$0.paused && !$0.finished }.reduce(0) { $0 + Int($1.downRate) } }

    /// At launch: only wake the engine if an unfinished torrent was left behind, so a launch without torrents costs nothing.
    func startIfUnfinishedTorrentsSaved() {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: Self.stateURL.path)) ?? []
        let ids = Set(names.compactMap { $0.split(separator: ".").first.map(String.init) })
        let unfinished = ids.contains { id in
            names.contains { $0.hasPrefix(id + ".") && !$0.hasSuffix(".done") && !$0.hasSuffix(".tmp") } && !names.contains(id + ".done")
        }
        if unfinished { startEngine() }
    }

    func startEngine() {
        guard !engine.isRunning else { return }
        let fm = FileManager.default
        try? fm.createDirectory(at: Self.downloadsURL, withIntermediateDirectories: true)
        try? fm.createDirectory(at: Self.stateURL, withIntermediateDirectories: true)
        // Resume data does not need to be in iCloud/iTunes backups, and downloads are big.
        var state = Self.stateURL
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? state.setResourceValues(values)
        var downloads = Self.downloadsURL
        try? downloads.setResourceValues(values)

        engine.start(withSavePath: Self.downloadsURL.path, statePath: Self.stateURL.path)
        refresh()
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
    }

    func refresh() {
        guard engine.isRunning else { return }
        items = engine.items()
        let active = items.contains { !$0.paused && !$0.finished }
        if UIApplication.shared.isIdleTimerDisabled != active { UIApplication.shared.isIdleTimerDisabled = active }
    }

    // MARK: Adding

    func addTorrentFile(_ url: URL) {
        startEngine()
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        // Copy first: the picked file can disappear (and a file in Downloads may be tiny but still protected) once access ends.
        let copy = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".torrent")
        do {
            try FileManager.default.copyItem(at: url, to: copy)
        } catch {
            message = "Could not read that file."
            Haptics.warning()
            return
        }
        defer { try? FileManager.default.removeItem(at: copy) }
        do {
            lastAddedID = try engine.addTorrentFile(atPath: copy.path)
            Haptics.success()
        } catch {
            message = error.localizedDescription
            Haptics.warning()
        }
        refresh()
    }

    func addMagnet(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        startEngine()
        do {
            lastAddedID = try engine.addMagnet(trimmed)
            Haptics.success()
            refresh()
            return true
        } catch {
            message = error.localizedDescription
            Haptics.warning()
            return false
        }
    }

    /// A .torrent file or magnet link handed to the app from Files, Safari or another app.
    func handleOpen(_ url: URL) {
        if url.scheme?.lowercased() == "magnet" {
            _ = addMagnet(url.absoluteString)
        } else if url.isFileURL {
            addTorrentFile(url)
        } else {
            return
        }
        showScreen = true
    }

    // MARK: Controls

    func pause(_ item: RSTorrentItem) { engine.pauseTorrent(item.torrentID); refresh() }
    func resume(_ item: RSTorrentItem) { engine.resumeTorrent(item.torrentID); refresh() }
    func remove(_ item: RSTorrentItem, deleteFiles: Bool) { engine.removeTorrent(item.torrentID, deleteFiles: deleteFiles); refresh() }
    /// Takes a torrent off the list but keeps its files, so they can be moved somewhere else (the Videos tool does this).
    func release(torrentID: String) { engine.removeTorrent(torrentID, deleteFiles: false); refresh() }

    // MARK: App lifecycle

    func appWentToBackground() {
        guard engine.isRunning else { return }
        engine.saveState()
        // iOS gives a short grace period; downloading carries on during it, and the progress is already saved.
        guard backgroundTask == .invalid else { return }
        backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "torrent-save") { [weak self] in
            Task { @MainActor in self?.endBackgroundTask() }
        }
    }

    func appBecameActive() {
        endBackgroundTask()
        refresh()
    }

    private func endBackgroundTask() {
        guard backgroundTask != .invalid else { return }
        UIApplication.shared.endBackgroundTask(backgroundTask)
        backgroundTask = .invalid
    }
}

// MARK: - Screen

struct TorrentsView: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var store = TorrentStore.shared
    @State private var picking = false
    @State private var pastingMagnet = false
    @State private var confirmRemove: RSTorrentItem?
    @State private var addToVideos: RSTorrentItem?

    private static let torrentTypes: [UTType] = [UTType("org.bittorrent.torrent"), UTType(filenameExtension: "torrent"), UTType.data].compactMap { $0 }

    var body: some View {
        ZStack {
            Theme.background.ignoresSafeArea()
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    header
                    if store.items.isEmpty {
                        emptyState
                    } else {
                        ForEach(store.items) { item in
                            TorrentRow(item: item,
                                       onToggle: { item.paused ? store.resume(item) : store.pause(item) },
                                       onRemove: { confirmRemove = item },
                                       onAddToVideos: { addToVideos = item })
                        }
                        Text("Downloads only run while this app is open on screen. The screen stays awake while something is downloading.")
                            .font(.footnote)
                            .foregroundStyle(Theme.inkSoft)
                            .padding(.top, 4)
                    }
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 40)
            }
        }
        .fileImporter(isPresented: $picking, allowedContentTypes: Self.torrentTypes, allowsMultipleSelection: true) { result in
            if case .success(let urls) = result { urls.forEach { store.addTorrentFile($0) } }
        }
        .sheet(isPresented: $pastingMagnet) { MagnetSheet() }
        .sheet(item: $addToVideos) { item in TorrentToVideosSheet(item: item) }
        .confirmationDialog("Remove this torrent?", isPresented: Binding(get: { confirmRemove != nil }, set: { if !$0 { confirmRemove = nil } }), titleVisibility: .visible) {
            if let item = confirmRemove {
                Button("Remove from list, keep the files") { store.remove(item, deleteFiles: false) }
                Button("Remove and delete the files", role: .destructive) { store.remove(item, deleteFiles: true) }
            }
            Button("Cancel", role: .cancel) {}
        }
        .alert("Torrents", isPresented: Binding(get: { store.message != nil }, set: { if !$0 { store.message = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(store.message ?? "")
        }
        .onAppear { store.startEngine() }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Torrents").font(Theme.serif(40))
                    Text(store.totalDownRate > 0 ? "\(Fmt.speed(store.totalDownRate)) down" : "Pick a .torrent file to start")
                        .font(.subheadline).foregroundStyle(Theme.inkSoft)
                }
                Spacer()
                Button { dismiss() } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 16, weight: .bold))
                        .foregroundStyle(Theme.inkSoft)
                        .frame(width: 44, height: 44)
                        .background(Theme.card, in: Circle())
                        .shadow(color: .black.opacity(0.06), radius: 8, x: 0, y: 3)
                }
                .buttonStyle(PressableStyle())
                .accessibilityLabel("Close")
            }
            HStack(spacing: 10) {
                Button { picking = true } label: {
                    Label("Choose a .torrent file", systemImage: "doc.badge.plus")
                        .font(.system(size: 16, weight: .semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 15)
                        .foregroundStyle(.white)
                        .background(LinearGradient(colors: [Theme.accent, Theme.accent.opacity(0.85)], startPoint: .leading, endPoint: .trailing),
                                    in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                        .shadow(color: Theme.accent.opacity(0.35), radius: 10, x: 0, y: 6)
                }
                .buttonStyle(PressableStyle())
                Button { pastingMagnet = true } label: {
                    Image(systemName: "link")
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(Theme.accent)
                        .frame(width: 54, height: 50)
                        .background(Theme.card, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                        .shadow(color: .black.opacity(0.06), radius: 8, x: 0, y: 3)
                }
                .buttonStyle(PressableStyle())
                .accessibilityLabel("Paste a magnet link")
            }
        }
        .padding(.top, 12)
    }

    private var emptyState: some View {
        VStack(spacing: 10) {
            ZStack {
                Circle().fill(Theme.accent.opacity(0.12)).frame(width: 96, height: 96)
                Image(systemName: "arrow.down.circle").font(.system(size: 40, weight: .semibold)).foregroundStyle(Theme.accent)
            }
            Text("Nothing downloading").font(Theme.serif(21))
            Text("Choose a .torrent file and it starts right away. Finished files appear in the Files app under On My iPhone, Multitool, Torrents.")
                .font(.subheadline)
                .multilineTextAlignment(.center)
                .foregroundStyle(Theme.inkSoft)
                .padding(.horizontal, 12)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 48)
    }
}

// MARK: - One torrent

private struct TorrentRow: View {
    let item: RSTorrentItem
    let onToggle: () -> Void
    let onRemove: () -> Void
    let onAddToVideos: () -> Void

    private var running: Bool { !item.paused && !item.finished }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 10) {
                Text(item.name)
                    .font(Theme.serif(18))
                    .lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Button(action: onRemove) {
                    Image(systemName: "trash").font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.inkSoft).frame(width: 32, height: 32)
                }
                .buttonStyle(PressableStyle())
                .accessibilityLabel("Remove")
            }

            ProgressBar(value: item.hasMetadata ? item.progress : 0, finished: item.finished)

            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(statusLine).font(.subheadline.weight(.semibold)).foregroundStyle(item.finished ? Theme.sage : (item.errorText.isEmpty ? Theme.ink : .red))
                    Text(detailLine).font(.footnote).foregroundStyle(Theme.inkSoft)
                }
                Spacer()
                if item.finished {
                    Button(action: onAddToVideos) {
                        Label("Add to Videos", systemImage: "play.rectangle.on.rectangle").font(.system(size: 14, weight: .semibold))
                            .padding(.horizontal, 12).padding(.vertical, 8)
                            .foregroundStyle(Theme.accent)
                            .background(Theme.accent.opacity(0.14), in: Capsule())
                    }
                    .buttonStyle(PressableStyle())
                    Button { openInFiles() } label: {
                        Image(systemName: "folder").font(.system(size: 14, weight: .semibold))
                            .accessibilityLabel("Show in Files")
                            .padding(.horizontal, 12).padding(.vertical, 8)
                            .foregroundStyle(Theme.sage)
                            .background(Theme.sage.opacity(0.14), in: Capsule())
                    }
                    .buttonStyle(PressableStyle())
                } else {
                    Button(action: onToggle) {
                        Image(systemName: item.paused ? "play.fill" : "pause.fill")
                            .font(.system(size: 16, weight: .bold))
                            .foregroundStyle(Theme.ink)
                            .frame(width: 44, height: 44)
                            .background(Theme.saffron, in: Circle())
                    }
                    .buttonStyle(PressableStyle())
                    .accessibilityLabel(item.paused ? "Resume" : "Pause")
                }
            }
        }
        .padding(16)
        .cardStyle(radius: 22)
    }

    private var statusLine: String {
        if !item.errorText.isEmpty { return item.errorText }
        if item.finished { return "Done" }
        if running && item.hasMetadata && item.downRate > 0 { return "\(Int((item.progress * 100).rounded()))%  ·  \(Fmt.speed(Int(item.downRate)))" }
        if item.hasMetadata && !item.paused { return "\(Int((item.progress * 100).rounded()))%  ·  \(item.state)" }
        return item.state
    }

    private var detailLine: String {
        var parts: [String] = []
        if item.total > 0 { parts.append("\(Fmt.bytes(item.done)) of \(Fmt.bytes(item.total))") }
        if running { parts.append("\(item.peers) peer\(item.peers == 1 ? "" : "s")") }
        if running, item.hasMetadata, item.downRate > 0, item.total > item.done {
            parts.append("\(Fmt.duration(seconds: Double(item.total - item.done) / Double(item.downRate))) left")
        }
        return parts.joined(separator: "  ·  ")
    }

    private func openInFiles() {
        // The Files app opens a folder from a "shareddocuments://" link with its path.
        let path = TorrentStore.downloadsURL.path
        guard let folder = URL(string: "shareddocuments://" + path) else { return }
        UIApplication.shared.open(folder) { opened in
            if !opened, let root = URL(string: "shareddocuments://") { UIApplication.shared.open(root) }
        }
    }
}

private struct ProgressBar: View {
    let value: Double
    let finished: Bool

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Theme.inkSoft.opacity(0.18))
                Capsule()
                    .fill(finished ? AnyShapeStyle(Theme.sage) : AnyShapeStyle(LinearGradient(colors: [Theme.accent, Theme.accent.opacity(0.7)], startPoint: .leading, endPoint: .trailing)))
                    .frame(width: max(geo.size.width * CGFloat(min(max(value, 0), 1)), value > 0 ? 8 : 0))
                    .animation(.easeOut(duration: 0.4), value: value)
            }
        }
        .frame(height: 8)
    }
}

// MARK: - Magnet link sheet

private struct MagnetSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 14) {
                Text("Paste a magnet link").font(Theme.serif(24))
                TextField("magnet:?xt=urn:btih:…", text: $text, axis: .vertical)
                    .lineLimit(3...6)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .padding(14)
                    .background(Theme.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                HStack(spacing: 10) {
                    Button {
                        if let s = UIPasteboard.general.string { text = s }
                    } label: {
                        Label("Paste", systemImage: "doc.on.clipboard").font(.system(size: 15, weight: .semibold))
                            .padding(.horizontal, 14).padding(.vertical, 10)
                            .background(Theme.accent.opacity(0.12), in: Capsule())
                    }
                    Spacer()
                    Button {
                        if TorrentStore.shared.addMagnet(text) { dismiss() }
                    } label: {
                        Text("Start download").font(.system(size: 16, weight: .semibold)).foregroundStyle(.white)
                            .padding(.horizontal, 18).padding(.vertical, 12)
                            .background(Theme.accent, in: Capsule())
                    }
                    .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                Spacer()
            }
            .padding(20)
            .background(Theme.background.ignoresSafeArea())
            .toolbar { ToolbarItem(placement: .navigationBarTrailing) { Button("Cancel") { dismiss() } } }
        }
        .presentationDetents([.medium])
    }
}

// MARK: - Number formatting

enum Fmt {
    static func bytes(_ n: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: n, countStyle: .file)
    }

    static func speed(_ bytesPerSecond: Int) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(bytesPerSecond), countStyle: .file) + "/s"
    }

    static func duration(seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "?" }
        let s = Int(seconds)
        if s < 60 { return "\(max(s, 1)) s" }
        if s < 3600 { return "\(s / 60) min" }
        let h = s / 3600, m = (s % 3600) / 60
        if h >= 48 { return "\(h / 24) days" }
        return m == 0 ? "\(h) h" : "\(h) h \(m) min"
    }
}
