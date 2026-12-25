import SwiftUI
import UIKit
import WebKit

// The Browser tool's screen: address bar, tabs, starred sites, the shield (blocker) sheet, the "download this torrent?"
// prompt and the progress banner that slides in from the top (swipe it up to hide it; the torrent keeps downloading).

struct BrowserView: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var model = BrowserModel.shared
    @ObservedObject private var stars = StarStore.shared
    @State private var editing = false
    @State private var sheet: BrowserSheet?

    enum BrowserSheet: String, Identifiable {
        case tabs, stars, shield
        var id: String { rawValue }
    }

    var body: some View {
        ZStack {
            Theme.background.ignoresSafeArea()
            VStack(spacing: 0) {
                if let tab = model.currentTab {
                    TopBar(tab: tab, editing: $editing, close: { dismiss() }, openShield: { sheet = .shield })
                    TabContent(tab: tab)
                    BottomBar(tab: tab, tabCount: model.tabs.count, openStars: { sheet = .stars }, openTabs: { sheet = .tabs })
                }
            }
            VStack(spacing: 0) {
                if model.bannerVisible {
                    TorrentBanner(torrentID: model.trackedTorrentID) {
                        withAnimation(.easeIn(duration: 0.2)) { model.bannerVisible = false }
                    }
                    .padding(.horizontal, 12)
                    .padding(.top, 6)
                    .transition(.move(edge: .top).combined(with: .opacity))
                }
                Spacer()
            }
            VStack {
                Spacer()
                if let toast = model.toast {
                    ToastView(toast: toast) { model.dismissToast() }
                        .padding(.bottom, 74)
                        .padding(.horizontal, 16)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
        }
        .sheet(item: $sheet) { which in
            switch which {
            case .tabs:
                TabsSheet()
            case .stars:
                StarsSheet()
            case .shield:
                if let tab = model.currentTab { ShieldSheet(tab: tab) }
            }
        }
        .alert("Download this torrent?", isPresented: Binding(
            get: { model.torrentPrompt != nil },
            set: { if !$0 { model.torrentPrompt = nil } }
        ), presenting: model.torrentPrompt) { prompt in
            Button("Download") { model.confirmTorrent(prompt) }
            Button("Cancel", role: .cancel) { model.declineTorrent(prompt) }
        } message: { prompt in
            Text(prompt.name)
        }
        .onAppear {
            AdBlocker.shared.start()
            model.ensureTab()
        }
    }
}

// MARK: - Top bar

private struct TopBar: View {
    @ObservedObject var tab: BrowserTab
    @ObservedObject private var blocker = AdBlocker.shared
    @Binding var editing: Bool
    let close: () -> Void
    let openShield: () -> Void
    @ObservedObject private var model = BrowserModel.shared

    private var host: String? { tab.url?.host }
    private var blockingOn: Bool { !blocker.isPaused(host: host) }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Button(action: close) {
                    Image(systemName: "xmark")
                        .font(.system(size: 15, weight: .bold))
                        .foregroundStyle(Theme.inkSoft)
                        .frame(width: 40, height: 40)
                        .background(Theme.card, in: Circle())
                }
                .buttonStyle(PressableStyle())
                .accessibilityLabel("Close browser")

                HStack(spacing: 8) {
                    Image(systemName: tab.url?.scheme == "https" ? "lock.fill" : "globe")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(tab.url?.scheme == "https" ? Theme.sage : Theme.inkSoft)
                    AddressField(
                        displayText: BrowserURL.display(tab.url),
                        fullText: tab.url?.absoluteString ?? "",
                        placeholder: "Search or enter address",
                        isEditing: $editing,
                        onSubmit: { text in model.go(text) }
                    )
                    .frame(height: 40)
                    if editing {
                        Button("Cancel") { editing = false }
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(Theme.accent)
                    } else if tab.url != nil {
                        Button {
                            tab.isLoading ? tab.stop() : tab.reload()
                        } label: {
                            Image(systemName: tab.isLoading ? "xmark" : "arrow.clockwise")
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(Theme.inkSoft)
                                .frame(width: 28, height: 28)
                        }
                        .accessibilityLabel(tab.isLoading ? "Stop loading" : "Reload")
                    }
                }
                .padding(.horizontal, 12)
                .background(Theme.card, in: Capsule())

                Button(action: openShield) {
                    ZStack(alignment: .topTrailing) {
                        Image(systemName: blockingOn ? "shield.lefthalf.filled" : "shield.slash")
                            .font(.system(size: 17, weight: .semibold))
                            .foregroundStyle(blockingOn ? Theme.accent : Theme.inkSoft)
                            .frame(width: 40, height: 40)
                            .background(Theme.card, in: Circle())
                        if tab.blockedCount > 0 {
                            Text("\(min(tab.blockedCount, 99))")
                                .font(.system(size: 10, weight: .bold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 5)
                                .frame(minWidth: 16, minHeight: 16)
                                .background(Theme.accent, in: Capsule())
                                .offset(x: 4, y: -3)
                        }
                    }
                }
                .buttonStyle(PressableStyle())
                .accessibilityLabel("Blocker")
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)

            // Loading line
            GeometryReader { geo in
                Rectangle()
                    .fill(Theme.accent)
                    .frame(width: geo.size.width * CGFloat(tab.progress), height: 2)
                    .opacity(tab.isLoading ? 1 : 0)
                    .animation(.easeOut(duration: 0.2), value: tab.progress)
            }
            .frame(height: 2)
        }
        .background(Theme.background)
    }
}

