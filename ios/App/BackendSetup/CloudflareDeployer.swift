import Foundation
import Security

/// Puts the Recipes backend (a Cloudflare Worker) on the person's OWN Cloudflare account, using Cloudflare's API.
///
/// What it does, in order:
/// 1. Checks the token and lists the account's Workers.
/// 2. Finds the account's workers.dev name (creates one only if the account has none at all).
/// 3. First time only: makes the storage (a Workers KV namespace called "multitool-recipes").
/// 4. Uploads the backend's modules. On an UPDATE every existing setting is kept with "inherit" bindings, so the
///    storage (all recipes), the access token and any saved keys are never touched.
/// 5. Turns the workers.dev address on and waits until it answers.
///
/// The Cloudflare token only ever goes to api.cloudflare.com.
struct CloudflareDeployer {
    struct Failure: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    struct Deployed {
        let host: String
        /// True when the Worker already existed and only its code was replaced.
        let updated: Bool
        /// Set only when a new access token was made. The caller must save it in the app.
        let newToken: String?
        /// False when the address wasn't answering yet after about two minutes.
        let reachable: Bool
        let warning: String?
    }

    static let scriptName = "recipe-share"
    static let namespaceTitle = "multitool-recipes"
    static let compatibilityDate = "2026-11-01"

    /// Every setting the backend reads. On an update they are all kept as they are.
    private static let keptBindings = [
        "RECIPES", "APP_TOKEN", "GEMINI_API_KEY", "GEMINI_MODEL", "GEMINI_FALLBACK_MODEL", "APIFY_TOKEN", "APIFY_INSTAGRAM_ACTOR",
    ]

    let apiToken: String
    var accountID: String
    var progress: @Sendable (String) -> Void = { _ in }

    init(apiToken: String, accountID: String) {
        self.apiToken = apiToken
        self.accountID = accountID
    }

    // MARK: - Steps

    /// Used when the person left the Account ID empty.
    func detectAccount() async throws -> String {
        let obj = try await api("GET", "/accounts")
        let accounts = (obj["result"] as? [[String: Any]]) ?? []
        let ids = accounts.compactMap { $0["id"] as? String }
        if ids.count == 1 { return ids[0] }
        if ids.isEmpty { throw Failure(message: "This token can't see any Cloudflare account. Paste the Account ID yourself, or make the token again with the permissions listed above.") }
        let names = accounts.compactMap { $0["name"] as? String }.joined(separator: ", ")
        throw Failure(message: "This token can see several accounts (\(names)). Paste the Account ID of the one to use.")
    }

    func deploy(makeNewToken: Bool) async throws -> Deployed {
        progress("Checking your Cloudflare login…")
        let scripts = try await api("GET", "/accounts/\(accountID)/workers/scripts")
        let existing = ((scripts["result"] as? [[String: Any]]) ?? []).contains { ($0["id"] as? String) == Self.scriptName }

        try Task.checkCancellation()
        progress("Finding your workers.dev address…")
        let subdomain = try await ensureSubdomain()

        let newToken: String? = (!existing || makeNewToken) ? Self.randomHex(bytes: 32) : nil
        var bindings: [[String: Any]] = []
        if existing {
            let kept = Self.keptBindings.filter { !(newToken != nil && $0 == "APP_TOKEN") }
            for name in kept { bindings.append(["type": "inherit", "name": name]) }
        } else {
            progress("Creating the storage for your recipes…")
            let namespaceID = try await ensureNamespace()
            bindings.append(["type": "kv_namespace", "name": "RECIPES", "namespace_id": namespaceID])
        }
        if let newToken { bindings.append(["type": "secret_text", "name": "APP_TOKEN", "text": newToken]) }

        try Task.checkCancellation()
        progress(existing ? "Updating the backend…" : "Uploading the backend…")
        let metadata: [String: Any] = [
            "main_module": "index.js",
            "compatibility_date": Self.compatibilityDate,
            "bindings": bindings,
        ]
        let metadataData = try JSONSerialization.data(withJSONObject: metadata)
        let modules = try Self.bundledModules()
        let form = Self.multipart(metadata: metadataData, modules: modules)
        _ = try await api("PUT", "/accounts/\(accountID)/workers/scripts/\(Self.scriptName)", multipart: form)

        var warning: String?
        progress("Turning the address on…")
        do {
            _ = try await api("POST", "/accounts/\(accountID)/workers/scripts/\(Self.scriptName)/subdomain", json: ["enabled": true])
        } catch {
            warning = "Couldn't switch the workers.dev address on: \((error as? LocalizedError)?.errorDescription ?? error.localizedDescription)"
        }

        let host = "\(Self.scriptName).\(subdomain).workers.dev"
        progress("Waiting for \(host) to answer…")
        var reachable = false
        for _ in 0..<12 {
            try Task.checkCancellation()
            if await Self.isHealthy(host) { reachable = true; break }
            try? await Task.sleep(nanoseconds: 2_500_000_000)
        }
        return Deployed(host: host, updated: existing, newToken: newToken, reachable: reachable, warning: warning)
    }

