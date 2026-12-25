import SwiftUI
import UIKit
import WebKit

// One browser tab: a WKWebView plus the rules that decide what it may do.
//
// What is blocked, and what is never blocked:
// - Requests to ad servers never leave the phone (content rules from AdBlocker), and a page, popup or redirect that
//   points at an ad server is refused.
// - A popup (a new window) only opens right after a tap on a real link or button. A click anywhere else on the page,
//   which is how pop-unders start, opens nothing.
// - A redirect to a different website that nobody asked for is refused. A tap on a link or button, a page you opened
//   from the address bar, and the redirects that follow within a few seconds all count as asked for, so download
//   buttons and "your download starts in 5 seconds" pages keep working.
// - Torrent files and magnet links are never blocked. They ask you first.
// Every refusal shows a message with an Allow button, so a wrong guess costs one tap.

@MainActor
final class BrowserTab: NSObject, ObservableObject, Identifiable {
    let id = UUID()
    let webView: WKWebView

    @Published var title = ""
    @Published var url: URL?
    @Published var progress = 0.0
    @Published var isLoading = false
    @Published var canGoBack = false
    @Published var canGoForward = false
    @Published var blockedCount = 0
    @Published var errorText: String?
    @Published var snapshot: UIImage?

    weak var model: BrowserModel?

    private var observations: [NSKeyValueObservation] = []
    private var lastRequested: URL?
    private var lastClickAt = Date.distantPast
    private var lastClickInteractive = false
    private var lastClickTrap = false
    private var flowUntil = Date.distantPast
    private var allowOnce: Set<String> = []
    private var downloadTargets: [ObjectIdentifier: URL] = [:]

    init(model: BrowserModel) {
        self.model = model
        let config = WKWebViewConfiguration()
        config.allowsInlineMediaPlayback = true
        // Without this, WebKit drops window.open() calls silently. We want to see them to judge them.
        config.preferences.javaScriptCanOpenWindowsAutomatically = true
        config.applicationNameForUserAgent = "Version/17.0 Mobile/15E148 Safari/604.1"
        let controller = WKUserContentController()
        controller.addUserScript(WKUserScript(source: Self.clickScript, injectionTime: .atDocumentStart, forMainFrameOnly: false))
        config.userContentController = controller
        webView = WKWebView(frame: .zero, configuration: config)
        super.init()
        controller.add(ClickBridge(self), name: "rsClick")
        webView.navigationDelegate = self
        webView.uiDelegate = self
        webView.allowsBackForwardNavigationGestures = true

        observations = [
            webView.observe(\.title) { [weak self] _, _ in Task { @MainActor in self?.sync() } },
            webView.observe(\.url) { [weak self] _, _ in Task { @MainActor in self?.sync() } },
            webView.observe(\.estimatedProgress) { [weak self] _, _ in Task { @MainActor in self?.sync() } },
            webView.observe(\.isLoading) { [weak self] _, _ in Task { @MainActor in self?.sync() } },
            webView.observe(\.canGoBack) { [weak self] _, _ in Task { @MainActor in self?.sync() } },
            webView.observe(\.canGoForward) { [weak self] _, _ in Task { @MainActor in self?.sync() } },
        ]
        refreshBlocking(host: nil)
    }

    private func sync() {
        title = webView.title ?? ""
        url = webView.url
        progress = webView.estimatedProgress
        isLoading = webView.isLoading
        canGoBack = webView.canGoBack
        canGoForward = webView.canGoForward
    }

    func shutDown() {
        observations.removeAll()
        webView.stopLoading()
        webView.navigationDelegate = nil
        webView.uiDelegate = nil
        webView.configuration.userContentController.removeScriptMessageHandler(forName: "rsClick")
    }

    // MARK: Actions

    func load(_ url: URL) {
        errorText = nil
        lastRequested = url
        flowUntil = Date().addingTimeInterval(15)   // the person asked for this page, and for what it redirects to
        refreshBlocking(host: url.host)
        if url.pathExtension.lowercased() == "torrent" {
            webView.startDownload(using: URLRequest(url: url)) { [weak self] download in
                Task { @MainActor in download.delegate = self }
            }
            return
        }
        webView.load(URLRequest(url: url))
    }

