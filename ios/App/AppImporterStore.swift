import SwiftUI
import UIKit

// The App Importer keeps imported .ipa files unpacked on the phone:
//   Application Support/AppImporter/Apps/<id>/<Name>.app   the app itself
//   Application Support/AppImporter/Apps/<id>/icon.png      its icon, if one could be found
//   Application Support/AppImporter/Data/<id>/              the app's own data (Documents, Library, tmp); stays when you update the app
//   Application Support/AppImporter/apps.json               the list
//
// This file imports, lists and removes apps. AppLauncher.swift prepares (patches + signs) and starts them.

struct ImportedApp: Codable, Identifiable, Equatable {
    var id: String
    var name: String
    var bundleID: String
    var version: String
    var build: String
    var minOS: String
    var appFolderName: String
    var executableName: String
    var hasIcon: Bool
    var encrypted: Bool
    var hasArm64: Bool
    var importedAt: Date
    /// Set after the launcher has patched the executable and signed the bundle with your certificate.
    var prepared: Bool?
    var segCountMismatch: Bool?
}

enum ImporterPaths {
    static var root: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("AppImporter", isDirectory: true)
    }
    static var appsDir: URL { root.appendingPathComponent("Apps", isDirectory: true) }
    static var dataDir: URL { root.appendingPathComponent("Data", isDirectory: true) }
    static var indexFile: URL { root.appendingPathComponent("apps.json") }

    static func folder(_ app: ImportedApp) -> URL { appsDir.appendingPathComponent(app.id, isDirectory: true) }
    static func bundle(_ app: ImportedApp) -> URL { folder(app).appendingPathComponent(app.appFolderName, isDirectory: true) }
    static func icon(_ app: ImportedApp) -> URL { folder(app).appendingPathComponent("icon.png") }
    static func data(_ app: ImportedApp) -> URL { dataDir.appendingPathComponent(app.id, isDirectory: true) }

    /// Total size of a folder in bytes (symlinks are not followed).
    static func size(of url: URL) -> Int64 {
        let keys: [URLResourceKey] = [.totalFileAllocatedSizeKey, .isRegularFileKey]
        guard let en = FileManager.default.enumerator(at: url, includingPropertiesForKeys: keys, options: []) else { return 0 }
        var total: Int64 = 0
        for case let u as URL in en {
            guard let v = try? u.resourceValues(forKeys: Set(keys)), v.isRegularFile == true else { continue }
            total += Int64(v.totalFileAllocatedSize ?? 0)
        }
        return total
    }
}

struct ImportFailure: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

private final class ProgressBox {
    let fn: (Double) -> Void
    init(_ fn: @escaping (Double) -> Void) { self.fn = fn }
}

enum ImporterEngine {
    /// Unpacks an .ipa, reads it and moves it into place. Runs off the main thread.
    /// `existing` is the current list: importing an app with the same bundle ID updates it and keeps its data.
    static func importIPA(at source: URL, existing: [ImportedApp], progress: @escaping (Double) -> Void) throws -> ImportedApp {
        let fm = FileManager.default
        let tmp = fm.temporaryDirectory.appendingPathComponent("import-" + UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tmp) }

        let scoped = source.startAccessingSecurityScopedResource()
        defer { if scoped { source.stopAccessingSecurityScopedResource() } }

        let extracted = tmp.appendingPathComponent("x", isDirectory: true)
        var zipPath = source.path
        var result = unzip(zipPath, to: extracted, progress: progress)
        if result.code == 1 {
            // Could not open it in place (for example it is still in iCloud): copy it first, which downloads it.
            let copy = tmp.appendingPathComponent("source.ipa")
            do { try fm.copyItem(at: source, to: copy) } catch { throw ImportFailure(message: "Could not read that file.") }
            zipPath = copy.path
            result = unzip(zipPath, to: extracted, progress: progress)
        }
        if result.code != 0 { throw ImportFailure(message: result.message) }

