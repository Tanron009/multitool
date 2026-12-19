import Foundation

enum APIError: LocalizedError {
    case notConfigured
    case unauthorized
    case notFound
    case videoTooLarge
    case server(Int)
    case badResponse
    case timedOut
    case message(String)

    var errorDescription: String? {
        switch self {
        case .notConfigured: return "The app isn't set up yet. Open Settings and enter your Worker address and token."
        case .unauthorized: return "The backend rejected the token. Check it in Settings."
        case .notFound: return "Not found."
        case .videoTooLarge: return "That video is too large to upload."
        case .server(let code): return "The backend returned an error (\(code))."
        case .badResponse: return "The backend sent something the app couldn't read."
        case .message(let text): return text
        case .timedOut: return "This is taking a while. It will keep importing in the background; check the app in a minute."
        }
    }
}

struct APIClient {
    static let shared = APIClient()

    private let session: URLSession = {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 20
        return URLSession(configuration: cfg)
    }()

    /// Video uploads hold the request open while the server watches the video, so the
    /// timeouts here are much longer than for normal calls.
    private let uploadSession: URLSession = {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 240
        cfg.timeoutIntervalForResource = 600
        return URLSession(configuration: cfg)
    }()

    private func makeRequest(_ path: String, method: String = "GET", json: [String: Any]? = nil) throws -> URLRequest {
        guard let base = Config.baseURL, let token = Config.token else { throw APIError.notConfigured }
        var req = URLRequest(url: base.appendingPathComponent(path))
        req.httpMethod = method
        req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        if let json {
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try JSONSerialization.data(withJSONObject: json)
        }
        return req
    }

    private func check(_ response: URLResponse) throws {
        guard let http = response as? HTTPURLResponse else { throw APIError.badResponse }
        switch http.statusCode {
        case 200..<300: return
        case 401: throw APIError.unauthorized
        case 404: throw APIError.notFound
        case 413: throw APIError.videoTooLarge
        default: throw APIError.server(http.statusCode)
        }
    }

    private func send(_ req: URLRequest) async throws -> Data {
        let (data, response) = try await session.data(for: req)
        try check(response)
        return data
    }

    private func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        do { return try JSONDecoder().decode(T.self, from: data) } catch { throw APIError.badResponse }
    }

    /// Starts an import and returns the new recipe id.
    /// Without a video, the backend works on it right away and answers when the recipe is finished
    /// (this call can take up to about a minute). With `hasVideo`, the backend answers at once and
    /// waits for `uploadVideo` to be called with that id.
    func startImport(url: String?, text: String?, hasVideo: Bool = false) async throws -> String {
        // The id is chosen here. If the connection drops or times out while the server is still working,
        // the recipe can still be found by this id instead of the import being reported as failed.
        let id = UUID().uuidString.lowercased()
        var body: [String: Any] = ["id": id]
        if let url, !url.isEmpty { body["url"] = url }
        if let text, !text.isEmpty { body["text"] = text }
        if hasVideo { body["has_video"] = true }
        // Without a video the server answers only once the recipe is finished, so use the long timeouts.
        do {
            let (data, response) = try await uploadSession.data(for: makeRequest("import", method: "POST", json: body))
            try check(response)
            struct Reply: Decodable { let id: String }
            return try decode(Reply.self, from: data).id
        } catch let error as URLError where error.code == .timedOut || error.code == .networkConnectionLost {
            // The server may well have finished anyway; the caller polls for the result with this id.
            return id
        }
    }

    /// Uploads the (already compressed) video. The server keeps this request open until the
    /// recipe is ready, then answers with the finished record.
    func uploadVideo(id: String, fileURL: URL) async throws -> Recipe {
        var req = try makeRequest("recipes/\(id)/video", method: "PUT")
        req.setValue("video/mp4", forHTTPHeaderField: "Content-Type")
        let (data, response) = try await uploadSession.upload(for: req, fromFile: fileURL)
        try check(response)
        return try decode(Recipe.self, from: data)
    }

    func recipes() async throws -> [RecipeSummary] {
        try decode([RecipeSummary].self, from: try await send(makeRequest("recipes")))
    }

    func recipe(id: String) async throws -> Recipe {
        try decode(Recipe.self, from: try await send(makeRequest("recipes/\(id)")))
    }

    /// The same recipe with every amount rescaled for `servings` (done by the server, so the rounding is identical everywhere).
    func recipe(id: String, servings: Int) async throws -> Recipe {
        var req = try makeRequest("recipes/\(id)")
        if let url = req.url, var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) {
            parts.queryItems = [URLQueryItem(name: "servings", value: String(servings))]
            req.url = parts.url
        }
        return try decode(Recipe.self, from: try await send(req))
    }

    /// What `word` means in `step`, in a sentence or two (answered by the server).
    func define(word: String, step: String, title: String) async throws -> String {
        struct Answer: Decodable { let meaning: String }
        let body: [String: Any] = ["word": word, "step": step, "title": title]
        let answer = try decode(Answer.self, from: try await send(makeRequest("define", method: "POST", json: body)))
        return answer.meaning
    }

    // MARK: AI key (stored on the person's own Worker, never in the app)

    enum AIKeyState: String { case saved, workerSecret = "worker_secret", missing }

    /// Also a good "is my address and token right?" check, since it needs both.
    func aiKeyState() async throws -> AIKeyState {
        struct Reply: Decodable { let ai_key: String }
        let reply = try decode(Reply.self, from: try await send(makeRequest("settings")))
        return AIKeyState(rawValue: reply.ai_key) ?? .missing
    }

    /// The Worker asks Google whether the key works before it keeps it, and says so in plain words if not.
    func saveAIKey(_ key: String) async throws -> AIKeyState {
        let (data, response) = try await session.data(for: makeRequest("settings/ai-key", method: "PUT", json: ["key": key]))
        if let http = response as? HTTPURLResponse, http.statusCode == 400 || http.statusCode == 502 {
            struct Err: Decodable { let message: String? }
            throw APIError.message((try? JSONDecoder().decode(Err.self, from: data))?.message ?? "That key was not accepted.")
        }
        try check(response)
        struct Reply: Decodable { let ai_key: String }
        return AIKeyState(rawValue: try decode(Reply.self, from: data).ai_key) ?? .saved
    }

    func removeAIKey() async throws -> AIKeyState {
        struct Reply: Decodable { let ai_key: String }
        let reply = try decode(Reply.self, from: try await send(makeRequest("settings/ai-key", method: "DELETE")))
        return AIKeyState(rawValue: reply.ai_key) ?? .missing
    }

    func delete(id: String) async throws {
        _ = try await send(makeRequest("recipes/\(id)", method: "DELETE"))
    }

    /// Polls until the import leaves "processing" or `timeout` seconds pass.
    func waitForResult(id: String, timeout: TimeInterval = 150) async throws -> Recipe {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            do {
                let r = try await recipe(id: id)
                if r.status != .processing { return r }
            } catch APIError.notFound {
                // Not saved yet (the request may still be on its way): keep waiting.
            } catch let error as URLError where error.code == .timedOut || error.code == .networkConnectionLost {
                // One poll failed: try again.
            }
            try await Task.sleep(nanoseconds: 1_500_000_000)
        }
        throw APIError.timedOut
    }
}