/// A UIKit text field, so tapping the address selects all of it (the way every browser does).
private struct AddressField: UIViewRepresentable {
    let displayText: String
    let fullText: String
    let placeholder: String
    @Binding var isEditing: Bool
    let onSubmit: (String) -> Void

    func makeUIView(context: Context) -> UITextField {
        let field = UITextField()
        field.delegate = context.coordinator
        field.placeholder = placeholder
        field.keyboardType = .webSearch
        field.autocapitalizationType = .none
        field.autocorrectionType = .no
        field.spellCheckingType = .no
        field.returnKeyType = .go
        field.clearButtonMode = .whileEditing
        field.font = .systemFont(ofSize: 16, weight: .medium)
        field.textColor = UIColor { $0.userInterfaceStyle == .dark ? UIColor(hex: 0xF5EEE6) : UIColor(hex: 0x2A211B) }
        field.setContentHuggingPriority(.defaultLow, for: .horizontal)
        field.text = displayText
        return field
    }

    func updateUIView(_ field: UITextField, context: Context) {
        context.coordinator.parent = self
        if !field.isFirstResponder && field.text != displayText { field.text = displayText }
        if !isEditing && field.isFirstResponder { field.resignFirstResponder() }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject, UITextFieldDelegate {
        var parent: AddressField
        init(_ parent: AddressField) { self.parent = parent }

        func textFieldDidBeginEditing(_ field: UITextField) {
            parent.isEditing = true
            field.text = parent.fullText
            DispatchQueue.main.async { field.selectAll(nil) }
        }

        func textFieldDidEndEditing(_ field: UITextField) {
            parent.isEditing = false
        }

        func textFieldShouldReturn(_ field: UITextField) -> Bool {
            let text = field.text ?? ""
            field.resignFirstResponder()
            parent.onSubmit(text)
            return true
        }
    }
}

// MARK: - Page area

private struct WebViewHost: UIViewRepresentable {
    let webView: WKWebView
    func makeUIView(context: Context) -> WKWebView { webView }
    func updateUIView(_ uiView: WKWebView, context: Context) {}
}

private struct TabContent: View {
    @ObservedObject var tab: BrowserTab
    @ObservedObject private var model = BrowserModel.shared

    private var showStart: Bool { tab.url == nil && !tab.isLoading && tab.errorText == nil }

    var body: some View {
        ZStack {
            WebViewHost(webView: tab.webView)
            if showStart {
                StartPage { text in model.go(text) }
            }
            if let error = tab.errorText {
                VStack(spacing: 12) {
                    Image(systemName: "exclamationmark.triangle").font(.system(size: 34)).foregroundStyle(Theme.inkSoft)
                    Text("Couldn't open this page").font(Theme.serif(21))
                    Text(error).font(.subheadline).foregroundStyle(Theme.inkSoft).multilineTextAlignment(.center)
                    Button("Try again") { tab.reload() }
                        .font(.system(size: 16, weight: .semibold))
                        .padding(.horizontal, 20).padding(.vertical, 10)
                        .foregroundStyle(.white)
                        .background(Theme.accent, in: Capsule())
                }
                .padding(30)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Theme.background)
            }
        }
        .id(tab.id)
    }
}