        let payload = extracted.appendingPathComponent("Payload", isDirectory: true)
        let items = (try? fm.contentsOfDirectory(atPath: payload.path)) ?? []
        guard let appName = items.first(where: { $0.hasSuffix(".app") }) else {
            throw ImportFailure(message: "No app found inside that file. An .ipa has a Payload folder with an .app in it.")
        }
        let appDir = payload.appendingPathComponent(appName, isDirectory: true)

        guard let infoData = try? Data(contentsOf: appDir.appendingPathComponent("Info.plist")),
              let info = (try? PropertyListSerialization.propertyList(from: infoData, options: [], format: nil)) as? [String: Any],
              let bundleID = info["CFBundleIdentifier"] as? String,
              let exec = info["CFBundleExecutable"] as? String else {
            throw ImportFailure(message: "That app's Info.plist is missing or unreadable.")
        }

        var macho = rs_macho_info()
        rs_macho_inspect(appDir.appendingPathComponent(exec).path, &macho)
        guard macho.valid != 0 else { throw ImportFailure(message: "That app's main file is missing or is not an iOS program.") }

        let id = existing.first(where: { $0.bundleID == bundleID })?.id ?? UUID().uuidString
        let app = ImportedApp(
            id: id,
            name: (info["CFBundleDisplayName"] as? String) ?? (info["CFBundleName"] as? String) ?? appName.replacingOccurrences(of: ".app", with: ""),
            bundleID: bundleID,
            version: (info["CFBundleShortVersionString"] as? String) ?? "?",
            build: (info["CFBundleVersion"] as? String) ?? "",
            minOS: (info["MinimumOSVersion"] as? String) ?? "",
            appFolderName: appName,
            executableName: exec,
            hasIcon: false,
            encrypted: macho.encrypted != 0,
            hasArm64: macho.has_arm64 != 0,
            importedAt: Date())

        var finished = app
        let dest = ImporterPaths.folder(app)
        try? fm.removeItem(at: dest)   // an update replaces the old copy; the data folder is separate and stays
        try fm.createDirectory(at: dest, withIntermediateDirectories: true)
        try fm.moveItem(at: appDir, to: ImporterPaths.bundle(app))
        finished.hasIcon = extractIcon(info: info, appDir: ImporterPaths.bundle(app), to: ImporterPaths.icon(app))

        let data = ImporterPaths.data(app)
        for sub in ["Documents", "Library", "tmp"] {
            try? fm.createDirectory(at: data.appendingPathComponent(sub, isDirectory: true), withIntermediateDirectories: true)
        }
        // Big and re-downloadable: keep these out of iCloud/iTunes backups.
        var excluded = URLResourceValues()
        excluded.isExcludedFromBackup = true
        var root = ImporterPaths.root
        try? root.setResourceValues(excluded)
        return finished
    }

    private static func unzip(_ path: String, to dest: URL, progress: @escaping (Double) -> Void) -> (code: Int32, message: String) {
        let box = ProgressBox(progress)
        let ctx = Unmanaged.passRetained(box).toOpaque()
        defer { Unmanaged<ProgressBox>.fromOpaque(ctx).release() }
        var err = [CChar](repeating: 0, count: 512)
        let rc = rs_unzip(path, dest.path, { fraction, context in
            guard let context else { return }
            Unmanaged<ProgressBox>.fromOpaque(context).takeUnretainedValue().fn(fraction)
        }, ctx, &err, err.count)
        return (rc, String(cString: err))
    }

    /// Finds the biggest loose icon PNG; falls back to the app's asset catalog. Saves a normal PNG next to the app.
    private static func extractIcon(info: [String: Any], appDir: URL, to dest: URL) -> Bool {
        var names: [String] = []
        for key in ["CFBundleIcons", "CFBundleIcons~ipad"] {
            if let icons = info[key] as? [String: Any], let primary = icons["CFBundlePrimaryIcon"] as? [String: Any] {
                names += (primary["CFBundleIconFiles"] as? [String]) ?? []
                if let n = primary["CFBundleIconName"] as? String { names.append(n) }
            }
        }
        names += (info["CFBundleIconFiles"] as? [String]) ?? []
        if let n = info["CFBundleIconFile"] as? String { names.append(n) }

        let files = (try? FileManager.default.contentsOfDirectory(atPath: appDir.path)) ?? []
        let pngs = files.filter { $0.lowercased().hasSuffix(".png") }
        var candidates = pngs.filter { f in names.contains { n in f.hasPrefix((n as NSString).deletingPathExtension) } }
        if candidates.isEmpty { candidates = pngs.filter { $0.hasPrefix("AppIcon") } }

        func fileSize(_ f: String) -> Int {
            ((try? FileManager.default.attributesOfItem(atPath: appDir.appendingPathComponent(f).path))?[.size] as? Int) ?? 0
        }
        if let best = candidates.max(by: { fileSize($0) < fileSize($1) }),
           let image = UIImage(contentsOfFile: appDir.appendingPathComponent(best).path),
           let data = image.pngData() {
            return (try? data.write(to: dest)) != nil
        }
        if let bundle = Bundle(url: appDir) {
            for n in names {
                if let image = UIImage(named: n, in: bundle, compatibleWith: nil), let data = image.pngData() {
                    return (try? data.write(to: dest)) != nil
                }
            }
        }
        return false
    }
}

