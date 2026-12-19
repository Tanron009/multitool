import Foundation

enum ImportStatus: String, Codable {
    case processing, done, failed
}

/// One row in the list. Comes from GET /recipes.
struct RecipeSummary: Codable, Identifiable, Hashable {
    let id: String
    let status: ImportStatus
    let title: String?
    let createdAt: Int
    let platform: String?
    /// "sweet" or "savory". Nil for recipes saved before this existed.
    let category: String?
    let thumbnail: String?
    let error: String?

    enum CodingKeys: String, CodingKey {
        case id, status, title, platform, category, thumbnail, error
        case createdAt = "created_at"
    }

    var createdDate: Date { Date(timeIntervalSince1970: Double(createdAt) / 1000) }
}

struct Ingredient: Codable, Hashable {
    let item: String
    /// What the app shows. Metric when a conversion applied (e.g. "180 g").
    let amount: String?
    /// The amount as the creator stated it, only present when it was converted (e.g. "1 1/2 cups").
    let original: String?
    let note: String?
}

/// One line of a step as the server splits it for reading: a sentence ("p") or a bullet point ("li").
struct StepBlock: Codable, Hashable {
    let type: String
    let text: String
}

struct RecipeStep: Codable, Hashable {
    let title: String?
    let detail: String?
    let minutes: Int?
    let blocks: [StepBlock]?
}

struct RecipeSource: Codable, Hashable {
    let url: String?
    let platform: String?
    let author: String?
    let thumbnail: String?
}

struct UsedSources: Codable, Hashable {
    let video: Bool?
    let caption: Bool?
    let text: Bool?
}

struct RecipeFailure: Codable, Hashable {
    let code: String
    let message: String
}

/// Full record. Comes from GET /recipes/:id.
struct Recipe: Codable, Identifiable, Hashable {
    let id: String
    let status: ImportStatus
    let createdAt: Int
    let source: RecipeSource?
    let used: UsedSources?
    let title: String?
    let description: String?
    let category: String?
    let servings: String?
    /// How many servings the amounts are written for (the stepper's current value) and what the recipe was saved for.
    let servingsCount: Int?
    let servingsBase: Int?
    let prepMinutes: Int?
    let cookMinutes: Int?
    let ingredients: [Ingredient]?
    let steps: [RecipeStep]?
    let tips: [String]?
    let tags: [String]?
    let missingInfo: [String]?
    let error: RecipeFailure?

    enum CodingKeys: String, CodingKey {
        case id, status, source, used, title, description, category, servings, ingredients, steps, tips, tags, error
        case servingsCount = "servings_count"
        case servingsBase = "servings_base"
        case createdAt = "created_at"
        case prepMinutes = "prep_minutes"
        case cookMinutes = "cook_minutes"
        case missingInfo = "missing_info"
    }

    /// Plain-text version for the share sheet.
    var plainText: String {
        var lines: [String] = [title ?? "Recipe", ""]
        if let s = servings, !s.isEmpty { lines.append("Serves \(s)") }
        if let ing = ingredients, !ing.isEmpty {
            lines.append("")
            lines.append("INGREDIENTS")
            for i in ing {
                let amount = (i.amount ?? "").trimmingCharacters(in: .whitespaces)
                lines.append("- " + (amount.isEmpty ? i.item : "\(amount) \(i.item)"))
            }
        }
        if let steps, !steps.isEmpty {
            lines.append("")
            lines.append("METHOD")
            for (n, s) in steps.enumerated() {
                let head = (s.title ?? "").isEmpty ? "" : "\(s.title ?? ""): "
                lines.append("\(n + 1). \(head)\(s.detail ?? "")")
            }
        }
        if let url = source?.url { lines.append(""); lines.append(url) }
        return lines.joined(separator: "\n")
    }
}

/// Sweet vs savory, as labelled by the backend.
enum CategoryStyle {
    static func label(_ c: String?) -> String? {
        switch c {
        case "sweet": return "Sweet"
        case "savory": return "Savory"
        default: return nil
        }
    }

    static func icon(_ c: String?) -> String {
        c == "sweet" ? "birthday.cake.fill" : "fork.knife"
    }
}

/// Small helpers for how a source platform is shown.
enum PlatformStyle {
    static func label(_ p: String?) -> String {
        switch p {
        case "tiktok": return "TikTok"
        case "instagram": return "Instagram"
        case "web": return "Website"
        case "video": return "Video"
        case "text": return "Text"
        default: return "Recipe"
        }
    }

    static func icon(_ p: String?) -> String {
        switch p {
        case "tiktok": return "music.note"
        case "instagram": return "camera"
        case "web": return "globe"
        case "video": return "video.fill"
        case "text": return "text.alignleft"
        default: return "fork.knife"
        }
    }
}