    /// The account's workers.dev name. Only creates one when the account has none, because Cloudflare's PUT would
    /// otherwise rename it (and break every other Worker's address).
    private func ensureSubdomain() async throws -> String {
        let got = try await api("GET", "/accounts/\(accountID)/workers/subdomain")
        if let result = got["result"] as? [String: Any], let name = result["subdomain"] as? String, !name.isEmpty { return name }
        let wanted = "multitool-" + Self.randomLetters(8)
        let made = try await api("PUT", "/accounts/\(accountID)/workers/subdomain", json: ["subdomain": wanted])
        if let result = made["result"] as? [String: Any], let name = result["subdomain"] as? String, !name.isEmpty { return name }
        return wanted
    }

    private func ensureNamespace() async throws -> String {
        let list = try await api("GET", "/accounts/\(accountID)/storage/kv/namespaces")
        let found = (list["result"] as? [[String: Any]]) ?? []
        if let hit = found.first(where: { ($0["title"] as? String) == Self.namespaceTitle }), let id = hit["id"] as? String { return id }
        let made = try await api("POST", "/accounts/\(accountID)/storage/kv/namespaces", json: ["title": Self.namespaceTitle])
        guard let result = made["result"] as? [String: Any], let id = result["id"] as? String else {
            throw Failure(message: "Cloudflare made the storage but didn't say what it is called. Try again.")
        }
        return id
    }

    // MARK: - HTTP

    private func api(_ method: String, _ path: String, json: [String: Any]? = nil, multipart: (body: Data, boundary: String)? = nil) async throws -> [String: Any] {
        guard let url = URL(string: "https://api.cloudflare.com/client/v4" + path) else { throw Failure(message: "That Account ID doesn't look right.") }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.timeoutInterval = 90
        request.setValue("Bearer \(apiToken)", forHTTPHeaderField: "Authorization")
        if let json {
            request.httpBody = try JSONSerialization.data(withJSONObject: json)
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        } else if let multipart {
            request.httpBody = multipart.body
            request.setValue("multipart/form-data; boundary=\(multipart.boundary)", forHTTPHeaderField: "Content-Type")
        }
        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            throw Failure(message: "Cloudflare answered with something unexpected (HTTP \(status)).")
        }
        if (object["success"] as? Bool) == true { return object }
        throw Failure(message: Self.describe(object, status: status, path: path))
    }

    private static func describe(_ object: [String: Any], status: Int, path: String) -> String {
        let errors = (object["errors"] as? [[String: Any]]) ?? []
        let text = errors.compactMap { $0["message"] as? String }.joined(separator: " ")
        var out = text.isEmpty ? "Cloudflare refused the request (HTTP \(status))." : text
        if status == 401 || status == 403 {
            out += " Check that the token is right, belongs to this account and has Workers Scripts, Workers KV Storage and Account Settings permissions."
        }
        if path.hasSuffix("/workers/subdomain") && status != 401 && status != 403 {
            out += " If this Cloudflare account has never used Workers, open Workers & Pages in the Cloudflare dashboard once, then try again."
        }
        return out
    }

    private static func isHealthy(_ host: String) async -> Bool {
        guard let url = URL(string: "https://\(host)/health") else { return false }
        var request = URLRequest(url: url)
        request.timeoutInterval = 8
        request.cachePolicy = .reloadIgnoringLocalCacheData
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200 else { return false }
        return String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) == "ok"
    }

    // MARK: - Upload body

    /// The backend files that build-ipa.sh copied into the app as worker-<name>.js.txt, with their real names back.
    private static func bundledModules() throws -> [(name: String, data: Data)] {
        let urls = Bundle.main.urls(forResourcesWithExtension: "txt", subdirectory: nil) ?? []
        var out: [(name: String, data: Data)] = []
        for url in urls {
            let file = url.lastPathComponent
            guard file.hasPrefix("worker-"), file.hasSuffix(".js.txt") else { continue }
            let name = String(file.dropFirst("worker-".count).dropLast(".txt".count))
            out.append((name: name, data: try Data(contentsOf: url)))
        }
        guard out.contains(where: { $0.name == "index.js" }) else {
            throw Failure(message: "This build of the app doesn't contain the backend files. Install the latest version of the app and try again.")
        }
        return out.sorted { $0.name < $1.name }
    }

    private static func multipart(metadata: Data, modules: [(name: String, data: Data)]) -> (body: Data, boundary: String) {
        let boundary = "multitool-" + UUID().uuidString
        var body = Data()
        func text(_ s: String) { body.append(Data(s.utf8)) }
        text("--\(boundary)\r\nContent-Disposition: form-data; name=\"metadata\"\r\nContent-Type: application/json\r\n\r\n")
        body.append(metadata)
        text("\r\n")
        for module in modules {
            text("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(module.name)\"; filename=\"\(module.name)\"\r\nContent-Type: application/javascript+module\r\n\r\n")
            body.append(module.data)
            text("\r\n")
        }
        text("--\(boundary)--\r\n")
        return (body: body, boundary: boundary)
    }

    // MARK: - Random values

    static func randomHex(bytes count: Int) -> String {
        var buffer = [UInt8](repeating: 0, count: count)
        if SecRandomCopyBytes(kSecRandomDefault, count, &buffer) != errSecSuccess {
            for i in 0..<count { buffer[i] = UInt8.random(in: 0...255) }
        }
        return buffer.map { String(format: "%02x", $0) }.joined()
    }

    private static func randomLetters(_ count: Int) -> String {
        let alphabet = Array("abcdefghijklmnopqrstuvwxyz0123456789")
        return String((0..<count).map { _ in alphabet[Int.random(in: 0..<alphabet.count)] })
    }
}
