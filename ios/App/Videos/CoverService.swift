import CryptoKit
import SwiftUI
import UIKit

// Covers for shows. Looked for once, in this order: a picture stored inside the video file, then the internet
// (AniList for anime, TVMaze for series, iTunes for movies) using the folder name. A found cover is saved as
// the folder's .cover.jpg and never fetched again unless you ask ("Get cover"). A folder where nothing was found
// gets a hidden .cover.none file so it isn't searched on every launch.

enum CoverOutcome { case saved, notFound, offline }

@MainActor
final class CoverService {
    static let shared = CoverService()

    /// True while a video is playing, so background work doesn't compete with it.
    var playerOpen = false

    private struct Pending { let folder: URL; let category: String }
    private var attempted = Set<String>()
    private var queue: [Pending] = []
    private var worker: Task<Void, Never>?
    private var onSaved: (() -> Void)?

    /// Looks for covers of every show that has none yet. Safe to call often.
    func scan(_ shelves: [Shelf], onSaved: @escaping () -> Void) {
        self.onSaved = onSaved
        for shelf in shelves {
            for series in shelf.series where series.coverStamp == nil {
                let path = series.url.path
                if attempted.contains(path) || FileManager.default.fileExists(atPath: CoverService.markerURL(series.url).path) { continue }
                attempted.insert(path)
                queue.append(Pending(folder: series.url, category: shelf.category.name))
            }
        }
        startWorker()
    }

    private func startWorker() {
        guard worker == nil, !queue.isEmpty else { return }
        worker = Task { [weak self] in
            while true {
                guard let service = self, !service.queue.isEmpty else { break }
                let next = service.queue.removeFirst()
                let outcome = await CoverService.find(folder: next.folder, category: next.category)
                if outcome == .saved { service.onSaved?() }
            }
            self?.worker = nil
        }
    }

    // MARK: Markers

    nonisolated static func markerURL(_ folder: URL) -> URL { folder.appendingPathComponent(".cover.none") }

    nonisolated static func markNoCover(_ folder: URL) {
        FileManager.default.createFile(atPath: markerURL(folder).path, contents: Data())
    }

    nonisolated static func clearMarker(_ folder: URL) {
        try? FileManager.default.removeItem(at: markerURL(folder))
    }

    // MARK: Finding a cover

    nonisolated static func find(folder: URL, category: String) async -> CoverOutcome {
        // 1. A picture stored in the video file itself.
        let embedded: UIImage? = await Task.detached(priority: .utility) { embeddedCover(in: folder) }.value
        if let embedded {
            VideoFS.setCover(embedded, for: folder)
            clearMarker(folder)
            return .saved
        }

        // 2. The internet, using the folder's name (and the first episode's name if that finds nothing).
        let titles: [String] = await Task.detached(priority: .utility) { searchTitles(for: folder) }.value
        guard !titles.isEmpty else { return .notFound }

        let lower = category.lowercased()
        var order: [Provider] = [.anilist, .tvmaze, .itunes]
        if lower.contains("movie") || lower.contains("film") { order = [.itunes, .anilist, .tvmaze] }
        else if lower.contains("series") || lower.contains("show") || lower == "tv" { order = [.tvmaze, .anilist, .itunes] }

        var failed = false
        for provider in order {
            for title in titles {
                do {
                    if let link = try await lookup(provider, title: title), let image = try await download(link) {
                        VideoFS.setCover(image, for: folder)
                        clearMarker(folder)
                        return .saved
                    }
                } catch {
                    failed = true
                }
            }
        }
        if failed { return .offline }
        markNoCover(folder)
        return .notFound
    }

    nonisolated private static func embeddedCover(in folder: URL) -> UIImage? {
        guard let first = VideoFS.episodes(under: folder).first, let source = ByteSource(url: first.url) else { return nil }
        let data: Data?
        switch first.url.pathExtension.lowercased() {
        case "mkv", "mk3d", "webm": data = MKVDemuxer.embeddedCover(source)
        case "mp4", "m4v", "mov": data = MP4Demuxer.embeddedCover(source)
        default: data = nil
        }
        guard let data, let image = UIImage(data: data), min(image.size.width, image.size.height) >= 150 else { return nil }
        return image
    }

