import SwiftUI

// "Add to Videos" for a finished torrent. A torrent is either one video file or a folder with video files (and maybe
// sub folders). Each group of videos gets its own category: pick an existing one or type a new name, then press Move.
// The files are MOVED out of Torrents into Videos/<category>/<series folder>, so nothing is duplicated on the phone.
//
// Nothing here touches the library or watch progress: it only adds folders under Documents/Videos.

struct TorrentVideoGroup: Identifiable {
    let id = UUID()
    /// What the series folder will be called in Videos.
    var title: String
    /// Folder to move whole, or nil when `files` are loose files that get put in a new series folder.
    let folder: URL?
    let files: [URL]
    let videoCount: Int
    var category: String
    var newCategory = ""
}

enum TorrentScan {
    /// Finds what can go to Videos inside a finished torrent. `root` is Documents/Torrents/<torrent name>.
    static func groups(for root: URL, defaultCategory: String) -> [TorrentVideoGroup] {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: root.path, isDirectory: &isDir) else { return [] }

        if !isDir.boolValue {
            guard VideoFS.isVideo(root) else { return [] }
            let title = VideoFS.cleanName(root.deletingPathExtension().lastPathComponent)
            return [TorrentVideoGroup(title: title.isEmpty ? "Video" : title, folder: nil, files: [root], videoCount: 1, category: defaultCategory)]
        }

        var result: [TorrentVideoGroup] = []
        let rootName = VideoFS.cleanName(root.lastPathComponent)
        let children = (try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles])) ?? []
        let folders = children.filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
        let looseVideos = children.filter { !folders.contains($0) && VideoFS.isVideo($0) }
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
        let foldersWithVideos = folders.filter { countVideos(in: $0) > 0 }

        if foldersWithVideos.isEmpty {
            // Just one folder of episodes: move it whole.
            if !looseVideos.isEmpty {
                result.append(TorrentVideoGroup(title: rootName, folder: root, files: [], videoCount: looseVideos.count, category: defaultCategory))
            }
            return result
        }
        // Videos next to the sub folders become their own series named after the torrent.
        if !looseVideos.isEmpty {
            result.append(TorrentVideoGroup(title: rootName, folder: nil, files: looseVideos, videoCount: looseVideos.count, category: defaultCategory))
        }
        for folder in foldersWithVideos {
            result.append(TorrentVideoGroup(title: VideoFS.cleanName(folder.lastPathComponent), folder: folder, files: [],
                                            videoCount: countVideos(in: folder), category: defaultCategory))
        }
        return result
    }

    static func countVideos(in folder: URL) -> Int {
        guard let walker = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles]) else { return 0 }
        var count = 0
        for case let url as URL in walker where VideoFS.isVideo(url) { count += 1 }
        return count
    }

    /// True when nothing but empty folders (or hidden files) is left, so the torrent's folder can go.
    static func isLeftoverEmpty(_ folder: URL) -> Bool {
        guard let walker = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.isRegularFileKey], options: []) else { return true }
        for case let url as URL in walker {
            if (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true, !url.lastPathComponent.hasPrefix(".") { return false }
        }
        return true
    }
}

struct TorrentToVideosSheet: View {
    let item: RSTorrentItem
    @Environment(\.dismiss) private var dismiss
    @State private var categories: [String] = []
    @State private var groups: [TorrentVideoGroup] = []
    @State private var loaded = false
    @State private var working = false
    @State private var finished = false
    @State private var message = ""

    private var source: URL { TorrentStore.downloadsURL.appendingPathComponent(item.name) }

    private func chosen(_ group: TorrentVideoGroup) -> String {
        let typed = VideoFS.cleanName(group.newCategory)
        return typed.isEmpty ? group.category : typed
    }

    private var canMove: Bool { !groups.isEmpty && groups.allSatisfy { !chosen($0).isEmpty } }

