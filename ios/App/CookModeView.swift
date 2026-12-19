import SwiftUI

/// Full-screen, one step at a time, big text, screen stays awake. Swipe or tap to move on.
struct CookModeView: View {
    let recipe: Recipe
    @Environment(\.dismiss) private var dismiss
    @State private var index = 0
    @State private var showIngredients = false
    @State private var lookup: WordLookup?

    private var steps: [RecipeStep] { recipe.steps ?? [] }
    private var progress: CGFloat { steps.isEmpty ? 0 : CGFloat(index + 1) / CGFloat(steps.count) }
    private var isLast: Bool { index >= steps.count - 1 }

    var body: some View {
        ZStack {
            Theme.background.ignoresSafeArea()
            VStack(spacing: 0) {
                topBar
                TabView(selection: $index) {
                    ForEach(Array(steps.enumerated()), id: \.offset) { idx, step in
                        page(idx, step).tag(idx)
                    }
                }
                .tabViewStyle(.page(indexDisplayMode: .never))
                bottomBar
            }
            // its own sheet, apart from the ingredients one below, so both can be opened
            .sheet(item: $lookup) { WordMeaningSheet(lookup: $0, recipeTitle: recipe.title ?? "") }
        }
        .sheet(isPresented: $showIngredients) { ingredientsSheet }
        .onAppear { UIApplication.shared.isIdleTimerDisabled = true }
        .onDisappear { UIApplication.shared.isIdleTimerDisabled = false }
        .onChange(of: index) { _ in Haptics.select() }
    }

    // MARK: Pieces

    private var topBar: some View {
        VStack(spacing: 14) {
            HStack {
                Button {
                    dismiss()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 16, weight: .bold))
                        .foregroundStyle(Theme.ink)
                        .frame(width: 40, height: 40)
                        .background(Theme.card, in: Circle())
                        .shadow(color: .black.opacity(0.08), radius: 6, y: 3)
                }
                .buttonStyle(PressableStyle())
                Spacer()
                Text("Step \(index + 1) of \(steps.count)")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Theme.inkSoft)
                    .contentTransition(.numericText())
                Spacer()
                Button {
                    showIngredients = true
                } label: {
                    Image(systemName: "list.bullet")
                        .font(.system(size: 16, weight: .bold))
                        .foregroundStyle(Theme.ink)
                        .frame(width: 40, height: 40)
                        .background(Theme.card, in: Circle())
                        .shadow(color: .black.opacity(0.08), radius: 6, y: 3)
                }
                .buttonStyle(PressableStyle())
            }
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Theme.inkSoft.opacity(0.18))
                    Capsule()
                        .fill(LinearGradient(colors: [Theme.accent, Theme.saffron], startPoint: .leading, endPoint: .trailing))
                        .frame(width: geo.size.width * progress)
                }
            }
            .frame(height: 6)
            .animation(.spring(response: 0.5, dampingFraction: 0.85), value: index)
        }
        .padding(.horizontal, 22)
        .padding(.top, 12)
    }

    private func page(_ idx: Int, _ step: RecipeStep) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Text("\(idx + 1)")
                    .font(Theme.serif(76))
                    .foregroundStyle(Theme.accent.opacity(0.9))
                if let t = step.title, !t.isEmpty {
                    Text(t).font(Theme.serif(32)).foregroundStyle(Theme.ink)
                }
                if let d = step.detail, !d.isEmpty {
                    StepBody(step: step) { lookup = $0 }
                }
                if let m = step.minutes, m > 0 {
                    StepTimerView(minutes: m)
                }
            }
            .padding(.horizontal, 28)
            .padding(.top, 28)
            .padding(.bottom, 40)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var bottomBar: some View {
        HStack(spacing: 12) {
            Button {
                withAnimation(.spring(response: 0.45, dampingFraction: 0.85)) { index = max(0, index - 1) }
            } label: {
                Image(systemName: "chevron.left")
                    .font(.system(size: 18, weight: .bold))
                    .foregroundStyle(index == 0 ? Theme.inkSoft.opacity(0.4) : Theme.ink)
                    .frame(width: 58, height: 58)
                    .background(Theme.card, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                    .shadow(color: .black.opacity(0.08), radius: 8, y: 4)
            }
            .buttonStyle(PressableStyle())
            .disabled(index == 0)

            Button {
                if isLast {
                    Haptics.success()
                    dismiss()
                } else {
                    withAnimation(.spring(response: 0.45, dampingFraction: 0.85)) { index += 1 }
                }
            } label: {
                HStack(spacing: 8) {
                    Text(isLast ? "Done, enjoy!" : "Next step").fontWeight(.bold)
                    Image(systemName: isLast ? "checkmark" : "chevron.right")
                }
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity)
                .frame(height: 58)
                .background(
                    LinearGradient(colors: [isLast ? Theme.sage : Theme.accent, (isLast ? Theme.sage : Theme.accent).opacity(0.85)], startPoint: .leading, endPoint: .trailing),
                    in: RoundedRectangle(cornerRadius: 20, style: .continuous)
                )
                .shadow(color: (isLast ? Theme.sage : Theme.accent).opacity(0.35), radius: 12, x: 0, y: 6)
            }
            .buttonStyle(PressableStyle())
            .animation(.easeInOut(duration: 0.25), value: isLast)
        }
        .padding(.horizontal, 22)
        .padding(.vertical, 14)
    }

    private var ingredientsSheet: some View {
        NavigationStack {
            List {
                ForEach(Array((recipe.ingredients ?? []).enumerated()), id: \.offset) { _, ing in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        if let a = ing.amount, !a.isEmpty { Text(a).fontWeight(.bold).foregroundStyle(Theme.accent) }
                        Text(ing.item)
                        if let n = ing.note, !n.isEmpty { Text(n).font(.footnote).foregroundStyle(Theme.inkSoft) }
                    }
                }
            }
            .navigationTitle("Ingredients")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { showIngredients = false } } }
        }
        .presentationDetents([.medium, .large])
    }
}

