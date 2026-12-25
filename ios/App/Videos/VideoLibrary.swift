import SwiftUI
import UIKit
import UniformTypeIdentifiers

// The Videos tool keeps everything as plain folders, so the Files app and this app always agree:
//
//   Files > On My iPhone > Multitool > Videos / <Category> / <Folder> / episodes (any depth)
//
// A category only holds folders. A folder holds episodes, and any folders inside it are flattened, so an anime
// stored as Anime/Show/Season 1/01.mkv shows its episodes straight away after opening "Show".
// A cover is a hidden file (.cover.jpg) inside its folder, so it follows the folder if it is moved or renamed.

// MARK: - Folders on disk

struct VideoFolder: Identifiable {
    let url: URL
    /// Folders for a category, episodes for a folder.
    let count: Int
    let coverStamp: Date?

    var id: String { url.path }
    var name: String { url.lastPathComponent }
    var coverURL: URL { VideoFS.coverURL(for: url) }
}

struct Episode: Identifiable, Hashable {
    let url: URL
    let size: Int64
    /// Path from the Videos folder, for example "Anime/Show/01.mkv". Used to find the episode again for "Continue watching".
    let relativePath: String

    var id: String { url.path }
    /// Survives renaming or moving a folder, so watch progress is not lost.
    var key: String { "\(url.lastPathComponent)|\(size)" }
    var ext: String { url.pathExtension.uppercased() }

    var title: String {
        let base = url.deletingPathExtension().lastPathComponent
        if !base.contains(" ") && (base.contains(".") || base.contains("_")) {
            return base.replacingOccurrences(of: ".", with: " ").replacingOccurrences(of: "_", with: " ")
        }
        return base
    }
}

