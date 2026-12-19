import SwiftUI
import Security
import UIKit

// A tiny app for checking what an imported app can do inside Multitool's launcher.
// Each row runs one check and shows ok / fail with the details. "Copy report" puts everything in the clipboard.

@main
struct LauncherTestApp: App {
    var body: some Scene { WindowGroup { ContentView() } }
}

struct Check: Identifiable {
    let id = UUID()
    let name: String
    var result: String = "not run"
    var passed: Bool?
}

@MainActor
final class Checker: ObservableObject {
    @Published var checks: [Check] = []
    @Published var launchCount = 0
    @Published var info: [(String, String)] = []

    private let fm = FileManager.default
    private var docs: URL { fm.urls(for: .documentDirectory, in: .userDomainMask)[0] }

    init() {
        launchCount = bumpLaunchCounter()
        info = Self.environmentInfo()
        checks = [
            Check(name: "Documents: write and read a file"),
            Check(name: "Documents: file from an earlier launch"),
            Check(name: "tmp: write and read a file"),
            Check(name: "Preferences (UserDefaults): write and read"),
            Check(name: "Preferences: value from an earlier launch"),
            Check(name: "Keychain: save and read"),
            Check(name: "Keychain: value from an earlier launch"),
            Check(name: "Keychain: save with an access group"),
            Check(name: "App group container"),
            Check(name: "Internet: load a web page"),
            Check(name: "Bundle: read own Info.plist and resources"),
        ]
    }

    // The counter lives in three places, so we can tell which kinds of data survive a restart.
    private func bumpLaunchCounter() -> Int {
        let file = docs.appendingPathComponent("launch-count.txt")
        let old = (try? String(contentsOf: file)).flatMap { Int($0) } ?? 0
        let new = old + 1
        try? String(new).write(to: file, atomically: true, encoding: .utf8)
        UserDefaults.standard.set(new, forKey: "launchCount")
        Self.keychainSet(account: "launchCount", value: String(new))
        return new
    }

    static func environmentInfo() -> [(String, String)] {
        [
            ("iOS", UIDevice.current.systemVersion),
            ("Bundle ID", Bundle.main.bundleIdentifier ?? "nil"),
            ("Bundle path", Bundle.main.bundlePath),
            ("Executable", Bundle.main.executablePath ?? "nil"),
            ("HOME", NSHomeDirectory()),
            ("tmp", NSTemporaryDirectory()),
            ("Process name", ProcessInfo.processInfo.processName),
        ]
    }

    // MARK: keychain helpers
    private static let service = "com.tanorn.launchertest"