    var body: some View {
        ZStack {
            VTheme.bg.ignoresSafeArea()
            VStack(alignment: .leading, spacing: 18) {
                HStack {
                    Text("Add to Videos").font(VTheme.serif(24)).foregroundStyle(.white)
                    Spacer()
                    BarButton(kind: .close) { close() }
                }
                if loaded && groups.isEmpty && !finished {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("No videos found").font(.system(size: 17, weight: .semibold)).foregroundStyle(.white)
                        Text("This torrent doesn't have any video files I can move.").font(.system(size: 14)).foregroundStyle(VTheme.dim)
                    }
                    Spacer()
                } else {
                    ScrollView(showsIndicators: false) {
                        VStack(alignment: .leading, spacing: 14) {
                            ForEach($groups) { $group in
                                groupCard($group)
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
                                .background(canMove ? Color.white : Color.white.opacity(0.35), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        }
                        .buttonStyle(PlainPress())
                        .disabled(!canMove)
                    }
                }
            }
            .padding(20)
        }
        .preferredColorScheme(.dark)
        .interactiveDismissDisabled(working)
        .onAppear(perform: load)
    }

    private func groupCard(_ group: Binding<TorrentVideoGroup>) -> some View {
        let value = group.wrappedValue
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                PIcon(kind: .folder, size: 20, color: VTheme.accent)
                VStack(alignment: .leading, spacing: 2) {
                    Text(value.title).font(.system(size: 16, weight: .semibold)).foregroundStyle(.white).lineLimit(2)
                    Text("\(value.videoCount) video\(value.videoCount == 1 ? "" : "s")").font(.system(size: 13)).foregroundStyle(VTheme.dim)
                }
                Spacer()
            }
            if !finished {
                if !categories.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(categories, id: \.self) { name in
                                let on = value.category == name && value.newCategory.isEmpty
                                Button {
                                    group.wrappedValue.category = name
                                    group.wrappedValue.newCategory = ""
                                } label: {
                                    Text(name).font(.system(size: 14, weight: .semibold))
                                        .foregroundStyle(on ? .black : .white)
                                        .padding(.horizontal, 14).padding(.vertical, 8)
                                        .background(on ? Color.white : VTheme.raised, in: Capsule())
                                }
                                .buttonStyle(PlainPress())
                            }
                        }
                    }
                }
                TextField("", text: group.newCategory, prompt: Text("Or a new category").foregroundColor(Color.white.opacity(0.35)))
                    .font(.system(size: 15)).foregroundStyle(.white)
                    .padding(12)
                    .background(VTheme.raised, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
        }
        .padding(14)
        .background(VTheme.surface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private func load() {
        guard !loaded else { return }
        VideoFS.ensureRoot()
        categories = VideoFS.subfolders(of: VideoFS.root).map { $0.lastPathComponent }
        let root = source
        let first = categories.first ?? ""
        Task {
            let found = await Task.detached(priority: .userInitiated) { TorrentScan.groups(for: root, defaultCategory: first) }.value
            groups = found
            loaded = true
        }
    }

    private func close() {
        if finished { VideoImportCenter.shared.movedCount += 1 }
        dismiss()
    }

    private func move() {
        let plan = groups.map { (group: $0, category: chosen($0)) }
        let root = source
        let torrentID = item.torrentID
        working = true
        message = ""
        // Let go of the files first: a torrent that is still seeding keeps them open, and they are leaving this folder.
        TorrentStore.shared.release(torrentID: torrentID)
        Task {
            let result: (moved: Int, notes: [String]) = await Task.detached(priority: .userInitiated) {
                var moved = 0
                var notes: [String] = []
                let fm = FileManager.default
                for entry in plan {
                    let group = entry.group
                    do {
                        let category = try VideoFS.categoryURL(named: entry.category)
                        let destination = VideoFS.uniqueURL(category.appendingPathComponent(VideoFS.cleanName(group.title), isDirectory: true))
                        if let folder = group.folder {
                            let clean = try VideoFS.moveIn(folder, to: destination)
                            if !clean { notes.append("\(group.title) was copied, but the original couldn't be fully deleted. Delete what's left in Files.") }
                        } else {
                            try fm.createDirectory(at: destination, withIntermediateDirectories: true)
                            for file in group.files {
                                let target = destination.appendingPathComponent(file.lastPathComponent)
                                try fm.moveItem(at: file, to: target)
                            }
                        }
                        moved += 1
                    } catch {
                        notes.append("\(group.title): \(error.localizedDescription)")
                    }
                }
                // Tidy up the torrent's now empty folder, but never delete anything that still holds a file.
                var isDir: ObjCBool = false
                if moved > 0, fm.fileExists(atPath: root.path, isDirectory: &isDir), isDir.boolValue, TorrentScan.isLeftoverEmpty(root) {
                    try? fm.removeItem(at: root)
                }
                return (moved, notes)
            }.value
            working = false
            if result.moved > 0 {
                finished = true
                message = "Moved \(result.moved) item\(result.moved == 1 ? "" : "s") to Videos." + (result.notes.isEmpty ? "" : "\n" + result.notes.joined(separator: "\n"))
                VideoImportCenter.shared.movedCount += 1
            } else {
                message = result.notes.joined(separator: "\n")
            }
        }
    }
}
