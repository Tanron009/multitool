import SwiftUI

struct ShareView: View {
    @ObservedObject var model: ShareModel

    var body: some View {
        ZStack {
            Theme.background.ignoresSafeArea()
            VStack(spacing: 20) {
                Spacer(minLength: 0)
                ZStack {
                    stageContent
                        .id(model.stage.key)
                        .transition(.asymmetric(
                            insertion: .scale(scale: 0.92).combined(with: .opacity),
                            removal: .opacity
                        ))
                }
                Spacer(minLength: 0)
                buttons
            }
            .padding(24)
        }
        .animation(.spring(response: 0.5, dampingFraction: 0.85), value: model.stage.key)
    }

    // MARK: Stages

    @ViewBuilder private var stageContent: some View {
        switch model.stage {
        case .reading:
            progress(["Reading the shared post…"])

        case .askCaption:
            VStack(spacing: 14) {
                Image(systemName: "video.fill.badge.checkmark")
                    .font(.system(size: 40, weight: .semibold))
                    .foregroundStyle(Theme.accent)
                Text("Got the video").font(Theme.serif(26)).foregroundStyle(Theme.ink)
                Text("Add the caption or link if you have it. It's read together with the video.")
                    .font(.subheadline).foregroundStyle(Theme.inkSoft).multilineTextAlignment(.center)
                TextEditor(text: $model.caption)
                    .frame(height: 96)
                    .scrollContentBackground(.hidden)
                    .padding(10)
                    .background(Theme.card, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                Button {
                    if let s = UIPasteboard.general.string { model.caption = s; Haptics.light() }
                } label: { Label("Paste", systemImage: "doc.on.clipboard") }
                    .font(.subheadline.weight(.semibold))
            }

        case .askLinkText:
            VStack(spacing: 14) {
                Image(systemName: "text.badge.plus")
                    .font(.system(size: 40, weight: .semibold))
                    .foregroundStyle(Theme.accent)
                Text("Paste the caption").font(Theme.serif(26)).foregroundStyle(Theme.ink)
                Text("Instagram and TikTok only share the link, not the video or its caption, and I couldn't find the recipe from the link alone. Copy the caption from the post and paste it here. Or save the video to your camera roll and share it from Photos.")
                    .font(.subheadline).foregroundStyle(Theme.inkSoft).multilineTextAlignment(.center)
                if !model.linkNote.isEmpty {
                    Text(model.linkNote)
                        .font(.caption)
                        .foregroundStyle(Theme.inkSoft.opacity(0.8))
                        .multilineTextAlignment(.center)
                        .lineLimit(5)
                }
                TextEditor(text: $model.caption)
                    .frame(height: 110)
                    .scrollContentBackground(.hidden)
                    .padding(10)
                    .background(Theme.card, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                Button {
                    if let s = UIPasteboard.general.string { model.caption = s; Haptics.light() }
                } label: { Label("Paste", systemImage: "doc.on.clipboard") }
                    .font(.subheadline.weight(.semibold))
            }

        case .preparing:
            progress(["Shrinking the video…"])

        case .watching:
            progress(
                ["Uploading…", "Watching the video…", "Listening to every word…", "Writing out each step…"],
                footnote: "Keep this open until it finishes. It can take up to a minute for a long video."
            )

        case .writing:
            progress(
                ["Reading the post…", "Finding the recipe…", "Writing out each step…"],
                footnote: "Keep this open until it finishes. A link with a video can take a minute or two."
            )

        case .stillWorking:
            VStack(spacing: 14) {
                Image(systemName: "hourglass")
                    .font(.system(size: 44, weight: .semibold))
                    .foregroundStyle(Theme.saffron)
                Text("Still working on it").font(Theme.serif(26)).foregroundStyle(Theme.ink)
                Text("This one is slow, but it keeps importing in the background. Open the app in a minute and it should be there.")
                    .font(.subheadline).foregroundStyle(Theme.inkSoft).multilineTextAlignment(.center)
            }

        case .done(let recipe):
            VStack(spacing: 14) {
                SuccessBadge()
                Text(recipe.title ?? "Recipe saved")
                    .font(Theme.serif(26))
                    .foregroundStyle(Theme.ink)
                    .multilineTextAlignment(.center)
                Text(summary(recipe)).font(.subheadline).foregroundStyle(Theme.inkSoft)
                Text("Open the app to read it and start cooking.")
                    .font(.footnote).foregroundStyle(Theme.inkSoft)
            }

        case .failed(let message):
            VStack(spacing: 14) {
                Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 46)).foregroundStyle(.orange)
                Text("Couldn't save this recipe").font(Theme.serif(24)).foregroundStyle(Theme.ink)
                Text(message).font(.subheadline).foregroundStyle(Theme.inkSoft).multilineTextAlignment(.center)
            }
        }
    }