private struct StartPage: View {
    @ObservedObject private var stars = StarStore.shared
    let open: (String) -> Void

    private let columns = Array(repeating: GridItem(.flexible(), spacing: 14), count: 4)

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Browser").font(Theme.serif(40))
                    Text("Search or type an address above.").font(.subheadline).foregroundStyle(Theme.inkSoft)
                }
                if stars.sites.isEmpty {
                    VStack(spacing: 8) {
                        Image(systemName: "star").font(.system(size: 28)).foregroundStyle(Theme.accent)
                        Text("No starred sites yet").font(Theme.serif(18))
                        Text("Tap the star at the bottom while you're on a page and it shows up here.")
                            .font(.subheadline).foregroundStyle(Theme.inkSoft).multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.top, 30)
                } else {
                    LazyVGrid(columns: columns, spacing: 18) {
                        ForEach(stars.sites) { site in
                            Button { open(site.url) } label: { SiteTile(site: site) }
                                .buttonStyle(PressableStyle())
                                .contextMenu {
                                    Button(role: .destructive) { stars.remove(site) } label: { Label("Remove star", systemImage: "star.slash") }
                                }
                        }
                    }
                }
            }
            .padding(20)
        }
        .background(Theme.background)
    }
}

private struct SiteTile: View {
    let site: StarredSite

    var body: some View {
        VStack(spacing: 7) {
            ZStack {
                RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Theme.gradient(for: BrowserURL.display(URL(string: site.url))))
                Text(String(site.title.first ?? "?").uppercased())
                    .font(Theme.serif(24))
                    .foregroundStyle(.white)
            }
            .frame(width: 58, height: 58)
            Text(site.title)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Theme.ink)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity)
    }
}

// MARK: - Bottom bar

private struct BottomBar: View {
    @ObservedObject var tab: BrowserTab
    @ObservedObject private var stars = StarStore.shared
    let tabCount: Int
    let openStars: () -> Void
    let openTabs: () -> Void

    private var starred: Bool { stars.contains(tab.url) }

    var body: some View {
        HStack {
            barButton("chevron.left", enabled: tab.canGoBack, label: "Back") { tab.goBack() }
            barButton("chevron.right", enabled: tab.canGoForward, label: "Forward") { tab.goForward() }
            barButton(starred ? "star.fill" : "star", enabled: tab.url != nil, label: starred ? "Remove star" : "Star this page", tint: starred ? Theme.saffron : nil) {
                guard let url = tab.url else { return }
                Haptics.light()
                stars.toggle(title: tab.title, url: url)
            }
            barButton("square.grid.2x2", enabled: true, label: "Starred sites", action: openStars)
            Button(action: openTabs) {
                ZStack {
                    RoundedRectangle(cornerRadius: 5, style: .continuous).stroke(Theme.ink, lineWidth: 2).frame(width: 22, height: 22)
                    Text("\(tabCount)").font(.system(size: 12, weight: .bold)).foregroundStyle(Theme.ink)
                }
                .frame(maxWidth: .infinity, minHeight: 44)
            }
            .accessibilityLabel("Tabs")
        }
        .padding(.horizontal, 8)
        .padding(.bottom, 2)
        .background(Theme.background.shadow(color: .black.opacity(0.06), radius: 6, x: 0, y: -2))
    }

    private func barButton(_ symbol: String, enabled: Bool, label: String, tint: Color? = nil, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 19, weight: .semibold))
                .foregroundStyle(tint ?? (enabled ? Theme.ink : Theme.inkSoft.opacity(0.4)))
                .frame(maxWidth: .infinity, minHeight: 44)
        }
        .disabled(!enabled)
        .accessibilityLabel(label)
    }
}

// MARK: - Messages

