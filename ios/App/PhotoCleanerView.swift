import SwiftUI
import Photos
import AVKit

// A small gallery cleaner: shows the photo library one item at a time. Keep or mark for deletion, then delete
// everything that was marked in one go. Nothing is deleted until "Delete" is confirmed in the iOS dialog.

@MainActor
final class PhotoCleanerModel: ObservableObject {
    enum Access { case checking, denied, limited, full }

    @Published private(set) var access: Access = .checking
    @Published private(set) var assets: PHFetchResult<PHAsset>?
    @Published private(set) var index = 0
    @Published private(set) var marked: [String] = []
    @Published private(set) var newestFirst = true
    @Published private(set) var image: UIImage?
    @Published private(set) var player: AVPlayer?
    @Published private(set) var busy = false
    @Published var errorText: String?

    private let defaults = UserDefaults.standard
    private let imageManager = PHCachingImageManager()
    private var requestID: PHImageRequestID = PHInvalidImageRequestID
    private let targetSize = CGSize(width: 1400, height: 1400)
    private let imageOptions: PHImageRequestOptions = {
        let o = PHImageRequestOptions()
        o.deliveryMode = .opportunistic
        o.resizeMode = .fast
        o.isNetworkAccessAllowed = true
        return o
    }()

    private enum Keys {
        static let marked = "cleaner.marked"
        static let newest = "cleaner.newestFirst"
        static let cursorNew = "cleaner.cursor.newest"
        static let cursorOld = "cleaner.cursor.oldest"
        static let idNew = "cleaner.cursorID.newest"
        static let idOld = "cleaner.cursorID.oldest"
    }

    // Where you stopped is saved for each order: the date (to fetch from there) and the exact item.
    private var cursorKey: String { newestFirst ? Keys.cursorNew : Keys.cursorOld }
    private var cursorIDKey: String { newestFirst ? Keys.idNew : Keys.idOld }

    var current: PHAsset? {
        guard let assets, index >= 0, index < assets.count else { return nil }
        return assets.object(at: index)
    }

    var remaining: Int { max((assets?.count ?? 0) - index, 0) }
    var finished: Bool { assets != nil && current == nil }
    var canGoBack: Bool { index > 0 }

    // MARK: Loading

    func start() async {
        marked = defaults.stringArray(forKey: Keys.marked) ?? []
        newestFirst = defaults.object(forKey: Keys.newest) as? Bool ?? true

        var status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        if status == .notDetermined {
            status = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        }
        switch status {
        case .authorized: access = .full
        case .limited: access = .limited
        default:
            access = .denied
            return
        }
        reload()
    }