    private func progress(_ lines: [String], footnote: String? = nil) -> some View {
        VStack(spacing: 20) {
            SpinnerRing(size: 60, lineWidth: 6)
            RotatingText(lines: lines)
                .font(.headline)
                .foregroundStyle(Theme.ink)
                .frame(height: 26)
            if let footnote {
                Text(footnote).font(.footnote).foregroundStyle(Theme.inkSoft).multilineTextAlignment(.center)
            }
        }
    }

    // MARK: Buttons

    @ViewBuilder private var buttons: some View {
        switch model.stage {
        case .askCaption:
            VStack(spacing: 10) {
                Button { model.submitVideo() } label: { primaryLabel("Read the video") }
                    .buttonStyle(PressableStyle())
                Button("Cancel") { model.close() }.foregroundStyle(Theme.inkSoft)
            }
        case .askLinkText:
            VStack(spacing: 10) {
                Button { model.submitLinkText() } label: { primaryLabel("Read the caption") }
                    .buttonStyle(PressableStyle())
                    .disabled(model.caption.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    .opacity(model.caption.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? 0.5 : 1)
                Button("Cancel") { model.close() }.foregroundStyle(Theme.inkSoft)
            }
        case .done:
            Button { model.close() } label: { primaryLabel("Done") }.buttonStyle(PressableStyle())
        default:
            Button("Close") { model.close() }.foregroundStyle(Theme.inkSoft).padding(.vertical, 8)
        }
    }

    private func primaryLabel(_ text: String) -> some View {
        Text(text)
            .fontWeight(.bold)
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 16)
            .background(
                LinearGradient(colors: [Theme.accent, Theme.accent.opacity(0.85)], startPoint: .leading, endPoint: .trailing),
                in: RoundedRectangle(cornerRadius: 20, style: .continuous)
            )
            .shadow(color: Theme.accent.opacity(0.35), radius: 12, x: 0, y: 6)
    }

    private func summary(_ r: Recipe) -> String {
        let i = r.ingredients?.count ?? 0
        let s = r.steps?.count ?? 0
        return "\(i) ingredient\(i == 1 ? "" : "s") · \(s) step\(s == 1 ? "" : "s")"
    }
}

/// A green circle that pops in with a springy checkmark.
struct SuccessBadge: View {
    @State private var shown = false

    var body: some View {
        ZStack {
            Circle().fill(Theme.sage.opacity(0.18)).frame(width: 118, height: 118).scaleEffect(shown ? 1 : 0.4)
            Circle().fill(Theme.sage).frame(width: 80, height: 80).scaleEffect(shown ? 1 : 0.2)
            Image(systemName: "checkmark")
                .font(.system(size: 36, weight: .bold))
                .foregroundStyle(.white)
                .scaleEffect(shown ? 1 : 0.1)
                .opacity(shown ? 1 : 0)
        }
        .onAppear { withAnimation(.spring(response: 0.55, dampingFraction: 0.6)) { shown = true } }
    }
}
