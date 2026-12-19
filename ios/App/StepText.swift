import SwiftUI

// Cook mode text: short lines and real lists instead of one big paragraph, amounts picked out in colour,
// and press-and-hold on any word to see what it means in this step.

/// Lays its children out like words in a paragraph: left to right, wrapping to the next line.
struct FlowLayout: Layout {
    var spacing: CGFloat = 6
    var lineSpacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0
        var widest: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x > 0, x + size.width > maxWidth {
                y += rowHeight + lineSpacing
                x = 0
                rowHeight = 0
            }
            x += size.width
            widest = max(widest, x)
            x += spacing
            rowHeight = max(rowHeight, size.height)
        }
        return CGSize(width: widest, height: y + rowHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX
        var y = bounds.minY
        var rowHeight: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x > bounds.minX, x + size.width > bounds.maxX {
                y += rowHeight + lineSpacing
                x = bounds.minX
                rowHeight = 0
            }
            view.place(at: CGPoint(x: x, y: y), anchor: .topLeading, proposal: ProposedViewSize(size))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
    }
}

/// What the user pressed and held, and the step it was in (the step gives the word its meaning).
struct WordLookup: Identifiable {
    let id = UUID()
    let word: String
    let step: String
}

/// One step as short lines and bullet points. `blocks` come from the server; an older server sends none,
/// so then the whole text is shown as it was.
struct StepBody: View {
    let step: RecipeStep
    let onLookup: (WordLookup) -> Void

    private var blocks: [StepBlock] {
        if let b = step.blocks, !b.isEmpty { return b }
        return [StepBlock(type: "p", text: step.detail ?? "")]
    }

    /// Lines that are an action of their own (not a lead-in ending in a colon, not a bullet), counted only to tell
    /// whether the step has two or more of them; then each one is shown as its own separated chunk.
    private var actionNumbers: [Int: Int] {
        var result: [Int: Int] = [:]
        var n = 0
        for (i, b) in blocks.enumerated() where b.type == "p" && !b.text.hasSuffix(":") {
            n += 1
            result[i] = n
        }
        return n >= 2 ? result : [:]
    }

    var body: some View {
        let numbers = actionNumbers
        VStack(alignment: .leading, spacing: 26) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { index, block in
                if block.type == "li" {
                    HStack(alignment: .top, spacing: 12) {
                        Circle()
                            .fill(Theme.accent)
                            .frame(width: 8, height: 8)
                            .padding(.top, 15)
                        WordFlow(text: block.text) { onLookup(WordLookup(word: $0, step: step.detail ?? block.text)) }
                    }
                    .padding(.leading, 17)
                } else if numbers[index] != nil {
                    // each action in a multi-action step sits in its own chunk with a thin accent line beside it
                    HStack(alignment: .top, spacing: 14) {
                        RoundedRectangle(cornerRadius: 2)
                            .fill(Theme.accent.opacity(0.55))
                            .frame(width: 3)
                        WordFlow(text: block.text) { onLookup(WordLookup(word: $0, step: step.detail ?? block.text)) }
                    }
                    .fixedSize(horizontal: false, vertical: true)
                } else {
                    WordFlow(text: block.text) { onLookup(WordLookup(word: $0, step: step.detail ?? block.text)) }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// A line of text where every word can be pressed and held. Amounts ("3 tbsp", "200 g", "180°C") stand out.
struct WordFlow: View {
    let text: String
    let onLookup: (String) -> Void
    @State private var pressed: Int?

    private static let units: Set<String> = [
        "g", "kg", "ml", "l", "dl", "cl", "tbsp", "tsp", "cup", "cups", "oz", "lb",
        "tablespoon", "tablespoons", "teaspoon", "teaspoons", "pinch", "cloves", "clove",
    ]

    private var tokens: [(text: String, isAmount: Bool)] {
        var result: [(text: String, isAmount: Bool)] = []
        var previousWasAmount = false
        for part in text.split(whereSeparator: { $0 == " " || $0 == "\n" }) {
            let token = String(part)
            let hasNumber = token.contains { $0.isNumber || "½¼¾⅓⅔⅛⅜⅝⅞".contains($0) }
            let bare = token.trimmingCharacters(in: CharacterSet.letters.inverted).lowercased()
            let isUnit = previousWasAmount && Self.units.contains(bare)
            let amount = hasNumber || isUnit
            result.append((text: token, isAmount: amount))
            previousWasAmount = hasNumber
        }
        return result
    }

    var body: some View {
        FlowLayout(spacing: 2, lineSpacing: 6) {
            ForEach(Array(tokens.enumerated()), id: \.offset) { index, token in
                Text(token.text)
                    .font(.system(size: 23, weight: token.isAmount ? .semibold : .regular, design: .rounded))
                    .foregroundStyle(token.isAmount ? Theme.accent : Theme.ink.opacity(0.92))
                    .padding(.horizontal, 2)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(Theme.accent.opacity(pressed == index ? 0.3 : 0))
                    )
                    .contentShape(Rectangle())
                    .onLongPressGesture(
                        minimumDuration: 0.4,
                        maximumDistance: 12,
                        perform: { lookUp(token.text) },
                        onPressingChanged: { down in
                            if down { pressed = index } else if pressed == index { pressed = nil }
                        }
                    )
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func lookUp(_ token: String) {
        let word = token.trimmingCharacters(in: CharacterSet.letters.inverted)
        // numbers and amounts have nothing to look up
        guard !word.isEmpty, word.rangeOfCharacter(from: .decimalDigits) == nil else { return }
        Haptics.light()
        onLookup(word)
    }
}

/// Remembers answers for this session so the same word is not asked for twice.
enum WordMeaningCache {
    private static var answers: [String: String] = [:]
    static func key(word: String, step: String) -> String { word.lowercased() + "|" + String(step.hashValue) }
    static func get(_ key: String) -> String? { answers[key] }
    static func set(_ key: String, _ value: String) { answers[key] = value }
}

/// The sheet that slides up with the explanation.
struct WordMeaningSheet: View {
    let lookup: WordLookup
    let recipeTitle: String
    @State private var meaning: String?
    @State private var problem: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(lookup.word)
                .font(Theme.serif(32))
                .foregroundStyle(Theme.ink)
            if let meaning {
                Text(meaning)
                    .font(.system(size: 20, weight: .regular, design: .rounded))
                    .lineSpacing(4)
                    .foregroundStyle(Theme.ink.opacity(0.92))
                    .fixedSize(horizontal: false, vertical: true)
            } else if let problem {
                Label(problem, systemImage: "exclamationmark.triangle.fill")
                    .font(.subheadline)
                    .foregroundStyle(.orange)
                Button("Try again") { Task { await load() } }
                    .font(.subheadline.weight(.semibold))
            } else {
                HStack(spacing: 12) {
                    SpinnerRing(size: 22, lineWidth: 3)
                    Text("Looking it up…").foregroundStyle(Theme.inkSoft)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Theme.background.ignoresSafeArea())
        .presentationDetents([.height(260), .medium])
        .task { await load() }
    }

    private func load() async {
        meaning = nil
        problem = nil
        let key = WordMeaningCache.key(word: lookup.word, step: lookup.step)
        if let hit = WordMeaningCache.get(key) {
            meaning = hit
            return
        }
        do {
            let answer = try await APIClient.shared.define(word: lookup.word, step: lookup.step, title: recipeTitle)
            WordMeaningCache.set(key, answer)
            meaning = answer
        } catch {
            problem = "Couldn't look that up. Check your connection and try again."
        }
    }
}
