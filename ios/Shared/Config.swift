import Foundation

/// Where the backend is and how to talk to it.
///
/// Two sources, in this order:
/// 1. What the person typed into the app's Settings screen (host in UserDefaults, token in the Keychain).
/// 2. Info.plist, filled at build time from Config.xcconfig (the CI build writes it from GitHub secrets).
///
/// The share extension is a separate process with its own storage, so it only ever sees source 2.
/// That is why a build with BACKEND_HOST and APP_TOKEN baked in is what makes "Save Recipe" in the share sheet work.
enum Config {
    private static let hostKey = "settings.backendHost"
    private static let tokenAccount = "backendToken"

    static var baseURL: URL? {
        guard let host else { return nil }
        return URL(string: "https://\(host)")
    }

    static var host: String? {
        if let saved = UserDefaults.standard.string(forKey: hostKey), let h = normalizedHost(saved) { return h }
        guard let h = plistValue("BackendHost"), !h.contains("REPLACE") else { return nil }
        return h
    }

    static var token: String? {
        if let saved = SecretStore.get(tokenAccount), !saved.isEmpty { return saved }
        guard let t = plistValue("AppToken"), !t.contains("REPLACE") else { return nil }
        return t
    }

    static var isConfigured: Bool { baseURL != nil && token != nil }

    /// True when the Settings screen holds its own values (as opposed to the ones built in).
    static var hasSavedSettings: Bool { UserDefaults.standard.string(forKey: hostKey) != nil }

    /// Saves what was typed in Settings. Returns false when the address can't be understood.
    @discardableResult
    static func save(host rawHost: String, token rawToken: String) -> Bool {
        guard let h = normalizedHost(rawHost) else { return false }
        let t = rawToken.trimmingCharacters(in: .whitespacesAndNewlines)
        UserDefaults.standard.set(h, forKey: hostKey)
        SecretStore.set(t.isEmpty ? nil : t, for: tokenAccount)
        return true
    }

    static func clearSavedSettings() {
        UserDefaults.standard.removeObject(forKey: hostKey)
        SecretStore.set(nil, for: tokenAccount)
    }

    /// "https://my-worker.me.workers.dev/" -> "my-worker.me.workers.dev"
    static func normalizedHost(_ input: String) -> String? {
        var s = input.trimmingCharacters(in: .whitespacesAndNewlines)
        for prefix in ["https://", "http://"] where s.lowercased().hasPrefix(prefix) { s = String(s.dropFirst(prefix.count)) }
        if let slash = s.firstIndex(of: "/") { s = String(s[..<slash]) }
        guard s.contains("."), !s.contains(" "), !s.isEmpty else { return nil }
        return s
    }

    private static func plistValue(_ key: String) -> String? {
        guard let s = Bundle.main.object(forInfoDictionaryKey: key) as? String else { return nil }
        let trimmed = s.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