private struct ToastView: View {
    let toast: BrowserToast
    let dismiss: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Text(toast.text)
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(Theme.background)
                .lineLimit(2)
            Spacer(minLength: 4)
            if let allow = toast.allow {
                Button("Allow") {
                    allow()
                    dismiss()
                }
                .font(.system(size: 14, weight: .bold))
                .foregroundStyle(Theme.saffron)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(Theme.ink, in: Capsule())
        .shadow(color: .black.opacity(0.2), radius: 10, x: 0, y: 4)
    }
}

/// Progress of the torrent that was just added. Swipe up to hide it; the download keeps going (see Torrents).
private struct TorrentBanner: View {
    @ObservedObject private var store = TorrentStore.shared
    let torrentID: String?
    let hide: () -> Void
    @State private var drag: CGFloat = 0

    private var item: RSTorrentItem? { store.items.first { $0.torrentID == torrentID } }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: item?.finished == true ? "checkmark.circle.fill" : "arrow.down.circle.fill")
                    .foregroundStyle(item?.finished == true ? Theme.sage : Theme.accent)
                Text(item?.name ?? "Adding torrent…")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Theme.ink)
                    .lineLimit(1)
                Spacer(minLength: 6)
                Text(percentText).font(.system(size: 14, weight: .bold)).foregroundStyle(Theme.ink)
            }
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(Theme.ink.opacity(0.1))
                    Capsule().fill(item?.finished == true ? Theme.sage : Theme.accent)
                        .frame(width: geo.size.width * CGFloat(fraction))
                }
            }
            .frame(height: 6)
            HStack {
                Text(detailText).font(.system(size: 12)).foregroundStyle(Theme.inkSoft)
                Spacer()
                Text("Swipe up to hide").font(.system(size: 11)).foregroundStyle(Theme.inkSoft.opacity(0.7))
            }
        }
        .padding(14)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .shadow(color: .black.opacity(0.14), radius: 12, x: 0, y: 5)
        .offset(y: drag)
        .gesture(
            DragGesture(minimumDistance: 8)
                .onChanged { drag = min(0, $0.translation.height) }
                .onEnded { value in
                    if value.translation.height < -28 || value.predictedEndTranslation.height < -90 {
                        withAnimation(.easeIn(duration: 0.18)) { drag = -220 }
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) {
                            hide()
                            drag = 0
                        }
                    } else {
                        withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) { drag = 0 }
                    }
                }
        )
    }

    private var fraction: Double {
        guard let item, item.hasMetadata else { return 0 }
        return min(max(item.progress, 0), 1)
    }

    private var percentText: String {
        guard let item else { return "" }
        if item.finished { return "Done" }
        return item.hasMetadata ? "\(Int((item.progress * 100).rounded()))%" : ""
    }

    private var detailText: String {
        guard let item else { return "Starting…" }
        if !item.errorText.isEmpty { return item.errorText }
        if item.finished { return "Finished. It's in Torrents." }
        if !item.hasMetadata { return "Getting the file list…" }
        var parts: [String] = []
        if item.downRate > 0 { parts.append(Fmt.speed(Int(item.downRate))) }
        if item.total > 0 { parts.append("\(Fmt.bytes(item.done)) of \(Fmt.bytes(item.total))") }
        if item.downRate > 0, item.total > item.done {
            parts.append("\(Fmt.duration(seconds: Double(item.total - item.done) / Double(item.downRate))) left")
        }
        return parts.isEmpty ? item.state : parts.joined(separator: "  ·  ")
    }
}

// MARK: - Sheets

private struct ShieldSheet: View {
    @ObservedObject var tab: BrowserTab
    @ObservedObject private var blocker = AdBlocker.shared
    @ObservedObject private var model = BrowserModel.shared
    @Environment(\.dismiss) private var dismiss

