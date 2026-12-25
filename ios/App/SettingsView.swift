import SwiftUI

/// Where each person connects the Recipes tool to their own Worker and their own AI key.
struct SettingsView: View {
    @Environment(\.dismiss) private var dismiss

    @State private var host = Config.host ?? ""
    @State private var token = Config.token ?? ""
    @State private var aiKey = ""
    @State private var aiState: APIClient.AIKeyState?
    @State private var connectionNote: Note?
    @State private var keyNote: Note?
    @State private var busy = false

    struct Note { let text: String; let ok: Bool }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    NavigationLink {
                        BackendSetupView(onFinished: {
                            host = Config.host ?? host
                            token = Config.token ?? token
                            connectionNote = nil
                            Task { aiState = try? await APIClient.shared.aiKeyState() }
                        })
                    } label: {
                        Label("Set up my Worker for me", systemImage: "cloud.fill")
                    }
                } footer: {
                    Text("Creates the Worker and its storage on your free Cloudflare account from here, so you don't need GitHub or a computer. Or fill in an existing Worker below.")
                }

                Section {
                    TextField("my-worker.name.workers.dev", text: $host)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                    SecureField("Token", text: $token)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    Button("Save and check connection") { Task { await saveConnection() } }
                        .disabled(busy || host.isEmpty || token.isEmpty)
                    noteView(connectionNote)
                } header: {
                    Text("Your Worker")
                } footer: {
                    Text("Recipes are saved on a Cloudflare Worker that you deploy yourself (free). Paste its address and the token you chose when you set it up. The README explains each step.")
                }

                Section {
                    stateRow
                    SecureField("Paste your Gemini API key", text: $aiKey)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    Button("Save key") { Task { await saveKey() } }
                        .disabled(busy || aiKey.trimmingCharacters(in: .whitespaces).isEmpty || !Config.isConfigured)
                    if aiState == .saved {
                        Button("Remove saved key", role: .destructive) { Task { await removeKey() } }
                            .disabled(busy)
                    }
                    noteView(keyNote)
                } header: {
                    Text("AI key")
                } footer: {
                    Text("The key is checked with Google, then kept on your own Worker. It is not stored in this app or sent anywhere else. You can make a Gemini API key in Google AI Studio.")
                }

                if Config.hasSavedSettings {
                    Section {
                        Button("Forget Worker settings on this phone", role: .destructive) {
                            Config.clearSavedSettings()
                            host = Config.host ?? ""
                            token = Config.token ?? ""
                            aiState = nil
                            connectionNote = Note(text: "Removed from this phone. The Worker and its recipes are untouched.", ok: true)
                        }
                    } footer: {
                        Text("Share-sheet saving uses the address and token built into the app, not these.")
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .background(Theme.background.ignoresSafeArea())
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .task { if Config.isConfigured { aiState = try? await APIClient.shared.aiKeyState() } }
        }
        .tint(Theme.accent)
    }

    @ViewBuilder
    private var stateRow: some View {
        switch aiState {
        case .saved: Label("A key is saved on your Worker", systemImage: "checkmark.circle.fill").foregroundStyle(Theme.sage)
        case .workerSecret: Label("Your Worker has its own key set up", systemImage: "checkmark.circle.fill").foregroundStyle(Theme.sage)
        case .missing: Label("No key yet. Recipes can't be read until you add one.", systemImage: "exclamationmark.triangle.fill").foregroundStyle(Theme.accent)
        case nil: EmptyView()
        }
    }

    @ViewBuilder
    private func noteView(_ note: Note?) -> some View {
        if let note {
            Text(note.text).font(.footnote).foregroundStyle(note.ok ? Theme.sage : .red)
        }
    }

    private func saveConnection() async {
        busy = true
        defer { busy = false }
        guard Config.save(host: host, token: token) else {
            connectionNote = Note(text: "That address doesn't look right. It should look like my-worker.name.workers.dev.", ok: false)
            return
        }
        host = Config.host ?? host
        do {
            aiState = try await APIClient.shared.aiKeyState()
            connectionNote = Note(text: "Connected.", ok: true)
        } catch {
            aiState = nil
            let reason = (error as? LocalizedError)?.errorDescription ?? "Couldn't reach it."
            connectionNote = Note(text: "Saved, but the check failed: \(reason)", ok: false)
        }
    }

    private func saveKey() async {
        busy = true
        defer { busy = false }
        do {
            aiState = try await APIClient.shared.saveAIKey(aiKey.trimmingCharacters(in: .whitespacesAndNewlines))
            aiKey = ""
            keyNote = Note(text: "Key saved.", ok: true)
        } catch {
            keyNote = Note(text: (error as? LocalizedError)?.errorDescription ?? "Couldn't save the key.", ok: false)
        }
    }

    private func removeKey() async {
        busy = true
        defer { busy = false }
        do {
            aiState = try await APIClient.shared.removeAIKey()
            keyNote = Note(text: "Key removed from your Worker.", ok: true)
        } catch {
            keyNote = Note(text: (error as? LocalizedError)?.errorDescription ?? "Couldn't remove the key.", ok: false)
        }
    }
}
