import SwiftUI
import UIKit

// Opening an imported app (a port of LiveContainer's JIT-less launch, AGPL-3.0, see Launcher/NOTICE.md):
//  1. prepare: turn the app's executable into a loadable library and sign every file in it with your certificate
//  2. restart Multitool; at startup (main.swift) the new process loads the app and runs its main()
// The app then owns the whole process. To get back here, close it fully from the app switcher.

enum AppPreparer {
    struct Outcome { var segCountMismatch: Bool }

    /// Runs off the main thread. Throws an ImportFailure with a readable message.
    static func prepare(_ app: ImportedApp, p12: Data, password: String, status: @escaping (String) -> Void) throws -> Outcome {
        let fm = FileManager.default
        let bundle = ImporterPaths.bundle(app)
        let exec = bundle.appendingPathComponent(app.executableName).path
        guard fm.fileExists(atPath: exec) else { throw ImportFailure(message: "The app's executable is missing. Remove the app and import it again.") }

        var mismatch = app.segCountMismatch ?? false
        let needPatch = !(app.prepared ?? false)

        if needPatch {
            status("Preparing the app's code…")
            // copy, delete, move: avoids a code-signing kill when the file was mapped before
            let backup = bundle.appendingPathComponent(app.executableName + "_RSPatchBackup").path
            try? fm.removeItem(atPath: backup)
            try fm.copyItem(atPath: exec, toPath: backup)
            try fm.removeItem(atPath: exec)
            try fm.moveItem(atPath: backup, toPath: exec)

            var has64 = false
            var encrypted = false
            var segMismatch = false
            let err = LCParseMachO(exec, false) { path, header, _, _, size in
                guard let path, let header else { return }
                if header.pointee.cputype == CPU_TYPE_ARM64 {
                    has64 = true
                    let result = LCPatchExecSlice(path, header, size, false)
                    if result & Int32(PATCH_EXEC_RESULT_SEG_COUNT_MISMATCH | PATCH_EXEC_RESULT_MISALIGNED_LINKEDIT_STRING_POOL) != 0 { segMismatch = true }
                } else {
                    header.pointee.filetype = UInt32(MH_DYLIB)
                }
                if LCIsMachOEncrypted(header) { encrypted = true }
            }
            if let err { throw ImportFailure(message: err) }
            if encrypted { throw ImportFailure(message: "This app is still encrypted by the App Store. It has to be decrypted first.") }
            if !has64 { throw ImportFailure(message: "This app has no 64-bit iPhone code, so it can't run.") }
            mismatch = segMismatch
            LCPatchAppBundleFixupARM64eSlice(bundle)
        }

        // Sign when it was just patched, or when iOS no longer accepts the signature (a new certificate, for example).
        if needPatch || !checkCodeSignature(exec) {
            status("Signing with your certificate…")
            let sema = DispatchSemaphore(value: 0)
            var ok = false
            var failure: Error?
            _ = SecuritySigner.sign(withAppURL: bundle, key: p12, pass: password) { success, error in
                ok = success; failure = error; sema.signal()
            }
            sema.wait()
            if !ok { throw ImportFailure(message: "Signing failed: \(failure?.localizedDescription ?? "unknown error")") }
            guard checkCodeSignature(exec) else {
                throw ImportFailure(message: "iOS does not accept the signature on this app. Import the certificate again from the Setup check and retry.")
            }
        }
        return Outcome(segCountMismatch: mismatch)
    }
}

extension AppImporterStore {
    /// Prepares the app, then restarts Multitool into it. Returns an error text, or nil when the restart has been requested.
    func launch(_ app: ImportedApp, status: @escaping @MainActor (String) -> Void) async -> String? {
        guard let creds = CertificateStore.shared.credentials() else {
            return "No signing certificate yet. Open the Setup check (shield button) and import it from SideStore first."
        }
        let outcome: Result<AppPreparer.Outcome, Error> = await Task.detached(priority: .userInitiated) {
            do {
                return .success(try AppPreparer.prepare(app, p12: creds.data, password: creds.password) { text in
                    Task { @MainActor in status(text) }
                })
            } catch { return .failure(error) }
        }.value
        switch outcome {
        case .failure(let error):
            return error.localizedDescription
        case .success(let result):
            var updated = app
            updated.prepared = true
            updated.segCountMismatch = result.segCountMismatch
            update(updated)
            status("Restarting Multitool into \(app.name)…")
            try? FileManager.default.createDirectory(at: ImporterPaths.data(app), withIntermediateDirectories: true)
            RSLauncherRestartIntoRequest([
                "bundlePath": ImporterPaths.bundle(app).path,
                "homePath": ImporterPaths.data(app).path,
                "segCountMismatch": result.segCountMismatch,
            ])
            return nil
        }
    }
}

// MARK: - Open sheet

struct LaunchSheet: View {
    let app: ImportedApp
    @Environment(\.dismiss) private var dismiss
    @ObservedObject private var cert = CertificateStore.shared
    @State private var working = false
    @State private var status = ""
    @State private var failure: String?

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Text(app.name).font(Theme.serif(26)).foregroundStyle(Theme.ink)
                    Text("Multitool will close and open again as \(app.name). Its data stays in its own folder, and stays after you leave it.")
                        .foregroundStyle(Theme.ink)
                    Text("To come back to this menu, close the app fully from the app switcher and open Multitool again.")
                        .foregroundStyle(Theme.inkSoft)
                    if !cert.hasCertificate {
                        Text("Needs your signing certificate first: open the Setup check (shield button) and tap Import from SideStore.")
                            .font(.footnote.weight(.medium)).foregroundStyle(.red)
                    }
                    if app.encrypted || !app.hasArm64 {
                        Text(app.encrypted ? "This app is still encrypted, so it will not run." : "This app has no iPhone (arm64) code, so it will not run.")
                            .font(.footnote.weight(.medium)).foregroundStyle(.red)
                    }
                    if let failure {
                        Text(failure).font(.footnote).foregroundStyle(.red).textSelection(.enabled)
                    }
                    if working {
                        HStack(spacing: 10) { ProgressView(); Text(status).font(.subheadline).foregroundStyle(Theme.inkSoft) }
                    }
                    Button {
                        working = true; failure = nil; status = "Starting…"
                        Task {
                            let error = await AppImporterStore.shared.launch(app) { status = $0 }
                            if let error { failure = error; working = false; Haptics.warning() }
                        }
                    } label: {
                        Text(working ? "Opening…" : "Open \(app.name)")
                            .font(.system(size: 16, weight: .semibold))
                            .frame(maxWidth: .infinity).padding(.vertical, 14)
                            .foregroundStyle(.white)
                            .background(Theme.accent, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    }
                    .buttonStyle(PressableStyle())
                    .disabled(working || !cert.hasCertificate || app.encrypted || !app.hasArm64)
                    .opacity((working || !cert.hasCertificate) ? 0.5 : 1)
                }
                .padding(20)
            }
            .background(Theme.background.ignoresSafeArea())
            .toolbar { ToolbarItem(placement: .navigationBarTrailing) { Button("Done") { dismiss() } } }
        }
        .presentationDetents([.medium, .large])
    }
}
