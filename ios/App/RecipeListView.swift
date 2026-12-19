import SwiftUI

enum RecipeFilter: String, CaseIterable, Identifiable {
    case all, savory, sweet
    var id: String { rawValue }

    var title: String {
        switch self {
        case .all: return "All"
        case .savory: return "Savory"
        case .sweet: return "Sweet"
        }
    }

    var icon: String {
        switch self {
        case .all: return "square.grid.2x2.fill"
        case .savory: return "fork.knife"
        case .sweet: return "birthday.cake.fill"
        }
    }

    /// Processing recipes show everywhere (their category isn't known yet).
    /// Failed ones and old recipes without a category only show under All.
    func includes(_ item: RecipeSummary) -> Bool {
        switch self {
        case .all: return true
        case .savory: return item.status == .processing || (item.status == .done && item.category == "savory")
        case .sweet: return item.status == .processing || (item.status == .done && item.category == "sweet")
        }
    }
}

@MainActor
final class RecipeListModel: ObservableObject {
    @Published var items: [RecipeSummary] = []
    @Published var errorMessage: String?
    @Published var loaded = false

    var hasProcessing: Bool { items.contains { $0.status == .processing } }

    func refresh() async {
        guard Config.isConfigured else { return }
        do {
            items = try await APIClient.shared.recipes()
            errorMessage = nil
        } catch is CancellationError {
            // view went away; ignore
        } catch {
            errorMessage = error.localizedDescription
        }
        loaded = true
    }

    func delete(_ item: RecipeSummary) async {
        withAnimation(.spring(response: 0.45, dampingFraction: 0.85)) {
            items.removeAll { $0.id == item.id }
        }
        do { try await APIClient.shared.delete(id: item.id) } catch { errorMessage = error.localizedDescription }
    }
}

struct RecipeListView: View {
    @StateObject private var model = RecipeListModel()
    @State private var showImport = false
    @Environment(\.dismiss) private var dismiss
    @State private var filter: RecipeFilter = .all
    @State private var query = ""
    @Namespace private var filterNamespace
    @Environment(\.scenePhase) private var scenePhase
    @State private var showSettings = false
    @State private var configTick = 0

    private var trimmedQuery: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var visibleItems: [RecipeSummary] {
        model.items.filter { item in
            guard filter.includes(item) else { return false }
            guard !trimmedQuery.isEmpty else { return true }
            return item.title?.localizedCaseInsensitiveContains(trimmedQuery) == true
        }
    }

    private func count(_ f: RecipeFilter) -> Int {
        model.items.filter { $0.status == .done && (f == .all || $0.category == f.rawValue) }.count
    }

    var body: some View {
        NavigationStack {
            ZStack(alignment: .bottomTrailing) {
                Theme.background.ignoresSafeArea()
                if Config.isConfigured { content } else { notConfigured }
                if Config.isConfigured { addButton }
            }
            .toolbar(.hidden, for: .navigationBar)
            .navigationDestination(for: RecipeSummary.self) { RecipeDetailView(id: $0.id) }
            .sheet(isPresented: $showImport) {
                ImportSheet { await model.refresh() }
            }
            .sheet(isPresented: $showSettings, onDismiss: {
                configTick += 1
                Task { await model.refresh() }
            }) { SettingsView() }
            .id(configTick)
        }
        // Reload on launch and whenever the app returns to the foreground
        // (that is when a recipe imported from the share sheet shows up).
        .task(id: scenePhase) {
            guard scenePhase == .active else { return }
            await model.refresh()
            // While something is importing, keep polling every few seconds.
            while !Task.isCancelled && model.hasProcessing {
                try? await Task.sleep(nanoseconds: 3_000_000_000)
                await model.refresh()
            }
        }
    }

    // MARK: Content

    private var content: some View {
        ScrollView {
            LazyVStack(spacing: 20) {
                header
                if let msg = model.errorMessage {
                    Text(msg).font(.footnote).foregroundStyle(.red).frame(maxWidth: .infinity, alignment: .leading)
                }
                if model.items.count > 2 { searchBar }
                if !model.items.isEmpty { filterBar }
                if model.items.isEmpty && model.loaded {
                    emptyState.appear(delay: 0.1)
                } else if visibleItems.isEmpty && model.loaded {
                    filterEmptyState
                }
                ForEach(Array(visibleItems.enumerated()), id: \.element.id) { index, item in
                    NavigationLink(value: item) {
                        RecipeCard(item: item)
                    }
                    .buttonStyle(PressableStyle())
                    .contextMenu {
                        Button(role: .destructive) { Task { await model.delete(item) } } label: {
                            Label("Delete", systemImage: "trash")
                        }
                    }
                    .appear(delay: min(Double(index), 6) * 0.05)
                    .transition(.asymmetric(insertion: .scale(scale: 0.92).combined(with: .opacity), removal: .opacity))
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 8)
            .padding(.bottom, 120)
            .animation(.spring(response: 0.5, dampingFraction: 0.85), value: visibleItems)
        }
        .scrollDismissesKeyboard(.interactively)
        .refreshable { await model.refresh() }
    }

    private var searchBar: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass").foregroundStyle(Theme.inkSoft)
            TextField("Search your recipes", text: $query)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.search)
                .foregroundStyle(Theme.ink)
            if !query.isEmpty {
                Button { query = "" } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(Theme.inkSoft.opacity(0.7))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(Theme.card, in: Capsule())
        .shadow(color: .black.opacity(0.06), radius: 10, x: 0, y: 4)
        .appear(delay: 0.03)
    }

