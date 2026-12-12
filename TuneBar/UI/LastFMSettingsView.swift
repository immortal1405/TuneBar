import SwiftUI

struct LastFMSettingsView: View {
    let model: LastFMModel
    @Environment(\.openURL) private var openURL
    @State private var key = ""
    @State private var secret = ""
    @State private var editingCredentials = false
    @State private var confirmation: Confirmation?

    private enum Confirmation: String, Identifiable {
        case disable = "Stop scrobbling?"
        case disconnect = "Disconnect from Last.fm?"
        case clear = "Clear pending plays?"
        case retry = "Retry plays with uncertain delivery?"

        var id: String { rawValue }
    }

    private var status: LastFMStatus { model.status }

    var body: some View {
        Form {
            Section("Account") {
                if let account = status.account {
                    LabeledContent("Connected as", value: account)
                    Link("Open Last.fm profile", destination: URL(string: "https://www.last.fm/user/")!.appending(component: account))
                    Button("Disconnect…") { confirmation = .disconnect }
                } else if status.lockedByOtherInstance {
                    Text(status.notice ?? "Last.fm is managed by another running copy of TuneBar.")
                } else {
                    authorization
                }
            }
            if status.account != nil {
                Section("Listening activity") {
                    Toggle("Enable scrobbling", isOn: Binding(get: { status.enabled }, set: { enabled in
                        if enabled {
                            Task { await model.service.setEnabled(true) }
                        } else {
                            confirmation = .disable
                        }
                    }))
                    Toggle("Send Now Playing", isOn: Binding(get: { status.nowPlaying }, set: { enabled in
                        Task { await model.service.setNowPlaying(enabled) }
                    }))
                    .disabled(!status.enabled)
                    LabeledContent("Pending plays", value: "\(status.pending)")
                    if let date = status.lastSubmission {
                        LabeledContent("Last submitted") { Text(date, format: .dateTime.month().day().hour().minute()) }
                    }
                    if status.uncertain > 0 {
                        Text("\(status.uncertain) pending plays may already be in your Last.fm history.")
                            .foregroundStyle(.secondary)
                        Button("Retry uncertain plays…") { confirmation = .retry }
                            .disabled(!status.enabled)
                    }
                    if status.pending > 0 {
                        if status.pending > status.uncertain {
                            Button("Retry pending plays") { Task { await model.service.retryPending() } }
                                .disabled(!status.enabled)
                        }
                        Button("Clear pending plays…") { confirmation = .clear }
                    }
                }
            }
            if let notice = status.notice, !status.lockedByOtherInstance {
                Section { Text(notice) }
            }
            Section("Privacy") {
                Text("When enabled, TuneBar sends the artist, title, album, duration, and listening timestamp to Last.fm. Your Last.fm privacy settings govern who can see your history.")
                Text("Using another scrobbler for the same playback can create duplicate entries.")
            }
            .foregroundStyle(.secondary)
        }
        .formStyle(.grouped)
        .task { await model.service.load() }
        .confirmationDialog(confirmation?.rawValue ?? "", isPresented: Binding(
            get: { confirmation != nil }, set: { if !$0 { confirmation = nil } }
        ), titleVisibility: .visible, presenting: confirmation) { action in
            switch action {
            case .disable:
                Button("Stop and Clear", role: .destructive) { Task { await model.service.setEnabled(false) } }
                Button("Stop and Keep Pending") { Task { await model.service.setEnabled(false, keepPending: true) } }
            case .disconnect:
                Button("Disconnect", role: .destructive) { Task { await model.service.disconnect() } }
            case .clear:
                Button("Clear", role: .destructive) { Task { await model.service.clearPending() } }
            case .retry:
                Button("Retry") { Task { await model.service.retryUncertain() } }
            }
        } message: { action in
            switch action {
            case .disable: Text("Choose what happens to unsent plays.")
            case .disconnect: Text("This removes the session from Keychain and clears this account’s pending plays.")
            case .clear: Text("Pending plays for this account will be removed.")
            case .retry: Text("Check your Last.fm history first. Retrying may create duplicates.")
            }
        }
    }

    @ViewBuilder private var authorization: some View {
        if !status.configured || editingCredentials {
            SecureField("API key", text: $key)
            SecureField("Shared secret", text: $secret)
            Link("Create a Last.fm API account", destination: URL(string: "https://www.last.fm/api/account/create")!)
            Link("Last.fm API terms", destination: URL(string: "https://www.last.fm/api/tos")!)
            Button("Save API Credentials") {
                let credentials = LastFMKeys(key: key.trimmingCharacters(in: .whitespacesAndNewlines),
                                             secret: secret.trimmingCharacters(in: .whitespacesAndNewlines))
                Task {
                    if await model.service.saveKeys(credentials) {
                        key = ""
                        secret = ""
                        editingCredentials = false
                    }
                }
            }
            .disabled(key.isEmpty || secret.isEmpty)
            if editingCredentials { Button("Cancel") { editingCredentials = false; key = ""; secret = "" } }
        } else if status.waitingForApproval {
            Text("Approve TuneBar in your browser, then return here.")
            Button("I’ve Authorized TuneBar") { Task { await model.service.finishConnect() } }
                .disabled(status.authenticating)
            Button("Cancel") { Task { await model.service.cancelAuthorization() } }
        } else if status.authenticating {
            ProgressView("Contacting Last.fm…")
            Button("Cancel") { Task { await model.service.cancelAuthorization() } }
        } else {
            Button("Connect to Last.fm") {
                Task {
                    if let url = await model.service.connect() {
                        openURL(url) { accepted in
                            if !accepted { Task { await model.service.browserOpenFailed(for: url) } }
                        }
                    }
                }
            }
            Button("Edit API Credentials") { editingCredentials = true }
            Button("Remove API Credentials") { Task { await model.service.removeKeys() } }
        }
    }
}
