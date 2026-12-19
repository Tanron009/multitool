import SwiftUI
import UIKit
import UniformTypeIdentifiers

// App Importer screen: pick .ipa files, see what was imported, remove apps, and run the setup check.

struct AppImporterView: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var store = AppImporterStore.shared
    @State private var picking = false
    @State private var showCheck = false
    @State private var confirmRemove: ImportedApp?
    @State private var openInfo: ImportedApp?

    private static let ipaTypes: [UTType] = [UTType(filenameExtension: "ipa"), UTType.zip, UTType.data].compactMap { $0 }

    var body: some View {
        ZStack {
            Theme.background.ignoresSafeArea()
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    header
                    if let name = store.importingName { importingCard(name) }
                    if store.apps.isEmpty && store.importingName == nil {
                        emptyState
                    } else {
                        ForEach(store.apps) { app in
                            AppRow(app: app, onOpen: { openInfo = app }, onRemove: { confirmRemove = app })
                        }
                    }
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 40)
            }
        }
        .fileImporter(isPresented: $picking, allowedContentTypes: Self.ipaTypes, allowsMultipleSelection: true) { result in
            if case .success(let urls) = result { store.importFiles(urls) }
        }
        .sheet(isPresented: $showCheck) { SetupCheckView() }
        .sheet(item: $openInfo) { app in LaunchSheet(app: app) }
        .confirmationDialog("Remove this app?", isPresented: Binding(get: { confirmRemove != nil }, set: { if !$0 { confirmRemove = nil } }), titleVisibility: .visible) {
            if let app = confirmRemove {
                Button("Remove the app, keep its data") { store.remove(app, deleteData: false) }
                Button("Remove the app and its data", role: .destructive) { store.remove(app, deleteData: true) }
            }
            Button("Cancel", role: .cancel) {}
        }
        .alert("App Importer", isPresented: Binding(get: { store.message != nil }, set: { if !$0 { store.message = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(store.message ?? "")
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("App Importer").font(Theme.serif(36)).foregroundStyle(Theme.ink)
                    Text(store.apps.isEmpty ? "Import .ipa files" : "\(store.apps.count) app\(store.apps.count == 1 ? "" : "s") imported")
                        .font(.subheadline).foregroundStyle(Theme.inkSoft)
                }
                Spacer()
                Button { dismiss() } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 16, weight: .bold))
                        .foregroundStyle(Theme.inkSoft)
                        .frame(width: 44, height: 44)
                        .background(Theme.card, in: Circle())
                        .shadow(color: .black.opacity(0.06), radius: 8, x: 0, y: 3)
                }
                .buttonStyle(PressableStyle())
                .accessibilityLabel("Close")
            }
            HStack(spacing: 10) {
                Button { picking = true } label: {
                    Label("Import an .ipa file", systemImage: "square.and.arrow.down")
                        .font(.system(size: 16, weight: .semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 15)
                        .foregroundStyle(.white)
                        .background(LinearGradient(colors: Tool.importer.colors, startPoint: .topLeading, endPoint: .bottomTrailing),
                                    in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                        .shadow(color: (Tool.importer.colors.last ?? .clear).opacity(0.35), radius: 10, x: 0, y: 6)
                }
                .buttonStyle(PressableStyle())
                .disabled(store.importingName != nil)
                Button { showCheck = true } label: {
                    Image(systemName: "checkmark.shield")
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(Theme.accent)
                        .frame(width: 54, height: 50)
                        .background(Theme.card, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                        .shadow(color: .black.opacity(0.06), radius: 8, x: 0, y: 3)
                }
                .buttonStyle(PressableStyle())
                .accessibilityLabel("Setup check")
            }
        }
        .padding(.top, 12)
    }

    private func importingCard(_ name: String) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Importing \(name)").font(Theme.serif(17)).foregroundStyle(Theme.ink).lineLimit(1)
            ProgressView(value: store.importProgress).tint(Theme.accent)
            Text(store.importProgress < 1 ? "Unpacking… \(Int(store.importProgress * 100))%" : "Finishing up…")
                .font(.footnote).foregroundStyle(Theme.inkSoft)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .cardStyle(radius: 22)
    }

    private var emptyState: some View {
        VStack(spacing: 10) {
            ZStack {
                Circle().fill((Tool.importer.colors.last ?? .gray).opacity(0.14)).frame(width: 96, height: 96)
                Image(systemName: "shippingbox").font(.system(size: 40, weight: .semibold)).foregroundStyle(Tool.importer.colors.last ?? .gray)
            }
            Text("No apps yet").font(Theme.serif(21)).foregroundStyle(Theme.ink)
            Text("Import a decrypted .ipa file and it is unpacked here, with its own data folder that stays when you close the app. Tap the shield to check what this install supports.")
                .font(.subheadline)
                .multilineTextAlignment(.center)
                .foregroundStyle(Theme.inkSoft)
                .padding(.horizontal, 12)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 40)
    }
}