    private var header: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Recipes")
                    .font(Theme.serif(40))
                    .foregroundStyle(Theme.ink)
                Text(subtitle)
                    .font(.subheadline)
                    .foregroundStyle(Theme.inkSoft)
                    .contentTransition(.opacity)
            }
            Spacer()
            Button {
                Haptics.light()
                showSettings = true
            } label: {
                Image(systemName: "gearshape.fill")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(Theme.inkSoft)
                    .frame(width: 44, height: 44)
                    .background(Theme.card, in: Circle())
                    .shadow(color: .black.opacity(0.06), radius: 8, x: 0, y: 3)
            }
            .buttonStyle(PressableStyle())
            .accessibilityLabel("Settings")
            .padding(.top, 6)
            Button {
                Haptics.light()
                dismiss()
            } label: {
                Image(systemName: "square.grid.2x2.fill")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(Theme.accent)
                    .frame(width: 44, height: 44)
                    .background(Theme.card, in: Circle())
                    .shadow(color: .black.opacity(0.06), radius: 8, x: 0, y: 3)
            }
            .buttonStyle(PressableStyle())
            .accessibilityLabel("All tools")
            .padding(.top, 6)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.top, 12)
        .padding(.bottom, 4)
    }

    private var subtitle: String {
        if !model.loaded { return " " }
        if model.items.isEmpty { return "Nothing saved yet" }
        let n = count(filter)
        switch filter {
        case .all: return n == 1 ? "1 recipe saved" : "\(n) recipes saved"
        case .savory: return n == 1 ? "1 savory recipe" : "\(n) savory recipes"
        case .sweet: return n == 1 ? "1 sweet recipe" : "\(n) sweet recipes"
        }
    }

    /// All / Savory / Sweet pills. The highlight slides between them.
    private var filterBar: some View {
        HStack(spacing: 6) {
            ForEach(RecipeFilter.allCases) { f in
                let selected = filter == f
                Button {
                    guard filter != f else { return }
                    Haptics.select()
                    withAnimation(.spring(response: 0.4, dampingFraction: 0.78)) { filter = f }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: f.icon).font(.system(size: 13, weight: .bold))
                        Text(f.title).font(.subheadline.weight(.semibold))
                        Text("\(count(f))")
                            .font(.caption.weight(.bold))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background((selected ? Color.white.opacity(0.25) : Theme.inkSoft.opacity(0.15)), in: Capsule())
                    }
                    .foregroundStyle(selected ? Color.white : Theme.inkSoft)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
                    .background {
                        if selected {
                            Capsule()
                                .fill(LinearGradient(colors: [Theme.accent, Theme.accent.opacity(0.85)], startPoint: .leading, endPoint: .trailing))
                                .shadow(color: Theme.accent.opacity(0.35), radius: 8, x: 0, y: 4)
                                .matchedGeometryEffect(id: "filterHighlight", in: filterNamespace)
                        }
                    }
                    .contentShape(Capsule())
                }
                .buttonStyle(PressableStyle())
            }
        }
        .padding(5)
        .background(Theme.card, in: Capsule())
        .shadow(color: .black.opacity(0.06), radius: 10, x: 0, y: 4)
        .appear(delay: 0.05)
    }

    private var filterEmptyState: some View {
        let searching = !trimmedQuery.isEmpty
        return VStack(spacing: 12) {
            ZStack {
                Circle().fill(Theme.accent.opacity(0.12)).frame(width: 96, height: 96)
                Image(systemName: searching ? "magnifyingglass" : filter.icon).font(.system(size: 38, weight: .semibold)).foregroundStyle(Theme.accent)
            }
            Text(searching ? "No matches for \"\(trimmedQuery)\"" : "No \(filter.title.lowercased()) recipes yet")
                .font(Theme.serif(21)).foregroundStyle(Theme.ink).multilineTextAlignment(.center)
            Text(searching ? "Check the spelling, or switch the filter above." : "New recipes are sorted automatically. Recipes saved before this feature appear under All.")
                .font(.subheadline)
                .foregroundStyle(Theme.inkSoft)
                .multilineTextAlignment(.center)
        }
        .padding(.top, 36)
        .padding(.horizontal, 12)
        .transition(.opacity)
    }

    private var addButton: some View {
        Button {
            Haptics.light()
            showImport = true
        } label: {
            Image(systemName: "plus")
                .font(.system(size: 24, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: 62, height: 62)
                .background(
                    LinearGradient(colors: [Theme.accent, Theme.accent.opacity(0.8)], startPoint: .topLeading, endPoint: .bottomTrailing),
                    in: Circle()
                )
                .shadow(color: Theme.accent.opacity(0.45), radius: 16, x: 0, y: 8)
        }
        .buttonStyle(PressableStyle())
        .padding(24)
    }

    private var emptyState: some View {
        VStack(spacing: 14) {
            ZStack {
                Circle().fill(Theme.accent.opacity(0.12)).frame(width: 110, height: 110)
                Image(systemName: "fork.knife").font(.system(size: 44, weight: .semibold)).foregroundStyle(Theme.accent)
            }
            Text("Your cookbook is empty").font(Theme.serif(22)).foregroundStyle(Theme.ink)
            Text("Open a recipe video on TikTok or Instagram, tap Share, and pick \"Save Recipe\". Or tap + to add a video or paste a link.")
                .font(.subheadline)
                .foregroundStyle(Theme.inkSoft)
                .multilineTextAlignment(.center)
        }
        .padding(.top, 50)
        .padding(.horizontal, 12)
    }

    private var notConfigured: some View {
        VStack(spacing: 14) {
            Image(systemName: "gearshape.2").font(.system(size: 44)).foregroundStyle(Theme.inkSoft)
            Text("Connect your Worker").font(Theme.serif(22)).foregroundStyle(Theme.ink)
            Text("Recipes are saved on a Cloudflare Worker you deploy yourself, using your own AI key. Add its address, token and key to get started.")
                .font(.subheadline).foregroundStyle(Theme.inkSoft).multilineTextAlignment(.center)
            Button("Open Settings") { showSettings = true }
                .buttonStyle(.borderedProminent)
                .tint(Theme.accent)
            Button("All tools") { dismiss() }
                .font(.subheadline)
        }
        .padding(32)
    }
}