    /// Fetches the library in the chosen order, continuing where the last session stopped.
    func reload() {
        let options = PHFetchOptions()
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: !newestFirst)]
        if let t = defaults.object(forKey: cursorKey) as? Double {
            let date = Date(timeIntervalSince1970: t) as NSDate
            options.predicate = NSPredicate(format: newestFirst ? "creationDate <= %@" : "creationDate >= %@", date)
        }
        let result = PHAsset.fetchAssets(with: options)
        assets = result
        index = 0
        // Several photos can share one timestamp (bursts, screenshots), so land on the exact item you stopped at.
        if let saved = defaults.string(forKey: cursorIDKey) {
            let done = saved.hasPrefix("done:")
            let id = done ? String(saved.dropFirst(5)) : saved
            for i in 0..<min(result.count, 500) where result.object(at: i).localIdentifier == id {
                index = done ? i + 1 : i
                break
            }
        }
        loadImage()
    }

    func setOrder(newestFirst newValue: Bool) {
        guard newValue != newestFirst else { return }
        newestFirst = newValue
        defaults.set(newValue, forKey: Keys.newest)
        reload()
    }

    func startOver() {
        defaults.removeObject(forKey: cursorKey)
        defaults.removeObject(forKey: cursorIDKey)
        reload()
    }

    private func loadImage() {
        if requestID != PHInvalidImageRequestID { imageManager.cancelImageRequest(requestID) }
        requestID = PHInvalidImageRequestID
        player?.pause()
        player = nil
        image = nil
        guard let asset = current else { return }
        let id = asset.localIdentifier
        requestID = imageManager.requestImage(for: asset, targetSize: targetSize, contentMode: .aspectFit, options: imageOptions) { [weak self] img, _ in
            guard let img else { return }
            Task { @MainActor [weak self] in
                guard let self, self.current?.localIdentifier == id else { return }
                self.image = img
            }
        }
        prefetch()
    }

    private func prefetch() {
        guard let assets else { return }
        imageManager.stopCachingImagesForAllAssets()
        var upcoming: [PHAsset] = []
        for i in (index + 1)..<min(index + 4, max(assets.count, index + 1)) {
            upcoming.append(assets.object(at: i))
        }
        if !upcoming.isEmpty {
            imageManager.startCachingImages(for: upcoming, targetSize: targetSize, contentMode: .aspectFit, options: imageOptions)
        }
    }

    func playVideo() {
        guard let asset = current, asset.mediaType == .video else { return }
        let id = asset.localIdentifier
        let options = PHVideoRequestOptions()
        options.isNetworkAccessAllowed = true
        PHImageManager.default().requestPlayerItem(forVideo: asset, options: options) { [weak self] item, _ in
            guard let item else { return }
            Task { @MainActor [weak self] in
                guard let self, self.current?.localIdentifier == id else { return }
                let p = AVPlayer(playerItem: item)
                self.player = p
                p.play()
            }
        }
    }

    // MARK: Decisions

    func keep() { advance() }

    func markCurrentForDeletion() {
        guard let id = current?.localIdentifier else { return }
        if !marked.contains(id) {
            marked.append(id)
            persistMarked()
        }
        advance()
    }

    /// Steps back one item. If it had been marked, the mark is removed so it can be decided again.
    func back() {
        guard index > 0 else { return }
        index -= 1
        if let id = current?.localIdentifier, let i = marked.firstIndex(of: id) {
            marked.remove(at: i)
            persistMarked()
        }
        saveCursor()
        loadImage()
    }

    func unmark(_ id: String) {
        marked.removeAll { $0 == id }
        persistMarked()
    }

    private func advance() {
        guard assets != nil, index < (assets?.count ?? 0) else { return }
        index += 1
        saveCursor()
        loadImage()
    }

    /// Remembers the item that is on screen. After the last item it remembers "done", so reopening shows the end screen.
    private func saveCursor() {
        if let a = current, let d = a.creationDate {
            defaults.set(d.timeIntervalSince1970, forKey: cursorKey)
            defaults.set(a.localIdentifier, forKey: cursorIDKey)
        } else if let assets, assets.count > 0, current == nil {
            let last = assets.object(at: assets.count - 1)
            if let d = last.creationDate {
                defaults.set(d.timeIntervalSince1970, forKey: cursorKey)
                defaults.set("done:" + last.localIdentifier, forKey: cursorIDKey)
            }
        }
    }

    private func persistMarked() { defaults.set(marked, forKey: Keys.marked) }

    // MARK: Deleting

    /// Deletes everything that is marked. iOS shows its own confirmation first. Returns true when done.
    func deleteMarked() async -> Bool {
        let ids = marked
        guard !ids.isEmpty else { return true }
        busy = true
        defer { busy = false }
        do {
            try await PHPhotoLibrary.shared().performChanges {
                let toDelete = PHAsset.fetchAssets(withLocalIdentifiers: ids, options: nil)
                PHAssetChangeRequest.deleteAssets(toDelete)
            }
            marked = []
            persistMarked()
            reload()
            return true
        } catch {
            // Tapping "Don't allow" in the iOS dialog is not an error worth showing.
            if (error as? PHPhotosError)?.code != .userCancelled {
                errorText = error.localizedDescription
            }
            return false
        }
    }
}

// MARK: - Screen

struct PhotoCleanerView: View {
    @Environment(\.dismiss) private var dismiss
    @StateObject private var model = PhotoCleanerModel()
    @State private var dragX: CGFloat = 0
    @State private var committing = false
    @State private var showReview = false