// MARK: - One imported app

private struct AppRow: View {
    let app: ImportedApp
    let onOpen: () -> Void
    let onRemove: () -> Void
    @State private var appSize: Int64?
    @State private var dataSize: Int64?

    private var problem: String? {
        if app.encrypted { return "Still encrypted by the App Store. It can't run until it is decrypted." }
        if !app.hasArm64 { return "No code for iPhones (arm64) in this app." }
        return nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 14) {
                icon
                VStack(alignment: .leading, spacing: 3) {
                    Text(app.name).font(Theme.serif(18)).foregroundStyle(Theme.ink).lineLimit(1)
                    Text(app.bundleID).font(.footnote).foregroundStyle(Theme.inkSoft).lineLimit(1)
                    Text(versionLine).font(.footnote).foregroundStyle(Theme.inkSoft)
                }
                Spacer(minLength: 0)
                Button(action: onRemove) {
                    Image(systemName: "trash").font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.inkSoft).frame(width: 32, height: 32)
                }
                .buttonStyle(PressableStyle())
                .accessibilityLabel("Remove")
            }
            if let problem {
                Label(problem, systemImage: "exclamationmark.triangle.fill")
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(.red)
            }
            HStack {
                Text(sizeLine).font(.footnote).foregroundStyle(Theme.inkSoft)
                Spacer()
                Button(action: onOpen) {
                    Label("Open", systemImage: "play.fill")
                        .font(.system(size: 15, weight: .semibold))
                        .padding(.horizontal, 16).padding(.vertical, 9)
                        .foregroundStyle(Theme.ink)
                        .background(Theme.saffron, in: Capsule())
                }
                .buttonStyle(PressableStyle())
            }
        }
        .padding(16)
        .cardStyle(radius: 22)
        .task(id: app.id + app.build + "\(app.importedAt.timeIntervalSince1970)") {
            let a = app
            let sizes: (Int64, Int64) = await Task.detached(priority: .utility) {
                (ImporterPaths.size(of: ImporterPaths.bundle(a)), ImporterPaths.size(of: ImporterPaths.data(a)))
            }.value
            appSize = sizes.0
            dataSize = sizes.1
        }
    }

    @ViewBuilder private var icon: some View {
        Group {
            if app.hasIcon, let image = UIImage(contentsOfFile: ImporterPaths.icon(app).path) {
                Image(uiImage: image).resizable().scaledToFill()
            } else {
                ZStack {
                    LinearGradient(colors: Tool.importer.colors, startPoint: .topLeading, endPoint: .bottomTrailing)
                    Image(systemName: "app.dashed").font(.system(size: 24, weight: .semibold)).foregroundStyle(.white)
                }
            }
        }
        .frame(width: 58, height: 58)
        .clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
        .shadow(color: .black.opacity(0.12), radius: 6, x: 0, y: 3)
    }

    private var versionLine: String {
        var s = "Version \(app.version)"
        if !app.build.isEmpty && app.build != app.version { s += " (\(app.build))" }
        if !app.minOS.isEmpty { s += "  ·  iOS \(app.minOS)+" }
        return s
    }

    private var sizeLine: String {
        guard let appSize, let dataSize else { return "Measuring…" }
        return "App \(Fmt.bytes(appSize))  ·  data \(Fmt.bytes(dataSize))"
    }
}
