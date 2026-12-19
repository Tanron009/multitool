import SwiftUI
import PhotosUI

/// A video picked from the photo library, copied to a temp file we own.
struct PickedMovie: Transferable {
    let url: URL

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(contentType: .movie) { movie in
            SentTransferredFile(movie.url)
        } importing: { received in
            let dest = FileManager.default.temporaryDirectory.appendingPathComponent("picked-\(UUID().uuidString).mov")
            try FileManager.default.copyItem(at: received.file, to: dest)
            return PickedMovie(url: dest)
        }
    }
}

/// Manual import: add a video (saved from TikTok/Instagram to Photos), a link, the caption,
/// or any combination. The video is read together with whatever text you add.
struct ImportSheet: View {
    var onStarted: () async -> Void
    @Environment(\.dismiss) private var dismiss

    @State private var input = ""
    @State private var pickerItem: PhotosPickerItem?
    @State private var movie: PickedMovie?
    @State private var loadingVideo = false
    @State private var working = false
    @State private var errorMessage: String?

    var body: some View {
        NavigationStack {
            ZStack {
                Theme.background.ignoresSafeArea()
                ScrollView {
                    VStack(alignment: .leading, spacing: 22) {
                        videoCard
                        textCard
                        if let e = errorMessage {
                            Label(e, systemImage: "exclamationmark.triangle.fill")
                                .font(.footnote)
                                .foregroundStyle(.red)
                                .transition(.opacity.combined(with: .move(edge: .top)))
                        }
                        importButton
                    }
                    .padding(22)
                    .animation(.spring(response: 0.45, dampingFraction: 0.85), value: movie?.url)
                    .animation(.easeOut(duration: 0.25), value: errorMessage)
                }
                .scrollDismissesKeyboard(.interactively)
                if working { workingOverlay }
            }
            .navigationTitle("Add a recipe")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }.disabled(working)
                }
            }
        }
        .interactiveDismissDisabled(working)
        .onChange(of: pickerItem) { item in
            guard let item else { return }
            Task { await loadMovie(item) }
        }
    }

    // MARK: Pieces

    private var videoCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("Video", systemImage: "video.fill").font(.headline).foregroundStyle(Theme.ink)
            if loadingVideo {
                HStack(spacing: 12) { SpinnerRing(size: 22, lineWidth: 3); Text("Loading video…").foregroundStyle(Theme.inkSoft) }
                    .frame(maxWidth: .infinity, minHeight: 64, alignment: .leading)
            } else if movie != nil {
                HStack(spacing: 12) {
                    Image(systemName: "checkmark.circle.fill").font(.title2).foregroundStyle(Theme.sage)
                    Text("Video added").fontWeight(.semibold).foregroundStyle(Theme.ink)
                    Spacer()
                    Button("Remove") {
                        withAnimation { movie = nil; pickerItem = nil }
                    }
                    .font(.subheadline)
                }
                .transition(.scale(scale: 0.95).combined(with: .opacity))
            } else {
                PhotosPicker(selection: $pickerItem, matching: .videos) {
                    HStack(spacing: 10) {
                        Image(systemName: "photo.on.rectangle.angled")
                        Text("Choose a video").fontWeight(.semibold)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 16)
                    .foregroundStyle(Theme.accent)
                    .background(Theme.accent.opacity(0.12), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                }
                Text("Save the TikTok or Instagram video to your photos first, then pick it here. Or share it from Photos straight to this app.")
                    .font(.footnote).foregroundStyle(Theme.inkSoft)
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .cardStyle()
    }

    private var textCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(movie == nil ? "Link or recipe text" : "Caption or link (optional)", systemImage: "text.alignleft")
                .font(.headline).foregroundStyle(Theme.ink)
            TextEditor(text: $input)
                .frame(minHeight: 110)
                .scrollContentBackground(.hidden)
                .padding(10)
                .background(Theme.background, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            HStack {
                Button {
                    if let s = UIPasteboard.general.string { input = s; Haptics.light() }
                } label: { Label("Paste", systemImage: "doc.on.clipboard") }
                    .font(.subheadline.weight(.semibold))
                Spacer()
            }
            Text(movie == nil
                 ? "A TikTok, Instagram or recipe-page link reads the caption only. Add a video above to read what's said and shown."
                 : "Adding the caption or link helps. It's read together with the video.")
                .font(.footnote).foregroundStyle(Theme.inkSoft)
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .cardStyle()
    }

    private var importButton: some View {
        Button {
            Task { await start() }
        } label: {
            Text("Get the recipe")
                .fontWeight(.bold)
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 17)
                .background(
                    LinearGradient(colors: [Theme.accent, Theme.accent.opacity(0.85)], startPoint: .leading, endPoint: .trailing)
                        .opacity(canImport ? 1 : 0.4),
                    in: RoundedRectangle(cornerRadius: 20, style: .continuous)
                )
                .shadow(color: Theme.accent.opacity(canImport ? 0.35 : 0), radius: 12, x: 0, y: 6)
        }
        .buttonStyle(PressableStyle())
        .disabled(!canImport || working || loadingVideo)
    }

    private var workingOverlay: some View {
        ZStack {
            Color.black.opacity(0.35).ignoresSafeArea()
            VStack(spacing: 18) {
                SpinnerRing(size: 46, lineWidth: 5, color: .white)
                RotatingText(lines: movie == nil
                    ? ["Reading the post…", "Finding the recipe…"]
                    : ["Shrinking the video…", "Uploading…", "Watching the video…", "Listening to every word…", "Writing out each step…"])
                    .font(.headline)
                    .foregroundStyle(.white)
                    .frame(height: 26)
            }
            .padding(30)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 26, style: .continuous))
        }
        .transition(.opacity)
    }

    // MARK: Logic

    /// Mirrors the backend rule: a video, a link, or at least 20 characters of text.
    private var canImport: Bool {
        if movie != nil { return true }
        let t = input.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.contains("http://") || t.contains("https://") || t.count >= 20
    }

    private func loadMovie(_ item: PhotosPickerItem) async {
        loadingVideo = true
        errorMessage = nil
        defer { loadingVideo = false }
        do {
            if let picked = try await item.loadTransferable(type: PickedMovie.self) {
                movie = picked
                Haptics.light()
            } else {
                errorMessage = "Couldn't load that video."
                pickerItem = nil
            }
        } catch {
            errorMessage = "Couldn't load that video."
            pickerItem = nil
        }
    }

    private func start() async {
        errorMessage = nil
        withAnimation { working = true }
        defer { withAnimation { working = false } }
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            if let movie {
                let prepared = try await VideoPrep.prepare(movie.url)
                defer {
                    try? FileManager.default.removeItem(at: prepared)
                    try? FileManager.default.removeItem(at: movie.url)
                }
                let id = try await APIClient.shared.startImport(url: nil, text: text.isEmpty ? nil : text, hasVideo: true)
                await onStarted() // the list shows an "importing" card right away
                let result = try await APIClient.shared.uploadVideo(id: id, fileURL: prepared)
                if result.status == .failed {
                    errorMessage = result.error?.message ?? "Couldn't read that video."
                    Haptics.warning()
                    await onStarted()
                    return
                }
            } else {
                // The backend pulls the first URL out of `text` itself, so a pasted share message works too.
                let id = try await APIClient.shared.startImport(url: nil, text: text)
                let result: Recipe
                do {
                    result = try await APIClient.shared.waitForResult(id: id)
                } catch APIError.timedOut {
                    // Slow, but the server keeps going: the list shows it as importing.
                    Haptics.success()
                    await onStarted()
                    dismiss()
                    return
                }
                if result.status == .failed {
                    errorMessage = result.error?.message ?? "Couldn't import that."
                    Haptics.warning()
                    await onStarted()
                    return
                }
            }
            Haptics.success()
            await onStarted()
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
            Haptics.warning()
        }
    }
}
