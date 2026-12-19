import SwiftUI

struct RecipeDetailView: View {
    let id: String
    @State private var recipe: Recipe?          // as saved
    @State private var displayed: Recipe?       // what is on screen: the saved recipe, or a rescaled copy of it
    @State private var servingsTarget: Int?     // what the stepper shows
    @State private var scaledCache: [Int: Recipe] = [:]
    @State private var errorMessage: String?
    @State private var checked: Set<Int> = []
    @State private var doneSteps: Set<Int> = []
    @State private var cooking = false

    private let heroHeight: CGFloat = 320

    var body: some View {
        ZStack {
            Theme.background.ignoresSafeArea()
            if let r = displayed ?? recipe {
                ScrollView {
                    VStack(spacing: 0) {
                        hero(r)
                        sheet(r)
                    }
                }
                .coordinateSpace(name: "scroll")
                .ignoresSafeArea(edges: .top)
            } else if let e = errorMessage {
                Text(e).foregroundStyle(.red).padding()
            } else {
                SpinnerRing()
            }
        }
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(.hidden, for: .navigationBar)
        .toolbarColorScheme(.dark, for: .navigationBar)
        .toolbar {
            if let r = displayed ?? recipe, r.status == .done {
                ToolbarItem(placement: .navigationBarTrailing) {
                    ShareLink(item: r.plainText) { Image(systemName: "square.and.arrow.up") }
                }
            }
        }
        .fullScreenCover(isPresented: $cooking) {
            if let r = displayed ?? recipe { CookModeView(recipe: r) }
        }
        .animation(.easeOut(duration: 0.35), value: displayed ?? recipe)
        .task { await load() }
        .task(id: servingsTarget) { await showScaled() }
    }

    private func load() async {
        do {
            let r = try await APIClient.shared.recipe(id: id)
            recipe = r
            displayed = r
            servingsTarget = r.servingsCount
        } catch { errorMessage = error.localizedDescription }
    }

    // MARK: Servings

    private let servingsRange = 1...48

    /// True while the stepper shows a number whose amounts have not arrived yet.
    private var scalingPending: Bool {
        guard let target = servingsTarget else { return false }
        return displayed?.servingsCount != target
    }