    var body: some View {
        ZStack {
            Theme.background.ignoresSafeArea()
            VStack(spacing: 0) {
                topBar
                switch model.access {
                case .checking: Spacer(); ProgressView(); Spacer()
                case .denied: denied
                case .limited, .full: cleaner
                }
            }
        }
        .task { await model.start() }
        .sheet(isPresented: $showReview) { PhotoReviewSheet(model: model) }
        .alert("Couldn't delete", isPresented: Binding(get: { model.errorText != nil }, set: { if !$0 { model.errorText = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(model.errorText ?? "")
        }
    }

    // MARK: Top bar

    private var topBar: some View {
        HStack {
            Button { dismiss() } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 16, weight: .bold))
                    .foregroundStyle(Theme.ink)
                    .frame(width: 40, height: 40)
                    .background(Theme.card, in: Circle())
            }
            .buttonStyle(PressableStyle())
            Spacer()
            VStack(spacing: 2) {
                Text("Gallery cleaner").font(.headline).foregroundStyle(Theme.ink)
                if model.access != .checking && model.access != .denied {
                    Text("\(model.remaining) left · \(model.newestFirst ? "newest first" : "oldest first")")
                        .font(.caption).foregroundStyle(Theme.inkSoft)
                }
            }
            Spacer()
            Menu {
                Button { model.setOrder(newestFirst: true) } label: {
                    Label("Newest first", systemImage: model.newestFirst ? "checkmark" : "arrow.down")
                }
                Button { model.setOrder(newestFirst: false) } label: {
                    Label("Oldest first", systemImage: model.newestFirst ? "arrow.up" : "checkmark")
                }
                Button(role: .destructive) { model.startOver() } label: {
                    Label("Start from the beginning", systemImage: "arrow.counterclockwise")
                }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 16, weight: .bold))
                    .foregroundStyle(Theme.ink)
                    .frame(width: 40, height: 40)
                    .background(Theme.card, in: Circle())
            }
            .opacity(model.access == .denied || model.access == .checking ? 0 : 1)
        }
        .padding(.horizontal, 20)
        .padding(.top, 8)
        .padding(.bottom, 12)
    }

    // MARK: States

    private var denied: some View {
        VStack(spacing: 14) {
            Spacer()
            Image(systemName: "photo.on.rectangle.angled").font(.system(size: 44)).foregroundStyle(Theme.inkSoft)
            Text("No access to your photos").font(Theme.serif(22)).foregroundStyle(Theme.ink)
            Text("Allow access to Photos in Settings to use the cleaner.")
                .font(.subheadline).foregroundStyle(Theme.inkSoft).multilineTextAlignment(.center)
            Button("Open Settings") {
                if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
            }
            .buttonStyle(.borderedProminent)
            .tint(Theme.accent)
            Spacer()
        }
        .padding(32)
    }

    private var cleaner: some View {
        VStack(spacing: 14) {
            if model.access == .limited {
                Text("Only the photos you allowed are shown. Change this in Settings → Photos.")
                    .font(.caption).foregroundStyle(Theme.inkSoft).multilineTextAlignment(.center)
                    .padding(.horizontal, 24)
            }
            if model.finished {
                finished
            } else {
                card
                    .padding(.horizontal, 16)
                caption
            }
            if !model.marked.isEmpty { reviewButton }
            if !model.finished { actions }
        }
        .padding(.bottom, 16)
    }

    private var finished: some View {
        VStack(spacing: 12) {
            Spacer()
            Image(systemName: "checkmark.circle.fill").font(.system(size: 56)).foregroundStyle(Theme.sage)
            Text("That's everything").font(Theme.serif(24)).foregroundStyle(Theme.ink)
            Text(model.marked.isEmpty ? "Nothing is marked for deletion." : "Review what you marked and delete it below.")
                .font(.subheadline).foregroundStyle(Theme.inkSoft).multilineTextAlignment(.center)
            Spacer()
        }
        .padding(.horizontal, 32)
    }

    // MARK: Card

    private var card: some View {
        GeometryReader { geo in
            let width = geo.size.width
            ZStack {
                Color.black.opacity(0.04)
                if let image = model.image {
                    Image(uiImage: image).resizable().scaledToFit()
                } else {
                    ProgressView()
                }
                if let player = model.player {
                    VideoPlayer(player: player)
                } else if model.current?.mediaType == .video {
                    Button { model.playVideo() } label: {
                        Image(systemName: "play.circle.fill")
                            .font(.system(size: 64))
                            .foregroundStyle(.white)
                            .shadow(radius: 6)
                    }
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .background(Theme.card)
            .clipShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
            .overlay(alignment: .topLeading) { stamp("DELETE", color: .red).opacity(Double(max(0, -dragX) / 90)).padding(18) }
            .overlay(alignment: .topTrailing) { stamp("KEEP", color: Theme.sage).opacity(Double(max(0, dragX) / 90)).padding(18) }
            .shadow(color: .black.opacity(0.12), radius: 14, x: 0, y: 8)
            .offset(x: dragX)
            .rotationEffect(.degrees(Double(dragX) / 24))
            .gesture(
                DragGesture(minimumDistance: 12)
                    .onChanged { if !committing { dragX = $0.translation.width } }
                    .onEnded { value in
                        guard !committing else { return }
                        if value.translation.width < -110 { commit(delete: true, width: width) }
                        else if value.translation.width > 110 { commit(delete: false, width: width) }
                        else { withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) { dragX = 0 } }
                    }
            )
        }
    }

    private func stamp(_ text: String, color: Color) -> some View {
        Text(text)
            .font(.system(size: 22, weight: .heavy, design: .rounded))
            .foregroundStyle(color)
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(color, lineWidth: 3))
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 8))
    }

    private var caption: some View {
        HStack(spacing: 8) {
            if let d = model.current?.creationDate {
                Text(d.formatted(date: .abbreviated, time: .shortened))
            }
            if let a = model.current, a.mediaType == .video {
                Text("· video \(Self.duration(a.duration))")
            }
        }
        .font(.footnote)
        .foregroundStyle(Theme.inkSoft)
    }

    private static func duration(_ seconds: TimeInterval) -> String {
        let s = Int(seconds.rounded())
        return String(format: "%d:%02d", s / 60, s % 60)
    }

    // MARK: Buttons

    private var reviewButton: some View {
        Button {
            Haptics.light()
            showReview = true
        } label: {
            Label("Review & delete \(model.marked.count)", systemImage: "trash")
                .font(.subheadline.weight(.bold))
                .foregroundStyle(.white)
                .padding(.horizontal, 18)
                .padding(.vertical, 11)
                .background(Color.red, in: Capsule())
        }
        .buttonStyle(PressableStyle())
    }

    private var actions: some View {
        HStack(spacing: 28) {
            circleButton("arrow.uturn.backward", color: Theme.inkSoft, size: 48) {
                guard !committing else { return }
                Haptics.select()
                model.back()
            }
            .opacity(model.canGoBack ? 1 : 0.35)
            circleButton("xmark", color: .red, size: 70) { commit(delete: true, width: 500) }
            circleButton("checkmark", color: Theme.sage, size: 70) { commit(delete: false, width: 500) }
        }
        .padding(.top, 2)
    }

    private func circleButton(_ symbol: String, color: Color, size: CGFloat, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: size * 0.38, weight: .bold))
                .foregroundStyle(color)
                .frame(width: size, height: size)
                .background(Theme.card, in: Circle())
                .shadow(color: .black.opacity(0.1), radius: 8, x: 0, y: 4)
        }
        .buttonStyle(PressableStyle())
    }

    /// Slides the card away, records the decision and shows the next item.
    private func commit(delete: Bool, width: CGFloat) {
        guard !committing, model.current != nil else { return }
        committing = true
        Haptics.light()
        withAnimation(.easeIn(duration: 0.18)) { dragX = (delete ? -1 : 1) * width * 1.3 }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) {
            if delete { model.markCurrentForDeletion() } else { model.keep() }
            var t = Transaction()
            t.disablesAnimations = true
            withTransaction(t) { dragX = 0 }
            committing = false
        }
    }
}