enum VideoFS {
    static var root: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("Videos", isDirectory: true)
    }

    /// Where an episode sits inside Videos ("Anime/Show/ep.mkv"). iOS can write the same folder as /var/... or
    /// /private/var/..., so both spellings are tried; a plain prefix check used to miss one of them.
    static func relativePath(of url: URL) -> String {
        let bases = [root.path, root.resolvingSymlinksInPath().path, "/private" + root.path]
        let fulls = [url.path, url.resolvingSymlinksInPath().path]
        for base in bases {
            for full in fulls where full.hasPrefix(base + "/") { return String(full.dropFirst(base.count + 1)) }
        }
        return normalizedRelative(url.path)
    }

    /// Older saved entries may hold a full path. Keep only the part after the Videos folder.
    static func normalizedRelative(_ path: String) -> String {
        guard path.hasPrefix("/") else { return path }
        let marker = "/Documents/Videos/"
        if let range = path.range(of: marker) { return String(path[range.upperBound...]) }
        return path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    }

    static func ensureRoot() {
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    static let videoExtensions: Set<String> = [
        "mkv", "mp4", "m4v", "mov", "avi", "wmv", "flv", "f4v", "webm", "ts", "m2ts", "mts", "mpg", "mpeg", "mpe", "vob",
        "3gp", "3g2", "ogv", "ogm", "divx", "xvid", "asf", "rm", "rmvb", "mxf", "dv", "m2v", "wtv", "amv", "mk3d", "iso",
    ]

    static let subtitleExtensions: Set<String> = ["srt", "ass", "ssa", "vtt", "sub", "smi", "sbv", "idx", "sup", "ttml", "dfxp"]

    static func isVideo(_ url: URL) -> Bool {
        let ext = url.pathExtension.lowercased()
        if videoExtensions.contains(ext) { return true }
        if let type = UTType(filenameExtension: ext), type.conforms(to: .movie) { return true }
        return false
    }

    static func coverURL(for folder: URL) -> URL { folder.appendingPathComponent(".cover.jpg") }

    private static func compare(_ a: String, _ b: String) -> Bool {
        a.localizedStandardCompare(b) == .orderedAscending
    }

    /// Folders directly inside `url` (hidden ones are skipped).
    static func subfolders(of url: URL) -> [URL] {
        let items = (try? FileManager.default.contentsOfDirectory(
            at: url, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles, .skipsPackageDescendants])) ?? []
        return items
            .filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
            .sorted { compare($0.lastPathComponent, $1.lastPathComponent) }
    }

    /// Every video inside `folder`, at any depth, in natural order (Episode 2 before Episode 10).
    static func episodes(under folder: URL) -> [Episode] {
        guard let walker = FileManager.default.enumerator(
            at: folder, includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
            options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { return [] }
        var found: [Episode] = []
        for case let url as URL in walker {
            guard isVideo(url) else { continue }
            let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
            guard values?.isRegularFile == true else { continue }
            let relative = relativePath(of: url)
            found.append(Episode(url: url, size: Int64(values?.fileSize ?? 0), relativePath: relative))
        }
        return found.sorted { compare($0.relativePath, $1.relativePath) }
    }

    /// Video files lying directly in a category. They are not shown, because categories only hold folders.
    static func looseVideos(in category: URL) -> Int {
        let items = (try? FileManager.default.contentsOfDirectory(at: category, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []
        return items.filter { isVideo($0) }.count
    }

    /// Subtitle files next to a video that start with the same name (Show.01.mkv -> Show.01.en.srt).
    static func sidecarSubtitles(for video: URL) -> [URL] {
        let dir = video.deletingLastPathComponent()
        let base = video.deletingPathExtension().lastPathComponent.lowercased()
        let items = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []
        return items
            .filter { subtitleExtensions.contains($0.pathExtension.lowercased()) && $0.deletingPathExtension().lastPathComponent.lowercased().hasPrefix(base) }
            .sorted { compare($0.lastPathComponent, $1.lastPathComponent) }
    }

    static func folderInfo(_ url: URL, countEpisodes: Bool) -> VideoFolder {
        let count = countEpisodes ? episodes(under: url).count : subfolders(of: url).count
        let stamp = (try? FileManager.default.attributesOfItem(atPath: coverURL(for: url).path))?[.modificationDate] as? Date
        return VideoFolder(url: url, count: count, coverStamp: stamp)
    }

    // MARK: Changes

    enum NameError: LocalizedError {
        case empty, exists, failed(String)
        var errorDescription: String? {
            switch self {
            case .empty: return "Type a name first."
            case .exists: return "Something with that name is already there."
            case .failed(let why): return why
            }
        }
    }

    static func cleanName(_ text: String) -> String {
        var name = text.trimmingCharacters(in: .whitespacesAndNewlines)
        name = name.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
        while name.hasPrefix(".") { name.removeFirst() }
        return name
    }

    @discardableResult
    static func createFolder(named text: String, in parent: URL) throws -> URL {
        let name = cleanName(text)
        guard !name.isEmpty else { throw NameError.empty }
        let target = parent.appendingPathComponent(name, isDirectory: true)
        guard !FileManager.default.fileExists(atPath: target.path) else { throw NameError.exists }
        do { try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true) } catch { throw NameError.failed(error.localizedDescription) }
        return target
    }

    static func rename(_ folder: URL, to text: String) throws {
        let name = cleanName(text)
        guard !name.isEmpty else { throw NameError.empty }
        if name == folder.lastPathComponent { return }
        let target = folder.deletingLastPathComponent().appendingPathComponent(name, isDirectory: true)
        // A change of letter case only ("anime" -> "Anime") counts as the same place on this file system.
        if FileManager.default.fileExists(atPath: target.path), name.lowercased() != folder.lastPathComponent.lowercased() { throw NameError.exists }
        do { try FileManager.default.moveItem(at: folder, to: target) } catch { throw NameError.failed(error.localizedDescription) }
    }

    /// A category folder with this name (made if it is not there yet).
    static func categoryURL(named text: String) throws -> URL {
        let name = cleanName(text)
        guard !name.isEmpty else { throw NameError.empty }
        let url = root.appendingPathComponent(name, isDirectory: true)
        do { try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true) } catch { throw NameError.failed(error.localizedDescription) }
        return url
    }

    /// Same as `url`, or "name 2", "name 3" ... if something with that name is already there.
    static func uniqueURL(_ url: URL) -> URL {
        let fm = FileManager.default
        if !fm.fileExists(atPath: url.path) { return url }
        var number = 2
        while true {
            let candidate = url.deletingLastPathComponent().appendingPathComponent("\(url.lastPathComponent) \(number)", isDirectory: true)
            if !fm.fileExists(atPath: candidate.path) { return candidate }
            number += 1
        }
    }

    /// Moves a folder from anywhere the app was given access to into `destination`. If a plain move is not allowed
    /// (different storage, no rights on the parent folder), it copies and then deletes the original.
    /// Returns false when the copy worked but the original could not be fully removed.
    static func moveIn(_ source: URL, to destination: URL) throws -> Bool {
        let fm = FileManager.default
        var coordinationError: NSError?
        var outcome: Result<Bool, Error> = .success(true)
        NSFileCoordinator().coordinate(
            writingItemAt: source, options: .forMoving, writingItemAt: destination, options: .forReplacing,
            error: &coordinationError
        ) { from, to in
            do {
                try fm.moveItem(at: from, to: to)
            } catch {
                do {
                    try fm.copyItem(at: from, to: to)
                    do {
                        try fm.removeItem(at: from)
                    } catch {
                        // The folder itself may be locked: empty it instead.
                        let items = (try? fm.contentsOfDirectory(at: from, includingPropertiesForKeys: nil)) ?? []
                        for item in items { try? fm.removeItem(at: item) }
                        let left = (try? fm.contentsOfDirectory(atPath: from.path)) ?? []
                        outcome = .success(left.isEmpty)
                    }
                } catch {
                    outcome = .failure(error)
                }
            }
        }
        if let coordinationError { throw coordinationError }
        return try outcome.get()
    }

    static func delete(_ folder: URL) {
        try? FileManager.default.removeItem(at: folder)
    }

    static func setCover(_ image: UIImage, for folder: URL) {
        let longSide: CGFloat = 900
        let scale = min(1, longSide / max(image.size.width, image.size.height))
        let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        let resized = UIGraphicsImageRenderer(size: size, format: format).image { _ in image.draw(in: CGRect(origin: .zero, size: size)) }
        if let data = resized.jpegData(compressionQuality: 0.85) { try? data.write(to: coverURL(for: folder), options: .atomic) }
    }

    static func removeCover(for folder: URL) {
        try? FileManager.default.removeItem(at: coverURL(for: folder))
    }

    /// Opens this folder in the Files app (the same link the Torrents tool uses).
    static func openInFiles(_ folder: URL) {
        guard let link = URL(string: "shareddocuments://" + folder.path) else { return }
        UIApplication.shared.open(link) { opened in
            if !opened, let root = URL(string: "shareddocuments://") { UIApplication.shared.open(root) }
        }
    }
}

