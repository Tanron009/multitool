import SwiftUI
import UniformTypeIdentifiers

// Moving folders into the Videos tool: from the in-app "Move a folder" button (a folder picker), or by sharing a folder
// from the Files app to Multitool (where iOS offers it). Either way the folders are MOVED, not copied.

struct PendingFolders: Identifiable {
    let id = UUID()
    let urls: [URL]
}

@MainActor
final class VideoImportCenter: ObservableObject {
    static let shared = VideoImportCenter()
    @Published var pending: PendingFolders?
    /// Set when a folder arrives from outside the app, so the home screen opens Videos.
    @Published var showScreen = false
    /// Goes up after a move so the lists refresh.
    @Published var movedCount = 0
    private var scoped: [URL] = []

    /// A folder opened with the app from the Files app. Returns false if the link is not a folder.
    func handleIncoming(_ url: URL) -> Bool {
        guard url.isFileURL else { return false }
        let started = url.startAccessingSecurityScopedResource()
        let isFolder = url.hasDirectoryPath || (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
        guard isFolder else {
            if started { url.stopAccessingSecurityScopedResource() }
            return false
        }
        if started { scoped.append(url) }
        pending = PendingFolders(urls: [url])
        showScreen = true
        return true
    }

    /// Folders chosen with the folder picker inside the app.
    func receivePicked(_ urls: [URL]) {
        for url in urls where url.startAccessingSecurityScopedResource() { scoped.append(url) }
        pending = PendingFolders(urls: urls)
    }

    func finish(moved: Bool) {
        scoped.forEach { $0.stopAccessingSecurityScopedResource() }
        scoped = []
        pending = nil
        if moved { movedCount += 1 }
    }
}

struct MoveFolderSheet: View {
    let pending: PendingFolders
    @Environment(\.dismiss) private var dismiss
    @State private var categories: [String] = []
    @State private var selected: String?
    @State private var newName = ""
    @State private var working = false
    @State private var finished = false
    @State private var message = ""

    private var target: String {
        let typed = VideoFS.cleanName(newName)
        return typed.isEmpty ? (selected ?? "") : typed
    }

    var body: some View {
        ZStack {
            VTheme.bg.ignoresSafeArea()
            VStack(alignment: .leading, spacing: 18) {
                HStack {
                    Text("Move to Videos").font(VTheme.serif(24)).foregroundStyle(.white)
                    Spacer()
                    BarButton(kind: .close) { close(moved: finished) }
                }
                ScrollView(showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 18) {
                        VStack(alignment: .leading, spacing: 8) {
                            ForEach(pending.urls, id: \.self) { url in
                                HStack(spacing: 10) {
                                    PIcon(kind: .folder, size: 20, color: VTheme.accent)
                                    Text(url.lastPathComponent).font(.system(size: 16, weight: .semibold)).foregroundStyle(.white).lineLimit(2)
                                    Spacer()
                                }
                                .padding(14)
                                .background(VTheme.surface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                            }
                        }
                        Text("Move into category").font(VTheme.serif(20)).foregroundStyle(.white)
                        VStack(spacing: 8) {
                            ForEach(categories, id: \.self) { name in
                                Button {
                                    selected = name
                                    newName = ""
                                } label: {
                                    HStack {
                                        Text(name).font(.system(size: 16, weight: .semibold)).foregroundStyle(.white)
                                        Spacer()
                                        if selected == name && newName.isEmpty { PIcon(kind: .check, size: 18, color: VTheme.accent) }
                                    }
                                    .padding(14)
                                    .background(selected == name && newName.isEmpty ? VTheme.raised : VTheme.surface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                                }
                                .buttonStyle(PlainPress())
                            }
                            TextField("", text: $newName, prompt: Text("Or a new category").foregroundColor(Color.white.opacity(0.35)))
                                .font(.system(size: 16)).foregroundStyle(.white)
                                .padding(14)
                                .background(VTheme.surface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        }
                        if !message.isEmpty {
                            Text(message).font(.system(size: 14)).foregroundStyle(VTheme.dim)
                        }
                    }
                }
                if working {
                    PSpinner().frame(maxWidth: .infinity)
                } else if !finished {
                    Button(action: move) {
                        Text("Move").font(.system(size: 18, weight: .bold)).foregroundStyle(.black)
                            .frame(maxWidth: .infinity).padding(.vertical, 15)
                            .background(target.isEmpty ? Color.white.opacity(0.35) : Color.white, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }
                    .buttonStyle(PlainPress())
                    .disabled(target.isEmpty)
                }
            }
            .padding(20)
        }
        .preferredColorScheme(.dark)
        .interactiveDismissDisabled(working)
        .onAppear {
            VideoFS.ensureRoot()
            categories = VideoFS.subfolders(of: VideoFS.root).map { $0.lastPathComponent }
            if selected == nil { selected = categories.first }
        }
    }

    private func close(moved: Bool) {
        VideoImportCenter.shared.finish(moved: moved)
        dismiss()
    }

    private func move() {
        let urls = pending.urls
        let name = target
        working = true
        message = ""
        Task {
            let result: (moved: Int, notes: [String]) = await Task.detached(priority: .userInitiated) {
                var moved = 0
                var notes: [String] = []
                do {
                    let category = try VideoFS.categoryURL(named: name)
                    for url in urls {
                        let destination = VideoFS.uniqueURL(category.appendingPathComponent(url.lastPathComponent, isDirectory: true))
                        do {
                            let removedOriginal = try VideoFS.moveIn(url, to: destination)
                            moved += 1
                            if !removedOriginal { notes.append("\(url.lastPathComponent) was copied, but the original couldn't be fully deleted. Delete what's left in Files.") }
                        } catch {
                            notes.append("\(url.lastPathComponent): \(error.localizedDescription)")
                        }
                    }
                } catch {
                    notes.append(error.localizedDescription)
                }
                return (moved, notes)
            }.value
            working = false
            if result.moved > 0 {
                finished = true
                message = "Moved \(result.moved) folder\(result.moved == 1 ? "" : "s") to \(name)." + (result.notes.isEmpty ? "" : "\n" + result.notes.joined(separator: "\n"))
                VideoImportCenter.shared.movedCount += 1
            } else {
                message = result.notes.joined(separator: "\n")
            }
        }
    }
}