    private func change(servingsTo n: Int) {
        guard servingsRange.contains(n), n != servingsTarget else { return }
        Haptics.select()
        withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) { servingsTarget = n }
    }

    /// Runs whenever the stepper changes. Waits a moment so several quick taps make one request, and remembers
    /// every number already fetched. The server does the maths, so the list and the steps always agree.
    private func showScaled() async {
        guard let base = recipe, let n = servingsTarget else { return }
        if n == base.servingsCount { displayed = base; return }
        if let cached = scaledCache[n] { displayed = cached; return }
        try? await Task.sleep(nanoseconds: 250_000_000)
        if Task.isCancelled { return }
        do {
            let r = try await APIClient.shared.recipe(id: id, servings: n)
            scaledCache[n] = r
            if !Task.isCancelled { displayed = r }
        } catch {
            if Task.isCancelled { return }
            Haptics.warning()
            servingsTarget = displayed?.servingsCount // couldn't rescale: go back to what is shown
        }
    }

    // MARK: Hero

    /// Stretches when you pull down past the top.
    private func hero(_ r: Recipe) -> some View {
        GeometryReader { geo in
            let minY = geo.frame(in: .named("scroll")).minY
            let stretch = max(0, minY)
            ZStack(alignment: .bottom) {
                HeroImage(urlString: r.source?.thumbnail, seed: r.id)
                    .frame(width: geo.size.width, height: heroHeight + stretch)
                    .clipped()
                LinearGradient(colors: [.black.opacity(0.35), .clear, .black.opacity(0.35)], startPoint: .top, endPoint: .bottom)
            }
            .frame(height: heroHeight + stretch)
            .offset(y: -stretch)
        }
        .frame(height: heroHeight)
    }

    // MARK: Sheet content

    private func sheet(_ r: Recipe) -> some View {
        VStack(alignment: .leading, spacing: 28) {
            switch r.status {
            case .processing:
                HStack(spacing: 12) { SpinnerRing(size: 24, lineWidth: 3); Text("Still importing…").foregroundStyle(Theme.inkSoft) }
            case .failed:
                Label(r.error?.message ?? "Import failed.", systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
            case .done:
                titleBlock(r)
                cookButton(r)
                Group {
                    if let ing = r.ingredients, !ing.isEmpty { ingredientsBlock(ing) }
                    if let steps = r.steps, !steps.isEmpty { stepsBlock(steps) }
                    if let tips = r.tips, !tips.isEmpty { tipsBlock(tips) }
                }
                .opacity(scalingPending ? 0.45 : 1)
                .animation(.easeOut(duration: 0.2), value: scalingPending)
                if let missing = r.missingInfo, !missing.isEmpty { missingBlock(missing) }
            }
            if let s = r.source?.url, let url = URL(string: s) {
                Link(destination: url) { Label("Open original post", systemImage: "arrow.up.right.square") }
                    .font(.subheadline.weight(.semibold))
            }
        }
        .padding(.horizontal, 22)
        .padding(.top, 26)
        .padding(.bottom, 60)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.background, in: RoundedRectangle(cornerRadius: 32, style: .continuous))
        .offset(y: -32)
        .padding(.bottom, -32)
    }

    private func titleBlock(_ r: Recipe) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(r.title ?? "Untitled recipe")
                .font(Theme.serif(32))
                .foregroundStyle(Theme.ink)
            if let a = r.source?.author, !a.isEmpty {
                Text("by \(a)").font(.subheadline).foregroundStyle(Theme.inkSoft)
            }
            if let d = r.description, !d.isEmpty {
                Text(d).foregroundStyle(Theme.ink.opacity(0.85))
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 120), spacing: 8, alignment: .leading)], alignment: .leading, spacing: 8) {
                if let label = CategoryStyle.label(r.category) {
                    Chip(icon: CategoryStyle.icon(r.category), text: label, tint: r.category == "sweet" ? Color(hex: 0xD6456B) : Theme.sage)
                }
                if r.servingsBase != nil, r.servingsCount != nil {
                    servingsStepper
                } else if let s = r.servings, !s.isEmpty {
                    Chip(icon: "person.2.fill", text: "Serves \(s)")
                }
                if let p = r.prepMinutes { Chip(icon: "clock", text: "Prep \(p) min", tint: Theme.sage) }
                if let c = r.cookMinutes { Chip(icon: "flame.fill", text: "Cook \(c) min", tint: Theme.saffron) }
                if let p = r.prepMinutes, let c = r.cookMinutes { Chip(icon: "hourglass", text: "Total \(p + c) min", tint: Theme.inkSoft) }
            }
            if r.servingsBase != nil, (r.servings ?? "").lowercased().contains("estimated") {
                Label("Servings are estimated from the amounts", systemImage: "info.circle")
                    .font(.caption).foregroundStyle(Theme.inkSoft)
            }
            if let used = r.used { sourcesLine(used) }
        }
        .appear()
    }

    private var servingsStepper: some View {
        let n = servingsTarget ?? displayed?.servingsCount ?? 1
        return HStack(spacing: 0) {
            Button { change(servingsTo: n - 1) } label: {
                Image(systemName: "minus").font(.footnote.weight(.bold)).frame(width: 40, height: 36).contentShape(Rectangle())
            }
            .disabled(n <= servingsRange.lowerBound)
            VStack(spacing: 0) {
                Text("\(n)").font(.subheadline.weight(.bold)).contentTransition(.numericText())
                Text(n == 1 ? "serving" : "servings").font(.caption2)
            }
            .frame(minWidth: 58)
            Button { change(servingsTo: n + 1) } label: {
                Image(systemName: "plus").font(.footnote.weight(.bold)).frame(width: 40, height: 36).contentShape(Rectangle())
            }
            .disabled(n >= servingsRange.upperBound)
        }
        .buttonStyle(.plain)
        .foregroundStyle(Theme.accent)
        .background(Theme.accent.opacity(0.12), in: Capsule())
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Servings, \(n)")
        .accessibilityAdjustableAction { direction in
            change(servingsTo: direction == .increment ? n + 1 : n - 1)
        }
    }

    private func sourcesLine(_ used: UsedSources) -> some View {
        var parts: [String] = []
        if used.video == true { parts.append("video") }
        if used.caption == true { parts.append("caption") }
        if used.text == true { parts.append("your text") }
        return Group {
            if !parts.isEmpty {
                Label("Read from the " + parts.joined(separator: " + "), systemImage: "sparkles")
                    .font(.caption)
                    .foregroundStyle(Theme.inkSoft)
            }
        }
    }

    private func cookButton(_ r: Recipe) -> some View {
        Button {
            Haptics.light()
            cooking = true
        } label: {
            HStack(spacing: 10) {
                Image(systemName: "play.fill")
                Text("Start cooking").fontWeight(.bold)
            }
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 16)
            .background(
                LinearGradient(colors: [Theme.accent, Theme.accent.opacity(0.85)], startPoint: .leading, endPoint: .trailing),
                in: RoundedRectangle(cornerRadius: 20, style: .continuous)
            )
            .shadow(color: Theme.accent.opacity(0.35), radius: 12, x: 0, y: 6)
        }
        .buttonStyle(PressableStyle())
        .disabled((r.steps ?? []).isEmpty)
        .appear(delay: 0.08)
    }

    // MARK: Ingredients

    private func ingredientsBlock(_ items: [Ingredient]) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Ingredients").font(Theme.serif(24)).foregroundStyle(Theme.ink)
                Spacer()
                if !checked.isEmpty {
                    Button {
                        Haptics.light()
                        withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) { checked.removeAll() }
                    } label: {
                        Text("Reset").font(.footnote.weight(.semibold)).foregroundStyle(Theme.accent)
                    }
                    .buttonStyle(.plain)
                }
                Text("\(checked.count)/\(items.count)")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(Theme.inkSoft)
                    .contentTransition(.numericText())
            }
            VStack(spacing: 0) {
                ForEach(Array(items.enumerated()), id: \.offset) { idx, ing in
                    ingredientRow(idx, ing)
                    if idx < items.count - 1 { Divider().padding(.leading, 46) }
                }
            }
            .padding(.vertical, 6)
            .padding(.horizontal, 14)
            .cardStyle()
        }
        .appear(delay: 0.12)
    }

    private func ingredientRow(_ idx: Int, _ ing: Ingredient) -> some View {
        let done = checked.contains(idx)
        return Button {
            Haptics.select()
            withAnimation(.spring(response: 0.35, dampingFraction: 0.7)) {
                if done { checked.remove(idx) } else { checked.insert(idx) }
            }
        } label: {
            HStack(alignment: .top, spacing: 14) {
                Image(systemName: done ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(done ? Theme.accent : Theme.inkSoft.opacity(0.6))
                    .scaleEffect(done ? 1.12 : 1)
                VStack(alignment: .leading, spacing: 3) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        if let a = ing.amount, !a.isEmpty {
                            Text(a).fontWeight(.bold).foregroundStyle(Theme.accent)
                        }
                        Text(ing.item).foregroundStyle(Theme.ink)
                    }
                    .strikethrough(done)
                    .opacity(done ? 0.4 : 1)
                    if let o = ing.original, !o.isEmpty {
                        Text("was \(o)").font(.caption).foregroundStyle(Theme.inkSoft)
                    }
                    if let n = ing.note, !n.isEmpty {
                        Text(n).font(.footnote).foregroundStyle(Theme.inkSoft)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.vertical, 12)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: Steps

    private func stepsBlock(_ steps: [RecipeStep]) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Method").font(Theme.serif(24)).foregroundStyle(Theme.ink)
                Spacer()
                Text("Tap a step to tick it off").font(.caption).foregroundStyle(Theme.inkSoft)
            }
            ForEach(Array(steps.enumerated()), id: \.offset) { idx, step in
                let done = doneSteps.contains(idx)
                HStack(alignment: .top, spacing: 14) {
                    ZStack {
                        Circle().fill(done ? Theme.sage : Theme.accent).frame(width: 34, height: 34)
                        if done {
                            Image(systemName: "checkmark").font(.system(size: 15, weight: .bold)).foregroundStyle(.white)
                        } else {
                            Text("\(idx + 1)").font(Theme.serif(17)).foregroundStyle(.white)
                        }
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        if let t = step.title, !t.isEmpty {
                            Text(t).font(.headline).foregroundStyle(Theme.ink)
                        }
                        if let d = step.detail, !d.isEmpty {
                            Text(d).foregroundStyle(Theme.ink.opacity(0.88)).fixedSize(horizontal: false, vertical: true)
                        }
                        if let m = step.minutes {
                            Chip(icon: "timer", text: "\(m) min", tint: Theme.saffron).padding(.top, 2)
                        }
                    }
                    Spacer(minLength: 0)
                }
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
                .cardStyle(radius: 22)
                .opacity(done ? 0.55 : 1)
                .contentShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
                .onTapGesture {
                    Haptics.select()
                    withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) {
                        if done { doneSteps.remove(idx) } else { doneSteps.insert(idx) }
                    }
                }
                .appear(delay: 0.03)
            }
        }
    }

    // MARK: Tips and gaps

    private func tipsBlock(_ tips: [String]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("Tips", systemImage: "lightbulb.fill").font(.headline).foregroundStyle(Theme.saffron)
            ForEach(tips, id: \.self) { Text($0).foregroundStyle(Theme.ink.opacity(0.9)) }
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.saffron.opacity(0.14), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .appear()
    }

    private func missingBlock(_ items: [String]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Not stated in the source").font(.subheadline.weight(.semibold)).foregroundStyle(Theme.inkSoft)
            ForEach(items, id: \.self) { Text("• \($0)").font(.footnote).foregroundStyle(Theme.inkSoft) }
        }
    }
}
