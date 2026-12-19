import UIKit
import SwiftUI
import UniformTypeIdentifiers

/// Entry point of the share extension. It hosts a SwiftUI view and does the whole job itself:
/// read what was shared (a link, text, or a video), send it to the backend, show the result.
/// It never tries to open the main app, and it does not use an App Group.
final class ShareViewController: UIViewController {
    override func viewDidLoad() {
        super.viewDidLoad()

        let model = ShareModel(context: extensionContext)
        let host = UIHostingController(rootView: ShareView(model: model))
        addChild(host)
        host.view.translatesAutoresizingMaskIntoConstraints = false
        host.view.backgroundColor = .clear
        view.addSubview(host.view)
        NSLayoutConstraint.activate([
            host.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            host.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            host.view.topAnchor.constraint(equalTo: view.topAnchor),
            host.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
        host.didMove(toParent: self)

        model.start()
    }
}

@MainActor
final class ShareModel: ObservableObject {
    enum Stage: Equatable {
        case reading
        case askCaption        // a video was shared: offer to add its caption or link
        case askLinkText       // a link was shared but gave no recipe: ask for the caption to be pasted
        case preparing         // shrinking the video
        case watching          // uploading, then the server watches and listens
        case writing           // link/text only: the server reads and writes the recipe
        case stillWorking      // the connection dropped or it is slow: the server keeps going
        case done(Recipe)
        case failed(String)

        /// Changes whenever the visible screen should transition.
        var key: String {
            switch self {
            case .reading: return "reading"
            case .askCaption: return "askCaption"
            case .askLinkText: return "askLinkText"
            case .preparing: return "preparing"
            case .watching: return "watching"
            case .writing: return "writing"
            case .stillWorking: return "stillWorking"
            case .done: return "done"
            case .failed: return "failed"
            }
        }
    }

    @Published var stage: Stage = .reading
    @Published var caption = ""
    /// Why the link alone didn't give a recipe (the backend's message), shown on the paste screen.
    @Published var linkNote = ""

    private let context: NSExtensionContext?
    private var movieURL: URL?
    private var sharedURL: String?

    init(context: NSExtensionContext?) {
        self.context = context
    }

    func close() {
        if let movieURL { try? FileManager.default.removeItem(at: movieURL) }
        context?.completeRequest(returningItems: nil, completionHandler: nil)
    }

    func start() {
        Task { await run() }
    }

    func submitVideo() {
        Task { await runVideo() }
    }

    func submitLinkText() {
        Task { await runLinkText() }
    }

    // MARK: Flows

    private func run() async {
        guard Config.isConfigured else {
            stage = .failed(APIError.notConfigured.localizedDescription)
            return
        }
        let shared = await readSharedContent()

        if let movie = shared.movie {
            movieURL = movie
            // Whatever text or link came along with the video is a good starting caption.
            caption = [shared.text, shared.url].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "\n")
            stage = .askCaption
            return
        }

        guard shared.url != nil || !(shared.text ?? "").isEmpty else {
            stage = .failed("Nothing shareable was found. Try sharing the post's link or video.")
            return
        }
        sharedURL = shared.url
        stage = .writing
        do {
            let id = try await APIClient.shared.startImport(url: shared.url, text: shared.text)
            let result = try await APIClient.shared.waitForResult(id: id)
            // TikTok and Instagram only hand over the link, and the caption often can't be read from it.
            // Instead of a dead end, ask for the caption to be pasted.
            if result.status == .failed, result.error?.code == "no_recipe", shared.url != nil {
                caption = ""
                linkNote = result.error?.message ?? ""
                stage = .askLinkText
                Haptics.warning()
                return
            }
            finish(with: result)
        } catch {
            failLink(error)
        }
    }

    private func runLinkText() async {
        let text = caption.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        stage = .writing
        do {
            let id = try await APIClient.shared.startImport(url: sharedURL, text: text)
            finish(with: try await APIClient.shared.waitForResult(id: id))
        } catch {
            failLink(error)
        }
    }

    /// For link/text imports a timeout or a dropped connection doesn't mean the import failed: the server
    /// usually finishes anyway. Say so instead of showing a failure.
    private func failLink(_ error: Error) {
        if let api = error as? APIError, case .timedOut = api { stage = .stillWorking; return }
        if let url = error as? URLError, url.code == .timedOut || url.code == .networkConnectionLost { stage = .stillWorking; return }
        stage = .failed(error.localizedDescription)
    }

    private func runVideo() async {
        guard let movie = movieURL else { return }
        var prepared: URL?
        defer { if let prepared { try? FileManager.default.removeItem(at: prepared) } }
        do {
            stage = .preparing
            let file = try await VideoPrep.prepare(movie)
            prepared = file
            let text = caption.trimmingCharacters(in: .whitespacesAndNewlines)
            let id = try await APIClient.shared.startImport(url: nil, text: text.isEmpty ? nil : text, hasVideo: true)
            stage = .watching
            finish(with: try await APIClient.shared.uploadVideo(id: id, fileURL: file))
        } catch {
            stage = .failed(error.localizedDescription)
        }
    }

    private func finish(with result: Recipe) {
        switch result.status {
        case .done:
            stage = .done(result)
            Haptics.success()
        case .failed:
            stage = .failed(result.error?.message ?? "Couldn't import this.")
            Haptics.warning()
        case .processing:
            stage = .stillWorking
        }
    }

    // MARK: Reading what the host app shared

    private func readSharedContent() async -> (url: String?, text: String?, movie: URL?) {
        var url: String?
        var text: String?
        var movie: URL?

        let items = (context?.inputItems as? [NSExtensionItem]) ?? []
        for item in items {
            // Some apps put the caption/message in attributedContentText instead of an attachment.
            if text == nil, let s = item.attributedContentText?.string, !s.isEmpty { text = s }

            for provider in item.attachments ?? [] {
                if movie == nil, provider.hasItemConformingToTypeIdentifier(UTType.movie.identifier) {
                    movie = await loadMovie(from: provider)
                    continue
                }
                if url == nil, provider.hasItemConformingToTypeIdentifier(UTType.url.identifier) {
                    if let loaded = try? await provider.loadItem(forTypeIdentifier: UTType.url.identifier, options: nil) {
                        if let u = loaded as? URL { url = u.absoluteString }
                        else if let s = loaded as? String { url = s }
                    }
                }
                if text == nil, provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier) {
                    if let loaded = try? await provider.loadItem(forTypeIdentifier: UTType.plainText.identifier, options: nil) {
                        if let s = loaded as? String { text = s }
                        else if let d = loaded as? Data { text = String(data: d, encoding: .utf8) }
                    }
                }
            }
        }

        // Plain-text shares often contain the link ("Check this out https://...").
        if url == nil, let t = text, let found = Self.firstURL(in: t) { url = found }
        return (url, text, movie)
    }

    /// The file handed to us is only valid inside the callback, so copy it somewhere we own.
    private func loadMovie(from provider: NSItemProvider) async -> URL? {
        await withCheckedContinuation { (cont: CheckedContinuation<URL?, Never>) in
            provider.loadFileRepresentation(forTypeIdentifier: UTType.movie.identifier) { source, _ in
                guard let source else { cont.resume(returning: nil); return }
                let ext = source.pathExtension.isEmpty ? "mov" : source.pathExtension
                let dest = FileManager.default.temporaryDirectory.appendingPathComponent("shared-\(UUID().uuidString).\(ext)")
                do {
                    try FileManager.default.copyItem(at: source, to: dest)
                    cont.resume(returning: dest)
                } catch {
                    cont.resume(returning: nil)
                }
            }
        }
    }

    private static func firstURL(in text: String) -> String? {
        guard let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) else { return nil }
        let range = NSRange(text.startIndex..., in: text)
        return detector.firstMatch(in: text, options: [], range: range)?.url?.absoluteString
    }
}
