import SwiftUI
import UIKit
import Darwin

// Reads facts about how THIS install of the app is signed and what the phone allows,
// to find out whether a launcher (like LiveContainer) can work here. Nothing is changed.

struct SetupFact: Identifiable {
    enum Status { case good, bad, info }
    let id = UUID()
    let label: String
    let value: String
    let status: Status
}

struct SetupReport {
    var facts: [SetupFact] = []
    var needs: [SetupFact] = []
    var entitlementsText = ""
    var ownTeam: String?

    static func make() -> SetupReport {
        var r = SetupReport()
        let device = UIDevice.current
        var sys = utsname()
        uname(&sys)
        let machine = withUnsafeBytes(of: &sys.machine) { raw in
            String(decoding: raw.prefix(while: { $0 != 0 }), as: UTF8.self)
        }
        r.facts.append(SetupFact(label: "iOS version", value: device.systemVersion, status: .info))
        r.facts.append(SetupFact(label: "Device", value: machine, status: .info))
        r.facts.append(SetupFact(label: "Bundle ID", value: Bundle.main.bundleIdentifier ?? "unknown", status: .info))

        // Entitlements that are embedded in this app's signature
        var ent: [String: Any] = [:]
        if let path = Bundle.main.executablePath, let raw = rs_read_entitlements_xml(path) {
            let text = String(cString: raw)
            rs_free(raw)
            r.entitlementsText = text
            if let parsed = (try? PropertyListSerialization.propertyList(from: Data(text.utf8), options: [], format: nil)) as? [String: Any] {
                ent = parsed
            }
        }
        let haveEnt = !ent.isEmpty
        let team = ent["com.apple.developer.team-identifier"] as? String
        r.ownTeam = team
        r.facts.append(SetupFact(label: "Signing team", value: team ?? (haveEnt ? "not listed" : "could not read the signature"), status: .info))

        let taskAllow = (ent["get-task-allow"] as? Bool) ?? false
        let groups = (ent["com.apple.security.application-groups"] as? [String]) ?? []
        let keychain = (ent["keychain-access-groups"] as? [String]) ?? []
        let accessible = groups.filter { FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: $0) != nil }
        r.facts.append(SetupFact(label: "Keychain groups", value: "\(keychain.count)", status: .info))
        r.facts.append(SetupFact(label: "JIT on right now", value: jitEnabled() ? "yes" : "no", status: .info))

        let sideStore = canOpen("sidestore://")
        let altStore = canOpen("altstore://")
        r.facts.append(SetupFact(label: "SideStore found", value: sideStore ? "yes" : "no", status: .info))
        r.facts.append(SetupFact(label: "AltStore found", value: altStore ? "yes" : "no", status: .info))
        if let free = try? URL(fileURLWithPath: NSHomeDirectory()).resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage {
            r.facts.append(SetupFact(label: "Free storage", value: Fmt.bytes(free), status: .info))
        }

        // What LiveContainer itself checks before it will run apps
        r.needs.append(SetupFact(label: "Signature readable", value: haveEnt ? "yes" : "no", status: haveEnt ? .good : .bad))
        r.needs.append(SetupFact(label: "get-task-allow", value: taskAllow ? "yes" : "no", status: taskAllow ? .good : .bad))
        r.needs.append(SetupFact(label: "App group in signature", value: groups.isEmpty ? "none" : groups.joined(separator: ", "), status: groups.isEmpty ? .bad : .good))
        r.needs.append(SetupFact(label: "App group folder reachable", value: accessible.isEmpty ? "no" : "yes", status: accessible.isEmpty ? .bad : .good))
        r.needs.append(SetupFact(label: "SideStore or AltStore installed", value: (sideStore || altStore) ? "yes" : "no", status: (sideStore || altStore) ? .good : .bad))
        return r
    }

    private static func canOpen(_ s: String) -> Bool {
        guard let url = URL(string: s) else { return false }
        return UIApplication.shared.canOpenURL(url)
    }

    /// CS_DEBUGGED (0x10000000) in the process's code-signing flags is what "JIT enabled" means.
    private static func jitEnabled() -> Bool {
        typealias Csops = @convention(c) (Int32, UInt32, UnsafeMutableRawPointer?, Int) -> Int32
        guard let handle = dlopen(nil, RTLD_NOW), let sym = dlsym(handle, "csops") else { return false }
        let fn = unsafeBitCast(sym, to: Csops.self)
        var flags: UInt32 = 0
        guard fn(getpid(), 0, &flags, MemoryLayout<UInt32>.size) == 0 else { return false }
        return flags & 0x10000000 != 0
    }

    var asText: String {
        var s = "Multitool setup check\n"
        for f in facts { s += "\(f.label): \(f.value)\n" }
        s += "\nLauncher needs:\n"
        for f in needs { s += "\(f.label): \(f.value)\n" }
        s += "\nEntitlements:\n\(entitlementsText.isEmpty ? "(none readable)" : entitlementsText)\n"
        return s
    }
}