    @discardableResult
    static func keychainSet(account: String, value: String, group: String? = nil) -> OSStatus {
        var base: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account]
        if let group { base[kSecAttrAccessGroup as String] = group }
        SecItemDelete(base as CFDictionary)
        var add = base
        add[kSecValueData as String] = Data(value.utf8)
        return SecItemAdd(add as CFDictionary, nil)
    }

    static func keychainGet(account: String) -> (String?, OSStatus) {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account,
                                kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne]
        var out: CFTypeRef?
        let st = SecItemCopyMatching(q as CFDictionary, &out)
        return ((out as? Data).flatMap { String(data: $0, encoding: .utf8) }, st)
    }

    // MARK: running
    func runAll() async {
        for i in checks.indices { await run(i) }
    }

    func run(_ i: Int) async {
        var c = checks[i]
        let (ok, text) = await execute(c.name)
        c.passed = ok; c.result = text
        checks[i] = c
    }

    private func execute(_ name: String) async -> (Bool, String) {
        switch name {
        case "Documents: write and read a file":
            let f = docs.appendingPathComponent("test.txt")
            let v = "hello \(Date().timeIntervalSince1970)"
            do { try v.write(to: f, atomically: true, encoding: .utf8); let r = try String(contentsOf: f); return (r == v, f.path) }
            catch { return (false, "\(error)") }
        case "Documents: file from an earlier launch":
            let n = (try? String(contentsOf: docs.appendingPathComponent("launch-count.txt"))) ?? "missing"
            return (launchCount > 1 ? n == String(launchCount) : true, "file says launch \(n), this is launch \(launchCount)" + (launchCount == 1 ? " (first launch: close the app fully and open it again, then re-run)" : ""))
        case "tmp: write and read a file":
            let f = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("t.txt")
            do { try "x".write(to: f, atomically: true, encoding: .utf8); return ((try String(contentsOf: f)) == "x", f.path) }
            catch { return (false, "\(error)") }
        case "Preferences (UserDefaults): write and read":
            let v = UUID().uuidString
            UserDefaults.standard.set(v, forKey: "probe")
            return (UserDefaults.standard.string(forKey: "probe") == v, "ok")
        case "Preferences: value from an earlier launch":
            let n = UserDefaults.standard.integer(forKey: "launchCount")
            return (launchCount > 1 ? n == launchCount : true, "defaults say launch \(n), this is launch \(launchCount)")
        case "Keychain: save and read":
            let st = Self.keychainSet(account: "probe", value: "secret")
            let (v, rs) = Self.keychainGet(account: "probe")
            return (st == errSecSuccess && v == "secret", "save status \(st), read status \(rs)")
        case "Keychain: value from an earlier launch":
            let (v, st) = Self.keychainGet(account: "launchCount")
            return (launchCount > 1 ? v == String(launchCount) : true, "keychain says launch \(v ?? "nil") (status \(st)), this is launch \(launchCount)")
        case "Keychain: save with an access group":
            // Needs a keychain-access-groups entitlement; failing here is expected without one.
            let st = Self.keychainSet(account: "grouped", value: "x", group: "com.tanorn.launchertest")
            return (st == errSecSuccess, "status \(st) (-34018 means no keychain group)")
        case "App group container":
            let url = fm.containerURL(forSecurityApplicationGroupIdentifier: "group.com.tanorn.launchertest")
            return (url != nil, url?.path ?? "no container (expected without an app group)")
        case "Internet: load a web page":
            do {
                let (_, resp) = try await URLSession.shared.data(from: URL(string: "https://www.apple.com/library/test/success.html")!)
                let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
                return (code == 200, "HTTP \(code)")
            } catch { return (false, error.localizedDescription) }
        case "Bundle: read own Info.plist and resources":
            let n = Bundle.main.infoDictionary?["CFBundleDisplayName"] as? String
            let exists = fm.fileExists(atPath: Bundle.main.bundlePath + "/Info.plist")
            return (n != nil && exists, "display name \(n ?? "nil"), Info.plist \(exists ? "found" : "missing")")
        default: return (false, "unknown check")
        }
    }

    var report: String {
        var s = "Launcher Test, launch #\(launchCount)\n\n"
        for (k, v) in info { s += "\(k): \(v)\n" }
        s += "\n"
        for c in checks {
            let mark = c.passed == nil ? "-" : (c.passed! ? "PASS" : "FAIL")
            s += "[\(mark)] \(c.name): \(c.result)\n"
        }
        return s
    }
}

struct ContentView: View {
    @StateObject private var checker = Checker()
    @State private var copied = false

    var body: some View {
        NavigationView {
            List {
                Section("This is launch #\(checker.launchCount)") {
                    Button("Run all checks") { Task { await checker.runAll() } }
                    Button(copied ? "Copied" : "Copy report") {
                        UIPasteboard.general.string = checker.report
                        copied = true
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { copied = false }
                    }
                }
                Section("Checks") {
                    ForEach(Array(checker.checks.enumerated()), id: \.element.id) { i, c in
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text(c.name).font(.subheadline.weight(.semibold))
                                Spacer()
                                Text(c.passed == nil ? "" : (c.passed! ? "PASS" : "FAIL"))
                                    .font(.caption.bold())
                                    .foregroundColor(c.passed == true ? .green : .red)
                            }
                            Text(c.result).font(.caption).foregroundColor(.secondary).textSelection(.enabled)
                            Button("Run") { Task { await checker.run(i) } }.font(.caption)
                        }
                    }
                }
                Section("Where it thinks it is") {
                    ForEach(Array(checker.info.enumerated()), id: \.offset) { _, kv in
                        VStack(alignment: .leading) {
                            Text(kv.0).font(.caption.bold())
                            Text(kv.1).font(.caption).foregroundColor(.secondary).textSelection(.enabled)
                        }
                    }
                }
            }
            .navigationTitle("Launcher Test")
        }
        .navigationViewStyle(.stack)
    }
}