    private var host: String? { tab.url?.host }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    if let host = AdBlocker.cleanHost(host) {
                        Toggle(isOn: Binding(
                            get: { !blocker.isPaused(host: host) },
                            set: { on in
                                blocker.setPaused(!on, host: host)
                                tab.refreshBlocking(host: host)
                                tab.reload()
                            }
                        )) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Block ads on \(host)")
                                Text(blocker.isPaused(host: host) ? "Off for this site" : "On").font(.footnote).foregroundStyle(.secondary)
                            }
                        }
                    } else {
                        Text("Open a website to switch the blocker for it.").foregroundStyle(.secondary)
                    }
                } footer: {
                    Text("If a page breaks, switch the blocker off for that site. It stays off until you switch it back on.")
                }
                Section("This tab") {
                    LabeledContent("Popups and redirects stopped", value: "\(tab.blockedCount)")
                }
                Section("Filters") {
                    Text(blocker.status).font(.subheadline)
                }
                Section {
                    Picker("Search engine", selection: $model.searchEngine) {
                        ForEach(SearchEngine.allCases) { engine in Text(engine.name).tag(engine) }
                    }
                } footer: {
                    Text("Ad servers are blocked from loading. Popups only open after you tap a real link or button, and a redirect to another website only goes through right after you asked for something. Torrent files and magnet links are never blocked; they ask you first.")
                }
            }
            .navigationTitle("Blocker")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        .presentationDetents([.medium, .large])
    }
}

private struct StarsSheet: View {
    @ObservedObject private var stars = StarStore.shared
    @ObservedObject private var model = BrowserModel.shared
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Group {
                if stars.sites.isEmpty {
                    VStack(spacing: 8) {
                        Image(systemName: "star").font(.system(size: 30)).foregroundStyle(Theme.accent)
                        Text("No starred sites yet").font(Theme.serif(19))
                        Text("Tap the star at the bottom while you're on a page.").font(.subheadline).foregroundStyle(Theme.inkSoft)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    List {
                        ForEach(stars.sites) { site in
                            Button {
                                model.go(site.url)
                                dismiss()
                            } label: {
                                HStack(spacing: 12) {
                                    ZStack {
                                        RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Theme.gradient(for: BrowserURL.display(URL(string: site.url))))
                                        Text(String(site.title.first ?? "?").uppercased()).font(Theme.serif(18)).foregroundStyle(.white)
                                    }
                                    .frame(width: 40, height: 40)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(site.title).font(.system(size: 16, weight: .semibold)).foregroundStyle(Theme.ink).lineLimit(1)
                                        Text(BrowserURL.display(URL(string: site.url))).font(.footnote).foregroundStyle(Theme.inkSoft).lineLimit(1)
                                    }
                                }
                            }
                        }
                        .onDelete { stars.remove(atOffsets: $0) }
                    }
                }
            }
            .navigationTitle("Starred sites")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        .presentationDetents([.medium, .large])
    }
}

private struct TabsSheet: View {
    @ObservedObject private var model = BrowserModel.shared
    @Environment(\.dismiss) private var dismiss

    private let columns = [GridItem(.flexible(), spacing: 14), GridItem(.flexible(), spacing: 14)]

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVGrid(columns: columns, spacing: 14) {
                    ForEach(model.tabs) { tab in
                        TabCard(tab: tab, selected: tab.id == model.currentTab?.id,
                                open: { model.select(tab); dismiss() },
                                close: { model.close(tab) })
                    }
                }
                .padding(16)
            }
            .background(Theme.background)
            .navigationTitle("Tabs")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button { model.newTab(); dismiss() } label: { Image(systemName: "plus") }
                        .accessibilityLabel("New tab")
                }
            }
        }
        .presentationDetents([.large])
        .onAppear { model.currentTab?.takeSnapshot() }
    }
}

private struct TabCard: View {
    @ObservedObject var tab: BrowserTab
    let selected: Bool
    let open: () -> Void
    let close: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Text(tab.title.isEmpty ? (tab.url == nil ? "New tab" : BrowserURL.display(tab.url)) : tab.title)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Theme.ink)
                    .lineLimit(1)
                Spacer(minLength: 2)
                Button(action: close) {
                    Image(systemName: "xmark").font(.system(size: 11, weight: .bold)).foregroundStyle(Theme.inkSoft).frame(width: 24, height: 24)
                }
                .accessibilityLabel("Close tab")
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            Button(action: open) {
                ZStack {
                    Theme.ink.opacity(0.06)
                    if let image = tab.snapshot {
                        Image(uiImage: image).resizable().scaledToFill()
                    } else {
                        Image(systemName: "globe").font(.system(size: 26)).foregroundStyle(Theme.inkSoft.opacity(0.6))
                    }
                }
                .frame(height: 170)
                .clipped()
            }
            .buttonStyle(.plain)
        }
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(selected ? Theme.accent : .clear, lineWidth: 2.5))
    }
}