/// A countdown for a step that has a time. It runs while the screen is on, and cook mode keeps the screen awake.
struct StepTimerView: View {
    let minutes: Int
    @State private var remaining: Int
    @State private var running = false
    @State private var ticker = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    init(minutes: Int) {
        self.minutes = minutes
        _remaining = State(initialValue: max(1, minutes) * 60)
    }

    private var total: Int { max(1, minutes) * 60 }
    private var finished: Bool { remaining == 0 }

    private var label: String {
        if remaining >= 3600 {
            return String(format: "%d:%02d:%02d", remaining / 3600, (remaining % 3600) / 60, remaining % 60)
        }
        return String(format: "%d:%02d", remaining / 60, remaining % 60)
    }

    private var caption: String {
        if finished { return "Tap to start again" }
        if running { return "Counting down" }
        return remaining == total ? "\(minutes) min for this step" : "Paused"
    }

    var body: some View {
        HStack(spacing: 14) {
            Button { toggle() } label: {
                Image(systemName: finished ? "arrow.counterclockwise" : (running ? "pause.fill" : "play.fill"))
                    .font(.system(size: 20, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 52, height: 52)
                    .background(finished ? Theme.sage : Theme.saffron, in: Circle())
            }
            .buttonStyle(PressableStyle())

            VStack(alignment: .leading, spacing: 2) {
                Text(finished ? "Time's up" : label)
                    .font(.system(size: 32, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(Theme.ink)
                Text(caption).font(.footnote).foregroundStyle(Theme.inkSoft)
            }
            Spacer(minLength: 0)

            if remaining != total && !finished {
                Button { reset() } label: {
                    Image(systemName: "arrow.counterclockwise")
                        .font(.system(size: 15, weight: .bold))
                        .foregroundStyle(Theme.inkSoft)
                        .frame(width: 40, height: 40)
                        .background(Theme.inkSoft.opacity(0.12), in: Circle())
                }
                .buttonStyle(PressableStyle())
            }
        }
        .padding(16)
        .background(Theme.saffron.opacity(0.14), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .onReceive(ticker) { _ in tick() }
    }

    private func toggle() {
        Haptics.light()
        if finished {
            remaining = total
            running = false
            return
        }
        running.toggle()
    }

    private func reset() {
        Haptics.light()
        running = false
        remaining = total
    }

    private func tick() {
        guard running, remaining > 0 else { return }
        remaining -= 1
        if remaining == 0 {
            running = false
            Haptics.success()
        }
    }
}
