import SwiftUI

struct RecipeShareApp: App {
    // Lets the video player turn the screen sideways while the rest of the app stays in portrait.
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @Environment(\.scenePhase) private var scenePhase

    init() {
        Task { @MainActor in TorrentStore.shared.startIfUnfinishedTorrentsSaved() }
    }

    var body: some Scene {
        WindowGroup {
            HomeView()
                .tint(Theme.accent)
                // A .torrent file or magnet link opened with this app (from Files, Safari, ...).
                .onOpenURL { url in
                    Task { @MainActor in
                        // A folder shared from the Files app goes to the Videos tool.
                        if VideoImportCenter.shared.handleIncoming(url) { return }
                        // multitool://certificate?... comes back from SideStore; anything else is a torrent or magnet link.
                        if !CertificateStore.shared.handleCallback(url) { TorrentStore.shared.handleOpen(url) }
                    }
                }
        }
        .onChange(of: scenePhase) { phase in
            switch phase {
            case .background: Task { @MainActor in TorrentStore.shared.appWentToBackground() }
            case .active: Task { @MainActor in TorrentStore.shared.appBecameActive() }
            default: break
            }
        }
    }
}
