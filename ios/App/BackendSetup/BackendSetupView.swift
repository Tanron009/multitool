import SwiftUI

/// Drives CloudflareDeployer from a screen in Settings.
@MainActor
final class BackendSetupModel: ObservableObject {
    struct Note { let text: String; let ok: Bool }

    private static let tokenAccount = "cloudflareToken"
    private static let accountKey = "settings.cloudflareAccount"

    @Published var apiToken: String
    @Published var accountID: String
    @Published var remember = true
    @Published var newToken = false
    @Published var busy = false
    @Published var step = ""
    @Published var note: Note?
    @Published var hasSavedLogin: Bool

    private var task: Task<Void, Never>?

    init() {
        let savedToken = SecretStore.get(Self.tokenAccount) ?? ""
        apiToken = savedToken
        accountID = UserDefaults.standard.string(forKey: Self.accountKey) ?? ""
        hasSavedLogin = !savedToken.isEmpty
    }

    func start(onFinished: @escaping () -> Void) {
        guard !busy else { return }
        task = Task { await run(onFinished: onFinished) }
    }

    func cancel() { task?.cancel() }

    func forgetLogin() {
        SecretStore.set(nil, for: Self.tokenAccount)
        UserDefaults.standard.removeObject(forKey: Self.accountKey)
        apiToken = ""
        accountID = ""
        hasSavedLogin = false
        note = Note(text: "Removed from this phone. The Worker and its recipes are untouched.", ok: true)
    }

    private func run(onFinished: @escaping () -> Void) async {
        let token = apiToken.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !token.isEmpty else {
            note = Note(text: "Paste your Cloudflare token first.", ok: false)
            return
        }
        busy = true
        note = nil
        defer { busy = false; step = "" }

        var deployer = CloudflareDeployer(apiToken: token, accountID: accountID.trimmingCharacters(in: .whitespacesAndNewlines))
        deployer.progress = { [weak self] text in
            Task { @MainActor in self?.step = text }
        }
        do {
            if deployer.accountID.isEmpty {
                step = "Finding your Cloudflare account…"
                deployer.accountID = try await deployer.detectAccount()
            }
            // With no token in the app yet there is nothing to keep, so an existing Worker gets a fresh one.
            let result = try await deployer.deploy(makeNewToken: newToken || !Config.isConfigured)
            if let created = result.newToken { Config.save(host: result.host, token: created) }

            if remember {
                SecretStore.set(token, for: Self.tokenAccount)
                UserDefaults.standard.set(deployer.accountID, forKey: Self.accountKey)
                accountID = deployer.accountID
                hasSavedLogin = true
            } else {
                SecretStore.set(nil, for: Self.tokenAccount)
                UserDefaults.standard.removeObject(forKey: Self.accountKey)
                hasSavedLogin = false
            }
            newToken = false
            onFinished()

            var text: String
            if result.updated && result.newToken == nil {
                text = "Updated. Your recipes, token and saved key were left exactly as they were."
            } else if result.updated {
                text = "Updated, with a new access token that this app now uses. Your recipes were left as they were."
            } else {
                text = "Your Worker is set up at \(result.host) and this app is connected to it. Next, add your Gemini key in the AI key section."
            }
            if !result.reachable {
                text += " The address isn't answering yet. That can take a minute, then tap Save and check connection."
            }
            if let warning = result.warning { text += " " + warning }
            note = Note(text: text, ok: result.reachable)
        } catch is CancellationError {
            note = Note(text: "Stopped. Nothing is lost; you can run it again.", ok: false)
        } catch let error as URLError where error.code == .cancelled {
            note = Note(text: "Stopped. Nothing is lost; you can run it again.", ok: false)
        } catch let error as URLError {
            note = Note(text: "Couldn't reach Cloudflare (\(error.localizedDescription)). Check the connection and try again.", ok: false)
        } catch {
            note = Note(text: (error as? LocalizedError)?.errorDescription ?? error.localizedDescription, ok: false)
        }
    }
}

/// Settings > Set up my Worker for me.
struct BackendSetupView: View {
    var onFinished: () -> Void = {}
    @StateObject private var model = BackendSetupModel()

    /// Opens Cloudflare's token page with the three permissions this needs already ticked.
    private static let tokenURL: URL = {
        let fallback = URL(string: "https://dash.cloudflare.com/profile/api-tokens")!
        let permissions = #"[{"key":"workers_scripts","type":"edit"},{"key":"workers_kv_storage","type":"edit"},{"key":"account_settings","type":"read"}]"#
        guard var parts = URLComponents(string: "https://dash.cloudflare.com/profile/api-tokens") else { return fallback }
        parts.queryItems = [
            URLQueryItem(name: "permissionGroupKeys", value: permissions),
            URLQueryItem(name: "name", value: "Multitool"),
        ]
        return parts.url ?? fallback
    }()

    var body: some View {
        Form {
            Section {
                Text("This puts the Recipes backend on your own free Cloudflare account, with its own storage, and connects this app to it. No GitHub and no computer needed. Run it again later to update the backend; your recipes stay.")
                    .font(.subheadline)
            }

            Section {
                SecureField("Cloudflare API token", text: $model.apiToken)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                TextField("Account ID (optional)", text: $model.accountID)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                Link("Make the token on Cloudflare", destination: Self.tokenURL)
            } header: {
                Text("Your Cloudflare login")
            } footer: {
                Text("The token needs Workers Scripts: Edit, Workers KV Storage: Edit and Account Settings: Read. The link above fills those in; if it doesn't, pick them by hand. Leave the Account ID empty and the app looks it up. The token is only ever sent to Cloudflare.")
            }

            Section {
                Toggle("Remember my login on this phone", isOn: $model.remember)
                Toggle("Make a new access token", isOn: $model.newToken)
            } footer: {
                Text("Remembering lets you update later without pasting the token again (it is kept in the Keychain). A new access token is only for when you lost the old one; the app switches to it by itself.")
            }

            Section {
                Button {
                    model.start(onFinished: onFinished)
                } label: {
                    HStack {
                        Text(model.busy ? "Working…" : "Set up or update my Worker")
                        if model.busy {
                            Spacer()
                            ProgressView()
                        }
                    }
                }
                .disabled(model.busy || model.apiToken.trimmingCharacters(in: .whitespaces).isEmpty)
                if !model.step.isEmpty {
                    Text(model.step).font(.footnote).foregroundStyle(.secondary)
                }
                if let note = model.note {
                    Text(note.text).font(.footnote).foregroundStyle(note.ok ? Theme.sage : .red)
                }
            }

            if model.hasSavedLogin {
                Section {
                    Button("Forget my Cloudflare login on this phone", role: .destructive) { model.forgetLogin() }
                        .disabled(model.busy)
                }
            }
        }
        .scrollContentBackground(.hidden)
        .background(Theme.background.ignoresSafeArea())
        .navigationTitle("Set up my Worker")
        .navigationBarTitleDisplayMode(.inline)
        .onDisappear { model.cancel() }
    }
}