// MARK: - Card

struct RecipeCard: View {
    let item: RecipeSummary

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            HeroImage(urlString: item.thumbnail, seed: item.id)
                .frame(height: 200)
                .frame(maxWidth: .infinity)
                .clipped()

            LinearGradient(colors: [.clear, .black.opacity(0.65)], startPoint: .center, endPoint: .bottom)

            switch item.status {
            case .processing: ProcessingOverlay()
            case .failed: failed
            case .done: done
            }
        }
        .frame(height: 200)
        .clipShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
        .contentShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
        .shadow(color: .black.opacity(0.12), radius: 16, x: 0, y: 8)
    }

    private var done: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(item.title ?? "Untitled recipe")
                .font(Theme.serif(24))
                .foregroundStyle(.white)
                .lineLimit(2)
                .multilineTextAlignment(.leading)
            HStack(spacing: 8) {
                if let label = CategoryStyle.label(item.category) {
                    badge(icon: CategoryStyle.icon(item.category), text: label)
                }
                badge(icon: PlatformStyle.icon(item.platform), text: PlatformStyle.label(item.platform))
                badge(icon: "clock", text: RelativeDateTimeFormatter().localizedString(for: item.createdDate, relativeTo: Date()))
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var failed: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label("Couldn't import", systemImage: "exclamationmark.triangle.fill")
                .font(.headline)
                .foregroundStyle(.white)
            Text(item.error ?? "Something went wrong.")
                .font(.footnote)
                .foregroundStyle(.white.opacity(0.85))
                .lineLimit(3)
                .multilineTextAlignment(.leading)
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.black.opacity(0.25))
    }

    private func badge(icon: String, text: String) -> some View {
        Label(text, systemImage: icon)
            .font(.caption.weight(.semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(.ultraThinMaterial, in: Capsule())
    }
}

/// Shown on a card while the backend is still working: a shimmering sheet with rotating status lines.
struct ProcessingOverlay: View {
    var body: some View {
        ZStack {
            Color.black.opacity(0.18).shimmer()
            VStack(spacing: 14) {
                SpinnerRing(size: 38, lineWidth: 4, color: .white)
                RotatingText(lines: [
                    "Reading the caption…",
                    "Watching the video…",
                    "Listening to the recipe…",
                    "Writing out every step…",
                ])
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.white)
                .frame(height: 22)
            }
        }
    }
}