    nonisolated private static func searchTitles(for folder: URL) -> [String] {
        var titles: [String] = []
        let fromFolder = cleanTitle(folder.lastPathComponent)
        if !fromFolder.isEmpty { titles.append(fromFolder) }
        if let first = VideoFS.episodes(under: folder).first {
            let fromFile = cleanTitle(first.url.deletingPathExtension().lastPathComponent)
            if !fromFile.isEmpty, !titles.contains(where: { $0.lowercased() == fromFile.lowercased() }) { titles.append(fromFile) }
        }
        return titles
    }

    // MARK: Cleaning names

    /// "[Group] Show Name (2024) S02 1080p - 05.mkv" -> "Show Name"
    nonisolated static func cleanTitle(_ raw: String) -> String {
        var s = raw
        let patterns: [(String, String)] = [
            (#"\[[^\]]*\]"#, " "), (#"\([^)]*\)"#, " "), (#"\{[^}]*\}"#, " "),
            (#"(?i)\s[-–]\s*\d{1,3}(v\d)?\b.*$"#, " "),
            (#"(?i)\bs\d{1,2}\s?e\d{1,3}\b.*$"#, " "),
            (#"(?i)\bepisode\s*\d+.*$"#, " "),
            (#"(?i)\b(2160p|1080p|720p|480p|x264|x265|h264|h265|hevc|av1|10bit|10-bit|bdrip|bluray|blu-ray|bd|web-dl|webrip|aac|flac|opus|dual audio|multi sub|batch|complete)\b"#, " "),
            (#"(?i)\b(season\s*\d+|\d+(st|nd|rd|th)\s+season|final season|s\d{1,2})\b"#, " "),
        ]
        s = s.replacingOccurrences(of: ".", with: " ").replacingOccurrences(of: "_", with: " ")
        for (pattern, replacement) in patterns {
            s = s.replacingOccurrences(of: pattern, with: replacement, options: .regularExpression)
        }
        s = s.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
        return s.trimmingCharacters(in: CharacterSet(charactersIn: " -–"))
    }

    nonisolated private static func tokens(_ text: String) -> Set<String> {
        let plain = text.lowercased().folding(options: .diacriticInsensitive, locale: nil)
        return Set(plain.components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty })
    }

    /// 1 = every word of the shorter title is in the other one.
    nonisolated private static func similarity(_ a: String, _ b: String) -> Double {
        let x = tokens(a), y = tokens(b)
        guard !x.isEmpty, !y.isEmpty else { return 0 }
        return Double(x.intersection(y).count) / Double(min(x.count, y.count))
    }

    nonisolated private static func matches(_ wanted: String, _ candidates: [String]) -> Bool {
        candidates.contains { similarity(wanted, $0) >= 0.6 }
    }

    // MARK: Websites

    private enum Provider { case anilist, tvmaze, itunes }

    nonisolated private static func fetch(_ request: URLRequest) async throws -> Any? {
        var request = request
        request.timeoutInterval = 10
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        if http.statusCode == 404 { return nil }
        guard http.statusCode == 200 else { throw URLError(.badServerResponse) }
        return try JSONSerialization.jsonObject(with: data)
    }

    /// The link to a cover picture, or nil when the site has nothing close to this title.
    nonisolated private static func lookup(_ provider: Provider, title: String) async throws -> String? {
        switch provider {
        case .anilist:
            var request = URLRequest(url: URL(string: "https://graphql.anilist.co")!)
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.setValue("application/json", forHTTPHeaderField: "Accept")
            let query = "query ($search: String) { Media(search: $search, type: ANIME) { title { romaji english native } synonyms coverImage { extraLarge large } } }"
            request.httpBody = try JSONSerialization.data(withJSONObject: ["query": query, "variables": ["search": title]])
            guard let root = try await fetch(request) as? [String: Any],
                  let data = root["data"] as? [String: Any],
                  let media = data["Media"] as? [String: Any] else { return nil }
            var names: [String] = []
            if let t = media["title"] as? [String: Any] {
                for key in ["romaji", "english", "native"] { if let v = t[key] as? String { names.append(v) } }
            }
            names += (media["synonyms"] as? [String]) ?? []
            guard matches(title, names) else { return nil }
            let cover = media["coverImage"] as? [String: Any]
            return (cover?["extraLarge"] as? String) ?? (cover?["large"] as? String)

        case .tvmaze:
            var components = URLComponents(string: "https://api.tvmaze.com/search/shows")!
            components.queryItems = [URLQueryItem(name: "q", value: title)]
            guard let list = try await fetch(URLRequest(url: components.url!)) as? [[String: Any]] else { return nil }
            for entry in list.prefix(5) {
                guard let show = entry["show"] as? [String: Any], let name = show["name"] as? String, matches(title, [name]),
                      let image = show["image"] as? [String: Any] else { continue }
                if let link = (image["original"] as? String) ?? (image["medium"] as? String) { return link }
            }
            return nil

        case .itunes:
            var components = URLComponents(string: "https://itunes.apple.com/search")!
            components.queryItems = [
                URLQueryItem(name: "term", value: title), URLQueryItem(name: "media", value: "movie"),
                URLQueryItem(name: "entity", value: "movie"), URLQueryItem(name: "limit", value: "5"),
            ]
            guard let root = try await fetch(URLRequest(url: components.url!)) as? [String: Any],
                  let results = root["results"] as? [[String: Any]] else { return nil }
            for entry in results {
                guard let name = entry["trackName"] as? String, matches(title, [name]), let small = entry["artworkUrl100"] as? String else { continue }
                return small.replacingOccurrences(of: "100x100bb", with: "600x900bb")
            }
            return nil
        }
    }

    nonisolated private static func download(_ link: String) async throws -> UIImage? {
        guard let url = URL(string: link) else { return nil }
        var request = URLRequest(url: url)
        request.timeoutInterval = 15
        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200, let image = UIImage(data: data),
              min(image.size.width, image.size.height) >= 150 else { return nil }
        return image
    }
}

// MARK: - Banner pictures

/// The pictures for the home banner (a good moment from the episode you are on). Made once per episode.
enum FrameStore {
    private static var folder: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("hero-frames", isDirectory: true)
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        return base
    }

    private static func file(for key: String, ext: String = "jpg") -> URL {
        let digest = SHA256.hash(data: Data(key.utf8))
        let name = digest.prefix(12).map { String(format: "%02x", $0) }.joined()
        return folder.appendingPathComponent(name + "." + ext)
    }

    static func thumbKey(_ episodeKey: String) -> String { "thumb|" + episodeKey }

    /// True when making a picture for this key already failed once, so it isn't tried on every visit.
    static func failedBefore(key: String) -> Bool { FileManager.default.fileExists(atPath: file(for: key, ext: "none").path) }

    static func markFailed(key: String) {
        FileManager.default.createFile(atPath: file(for: key, ext: "none").path, contents: Data())
    }

    /// The small picture shown next to an episode: a picture stored in the file if there is one,
    /// otherwise a good-looking moment from the episode.
    static func makeThumb(episodeURL: URL, key: String) -> Bool {
        var data: Data?
        if let source = ByteSource(url: episodeURL) {
            let raw: Data?
            switch episodeURL.pathExtension.lowercased() {
            case "mkv", "mk3d", "webm": raw = MKVDemuxer.embeddedCover(source)
            case "mp4", "m4v", "mov": raw = MP4Demuxer.embeddedCover(source)
            default: raw = nil
            }
            if let raw, let image = UIImage(data: raw), min(image.size.width, image.size.height) >= 100 {
                data = shrunk(image, longSide: 640).jpegData(compressionQuality: 0.8)
            }
        }
        if data == nil {
            data = StillFrames.bestFrameJPEG(of: episodeURL, cropRatio: 16.0 / 9.0, samples: 3, maxHeight: 360, quality: 0.8)
        }
        guard let data else { return false }
        do {
            try data.write(to: file(for: key), options: .atomic)
            return true
        } catch {
            return false
        }
    }

    private static func shrunk(_ image: UIImage, longSide: CGFloat) -> UIImage {
        let longest = max(image.size.width, image.size.height)
        guard longest > longSide else { return image }
        let scale = longSide / longest
        let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: size, format: format).image { _ in image.draw(in: CGRect(origin: .zero, size: size)) }
    }

    static func exists(key: String) -> Bool { FileManager.default.fileExists(atPath: file(for: key).path) }

    static func load(key: String) -> UIImage? { UIImage(contentsOfFile: file(for: key).path) }

    /// Decodes a few moments of the episode and keeps the best one. Takes about a second.
    static func make(episodeURL: URL, key: String) -> Bool {
        guard let data = StillFrames.bestFrameJPEG(of: episodeURL) else { return false }
        do {
            try data.write(to: file(for: key), options: .atomic)
            return true
        } catch {
            return false
        }
    }
}