struct SetupCheckView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var report: SetupReport?
    @State private var copied = false
    @ObservedObject private var cert = CertificateStore.shared

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text("Setup check").font(Theme.serif(30)).foregroundStyle(Theme.ink)
                    Text("This reads how Multitool is signed on your phone. A launcher like LiveContainer needs the items in the second box. Nothing is changed.")
                        .font(.subheadline).foregroundStyle(Theme.inkSoft)

                    if let report {
                        box(title: "This phone and install", facts: report.facts)
                        box(title: "What the launcher needs", facts: report.needs)
                        certificateCard(report)

                        Button {
                            UIPasteboard.general.string = report.asText + certificateText
                            copied = true
                            Haptics.success()
                        } label: {
                            Label(copied ? "Copied" : "Copy the full report", systemImage: copied ? "checkmark" : "doc.on.doc")
                                .font(.system(size: 16, weight: .semibold))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 14)
                                .foregroundStyle(.white)
                                .background(Theme.accent, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                        }
                        .buttonStyle(PressableStyle())

                        if !report.entitlementsText.isEmpty {
                            Text("Entitlements").font(Theme.serif(18)).foregroundStyle(Theme.ink).padding(.top, 4)
                            Text(report.entitlementsText)
                                .font(.system(.caption, design: .monospaced))
                                .foregroundStyle(Theme.inkSoft)
                                .textSelection(.enabled)
                        }
                    } else {
                        ProgressView().frame(maxWidth: .infinity).padding(.top, 30)
                    }
                }
                .padding(20)
            }
            .background(Theme.background.ignoresSafeArea())
            .toolbar { ToolbarItem(placement: .navigationBarTrailing) { Button("Done") { dismiss() } } }
        }
        .task { report = SetupReport.make() }
    }

    private var certificateText: String {
        var s = "\nCertificate: " + (cert.hasCertificate ? "imported, team \(cert.certTeam ?? "unknown")" : "not imported") + "\n"
        if let stage = RSLauncherLastStage() { s += "Last launch stage: " + stage + "\n" }
        if !cert.testLog.isEmpty { s += "Signing test:\n" + cert.testLog.joined(separator: "\n") + "\n" }
        return s
    }

    private func certificateCard(_ report: SetupReport) -> some View {
        let ownTeam = report.ownTeam
        return VStack(alignment: .leading, spacing: 12) {
            Text("Signing certificate").font(Theme.serif(18)).foregroundStyle(Theme.ink)
            Text("The launcher signs imported apps with your own certificate so iOS will run them. SideStore hands it over: tap the button, confirm in SideStore, and it opens Multitool again.")
                .font(.footnote).foregroundStyle(Theme.inkSoft)
            HStack {
                Text("Certificate").font(.subheadline).foregroundStyle(Theme.ink)
                Spacer()
                Text(cert.hasCertificate ? "imported" + (cert.certTeam.map { " (team \($0))" } ?? "") : "not imported")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(cert.hasCertificate ? Theme.sage : .red)
            }
            if let stage = RSLauncherLastStage() {
                Text("Last launch got as far as: " + stage).font(.footnote).foregroundStyle(Theme.inkSoft).textSelection(.enabled)
            }
            if let notice = cert.notice {
                Text(notice).font(.footnote.weight(.medium)).foregroundStyle(Theme.ink)
            }
            HStack(spacing: 10) {
                actionButton(cert.hasCertificate ? "Import again" : "Import from SideStore", filled: !cert.hasCertificate) { cert.requestFromSideStore() }
                if cert.hasCertificate {
                    actionButton(cert.testRunning ? "Testing…" : "Run signing test", filled: true) { cert.runSigningTest(ownTeam: ownTeam) }
                        .disabled(cert.testRunning)
                }
            }
            if cert.hasCertificate {
                Button("Remove the certificate", role: .destructive) { cert.remove() }
                    .font(.footnote)
            }
            if !cert.testLog.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(Array(cert.testLog.enumerated()), id: \.offset) { _, line in
                        Text(line)
                            .font(.system(.footnote, design: .monospaced))
                            .foregroundStyle(line.hasPrefix("✗") ? Color.red : (line.hasPrefix("✓") ? Theme.sage : Theme.inkSoft))
                            .textSelection(.enabled)
                    }
                    if let passed = cert.testPassed {
                        Text(passed ? "Signing works on this phone." : "Signing does not work yet. Copy the report and send it over.")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(passed ? Theme.sage : .red)
                            .padding(.top, 4)
                    }
                }
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .cardStyle(radius: 22)
    }

    private func actionButton(_ title: String, filled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 15, weight: .semibold))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
                .foregroundStyle(filled ? Color.white : Theme.accent)
                .background(filled ? AnyShapeStyle(Theme.accent) : AnyShapeStyle(Theme.accent.opacity(0.12)), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .buttonStyle(PressableStyle())
    }

    private func box(title: String, facts: [SetupFact]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(Theme.serif(18)).foregroundStyle(Theme.ink)
            ForEach(facts) { f in
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text(f.label).font(.subheadline).foregroundStyle(Theme.ink)
                    Spacer(minLength: 8)
                    Text(f.value)
                        .font(.subheadline.weight(.semibold))
                        .multilineTextAlignment(.trailing)
                        .foregroundStyle(color(f.status))
                        .textSelection(.enabled)
                }
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .cardStyle(radius: 22)
    }

    private func color(_ s: SetupFact.Status) -> Color {
        switch s {
        case .good: return Theme.sage
        case .bad: return .red
        case .info: return Theme.inkSoft
        }
    }
}