@MainActor
final class AppImporterStore: ObservableObject {
    static let shared = AppImporterStore()

    @Published private(set) var apps: [ImportedApp] = []
    @Published var importingName: String?
    @Published var importProgress: Double = 0
    @Published var message: String?

    private init() { load() }

    private func load() {
        guard let data = try? Data(contentsOf: ImporterPaths.indexFile),
              let list = try? JSONDecoder().decode([ImportedApp].self, from: data) else { return }
        // Forget entries whose files are gone.
        apps = list.filter { FileManager.default.fileExists(atPath: ImporterPaths.bundle($0).path) }
    }

    private func save() {
        try? FileManager.default.createDirectory(at: ImporterPaths.root, withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(apps) { try? data.write(to: ImporterPaths.indexFile, options: .atomic) }
    }

    func importFiles(_ urls: [URL]) {
        guard importingName == nil else { message = "Wait for the current import to finish."; return }
        let queue = urls
        guard !queue.isEmpty else { return }
        Task {
            for url in queue { await importOne(url) }
        }
    }

    private func importOne(_ url: URL) async {
        importingName = url.deletingPathExtension().lastPathComponent
        importProgress = 0
        let existing = apps
        let updateProgress: @Sendable (Double) -> Void = { [weak self] fraction in
            Task { @MainActor in
                guard let self else { return }
                if fraction - self.importProgress > 0.01 || fraction >= 1 { self.importProgress = fraction }
            }
        }
        let result: Result<ImportedApp, Error> = await Task.detached(priority: .userInitiated) {
            do { return .success(try ImporterEngine.importIPA(at: url, existing: existing, progress: updateProgress)) }
            catch { return .failure(error) }
        }.value
        importingName = nil
        switch result {
        case .success(let app):
            if let i = apps.firstIndex(where: { $0.id == app.id }) { apps[i] = app } else { apps.insert(app, at: 0) }
            save()
            Haptics.success()
            if app.encrypted {
                message = "\(app.name) was added, but it is still encrypted by the App Store. It can't run until it is decrypted."
            } else if !app.hasArm64 {
                message = "\(app.name) was added, but it has no code for iPhones (arm64)."
            }
        case .failure(let error):
            message = error.localizedDescription
            Haptics.warning()
        }
    }

    func update(_ app: ImportedApp) {
        if let i = apps.firstIndex(where: { $0.id == app.id }) { apps[i] = app; save() }
    }

    func remove(_ app: ImportedApp, deleteData: Bool) {
        try? FileManager.default.removeItem(at: ImporterPaths.folder(app))
        if deleteData { try? FileManager.default.removeItem(at: ImporterPaths.data(app)) }
        apps.removeAll { $0.id == app.id }
        save()
    }
}
