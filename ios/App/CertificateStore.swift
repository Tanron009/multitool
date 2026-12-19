import SwiftUI
import UIKit
import Security
import Darwin

// Your signing certificate, handed over by SideStore, kept in this app's keychain.
// Used to sign imported apps' code so iOS will load it inside Multitool (what LiveContainer calls "JIT-less mode").
// The signing code in Launcher/codesign comes from LiveContainer (AGPL-3.0), see Launcher/NOTICE.md.

@MainActor
final class CertificateStore: ObservableObject {
    static let shared = CertificateStore()

    @Published private(set) var hasCertificate = false
    @Published private(set) var certTeam: String?
    @Published private(set) var certExpires: Date?
    @Published var notice: String?
    @Published private(set) var testLog: [String] = []
    @Published private(set) var testRunning = false
    @Published private(set) var testPassed: Bool?

    private let service = "com.tanorn.multitool.signing"

    private init() { reload() }

    // MARK: Keychain

    private func read(_ account: String) -> Data? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess else { return nil }
        return item as? Data
    }

    private func write(_ account: String, _ value: Data) {
        let base: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        SecItemDelete(base as CFDictionary)
        var add = base
        add[kSecValueData as String] = value
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(add as CFDictionary, nil)
    }

    private func erase() {
        for account in ["p12", "password"] {
            let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account]
            SecItemDelete(q as CFDictionary)
        }
    }

    func credentials() -> (data: Data, password: String)? { stored() }

    private func stored() -> (data: Data, password: String)? {
        guard let p12 = read("p12") else { return nil }
        let password = read("password").flatMap { String(data: $0, encoding: .utf8) } ?? ""
        return (p12, password)
    }

    private func reload() {
        guard let s = stored() else {
            hasCertificate = false; certTeam = nil; certExpires = nil
            return
        }
        hasCertificate = true
        if let cert = try? LCCertWrapper.certificate(withPKCS12Data: s.data, password: s.password) {
            certTeam = cert.organizationalUnit
            certExpires = cert.notValidAfter
        } else {
            certTeam = nil; certExpires = nil
        }
    }

    // MARK: Getting the certificate from SideStore

    /// Opens SideStore, which asks you to share the certificate and then opens Multitool again with it.
    func requestFromSideStore() {
        // multitool://certificate?cert=$(BASE64_CERT)&password=$(PASSWORD)   (percent-encoded, as SideStore expects)
        let template = "multitool%3A%2F%2Fcertificate%3Fcert%3D%24%28BASE64_CERT%29%26password%3D%24%28PASSWORD%29"
        guard let url = URL(string: "sidestore://certificate?callback_template=\(template)") else {
            notice = "Could not build the SideStore link."
            return
        }
        UIApplication.shared.open(url) { [weak self] ok in
            if !ok { Task { @MainActor in self?.notice = "Could not open SideStore. Is it installed?" } }
        }
    }

    /// Handles multitool://certificate?cert=…&password=…  Returns true if the link was for this.
    @discardableResult
    func handleCallback(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "multitool", url.host?.lowercased() == "certificate" else { return false }
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?
            .reduce(into: [String: String]()) { $0[$1.name.lowercased()] = $1.value } ?? [:]
        guard let encoded = items["cert"]?.removingPercentEncoding,
              let password = items["password"],
              let data = Data(base64Encoded: encoded) else {
            notice = "SideStore sent back something unreadable."
            return true
        }
        // Check it opens before keeping it.
        do {
            let cert = try LCCertWrapper.certificate(withPKCS12Data: data, password: password)
            write("p12", data)
            write("password", Data(password.utf8))
            reload()
            testPassed = nil
            notice = "Certificate imported (team \(cert.organizationalUnit ?? "unknown"))."
            Haptics.success()
        } catch {
            notice = "The certificate could not be opened: \(error.localizedDescription)"
            Haptics.warning()
        }
        return true
    }

    func remove() {
        erase()
        reload()
        testPassed = nil
        testLog = []
    }

    // MARK: Signing test

    /// Signs a small test library with your certificate, asks the kernel if it would be accepted here, then loads it.
    func runSigningTest(ownTeam: String?) {
        guard !testRunning, let s = stored() else { return }
        testRunning = true
        testPassed = nil
        testLog = ["Running…"]
        Task {
            let outcome: (lines: [String], passed: Bool) = await Task.detached(priority: .userInitiated) {
                CertificateStore.signingTest(p12: s.data, password: s.password, ownTeam: ownTeam)
            }.value
            testLog = outcome.lines
            testPassed = outcome.passed
            testRunning = false
        }
    }

    nonisolated private static func signingTest(p12: Data, password: String, ownTeam: String?) -> (lines: [String], passed: Bool) {
        var lines: [String] = []
        func ok(_ s: String) { lines.append("✓ " + s) }
        func bad(_ s: String) { lines.append("✗ " + s) }

        let cert: LCCertWrapper
        do { cert = try LCCertWrapper.certificate(withPKCS12Data: p12, password: password) }
        catch { bad("Could not open the certificate: \(error.localizedDescription)"); return (lines, false) }
        let team = cert.organizationalUnit ?? "unknown"
        if let ownTeam, ownTeam != team {
            bad("Certificate team \(team) is not this app's team \(ownTeam). Code signed with it will be refused.")
            return (lines, false)
        }
        ok("Certificate team \(team)" + (ownTeam == nil ? "" : " matches this app"))
        ok("Valid until \(DateFormatter.localizedString(from: cert.notValidAfter, dateStyle: .medium, timeStyle: .none))")
        do { try cert.checkValidity(); ok("Apple says the certificate is still valid") }
        catch { lines.append("! Could not confirm the certificate with Apple (offline or revoked?): \(error.localizedDescription)") }

        let fm = FileManager.default
        let source = Bundle.main.bundlePath + "/Frameworks/TestJITLess.dylib"
        guard fm.fileExists(atPath: source) else { bad("The test library is missing from this build."); return (lines, false) }
        let work = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("signtest-" + UUID().uuidString, isDirectory: true)
        try? fm.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: work) }
        let target = work.appendingPathComponent("TestJITLess.dylib")
        do { try fm.copyItem(atPath: source, toPath: target.path) } catch { bad("Could not copy the test library: \(error.localizedDescription)"); return (lines, false) }

        let sema = DispatchSemaphore(value: 0)
        var signError: Error?
        var signed = false
        _ = SecuritySigner.sign(withFileURLs: [target], key: p12, pass: password) { success, error in
            signed = success; signError = error; sema.signal()
        }
        sema.wait()
        guard signed else { bad("Signing failed: \(signError?.localizedDescription ?? "unknown error")"); return (lines, false) }
        ok("Signed the test library with your certificate")

        let accepted = checkCodeSignature(target.path)
        if accepted { ok("iOS accepts that signature for loading code here") }
        else { bad("iOS does NOT accept that signature for loading code here") }

        setenv("LC_JITLESS_TEST_LOADED", "0", 1)
        if let handle = dlopen(target.path, RTLD_NOW) {
            let ran = String(cString: getenv("LC_JITLESS_TEST_LOADED")) == "1"
            ran ? ok("Loaded and ran the signed library") : bad("Loaded it, but its code did not run")
            dlclose(handle)
            return (lines, accepted && ran)
        } else {
            let reason = dlerror().map { String(cString: $0) } ?? "unknown"
            bad("Could not load it: \(reason)")
            return (lines, false)
        }
    }
}