    func reload() {
        errorText = nil
        if webView.url != nil { webView.reload() } else if let lastRequested { load(lastRequested) }
    }

    func stop() { webView.stopLoading() }
    func goBack() { webView.goBack() }
    func goForward() { webView.goForward() }

    func takeSnapshot() {
        guard webView.window != nil, webView.url != nil else { return }
        let config = WKSnapshotConfiguration()
        config.snapshotWidth = 420
        webView.takeSnapshot(with: config) { [weak self] image, _ in
            guard let image else { return }
            Task { @MainActor in self?.snapshot = image }
        }
    }

    /// Gives this tab the ad filters, unless blocking is switched off for the site.
    func refreshBlocking(host: String?) {
        let controller = webView.configuration.userContentController
        controller.removeAllContentRuleLists()
        guard !AdBlocker.shared.isPaused(host: host) else { return }
        for list in AdBlocker.shared.ruleLists { controller.add(list) }
    }

    // MARK: Click tracking

    /// Runs in every page and frame. It tells us what was tapped, so a tap on a link or button can be told apart from
    /// a tap on empty page (which pop-unders use) or on an invisible full-screen link (a click trap).
    private static let clickScript = #"""
    (function () {
      if (window.__rsClickInstalled) return;
      window.__rsClickInstalled = true;
      var INTERACTIVE = 'a[href],button,input,select,textarea,label,summary,[role=button],[role=link],[onclick]';
      function describe(e) {
        var el = e.target, interactive = false, trap = false;
        try {
          var hit = el && el.closest ? el.closest(INTERACTIVE) : null;
          interactive = !!hit && hit !== document.body && hit !== document.documentElement;
        } catch (_) {}
        try {
          var vw = window.innerWidth || 1, vh = window.innerHeight || 1, cur = el;
          for (var i = 0; cur && cur.nodeType === 1 && i < 4; i++, cur = cur.parentElement) {
            var cs = window.getComputedStyle(cur);
            if (cs.position !== 'fixed' && cs.position !== 'absolute') continue;
            var r = cur.getBoundingClientRect();
            if (r.width * r.height < 0.5 * vw * vh) continue;
            var bg = cs.backgroundColor;
            var clear = parseFloat(cs.opacity) < 0.1 || bg === 'transparent' || /rgba\(.*,\s*0\)$/.test(bg);
            if (clear && cur.children.length === 0 && !((cur.textContent || '').trim())) { trap = true; break; }
          }
        } catch (_) {}
        return { i: interactive && !trap, t: trap };
      }
      function report(e) {
        try { window.webkit.messageHandlers.rsClick.postMessage(describe(e)); } catch (_) {}
      }
      document.addEventListener('pointerdown', report, true);
      document.addEventListener('click', report, true);
    })();
    """#

    fileprivate func receiveClick(_ body: Any) {
        guard let info = body as? [String: Any] else { return }
        let interactive = (info["i"] as? Bool) ?? false
        let trap = (info["t"] as? Bool) ?? false
        lastClickAt = Date()
        lastClickInteractive = interactive
        lastClickTrap = trap
        if interactive { flowUntil = max(flowUntil, Date().addingTimeInterval(10)) }
    }

    private var clickIsFresh: Bool { Date().timeIntervalSince(lastClickAt) < 2.5 }
    /// A tap on a real link or button in the last moments.
    private var tappedRealControl: Bool { clickIsFresh && lastClickInteractive && !lastClickTrap }

    // MARK: Judging

    static func siteKey(_ host: String?) -> String {
        guard var h = host?.lowercased() else { return "" }
        if h.hasPrefix("www.") { h.removeFirst(4) }
        let parts = h.split(separator: ".")
        guard parts.count > 2 else { return h }
        let tld = parts[parts.count - 1]
        let second = String(parts[parts.count - 2])
        if tld.count == 2 && ["co", "com", "org", "net", "gov", "ac", "edu"].contains(second) {
            return parts.suffix(3).joined(separator: ".")
        }
        return parts.suffix(2).joined(separator: ".")
    }

    private func noteBlocked(_ what: String, allow: (() -> Void)?) {
        blockedCount += 1
        Haptics.light()
        model?.showToast("Blocked \(what)", allow: allow)
    }

    private func policy(for action: WKNavigationAction) -> WKNavigationActionPolicy {
        guard let url = action.request.url else { return .cancel }
        let scheme = url.scheme?.lowercased() ?? ""
        let host = url.host?.lowercased()
        let isMainFrame = action.targetFrame?.isMainFrame ?? true
        let blocker = AdBlocker.shared

        if scheme == "magnet" {
            if tappedRealControl || action.navigationType == .linkActivated { model?.askMagnet(url) }
            return .cancel
        }
        if ["about", "blob", "data", "javascript"].contains(scheme) { return .allow }
        if scheme != "http" && scheme != "https" {
            // Links that jump to another app (app stores, "open in app") are a favourite of ad redirects.
            if tappedRealControl, ["mailto", "tel", "sms"].contains(scheme) {
                UIApplication.shared.open(url)
            } else if isMainFrame {
                noteBlocked("a jump to another app", allow: nil)
            }
            return .cancel
        }
        // Torrent files are what this browser is for.
        if action.shouldPerformDownload || url.pathExtension.lowercased() == "torrent" { return .download }

        let currentHost = webView.url?.host
        if blocker.isPaused(host: currentHost ?? host) {
            if isMainFrame { flowUntil = Date().addingTimeInterval(15) }
            return .allow
        }
        if blocker.isAdHost(host) {
            if allowOnce.remove(url.absoluteString) != nil { return .allow }
            if isMainFrame {
                noteBlocked("an ad page", allow: { [weak self] in self?.allowAndLoad(url) })
            }
            return .cancel
        }
        guard isMainFrame else { return .allow }
        if allowOnce.remove(url.absoluteString) != nil {
            flowUntil = Date().addingTimeInterval(15)
            return .allow
        }
        guard let current = webView.url, current.scheme?.lowercased().hasPrefix("http") == true else { return .allow }

        let crossSite = Self.siteKey(host) != Self.siteKey(current.host)
        switch action.navigationType {
        case .linkActivated:
            if crossSite && clickIsFresh && lastClickTrap {
                noteBlocked("a click trap", allow: { [weak self] in self?.allowAndLoad(url) })
                return .cancel
            }
            flowUntil = Date().addingTimeInterval(15)
            return .allow
        case .other:
            // Scripts, meta refresh and server redirects all arrive as ".other".
            if !crossSite { return .allow }
            if Date() < flowUntil {
                flowUntil = max(flowUntil, Date().addingTimeInterval(8))
                return .allow
            }
            noteBlocked("a redirect to \(BrowserURL.display(url))", allow: { [weak self] in self?.allowAndLoad(url) })
            return .cancel
        default:
            flowUntil = Date().addingTimeInterval(15)
            return .allow
        }
    }

    private func allowAndLoad(_ url: URL) {
        allowOnce.insert(url.absoluteString)
        webView.load(URLRequest(url: url))
    }

    fileprivate func isTorrentResponse(mime: String?, filename: String?, url: URL?) -> Bool {
        if mime?.lowercased() == "application/x-bittorrent" { return true }
        if filename?.lowercased().hasSuffix(".torrent") == true { return true }
        return url?.pathExtension.lowercased() == "torrent"
    }
}

// MARK: - Click messages

@MainActor
private final class ClickBridge: NSObject, WKScriptMessageHandler {
    weak var tab: BrowserTab?
    init(_ tab: BrowserTab) { self.tab = tab }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        tab?.receiveClick(message.body)
    }
}

// MARK: - Navigation

extension BrowserTab: WKNavigationDelegate {
    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        let decision = policy(for: navigationAction)
        if decision == .allow, navigationAction.targetFrame?.isMainFrame ?? true {
            refreshBlocking(host: navigationAction.request.url?.host)
        }
        decisionHandler(decision)
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse, decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
        let response = navigationResponse.response
        if isTorrentResponse(mime: response.mimeType, filename: response.suggestedFilename, url: response.url) {
            decisionHandler(.download)
            return
        }
        if !navigationResponse.canShowMIMEType && navigationResponse.isForMainFrame {
            model?.showToast("This browser can't open that kind of file.")
            decisionHandler(.cancel)
            return
        }
        decisionHandler(.allow)
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        errorText = nil
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        handleFailure(error)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        handleFailure(error)
    }

    private func handleFailure(_ error: Error) {
        let nsError = error as NSError
        if nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled { return }
        // "Frame load interrupted": a page that turned into a download, or a navigation we cancelled ourselves.
        if nsError.domain == "WebKitErrorDomain" && nsError.code == 102 { return }
        errorText = nsError.localizedDescription
    }

    func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) {
        download.delegate = self
    }

    func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) {
        download.delegate = self
    }
}

// MARK: - New windows

extension BrowserTab: WKUIDelegate {
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        let blocker = AdBlocker.shared
        guard let url = navigationAction.request.url, let scheme = url.scheme?.lowercased() else {
            noteBlocked("a popup", allow: nil)
            return nil
        }
        if scheme == "magnet" {
            model?.askMagnet(url)
            return nil
        }
        guard scheme == "http" || scheme == "https" else {
            // about:blank and the like: the start of a pop-under. Nothing to open.
            noteBlocked("a popup", allow: nil)
            return nil
        }
        if url.pathExtension.lowercased() == "torrent" {
            webView.startDownload(using: navigationAction.request) { [weak self] download in
                Task { @MainActor in download.delegate = self }
            }
            return nil
        }
        let model = self.model
        let openIt: () -> Void = { model?.openTab(url) }
        if blocker.isPaused(host: webView.url?.host) {
            openIt()
            return nil
        }
        if blocker.isAdHost(url.host) {
            noteBlocked("a popup ad", allow: openIt)
            return nil
        }
        let sameSite = Self.siteKey(url.host) == Self.siteKey(webView.url?.host)
        if tappedRealControl || (navigationAction.navigationType == .linkActivated && sameSite) {
            openIt()
            return nil
        }
        noteBlocked("a popup", allow: openIt)
        return nil
    }
}

// MARK: - Downloads (torrent files only)

extension BrowserTab: WKDownloadDelegate {
    func download(_ download: WKDownload, decideDestinationUsing response: URLResponse, suggestedFilename: String, completionHandler: @escaping (URL?) -> Void) {
        guard isTorrentResponse(mime: response.mimeType, filename: suggestedFilename, url: response.url) else {
            model?.showToast("This browser only downloads torrents, not \(suggestedFilename).")
            completionHandler(nil)
            return
        }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("browser-" + UUID().uuidString, isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var name = suggestedFilename.replacingOccurrences(of: "/", with: "-")
        if name.isEmpty { name = "download" }
        if !name.lowercased().hasSuffix(".torrent") { name += ".torrent" }
        let destination = folder.appendingPathComponent(name)
        downloadTargets[ObjectIdentifier(download)] = destination
        completionHandler(destination)
    }

    func downloadDidFinish(_ download: WKDownload) {
        guard let file = downloadTargets.removeValue(forKey: ObjectIdentifier(download)) else { return }
        Task { @MainActor in
            // WebKit can report "finished" a moment before the file is fully on disk.
            for _ in 0..<10 {
                let attributes = try? FileManager.default.attributesOfItem(atPath: file.path)
                let size = (attributes?[.size] as? NSNumber)?.intValue ?? 0
                if size > 0 { break }
                try? await Task.sleep(nanoseconds: 150_000_000)
            }
            model?.askTorrent(file: file)
        }
    }

    func download(_ download: WKDownload, didFailWithError error: Error, resumeData: Data?) {
        if let file = downloadTargets.removeValue(forKey: ObjectIdentifier(download)) {
            try? FileManager.default.removeItem(at: file.deletingLastPathComponent())
        }
        let nsError = error as NSError
        if nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled { return }
        model?.showToast("The download failed: \(nsError.localizedDescription)")
    }
}
