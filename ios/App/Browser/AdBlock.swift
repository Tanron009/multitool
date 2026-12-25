import Foundation
import WebKit

// The ad blocker for the Browser tool.
//
// 1. Ad-server domains (EasyList's ad-server lists, bundled as plain text in Browser/Blocklists) are turned into WebKit
//    content rules, so a request to an ad server is stopped before it is made. WebKit allows at most 150,000 rules in one
//    list, so the domains are cut into lists of 25,000. Compiled lists are kept by WebKit and only rebuilt when `version`
//    changes (or the lists are cleared by iOS).
// 2. The same domains are kept in memory so the tab can also refuse popups and redirects that go to an ad server.
//
// Blocking can be switched off per website (the shield button), and that choice is saved.

enum AdListKind: String, CaseIterable {
    case all = "ads-all"
    case third = "ads-third"
    case document = "ads-document"
    case popup = "ads-popup"

    /// Extra conditions in the rule's "trigger".
    var extra: String {
        switch self {
        case .all: return ""
        case .third: return ",\"load-type\":[\"third-party\"]"
        case .document: return ",\"resource-type\":[\"document\"]"
        case .popup: return ",\"resource-type\":[\"popup\"]"
        }
    }

    var label: String {
        switch self {
        case .all: return "ad servers"
        case .third: return "third-party ad servers"
        case .document: return "ad pages"
        case .popup: return "popup ads"
        }
    }
}

enum AdListFiles {
    static func domains(_ kind: AdListKind) -> [String] {
        let url = Bundle.main.url(forResource: kind.rawValue, withExtension: "txt")
            ?? Bundle.main.url(forResource: kind.rawValue, withExtension: "txt", subdirectory: "Blocklists")
        guard let url, let text = try? String(contentsOf: url, encoding: .utf8) else { return [] }
        var result: [String] = []
        result.reserveCapacity(text.utf8.count / 14)
        for line in text.split(whereSeparator: \.isNewline) {
            let s = line.trimmingCharacters(in: .whitespaces).lowercased()
            if s.isEmpty || s.hasPrefix("#") { continue }
            result.append(s)
        }
        return result
    }

    /// One JSON rule per domain: "^scheme://(anything.)?domain/" so the domain and its sub-domains match, nothing else.
    static func rulesJSON(for domains: ArraySlice<String>, kind: AdListKind) -> String {
        var out = "["
        var first = true
        for domain in domains {
            if !first { out += "," }
            first = false
            let escaped = domain.replacingOccurrences(of: ".", with: "\\\\.")
            out += "{\"trigger\":{\"url-filter\":\"^[^:]+://+([^:/]+\\\\.)?" + escaped + "[:/]\"" + kind.extra + "},\"action\":{\"type\":\"block\"}}"
        }
        out += "]"
        return out
    }
}

@MainActor
final class AdBlocker: ObservableObject {
    static let shared = AdBlocker()

    /// Raise this when the bundled lists change so the compiled copies are rebuilt.
    private static let version = "1"
    private static let identifierPrefix = "rs-ab-"
    private static let chunkSize = 25_000
    private static let pausedKey = "browser.pausedHosts"

    @Published private(set) var ruleLists: [WKContentRuleList] = []
    @Published private(set) var status = "Loading filters…"
    @Published private(set) var pausedHosts: Set<String>

    private var adDomains: Set<String> = []
    private var started = false

    private init() {
        pausedHosts = Set(UserDefaults.standard.stringArray(forKey: Self.pausedKey) ?? [])
    }

    // MARK: Per-site switch

    static func cleanHost(_ host: String?) -> String? {
        guard var h = host?.lowercased(), !h.isEmpty else { return nil }
        if h.hasPrefix("www.") { h.removeFirst(4) }
        return h
    }

    func isPaused(host: String?) -> Bool {
        guard let h = Self.cleanHost(host) else { return false }
        return pausedHosts.contains(h)
    }

    func setPaused(_ paused: Bool, host: String?) {
        guard let h = Self.cleanHost(host) else { return }
        if paused { pausedHosts.insert(h) } else { pausedHosts.remove(h) }
        UserDefaults.standard.set(Array(pausedHosts).sorted(), forKey: Self.pausedKey)
    }

    // MARK: Lookups

    /// True when the host (or a parent domain of it) is a known ad server.
    func isAdHost(_ host: String?) -> Bool {
        guard let host = host?.lowercased(), !host.isEmpty, !adDomains.isEmpty else { return false }
        var parts = host.split(separator: ".").map(String.init)
        while parts.count >= 2 {
            if adDomains.contains(parts.joined(separator: ".")) { return true }
            parts.removeFirst()
        }
        return false
    }

    // MARK: Loading

    func start() {
        guard !started else { return }
        started = true
        Task { await load() }
    }

    private func load() async {
        let lists: [(kind: AdListKind, domains: [String])] = await Task.detached(priority: .utility) {
            AdListKind.allCases.map { (kind: $0, domains: AdListFiles.domains($0)) }
        }.value

        var union = Set<String>()
        for item in lists { union.formUnion(item.domains) }
        adDomains = union

        let store: WKContentRuleListStore = .default()
        var compiled: [WKContentRuleList] = []
        var failed: [String] = []
        var total = 0

        for item in lists {
            var start = 0
            var index = 0
            while start < item.domains.count {
                let end = min(start + Self.chunkSize, item.domains.count)
                let identifier = "\(Self.identifierPrefix)\(Self.version)-\(item.kind.rawValue)-\(index)"
                if let existing = await lookUp(store, identifier) {
                    compiled.append(existing)
                    total += end - start
                } else {
                    let slice = item.domains[start..<end]
                    let kind = item.kind
                    let json = await Task.detached(priority: .utility) { AdListFiles.rulesJSON(for: slice, kind: kind) }.value
                    if let list = await compile(store, identifier, json) {
                        compiled.append(list)
                        total += end - start
                    } else if !failed.contains(item.kind.label) {
                        failed.append(item.kind.label)
                    }
                }
                start = end
                index += 1
            }
        }

        if total == 0 && !union.isEmpty {
            status = "The ad filters couldn't be loaded. Popups and redirects are still checked against the ad-server list."
        } else if failed.isEmpty {
            status = "\(total) ad servers blocked"
        } else {
            status = "\(total) ad servers blocked (couldn't load: \(failed.joined(separator: ", ")))"
        }
        ruleLists = compiled
        await removeOldLists(store)
    }

    private func lookUp(_ store: WKContentRuleListStore, _ identifier: String) async -> WKContentRuleList? {
        await withCheckedContinuation { continuation in
            store.lookUpContentRuleList(forIdentifier: identifier) { list, _ in
                continuation.resume(returning: list)
            }
        }
    }

    private func compile(_ store: WKContentRuleListStore, _ identifier: String, _ json: String) async -> WKContentRuleList? {
        await withCheckedContinuation { continuation in
            store.compileContentRuleList(forIdentifier: identifier, encodedContentRuleList: json) { list, _ in
                continuation.resume(returning: list)
            }
        }
    }

    /// Compiled lists from an older `version` are no longer needed.
    private func removeOldLists(_ store: WKContentRuleListStore) async {
        let identifiers: [String] = await withCheckedContinuation { continuation in
            store.getAvailableContentRuleListIdentifiers { ids in
                continuation.resume(returning: ids ?? [])
            }
        }
        let current = "\(Self.identifierPrefix)\(Self.version)-"
        for id in identifiers where id.hasPrefix(Self.identifierPrefix) && !id.hasPrefix(current) {
            store.removeContentRuleList(forIdentifier: id) { _ in }
        }
    }
}