// MARK: - Watch progress

struct WatchEntry: Codable {
    var seconds: Double
    var duration: Double
    var watched: Bool
    var path: String
    var updated: Date

    var fraction: Double { duration > 0 ? min(1, max(0, seconds / duration)) : 0 }
}

/// Where each episode was left, and which ones are finished. Kept in Application Support, keyed by file name + size.
@MainActor
final class WatchStore: ObservableObject {
    static let shared = WatchStore()
    @Published private(set) var entries: [String: WatchEntry] = [:]

    private var saveTask: Task<Void, Never>?
    private static var fileURL: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("video-watch.json")
    }

    private init() {
        if let data = try? Data(contentsOf: Self.fileURL), let decoded = try? JSONDecoder().decode([String: WatchEntry].self, from: data) {
            entries = decoded.mapValues { entry in
                var fixed = entry
                fixed.path = VideoFS.normalizedRelative(entry.path)
                return fixed
            }
        }
    }

    func entry(for episode: Episode) -> WatchEntry? { entries[episode.key] }
    func isWatched(_ episode: Episode) -> Bool { entries[episode.key]?.watched ?? false }

    func resumeSeconds(for episode: Episode) -> Double {
        guard let entry = entries[episode.key], !entry.watched, entry.seconds > 5 else { return 0 }
        return entry.seconds
    }

    /// Called while playing. Past 92% of the episode counts as watched.
    func record(_ episode: Episode, seconds: Double, duration: Double, finished: Bool = false) {
        guard duration > 0 else { return }
        var entry = entries[episode.key] ?? WatchEntry(seconds: 0, duration: duration, watched: false, path: episode.relativePath, updated: Date())
        entry.duration = duration
        entry.path = episode.relativePath
        entry.updated = Date()
        if finished || seconds / duration >= 0.92 {
            entry.watched = true
            entry.seconds = 0
        } else {
            entry.watched = false
            entry.seconds = seconds
        }
        entries[episode.key] = entry
        scheduleSave()
    }

    func setWatched(_ watched: Bool, for episodes: [Episode]) {
        for episode in episodes {
            var entry = entries[episode.key] ?? WatchEntry(seconds: 0, duration: 0, watched: false, path: episode.relativePath, updated: Date())
            entry.watched = watched
            entry.seconds = 0
            entry.path = episode.relativePath
            entry.updated = Date()
            entries[episode.key] = entry
        }
        scheduleSave()
    }

    /// Episodes that were started and not finished, most recent first, only if the file is still there.
    func continueWatching(limit: Int = 12) -> [(episode: Episode, entry: WatchEntry)] {
        let candidates = entries.values
            .filter { !$0.watched && $0.seconds > 5 && $0.path.split(separator: "/").count >= 3 }
            .sorted { $0.updated > $1.updated }
        var result: [(Episode, WatchEntry)] = []
        for entry in candidates {
            let url = VideoFS.root.appendingPathComponent(entry.path)
            guard FileManager.default.fileExists(atPath: url.path) else { continue }
            let size = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? Int64 ?? 0
            result.append((Episode(url: url, size: size, relativePath: entry.path), entry))
            if result.count >= limit { break }
        }
        return result
    }

    private func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task { [snapshot = entries] in
            try? await Task.sleep(nanoseconds: 600_000_000)
            if Task.isCancelled { return }
            if let data = try? JSONEncoder().encode(snapshot) { try? data.write(to: Self.fileURL, options: .atomic) }
        }
    }
}

/// The folder (category/folder) an episode belongs to, from its path inside Videos.
func videoFolderURL(forRelativePath path: String) -> URL? {
    let parts = path.split(separator: "/").map(String.init)
    guard parts.count >= 3 else { return nil }
    return VideoFS.root.appendingPathComponent(parts[0], isDirectory: true).appendingPathComponent(parts[1], isDirectory: true)
}

// MARK: - Cover images

/// Loads a folder's cover from disk. `stamp` changes when the cover is replaced, which reloads it.
struct CoverImage: View {
    let url: URL
    let stamp: Date?
    @State private var image: UIImage?

    var body: some View {
        ZStack {
            if let image {
                Image(uiImage: image).resizable().scaledToFill().transition(.opacity)
            }
        }
        .task(id: stamp) {
            guard stamp != nil else { image = nil; return }
            let loaded = await Task.detached(priority: .utility) { UIImage(contentsOfFile: url.path) }.value
            withAnimation(.easeOut(duration: 0.25)) { image = loaded }
        }
    }
}