// MARK: - Review sheet

struct PhotoReviewSheet: View {
    @ObservedObject var model: PhotoCleanerModel
    @Environment(\.dismiss) private var dismiss

    private let columns = [GridItem(.adaptive(minimum: 100), spacing: 6)]

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if model.marked.isEmpty {
                    Spacer()
                    Text("Nothing marked").foregroundStyle(Theme.inkSoft)
                    Spacer()
                } else {
                    Text("Tap a photo to keep it after all.")
                        .font(.footnote).foregroundStyle(Theme.inkSoft)
                        .padding(.vertical, 8)
                    ScrollView {
                        LazyVGrid(columns: columns, spacing: 6) {
                            ForEach(model.marked, id: \.self) { id in
                                PhotoThumb(localID: id)
                                    .onTapGesture {
                                        Haptics.select()
                                        model.unmark(id)
                                    }
                            }
                        }
                        .padding(.horizontal, 6)
                    }
                    Button {
                        Task { if await model.deleteMarked() { dismiss() } }
                    } label: {
                        HStack {
                            if model.busy { ProgressView().tint(.white) }
                            Text("Delete \(model.marked.count) \(model.marked.count == 1 ? "item" : "items")")
                                .font(.headline)
                        }
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 16)
                        .background(Color.red, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    }
                    .disabled(model.busy)
                    .padding(16)
                }
            }
            .background(Theme.background.ignoresSafeArea())
            .navigationTitle("Marked for deletion")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) { Button("Done") { dismiss() } }
            }
        }
        .presentationDetents([.large])
    }
}

private struct PhotoThumb: View {
    let localID: String
    @State private var image: UIImage?

    var body: some View {
        Color.clear
            .aspectRatio(1, contentMode: .fit)
            .overlay {
                if let image {
                    Image(uiImage: image).resizable().scaledToFill()
                } else {
                    Theme.card
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(alignment: .topTrailing) {
                Image(systemName: "xmark.circle.fill")
                    .symbolRenderingMode(.palette)
                    .foregroundStyle(.white, Color.red)
                    .font(.system(size: 20))
                    .padding(5)
            }
            .contentShape(Rectangle())
            .task(id: localID) {
                guard let asset = PHAsset.fetchAssets(withLocalIdentifiers: [localID], options: nil).firstObject else { return }
                let options = PHImageRequestOptions()
                options.deliveryMode = .opportunistic
                options.isNetworkAccessAllowed = true
                PHImageManager.default().requestImage(for: asset, targetSize: CGSize(width: 300, height: 300), contentMode: .aspectFill, options: options) { img, _ in
                    if let img { DispatchQueue.main.async { image = img } }
                }
            }
    }
}
